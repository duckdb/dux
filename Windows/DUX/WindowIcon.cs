// The window's icons while it runs: the ones it gives Windows for the taskbar's button and the window switcher,
// and the picture in its title bar. IconChoice.cs says which icon a surface gets and why; this file asks the system what the
// surfaces are like, gives the window the icons, and does both again when a setting changes.
using System;
using System.IO;
using System.Runtime.InteropServices;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Media.Imaging;

namespace Dux;

internal sealed class WindowIcon
{
    [DllImport("user32.dll", CharSet = CharSet.Unicode)] private static extern IntPtr LoadImage(IntPtr instance, string name, uint type, int width, int height, uint flags);
    [DllImport("user32.dll")] private static extern IntPtr SendMessage(IntPtr window, uint message, IntPtr wParam, IntPtr lParam);
    [DllImport("user32.dll")] private static extern bool DestroyIcon(IntPtr icon);
    [DllImport("user32.dll")] private static extern uint GetDpiForWindow(IntPtr window);
    [DllImport("user32.dll")] private static extern int GetSystemMetricsForDpi(int index, uint dpi);

    private readonly IntPtr window;
    private readonly FrameworkElement root;
    private readonly Image title;
    // (What the window has now, so that a message that changes nothing costs two looks into the registry and no more.)
    private (IconVariant Variant, int Large, int Small)? given;
    private (IconVariant Variant, int Pixels)? picture;
    private IntPtr largeIcon, smallIcon;
    private bool queued;

    public WindowIcon(IntPtr window, FrameworkElement root, Image title)
    {
        this.window = window;
        this.root = root;
        this.title = title;
    }

    /// <summary>A message came that can mean another icon (IconChoice.MayChangeTheIcon). The look is taken when
    /// the window is back from the message, and once for the several messages one change of a setting sends.</summary>
    public void Changed()
    {
        if (queued) return;
        queued = true;
        root.DispatcherQueue.TryEnqueue(Microsoft.UI.Dispatching.DispatcherQueuePriority.Low, () => { queued = false; Update(); });
    }

    /// <summary>Gives the window the icons its surfaces want now.</summary>
    public void Update()
    {
        var contrast = HighContrast();
        var dpi = GetDpiForWindow(window);
        if (dpi == 0) dpi = 96;
        Give(IconChoice.ForTaskbar(WindowsModeIsLight(), contrast), GetSystemMetricsForDpi(11, dpi), GetSystemMetricsForDpi(49, dpi));
        Show(IconChoice.ForTitleBar(root.ActualTheme == ElementTheme.Dark, contrast), IconChoice.TitlePixels(root.XamlRoot?.RasterizationScale ?? dpi / 96.0));
    }

    /// <summary>The window's two icons, the large and the small one. Both are for Windows' own surfaces: the
    /// taskbar and the window switcher draw the large one, and the small one's place, the caption, this window
    /// draws itself. They are given together, the small one last: the taskbar draws the large icon, but looks
    /// at it again only when the window is given a small one (seen on Windows 11: a large icon given alone
    /// left the old picture on the button).</summary>
    private void Give(IconVariant variant, int large, int small)
    {
        if (given == (variant, large, small)) return;
        var file = Path.Combine(AppContext.BaseDirectory, "Assets", IconChoice.FileName(variant));
        if (!File.Exists(file)) return;
        // IMAGE_ICON from a file (LR_LOADFROMFILE): the picture of the file that suits the size.
        var newLarge = LoadImage(IntPtr.Zero, file, 1, large, large, 0x0010);
        var newSmall = LoadImage(IntPtr.Zero, file, 1, small, small, 0x0010);
        if (newLarge == IntPtr.Zero || newSmall == IntPtr.Zero)
        {
            if (newLarge != IntPtr.Zero) DestroyIcon(newLarge);
            if (newSmall != IntPtr.Zero) DestroyIcon(newSmall);
            return;
        }
        SendMessage(window, 0x0080, (IntPtr)1, newLarge);     // WM_SETICON, ICON_BIG
        SendMessage(window, 0x0080, (IntPtr)0, newSmall);     // WM_SETICON, ICON_SMALL
        if (largeIcon != IntPtr.Zero) DestroyIcon(largeIcon);
        if (smallIcon != IntPtr.Zero) DestroyIcon(smallIcon);
        largeIcon = newLarge;
        smallIcon = newSmall;
        given = (variant, large, small);
    }

    /// <summary>The picture in the title bar: the icon file's own picture of the size the screen's scale asks for.</summary>
    private void Show(IconVariant variant, int pixels)
    {
        if (picture == (variant, pixels)) return;
        try
        {
            var image = PictureOf(variant, pixels) ?? throw new InvalidDataException();
            title.Source = image;
            title.Visibility = Visibility.Visible;
            picture = (variant, pixels);
        }
        catch (Exception)
        {
            // (A title bar without the picture, rather than no window.)
            title.Visibility = Visibility.Collapsed;
            picture = null;
        }
    }

    /// <summary>The icon file's own picture of a size (or the next larger one it has), for a place in a window that
    /// shows the icon; null when the file has none.</summary>
    public static BitmapImage? PictureOf(IconVariant variant, int pixels)
    {
        var file = File.ReadAllBytes(Path.Combine(AppContext.BaseDirectory, "Assets", IconChoice.FileName(variant)));
        if (IconChoice.Picture(file, pixels) is not { } found) return null;
        using var stream = new Windows.Storage.Streams.InMemoryRandomAccessStream();
        using (var writer = new Windows.Storage.Streams.DataWriter(stream))
        {
            writer.WriteBytes(file.AsSpan(found.Offset, found.Length).ToArray());
            writer.StoreAsync().AsTask().GetAwaiter().GetResult();
            writer.DetachStream();
        }
        stream.Seek(0);
        var image = new BitmapImage();
        image.SetSource(stream);
        return image;
    }

    /// <summary>The icon for a surface of the window itself: by the window's appearance, as the title bar's.</summary>
    public static IconVariant ForWindow(bool dark) => IconChoice.ForTitleBar(dark, HighContrast());

    /// <summary>"Windows mode": 1 light, 0 dark, null when the system has no such setting.</summary>
    private static int? WindowsModeIsLight()
    {
        try
        {
            using var key = Microsoft.Win32.Registry.CurrentUser.OpenSubKey(@"Software\Microsoft\Windows\CurrentVersion\Themes\Personalize");
            return key?.GetValue("SystemUsesLightTheme") as int?;
        }
        catch (Exception) { return null; }
    }

    private static bool HighContrast()
    {
        try { return new Windows.UI.ViewManagement.AccessibilitySettings().HighContrast; } catch (Exception) { return false; }
    }
}
