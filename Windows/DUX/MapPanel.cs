// The map panel: one or several geometries on the world's outlines, to be panned and zoomed, as on the Mac.
//
// What the hands do:
//   drag                                     moves the map
//   Ctrl + wheel (in a window: the wheel)    zooms, around the pointer
//   double click (with Shift: out)           zooms by two, around the pointer
//   + and −                                  zoom, around the middle;  arrows move;  0 is back to all geometries
// Under the pointer the coordinate is read out, as fine as the zoom can tell apart.
//
// The picture is the core's (MapCore.swift: the shared code decides what is on it, GDI+ draws it); this control
// shows it. While a gesture runs, the picture it has is moved and scaled, and the real one is asked for when the
// gesture has settled, so the core is not asked for a drawing with every step of the pointer.
using System;
using System.Collections.Generic;
using System.IO;
using System.Numerics;
using System.Runtime.InteropServices;
using System.Text.Json;
using Microsoft.UI.Input;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Automation;
using Microsoft.UI.Xaml.Automation.Peers;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Input;
using Microsoft.UI.Xaml.Markup;
using Microsoft.UI.Xaml.Media;
using Microsoft.UI.Xaml.Media.Imaging;
using Windows.System;

namespace Dux;

internal sealed class MapPanel : UserControl
{
    /// <summary>How long after the last step of a gesture the map is drawn in full again (the Mac's MapPanelView.settleDelay).</summary>
    public static readonly TimeSpan SettleDelay = TimeSpan.FromMilliseconds(180);

    /// <summary>The panel of the core this control shows (MapPanels.open).</summary>
    public string PanelId { get; }
    /// <summary>Inside something that scrolls (a row of the grid): the plain wheel is left to that, and there is a button for a window.</summary>
    public bool Inline { get; }
    /// <summary>The button "Open in a Window" of an inline panel.</summary>
    public event Action? OpenInWindow;
    /// <summary>Escape, while the map has the keys.</summary>
    public event Action? EscapePressed;
    /// <summary>The core has no panel of this id (any more).</summary>
    public event Action? Gone;
    /// <summary>A picture arrived: its number (for checks).</summary>
    public event Action<int>? Shown;

    /// <summary>How far the buttons and the read-out stay from the right edge (more where a scroll bar lies over that edge).</summary>
    public double TrailingInset
    {
        get => trailing;
        set { trailing = value; buttons.Margin = new Thickness(0, 10, value, 0); readout.Margin = new Thickness(0, 0, value, 10); }
    }

    private const string Xmlns = "xmlns='http://schemas.microsoft.com/winfx/2006/xaml/presentation' xmlns:x='http://schemas.microsoft.com/winfx/2006/xaml'";

    // The quiet box the buttons and the read-out stand on reads over land and water in both appearances (the Mac's
    // values); with high contrast it is the system's own.
    private static string ButtonXaml(string glyph) =>
        $"<Button {Xmlns} Width='30' Height='26' Padding='0' MinWidth='0' MinHeight='0' CornerRadius='5' BorderThickness='1'>" +
        "<Button.Resources><ResourceDictionary><ResourceDictionary.ThemeDictionaries>" +
        "<ResourceDictionary x:Key='Light'><SolidColorBrush x:Key='ButtonBackground' Color='#EBFFFFFF'/><SolidColorBrush x:Key='ButtonBackgroundPointerOver' Color='#FFF2F2F2'/>" +
        "<SolidColorBrush x:Key='ButtonBackgroundPressed' Color='#FFD9D9D9'/><SolidColorBrush x:Key='ButtonBorderBrush' Color='#22000000'/>" +
        "<SolidColorBrush x:Key='ButtonBorderBrushPointerOver' Color='#33000000'/><SolidColorBrush x:Key='ButtonBorderBrushPressed' Color='#33000000'/></ResourceDictionary>" +
        "<ResourceDictionary x:Key='Default'><SolidColorBrush x:Key='ButtonBackground' Color='#E6292929'/><SolidColorBrush x:Key='ButtonBackgroundPointerOver' Color='#F03A3A3A'/>" +
        "<SolidColorBrush x:Key='ButtonBackgroundPressed' Color='#F04D4D4D'/><SolidColorBrush x:Key='ButtonBorderBrush' Color='#2EFFFFFF'/>" +
        "<SolidColorBrush x:Key='ButtonBorderBrushPointerOver' Color='#40FFFFFF'/><SolidColorBrush x:Key='ButtonBorderBrushPressed' Color='#40FFFFFF'/></ResourceDictionary>" +
        "<ResourceDictionary x:Key='HighContrast'><SolidColorBrush x:Key='ButtonBackground' Color='{ThemeResource SystemColorButtonFaceColor}'/>" +
        "<SolidColorBrush x:Key='ButtonBorderBrush' Color='{ThemeResource SystemColorButtonTextColor}'/></ResourceDictionary>" +
        "</ResourceDictionary.ThemeDictionaries></ResourceDictionary></Button.Resources>" +
        $"<FontIcon Glyph='{glyph}' FontSize='13' Foreground='{{ThemeResource TextFillColorPrimaryBrush}}'/></Button>";

