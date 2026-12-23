// The tests of looking for updates (Windows\DUX\Updates): what a copy of the app takes for an update, and what
// it refuses. Every key here is made for the run and gone with it. And the tests of which icon the window
// gives which surface (Windows\DUX\IconChoice.cs).
//
//   dotnet run --project Windows\DUX.Tests           (scripts\build-windows.ps1 test-updates)
//
// Each test is a method below; the program says which failed and ends with 1 when one did.
using System;
using System.Collections.Generic;
using System.IO;
using System.Linq;
using System.Security.Cryptography;
using System.Text;
using System.Threading;
using Dux.Updates;

namespace Dux.Tests;

public static class Program
{
    private static readonly List<string> Failures = new();
    private static string current = "";

    private static void Check(bool condition, string what)
    {
        if (!condition) { Failures.Add($"{current}: {what}"); Console.WriteLine($"  FAILED: {what}"); }
    }

    private static void Refused(UpdateRefusal why, Action action, string what)
    {
        try { action(); Check(false, $"{what}: taken, where it must be refused ({why})"); }
        catch (UpdateException e) { Check(e.Why == why, $"{what}: refused as {e.Why}, expected {why} ({e.Message})"); }
    }

    // MARK: what the tests are made from

    private static readonly ECDsa Key = ECDsa.Create(ECCurve.NamedCurves.nistP256);
    private static readonly ECDsa OtherKey = ECDsa.Create(ECCurve.NamedCurves.nistP256);
    private static readonly IReadOnlyList<byte[]> Keys = UpdateFeed.Keys(FeedWriter.PublicKey(Key));
    private static readonly Uri Feed = new("https://example.org/releases/latest/download/" + UpdateFeed.FileName);
    private const string Base = "https://example.org/releases/download/v0.2.1/";
    private static readonly string Hash = new('a', 64);

    private static FeedInstaller Installer(string architecture, string version = "0.2.1", string? file = null, string? url = null) =>
        new(architecture, file ?? $"dux-{version}-windows-{architecture}.msi", url ?? Base.Replace("0.2.1", version) + (file ?? $"dux-{version}-windows-{architecture}.msi"), 1000, Hash, "");

    private static string Payload(string version = "0.2.1", int build = 7, params FeedInstaller[] installers) =>
        FeedWriter.Payload(version, build, "v" + version, "What is new.\n- One thing\n- Another", installers.Length > 0 ? installers : new[] { Installer("x64", version), Installer("arm64", version) });

    private static byte[] Signed(string payload, params ECDsa[] keys) =>
        FeedWriter.Feed(payload, (keys.Length > 0 ? keys : new[] { Key }).Select(key => FeedWriter.Sign(payload, key)));

    private static readonly Version Installed = new(0, 2, 0, 1);

    // MARK: the feed

    private static void AGoodFeedIsAnUpdate()
    {
        var release = UpdateFeed.Read(Signed(Payload()), Keys);
        Check(release.Version == new Version(0, 2, 1, 7) && release.AppVersion == "0.2.1" && release.Build == 7, "the version is read");
        Check(release.Notes.StartsWith("What is new."), "the notes are read");
        foreach (var architecture in UpdateFeed.Architectures)
        {
            var answer = UpdateFeed.Answer(release, Installed, architecture, Feed);
            Check(answer.Kind == UpdateAnswerKind.Newer, $"newer for {architecture}");
            Check(answer.Installer?.File == $"dux-0.2.1-windows-{architecture}.msi" && answer.Installer.Url.AbsoluteUri == Base + answer.Installer.File, $"the installer for {architecture} is the one for {architecture}");
            Check(answer.Installer?.Size == 1000 && answer.Installer.Sha256 == Hash, "size and checksum are read");
        }
        Check(release.Name(Installed) == "0.2.1", "a new version is named by its version");
    }

