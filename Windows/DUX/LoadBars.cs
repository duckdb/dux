// The load indicator: three thin bars at the end of the SQL view's status line and under Ask's input that say how
// hard dux itself is working: this program and the helpers it started, nothing else of the computer. The core
// measures, smooths and words it (Sources/DuxCore/LoadCore.swift over the shared SystemLoad); this file draws.
//
//   processor   a track of 36 by 2; the fill is the app's processor time as a share of all cores
//   memory      the same; the fill is the app's memory as a share of the computer's. It is the only mark that
//               ever has a colour: a warm tint while the app holds most of the memory
//   disk        two hairlines of the same length: the upper one grows rightward with what is read, the lower
//               one leftward with what is written
//
// Greys only, which follow the theme; in high contrast they are the system's colours. While the app does no
// work the three tracks make way for three short ticks. A click (or Space, or Enter, with the keyboard on the
// bars) opens a flyout with the numbers and the last minute.
//
// Nothing here draws on a timer of its own: the monitor at the end of this file asks the core for a reading four
// times a second while a set of bars can be seen and the window is not minimized, and the marks move from one
// reading to the next in that quarter of a second. With the system's animations switched off they are set
// without moving, the change between ticks and bars does not fade, and the flyout comes without its animation.
using System;
using System.Collections.Generic;
using System.Linq;
using System.Numerics;
using System.Text.Json;
using Microsoft.UI.Windowing;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Automation;
using Microsoft.UI.Xaml.Automation.Peers;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Controls.Primitives;
using Microsoft.UI.Xaml.Markup;
using Microsoft.UI.Xaml.Media;
using Microsoft.UI.Xaml.Shapes;

namespace Dux;

internal sealed class LoadBars
{
    // The size of the group and where its parts are, from its left edge.
    public const double GroupWidth = 128, GroupHeight = 4, BarWidth = 36, TickWidth = 4;
    private static readonly double[] BarOrigins = { 0, 46, 92 }, TickOrigins = { 16, 62, 108 };
    // Where one bar ends and the next begins, for the tips and for somebody who cannot see them.
    private static readonly double[] Thirds = { 0, 41, 87, 128 };
    private static readonly TimeSpan Step = TimeSpan.FromMilliseconds(250), FadeIn = TimeSpan.FromMilliseconds(180), FadeOut = TimeSpan.FromMilliseconds(300);
    public const double PanelWidth = 396, PanelHeight = 292;

    private const string Xmlns = "xmlns='http://schemas.microsoft.com/winfx/2006/xaml/presentation' xmlns:x='http://schemas.microsoft.com/winfx/2006/xaml'";

    // The button the bars are is a quiet one: nothing behind them until the pointer is over them. (Per theme, so
    // that the brushes are those of the theme that is shown, also after it changed; in high contrast it is a
    // button as the system draws one. The marks' own colours are the app's resources: App.xaml.)
    private const string Colours =
        "<ResourceDictionary><ResourceDictionary.ThemeDictionaries>" +
        "<ResourceDictionary x:Key='Light'>" + Quiet + "</ResourceDictionary><ResourceDictionary x:Key='Default'>" + Quiet + "</ResourceDictionary>" +
        "<ResourceDictionary x:Key='HighContrast' />" +
        "</ResourceDictionary.ThemeDictionaries></ResourceDictionary>";
    private const string Quiet =
        "<SolidColorBrush x:Key='ButtonBackground' Color='Transparent' /><SolidColorBrush x:Key='ButtonBackgroundPointerOver' Color='{ThemeResource SubtleFillColorSecondary}' />" +
        "<SolidColorBrush x:Key='ButtonBackgroundPressed' Color='{ThemeResource SubtleFillColorTertiary}' /><SolidColorBrush x:Key='ButtonBorderBrush' Color='Transparent' />" +
        "<SolidColorBrush x:Key='ButtonBorderBrushPointerOver' Color='Transparent' /><SolidColorBrush x:Key='ButtonBorderBrushPressed' Color='Transparent' />";

    /// <summary>What is put into the window: a quiet button, 128 wide between its paddings.</summary>
    public Button View { get; }
    private readonly string id;
    private readonly LoadMonitor monitor;
    private readonly Canvas bars, ticks;
    private readonly Rectangle cpuFill, memoryFill, memoryWarned;
    // Disk read and write.
    private readonly Rectangle[] diskFills = new Rectangle[2];
    private readonly TextBlock[] spoken = new TextBlock[3];
    private readonly TextBlock[] tips = new TextBlock[3];
    private readonly Flyout flyout = new() { Placement = FlyoutPlacementMode.TopEdgeAlignedRight, ShouldConstrainToRootBounds = true };
    private LoadDetail? detail;
    private bool? active;
    private bool moves = true;

