// The Execution side of the editor's result: how the statement that is shown was run. A line with what it is
// and the figures of the statement, the operators as boxes in a tree (the one the result comes out of on top,
// its inputs below, lines between them as wide as the rows that flow), each box coloured by its share of the
// time, and beside the tree the list of where the time went. The picture is the core's description of it
// (TraceCore.swift over Workbench's ProfileGraph: where the boxes are, what stands in them, the steps of the
// colours, the words); here it is drawn with the window's own parts, and what is clicked is told to the core.
using System;
using System.Collections.Generic;
using System.Linq;
using System.Text.Json;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Automation;
using Microsoft.UI.Xaml.Automation.Peers;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Documents;
using Microsoft.UI.Xaml.Input;
using Microsoft.UI.Xaml.Markup;
using Microsoft.UI.Xaml.Media;
using Microsoft.UI.Xaml.Shapes;
using Windows.Foundation;

namespace Dux;

internal sealed class ExecutionView : UserControl
{
    private readonly TextBlock title = new() { FontSize = 13, FontWeight = Ui.SemiBold, VerticalAlignment = VerticalAlignment.Center };
    private readonly TextBlock badgeText = new() { FontSize = 10, FontWeight = Ui.SemiBold };
    private readonly Border badge = new() { CornerRadius = new CornerRadius(4), BorderThickness = new Thickness(1), Padding = new Thickness(5, 1, 5, 2), VerticalAlignment = VerticalAlignment.Center };
    private readonly Grid figuresHost = new();
    private readonly StackPanel figures = new() { Orientation = Orientation.Horizontal, Spacing = 6, VerticalAlignment = VerticalAlignment.Center };
    private readonly List<double> figureWidths = new();
    private readonly TextBlock caption = new() { TextTrimming = TextTrimming.CharacterEllipsis, Margin = new Thickness(16, 0, 14, 6) };
    private readonly Grid header = new() { Padding = new Thickness(16, 6, 14, 6), ColumnSpacing = 8 };
    private readonly Grid body = new();
    private readonly ScrollViewer scroll = new()
    {
        ZoomMode = ZoomMode.Enabled, MinZoomFactor = 0.25f, MaxZoomFactor = 2,
        HorizontalScrollBarVisibility = ScrollBarVisibility.Auto, VerticalScrollBarVisibility = ScrollBarVisibility.Auto,
        HorizontalScrollMode = ScrollMode.Auto, VerticalScrollMode = ScrollMode.Auto, IsTabStop = false,
    };
    private readonly Canvas canvas = new() { HorizontalAlignment = HorizontalAlignment.Center, VerticalAlignment = VerticalAlignment.Top, XYFocusKeyboardNavigation = XYFocusKeyboardNavigationMode.Enabled, TabFocusNavigation = KeyboardNavigationMode.Once };
    private readonly Border divider = new() { Width = 1 };
    private readonly Grid rankingPane = new();
    private readonly Grid kindBar = new() { Height = 6, CornerRadius = new CornerRadius(3), Margin = new Thickness(14, 7, 14, 6) };
    private readonly StackPanel rankingRows = new() { XYFocusKeyboardNavigation = XYFocusKeyboardNavigationMode.Enabled, TabFocusNavigation = KeyboardNavigationMode.Once };
    private readonly TextBlock rankingTitle = new() { Text = "Where the time went", FontSize = 12, FontWeight = Ui.SemiBold, Margin = new Thickness(14, 10, 14, 0) };
    private readonly TextBlock note = new() { TextWrapping = TextWrapping.Wrap, TextAlignment = TextAlignment.Center, HorizontalAlignment = HorizontalAlignment.Center, VerticalAlignment = VerticalAlignment.Center, MaxWidth = 720, Margin = new Thickness(20) };

    private string shown = "", view = "";
    private bool dark, has, anySelected;
    /// <summary>A plan of a new shape has not been put in front of the person yet; and the plan is still as it was first put (nobody zoomed or scrolled it).</summary>
    private bool awaitsFirstView, keepsFirstView;
    private double firstViewWidth, rootMiddle, rankingWidth = 268;

