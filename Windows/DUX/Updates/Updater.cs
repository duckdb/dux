// Looking for an update, fetching it, and handing it to Windows Installer. Nothing of the window is used here
// (Windows\DUX.Tests runs this file as it is).
//
// What goes over the network: one request for the feed (Updates\UpdateFeed.cs) and, when the person agrees to
// an update, one for the installer. Each says "dux/<version>" as the program asking and nothing else: no
// identifier, no cookie, nothing about the person, the computer or the data.
//
// What is run: only an installer whose size and SHA-256 are the ones in a feed signed with the app's key, and
// only Windows' own msiexec.exe on it, for the account, without an administrator.
using System;
using System.Collections.Generic;
using System.Diagnostics;
using System.IO;
using System.Linq;
using System.Net.Http;
using System.Reflection;
using System.Runtime.InteropServices;
using System.Security.Cryptography;
using System.Text.Json;
using System.Threading;
using System.Threading.Tasks;

namespace Dux.Updates;

/// <summary>What a build of the app was given for updates: the feed's address and the public keys, both set when
/// the app is built (DUX_UPDATE_FEED, DUX_UPDATE_KEY; scripts\build-windows.ps1 takes them from release\release.env).
/// A build without them looks for nothing and installs nothing.</summary>
public sealed record UpdateBuild(Uri? Feed, IReadOnlyList<byte[]> Keys, Version Version)
{
    public bool IsOn => Feed != null && Keys.Count > 0;

    public static UpdateBuild OfThisApp()
    {
        var assembly = Assembly.GetEntryAssembly() ?? typeof(UpdateBuild).Assembly;
        string Setting(string name) => assembly.GetCustomAttributes<AssemblyMetadataAttribute>().FirstOrDefault(a => a.Key == name)?.Value ?? "";
        return new UpdateBuild(UpdateFeed.Address(Setting("DuxUpdateFeed")), UpdateFeed.Keys(Setting("DuxUpdateKey")), UpdateFeed.Four(assembly.GetName().Version ?? new Version(0, 0, 0, 0)));
    }

    /// <summary>The kind of processor of this computer, as the feed names it. The computer's, not the program's:
    /// on a PC with an ARM processor the installer for ARM is the right one.</summary>
    public static string Architecture => RuntimeInformation.OSArchitecture == System.Runtime.InteropServices.Architecture.Arm64 ? "arm64" : "x64";
}

/// <summary>What is remembered between runs, in %LOCALAPPDATA%\DuckDB\updates.json: whether to look by itself,
/// when it last looked, and the version the person said to skip.</summary>
public sealed class UpdateSettings
{
    public bool Automatic { get; set; } = true;
    public DateTime? LastCheck { get; set; }
    public string Skipped { get; set; } = "";

    public static string Folder => Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData), "DuckDB");

    public static UpdateSettings Load(string folder)
    {
        try
        {
            var file = Path.Combine(folder, "updates.json");
            if (File.Exists(file)) return JsonSerializer.Deserialize<UpdateSettings>(File.ReadAllText(file)) ?? new UpdateSettings();
        }
        catch (Exception e) when (e is IOException or JsonException or UnauthorizedAccessException) { }
        return new UpdateSettings();
    }

    public void Save(string folder)
    {
        try
        {
            Directory.CreateDirectory(folder);
            File.WriteAllText(Path.Combine(folder, "updates.json"), JsonSerializer.Serialize(this, new JsonSerializerOptions { WriteIndented = true }));
        }
        catch (Exception e) when (e is IOException or UnauthorizedAccessException) { }
    }

    /// <summary>Whether it is time to look by itself: about once a day, and only when that is switched on.</summary>
    public bool IsDue(DateTime now) => Automatic && (LastCheck == null || now - LastCheck.Value >= Updater.Interval || LastCheck.Value > now);
}

public sealed class Updater
{
    public static readonly TimeSpan Interval = TimeSpan.FromHours(24);

    public UpdateBuild Build { get; }
    public string Architecture { get; }
    /// <summary>Where settings and a fetched installer are kept: %LOCALAPPDATA%\DuckDB.</summary>
    public string Folder { get; }
    private readonly HttpClient client;