    /// <summary>Whether the bars' place in the window is in sight (the window says so: the mode they are in is shown).</summary>
    public bool InSight { get; private set; }
    public bool DetailIsOpen => detail != null;

    /// <param name="id">The bars' name for programs that work the window: "Sql.Load", "Ask.Load".</param>
    public LoadBars(string id, LoadMonitor monitor)
    {
        this.id = id;
        this.monitor = monitor;
        string Mark(string name, double left, double top, double width, double height, string brush, string more = "") =>
            $"<Rectangle x:Name='{name}' Canvas.Left='{left}' Canvas.Top='{top}' Width='{width}' Height='{height}' Fill='{{ThemeResource {brush}}}' {more} />";
        var tracks = string.Concat(BarOrigins.Take(2).Select((x, n) => Mark("Track" + n, x, 1, BarWidth, 2, "LoadTrackBrush")))
            + Mark("Upper", BarOrigins[2], 0, BarWidth, 1, "LoadTrackBrush") + Mark("Lower", BarOrigins[2], 3, BarWidth, 1, "LoadTrackBrush");
        var fills = Mark("Cpu", BarOrigins[0], 1, BarWidth, 2, "LoadFillBrush") + Mark("Memory", BarOrigins[1], 1, BarWidth, 2, "LoadFillBrush")
            + Mark("MemoryWarned", BarOrigins[1], 1, BarWidth, 2, "LoadWarningBrush", "Visibility='Collapsed'")
            + Mark("Fill0", BarOrigins[2], 0, BarWidth, 1, "LoadFillBrush") + Mark("Fill1", BarOrigins[2], 3, BarWidth, 1, "LoadFillBrush");
        var marks = string.Concat(TickOrigins.Select((x, n) => Mark("Tick" + n, x, 1, TickWidth, 1, "LoadTrackBrush")));
        // Over each bar a place that takes the pointer (for the bar's tip) and says the bar to a screen reader.
        var places = string.Concat(Enumerable.Range(0, 3).Select(n =>
            $"<Border x:Name='Place{n}' Canvas.Left='{Thirds[n]}' Width='{Thirds[n + 1] - Thirds[n]}' Height='20' Background='Transparent'>" +
            $"<TextBlock x:Name='Bar{n}' Width='{Thirds[n + 1] - Thirds[n]}' Height='20' AutomationProperties.AccessibilityView='Content' /></Border>"));
        View = (Button)XamlReader.Load(
            $"<Button {Xmlns} Padding='6,0,6,0' MinHeight='0' MinWidth='0' Height='20' BorderThickness='0' CornerRadius='4' VerticalAlignment='Center' AllowFocusOnInteraction='False' Visibility='Collapsed'>" +
            $"<Button.Resources>{Colours}</Button.Resources>" +
            $"<Grid Width='{GroupWidth}' Height='20'>" +
            $"<Canvas x:Name='Ticks' Width='{GroupWidth}' Height='{GroupHeight}' VerticalAlignment='Center'>{marks}</Canvas>" +
            $"<Canvas x:Name='Bars' Width='{GroupWidth}' Height='{GroupHeight}' VerticalAlignment='Center' Opacity='0'>{tracks}{fills}</Canvas>" +
            $"<Canvas Width='{GroupWidth}' Height='20'>{places}</Canvas>" +
            "</Grid></Button>");
        bars = (Canvas)View.FindName("Bars");
        ticks = (Canvas)View.FindName("Ticks");
        cpuFill = (Rectangle)View.FindName("Cpu");
        memoryFill = (Rectangle)View.FindName("Memory");
        memoryWarned = (Rectangle)View.FindName("MemoryWarned");
        for (var n = 0; n < 2; n++) diskFills[n] = (Rectangle)View.FindName("Fill" + n);
        // (What is written grows leftward from the bar's right end.)
        diskFills[1].CenterPoint = new Vector3((float)BarWidth, 0, 0);
        foreach (var fill in Fills) fill.Scale = new Vector3(0, 1, 1);
        string[] names = { "cpu", "memory", "disk" };
        for (var n = 0; n < 3; n++)
        {
            spoken[n] = (TextBlock)View.FindName("Bar" + n);
            AutomationProperties.SetAutomationId(spoken[n], id + "." + names[n]);
            tips[n] = new TextBlock { TextWrapping = TextWrapping.Wrap, MaxWidth = 320 };
            ToolTipService.SetToolTip((Border)View.FindName("Place" + n), new ToolTip { Content = tips[n] });
        }
        Ui.Name(View, id, "Load of dux");
        Moves(Animated());
        // The flyout is the button's own: a click, Space and Enter open it, and a screen reader is told that the
        // button opens something. What is in it is made when it opens and let go of when it has closed.
        flyout.FlyoutPresenterStyle = PresenterStyle();
        flyout.Opening += (_, _) =>
        {
            flyout.AreOpenCloseAnimationsEnabled = Animated();
            detail = new LoadDetail();
            flyout.Content = detail.View;
            // (The numbers at once, not a quarter of a second later.)
            if (!monitor.Changed()) monitor.Now();
        };
        flyout.Closed += (_, _) =>
        {
            detail = null;
            flyout.Content = null;
            monitor.Changed();
        };
        View.Flyout = flyout;
        View.ActualThemeChanged += (_, _) => { if (flyout.IsOpen) flyout.Hide(); };
    }