    private const string ReadoutXaml =
        "<Grid " + Xmlns + " HorizontalAlignment='Right' VerticalAlignment='Bottom' IsHitTestVisible='False' Visibility='Collapsed'>" +
        "<Grid.Resources><ResourceDictionary><ResourceDictionary.ThemeDictionaries>" +
        "<ResourceDictionary x:Key='Light'><SolidColorBrush x:Key='MapPlate' Color='#E0FFFFFF'/></ResourceDictionary>" +
        "<ResourceDictionary x:Key='Default'><SolidColorBrush x:Key='MapPlate' Color='#D91F1F1F'/></ResourceDictionary>" +
        "<ResourceDictionary x:Key='HighContrast'><SolidColorBrush x:Key='MapPlate' Color='{ThemeResource SystemColorWindowColor}'/></ResourceDictionary>" +
        "</ResourceDictionary.ThemeDictionaries></ResourceDictionary></Grid.Resources>" +
        "<Border CornerRadius='5' Padding='7,3,7,4' Background='{ThemeResource MapPlate}'>" +
        "<TextBlock FontSize='11' Foreground='{ThemeResource TextFillColorPrimaryBrush}' Typography.NumeralAlignment='Tabular'/></Border></Grid>";

    private readonly Grid root = new();
    private readonly Image picture = new() { Stretch = Stretch.Fill, HorizontalAlignment = HorizontalAlignment.Left, VerticalAlignment = VerticalAlignment.Top, IsHitTestVisible = false };
    private readonly MatrixTransform placed = new();
    private readonly StackPanel buttons = new() { Orientation = Orientation.Horizontal, Spacing = 4, HorizontalAlignment = HorizontalAlignment.Right, VerticalAlignment = VerticalAlignment.Top, Margin = new Thickness(0, 10, 10, 0) };
    private readonly Grid readout = (Grid)XamlReader.Load(ReadoutXaml);
    private readonly TextBlock readoutText;
    private XamlRoot? watched;
    private readonly DispatcherTimer settle = new() { Interval = SettleDelay };
    private readonly DispatcherTimer resized = new() { Interval = TimeSpan.FromMilliseconds(60) };
    private readonly string automationId;
    private double trailing = 10;

    // The gesture: the steps not yet sent, where they put the picture (pending), and where the steps that were sent
    // and whose picture has not arrived yet put it (flying). The picture on screen is the last one through both.
    private readonly List<Dictionary<string, object>> steps = new();
    private Matrix3x2 pending = Matrix3x2.Identity, flying = Matrix3x2.Identity;
    private double zoomPending = 1, zoomFlying = 1, downPending, downFlying;
    private int wanted, shown;
    private bool listening, gone, noted;
    private string askedFor = "";
    // How far a gesture can go from the picture on screen, as the core said with it.
    private double zoomOut, zoomIn = double.PositiveInfinity, panUp = double.PositiveInfinity, panDown = double.PositiveInfinity;
    private Windows.Foundation.Point? dragFrom;
    private uint dragPointer;