    private static void ATamperedFeedIsRefused()
    {
        var feed = Signed(Payload());
        var text = Encoding.UTF8.GetString(feed);
        // Another address for the installer, another checksum, another version: each is a change of the payload.
        foreach (var (from, to) in new[] { ("example.org/releases/download", "example.com/releases/download"), (Hash, new string('b', 64)), ("0.2.1.7", "0.2.9.7"), ("One thing", "One thinG") })
        {
            Check(text.Contains(from), $"the feed holds {from}");
            Refused(UpdateRefusal.WrongSignature, () => UpdateFeed.Read(Encoding.UTF8.GetBytes(text.Replace(from, to)), Keys), $"a feed with {from} changed");
        }
        // One bit of the payload, anywhere.
        var payloadAt = text.IndexOf("schema", StringComparison.Ordinal);
        var flipped = (byte[])feed.Clone();
        flipped[payloadAt + 20] ^= 0x01;
        try { UpdateFeed.Read(flipped, Keys); Check(false, "a feed with one bit flipped was taken"); }
        catch (UpdateException e) { Check(e.Why is UpdateRefusal.WrongSignature or UpdateRefusal.Unreadable, $"one bit flipped: {e.Why}"); }
        // The signature itself changed, cut short, or of another payload.
        var payload = Payload();
        var signature = Convert.FromBase64String(FeedWriter.Sign(payload, Key));
        signature[5] ^= 0x40;
        Refused(UpdateRefusal.WrongSignature, () => UpdateFeed.Read(FeedWriter.Feed(payload, new[] { Convert.ToBase64String(signature) }), Keys), "a changed signature");
        Refused(UpdateRefusal.WrongSignature, () => UpdateFeed.Read(FeedWriter.Feed(payload, new[] { Convert.ToBase64String(signature, 0, 40) }), Keys), "a short signature");
        Refused(UpdateRefusal.WrongSignature, () => UpdateFeed.Read(FeedWriter.Feed(payload, new[] { FeedWriter.Sign(Payload("0.2.2"), Key) }), Keys), "another payload's signature");
        Refused(UpdateRefusal.WrongSignature, () => UpdateFeed.Read(FeedWriter.Feed(payload, new[] { "not base64 at all" }), Keys), "a signature that is no signature");
    }

    private static void AFeedWithoutASignatureIsRefused()
    {
        var payload = Payload();
        Refused(UpdateRefusal.NotSigned, () => UpdateFeed.Read(FeedWriter.Feed(payload, Array.Empty<string>()), Keys), "no signatures");
        Refused(UpdateRefusal.NotSigned, () => UpdateFeed.Read(Encoding.UTF8.GetBytes("{\"payload\": \"{}\"}"), Keys), "no signatures at all");
        // The release itself, not wrapped: what the feed was before it was signed.
        Refused(UpdateRefusal.Unreadable, () => UpdateFeed.Read(Encoding.UTF8.GetBytes(payload), Keys), "a bare payload");
        Refused(UpdateRefusal.Unreadable, () => UpdateFeed.Read(Encoding.UTF8.GetBytes("<rss/>"), Keys), "not JSON");
        Refused(UpdateRefusal.Unreadable, () => UpdateFeed.Read(Array.Empty<byte>(), Keys), "nothing");
        Refused(UpdateRefusal.Unreadable, () => UpdateFeed.Read(new byte[UpdateFeed.MaxBytes + 1], Keys), "too large");
    }

    private static void AFeedSignedWithAnotherKeyIsRefused()
    {
        Refused(UpdateRefusal.WrongSignature, () => UpdateFeed.Read(Signed(Payload(), OtherKey), Keys), "signed with another key");
        // A signature of the payload alone, without what says it is a feed's, is not a feed's signature.
        var payload = Payload();
        var bare = Convert.ToBase64String(Key.SignData(Encoding.UTF8.GetBytes(payload), HashAlgorithmName.SHA256, DSASignatureFormat.IeeeP1363FixedFieldConcatenation));
        Refused(UpdateRefusal.WrongSignature, () => UpdateFeed.Read(FeedWriter.Feed(payload, new[] { bare }), Keys), "a signature of the payload alone");
        // A build without a key takes nothing, however well it is signed.
        Refused(UpdateRefusal.NoKey, () => UpdateFeed.Read(Signed(Payload()), UpdateFeed.Keys("")), "no key in the app");
        Check(UpdateFeed.Keys("AAAA, not-a-key,").Count == 0, "what is not a key is not one");
        using var larger = ECDsa.Create(ECCurve.NamedCurves.nistP384);
        Check(UpdateFeed.Keys(FeedWriter.PublicKey(larger)).Count == 0, "a key of another curve is not one");
    }

    private static void TheKeyCanBeChanged()
    {
        var both = UpdateFeed.Keys(FeedWriter.PublicKey(Key) + "," + FeedWriter.PublicKey(OtherKey));
        Check(both.Count == 2, "two keys in a build");
        var feed = Signed(Payload(), Key, OtherKey);
        Check(UpdateFeed.Read(feed, Keys).AppVersion == "0.2.1", "an app with the old key reads a feed signed with both");
        Check(UpdateFeed.Read(feed, UpdateFeed.Keys(FeedWriter.PublicKey(OtherKey))).AppVersion == "0.2.1", "an app with the new key reads it too");
        Check(UpdateFeed.Read(Signed(Payload(), OtherKey), both).AppVersion == "0.2.1", "an app with both keys reads a feed signed with the new one");
    }