    private static readonly ControlTemplate Bare = (ControlTemplate)XamlReader.Load(
        "<ControlTemplate xmlns='http://schemas.microsoft.com/winfx/2006/xaml/presentation' TargetType='Button'><ContentPresenter Content='{TemplateBinding Content}' Background='Transparent' /></ControlTemplate>");

    public ExecutionView()
    {
        Ui.Name(this, "Sql.Execution", "Execution");
        var root = new Grid();
        root.RowDefinitions.Add(new RowDefinition { Height = GridLength.Auto });
        root.RowDefinitions.Add(new RowDefinition { Height = GridLength.Auto });
        root.RowDefinitions.Add(new RowDefinition { Height = new GridLength(1, GridUnitType.Star) });

        // The line in front: what this is the plan of, the figures of the statement, the size of the tree, the copy.
        foreach (var width in new[] { GridLength.Auto, GridLength.Auto, new GridLength(1, GridUnitType.Star), GridLength.Auto, GridLength.Auto })
            header.ColumnDefinitions.Add(new ColumnDefinition { Width = width });
        AutomationProperties.SetAutomationId(title, "Sql.Execution.Title");
        AutomationProperties.SetHeadingLevel(title, AutomationHeadingLevel.Level2);
        header.Children.Add(title);
        badge.Child = badgeText;
        Grid.SetColumn(badge, 1);
        header.Children.Add(badge);
        figuresHost.Children.Add(figures);
        figuresHost.SizeChanged += (_, _) => FitFigures();
        Grid.SetColumn(figuresHost, 2);
        header.Children.Add(figuresHost);
        var zoom = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 4 };
        zoom.Children.Add(Ui.Small("Fit", null, "Sql.Execution.Fit", () => { keepsFirstView = false; Zoom(Fit()); }, "Make the plan as wide as this area"));
        zoom.Children.Add(Ui.Small("100%", null, "Sql.Execution.Actual", () => { keepsFirstView = false; Fit(); Zoom(1); }, "Show the plan at its own size"));
        Grid.SetColumn(zoom, 3);
        header.Children.Add(zoom);
        var copy = Ui.Small("Copy as Text", "\uE8C8", "Sql.Execution.Copy", () => Core.Call("executionCopy"), "Copy the operators with their numbers and details");
        Grid.SetColumn(copy, 4);
        header.Children.Add(copy);
        root.Children.Add(header);
        AutomationProperties.SetAutomationId(caption, "Sql.Execution.Caption");
        Grid.SetRow(caption, 1);
        root.Children.Add(caption);

        // The tree, and beside it where the time went.
        body.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
        body.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
        body.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
        scroll.Content = canvas;
        canvas.Background = new SolidColorBrush(Microsoft.UI.Colors.Transparent);
        canvas.PointerPressed += (_, _) => { keepsFirstView = false; if (anySelected) Apply(Core.Call("executionClear", ("dark", dark))); };
        scroll.PointerWheelChanged += (_, _) => keepsFirstView = false;
        scroll.DirectManipulationStarted += (_, _) => keepsFirstView = false;
        body.Children.Add(scroll);
        Grid.SetColumn(divider, 1);
        body.Children.Add(divider);
        rankingPane.RowDefinitions.Add(new RowDefinition { Height = GridLength.Auto });
        rankingPane.RowDefinitions.Add(new RowDefinition { Height = GridLength.Auto });
        rankingPane.RowDefinitions.Add(new RowDefinition { Height = new GridLength(1, GridUnitType.Star) });
        AutomationProperties.SetAutomationId(rankingTitle, "Sql.Execution.TimeTitle");
        rankingPane.Children.Add(rankingTitle);
        Grid.SetRow(kindBar, 1);
        rankingPane.Children.Add(kindBar);
        var rows = new ScrollViewer { Content = rankingRows, VerticalScrollBarVisibility = ScrollBarVisibility.Auto, HorizontalScrollBarVisibility = ScrollBarVisibility.Disabled, IsTabStop = false };
        Grid.SetRow(rows, 2);
        rankingPane.Children.Add(rows);
        Grid.SetColumn(rankingPane, 2);
        body.Children.Add(rankingPane);
        Grid.SetRow(body, 2);
        root.Children.Add(body);