    private IEnumerable<Rectangle> Fills => new[] { cpuFill, memoryFill, memoryWarned }.Concat(diskFills);

    /// <summary>The presenter of the flyout at the panel's size: the panel brings its own inset.</summary>
    private static Style PresenterStyle()
    {
        var style = new Style(typeof(FlyoutPresenter));
        style.Setters.Add(new Setter(Control.PaddingProperty, new Thickness(0)));
        style.Setters.Add(new Setter(FrameworkElement.MinWidthProperty, PanelWidth));
        style.Setters.Add(new Setter(FrameworkElement.MaxWidthProperty, PanelWidth));
        style.Setters.Add(new Setter(FrameworkElement.MinHeightProperty, PanelHeight));
        style.Setters.Add(new Setter(FrameworkElement.MaxHeightProperty, PanelHeight));
        style.Setters.Add(new Setter(ScrollViewer.VerticalScrollBarVisibilityProperty, ScrollBarVisibility.Disabled));
        style.Setters.Add(new Setter(ScrollViewer.HorizontalScrollBarVisibilityProperty, ScrollBarVisibility.Disabled));
        style.Setters.Add(new Setter(Control.IsTabStopProperty, false));
        return style;
    }

    private static Windows.UI.ViewManagement.UISettings? system;

    /// <summary>Whether the system's animations are on (Settings &gt; Accessibility &gt; Visual effects &gt; Animation effects).</summary>
    public static bool Animated()
    {
        try { return (system ??= new Windows.UI.ViewManagement.UISettings()).AnimationsEnabled; } catch (Exception) { return true; }
    }

    /// <summary>Whether the marks move from one reading to the next, and fade between ticks and bars.</summary>
    private void Moves(bool now)
    {
        if (now == moves && cpuFill.ScaleTransition != null == now) return;
        moves = now;
        foreach (var fill in Fills) fill.ScaleTransition = now ? new Vector3Transition { Duration = Step, Components = Vector3TransitionComponents.X } : null;
        bars.OpacityTransition = null;
        ticks.OpacityTransition = null;
    }

    /// <summary>The window says whether the place of the bars can be seen.</summary>
    public void Sight(bool inSight)
    {
        if (InSight == inSight) return;
        InSight = inSight;
        monitor.Changed();
    }

    /// <summary>The setting is off, or the core has nothing to show: the bars are not there.</summary>
    public void Hide()
    {
        if (flyout.IsOpen) flyout.Hide();
        View.Visibility = Visibility.Collapsed;
    }