    public Updater(UpdateBuild build, string architecture, string folder)
    {
        Build = build;
        Architecture = architecture;
        Folder = folder;
        // No cookies, no stored credentials, and no way from https down to http.
        client = new HttpClient(new SocketsHttpHandler { UseCookies = false, AllowAutoRedirect = true, MaxAutomaticRedirections = 5, ConnectTimeout = TimeSpan.FromSeconds(20) }) { Timeout = Timeout.InfiniteTimeSpan };
        client.DefaultRequestHeaders.UserAgent.ParseAdd($"dux/{build.Version.Major}.{build.Version.Minor}.{build.Version.Build}");
    }

    private string Downloads => Path.Combine(Folder, "Updates");

    /// <summary>Fetches the feed, checks its signature, and says what its release is to this copy.</summary>
    public async Task<UpdateAnswer> CheckAsync(CancellationToken cancel)
    {
        if (!Build.IsOn) throw new UpdateException(UpdateRefusal.NoKey, "This build of DUX does not update itself.");
        byte[] feed;
        try
        {
            using var limit = CancellationTokenSource.CreateLinkedTokenSource(cancel);
            limit.CancelAfter(TimeSpan.FromSeconds(30));
            using var response = await client.GetAsync(Build.Feed, HttpCompletionOption.ResponseHeadersRead, limit.Token);
            if (!response.IsSuccessStatusCode) throw new UpdateException(UpdateRefusal.Failed, $"The update feed could not be fetched: the server answered {(int)response.StatusCode}.");
            if (!UpdateFeed.MayFetch(response.RequestMessage?.RequestUri ?? Build.Feed!, Build.Feed!)) throw new UpdateException(UpdateRefusal.Failed, "The update feed could not be fetched: the server sent DUX to an address that is not https.");
            using var stream = await response.Content.ReadAsStreamAsync(limit.Token);
            feed = await ReadUpTo(stream, UpdateFeed.MaxBytes, limit.Token);
        }
        catch (OperationCanceledException) when (!cancel.IsCancellationRequested) { throw new UpdateException(UpdateRefusal.Failed, "The update feed could not be fetched: the server did not answer in time."); }
        catch (HttpRequestException e) { throw new UpdateException(UpdateRefusal.Failed, "The update feed could not be fetched: " + e.Message); }
        catch (IOException e) { throw new UpdateException(UpdateRefusal.Failed, "The update feed could not be fetched: " + e.Message); }
        return UpdateFeed.Answer(UpdateFeed.Read(feed, Build.Keys), Build.Version, Architecture, Build.Feed!);
    }

    private static async Task<byte[]> ReadUpTo(Stream stream, int most, CancellationToken cancel)
    {
        using var kept = new MemoryStream();
        var buffer = new byte[16 * 1024];
        int read;
        while ((read = await stream.ReadAsync(buffer, cancel)) > 0)
        {
            if (kept.Length + read > most) throw new UpdateException(UpdateRefusal.Unreadable, "The update feed is not the file it should be.");
            kept.Write(buffer, 0, read);
        }
        return kept.ToArray();
    }

