// Serves the files of one folder to this computer alone (http://127.0.0.1:<port>/<name>), and keeps what each
// request said. For trying an update without a release (`dux-update-feed serve`), and for the tests. It answers
// GET for a file directly in the folder and nothing else.
using System;
using System.Collections.Generic;
using System.IO;
using System.Net;
using System.Net.Sockets;
using System.Text;
using System.Threading;
using System.Threading.Tasks;

namespace Dux.Updates;

public sealed class LocalServer : IDisposable
{
    private readonly TcpListener listener;
    private readonly string folder;
    private readonly CancellationTokenSource stop = new();
    /// <summary>Every request as it arrived: its first line and its header lines.</summary>
    public List<string[]> Requests { get; } = new();
    public int Port => ((IPEndPoint)listener.LocalEndpoint).Port;
    public Action<string>? Log { get; set; }

    public LocalServer(string folder, int port = 0)
    {
        this.folder = Path.GetFullPath(folder);
        listener = new TcpListener(IPAddress.Loopback, port);
        listener.Start();
        _ = Task.Run(Accept);
    }

    private async Task Accept()
    {
        while (!stop.IsCancellationRequested)
        {
            TcpClient client;
            try { client = await listener.AcceptTcpClientAsync(stop.Token); }
            catch (Exception e) when (e is OperationCanceledException or SocketException or ObjectDisposedException) { return; }
            _ = Task.Run(() => Serve(client));
        }
    }

    private async Task Serve(TcpClient client)
    {
        using (client)
        {
            try
            {
                var stream = client.GetStream();
                var head = new StringBuilder();
                var one = new byte[1];
                while (head.Length < 16384 && !head.ToString().EndsWith("\r\n\r\n", StringComparison.Ordinal))
                {
                    if (await stream.ReadAsync(one, stop.Token) == 0) return;
                    head.Append((char)one[0]);
                }
                var lines = head.ToString().Split("\r\n", StringSplitOptions.RemoveEmptyEntries);
                lock (Requests) Requests.Add(lines);
                var words = lines.Length > 0 ? lines[0].Split(' ') : Array.Empty<string>();
                var name = words.Length == 3 && words[0] == "GET" && words[1].StartsWith('/') ? Uri.UnescapeDataString(words[1].Substring(1)) : "";
                var file = Path.Combine(folder, name);
                if (name.Length == 0 || name.IndexOfAny(new[] { '/', '\\', ':', '?' }) >= 0 || name.Contains("..") || !File.Exists(file))
                {
                    Log?.Invoke($"404 {(lines.Length > 0 ? lines[0] : "")}");
                    await stream.WriteAsync(Encoding.ASCII.GetBytes("HTTP/1.1 404 Not Found\r\nContent-Length: 0\r\nConnection: close\r\n\r\n"), stop.Token);
                    return;
                }
                using var input = File.OpenRead(file);
                Log?.Invoke($"200 {lines[0]} ({input.Length} bytes)");
                await stream.WriteAsync(Encoding.ASCII.GetBytes($"HTTP/1.1 200 OK\r\nContent-Type: application/octet-stream\r\nContent-Length: {input.Length}\r\nConnection: close\r\n\r\n"), stop.Token);
                await input.CopyToAsync(stream, stop.Token);
            }
            catch (Exception e) when (e is IOException or SocketException or OperationCanceledException or ObjectDisposedException) { }
        }
    }

    public void Dispose()
    {
        stop.Cancel();
        listener.Stop();
    }
}
