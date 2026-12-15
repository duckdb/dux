// Small things the views share: the system's brushes and text styles by name, a box for code, a quiet button.
using System;
using System.Collections.Generic;
using System.Linq;
using System.Text.Json;
using Microsoft.UI.Text;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Automation;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Documents;
using Microsoft.UI.Xaml.Media;
using Windows.ApplicationModel.DataTransfer;

namespace Dux;

internal static class Ui
{
    public static readonly FontFamily Mono = new("Cascadia Mono, Consolas");

    /// <summary>The appearance the person chose in Settings; Default follows the system.</summary>
    public static ElementTheme Theme = ElementTheme.Default;

    /// <summary>A brush of the system's by its name, in the appearance the window has (the app's resources know only the system's).</summary>
    public static Brush Brush(string name)
    {
        if (Theme != ElementTheme.Default && Find(Application.Current.Resources, Theme == ElementTheme.Dark ? "Default" : "Light", name) is Brush chosen) return chosen;
        return (Brush)Application.Current.Resources[name];
    }

    private static object? Find(ResourceDictionary dictionary, string theme, string name)
    {
        if (dictionary.ThemeDictionaries.TryGetValue(theme, out var found) && found is ResourceDictionary themed && themed.TryGetValue(name, out var value)) return value;
        foreach (var merged in dictionary.MergedDictionaries) { if (Find(merged, theme, name) is object inner) return inner; }
        return null;
    }
    public static Style Style(string name) => (Style)Application.Current.Resources[name];
    public static Brush Secondary => Brush("TextFillColorSecondaryBrush");
    public static Brush Tertiary => Brush("TextFillColorTertiaryBrush");

    public static TextBlock Caption(string text, Brush? brush = null) =>
        new() { Text = text, Style = Style("CaptionTextBlockStyle"), Foreground = brush ?? Secondary, TextWrapping = TextWrapping.Wrap, VerticalAlignment = VerticalAlignment.Center };

    public static FontIcon Icon(string glyph, double size = 14, Brush? brush = null)
    {
        var icon = new FontIcon { Glyph = glyph, FontSize = size };
        if (brush != null) icon.Foreground = brush;
        return icon;
    }

    /// <summary>A block of code or SQL: a quiet background, rounded, the text in the fixed-width font and selectable.</summary>
    /// <param name="sql">The text is SQL: its words are in the editor's colours (the core says which, by the editor's own rules).</param>
    public static Border CodeBox(string text, double size = 13, int maxLines = 0, string? automationId = null, bool sql = false)
    {
        var block = new TextBlock { Text = text.Replace("\r\n", "\n").TrimEnd('\n'), FontFamily = Mono, FontSize = size, TextWrapping = TextWrapping.Wrap, IsTextSelectionEnabled = true, LineHeight = size * 1.45 };
        if (sql)
        {
            var shown = block.Text;
            JsonElement? runs = null;
            void Colour()
            {
                // (In high contrast the system's colours are the text's, as in the editor.)
                bool contrast;
                try { contrast = new Windows.UI.ViewManagement.AccessibilitySettings().HighContrast; } catch (Exception) { contrast = false; }
                if (contrast) { block.Text = shown; return; }
                runs ??= Core.Call("sqlColours", ("text", shown)).Part("runs");
                var roles = Palette(block.ActualTheme == ElementTheme.Dark);
                block.Inlines.Clear();
                int at = 0, n = 0, start = 0, length = 0;
                foreach (var value in runs!.Value.EnumerateArray())
                {
                    var number = value.GetInt32();
                    if (n % 3 == 0) start = number; else if (n % 3 == 1) length = number;
                    else if (start >= at && start + length <= shown.Length && number < roles.Length)
                    {
                        if (start > at) block.Inlines.Add(new Run { Text = shown.Substring(at, start - at) });
                        block.Inlines.Add(new Run { Text = shown.Substring(start, length), Foreground = roles[number] });
                        at = start + length;
                    }
                    n++;
                }
                if (at < shown.Length) block.Inlines.Add(new Run { Text = shown.Substring(at) });
            }
            block.Loaded += (_, _) => Colour();
            block.ActualThemeChanged += (_, _) => Colour();
        }
        if (maxLines > 0) { block.MaxLines = maxLines; block.TextTrimming = TextTrimming.CharacterEllipsis; }
        if (automationId != null) { AutomationProperties.SetAutomationId(block, automationId); AutomationProperties.SetName(block, text); }
        return new Border
        {
            Background = Brush("ControlFillColorDefaultBrush"), BorderBrush = Brush("ControlStrokeColorDefaultBrush"), BorderThickness = new Thickness(1),
            CornerRadius = new CornerRadius(6), Padding = new Thickness(12, 8, 12, 9), Child = block, HorizontalAlignment = HorizontalAlignment.Left,
        };
    }

    private static readonly Dictionary<bool, SolidColorBrush[]> palettes = new();

    /// <summary>The editor's colours of the kinds of words, in light or in dark.</summary>
    private static SolidColorBrush[] Palette(bool dark)
    {
        if (palettes.TryGetValue(dark, out var known)) return known;
        var made = Core.Call("editorPalette", ("dark", dark)).Part("roles")!.Value.EnumerateArray().Select(role =>
        {
            var hex = role.GetString()!.TrimStart('#');
            return new SolidColorBrush(Windows.UI.Color.FromArgb(255, Convert.ToByte(hex.Substring(0, 2), 16), Convert.ToByte(hex.Substring(2, 2), 16), Convert.ToByte(hex.Substring(4, 2), 16)));
        }).ToArray();
        palettes[dark] = made;
        return made;
    }

    /// <summary>A small button with a glyph before its words (the "SQL", "Copy", "Chart" of an answer).</summary>
    public static Button Small(string title, string? glyph, string id, Action action, string? tip = null)
    {
        var button = new Button { Padding = new Thickness(8, 3, 10, 4), MinHeight = 0 };
        Fill(button, title, glyph);
        Name(button, id, title);
        if (tip != null) ToolTipService.SetToolTip(button, tip);
        button.Click += (_, _) => action();
        return button;
    }

    public static void Fill(ContentControl button, string title, string? glyph)
    {
        var row = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 6 };
        if (glyph != null) row.Children.Add(Icon(glyph, 12));
        if (title.Length > 0) row.Children.Add(new TextBlock { Text = title, Style = Style("CaptionTextBlockStyle"), VerticalAlignment = VerticalAlignment.Center });
        button.Content = row;
    }

    /// <summary>A line that looks like text and acts when clicked (a disclosure, a suggestion).</summary>
    public static Button Quiet(UIElement content, string id, string name, Action action)
    {
        var button = new Button
        {
            Content = content, Padding = new Thickness(4, 2, 6, 2), MinHeight = 0, BorderThickness = new Thickness(0),
            Background = new SolidColorBrush(Microsoft.UI.Colors.Transparent), HorizontalContentAlignment = HorizontalAlignment.Left,
        };
        Name(button, id, name);
        button.Click += (_, _) => action();
        return button;
    }

    public static void Name(DependencyObject element, string id, string name)
    {
        AutomationProperties.SetAutomationId(element, id);
        AutomationProperties.SetName(element, name);
    }

    public static void Copy(string text)
    {
        var package = new DataPackage();
        package.SetText(text);
        Clipboard.SetContent(package);
    }

    public static Windows.UI.Text.FontWeight SemiBold => FontWeights.SemiBold;
}
