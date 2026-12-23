// The core behind the window: DuxCore.dll, built from the same Swift package as the Mac app (the engine on
// DuckDB, the window's models, the assistant). Commands go in as JSON and answers come back as JSON; events
// arrive on the window's thread.
using System;
using System.Collections.Generic;
using System.Runtime.InteropServices;
using System.Text.Json;

namespace Dux;

internal static class Core
{
    [UnmanagedFunctionPointer(CallingConvention.Cdecl)] private delegate void EventCallback(IntPtr json);
    [DllImport("DuxCore.dll", CallingConvention = CallingConvention.Cdecl)] private static extern int dux_start(IntPtr arguments, EventCallback callback);
    [DllImport("DuxCore.dll", CallingConvention = CallingConvention.Cdecl)] private static extern IntPtr dux_call(IntPtr command);
    [DllImport("DuxCore.dll", CallingConvention = CallingConvention.Cdecl)] private static extern void dux_pump();
    [DllImport("DuxCore.dll", CallingConvention = CallingConvention.Cdecl)] private static extern void dux_free(IntPtr text);
    [DllImport("DuxCore.dll", CallingConvention = CallingConvention.Cdecl)] private static extern IntPtr dux_last_error();

    [DllImport("DuxCore.dll", CallingConvention = CallingConvention.Cdecl)] private static extern int dux_launch(IntPtr arguments);

    /// <summary>Before there is a window: true when this copy of the program is to become one. False: another
    /// window has taken the files it was started with (or has come forward for it), and this copy ends.</summary>
    public static bool Launch(string[] arguments)
    {
        var list = Marshal.StringToCoTaskMemUTF8(JsonSerializer.Serialize(arguments));
        try { return dux_launch(list) == 0; }
        catch (DllNotFoundException) { return true; }
        catch (EntryPointNotFoundException) { return true; }
        finally { Marshal.FreeCoTaskMem(list); }
    }

    private static EventCallback? callback;     // (kept: the core holds only the function's address)
    public static event Action<JsonElement>? Event;

    /// <summary>Null: started. Otherwise what went wrong, in words.</summary>
    public static string? Start(string[] arguments)
    {
        callback = json =>
        {
            var text = Marshal.PtrToStringUTF8(json);
            if (text == null) return;
            using var document = JsonDocument.Parse(text);
            Event?.Invoke(document.RootElement.Clone());
        };
        // (The core is told the app's version: DuckDB names the app with it to the servers it reads from.)
        var version = typeof(Core).Assembly.GetName().Version;
        var stated = new List<string>(arguments);
        if (version != null) stated.Add($"--dux-version={version.Major}.{version.Minor}.{version.Build}");
        var list = Marshal.StringToCoTaskMemUTF8(JsonSerializer.Serialize(stated));
        try
        {
            if (dux_start(list, callback) == 0) return null;
            var said = dux_last_error();
            var why = Marshal.PtrToStringUTF8(said) ?? "The core could not be started.";
            dux_free(said);
            return why;
        }
        catch (DllNotFoundException)
        {
            return "A part of dux is missing beside the program: DuxCore.dll, or a library it needs (duckdb.dll, Swift's runtime).";
        }
        finally { Marshal.FreeCoTaskMem(list); }
    }

    public static JsonElement Call(string command, params (string Key, object? Value)[] arguments)
    {
        var map = new Dictionary<string, object?> { ["cmd"] = command };
        foreach (var (key, value) in arguments) map[key] = value;
        var input = Marshal.StringToCoTaskMemUTF8(JsonSerializer.Serialize(map));
        try
        {
            var output = dux_call(input);
            var text = Marshal.PtrToStringUTF8(output) ?? "{}";
            dux_free(output);
            using var document = JsonDocument.Parse(text);
            return document.RootElement.Clone();
        }
        finally { Marshal.FreeCoTaskMem(input); }
    }

    public static void Pump() => dux_pump();

    public static string Text(this JsonElement element, string name) =>
        element.ValueKind == JsonValueKind.Object && element.TryGetProperty(name, out var value) && value.ValueKind == JsonValueKind.String ? value.GetString() ?? "" : "";
    public static bool Flag(this JsonElement element, string name) =>
        element.ValueKind == JsonValueKind.Object && element.TryGetProperty(name, out var value) && value.ValueKind == JsonValueKind.True;
    public static int Number(this JsonElement element, string name) =>
        element.ValueKind == JsonValueKind.Object && element.TryGetProperty(name, out var value) && value.ValueKind == JsonValueKind.Number ? (int)value.GetDouble() : 0;
    public static JsonElement? Part(this JsonElement element, string name) =>
        element.ValueKind == JsonValueKind.Object && element.TryGetProperty(name, out var value) && value.ValueKind != JsonValueKind.Null ? value : null;
}