    /// <summary>`automationId` is the panel's name for UI Automation; its buttons are `automationId`.ZoomOut, .ZoomIn, .ZoomToFit and .OpenInWindow, the read-out .Readout.</summary>
    public MapPanel(string panelId, string automationId, bool inline)
    {
        PanelId = panelId;
        Inline = inline;
        this.automationId = automationId;
        IsTabStop = true;
        UseSystemFocusVisuals = true;
        HorizontalAlignment = HorizontalAlignment.Stretch;
        VerticalAlignment = VerticalAlignment.Stretch;
        AutomationProperties.SetAutomationId(this, automationId);
        AutomationProperties.SetName(this, "Map");

        picture.RenderTransform = placed;
        root.Children.Add(picture);
        buttons.Children.Add(MakeButton("&#xE71F;", "Zoom Out", "ZoomOut", () => Zoom(0.5, null, now: true)));
        buttons.Children.Add(MakeButton("&#xE8A3;", "Zoom In", "ZoomIn", () => Zoom(2, null, now: true)));
        buttons.Children.Add(MakeButton("&#xE9A6;", "Zoom to Fit", "ZoomToFit", Fit));
        if (inline) buttons.Children.Add(MakeButton("&#xE8A7;", "Open in a Window", "OpenInWindow", () => OpenInWindow?.Invoke()));
        root.Children.Add(buttons);
        readout.Margin = new Thickness(0, 0, trailing, 10);
        readoutText = (TextBlock)((Border)readout.Children[0]).Child;
        AutomationProperties.SetAutomationId(readoutText, automationId + ".Readout");
        root.Children.Add(readout);
        Content = root;
        Ground();

        settle.Tick += (_, _) => Send();
        resized.Tick += (_, _) => { resized.Stop(); Ask(); };
        SizeChanged += (_, e) =>
        {
            root.Clip = new RectangleGeometry { Rect = new Windows.Foundation.Rect(0, 0, e.NewSize.Width, e.NewSize.Height) };
            // (A row being dragged taller changes size many times a second: one picture when it rests.)
            if (shown == 0) Ask(); else { resized.Stop(); resized.Start(); }
        };
        Loaded += (_, _) =>
        {
            if (!listening) { Core.Event += OnEvent; listening = true; }
            if (watched != null) watched.Changed -= OnRootChanged;
            watched = XamlRoot;
            if (watched != null) watched.Changed += OnRootChanged;
            askedFor = "";
            Ask();
        };
        Unloaded += (_, _) =>
        {
            // (Moved from one row's place to another's, the panel is told that it left after it is told that it came:
            // it is still there then, and goes on listening.)
            if (IsLoaded) return;
            if (listening) { Core.Event -= OnEvent; listening = false; }
            if (watched != null) { watched.Changed -= OnRootChanged; watched = null; }
            settle.Stop();
            resized.Stop();
        };
        ActualThemeChanged += (_, _) => { Ground(); Ask(); };

        PointerPressed += OnPressed;
        PointerMoved += OnMoved;
        PointerReleased += OnReleased;
        PointerCanceled += OnReleased;
        PointerCaptureLost += (_, _) => { if (dragFrom != null) { dragFrom = null; Send(); } };
        PointerExited += (_, _) => { if (dragFrom == null) readout.Visibility = Visibility.Collapsed; };
        PointerWheelChanged += OnWheel;
        DoubleTapped += OnDoubleTapped;
        KeyDown += OnKey;
    }

    private Button MakeButton(string glyph, string name, string id, Action action)
    {
        var button = (Button)XamlReader.Load(ButtonXaml(glyph));
        Ui.Name(button, automationId + "." + id, name);
        ToolTipService.SetToolTip(button, name);
        button.Click += (_, _) => action();
        // (A double click on a button is two clicks of it, not a zoom of the map under it.)
        button.DoubleTapped += (_, e) => e.Handled = true;
        return button;
    }

    /// <summary>What shows where the picture is not (yet): the map's water, or the plain ground of a map without the world.</summary>
    private void Ground()
    {
        var dark = ActualTheme == ElementTheme.Dark;
        var color = noted ? (dark ? Windows.UI.Color.FromArgb(255, 0x1e, 0x1e, 0x1e) : Windows.UI.Color.FromArgb(255, 0xff, 0xff, 0xff))
                          : (dark ? Windows.UI.Color.FromArgb(255, 0x16, 0x1b, 0x21) : Windows.UI.Color.FromArgb(255, 0xdd, 0xe8, 0xf0));
        root.Background = new SolidColorBrush(color);
    }

