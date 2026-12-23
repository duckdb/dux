// Which of the app's icons a surface gets. There are three (scripts/make-windows-icon.swift draws them): the dark
// disc with the yellow shapes for a light surface, the yellow disc with the dark shapes for a dark one, and the
// dark disc with a yellow ring for a surface nobody knows the colour of.
//
// Windows has two settings, and the window's icons sit on surfaces that follow different ones:
//   - the taskbar's button and the window switcher are Windows' own surfaces: they follow "Windows mode"
//     (SystemUsesLightTheme);
//   - the title bar is the window's: it follows the appearance the window has, which is "app mode"
//     (AppsUseLightTheme) unless Settings in the app says otherwise.
// In high contrast the colours are the person's own and can be anything: the icon for every surface.
//
// Only a window that runs can choose. What Windows shows without asking the window (the program's file, the
// shortcut in the Start menu, a pinned button while the app does not run, the list of installed apps) is one
// picture in a file: Assets\DUX.ico, the icon for every surface.
//
// Nothing here touches the window or the system: Windows\DUX.Tests runs it.
using System;

namespace Dux;

internal enum IconVariant
{
    /// <summary>For a light surface: the dark disc, yellow shapes.</summary>
    Light,
    /// <summary>For a dark surface: the yellow disc, dark shapes.</summary>
    Dark,
    /// <summary>For any surface: the dark disc with a yellow ring.</summary>
    Both,
}

internal static class IconChoice
{
    /// <summary>The icon of the taskbar's button and of the window switcher: the window's two icons, the large
    /// and the small one.</summary>
    /// <param name="windowsModeIsLight">The value of SystemUsesLightTheme; null when the system has none.</param>
    public static IconVariant ForTaskbar(int? windowsModeIsLight, bool highContrast) =>
        highContrast || windowsModeIsLight == null ? IconVariant.Both : windowsModeIsLight != 0 ? IconVariant.Light : IconVariant.Dark;

    /// <summary>The picture in the window's title bar, which the window draws itself.</summary>
    /// <param name="windowIsDark">Whether the window is drawn dark, by the system's setting or by the app's own.</param>
    public static IconVariant ForTitleBar(bool windowIsDark, bool highContrast) =>
        highContrast ? IconVariant.Both : windowIsDark ? IconVariant.Dark : IconVariant.Light;

    /// <summary>The file of an icon, in Assets beside the program.</summary>
    public static string FileName(IconVariant variant) => variant switch
    {
        IconVariant.Light => "dux-light.ico",
        IconVariant.Dark => "dux-dark.ico",
        _ => "DUX.ico",
    };

    /// <summary>Whether a message to the window can mean that another icon is due: a setting changed (the two
    /// modes arrive as WM_SETTINGCHANGE with "ImmersiveColorSet", high contrast as one without a name or as a
    /// change of the system's colours or of its theme), or the window is on a screen of another scale.</summary>
    public static bool MayChangeTheIcon(uint message) => message is 0x001A or 0x0015 or 0x031A or 0x02E0;

    /// <summary>The pixels of the title bar's picture, which is 16 of the window's units wide.</summary>
    public static int TitlePixels(double scale) => Math.Max(16, (int)Math.Round(16 * (scale > 0 ? scale : 1)));

    /// <summary>The picture of an icon file that suits a size: the one of that size, else the next larger one,
    /// else the largest. The file's pictures are PNG files (as the script writes them); the answer is where
    /// one is in the file, or null when the file is not such an icon file.</summary>
    public static (int Offset, int Length, int Pixels)? Picture(ReadOnlySpan<byte> file, int pixels)
    {
        if (file.Length < 6 || file[0] != 0 || file[1] != 0 || file[2] != 1 || file[3] != 0) return null;
        var count = file[4] | file[5] << 8;
        if (count == 0 || file.Length < 6 + 16 * count) return null;
        (int Offset, int Length, int Pixels)? best = null;
        for (var i = 0; i < count; i++)
        {
            var entry = file.Slice(6 + 16 * i, 16);
            var size = entry[0] == 0 ? 256 : entry[0];
            var length = BitConverter.ToInt32(entry.Slice(8, 4));
            var offset = BitConverter.ToInt32(entry.Slice(12, 4));
            if (length < 8 || offset < 0 || (long)offset + length > file.Length) return null;
            // (A PNG file begins with these four bytes.)
            if (file[offset] != 0x89 || file[offset + 1] != 0x50 || file[offset + 2] != 0x4E || file[offset + 3] != 0x47) return null;
            var better = best is not { } b
                || (b.Pixels < pixels ? size > b.Pixels : size >= pixels && size < b.Pixels);
            if (better) best = (offset, length, size);
        }
        return best;
    }
}
