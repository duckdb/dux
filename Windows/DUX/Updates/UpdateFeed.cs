// The update feed of DUX for Windows: one small file, dux-update-windows.json, on the newest release. It says
// which version is the newest and where its installer for each kind of processor is, with the installer's size
// and SHA-256. The app trusts none of it for where it came from: the feed carries a signature, made at release
// time with a private key that is nowhere in this repository, and the app checks it against the public key it
// was built with before it reads a word of it. The installer is then checked against the size and the SHA-256
// the signed feed names, so a file that is not the released one is never run.
//
//   { "schema": 1, "app": "DUX", "version": …, "installers": { … },          for release tools: see below
//     "payload": "<the release, as JSON text>", "signatures": ["<base64>"] }  for the app
//
// The app reads `payload` and `signatures` and nothing else of the file. The other members are what the feed
// was before it was signed ("schema": 1), a copy of the payload's version and files for the scripts that put a
// release together (release\publish-github-windows.sh); nothing that is installed is decided by them.
//
// A signature is ECDSA with the curve P-256 over SHA-256 (r and s, 32 bytes each), of the bytes of `Context`
// followed by the payload's text exactly as it stands in the file (UTF-8). The payload is a text inside the file
// and not an object of it, so that what was signed is what is read, byte for byte. Windows and .NET check such a
// signature themselves; there is no code for it here and no library for it beside the app. More than one
// signature, and more than one key in the app, are for changing the key: a feed signed with the old and the new
// key is read by apps that have either.
//
// The payload:
//
//   { "schema": 2, "app": "DUX", "platform": "windows",
//     "version": "0.2.1.7", "app_version": "0.2.1", "build": 7, "tag": "v0.2.1",
//     "notes": "what is new, as plain text",
//     "installers": { "x64":   { "file": "DUX-0.2.1-windows-x64.msi", "url": "https://…/DUX-0.2.1-windows-x64.msi",
//                                "size": 135131774, "sha256": "…", "signer": "…" },
//                     "arm64": { … } } }
//
// `version` is what is compared: four numbers, the app's version and the number of its build. Nothing but .NET is
// used here, and nothing of the window: the tool that writes the feed (Windows\UpdateFeed) and the tests
// (Windows\DUX.Tests) are built from this same file.
using System;
using System.Collections.Generic;
using System.Linq;
using System.Security.Cryptography;
using System.Text;
using System.Text.Json;
using System.Text.RegularExpressions;

namespace Dux.Updates;

/// <summary>Why a feed, or a download, is not taken.</summary>
public enum UpdateRefusal
{
    /// <summary>The app was built without a key, or without a feed's address: it takes nothing.</summary>
    NoKey,
    /// <summary>The feed is not the file described above, or too large to be one.</summary>
    Unreadable,
    /// <summary>The feed carries no signature.</summary>
    NotSigned,
    /// <summary>No signature of the feed is one of the app's keys over this payload: the feed was changed, or signed by another key.</summary>
    WrongSignature,
    /// <summary>Signed, but not a release of DUX for Windows in the form this app reads.</summary>
    NotThisApp,
    /// <summary>The installer named for this kind of processor is not one for it, or is not at an address the app fetches from.</summary>
    WrongInstaller,
    /// <summary>The downloaded file is not the one the feed describes.</summary>
    WrongDownload,
    /// <summary>The network, or the disk.</summary>
    Failed,
}

public sealed class UpdateException : Exception
{
    public UpdateRefusal Why { get; }
    public UpdateException(UpdateRefusal why, string message) : base(message) { Why = why; }
}

/// <summary>The installer for one kind of processor, as the signed feed describes it.</summary>
public sealed record UpdateInstaller(string Architecture, string File, Uri Url, long Size, string Sha256);

/// <summary>The release a signed feed describes.</summary>
public sealed record UpdateRelease(Version Version, string AppVersion, int Build, string Notes, IReadOnlyDictionary<string, UpdateInstaller> Installers)
{
    /// <summary>"0.2.1", and the build with it when that is all that tells it from `than`: "0.2.0 (build 2)".</summary>
    public string Name(Version than) => UpdateFeed.Name(Version, than);
}

public enum UpdateAnswerKind
{
    /// <summary>The feed's release is newer than this copy, and has an installer for this computer.</summary>
    Newer,
    /// <summary>This copy is the feed's release, or a newer one. An older release is never offered.</summary>
    Current,
    /// <summary>The feed's release is newer but has no installer for this kind of processor.</summary>
    NotForThisComputer,
}

public sealed record UpdateAnswer(UpdateAnswerKind Kind, UpdateRelease Release, UpdateInstaller? Installer);

