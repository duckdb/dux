// dux-update-feed: writes and signs the update feed of DUX for Windows, and checks one.
//
//   dotnet run --project Windows\UpdateFeed -- <command> ...
//
//   write    --version 0.2.1 --build 7 --tag v0.2.1 --notes <text file> --url-base <https://…/> --public-key <key>
//            --installer x64=<file.msi> --installer arm64=<file.msi> [--signers <text file>] --out <feed>
//            Writes the feed for these installers (their sizes and SHA-256 are read off the files) and signs it
//            with the private key in the environment variable DUX_UPDATE_SIGNING_KEY (the text of a PEM file).
//            The key is taken from there and from nowhere else: never from the command line, never from a file
//            this tool is pointed at. --public-key is what the apps were built with (WINDOWS_UPDATE_PUBLIC_KEY
//            in release\release.env): the feed is read back the way an app reads it, and a feed that the apps
//            would refuse is not written.
//   verify   --public-key <key> <feed> [<folder with the installers>]
//            Reads a feed the way an app does and says what it describes; with a folder, also checks each
//            installer in it against the feed. Fails for a feed an app would refuse.
//   new-key  <file>
//            Makes a key pair: the private key into the file (PEM; the file must not exist), the public key on
//            the output. The private key is the release's secret; this repository never holds it.
//   public-key
//            Prints the public key of the private key in DUX_UPDATE_SIGNING_KEY.
//   serve    <folder> <port>
//            Serves the folder's files to this computer alone, for trying an update without a release, until
//            the program is ended.
//
// scripts\build-windows.ps1 (feed, verify-signed) runs `write` and `verify`. docs\WINDOWS.md, "Updates", says how a
// release uses them.
using System;
using System.Collections.Generic;
using System.IO;
using System.Linq;
using System.Security.Cryptography;
using System.Text;
using System.Threading;

namespace Dux.Updates;

public static class Program
{
    private const string KeyVariable = "DUX_UPDATE_SIGNING_KEY";

    public static int Main(string[] arguments)
    {
        try
        {
            switch (arguments.FirstOrDefault())
            {
                case "write": return Write(Options(arguments.Skip(1)));
                case "verify": return Verify(Options(arguments.Skip(1)));
                case "new-key": return NewKey(arguments.Skip(1).ToArray());
                case "public-key": using (var key = SigningKey()) Console.WriteLine(FeedWriter.PublicKey(key)); return 0;
                case "serve": return Serve(arguments.Skip(1).ToArray());
                default: Console.Error.WriteLine("usage: dux-update-feed write|verify|new-key|public-key|serve ... (the head of Windows\\UpdateFeed\\Program.cs says how)"); return 2;
            }
        }
        catch (Exception e) when (e is InvalidDataException or IOException or UnauthorizedAccessException or UpdateException)
        {
            Console.Error.WriteLine("dux-update-feed: " + e.Message);
            return 1;
        }
    }

    private sealed class Arguments
    {
        public Dictionary<string, List<string>> Named { get; } = new();
        public List<string> Plain { get; } = new();
        public string One(string name) => Named.TryGetValue(name, out var values) && values.Count == 1 ? values[0] : throw new InvalidDataException($"--{name} is needed, once");
        public IEnumerable<(string Key, string Value)> Pairs(string name)
        {
            foreach (var value in Named.TryGetValue(name, out var values) ? values : new List<string>())
            {
                var at = value.IndexOf('=');
                if (at <= 0) throw new InvalidDataException($"--{name} is written <x64|arm64>=<value>");
                yield return (value.Substring(0, at), value.Substring(at + 1));
            }
        }
    }

    private static Arguments Options(IEnumerable<string> arguments)
    {
        var parsed = new Arguments();
        string? name = null;
        foreach (var argument in arguments)
        {
            if (name != null)
            {
                if (!parsed.Named.TryGetValue(name, out var values)) parsed.Named[name] = values = new List<string>();
                values.Add(argument);
                name = null;
            }
            else if (argument.StartsWith("--", StringComparison.Ordinal)) name = argument.Substring(2);
            else parsed.Plain.Add(argument);
        }
        if (name != null) throw new InvalidDataException($"--{name} has no value");
        return parsed;
    }

    private static ECDsa SigningKey()
    {
        var pem = Environment.GetEnvironmentVariable(KeyVariable);
        if (string.IsNullOrWhiteSpace(pem)) throw new InvalidDataException($"no signing key: the environment variable {KeyVariable} holds the private key's PEM text");
        return FeedWriter.PrivateKey(pem);
    }

    private static IReadOnlyList<byte[]> PublicKeys(Arguments options)
    {
        var keys = UpdateFeed.Keys(options.One("public-key"));
        if (keys.Count == 0) throw new InvalidDataException("--public-key is not a public key as an app is built with (base64 of a P-256 key)");
        return keys;
    }