    protected override AutomationPeer OnCreateAutomationPeer() => new Peer(this);

    /// <summary>For a screen reader the panel is a picture called by what it shows; where the view is, is its help text.</summary>
    private sealed class Peer : FrameworkElementAutomationPeer
    {
        public Peer(MapPanel owner) : base(owner) { }
        protected override AutomationControlType GetAutomationControlTypeCore() => AutomationControlType.Image;
        protected override string GetLocalizedControlTypeCore() => "map";
        protected override string GetClassNameCore() => "MapPanel";
        protected override bool IsControlElementCore() => true;
        protected override bool IsContentElementCore() => true;
        protected override bool IsKeyboardFocusableCore() => true;
    }

    // MARK: asking the core

    private void OnRootChanged(XamlRoot sender, XamlRootChangedEventArgs e) => Ask();

    /// <summary>The picture for the size, the scale and the appearance the control has now; nothing when it has that one.</summary>
    private void Ask()
    {
        if (gone || !listening || XamlRoot == null || ActualWidth < 8 || ActualHeight < 8) return;
        var now = $"{Math.Round(ActualWidth)}x{Math.Round(ActualHeight)}|{XamlRoot.RasterizationScale}|{ActualTheme}";
        if (now == askedFor && steps.Count == 0) return;
        Send();
    }

    /// <summary>Sends the gesture's steps (or none: the picture as it is) and waits for the picture.</summary>
    private void Send()
    {
        settle.Stop();
        if (gone || !listening || XamlRoot == null || ActualWidth < 8 || ActualHeight < 8) return;
        askedFor = $"{Math.Round(ActualWidth)}x{Math.Round(ActualHeight)}|{XamlRoot.RasterizationScale}|{ActualTheme}";
        var arguments = new List<(string, object?)>
        {
            ("id", PanelId), ("width", Math.Round(ActualWidth)), ("height", Math.Round(ActualHeight)), ("scale", XamlRoot.RasterizationScale), ("dark", ActualTheme == ElementTheme.Dark),
        };
        if (steps.Count > 0) arguments.Add(("steps", steps.ToArray())); else arguments.Add(("op", "show"));
        var answer = Core.Call("mapView", arguments.ToArray());
        if (answer.Flag("gone")) { gone = true; Gone?.Invoke(); return; }
        wanted = answer.Number("seq");
        steps.Clear();
        flying *= pending;
        zoomFlying *= zoomPending;
        downFlying += downPending;
        pending = Matrix3x2.Identity;
        zoomPending = 1;
        downPending = 0;
    }

    private void OnEvent(JsonElement e)
    {
        if (e.Text("event") != "map" || e.Text("id") != PanelId) return;
        var seq = e.Number("seq");
        // (A picture of a view the gesture has left already: the one that was asked for last is on its way.)
        if (seq < wanted) return;
        var file = e.Text("file");
        if (file.Length > 0)
        {
            try
            {
                var bitmap = new BitmapImage();
                using (var stream = File.OpenRead(file)) bitmap.SetSource(stream.AsRandomAccessStream());
                picture.Source = bitmap;
            }
            catch (IOException) { return; }
            catch (COMException) { return; }
            picture.Width = e.Part("width")?.GetDouble() ?? ActualWidth;
            picture.Height = e.Part("height")?.GetDouble() ?? ActualHeight;
        }
        shown = seq;
        flying = Matrix3x2.Identity;
        zoomFlying = 1;
        downFlying = 0;
        Place();
        zoomOut = e.Part("zoomOut")?.GetDouble() ?? 0;
        zoomIn = e.Part("zoomIn")?.GetDouble() ?? double.PositiveInfinity;
        panUp = e.Part("panUp")?.GetDouble() ?? double.PositiveInfinity;
        panDown = e.Part("panDown")?.GetDouble() ?? double.PositiveInfinity;
        var note = e.Text("note").Length > 0;
        if (note != noted) { noted = note; Ground(); }
        AutomationProperties.SetName(this, e.Text("spoken"));
        AutomationProperties.SetHelpText(this, e.Text("position"));
        Shown?.Invoke(seq);
    }