    /// <summary>Shows a reading: the marks move to it, the words follow, and so does the flyout when it is open.</summary>
    public void Show(JsonElement reading)
    {
        View.Visibility = Visibility.Visible;
        Moves(Animated());
        static float Share(JsonElement reading, string name) =>
            reading.TryGetProperty(name, out var value) && value.ValueKind == JsonValueKind.Number ? (float)Math.Clamp(value.GetDouble(), 0, 1) : 0;
        cpuFill.Scale = new Vector3(Share(reading, "cpu"), 1, 1);
        var memory = new Vector3(Share(reading, "memory"), 1, 1);
        memoryFill.Scale = memory;
        memoryWarned.Scale = memory;
        diskFills[0].Scale = new Vector3(Share(reading, "diskRead"), 1, 1);
        diskFills[1].Scale = new Vector3(Share(reading, "diskWrite"), 1, 1);
        // The warning is a colour here and words for who cannot see it.
        var warned = reading.Flag("warning");
        memoryWarned.Visibility = warned ? Visibility.Visible : Visibility.Collapsed;
        memoryFill.Visibility = warned ? Visibility.Collapsed : Visibility.Visible;
        var now = reading.Flag("active");
        if (active != now)
        {
            // Bars while there is work, ticks while there is none; the one fades into the other (not at the first reading).
            var fades = moves && active != null;
            bars.OpacityTransition = fades ? new ScalarTransition { Duration = now ? FadeIn : FadeOut } : null;
            ticks.OpacityTransition = fades ? new ScalarTransition { Duration = now ? FadeIn : FadeOut } : null;
            bars.Opacity = now ? 1 : 0;
            ticks.Opacity = now ? 0 : 1;
            active = now;
        }
        var state = (now ? "bars" : "ticks") + (warned ? " warning" : "");
        if (AutomationProperties.GetItemStatus(View) != state) AutomationProperties.SetItemStatus(View, state);
        if (reading.Part("bars") is JsonElement three)
        {
            var n = 0;
            foreach (var bar in three.EnumerateArray())
            {
                if (n >= 3) break;
                var says = bar.Text("label") + ": " + bar.Text("value");
                if (AutomationProperties.GetName(spoken[n]) != says) AutomationProperties.SetName(spoken[n], says);
                if (tips[n].Text != bar.Text("tip")) tips[n].Text = bar.Text("tip");
                n++;
            }
        }
        var hint = reading.Text("hint");
        if (hint.Length > 0 && AutomationProperties.GetHelpText(View) != hint) AutomationProperties.SetHelpText(View, hint);
        if (detail != null && reading.Part("detail") is JsonElement panel) detail.Show(panel);
    }
}

/// <summary>The last minute of one or two series as lines: the first solid, the second dashed.</summary>
internal sealed class LoadHistory : Canvas
{
    public const double PictureWidth = 130, PictureHeight = 32;
    private readonly Polyline[] lines = new Polyline[2];
    private readonly string name;

    public LoadHistory(string id, string name)
    {
        this.name = name;
        Width = PictureWidth;
        Height = PictureHeight;
        // The minute's beginning, middle and end.
        foreach (var x in new[] { 0, Math.Round(PictureWidth / 2), PictureWidth - 1 })
        {
            var line = (Rectangle)XamlReader.Load($"<Rectangle xmlns='http://schemas.microsoft.com/winfx/2006/xaml/presentation' Width='1' Height='{PictureHeight}' Fill='{{ThemeResource DividerStrokeColorDefaultBrush}}' />");
            SetLeft(line, x);
            Children.Add(line);
        }
        // (The dashed one under the solid one.)
        for (var n = 1; n >= 0; n--)
        {
            lines[n] = (Polyline)XamlReader.Load(
                "<Polyline xmlns='http://schemas.microsoft.com/winfx/2006/xaml/presentation' Stroke='{ThemeResource LoadFillBrush}' StrokeLineJoin='Round' " +
                (n == 0 ? "StrokeThickness='1.5'" : "StrokeThickness='1' StrokeDashArray='2,2'") + " />");
            Children.Add(lines[n]);
        }
        AutomationProperties.SetAutomationId(this, id);
        AutomationProperties.SetName(this, name);
    }

    protected override AutomationPeer OnCreateAutomationPeer() => new Peer(this);

    private sealed class Peer : FrameworkElementAutomationPeer
    {
        public Peer(LoadHistory owner) : base(owner) { }
        protected override AutomationControlType GetAutomationControlTypeCore() => AutomationControlType.Image;
        protected override bool IsControlElementCore() => true;
        protected override bool IsContentElementCore() => true;
    }

    /// <summary>The series as shares of the picture's height, oldest first: the newest value at the right edge, a full minute across the width.</summary>
    public void Show(JsonElement series, int capacity)
    {
        const double inset = 2;
        capacity = Math.Max(capacity, 2);
        var step = (PictureWidth - 1) / (capacity - 1);
        var n = 0;
        foreach (var values in series.EnumerateArray())
        {
            if (n >= 2) break;
            var count = values.GetArrayLength();
            var points = new PointCollection();
            if (count > 1)
            {
                var index = capacity - count;
                foreach (var value in values.EnumerateArray())
                {
                    var share = Math.Clamp(value.GetDouble(), 0, 1);
                    points.Add(new Windows.Foundation.Point(0.5 + index * step, PictureHeight - inset - share * (PictureHeight - 2 * inset)));
                    index++;
                }
            }
            lines[n].Points = points;
            n++;
        }
        for (; n < 2; n++) lines[n].Points = new PointCollection();
    }
}