    private static void AnOlderReleaseIsNeverOffered()
    {
        // Signed with the right key, and still not an update: an old feed served again changes nothing.
        foreach (var (version, build) in new[] { ("0.2.0", 1), ("0.2.0", 0), ("0.1.9", 99), ("0.0.1", 500) })
        {
            var answer = UpdateFeed.Answer(UpdateFeed.Read(Signed(Payload(version, build)), Keys), Installed, "x64", Feed);
            Check(answer.Kind == UpdateAnswerKind.Current && answer.Installer == null, $"{version}.{build} is not an update of {Installed}");
        }
        var next = UpdateFeed.Answer(UpdateFeed.Read(Signed(Payload("0.2.0", 2)), Keys), Installed, "x64", Feed);
        Check(next.Kind == UpdateAnswerKind.Newer, "the next build of the same version is an update");
        Check(next.Release.Name(Installed) == "0.2.0 (build 2)", "and is named with its build");
        // (A preview, 0.2.0 build 1, is offered the first release for Windows, whatever its build number is.)
        foreach (var build in new[] { 35, 1, 0 })
            Check(UpdateFeed.Answer(UpdateFeed.Read(Signed(Payload("0.4.0", build)), Keys), Installed, "x64", Feed).Kind == UpdateAnswerKind.Newer, $"0.4.0 (build {build}) is an update of {Installed}");
        // (Number by number: 0.10.0 is above 0.9.0.)
        Check(UpdateFeed.Answer(UpdateFeed.Read(Signed(Payload("0.10.0", 1)), Keys), new Version(0, 9, 0, 40), "x64", Feed).Kind == UpdateAnswerKind.Newer, "0.10.0 is above 0.9.0");
    }

    private static void AnInstallerForAnotherProcessorIsNotOffered()
    {
        // A release with an installer for ARM only is no update for a PC with an Intel or AMD processor.
        var armOnly = UpdateFeed.Read(Signed(Payload("0.2.1", 7, Installer("arm64"))), Keys);
        Check(UpdateFeed.Answer(armOnly, Installed, "x64", Feed).Kind == UpdateAnswerKind.NotForThisComputer, "arm64 alone is nothing for x64");
        Check(UpdateFeed.Answer(armOnly, Installed, "arm64", Feed).Kind == UpdateAnswerKind.Newer, "and is an update for arm64");
        // The installer for ARM filed under x64 (and the other way round) is refused, signed or not.
        Refused(UpdateRefusal.WrongInstaller, () => UpdateFeed.Read(Signed(Payload("0.2.1", 7, Installer("x64", file: "dux-0.2.1-windows-arm64.msi"))), Keys), "the arm64 installer under x64");
        Refused(UpdateRefusal.WrongInstaller, () => UpdateFeed.Read(Signed(Payload("0.2.1", 7, Installer("arm64", file: "dux-0.2.1-windows-x64.msi"))), Keys), "the x64 installer under arm64");
        // A right name with an address that leads to another file.
        Refused(UpdateRefusal.WrongInstaller, () => UpdateFeed.Read(Signed(Payload("0.2.1", 7, Installer("x64", url: Base + "dux-0.2.1-windows-arm64.msi"))), Keys), "an address of the other installer");
        Refused(UpdateRefusal.WrongInstaller, () => UpdateFeed.Read(Signed(Payload("0.2.1", 7, Installer("x64", file: "dux-0.2.0-windows-x64.msi"))), Keys), "another version's installer");
        Refused(UpdateRefusal.WrongInstaller, () => UpdateFeed.Read(Signed(Payload("0.2.1", 7, Installer("x64", file: "setup.exe"))), Keys), "a file that is no installer of dux");
    }