    // MARK: the gesture

    private void Place()
    {
        var m = flying * pending;
        placed.Matrix = new Matrix(m.M11, m.M12, m.M21, m.M22, m.M31, m.M32);
    }

    private void Step(string op, params (string Key, double Value)[] values)
    {
        // (Steps of the same kind, one after the other, are one: a drag is one distance, a turn of the wheel at one place one factor.)
        if (steps.Count > 0 && steps[^1] is var last && (string)last["op"] == op)
        {
            if (op == "pan") { last["dx"] = (double)last["dx"] + values[0].Value; last["dy"] = (double)last["dy"] + values[1].Value; return; }
            if (op == "zoom" && last.ContainsKey("x") == values.Length > 1 && (values.Length == 1 || ((double)last["x"] == values[1].Value && (double)last["y"] == values[2].Value)))
            {
                last["factor"] = (double)last["factor"] * values[0].Value;
                return;
            }
        }
        var step = new Dictionary<string, object> { ["op"] = op };
        foreach (var (key, value) in values) step[key] = value;
        steps.Add(step);
    }

    private void After(bool now)
    {
        Place();
        if (now) Send(); else { settle.Stop(); settle.Start(); }
    }

    /// <summary>The map follows by a distance. It stops where the world's upper or lower edge reaches the view's, as the real picture will.</summary>
    private void Pan(double dx, double dy, bool now)
    {
        if (zoomFlying * zoomPending == 1)
        {
            var down = downFlying + downPending;
            dy = Math.Clamp(down + dy, -panUp, panDown) - down;
        }
        if (dx == 0 && dy == 0) { if (now && steps.Count > 0) Send(); return; }
        pending *= Matrix3x2.CreateTranslation((float)dx, (float)dy);
        downPending += dy;
        Step("pan", ("dx", dx), ("dy", dy));
        After(now);
    }

    /// <summary>Zooms by a factor around a point of the control (the middle when there is none), within the limits of the map.</summary>
    private void Zoom(double factor, Windows.Foundation.Point? around, bool now)
    {
        var zoom = zoomFlying * zoomPending;
        factor = Math.Clamp(zoom * factor, zoomOut, zoomIn) / zoom;
        if (!(factor > 0) || Math.Abs(factor - 1) < 1e-9) { if (now && steps.Count > 0) Send(); return; }
        var at = around ?? new Windows.Foundation.Point(ActualWidth / 2, ActualHeight / 2);
        pending *= Matrix3x2.CreateScale((float)factor, new Vector2((float)at.X, (float)at.Y));
        zoomPending *= factor;
        if (around != null) Step("zoom", ("factor", factor), ("x", at.X), ("y", at.Y)); else Step("zoom", ("factor", factor));
        After(now);
    }

    /// <summary>Back to all geometries with a margin.</summary>
    private void Fit()
    {
        steps.Clear();
        steps.Add(new Dictionary<string, object> { ["op"] = "fit" });
        Send();
    }

    // MARK: the pointer and the keys

    private void OnPressed(object sender, PointerRoutedEventArgs e)
    {
        var point = e.GetCurrentPoint(this);
        if (!point.Properties.IsLeftButtonPressed && e.Pointer.PointerDeviceType == PointerDeviceType.Mouse) return;
        Focus(FocusState.Pointer);
        if (CapturePointer(e.Pointer))
        {
            dragFrom = point.Position;
            dragPointer = e.Pointer.PointerId;
        }
        e.Handled = true;
    }

    private void OnMoved(object sender, PointerRoutedEventArgs e)
    {
        var at = e.GetCurrentPoint(this).Position;
        if (dragFrom is Windows.Foundation.Point from && e.Pointer.PointerId == dragPointer)
        {
            dragFrom = at;
            Pan(at.X - from.X, at.Y - from.Y, now: false);
            e.Handled = true;
        }
        ReadOut(at);
    }