        AutomationProperties.SetAutomationId(note, "Sql.Execution.Note");
        Grid.SetRowSpan(note, 3);
        root.Children.Add(note);
        Content = root;
        SizeChanged += (_, _) => Place();
    }

    protected override AutomationPeer OnCreateAutomationPeer() => new FrameworkElementAutomationPeer(this);

    // MARK: what is shown

    /// <summary>Asks the core for the picture of the selected tab's trace and shows it (when it is another one than the one on screen).</summary>
    public void Show(bool dark)
    {
        this.dark = dark;
        Apply(Core.Call("execution", ("dark", dark)));
    }

    private static double Real(JsonElement element, string name) =>
        element.ValueKind == JsonValueKind.Object && element.TryGetProperty(name, out var value) && value.ValueKind == JsonValueKind.Number ? value.GetDouble() : 0;
    private static Rect Frame(JsonElement element, string name = "at")
    {
        var at = element.Part(name)!.Value.EnumerateArray().Select(v => v.GetDouble()).ToArray();
        return new Rect(at[0], at[1], at[2], at[3]);
    }
    private static Brush? Colour(string hex) =>
        hex.Length == 7 ? new SolidColorBrush(Windows.UI.Color.FromArgb(255, Convert.ToByte(hex.Substring(1, 2), 16), Convert.ToByte(hex.Substring(3, 2), 16), Convert.ToByte(hex.Substring(5, 2), 16))) : null;
    private static Brush Primary => Ui.Brush("TextFillColorPrimaryBrush");
    private static Brush Track => Ui.Brush("ControlStrongFillColorDisabledBrush");

    private void Apply(JsonElement d, string? focus = null)
    {
        var raw = d.GetRawText() + dark + Ui.Theme;
        if (raw == shown) return;
        shown = raw;
        has = d.Flag("has");
        note.Text = has ? "" : d.Text("note");
        note.Foreground = Ui.Secondary;
        note.Visibility = has ? Visibility.Collapsed : Visibility.Visible;
        header.Visibility = body.Visibility = has ? Visibility.Visible : Visibility.Collapsed;
        caption.Visibility = has && d.Text("notice").Length > 0 ? Visibility.Visible : Visibility.Collapsed;
        if (!has) { canvas.Children.Clear(); rankingRows.Children.Clear(); view = ""; return; }

        title.Text = d.Text("title");
        if (d.Part("badge") is JsonElement words)
        {
            var colour = words.Flag("accent") ? Ui.Brush("AccentTextFillColorPrimaryBrush") : Ui.Secondary;
            badgeText.Text = words.Text("text");
            badgeText.Foreground = colour;
            badge.BorderBrush = colour;
            badge.Visibility = Visibility.Visible;
        }
        else badge.Visibility = Visibility.Collapsed;
        caption.Text = d.Text("notice");
        caption.Foreground = Ui.Secondary;
        caption.FontSize = 12;
        ToolTipService.SetToolTip(caption, d.Text("notice"));
        ShowFigures(d);

        // The tree: the lines first (the boxes stand on their ends), the runs of cheap operators, the boxes.
        canvas.Children.Clear();
        canvas.Width = Math.Ceiling(Real(d, "width"));
        canvas.Height = Math.Ceiling(Real(d, "height"));
        var edge = Ui.Brush("ControlStrongStrokeColorDisabledBrush");
        foreach (var e in d.Part("edges")!.Value.EnumerateArray())
        {
            double x0 = Real(e, "x0"), y0 = Real(e, "y0"), x1 = Real(e, "x1"), y1 = Real(e, "y1"), bend = Real(e, "bend");
            var figure = new PathFigure { StartPoint = new Point(x0, y0), IsClosed = false };
            figure.Segments.Add(new BezierSegment { Point1 = new Point(x0, y0 + bend), Point2 = new Point(x1, y1 - bend), Point3 = new Point(x1, y1) });
            var geometry = new PathGeometry();
            geometry.Figures.Add(figure);
            canvas.Children.Add(new Path { Data = geometry, Stroke = edge, StrokeThickness = Real(e, "w"), IsHitTestVisible = false });
        }
        var m = d.Part("m")!.Value;
        foreach (var run in d.Part("runs")!.Value.EnumerateArray()) AddRun(run);
        anySelected = false;
        var first = true;
        foreach (var box in d.Part("boxes")!.Value.EnumerateArray())
        {
            var at = Frame(box);
            if (first) { rootMiddle = at.X + at.Width / 2; first = false; }
            if (box.Flag("selected")) anySelected = true;
            var index = box.Number("i");
            var button = Plain(Box(box, m, at), "Sql.Execution.Box." + index, box.Text("spoken") + (box.Flag("details") ? (box.Flag("open") ? ", details shown" : ", details hidden") : "") + (box.Flag("selected") ? ", selected" : ""), box.Text("tip"),
                               () => { keepsFirstView = false; Apply(Core.Call("executionBox", ("index", index), ("dark", dark)), "Sql.Execution.Box." + index); });
            Canvas.SetLeft(button, at.X);
            Canvas.SetTop(button, at.Y);
            canvas.Children.Add(button);
        }
        ShowRanking(d);

        // A plan of another shape (or of another tab) is looked at from its top again; new numbers in the same plan stay where they are.
        if (d.Text("view") != view) { view = d.Text("view"); awaitsFirstView = true; }
        Place();
        if (focus != null) DispatcherQueue.TryEnqueue(() => Named(focus)?.Focus(FocusState.Programmatic));
    }

    private Control? Named(string id) =>
        canvas.Children.Concat(rankingRows.Children).OfType<Control>().FirstOrDefault(c => AutomationProperties.GetAutomationId(c) == id);

    /// <summary>A button that is only what is in it: a box of the tree, a run, a row of the list. It takes the keyboard and says its name.</summary>
    private static Button Plain(FrameworkElement content, string id, string name, string tip, Action action)
    {
        var button = new Button { Template = Bare, Content = content, Padding = new Thickness(0), MinHeight = 0, MinWidth = 0, CornerRadius = new CornerRadius(6) };
        Ui.Name(button, id, name);
        if (tip.Length > 0) ToolTipService.SetToolTip(button, tip);
        button.Click += (_, _) => action();
        return button;
    }

    private static TextBlock Words(Canvas on, string text, double x, double y, double width, double size, Brush brush, bool strong = false, bool mono = false, bool right = false, bool clip = false)
    {
        var block = new TextBlock
        {
            Text = text, FontSize = size, Foreground = brush, Width = Math.Max(0, width), TextWrapping = TextWrapping.NoWrap,
            TextTrimming = clip ? TextTrimming.Clip : TextTrimming.CharacterEllipsis, TextAlignment = right ? TextAlignment.Right : TextAlignment.Left, IsHitTestVisible = false,
        };
        if (strong) block.FontWeight = Ui.SemiBold;
        if (mono) block.FontFamily = Ui.Mono;
        Canvas.SetLeft(block, x);
        Canvas.SetTop(block, y);
        on.Children.Add(block);
        return block;
    }

    private static Border Bar(Canvas on, double x, double y, double width, double height, Brush brush)
    {
        var bar = new Border { Width = Math.Max(0, width), Height = height, CornerRadius = new CornerRadius(height / 2), Background = brush, IsHitTestVisible = false };
        Canvas.SetLeft(bar, x);
        Canvas.SetTop(bar, y);
        on.Children.Add(bar);
        return bar;
    }

    private static FontIcon Chevron(bool up, Brush brush) => new() { Glyph = up ? "\uE70E" : "\uE70D", FontSize = 9, Foreground = brush, IsHitTestVisible = false };

    /// <summary>One operator: a stripe in the colour of its kind, its name, its numbers, its share of the time as a bar, and (opened by a click) what DuckDB says about it.</summary>
    private FrameworkElement Box(JsonElement box, JsonElement m, Rect at)
    {
        var line = Colour(box.Text("line"));
        var ink = Colour(box.Text("ink"));
        var inside = new Grid { CornerRadius = new CornerRadius(5) };
        if (line != null) inside.Children.Add(new Border { Background = line, Opacity = Real(box, "tint") });
        var parts = box.Part("parts")!.Value.EnumerateArray().ToList();
        // From the separator down the box is the operator's details, a shade apart.
        foreach (var part in parts.Where(p => p.Text("t") == "separator"))
        {
            var top = Real(part, "y") + 4;
            inside.Children.Add(new Border { Margin = new Thickness(0, top, 0, 0), Background = Ui.Brush("SubtleFillColorTertiaryBrush"), BorderBrush = Ui.Brush("DividerStrokeColorDefaultBrush"), BorderThickness = new Thickness(0, 1, 0, 0) });
        }
        inside.Children.Add(new Border { Width = 4, HorizontalAlignment = HorizontalAlignment.Left, Background = Colour(box.Text("kind")) });

        var on = new Canvas();
        double left = Real(m, "leading"), trailing = Real(m, "trailing"), inner = at.Width - left - trailing;
        foreach (var part in parts)
        {
            var y = Real(part, "y");
            switch (part.Text("t"))
            {
                case "heading":
                    Words(on, box.Text("title"), left, y - 1, inner - (box.Flag("details") ? 16 : 0), 13, Primary, strong: true);
                    if (box.Text("subtitle").Length > 0) Words(on, box.Text("subtitle"), left, y + Real(m, "title"), inner, 10.5, Ui.Secondary, mono: true);
                    if (box.Flag("details"))
                    {
                        var chevron = Chevron(box.Flag("open"), Ui.Tertiary);
                        Canvas.SetLeft(chevron, at.Width - trailing - 9);
                        Canvas.SetTop(chevron, y + 4);
                        on.Children.Add(chevron);
                    }
                    break;
                case "metrics":
                    foreach (var metric in box.Part("metrics")!.Value.EnumerateArray())
                    {
                        double x = Real(metric, "x"), width = Real(metric, "w") - 4;
                        Words(on, metric.Text("label"), x, y + 1, width, 9, Ui.Tertiary, strong: true);
                        var role = metric.Text("role");
                        Words(on, metric.Text("value"), x, y + 13, width, 12.5, role == "time" ? ink ?? Primary : role == "rows" ? Primary : Ui.Secondary, strong: true);
                    }
                    break;
                case "bar":
                    const double percentWidth = 40;
                    var track = inner - percentWidth;
                    Bar(on, left, y + 4, track, 4, Track);
                    var fraction = Real(box, "fraction");
                    if (fraction > 0) Bar(on, left, y + 4, Math.Max(3, track * Math.Min(1, fraction)), 4, line ?? Ui.Secondary);
                    Words(on, box.Text("percent"), left + track, y - 2, percentWidth, 10.5, ink ?? Ui.Secondary, right: true);
                    break;
                case "note":
                    Words(on, part.Text("v"), left, y - 1, inner, 11, Ui.Brush("SystemFillColorCautionBrush"));
                    break;
                case "summary":
                    if (part.Text("k").Length == 0) Words(on, part.Text("v"), left, y, inner, 11, Ui.Tertiary);
                    else
                    {
                        const double keyWidth = 62;
                        Words(on, part.Text("k"), left, y, keyWidth, 11, Ui.Secondary);
                        Words(on, part.Text("v"), left + keyWidth + 4, y, inner - keyWidth - 4, 11, Primary, mono: true);
                    }
                    break;
                case "key":
                    Words(on, part.Text("v").ToUpperInvariant(), left, y + 2, inner, 9, Ui.Tertiary, strong: true);
                    break;
                case "line":
                    Words(on, part.Text("v"), left, y, inner + trailing - 4, 11, Primary, mono: true, clip: true);
                    break;
            }
        }
        inside.Children.Add(on);

        var card = new Border
        {
            CornerRadius = new CornerRadius(6), Background = Ui.Brush("SolidBackgroundFillColorQuarternaryBrush"), Child = inside,
            BorderBrush = line ?? Ui.Brush("ControlStrokeColorSecondaryBrush"), BorderThickness = new Thickness(line == null ? 1 : 1.5),
        };
        var whole = new Grid { Width = at.Width, Height = at.Height };
        whole.Children.Add(card);
        if (box.Flag("selected"))
            whole.Children.Add(new Border { Margin = new Thickness(-3), CornerRadius = new CornerRadius(9), BorderThickness = new Thickness(2.5), BorderBrush = Ui.Brush("AccentFillColorDefaultBrush"), IsHitTestVisible = false });
        return whole;
    }

    /// <summary>A run of cheap operators: closed, one node with a dot per operator, how many they are and their time together; open, the same as a
    /// header over its boxes, with a dashed line around all of them.</summary>
    private void AddRun(JsonElement run)
    {
        var at = Frame(run);
        var open = run.Flag("open");
        var dashes = Ui.Brush("ControlStrongStrokeColorDefaultBrush");
        if (run.Part("outline") != null)
        {
            var around = Frame(run, "outline");
            var outline = new Rectangle { Width = around.Width, Height = around.Height, RadiusX = 10, RadiusY = 10, Fill = Ui.Brush("SubtleFillColorTertiaryBrush"), Stroke = dashes, StrokeThickness = 1, StrokeDashArray = new DoubleCollection { 4, 3 }, IsHitTestVisible = false };
            Canvas.SetLeft(outline, around.X);
            Canvas.SetTop(outline, around.Y);
            canvas.Children.Add(outline);
        }
        var node = new Grid { Width = at.Width, Height = at.Height };
        if (!open)
        {
            node.Children.Add(new Rectangle { RadiusX = 6, RadiusY = 6, Fill = Ui.Brush("SolidBackgroundFillColorQuarternaryBrush") });
            node.Children.Add(new Rectangle { RadiusX = 6, RadiusY = 6, Fill = Ui.Brush("SubtleFillColorTertiaryBrush"), Stroke = dashes, StrokeThickness = 1, StrokeDashArray = new DoubleCollection { 4, 3 } });
        }
        var row = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 3, VerticalAlignment = VerticalAlignment.Center, Margin = new Thickness(open ? 6 : 12, 0, 24, 0) };
        // A dot per operator in the colour of its kind.
        foreach (var kind in run.Part("kinds")!.Value.EnumerateArray()) row.Children.Add(new Ellipse { Width = 7, Height = 7, Fill = Colour(kind.GetString() ?? ""), VerticalAlignment = VerticalAlignment.Center });
        var words = new TextBlock { FontSize = 12, Margin = new Thickness(4, 0, 0, 1), VerticalAlignment = VerticalAlignment.Center, TextTrimming = TextTrimming.CharacterEllipsis };
        words.Inlines.Add(new Run { Text = run.Text("title"), Foreground = Primary });
        words.Inlines.Add(new Run { Text = "  ·  " + run.Text("time"), Foreground = Ui.Secondary, FontSize = 11.5 });
        row.Children.Add(words);
        node.Children.Add(row);
        var chevron = Chevron(open, Ui.Secondary);
        chevron.HorizontalAlignment = HorizontalAlignment.Right;
        chevron.Margin = new Thickness(0, 0, open ? 6 : 12, 0);
        node.Children.Add(chevron);
        var index = run.Number("i");
        var button = Plain(node, "Sql.Execution.Run." + index, run.Text("spoken") + (open ? ", shown each" : ", shown as one"), run.Text("tip"),
                           () => { keepsFirstView = false; Apply(Core.Call("executionRun", ("index", index), ("dark", dark)), "Sql.Execution.Run." + index); });
        Canvas.SetLeft(button, at.X);
        Canvas.SetTop(button, at.Y);
        canvas.Children.Add(button);
    }

    /// <summary>The figures of the statement as a row of small tiles: "TOTAL TIME 38 ms". Those that do not fit are left out from the end; all of them are in the tool tip.</summary>
    private void ShowFigures(JsonElement d)
    {
        figures.Children.Clear();
        figureWidths.Clear();
        var all = d.Part("figures")!.Value.EnumerateArray().ToList();
        var tip = string.Join("\n", all.Select(f => f.Text("detail")));
        foreach (var figure in all)
        {
            var words = new TextBlock { VerticalAlignment = VerticalAlignment.Center };
            words.Inlines.Add(new Run { Text = figure.Text("label").ToUpperInvariant(), FontSize = 9.5, FontWeight = Ui.SemiBold, Foreground = Ui.Secondary, CharacterSpacing = 30 });
            words.Inlines.Add(new Run { Text = "  " + figure.Text("value"), FontSize = 12, FontWeight = Ui.SemiBold, Foreground = Primary });
            var tile = new Border { Child = words, CornerRadius = new CornerRadius(4), Padding = new Thickness(8, 2, 8, 3), Background = Ui.Brush("SubtleFillColorTertiaryBrush"), BorderBrush = Ui.Brush("ControlStrokeColorDefaultBrush"), BorderThickness = new Thickness(1) };
            ToolTipService.SetToolTip(tile, tip);
            tile.Measure(new Size(double.PositiveInfinity, double.PositiveInfinity));
            figureWidths.Add(tile.DesiredSize.Width);
            figures.Children.Add(tile);
        }
        // (The tiles are words for the eye; what they say is said once, by the line's title.)
        AutomationProperties.SetHelpText(title, d.Text("figuresSpoken"));
        AutomationProperties.SetName(title, d.Text("title") + ". " + d.Text("figuresSpoken"));
        FitFigures();
    }

    private void FitFigures()
    {
        var room = figuresHost.ActualWidth;
        if (room <= 0) return;
        double used = 0;
        for (var i = 0; i < figures.Children.Count && i < figureWidths.Count; i++)
        {
            used += figureWidths[i] + (i > 0 ? figures.Spacing : 0);
            figures.Children[i].Visibility = used <= room ? Visibility.Visible : Visibility.Collapsed;
        }
    }

    /// <summary>Beside the tree: where the time went. The kinds of operators as one bar, then every operator with its time, the slowest first.
    /// A click on a row shows its box.</summary>
    private void ShowRanking(JsonElement d)
    {
        divider.Background = Ui.Brush("DividerStrokeColorDefaultBrush");
        rankingTitle.Foreground = Ui.Secondary;
        kindBar.Children.Clear();
        kindBar.ColumnDefinitions.Clear();
        kindBar.Background = Track;
        var rest = 1.0;
        foreach (var kind in d.Part("kinds")!.Value.EnumerateArray())
        {
            var fraction = Real(kind, "fraction");
            rest -= fraction;
            kindBar.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(Math.Max(fraction, 0.0001), GridUnitType.Star) });
            // (A hairline of the track between two kinds.)
            var piece = new Border { Background = Colour(kind.Text("color")), Margin = new Thickness(0, 0, 1, 0) };
            Grid.SetColumn(piece, kindBar.ColumnDefinitions.Count - 1);
            kindBar.Children.Add(piece);
        }
        if (rest > 0.0001) kindBar.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(rest, GridUnitType.Star) });
        ToolTipService.SetToolTip(kindBar, d.Text("kindWords").Replace(", ", "\n"));
        AutomationProperties.SetHelpText(rankingTitle, d.Text("kindWords"));

        rankingRows.Children.Clear();
        const double rowHeight = 36, percentWidth = 44, timeWidth = 60;
        double width = rankingWidth, left = 14, right = width - 14, nameLeft = left + 13;
        var place = 0;
        foreach (var rank in d.Part("ranking")!.Value.EnumerateArray())
        {
            var line = Colour(rank.Text("line"));
            var on = new Canvas { Width = width, Height = rowHeight };
            if (rank.Flag("selected"))
            {
                var mark = new Border { Width = width - 12, Height = rowHeight - 2, CornerRadius = new CornerRadius(4), Background = Ui.Brush("AccentFillColorDefaultBrush"), Opacity = 0.16 };
                Canvas.SetLeft(mark, 6);
                Canvas.SetTop(mark, 1);
                on.Children.Add(mark);
            }
            var dot = new Ellipse { Width = 7, Height = 7, Fill = Colour(rank.Text("kind")) };
            Canvas.SetLeft(dot, left);
            Canvas.SetTop(dot, 9);
            on.Children.Add(dot);
            Words(on, rank.Text("percent"), right - percentWidth, 4, percentWidth, 11.5, Colour(rank.Text("ink")) ?? Ui.Secondary, strong: true, right: true);
            Words(on, rank.Text("time"), right - percentWidth - timeWidth, 4, timeWidth, 11.5, Primary, right: true);
            // The name, and the operator behind a table's name, on one line.
            var name = Words(on, "", nameLeft, 4, right - percentWidth - timeWidth - 4 - nameLeft, 12, Primary);
            name.Inlines.Add(new Run { Text = rank.Text("title") });
            if (rank.Text("subtitle").Length > 0) name.Inlines.Add(new Run { Text = "  " + rank.Text("subtitle"), FontSize = 11, Foreground = Ui.Secondary });
            var track = right - nameLeft;
            Bar(on, nameLeft, 25, track, 3, Track);
            var share = Real(rank, "share");
            if (share > 0) Bar(on, nameLeft, 25, Math.Max(2, track * Math.Min(1, share)), 3, line ?? Ui.Secondary);
            var box = rank.Number("box");
            var id = "Sql.Execution.Time." + place++;
            rankingRows.Children.Add(Plain(on, id, rank.Text("spoken") + (rank.Flag("selected") ? ", selected" : ""), "", () =>
            {
                keepsFirstView = false;
                var answer = Core.Call("executionRank", ("box", box), ("dark", dark));
                Apply(answer, id);
                if (answer.Part("reveal") != null) Reveal(Frame(answer, "reveal"));
            }));
        }
    }

    // MARK: the size of the tree

    /// <summary>Whether the list stands beside the tree in the area there is, and how small the tree is made to be seen whole in the rest (the core says both).</summary>
    private double Fit()
    {
        var fit = Core.Call("executionFit", ("area", ActualWidth), ("scroller", 0));
        if (Real(fit, "rankingWidth") > 0) rankingWidth = Real(fit, "rankingWidth");
        rankingPane.Width = rankingWidth;
        rankingPane.Visibility = divider.Visibility = fit.Flag("ranking") ? Visibility.Visible : Visibility.Collapsed;
        return Math.Max(0.1, Real(fit, "scale"));
    }

    /// <summary>A plan is first seen whole in its width: at its own size when that fits beside the list, else made smaller until it does, from its
    /// top, with the operator that produces the result in the middle. Later the person's own zoom and place stay.</summary>
    private void Place()
    {
        if (!has || Visibility != Visibility.Visible || ActualWidth < 2 || ActualHeight < 2) return;
        var scale = Fit();
        if (!(awaitsFirstView || keepsFirstView)) return;
        if (!awaitsFirstView && ActualWidth == firstViewWidth) return;
        awaitsFirstView = false;
        keepsFirstView = true;
        firstViewWidth = ActualWidth;
        Zoom(scale);
    }

    private void Zoom(double scale)
    {
        DispatcherQueue.TryEnqueue(() =>
        {
            scroll.UpdateLayout();
            // The top of the plan, with the operator that produces the result in the middle of what is seen.
            var x = Math.Max(0, rootMiddle * scale - scroll.ViewportWidth / 2);
            scroll.ChangeView(x, 0, (float)scale, true);
            AutomationProperties.SetItemStatus(this, $"zoom={Math.Round(scale * 100)}%");
        });
    }

    /// <summary>A box that was chosen in the list comes into sight, with a little room around it.</summary>
    private void Reveal(Rect box)
    {
        DispatcherQueue.TryEnqueue(() =>
        {
            scroll.UpdateLayout();
            double zoom = scroll.ZoomFactor, margin = 24;
            double x0 = (box.X - margin) * zoom, x1 = (box.X + box.Width + margin) * zoom, y0 = (box.Y - margin) * zoom, y1 = (box.Y + box.Height + margin) * zoom;
            double x = scroll.HorizontalOffset, y = scroll.VerticalOffset;
            if (x0 < x) x = x0; else if (x1 > x + scroll.ViewportWidth) x = Math.Min(x0, x1 - scroll.ViewportWidth);
            if (y0 < y) y = y0; else if (y1 > y + scroll.ViewportHeight) y = Math.Min(y0, y1 - scroll.ViewportHeight);
            scroll.ChangeView(Math.Max(0, x), Math.Max(0, y), null, false);
        });
    }
}