    private static void OnlyHttpsIsFetched()
    {
        var plain = UpdateFeed.Read(Signed(Payload("0.2.1", 7, Installer("x64", url: "http://example.org/dux-0.2.1-windows-x64.msi"))), Keys);
        Refused(UpdateRefusal.WrongInstaller, () => UpdateFeed.Answer(plain, Installed, "x64", Feed), "an installer over http");
        var local = UpdateFeed.Read(Signed(Payload("0.2.1", 7, Installer("x64", url: "http://127.0.0.1:8000/dux-0.2.1-windows-x64.msi"))), Keys);
        Refused(UpdateRefusal.WrongInstaller, () => UpdateFeed.Answer(local, Installed, "x64", Feed), "an installer from this computer, for an app whose feed is not");
        Check(UpdateFeed.Answer(local, Installed, "x64", new Uri("http://127.0.0.1:8000/" + UpdateFeed.FileName)).Kind == UpdateAnswerKind.Newer, "a build that asks this computer for its feed fetches from it");
        Check(UpdateFeed.Address("https://example.org/feed.json") != null && UpdateFeed.Address("http://127.0.0.1:9/feed.json") != null, "https and this computer are feed addresses");
        Check(UpdateFeed.Address("http://example.org/feed.json") == null && UpdateFeed.Address("") == null && UpdateFeed.Address("file:///c:/feed.json") == null && UpdateFeed.Address("http://localhost.example.org/f") == null, "nothing else is");
    }

    private static void AnotherAppsFeedIsRefused()
    {
        string With(string from, string to) { var payload = Payload(); Check(payload.Contains(from), $"the payload holds {from}"); return payload.Replace(from, to); }
        Refused(UpdateRefusal.NotThisApp, () => UpdateFeed.Read(Signed(With("\"app\":\"DUX\"", "\"app\":\"Other\"")), Keys), "another app");
        Refused(UpdateRefusal.NotThisApp, () => UpdateFeed.Read(Signed(With("\"platform\":\"windows\"", "\"platform\":\"macos\"")), Keys), "another platform");
        Refused(UpdateRefusal.NotThisApp, () => UpdateFeed.Read(Signed(With("\"schema\":2", "\"schema\":3")), Keys), "another schema");
        Refused(UpdateRefusal.NotThisApp, () => UpdateFeed.Read(Signed(With("\"version\":\"0.2.1.7\"", "\"version\":\"9.9\"")), Keys), "a version that is none");
        Refused(UpdateRefusal.NotThisApp, () => UpdateFeed.Read(Signed(With("\"version\":\"0.2.1.7\"", "\"version\":\"0.3.0.7\"")), Keys), "a version that is not the app version's");
        Refused(UpdateRefusal.NotThisApp, () => UpdateFeed.Read(Signed("[1, 2]"), Keys), "a signed list");
        Refused(UpdateRefusal.NotThisApp, () => UpdateFeed.Read(Signed("not json"), Keys), "a signed text");
        Refused(UpdateRefusal.NotThisApp, () => UpdateFeed.Read(Signed(With(Hash, "ABC")), Keys), "a checksum that is none");
    }

    // MARK: the download, against a server on this computer

    private static void WithServer(Action<LocalServer, Updater, string> body, Version? installed = null)
    {
        var folder = Path.Combine(Path.GetTempPath(), "dux-update-tests-" + Guid.NewGuid().ToString("N"));
        var served = Path.Combine(folder, "served");
        Directory.CreateDirectory(served);
        try
        {
            using var server = new LocalServer(served);
            var feed = new Uri($"http://127.0.0.1:{server.Port}/{UpdateFeed.FileName}");
            body(server, new Updater(new UpdateBuild(feed, Keys, installed ?? Installed), "x64", Path.Combine(folder, "state")), served);
        }
        finally { try { Directory.Delete(folder, true); } catch (IOException) { } }
    }

    /// <summary>Puts a release on the server: the installer (any bytes will do: it is never run here) and its signed feed.</summary>
    private static byte[] Release(LocalServer server, string served, string version = "0.2.1", int build = 7)
    {
        var bytes = new byte[300_000];
        new Random(7).NextBytes(bytes);
        var name = $"dux-{version}-windows-x64.msi";
        File.WriteAllBytes(Path.Combine(served, name), bytes);
        var installer = new FeedInstaller("x64", name, $"http://127.0.0.1:{server.Port}/{name}", bytes.Length, FeedWriter.Sha256Of(Path.Combine(served, name)), "");
        File.WriteAllBytes(Path.Combine(served, UpdateFeed.FileName), Signed(FeedWriter.Payload(version, build, "v" + version, "Notes.", new[] { installer })));
        return bytes;
    }