public static class UpdateFeed
{
    /// <summary>The feed's name on a release.</summary>
    public const string FileName = "dux-update-windows.json";
    public const int Schema = 2;
    /// <summary>A feed is a few thousand bytes; what is larger is not read.</summary>
    public const int MaxBytes = 256 * 1024;
    public const int MaxNotes = 20000;
    public const long MaxInstallerBytes = 4L * 1024 * 1024 * 1024;
    public static readonly string[] Architectures = { "x64", "arm64" };
    /// <summary>What a signature is over, before the payload: a signature of a feed is a signature of nothing else.</summary>
    private static readonly byte[] Context = Encoding.ASCII.GetBytes("DUX for Windows, update feed, schema 2\n");

    private static readonly Regex VersionForm = new(@"^(0|[1-9][0-9]{0,5})\.(0|[1-9][0-9]{0,5})\.(0|[1-9][0-9]{0,5})\.(0|[1-9][0-9]{0,5})$", RegexOptions.CultureInvariant);
    private static readonly Regex HashForm = new("^[0-9a-f]{64}$", RegexOptions.CultureInvariant);

    /// <summary>The bytes a signature of this payload is over.</summary>
    public static byte[] Signed(string payload) => Context.Concat(Encoding.UTF8.GetBytes(payload)).ToArray();

    /// <summary>The public keys in a build's setting: each the base64 of a P-256 key as X.509 writes one
    /// (SubjectPublicKeyInfo, 91 bytes), with commas between them. What is not such a key is not in the answer.</summary>
    public static IReadOnlyList<byte[]> Keys(string? setting)
    {
        var keys = new List<byte[]>();
        foreach (var part in (setting ?? "").Split(new[] { ',', ' ', '\n', '\r', '\t' }, StringSplitOptions.RemoveEmptyEntries))
        {
            try
            {
                var bytes = Convert.FromBase64String(part);
                using var key = ECDsa.Create();
                key.ImportSubjectPublicKeyInfo(bytes, out var read);
                if (read == bytes.Length && key.KeySize == 256) keys.Add(bytes);
            }
            catch (Exception e) when (e is FormatException or CryptographicException) { }
        }
        return keys;
    }

    /// <summary>Whether `signature` (base64) is a signature of `payload` by `key`.</summary>
    public static bool IsSignedBy(string payload, string signature, byte[] key)
    {
        try
        {
            var bytes = Convert.FromBase64String(signature);
            if (bytes.Length != 64) return false;
            using var ecdsa = ECDsa.Create();
            ecdsa.ImportSubjectPublicKeyInfo(key, out _);
            return ecdsa.KeySize == 256 && ecdsa.VerifyData(Signed(payload), bytes, HashAlgorithmName.SHA256, DSASignatureFormat.IeeeP1363FixedFieldConcatenation);
        }
        catch (Exception e) when (e is FormatException or CryptographicException) { return false; }
    }

    /// <summary>The release in a feed, after its signature was checked against the app's keys. Throws an
    /// UpdateException for a feed that is not signed by one of them, or is not a feed.</summary>
    public static UpdateRelease Read(byte[] feed, IReadOnlyList<byte[]> keys)
    {
        if (keys.Count == 0) throw new UpdateException(UpdateRefusal.NoKey, "This build of DUX has no key to check updates against.");
        if (feed.Length == 0 || feed.Length > MaxBytes) throw new UpdateException(UpdateRefusal.Unreadable, "The update feed is not the file it should be.");
        string payload;
        var signatures = new List<string>();
        try
        {
            using var document = JsonDocument.Parse(feed);
            var root = document.RootElement;
            if (root.ValueKind != JsonValueKind.Object || !root.TryGetProperty("payload", out var text) || text.ValueKind != JsonValueKind.String)
                throw new UpdateException(UpdateRefusal.Unreadable, "The update feed is not the file it should be.");
            payload = text.GetString() ?? "";
            if (root.TryGetProperty("signatures", out var list) && list.ValueKind == JsonValueKind.Array)
                foreach (var one in list.EnumerateArray().Take(8))
                    if (one.ValueKind == JsonValueKind.String) signatures.Add(one.GetString() ?? "");
        }
        catch (JsonException) { throw new UpdateException(UpdateRefusal.Unreadable, "The update feed is not the file it should be."); }
        if (signatures.Count == 0) throw new UpdateException(UpdateRefusal.NotSigned, "The update feed is not signed.");
        if (!signatures.Any(signature => keys.Any(key => IsSignedBy(payload, signature, key))))
            throw new UpdateException(UpdateRefusal.WrongSignature, "The update feed's signature is not from DUX's key.");
        // From here on the payload is what the release step signed.
        try { return Release(payload); }
        catch (JsonException) { throw new UpdateException(UpdateRefusal.NotThisApp, "The update feed is signed, but it is not one this version of DUX reads."); }
    }