    /// <summary>Fetches the installer into %LOCALAPPDATA%\DuckDB\Updates and checks it against the feed. The answer is
    /// the file; a file that is not the one the feed describes is removed and an UpdateException thrown.</summary>
    public async Task<string> DownloadAsync(UpdateInstaller installer, IProgress<long>? progress, CancellationToken cancel)
    {
        if (!UpdateFeed.MayFetch(installer.Url, Build.Feed!)) throw new UpdateException(UpdateRefusal.WrongInstaller, "DUX does not fetch from that address.");
        var file = Path.Combine(Downloads, installer.File);
        var part = file + ".part";
        try
        {
            Directory.CreateDirectory(Downloads);
            // (Fetched before, and still the file the feed describes: not fetched again.)
            if (File.Exists(file) && IsTheFile(file, installer)) { progress?.Report(installer.Size); return file; }
            foreach (var old in Directory.GetFiles(Downloads)) File.Delete(old);
            using (var response = await client.GetAsync(installer.Url, HttpCompletionOption.ResponseHeadersRead, cancel))
            {
                if (!response.IsSuccessStatusCode) throw new UpdateException(UpdateRefusal.Failed, $"The update could not be fetched: the server answered {(int)response.StatusCode}.");
                if (!UpdateFeed.MayFetch(response.RequestMessage?.RequestUri ?? installer.Url, Build.Feed!)) throw new UpdateException(UpdateRefusal.Failed, "The update could not be fetched: the server sent DUX to an address that is not https.");
                if (response.Content.Headers.ContentLength is long length && length != installer.Size) throw Wrong(installer);
                using var stream = await response.Content.ReadAsStreamAsync(cancel);
                using var output = new FileStream(part, FileMode.Create, FileAccess.Write, FileShare.None, 1 << 16, true);
                var buffer = new byte[1 << 16];
                long total = 0;
                int read;
                while ((read = await stream.ReadAsync(buffer, cancel)) > 0)
                {
                    total += read;
                    // (More than the feed says is not the file, however it would go on.)
                    if (total > installer.Size) throw Wrong(installer);
                    await output.WriteAsync(buffer.AsMemory(0, read), cancel);
                    progress?.Report(total);
                }
            }
            if (!IsTheFile(part, installer)) throw Wrong(installer);
            File.Move(part, file, true);
            return file;
        }
        catch (UpdateException) { Remove(part); throw; }
        catch (OperationCanceledException) { Remove(part); throw; }
        catch (HttpRequestException e) { Remove(part); throw new UpdateException(UpdateRefusal.Failed, "The update could not be fetched: " + e.Message); }
        catch (IOException e) { Remove(part); throw new UpdateException(UpdateRefusal.Failed, "The update could not be fetched: " + e.Message); }
        catch (UnauthorizedAccessException e) { Remove(part); throw new UpdateException(UpdateRefusal.Failed, "The update could not be kept: " + e.Message); }
    }

    private static UpdateException Wrong(UpdateInstaller installer) =>
        new(UpdateRefusal.WrongDownload, $"What was fetched is not {installer.File} as it was released: its size or its checksum is another. Nothing was installed.");

    private static void Remove(string file) { try { File.Delete(file); } catch (Exception e) when (e is IOException or UnauthorizedAccessException) { } }

    /// <summary>Whether a file has the size and the SHA-256 the signed feed names.</summary>
    public static bool IsTheFile(string file, UpdateInstaller installer)
    {
        try
        {
            using var stream = new FileStream(file, FileMode.Open, FileAccess.Read, FileShare.Read, 1 << 16);
            if (stream.Length != installer.Size) return false;
            using var sha = SHA256.Create();
            return Convert.ToHexString(sha.ComputeHash(stream)).ToLowerInvariant() == installer.Sha256;
        }
        catch (Exception e) when (e is IOException or UnauthorizedAccessException) { return false; }
    }

    /// <summary>Removes what an earlier run fetched and did not install (or installed: this run is the new version).</summary>
    public void Tidy()
    {
        try { if (Directory.Exists(Downloads)) foreach (var file in Directory.GetFiles(Downloads)) File.Delete(file); }
        catch (Exception e) when (e is IOException or UnauthorizedAccessException) { }
    }

    // MARK: installing

    /// <summary>What waits for the app to be gone and then runs the installer. Windows Installer cannot replace a
    /// program that is running, so the app has to leave first, and something has to stay behind to start the
    /// installer: Windows' own PowerShell, with this one line and nothing written to disk. It gets what it needs
    /// in its environment, not in the line. It waits until no program runs from the app's folder (the windows
    /// were told to close; what is still there after a minute is ended), checks once more that the file is the one
    /// that was verified, runs msiexec for the account with a progress bar and no questions, and removes the
    /// file. The installer opens the new DUX itself when it is done (Windows\Installer\DUX.wxs, LaunchApp). When
    /// the installer fails, the copy that is there is opened again and told so.</summary>
    public const string Waiter =
        "$d = $env:DUX_UPDATE_DIR; $f = $env:DUX_UPDATE_FILE; $until = (Get-Date).AddSeconds(60); " +
        "function Left { @(Get-Process -ErrorAction SilentlyContinue | Where-Object { $_.Path -and $_.Path.ToLower().StartsWith($d.ToLower()) }) }; " +
        "while ((Left).Count -gt 0 -and (Get-Date) -lt $until) { Start-Sleep -Milliseconds 250 }; " +
        "Left | Stop-Process -Force -ErrorAction SilentlyContinue; Start-Sleep -Milliseconds 300; " +
        "$code = -1; " +
        "if ((Get-FileHash -LiteralPath $f -Algorithm SHA256).Hash -eq $env:DUX_UPDATE_SHA256) { " +
        "$code = (Start-Process -FilePath (Join-Path $env:SystemRoot 'System32\\msiexec.exe') -ArgumentList ('/i \"' + $f + '\" /passive /norestart') -Wait -PassThru).ExitCode }; " +
        "if ($code -eq 0 -or $code -eq 3010) { Remove-Item -LiteralPath $f -ErrorAction SilentlyContinue } " +
        "else { Start-Process -FilePath (Join-Path $d 'DUX.exe') -ArgumentList ('--update-failed=' + $code) }";