    private static void AnUpdateIsFoundAndFetched()
    {
        WithServer((server, updater, served) =>
        {
            var bytes = Release(server, served);
            var answer = updater.CheckAsync(CancellationToken.None).GetAwaiter().GetResult();
            Check(answer.Kind == UpdateAnswerKind.Newer && answer.Installer != null, "the update is found");
            long seen = 0;
            var file = updater.DownloadAsync(answer.Installer!, new Reporter(n => seen = Math.Max(seen, n)), CancellationToken.None).GetAwaiter().GetResult();
            Check(File.ReadAllBytes(file).SequenceEqual(bytes), "the fetched file is the released one");
            Check(seen == bytes.Length, "progress went to the end");
            Check(Updater.IsTheFile(file, answer.Installer!), "and it is the file the feed describes");
            var requests = server.Requests.Count;
            updater.DownloadAsync(answer.Installer!, null, CancellationToken.None).GetAwaiter().GetResult();
            Check(server.Requests.Count == requests, "a file that is there and right is not fetched again");
            updater.Tidy();
            Check(!File.Exists(file), "tidying removes it");
        });
    }

    private sealed class Reporter : IProgress<long>
    {
        private readonly Action<long> action;
        public Reporter(Action<long> action) { this.action = action; }
        public void Report(long value) => action(value);
    }

    private static void ATamperedDownloadIsRefused()
    {
        WithServer((server, updater, served) =>
        {
            var bytes = Release(server, served);
            var answer = updater.CheckAsync(CancellationToken.None).GetAwaiter().GetResult();
            var name = Path.Combine(served, answer.Installer!.File);
            var kept = Path.Combine(updater.Folder, "Updates");
            // One byte changed, the size the same.
            var changed = (byte[])bytes.Clone();
            changed[1234] ^= 0x01;
            File.WriteAllBytes(name, changed);
            Refused(UpdateRefusal.WrongDownload, () => updater.DownloadAsync(answer.Installer, null, CancellationToken.None).GetAwaiter().GetResult(), "an installer with one byte changed");
            Check(!Directory.Exists(kept) || Directory.GetFiles(kept).Length == 0, "nothing of it is kept");
            // Longer, shorter, and another file altogether.
            File.WriteAllBytes(name, bytes.Concat(new byte[] { 0 }).ToArray());
            Refused(UpdateRefusal.WrongDownload, () => updater.DownloadAsync(answer.Installer, null, CancellationToken.None).GetAwaiter().GetResult(), "a longer file");
            File.WriteAllBytes(name, bytes.Take(1000).ToArray());
            Refused(UpdateRefusal.WrongDownload, () => updater.DownloadAsync(answer.Installer, null, CancellationToken.None).GetAwaiter().GetResult(), "a shorter file");
            Check(!Directory.Exists(kept) || Directory.GetFiles(kept).Length == 0, "nothing is kept");
            // The right file again: taken. Then changed where it was kept, before it is installed: refused there too.
            File.WriteAllBytes(name, bytes);
            var file = updater.DownloadAsync(answer.Installer, null, CancellationToken.None).GetAwaiter().GetResult();
            File.WriteAllBytes(file, changed);
            Check(!Updater.IsTheFile(file, answer.Installer), "a kept file that was changed is not the file");
            Refused(UpdateRefusal.WrongDownload, () => updater.Install(file, answer.Installer, Path.Combine(updater.Folder, "nowhere")), "installing a changed file");
            Check(!File.Exists(file), "and it is removed");
        });
    }

    private static void ATamperedFeedIsRefusedOverTheNetwork()
    {
        WithServer((server, updater, served) =>
        {
            Release(server, served);
            var feed = Path.Combine(served, UpdateFeed.FileName);
            File.WriteAllText(feed, File.ReadAllText(feed).Replace("0.2.1.7", "0.2.1.8"));
            Refused(UpdateRefusal.WrongSignature, () => updater.CheckAsync(CancellationToken.None).GetAwaiter().GetResult(), "a changed feed");
            File.WriteAllBytes(feed, Signed(Payload(), OtherKey));
            Refused(UpdateRefusal.WrongSignature, () => updater.CheckAsync(CancellationToken.None).GetAwaiter().GetResult(), "a feed signed with another key");
            File.Delete(feed);
            Refused(UpdateRefusal.Failed, () => updater.CheckAsync(CancellationToken.None).GetAwaiter().GetResult(), "no feed");
        });
        // A build without a key asks nobody.
        WithServer((server, _, served) =>
        {
            Release(server, served);
            var off = new Updater(new UpdateBuild(new Uri($"http://127.0.0.1:{server.Port}/{UpdateFeed.FileName}"), UpdateFeed.Keys(""), Installed), "x64", Path.Combine(served, "..", "state"));
            Refused(UpdateRefusal.NoKey, () => off.CheckAsync(CancellationToken.None).GetAwaiter().GetResult(), "a build without a key");
            Check(server.Requests.Count == 0, "and sends nothing");
        });
    }

