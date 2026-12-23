// Where the window was: its size and place are kept between runs, and a window may be made larger than
// the screen it is on.
using System;
using System.IO;
using System.Runtime.InteropServices;
using System.Text.Json;
using Microsoft.UI.Windowing;
using Microsoft.UI.Xaml;

namespace Dux;

internal static class Placement
{
    private delegate IntPtr SubclassProc(IntPtr window, uint message, IntPtr wParam, IntPtr lParam, IntPtr id, IntPtr data);
    [DllImport("comctl32.dll")] private static extern bool SetWindowSubclass(IntPtr window, SubclassProc procedure, IntPtr id, IntPtr data);
    [DllImport("comctl32.dll")] private static extern IntPtr DefSubclassProc(IntPtr window, uint message, IntPtr wParam, IntPtr lParam);
    [DllImport("user32.dll")] private static extern uint GetDpiForWindow(IntPtr window);
    [DllImport("user32.dll")] private static extern bool SetForegroundWindow(IntPtr window);
    [DllImport("user32.dll")] private static extern bool IsIconic(IntPtr window);
    [DllImport("user32.dll")] private static extern bool ShowWindow(IntPtr window, int how);
    private static SubclassProc? keep;
    /// <summary>Every message to the window, by its number, after the window has had it: for what must know of a
    /// change of the system's settings (the window's icons).</summary>
    public static event Action<uint>? Message;

    /// <summary>Files from another copy of the program, as JSON (`{"paths": […]}`): Sources/DuxCore/SessionCore.swift sends them.</summary>
    public static event Action<string>? HandedOver;
    private const long HandOverMark = 0x44555801;

    /// <summary>The window is in front of the others and has the keyboard (the copy that asked allowed it).</summary>
    public static void ComeForward(Window window, IntPtr handle)
    {
        if (IsIconic(handle)) ShowWindow(handle, 9);
        SetForegroundWindow(handle);
        window.Activate();
    }

    /// <summary>The place the window had when it was last there (the session's, MainWindow.Files.cs), when it had one.</summary>
    public static void Apply(Window window, JsonElement placed)
    {
        try
        {
            if (placed.Part("frame") is JsonElement frame)
            {
                var rect = new Windows.Graphics.RectInt32(frame.Number("x"), frame.Number("y"), frame.Number("width"), frame.Number("height"));
                var area = DisplayArea.GetFromRect(rect, DisplayAreaFallback.None);
                if (area != null && rect.Width >= 400 && rect.Height >= 300) window.AppWindow.MoveAndResize(rect);
            }
            if (placed.Flag("maximized") && window.AppWindow.Presenter is OverlappedPresenter presenter) presenter.Maximize();
        }
        catch (Exception) { }
    }

    private static string File_ => Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData), "DuckDB", "window.json");

    public static void Restore(Window window, IntPtr handle)
    {
        keep = (hwnd, message, wParam, lParam, id, data) =>
        {
            // (F10, or Alt alone, would put the window into the system's own way of working a menu bar, which it does
            // not have: the arrows would then go nowhere. F10 opens the window's menu instead, MainWindow.Around.cs.)
            if (message == 0x0112 && ((long)wParam & 0xFFF0) == 0xF100 && lParam == IntPtr.Zero) return IntPtr.Zero;
            if (message == 0x004A && lParam != IntPtr.Zero && (long)Marshal.ReadIntPtr(lParam) == HandOverMark)      // WM_COPYDATA: the mark, the length, the bytes
            {
                var length = Marshal.ReadInt32(lParam, IntPtr.Size);
                var bytes = Marshal.ReadIntPtr(lParam, 2 * IntPtr.Size);
                var text = length > 0 && bytes != IntPtr.Zero ? Marshal.PtrToStringUTF8(bytes, length) : "{}";
                // (After the sender has its answer: opening a file may take a while, or ask something.)
                Microsoft.UI.Dispatching.DispatcherQueue.GetForCurrentThread()?.TryEnqueue(() => HandedOver?.Invoke(text ?? "{}"));
                return (IntPtr)1;
            }
            var answer = DefSubclassProc(hwnd, message, wParam, lParam);
            if (message == 0x0024)      // WM_GETMINMAXINFO: five points; the fourth is the least size, the fifth the most
            {
                var scale = GetDpiForWindow(hwnd) / 96.0;
                Marshal.WriteInt32(lParam, 24, (int)(640 * scale));
                Marshal.WriteInt32(lParam, 28, (int)(460 * scale));
                Marshal.WriteInt32(lParam, 32, 16000);
                Marshal.WriteInt32(lParam, 36, 16000);
            }
            Message?.Invoke(message);
            return answer;
        };
        SetWindowSubclass(handle, keep, (IntPtr)1, IntPtr.Zero);
        var dpi = GetDpiForWindow(handle) / 96.0;
        var size = new Windows.Graphics.SizeInt32((int)(1180 * dpi), (int)(780 * dpi));
        try
        {
            if (File.Exists(File_))
            {
                using var document = JsonDocument.Parse(File.ReadAllText(File_));
                var saved = document.RootElement;
                var rect = new Windows.Graphics.RectInt32(saved.Number("x"), saved.Number("y"), saved.Number("width"), saved.Number("height"));
                var area = DisplayArea.GetFromRect(rect, DisplayAreaFallback.None);
                if (area != null && rect.Width >= 400 && rect.Height >= 300)
                {
                    window.AppWindow.MoveAndResize(rect);
                    if (saved.Flag("maximized") && window.AppWindow.Presenter is OverlappedPresenter presenter) presenter.Maximize();
                    return;
                }
            }
        }
        catch (Exception) { }
        window.AppWindow.Resize(size);
    }

    public static void Save(Window window, IntPtr handle)
    {
        try
        {
            var maximized = window.AppWindow.Presenter is OverlappedPresenter presenter && presenter.State == OverlappedPresenterState.Maximized;
            if (window.AppWindow.Presenter is OverlappedPresenter p && p.State == OverlappedPresenterState.Minimized) return;
            var position = window.AppWindow.Position;
            var size = window.AppWindow.Size;
            Directory.CreateDirectory(Path.GetDirectoryName(File_)!);
            // (A maximized window's own size is not kept: it comes back maximized over the size it had before.)
            if (maximized && File.Exists(File_))
            {
                using var document = JsonDocument.Parse(File.ReadAllText(File_));
                var old = document.RootElement;
                File.WriteAllText(File_, JsonSerializer.Serialize(new { x = old.Number("x"), y = old.Number("y"), width = old.Number("width"), height = old.Number("height"), maximized = true }));
                return;
            }
            File.WriteAllText(File_, JsonSerializer.Serialize(new { x = position.X, y = position.Y, width = size.Width, height = size.Height, maximized }));
        }
        catch (Exception) { }
    }
}
