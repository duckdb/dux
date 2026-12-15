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
    private static SubclassProc? keep;

    private static string File_ => Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData), "DuckDB", "window.json");

    public static void Restore(Window window, IntPtr handle)
    {
        keep = (hwnd, message, wParam, lParam, id, data) =>
        {
            // (F10, or Alt alone, would put the window into the system's own way of working a menu bar, which it does
            // not have: the arrows would then go nowhere. F10 opens the window's menu instead, MainWindow.Around.cs.)
            if (message == 0x0112 && ((long)wParam & 0xFFF0) == 0xF100 && lParam == IntPtr.Zero) return IntPtr.Zero;
            var answer = DefSubclassProc(hwnd, message, wParam, lParam);
            if (message == 0x0024)      // WM_GETMINMAXINFO: five points; the fourth is the least size, the fifth the most
            {
                var scale = GetDpiForWindow(hwnd) / 96.0;
                Marshal.WriteInt32(lParam, 24, (int)(640 * scale));
                Marshal.WriteInt32(lParam, 28, (int)(460 * scale));
                Marshal.WriteInt32(lParam, 32, 16000);
                Marshal.WriteInt32(lParam, 36, 16000);
            }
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
