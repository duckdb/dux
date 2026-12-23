// Terminal mode on screen: the screen of the terminal emulation in the core (DuckDB's command line client on
// the system's pseudo-console), as lines of text in a fixed-width font, with what is typed sent to it.
using System;
using System.Linq;
using System.Text;
using System.Text.Json;
using Microsoft.UI;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Automation;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Documents;
using Microsoft.UI.Xaml.Input;
using Microsoft.UI.Xaml.Media;
using Microsoft.UI.Xaml.Shapes;
using Windows.ApplicationModel.DataTransfer;
using Windows.System;
using Windows.UI;

namespace Dux;

internal sealed class TerminalPane : UserControl
{
    private readonly Grid surface = new();
    private readonly Canvas behind = new();
    private readonly RichTextBlock text = new() { IsTextSelectionEnabled = false, TextWrapping = TextWrapping.NoWrap };
    private readonly FontFamily font = new("Cascadia Mono, Consolas");
    private const double FontPixels = 14;
    private double cellWidth = 8.2, cellHeight = 19;
    private bool dirty = true, focused;
    private int columns, rows;

    public TerminalPane()
    {
        IsTabStop = true;
        UseSystemFocusVisuals = false;
        AutomationProperties.SetAutomationId(this, "Terminal.Screen");
        text.FontFamily = font;
        text.FontSize = FontPixels;
        text.Margin = new Thickness(12, 8, 12, 8);
        behind.Margin = text.Margin;
        surface.Children.Add(behind);
        surface.Children.Add(text);
        Content = surface;
        Loaded += (_, _) => { Measure(); Resized(); Paint(); };
        SizeChanged += (_, _) => Resized();
        ActualThemeChanged += (_, _) => { dirty = true; Paint(); };
        // A click puts the keyboard here, and stays here: a press that nobody says they handled goes on up to the
        // window's own scroll viewer, which then takes the keyboard for itself.
        surface.Background = new SolidColorBrush(Colors.Transparent);
        behind.IsHitTestVisible = false;
        text.IsHitTestVisible = false;
        IsTapEnabled = true;
        PointerPressed += (_, args) => { Focus(FocusState.Pointer); args.Handled = true; };
        PointerReleased += (_, args) => { args.Handled = true; };
        Tapped += (_, args) => { Focus(FocusState.Pointer); args.Handled = true; };
        GotFocus += (_, _) => { focused = true; dirty = true; };
        LostFocus += (_, _) => { focused = false; dirty = true; };
        CharacterReceived += (_, args) =>
        {
            if (swallow) { swallow = false; args.Handled = true; return; }
            // (Ctrl+Shift+K is the window's Clear; the character the system makes of it is not the client's.)
            if (args.Character == '\v' && Down(VirtualKey.Control) && Down(VirtualKey.Shift)) { args.Handled = true; return; }
            Core.Call("terminalType", ("text", args.Character.ToString()));
            args.Handled = true;
        };
        PreviewKeyDown += OnKey;
        var paste = new MenuFlyoutItem { Text = "Paste", Icon = new SymbolIcon(Symbol.Paste) };
        paste.Click += (_, _) => Paste();
        var copy = new MenuFlyoutItem { Text = "Copy Screen", Icon = new SymbolIcon(Symbol.Copy) };
        copy.Click += (_, _) => { var package = new DataPackage(); package.SetText(screenText); Clipboard.SetContent(package); };
        var clear = new MenuFlyoutItem { Text = "Clear", Icon = new SymbolIcon(Symbol.Clear) };
        AutomationProperties.SetAutomationId(clear, "Terminal.Clear");
        clear.Click += (_, _) => Clear();
        var menu = new MenuFlyout();
        menu.Items.Add(copy);
        menu.Items.Add(paste);
        menu.Items.Add(new MenuFlyoutSeparator());
        menu.Items.Add(clear);
        ContextFlyout = menu;
    }

    private bool swallow;
    private string screenText = "";
    private bool Dark => ActualTheme == ElementTheme.Dark;

    /// <summary>The size of one character's cell, measured with the font the screen is drawn with.</summary>
    private void Measure()
    {
        var probe = new TextBlock { FontFamily = font, FontSize = FontPixels, Text = new string('M', 40) };
        probe.Measure(new Windows.Foundation.Size(double.PositiveInfinity, double.PositiveInfinity));
        if (probe.DesiredSize.Width > 0) cellWidth = probe.DesiredSize.Width / 40;
        cellHeight = Math.Ceiling(FontPixels * 1.36);
    }

    private void Resized()
    {
        if (ActualWidth < 50 || ActualHeight < 50) return;
        var newColumns = Math.Max(20, (int)((ActualWidth - 24) / cellWidth));
        var newRows = Math.Max(4, (int)((ActualHeight - 16) / cellHeight));
        if (newColumns == columns && newRows == rows) return;
        columns = newColumns;
        rows = newRows;
        Core.Call("terminalSize", ("columns", columns), ("rows", rows));
        dirty = true;
    }

    public void Changed() { dirty = true; }

    /// <summary>View > Clear: the screen and the lines above it go. At its prompt the client draws the prompt
    /// again; a statement that runs goes on, and what it prints afterwards stays (the core's TerminalSession).</summary>
    public void Clear()
    {
        Core.Call("terminalClear");
        dirty = true;
        Focus(FocusState.Programmatic);
    }

    private static Color Parse(string hex) => Color.FromArgb(255, Convert.ToByte(hex.Substring(1, 2), 16), Convert.ToByte(hex.Substring(3, 2), 16), Convert.ToByte(hex.Substring(5, 2), 16));