    /// <summary>The argument a copy is opened with after an installer failed: the code Windows Installer gave.</summary>
    public const string FailedArgument = "--update-failed=";

    /// <summary>Starts what installs the verified file once every window of the app is closed. The caller then
    /// closes them. Throws an UpdateException when the file is no longer the verified one, or nothing could be started.</summary>
    public void Install(string file, UpdateInstaller installer, string appFolder)
    {
        if (!IsTheFile(file, installer)) { Remove(file); throw Wrong(installer); }
        var system = Environment.GetFolderPath(Environment.SpecialFolder.System);
        var shell = Path.Combine(system, "WindowsPowerShell", "v1.0", "powershell.exe");
        if (!File.Exists(shell)) throw new UpdateException(UpdateRefusal.Failed, "The update could not be installed: Windows PowerShell, which starts the installer once DUX is closed, is not on this computer.");
        var start = new ProcessStartInfo(shell) { UseShellExecute = false, CreateNoWindow = true, WorkingDirectory = system };
        foreach (var argument in new[] { "-NoProfile", "-NonInteractive", "-WindowStyle", "Hidden", "-Command", Waiter }) start.ArgumentList.Add(argument);
        start.Environment["DUX_UPDATE_DIR"] = appFolder.TrimEnd('\\') + "\\";
        start.Environment["DUX_UPDATE_FILE"] = file;
        start.Environment["DUX_UPDATE_SHA256"] = installer.Sha256.ToUpperInvariant();
        try { using var started = Process.Start(start); }
        catch (Exception e) when (e is System.ComponentModel.Win32Exception or InvalidOperationException)
        {
            throw new UpdateException(UpdateRefusal.Failed, "The update could not be installed: " + e.Message);
        }
    }

    /// <summary>The other windows of this copy of the app (each is a program of its own): asked to close, as a
    /// person closes them.</summary>
    public static void CloseOtherWindows(string appFolder)
    {
        var own = Environment.ProcessId;
        foreach (var process in Process.GetProcessesByName("DUX"))
        {
            try
            {
                if (process.Id != own && string.Equals(Path.GetDirectoryName(process.MainModule?.FileName), appFolder.TrimEnd('\\'), StringComparison.OrdinalIgnoreCase)) process.CloseMainWindow();
            }
            catch (Exception e) when (e is System.ComponentModel.Win32Exception or InvalidOperationException) { }
            finally { process.Dispose(); }
        }
    }

    /// <summary>The folder the installer put the app in (it records it for the account), or null when the app
    /// was not installed.</summary>
    public static string? InstalledFolder()
    {
        try
        {
            using var key = Microsoft.Win32.Registry.CurrentUser.OpenSubKey(@"Software\DuckDB\DUX");
            return key?.GetValue("InstallDir") as string;
        }
        catch (Exception e) when (e is System.Security.SecurityException or IOException or UnauthorizedAccessException) { return null; }
    }

    /// <summary>Whether this program runs from the folder the installer put it in. Only such a copy updates itself:
    /// the installer replaces that folder and no other.</summary>
    public static bool IsInstalledCopy(string appFolder, string? installedFolder) =>
        installedFolder != null && string.Equals(Path.TrimEndingDirectorySeparator(Path.GetFullPath(appFolder)), Path.TrimEndingDirectorySeparator(Path.GetFullPath(installedFolder)), StringComparison.OrdinalIgnoreCase);
}