/// <summary>The flyout's panel: what the three bars stand for, in numbers, with the last minute of each. Three rows
/// (processor, memory, disk), each with its value at the last reading, a line that says what is measured,
/// and a small history.</summary>
internal sealed class LoadDetail
{
    private const double Inset = 16, RowHeight = 73, Top = Inset + 22, Foot = Top + 3 * RowHeight + 5;
    public Canvas View { get; } = new() { Width = LoadBars.PanelWidth, Height = LoadBars.PanelHeight };
    private readonly TextBlock title = Line("BodyStrongTextBlockStyle", "TextFillColorPrimaryBrush");
    private readonly TextBlock window = Line("CaptionTextBlockStyle", "TextFillColorSecondaryBrush");
    private readonly TextBlock legend = Line("CaptionTextBlockStyle", "TextFillColorSecondaryBrush");
    private readonly TextBlock before = Line("CaptionTextBlockStyle", "TextFillColorSecondaryBrush");
    private readonly TextBlock now = Line("CaptionTextBlockStyle", "TextFillColorSecondaryBrush");
    private readonly List<(TextBlock Name, TextBlock Value, TextBlock Warned, TextBlock Note, LoadHistory History)> rows = new();

    /// <summary>A line of text in one of the system's styles and colours, which follow the theme.</summary>
    private static TextBlock Line(string style, string brush) => (TextBlock)XamlReader.Load(
        $"<TextBlock xmlns='http://schemas.microsoft.com/winfx/2006/xaml/presentation' Style='{{ThemeResource {style}}}' Foreground='{{ThemeResource {brush}}}' TextTrimming='CharacterEllipsis' TextWrapping='NoWrap' />");

    private void Place(FrameworkElement element, double left, double top)
    {
        Canvas.SetLeft(element, left);
        Canvas.SetTop(element, top);
        View.Children.Add(element);
    }

    public LoadDetail()
    {
        AutomationProperties.SetAutomationId(title, "Load.Title");
        AutomationProperties.SetHeadingLevel(title, AutomationHeadingLevel.Level2);
        Place(title, Inset, Inset - 4);
        // (At the right end: the place is as wide as the panel, the words end at its inset.)
        window.Width = LoadBars.PanelWidth - 2 * Inset;
        window.TextAlignment = TextAlignment.Right;
        AutomationProperties.SetAutomationId(window, "Load.Window");
        Place(window, Inset, Inset);
        Place(legend, Inset, Foot);
        before.Width = 60;
        Place(before, LoadBars.PanelWidth - Inset - LoadHistory.PictureWidth, Foot);
        now.Width = 60;
        now.TextAlignment = TextAlignment.Right;
        Place(now, LoadBars.PanelWidth - Inset - 60, Foot);
    }

    private void AddRow(JsonElement row, int index)
    {
        var id = row.Text("id");
        var y = Top + index * RowHeight;
        var line = (Rectangle)XamlReader.Load($"<Rectangle xmlns='http://schemas.microsoft.com/winfx/2006/xaml/presentation' Width='{LoadBars.PanelWidth - 2 * Inset}' Height='1' Fill='{{ThemeResource DividerStrokeColorDefaultBrush}}' />");
        Place(line, Inset, y);
        var room = LoadBars.PanelWidth - 2 * Inset - LoadHistory.PictureWidth - 12;
        var name = Line("BodyTextBlockStyle", "TextFillColorPrimaryBrush");
        var value = Line("BodyTextBlockStyle", "TextFillColorPrimaryBrush");
        // (The same line in the warning's colour: shown in the value's place while the warning is on.)
        var warned = Line("BodyTextBlockStyle", "LoadWarningBrush");
        var note = Line("CaptionTextBlockStyle", "TextFillColorSecondaryBrush");
        foreach (var text in new[] { name, value, warned, note }) text.MaxWidth = room;
        warned.Visibility = Visibility.Collapsed;
        AutomationProperties.SetAutomationId(name, "Load.Row." + id);
        AutomationProperties.SetAutomationId(value, "Load.Value." + id);
        AutomationProperties.SetAutomationId(warned, "Load.Warned." + id);
        AutomationProperties.SetAutomationId(note, "Load.Note." + id);
        Place(name, Inset, y + 7);
        Place(value, Inset, y + 27);
        Place(warned, Inset, y + 27);
        Place(note, Inset, y + 49);
        var history = new LoadHistory("Load.History." + id, row.Text("picture"));
        Place(history, LoadBars.PanelWidth - Inset - LoadHistory.PictureWidth, y + 15);
        rows.Add((name, value, warned, note, history));
    }