    private static void ACheckSaysWhoAsksAndNothingElse()
    {
        WithServer((server, updater, served) =>
        {
            Release(server, served);
            var answer = updater.CheckAsync(CancellationToken.None).GetAwaiter().GetResult();
            updater.DownloadAsync(answer.Installer!, null, CancellationToken.None).GetAwaiter().GetResult();
            Check(server.Requests.Count == 2, "one request for the feed and one for the installer");
            foreach (var request in server.Requests)
            {
                Check(request[0] == $"GET /{UpdateFeed.FileName} HTTP/1.1" || request[0] == "GET /dux-0.2.1-windows-x64.msi HTTP/1.1", $"a plain request for the file: {request[0]}");
                var headers = request.Skip(1).Select(line => line.Split(':', 2)).ToDictionary(pair => pair[0].Trim().ToLowerInvariant(), pair => pair[1].Trim());
                Check(headers.Keys.OrderBy(k => k).SequenceEqual(new[] { "host", "user-agent" }), $"the request's headers are the host and who asks: {string.Join(", ", headers.Keys)}");
                Check(headers.GetValueOrDefault("user-agent") == "dux/0.2.0", $"who asks is the app and its version: {headers.GetValueOrDefault("user-agent")}");
            }
        });
    }

    // MARK: when, and where

    private static void ItLooksAboutOnceADay()
    {
        var now = new DateTime(2026, 12, 14, 12, 0, 0, DateTimeKind.Utc);
        Check(new UpdateSettings().IsDue(now), "a copy that never looked looks");
        Check(!new UpdateSettings { LastCheck = now.AddHours(-23) }.IsDue(now), "not again within a day");
        Check(new UpdateSettings { LastCheck = now.AddHours(-25) }.IsDue(now), "again after a day");
        Check(!new UpdateSettings { Automatic = false }.IsDue(now) && !new UpdateSettings { Automatic = false, LastCheck = now.AddDays(-30) }.IsDue(now), "never by itself when that is switched off");
        Check(new UpdateSettings { LastCheck = now.AddDays(3) }.IsDue(now), "a last time in the future does not stop it");
        var folder = Path.Combine(Path.GetTempPath(), "dux-update-tests-" + Guid.NewGuid().ToString("N"));
        try
        {
            Check(UpdateSettings.Load(folder).Automatic && UpdateSettings.Load(folder).Skipped == "", "without a file: on, nothing skipped");
            new UpdateSettings { Automatic = false, LastCheck = now, Skipped = "0.2.1.7" }.Save(folder);
            var read = UpdateSettings.Load(folder);
            Check(!read.Automatic && read.Skipped == "0.2.1.7" && read.LastCheck == now, "what was saved is read");
            File.WriteAllText(Path.Combine(folder, "updates.json"), "{ not json");
            Check(UpdateSettings.Load(folder).Automatic, "a file that cannot be read is as no file");
        }
        finally { try { Directory.Delete(folder, true); } catch (IOException) { } }
    }