    private static UpdateRelease Release(string payload)
    {
        UpdateException Not(string what) => new(UpdateRefusal.NotThisApp, "The update feed is signed, but it is not one this version of DUX reads (" + what + ").");
        using var document = JsonDocument.Parse(payload);
        var root = document.RootElement;
        if (root.ValueKind != JsonValueKind.Object) throw Not("no release");
        if (Number(root, "schema") != Schema) throw Not("its schema");
        if (Text(root, "app") != "DUX" || Text(root, "platform") != "windows") throw Not("another app's");
        var versionText = Text(root, "version");
        var appVersion = Text(root, "app_version");
        if (!VersionForm.IsMatch(versionText) || !versionText.StartsWith(appVersion + ".", StringComparison.Ordinal) || appVersion.Count(c => c == '.') != 2) throw Not("its version");
        var version = Version.Parse(versionText);
        var notes = Text(root, "notes");
        if (notes.Length > MaxNotes) notes = notes.Substring(0, MaxNotes);
        var installers = new Dictionary<string, UpdateInstaller>();
        if (root.TryGetProperty("installers", out var listed) && listed.ValueKind == JsonValueKind.Object)
        {
            foreach (var architecture in Architectures)
            {
                if (!listed.TryGetProperty(architecture, out var one) || one.ValueKind != JsonValueKind.Object) continue;
                // An installer is named after its version and its kind of processor, and its address ends in that name:
                // what is filed under x64 and is not the x64 installer of this release is refused.
                var file = Text(one, "file");
                if (file != $"DUX-{appVersion}-windows-{architecture}.msi")
                    throw new UpdateException(UpdateRefusal.WrongInstaller, $"The update feed names \"{file}\" as the installer for {architecture}, which it is not.");
                if (!Uri.TryCreate(Text(one, "url"), UriKind.Absolute, out var url) || !url.AbsolutePath.EndsWith("/" + file, StringComparison.Ordinal) || url.Query.Length > 0 || url.Fragment.Length > 0 || url.UserInfo.Length > 0)
                    throw new UpdateException(UpdateRefusal.WrongInstaller, $"The update feed gives no address for {file}.");
                var size = one.TryGetProperty("size", out var s) && s.ValueKind == JsonValueKind.Number && s.TryGetInt64(out var n) ? n : 0;
                var hash = Text(one, "sha256");
                if (size <= 0 || size > MaxInstallerBytes || !HashForm.IsMatch(hash)) throw Not("an installer's size or checksum");
                installers[architecture] = new UpdateInstaller(architecture, file, url, size, hash);
            }
        }
        return new UpdateRelease(version, appVersion, version.Revision, notes, installers);
    }

    /// <summary>What a release is to a copy of the app: newer with an installer for this computer, or not. A
    /// release that is not above the installed version is never an update, whatever it says.</summary>
    public static UpdateAnswer Answer(UpdateRelease release, Version installed, string architecture, Uri feed)
    {
        if (release.Version <= Four(installed)) return new UpdateAnswer(UpdateAnswerKind.Current, release, null);
        if (!release.Installers.TryGetValue(architecture, out var installer)) return new UpdateAnswer(UpdateAnswerKind.NotForThisComputer, release, null);
        if (!MayFetch(installer.Url, feed))
            throw new UpdateException(UpdateRefusal.WrongInstaller, $"The update feed gives an address for {installer.File} that DUX does not fetch from.");
        return new UpdateAnswer(UpdateAnswerKind.Newer, release, installer);
    }

    /// <summary>Addresses are https. A copy that was built to ask this computer itself for its feed (http://127.0.0.1,
    /// a development build under test) may also fetch an installer from there.</summary>
    public static bool MayFetch(Uri url, Uri feed) =>
        url.IsAbsoluteUri && (url.Scheme == Uri.UriSchemeHttps || (IsLocal(url) && IsLocal(feed)));

    public static bool IsLocal(Uri url) => url.IsAbsoluteUri && url.Scheme == Uri.UriSchemeHttp && url.Host == "127.0.0.1";

    /// <summary>Whether a build's feed address is one the app asks: https, or this computer itself.</summary>
    public static Uri? Address(string? setting) =>
        Uri.TryCreate((setting ?? "").Trim(), UriKind.Absolute, out var url) && (url.Scheme == Uri.UriSchemeHttps || IsLocal(url)) ? url : null;

    public static Version Four(Version version) => new(version.Major, version.Minor, Math.Max(0, version.Build), Math.Max(0, version.Revision));

    /// <summary>"0.2.1" for people; "0.2.0 (build 2)" when the build is all that tells it from the other.</summary>
    public static string Name(Version version, Version other)
    {
        Version a = Four(version), b = Four(other);
        var three = $"{a.Major}.{a.Minor}.{a.Build}";
        return a.Major == b.Major && a.Minor == b.Minor && a.Build == b.Build ? $"{three} (build {a.Revision})" : three;
    }

    private static string Text(JsonElement element, string name) =>
        element.TryGetProperty(name, out var value) && value.ValueKind == JsonValueKind.String ? value.GetString() ?? "" : "";
    private static int Number(JsonElement element, string name) =>
        element.TryGetProperty(name, out var value) && value.ValueKind == JsonValueKind.Number && value.TryGetInt32(out var n) ? n : -1;
}
