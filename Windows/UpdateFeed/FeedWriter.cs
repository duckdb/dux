// Writes the update feed of DUX for Windows (Windows\DUX\Updates\UpdateFeed.cs describes it) and signs it.
// Used by this tool and by the tests; the app has no part of it.
using System;
using System.Collections.Generic;
using System.IO;
using System.Linq;
using System.Security.Cryptography;
using System.Text;
using System.Text.Json;

namespace Dux.Updates;

public sealed record FeedInstaller(string Architecture, string File, string Url, long Size, string Sha256, string Signer);

public static class FeedWriter
{
    // (Quotes as \", and letters as they are: the file is for people to read as well. Nothing in it is ever put into a page.)
    private static readonly System.Text.Encodings.Web.JavaScriptEncoder Plain = System.Text.Encodings.Web.JavaScriptEncoder.UnsafeRelaxedJsonEscaping;

    /// <summary>The payload: the release as JSON text. What is signed is this text, byte for byte.</summary>
    public static string Payload(string appVersion, int build, string tag, string notes, IEnumerable<FeedInstaller> installers)
    {
        using var kept = new MemoryStream();
        using (var json = new Utf8JsonWriter(kept, new JsonWriterOptions { Encoder = Plain }))
        {
            json.WriteStartObject();
            json.WriteNumber("schema", UpdateFeed.Schema);
            json.WriteString("app", "DUX");
            json.WriteString("platform", "windows");
            json.WriteString("version", $"{appVersion}.{build}");
            json.WriteString("app_version", appVersion);
            json.WriteNumber("build", build);
            json.WriteString("tag", tag);
            json.WriteString("notes", notes.Length > UpdateFeed.MaxNotes ? notes.Substring(0, UpdateFeed.MaxNotes) : notes);
            json.WriteStartObject("installers");
            foreach (var installer in installers)
            {
                json.WriteStartObject(installer.Architecture);
                json.WriteString("file", installer.File);
                json.WriteString("url", installer.Url);
                json.WriteNumber("size", installer.Size);
                json.WriteString("sha256", installer.Sha256);
                json.WriteString("signer", installer.Signer);
                json.WriteEndObject();
            }
            json.WriteEndObject();
            json.WriteEndObject();
        }
        return Encoding.UTF8.GetString(kept.ToArray());
    }

    /// <summary>A signature of the payload, as the feed carries it.</summary>
    public static string Sign(string payload, ECDsa key) =>
        Convert.ToBase64String(key.SignData(UpdateFeed.Signed(payload), HashAlgorithmName.SHA256, DSASignatureFormat.IeeeP1363FixedFieldConcatenation));

    /// <summary>The feed file: what release tools read (the members the feed had before it was signed, "schema": 1,
    /// copied from the payload), then the payload as a text and its signatures, which is all an app reads.</summary>
    public static byte[] Feed(string payload, IEnumerable<string> signatures)
    {
        using var kept = new MemoryStream();
        using (var json = new Utf8JsonWriter(kept, new JsonWriterOptions { Indented = true, Encoder = Plain }))
        {
            json.WriteStartObject();
            Copy(payload, json);
            json.WriteString("payload", payload);
            json.WriteStartArray("signatures");
            foreach (var signature in signatures) json.WriteStringValue(signature);
            json.WriteEndArray();
            json.WriteEndObject();
        }
        kept.WriteByte((byte)'\n');
        return kept.ToArray();
    }

    private static readonly string[] Copied = { "app", "version", "app_version", "build", "tag" };
    private static readonly string[] CopiedOfAnInstaller = { "file", "sha256", "size", "signer" };

    private static void Copy(string payload, Utf8JsonWriter json)
    {
        JsonDocument document;
        try { document = JsonDocument.Parse(payload); } catch (JsonException) { return; }
        using (document)
        {
            var root = document.RootElement;
            if (root.ValueKind != JsonValueKind.Object) return;
            json.WriteNumber("schema", 1);
            foreach (var name in Copied) if (root.TryGetProperty(name, out var value)) { json.WritePropertyName(name); value.WriteTo(json); }
            if (!root.TryGetProperty("installers", out var installers) || installers.ValueKind != JsonValueKind.Object) return;
            json.WriteStartObject("installers");
            foreach (var installer in installers.EnumerateObject())
            {
                json.WriteStartObject(installer.Name);
                foreach (var name in CopiedOfAnInstaller) if (installer.Value.ValueKind == JsonValueKind.Object && installer.Value.TryGetProperty(name, out var value)) { json.WritePropertyName(name); value.WriteTo(json); }
                json.WriteEndObject();
            }
            json.WriteEndObject();
        }
    }

    /// <summary>Whether the members for release tools say what the signed payload says. They are a copy; a feed in
    /// which they differ was changed after it was written.</summary>
    public static bool CopyIsTrue(byte[] feed)
    {
        using var document = JsonDocument.Parse(feed);
        var payload = document.RootElement.GetProperty("payload").GetString() ?? "";
        using var again = JsonDocument.Parse(Feed(payload, Array.Empty<string>()));
        foreach (var member in again.RootElement.EnumerateObject())
        {
            if (member.Name is "payload" or "signatures") continue;
            if (!document.RootElement.TryGetProperty(member.Name, out var there) || there.GetRawText().Replace(" ", "").Replace("\n", "").Replace("\r", "") != member.Value.GetRawText().Replace(" ", "").Replace("\n", "").Replace("\r", "")) return false;
        }
        return true;
    }

    /// <summary>The public key as a build of the app is given it: base64 of the key as X.509 writes one.</summary>
    public static string PublicKey(ECDsa key) => Convert.ToBase64String(key.ExportSubjectPublicKeyInfo());

    /// <summary>A private key from the text of a PEM file (PKCS#8, or the form "EC PRIVATE KEY"). It must be a P-256 key.</summary>
    public static ECDsa PrivateKey(string pem)
    {
        var key = ECDsa.Create();
        try { key.ImportFromPem(pem); }
        catch (Exception e) when (e is ArgumentException or CryptographicException) { key.Dispose(); throw new InvalidDataException("the signing key is not a private key in PEM form"); }
        if (key.KeySize != 256) { key.Dispose(); throw new InvalidDataException("the signing key is not a P-256 key"); }
        return key;
    }

    public static string Sha256Of(string file)
    {
        using var stream = File.OpenRead(file);
        using var sha = SHA256.Create();
        return Convert.ToHexString(sha.ComputeHash(stream)).ToLowerInvariant();
    }
}