    public void Show(JsonElement panel)
    {
        void Say(TextBlock text, string words) { if (text.Text != words) text.Text = words; }
        Say(title, panel.Text("title"));
        Say(window, panel.Text("window"));
        Say(legend, panel.Text("legend"));
        Say(before, panel.Text("before"));
        Say(now, panel.Text("now"));
        if (panel.Part("rows") is not JsonElement list) return;
        var capacity = panel.Number("capacity");
        var index = 0;
        foreach (var row in list.EnumerateArray())
        {
            if (index >= rows.Count) AddRow(row, index);
            var (name, value, warned, note, history) = rows[index];
            Say(name, row.Text("title"));
            Say(value, row.Text("value"));
            Say(warned, row.Text("value"));
            Say(note, row.Text("note"));
            if (ToolTipService.GetToolTip(note) as string != row.Text("note")) ToolTipService.SetToolTip(note, row.Text("note"));
            // The warning is a colour and words: the memory's number in the warm tint, its note saying why.
            var warning = row.Flag("warning");
            warned.Visibility = warning ? Visibility.Visible : Visibility.Collapsed;
            value.Visibility = warning ? Visibility.Collapsed : Visibility.Visible;
            if (row.Part("series") is JsonElement series) history.Show(series, capacity);
            index++;
        }
    }
}

/// <summary>Where the readings come from: one monitor for the window asks the core four times a second and hands
/// what it says to the bars that can be seen. It does nothing while there is nothing to show it in: the timer
/// runs only while the setting is on, the window is on screen and not minimized, and a set of bars is in sight
/// (or its flyout is open). When it stops, the core is told, so that the next reading starts afresh.</summary>
internal sealed class LoadMonitor
{
    private readonly DispatcherTimer timer = new() { Interval = TimeSpan.FromMilliseconds(250) };
    private readonly List<LoadBars> all = new();
    private readonly Window window;
    private bool setting, visible = true, ended;

    public bool IsRunning => timer.IsEnabled;

    public LoadMonitor(Window window)
    {
        this.window = window;
        timer.Tick += (_, _) => Now();
        window.VisibilityChanged += (_, e) => { visible = e.Visible; Changed(); };
        // (Minimized, restored, hidden: the system says so as a change of the window.)
        window.AppWindow.Changed += (_, _) => Changed();
    }

    public LoadBars Bars(string id)
    {
        var bars = new LoadBars(id, this);
        all.Add(bars);
        return bars;
    }

    /// <summary>The setting "Show the load of dux", as the core's state has it.</summary>
    public void Setting(bool on)
    {
        if (setting == on) return;
        setting = on;
        if (!on) foreach (var bars in all) bars.Hide();
        if (!Changed() && on) Now();
    }

    /// <summary>The window is closing: nothing more is asked of the core.</summary>
    public void End()
    {
        ended = true;
        timer.Stop();
    }

    private bool Minimized => window.AppWindow.Presenter is OverlappedPresenter { State: OverlappedPresenterState.Minimized };

    /// <summary>A set of bars came in sight or went, the window was minimized or came back: the monitor runs exactly
    /// while it is of use. Whether it started just now, and so took a reading.</summary>
    public bool Changed()
    {
        if (ended) return false;
        bool wanted;
        try { wanted = setting && visible && window.AppWindow.IsVisible && !Minimized && all.Any(bars => bars.InSight || bars.DetailIsOpen); }
        catch (Exception) { wanted = false; }
        if (wanted == timer.IsEnabled) return false;
        if (wanted) { timer.Start(); Now(); }
        else { timer.Stop(); Core.Call("loadPause"); }
        return wanted;
    }

    /// <summary>One reading, handed to the bars that can be seen.</summary>
    public void Now()
    {
        if (ended || !timer.IsEnabled) return;
        var reading = Core.Call("load", ("detail", all.Any(bars => bars.DetailIsOpen)));
        if (!reading.Flag("shown")) { Setting(false); return; }
        foreach (var bars in all) { if (bars.InSight || bars.DetailIsOpen) bars.Show(reading); }
    }
}