    private static int Write(Arguments options)
    {
        var version = options.One("version");
        if (!int.TryParse(options.One("build"), out var build) || build < 0) throw new InvalidDataException("--build is a number");
        var urlBase = options.One("url-base");
        if (!urlBase.EndsWith('/')) throw new InvalidDataException("--url-base ends with /");
        var notes = File.ReadAllText(options.One("notes"), Encoding.UTF8).Replace("\r\n", "\n").Trim();
        // Who signed each installer (Authenticode), for the record: lines "<x64|arm64>=<the certificate's subject>".
        var signers = new Dictionary<string, string>();
        if (options.Named.ContainsKey("signers"))
            foreach (var line in File.ReadAllLines(options.One("signers"), Encoding.UTF8))
                if (line.IndexOf('=') > 0) signers[line.Substring(0, line.IndexOf('='))] = line.Substring(line.IndexOf('=') + 1).Trim();
        var installers = new List<FeedInstaller>();
        foreach (var (architecture, file) in options.Pairs("installer"))
        {
            if (!UpdateFeed.Architectures.Contains(architecture)) throw new InvalidDataException($"an installer is for x64 or arm64, not for {architecture}");
            var name = Path.GetFileName(file);
            installers.Add(new FeedInstaller(architecture, name, urlBase + name, new FileInfo(file).Length, FeedWriter.Sha256Of(file), signers.TryGetValue(architecture, out var signer) ? signer : ""));
        }
        if (installers.Count == 0) throw new InvalidDataException("no --installer");
        var payload = FeedWriter.Payload(version, build, options.One("tag"), notes, installers.OrderBy(i => Array.IndexOf(UpdateFeed.Architectures, i.Architecture)));
        byte[] feed;
        using (var key = SigningKey()) feed = FeedWriter.Feed(payload, new[] { FeedWriter.Sign(payload, key) });
        // Read back as an app reads it, with the key the apps have: a feed signed with another key, or one an app
        // would not take, is not written.
        var release = UpdateFeed.Read(feed, PublicKeys(options));
        foreach (var installer in installers)
        {
            var read = release.Installers[installer.Architecture];
            if (!UpdateFeed.MayFetch(read.Url, read.Url)) throw new InvalidDataException($"{read.Url} is not an address an app fetches from (https)");
        }
        var output = options.One("out");
        File.WriteAllBytes(output, feed);
        Console.WriteLine($"wrote {output}: DUX {release.AppVersion} (build {release.Build}) for {string.Join(", ", release.Installers.Keys)}, signed");
        return 0;
    }

    private static int Verify(Arguments options)
    {
        if (options.Plain.Count is < 1 or > 2) throw new InvalidDataException("verify --public-key <key> <feed> [<folder with the installers>]");
        var feed = File.ReadAllBytes(options.Plain[0]);
        var release = UpdateFeed.Read(feed, PublicKeys(options));
        if (!FeedWriter.CopyIsTrue(feed)) throw new InvalidDataException($"{options.Plain[0]}: what the feed says beside its signed payload is not what the payload says");
        Console.WriteLine($"{options.Plain[0]}: signed with the key given; DUX {release.AppVersion} (build {release.Build})");
        foreach (var installer in release.Installers.Values)
        {
            Console.WriteLine($"  {installer.Architecture}: {installer.Url} ({installer.Size} bytes, sha256 {installer.Sha256})");
            if (options.Plain.Count < 2) continue;
            var file = Path.Combine(options.Plain[1], installer.File);
            if (!File.Exists(file)) throw new InvalidDataException($"{file} is not there");
            if (new FileInfo(file).Length != installer.Size || FeedWriter.Sha256Of(file) != installer.Sha256) throw new InvalidDataException($"{file} is not the file the feed describes");
            Console.WriteLine($"  {installer.Architecture}: {file} is the file the feed describes");
        }
        return 0;
    }

    private static int NewKey(string[] arguments)
    {
        if (arguments.Length != 1) throw new InvalidDataException("new-key <file for the private key>");
        using var key = ECDsa.Create(ECCurve.NamedCurves.nistP256);
        // (CreateNew: a key that is there is never written over.)
        using (var file = new FileStream(arguments[0], FileMode.CreateNew, FileAccess.Write, FileShare.None))
        {
            var pem = Encoding.ASCII.GetBytes(key.ExportPkcs8PrivateKeyPem() + "\n");
            file.Write(pem, 0, pem.Length);
        }
        Console.WriteLine(FeedWriter.PublicKey(key));
        return 0;
    }

    private static int Serve(string[] arguments)
    {
        if (arguments.Length != 2 || !int.TryParse(arguments[1], out var port)) throw new InvalidDataException("serve <folder> <port>");
        using var server = new LocalServer(arguments[0], port) { Log = Console.WriteLine };
        Console.WriteLine($"serving {Path.GetFullPath(arguments[0])} at http://127.0.0.1:{server.Port}/ to this computer alone");
        Thread.Sleep(Timeout.Infinite);
        return 0;
    }
}