    private void OnReleased(object sender, PointerRoutedEventArgs e)
    {
        if (dragFrom == null || e.Pointer.PointerId != dragPointer) return;
        dragFrom = null;
        ReleasePointerCapture(e.Pointer);
        // (The hand let go: the gesture is over now.)
        if (steps.Count > 0) Send();
        e.Handled = true;
    }

    /// <summary>The coordinate under a point of the control, in the corner. (Asked of the core: it is its arithmetic; no picture is drawn for it.)</summary>
    private void ReadOut(Windows.Foundation.Point at)
    {
        if (gone || shown == 0 || !listening) return;
        // The core's view is the one after the steps that were sent: the point is taken back through those that were not.
        var point = Matrix3x2.Invert(pending, out var back) ? Vector2.Transform(new Vector2((float)at.X, (float)at.Y), back) : new Vector2((float)at.X, (float)at.Y);
        var text = Core.Call("mapReadout", ("id", PanelId), ("x", (double)point.X), ("y", (double)point.Y)).Text("text");
        if (text.Length == 0) return;
        readoutText.Text = text;
        readout.Visibility = Visibility.Visible;
    }

    private void OnWheel(object sender, PointerRoutedEventArgs e)
    {
        var control = (e.KeyModifiers & VirtualKeyModifiers.Control) != 0;
        // (Inside a table the plain wheel is the table's.)
        if (Inline && !control) return;
        var point = e.GetCurrentPoint(this);
        // A notch of the wheel is a fifth; a touchpad's fine steps add up to the same.
        Zoom(Math.Exp(point.Properties.MouseWheelDelta / 120.0 * 0.2), point.Position, now: false);
        ReadOut(point.Position);
        e.Handled = true;
    }

    private void OnDoubleTapped(object sender, DoubleTappedRoutedEventArgs e)
    {
        var shift = (InputKeyboardSource.GetKeyStateForCurrentThread(VirtualKey.Shift) & Windows.UI.Core.CoreVirtualKeyStates.Down) != 0;
        Zoom(shift ? 0.5 : 2, e.GetPosition(this), now: true);
        e.Handled = true;
    }

    private void OnKey(object sender, KeyRoutedEventArgs e)
    {
        const double step = 80;
        var control = (InputKeyboardSource.GetKeyStateForCurrentThread(VirtualKey.Control) & Windows.UI.Core.CoreVirtualKeyStates.Down) != 0;
        var menu = (InputKeyboardSource.GetKeyStateForCurrentThread(VirtualKey.Menu) & Windows.UI.Core.CoreVirtualKeyStates.Down) != 0;
        if (control || menu) return;
        switch (e.Key)
        {
            case VirtualKey.Add: case (VirtualKey)187: Zoom(2, null, now: true); break;         // + and =
            case VirtualKey.Subtract: case (VirtualKey)189: Zoom(0.5, null, now: true); break;  // − and _
            case VirtualKey.Number0: case VirtualKey.NumberPad0: Fit(); break;
            case VirtualKey.Left: Pan(step, 0, now: true); break;
            case VirtualKey.Right: Pan(-step, 0, now: true); break;
            case VirtualKey.Up: Pan(0, step, now: true); break;
            case VirtualKey.Down: Pan(0, -step, now: true); break;
            case VirtualKey.Escape: if (EscapePressed == null) return; EscapePressed.Invoke(); break;
            default: return;
        }
        e.Handled = true;
    }
}

/// <summary>A map in a window of its own: one panel, as large as the window.</summary>
internal sealed class MapWindow : Window
{
    private delegate IntPtr SubclassProc(IntPtr window, uint message, IntPtr wParam, IntPtr lParam, IntPtr id, IntPtr data);
    [DllImport("comctl32.dll")] private static extern bool SetWindowSubclass(IntPtr window, SubclassProc procedure, IntPtr id, IntPtr data);
    [DllImport("comctl32.dll")] private static extern IntPtr DefSubclassProc(IntPtr window, uint message, IntPtr wParam, IntPtr lParam);
    [DllImport("user32.dll")] private static extern uint GetDpiForWindow(IntPtr window);

    private static readonly List<MapWindow> open = new();
    private readonly SubclassProc keep;
    private readonly Grid root = new();

    public MapPanel Panel { get; }