    /// <summary>Draws the screen when it changed (called on the window's timer).</summary>
    public void Paint()
    {
        if (!dirty || Visibility != Visibility.Visible) return;
        dirty = false;
        var dark = Dark;
        var back = dark ? Color.FromArgb(255, 0x1c, 0x1c, 0x1c) : Color.FromArgb(255, 0xfb, 0xfb, 0xfb);
        var fore = dark ? Color.FromArgb(255, 0xe6, 0xe6, 0xe6) : Color.FromArgb(255, 0x1a, 0x1a, 0x1a);
        surface.Background = new SolidColorBrush(back);
        var screen = Core.Call("terminalScreen", ("dark", dark));
        var paragraph = new Paragraph { LineHeight = cellHeight, LineStackingStrategy = LineStackingStrategy.BlockLineHeight };
        behind.Children.Clear();
        var all = new StringBuilder();
        var y = 0;
        if (screen.Part("lines") is JsonElement lines)
        {
            foreach (var line in lines.EnumerateArray())
            {
                var x = 0;
                var lineText = new StringBuilder();
                foreach (var run in line.EnumerateArray())
                {
                    var content = run.Text("t");
                    var foreground = run.Text("f") is { Length: 7 } f ? Parse(f) : fore;
                    Color? background = run.Text("b") is { Length: 7 } b ? Parse(b) : null;
                    if (run.Flag("i")) { var was = foreground; foreground = background ?? back; background = was; }
                    if (run.Flag("dim")) foreground = Color.FromArgb(150, foreground.R, foreground.G, foreground.B);
                    var cells = content.EnumerateRunes().Count();
                    if (background is Color fill)
                    {
                        var box = new Rectangle { Width = cells * cellWidth, Height = cellHeight, Fill = new SolidColorBrush(fill) };
                        Canvas.SetLeft(box, x * cellWidth);
                        Canvas.SetTop(box, y * cellHeight);
                        behind.Children.Add(box);
                    }
                    var piece = new Run { Text = content, Foreground = new SolidColorBrush(foreground) };
                    if (run.Flag("bold")) piece.FontWeight = Microsoft.UI.Text.FontWeights.Bold;
                    if (run.Flag("u")) piece.TextDecorations = Windows.UI.Text.TextDecorations.Underline;
                    paragraph.Inlines.Add(piece);
                    lineText.Append(content);
                    x += cells;
                }
                paragraph.Inlines.Add(new LineBreak());
                all.AppendLine(lineText.ToString().TrimEnd());
                y++;
            }
        }
        if (screen.Part("cursor") is JsonElement cursor && cursor.Flag("shown"))
        {
            var caret = new Rectangle { Width = focused ? cellWidth : cellWidth - 1, Height = cellHeight - 1, Opacity = focused ? 0.55 : 1 };
            if (focused) caret.Fill = new SolidColorBrush(fore); else { caret.Stroke = new SolidColorBrush(fore); caret.StrokeThickness = 1; }
            Canvas.SetLeft(caret, cursor.Number("x") * cellWidth);
            Canvas.SetTop(caret, cursor.Number("y") * cellHeight);
            behind.Children.Add(caret);
        }
        text.Blocks.Clear();
        text.Blocks.Add(paragraph);
        screenText = all.ToString().TrimEnd();
        // (What a screen reader, and a program that checks the window, reads.)
        AutomationProperties.SetName(this, screenText);
    }

    private static bool Down(VirtualKey key) =>
        Microsoft.UI.Input.InputKeyboardSource.GetKeyStateForCurrentThread(key).HasFlag(Windows.UI.Core.CoreVirtualKeyStates.Down);

    private void OnKey(object sender, KeyRoutedEventArgs args)
    {
        var control = Down(VirtualKey.Control);
        string? name = args.Key switch
        {
            VirtualKey.Up => "up", VirtualKey.Down => "down", VirtualKey.Left => "left", VirtualKey.Right => "right",
            VirtualKey.Home => "home", VirtualKey.End => "end", VirtualKey.PageUp => "pageup", VirtualKey.PageDown => "pagedown",
            VirtualKey.Delete => "delete",
            // (F1, F10 and F11 stay the window's: the help, the menu, the full screen; F6 goes round the panes.)
            >= VirtualKey.F1 and <= VirtualKey.F12 when args.Key is not (VirtualKey.F6 or VirtualKey.F1 or VirtualKey.F10 or VirtualKey.F11) => "f" + (args.Key - VirtualKey.F1 + 1),
            _ => null,
        };
        if (name != null) { Core.Call("terminalKey", ("key", name), ("control", control)); args.Handled = true; return; }
        if (args.Key == VirtualKey.Tab) { if (Down(VirtualKey.Shift)) Core.Call("terminalKey", ("key", "backtab")); else Core.Call("terminalType", ("text", "\t")); args.Handled = true; return; }
        // Ctrl+V and Ctrl+Shift+V paste, as in Windows Terminal. (Ctrl+C goes to the client, which stops what runs.)
        if (args.Key == VirtualKey.V && control) { swallow = true; Paste(); args.Handled = true; return; }
        if (args.Key == VirtualKey.Insert && Down(VirtualKey.Shift)) { Paste(); args.Handled = true; }
    }

    private async void Paste()
    {
        var content = Clipboard.GetContent();
        if (!content.Contains(StandardDataFormats.Text)) return;
        var pasted = await content.GetTextAsync();
        if (pasted.Length > 0) Core.Call("terminalType", ("text", pasted));
    }
}