    private static void OnlyAnInstalledCopyUpdatesItself()
    {
        Check(Updater.IsInstalledCopy(@"C:\Users\someone\AppData\Local\Programs\DUX\", @"c:\users\someone\appdata\local\programs\dux"), "the installed folder, however it is written");
        Check(!Updater.IsInstalledCopy(@"D:\src\dux\build\windows\DUX", @"C:\Users\someone\AppData\Local\Programs\DUX\"), "a build folder is not it");
        Check(!Updater.IsInstalledCopy(@"D:\src\dux\build\windows\DUX", null), "nothing installed");
        Check(!new UpdateBuild(null, Keys, Installed).IsOn && !new UpdateBuild(Feed, UpdateFeed.Keys(""), Installed).IsOn && new UpdateBuild(Feed, Keys, Installed).IsOn, "a build needs a feed and a key");
    }

    private static void TheWaiterInstallsOnlyTheVerifiedFile()
    {
        // The one line that stays behind: it names no file and no folder itself, takes them from its environment,
        // checks the file again, and runs Windows' own msiexec for the account.
        Check(Updater.Waiter.Contains("Get-FileHash") && Updater.Waiter.Contains("$env:DUX_UPDATE_SHA256"), "the file is checked again before it is run");
        Check(Updater.Waiter.Contains("System32\\msiexec.exe") && Updater.Waiter.Contains("/passive"), "msiexec, with a progress bar and no questions");
        Check(!Updater.Waiter.Contains("C:\\") && !Updater.Waiter.Contains("http"), "no path and no address in the line");
        Check(Updater.Waiter.Contains(Updater.FailedArgument), "a failure is told to the copy that is there");
    }

    // MARK: the window's icons (Windows\DUX\IconChoice.cs)

    private static void TheTaskbarsIconFollowsWindowsMode()
    {
        Check(IconChoice.ForTaskbar(1, false) == IconVariant.Light, "a light taskbar gets the dark disc");
        Check(IconChoice.ForTaskbar(0, false) == IconVariant.Dark, "a dark taskbar gets the yellow disc");
        Check(IconChoice.ForTaskbar(null, false) == IconVariant.Both, "a system without the setting gets the icon for every surface");
        Check(IconChoice.ForTaskbar(1, true) == IconVariant.Both && IconChoice.ForTaskbar(0, true) == IconVariant.Both, "high contrast gets the icon for every surface");
    }

    private static void TheTitleBarsIconFollowsTheWindow()
    {
        Check(IconChoice.ForTitleBar(false, false) == IconVariant.Light, "a light window gets the dark disc");
        Check(IconChoice.ForTitleBar(true, false) == IconVariant.Dark, "a dark window gets the yellow disc");
        Check(IconChoice.ForTitleBar(false, true) == IconVariant.Both && IconChoice.ForTitleBar(true, true) == IconVariant.Both, "high contrast gets the icon for every surface");
    }

    private static void TheTwoModesChooseApart()
    {
        // Windows dark with light apps (what Windows calls "Custom"), and the other way round.
        Check(IconChoice.ForTaskbar(0, false) == IconVariant.Dark && IconChoice.ForTitleBar(false, false) == IconVariant.Light, "a dark taskbar under a light window");
        Check(IconChoice.ForTaskbar(1, false) == IconVariant.Light && IconChoice.ForTitleBar(true, false) == IconVariant.Dark, "a light taskbar under a dark window");
    }

    private static void EveryIconIsAFileWithThePicturesWindowsAsksFor()
    {
        var names = new[] { IconVariant.Light, IconVariant.Dark, IconVariant.Both }.Select(IconChoice.FileName).ToArray();
        Check(names.Distinct().Count() == 3, "three icons, three files");
        Check(IconChoice.FileName(IconVariant.Both) == "DUX.ico", "the icon for every surface is the program's own (the installer and the shortcut name it)");
        var contents = new List<byte[]>();
        foreach (var name in names)
        {
            var path = Path.Combine(AppContext.BaseDirectory, "Assets", name);
            Check(File.Exists(path), $"{name} is there");
            if (!File.Exists(path)) continue;
            var file = File.ReadAllBytes(path);
            contents.Add(file);
            foreach (var pixels in new[] { 16, 20, 24, 30, 32, 36, 40, 48, 60, 64, 72, 80, 96, 256 })
                Check(IconChoice.Picture(file, pixels)?.Pixels == pixels, $"{name} has a picture of {pixels} pixels");
            Check(IconChoice.Picture(file, 17)?.Pixels == 20, $"{name}: between two sizes, the larger one");
            Check(IconChoice.Picture(file, 400)?.Pixels == 256, $"{name}: above the largest, the largest");
            Check(IconChoice.Picture(file, 1)?.Pixels == 16, $"{name}: below the smallest, the smallest");
        }
        Check(contents.Count == 3 && !contents[0].SequenceEqual(contents[1]) && !contents[0].SequenceEqual(contents[2]) && !contents[1].SequenceEqual(contents[2]), "the three files are three pictures");
    }

    private static void WhatIsNotAnIconFileHasNoPicture()
    {
        Check(IconChoice.Picture(Array.Empty<byte>(), 16) == null, "an empty file");
        Check(IconChoice.Picture(Encoding.ASCII.GetBytes("This is not an icon file."), 16) == null, "a text");
        var path = Path.Combine(AppContext.BaseDirectory, "Assets", "DUX.ico");
        if (!File.Exists(path)) { Check(false, "DUX.ico is there"); return; }
        var file = File.ReadAllBytes(path);
        Check(IconChoice.Picture(file.AsSpan(0, file.Length / 2), 16) == null, "half an icon file");
        Check(IconChoice.Picture(file.AsSpan(0, 40), 16) == null, "an icon file's first bytes");
    }

    private static void TheTitleBarsPictureIsAsLargeAsTheScreensScaleAsks()
    {
        Check(IconChoice.TitlePixels(1) == 16 && IconChoice.TitlePixels(1.25) == 20 && IconChoice.TitlePixels(1.5) == 24 && IconChoice.TitlePixels(2) == 32 && IconChoice.TitlePixels(3) == 48, "16 units at the usual scales");
        Check(IconChoice.TitlePixels(0) == 16 && IconChoice.TitlePixels(0.5) == 16, "never less than 16 pixels");
    }

    private static void ASettingThatChangesIsLookedAt()
    {
        Check(IconChoice.MayChangeTheIcon(0x001A), "WM_SETTINGCHANGE: the two modes, high contrast");
        Check(IconChoice.MayChangeTheIcon(0x0015) && IconChoice.MayChangeTheIcon(0x031A), "the system's colours, its theme");
        Check(IconChoice.MayChangeTheIcon(0x02E0), "another scale");
        Check(!IconChoice.MayChangeTheIcon(0x000F) && !IconChoice.MayChangeTheIcon(0x0200) && !IconChoice.MayChangeTheIcon(0x0024), "not painting, the pointer, or the window's size");
    }

    public static int Main()
    {
        var tests = new (string Name, Action Run)[]
        {
            (nameof(AGoodFeedIsAnUpdate), AGoodFeedIsAnUpdate),
            (nameof(ATamperedFeedIsRefused), ATamperedFeedIsRefused),
            (nameof(AFeedWithoutASignatureIsRefused), AFeedWithoutASignatureIsRefused),
            (nameof(AFeedSignedWithAnotherKeyIsRefused), AFeedSignedWithAnotherKeyIsRefused),
            (nameof(TheKeyCanBeChanged), TheKeyCanBeChanged),
            (nameof(AnOlderReleaseIsNeverOffered), AnOlderReleaseIsNeverOffered),
            (nameof(AnInstallerForAnotherProcessorIsNotOffered), AnInstallerForAnotherProcessorIsNotOffered),
            (nameof(OnlyHttpsIsFetched), OnlyHttpsIsFetched),
            (nameof(AnotherAppsFeedIsRefused), AnotherAppsFeedIsRefused),
            (nameof(AnUpdateIsFoundAndFetched), AnUpdateIsFoundAndFetched),
            (nameof(ATamperedDownloadIsRefused), ATamperedDownloadIsRefused),
            (nameof(ATamperedFeedIsRefusedOverTheNetwork), ATamperedFeedIsRefusedOverTheNetwork),
            (nameof(ACheckSaysWhoAsksAndNothingElse), ACheckSaysWhoAsksAndNothingElse),
            (nameof(ItLooksAboutOnceADay), ItLooksAboutOnceADay),
            (nameof(OnlyAnInstalledCopyUpdatesItself), OnlyAnInstalledCopyUpdatesItself),
            (nameof(TheWaiterInstallsOnlyTheVerifiedFile), TheWaiterInstallsOnlyTheVerifiedFile),
            (nameof(TheTaskbarsIconFollowsWindowsMode), TheTaskbarsIconFollowsWindowsMode),
            (nameof(TheTitleBarsIconFollowsTheWindow), TheTitleBarsIconFollowsTheWindow),
            (nameof(TheTwoModesChooseApart), TheTwoModesChooseApart),
            (nameof(EveryIconIsAFileWithThePicturesWindowsAsksFor), EveryIconIsAFileWithThePicturesWindowsAsksFor),
            (nameof(WhatIsNotAnIconFileHasNoPicture), WhatIsNotAnIconFileHasNoPicture),
            (nameof(TheTitleBarsPictureIsAsLargeAsTheScreensScaleAsks), TheTitleBarsPictureIsAsLargeAsTheScreensScaleAsks),
            (nameof(ASettingThatChangesIsLookedAt), ASettingThatChangesIsLookedAt),
        };
        foreach (var (name, run) in tests)
        {
            current = name;
            var before = Failures.Count;
            try { run(); }
            catch (Exception e) { Check(false, $"threw {e.GetType().Name}: {e.Message}"); }
            Console.WriteLine($"{(Failures.Count == before ? "passed" : "FAILED")}  {name}");
        }
        Console.WriteLine(Failures.Count == 0 ? $"all {tests.Length} tests passed" : $"{Failures.Count} checks failed in {Failures.Select(f => f.Split(':')[0]).Distinct().Count()} of {tests.Length} tests");
        return Failures.Count == 0 ? 0 : 1;
    }
}