    /// <summary>The windows that are open, for the app to close with its own.</summary>
    public static IReadOnlyList<MapWindow> Open => open;

    /// <summary>The appearance chosen in Settings changed: the map windows follow.</summary>
    public static void ThemeChanged() { foreach (var window in open) window.Themed(); }

    /// <summary>`panelId` is the core's panel (opened by the host before, closed by it when `Closed` is raised); `automationId` as for MapPanel.</summary>
    public MapWindow(string panelId, string title, string automationId)
    {
        Title = title;
        Panel = new MapPanel(panelId, automationId, inline: false);
        Panel.EscapePressed += Close;
        root.Children.Add(Panel);
        root.Background = (Microsoft.UI.Xaml.Media.Brush)XamlReader.Load("<SolidColorBrush xmlns='http://schemas.microsoft.com/winfx/2006/xaml/presentation' Color='{ThemeResource SolidBackgroundFillColorBase}'/>");
        Content = root;
        var handle = WinRT.Interop.WindowNative.GetWindowHandle(this);
        keep = (hwnd, message, wParam, lParam, id, data) =>
        {
            var answer = DefSubclassProc(hwnd, message, wParam, lParam);
            if (message == 0x0024)      // WM_GETMINMAXINFO: the fourth point is the least size of the window
            {
                var scale = GetDpiForWindow(hwnd) / 96.0;
                Marshal.WriteInt32(lParam, 24, (int)(360 * scale));
                Marshal.WriteInt32(lParam, 28, (int)(240 * scale));
            }
            return answer;
        };
        SetWindowSubclass(handle, keep, (IntPtr)2, IntPtr.Zero);
        var dpi = GetDpiForWindow(handle) / 96.0;
        AppWindow.Resize(new Windows.Graphics.SizeInt32((int)(900 * dpi), (int)(600 * dpi)));
        var icon = Path.Combine(AppContext.BaseDirectory, "Assets", "DUX.ico");
        if (File.Exists(icon)) AppWindow.SetIcon(icon);
        Themed();
        root.ActualThemeChanged += (_, _) => TitleBar();
        Activated += (_, _) => { if (root.RequestedTheme != Ui.Theme) Themed(); };
        root.Loaded += (_, _) => Panel.Focus(FocusState.Programmatic);
        open.Add(this);
        Closed += (_, _) => open.Remove(this);
    }

    private void Themed()
    {
        root.RequestedTheme = Ui.Theme;
        TitleBar();
    }

    /// <summary>The title bar in the appearance of the window's content (the system would give it its own).</summary>
    private void TitleBar()
    {
        var dark = root.ActualTheme == ElementTheme.Dark;
        var bar = AppWindow.TitleBar;
        var ground = dark ? Windows.UI.Color.FromArgb(255, 0x20, 0x20, 0x20) : Windows.UI.Color.FromArgb(255, 0xF3, 0xF3, 0xF3);
        var ink = dark ? Microsoft.UI.Colors.White : Microsoft.UI.Colors.Black;
        var faint = dark ? Windows.UI.Color.FromArgb(255, 0x9A, 0x9A, 0x9A) : Windows.UI.Color.FromArgb(255, 0x6E, 0x6E, 0x6E);
        bar.BackgroundColor = ground;
        bar.InactiveBackgroundColor = ground;
        bar.ForegroundColor = ink;
        bar.InactiveForegroundColor = faint;
        bar.ButtonBackgroundColor = ground;
        bar.ButtonInactiveBackgroundColor = ground;
        bar.ButtonForegroundColor = ink;
        bar.ButtonInactiveForegroundColor = faint;
        bar.ButtonHoverForegroundColor = ink;
        bar.ButtonPressedForegroundColor = ink;
        bar.ButtonHoverBackgroundColor = dark ? Windows.UI.Color.FromArgb(255, 0x3A, 0x3A, 0x3A) : Windows.UI.Color.FromArgb(255, 0xE0, 0xE0, 0xE0);
        bar.ButtonPressedBackgroundColor = dark ? Windows.UI.Color.FromArgb(255, 0x33, 0x33, 0x33) : Windows.UI.Color.FromArgb(255, 0xE8, 0xE8, 0xE8);
    }
}
