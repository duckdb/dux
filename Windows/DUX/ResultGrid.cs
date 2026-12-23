// A result's rows on screen: a grid of cells as in a spreadsheet. The grid holds no rows and no rules: the
// core has the result's grid without a view (Workbench.GridSession: the pages, the selection, what is folded
// out, the widths) and describes the rows that are in sight; this draws them and tells the core what the
// keyboard and the pointer did. Views exist for the rows in sight and no others, whatever the result's size:
// it is scrolled by rows, not by a panel as high as the result.
using System;
using System.Collections.Generic;
using System.Diagnostics;
using System.Globalization;
using System.IO;
using System.Linq;
using System.Text;
using System.Text.Json;
using Microsoft.UI.Input;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Automation;
using Microsoft.UI.Xaml.Automation.Peers;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Controls.Primitives;
using Microsoft.UI.Xaml.Documents;
using Microsoft.UI.Xaml.Input;
using Microsoft.UI.Xaml.Media;
using Microsoft.UI.Xaml.Shapes;
using Windows.Foundation;
using Windows.System;
using Windows.UI;
using Path = Microsoft.UI.Xaml.Shapes.Path;

namespace Dux;

/// <summary>The brushes of a grid, in the appearance the window has now (one looked up in code is the theme's of that moment).</summary>
internal sealed class GridPalette
{
    public readonly Brush Primary, Secondary, Tertiary, Band, Line, Accent, Selection, GutterSelection, FieldName, MapKey, Sketch, SketchFill, Ground;
    public readonly bool Dark;

    public GridPalette(bool dark)
    {
        Dark = dark;
        Primary = Ui.Brush("TextFillColorPrimaryBrush");
        Secondary = Ui.Brush("TextFillColorSecondaryBrush");
        Tertiary = Ui.Brush("TextFillColorTertiaryBrush");
        Band = Ui.Brush("SubtleFillColorTertiaryBrush");
        Line = Ui.Brush("DividerStrokeColorDefaultBrush");
        Accent = Ui.Brush("AccentFillColorDefaultBrush");
        Ground = Ui.Brush("LayerFillColorDefaultBrush");
        var accent = Accent is SolidColorBrush solid ? solid.Color : Color.FromArgb(255, 0, 120, 212);
        Selection = new SolidColorBrush(Color.FromArgb(0x47, accent.R, accent.G, accent.B));
        GutterSelection = new SolidColorBrush(Color.FromArgb(0x2E, accent.R, accent.G, accent.B));
        // (As the Mac's grid: field names in a quiet blue, a map's keys in the blue DuckDB's client gives to names.)
        FieldName = new SolidColorBrush(dark ? Color.FromArgb(255, 0x7F, 0xA6, 0xC4) : Color.FromArgb(255, 0x4A, 0x6F, 0x94));
        MapKey = new SolidColorBrush(dark ? Color.FromArgb(255, 0x00, 0xAF, 0xFF) : Color.FromArgb(255, 0x00, 0x5F, 0xAF));
        // (The first of the charts' colours, which the map draws a single geometry in.)
        var shape = dark ? Color.FromArgb(255, 0x2E, 0xAF, 0xFF) : Color.FromArgb(255, 0x09, 0x96, 0xE1);
        Sketch = new SolidColorBrush(shape);
        SketchFill = new SolidColorBrush(Color.FromArgb(dark ? (byte)0x4D : (byte)0x3D, shape.R, shape.G, shape.B));
    }

    public Brush Role(string role) => role switch
    {
        "punctuation" => Secondary,
        "fieldName" => FieldName,
        "mapKey" => MapKey,
        "null" or "more" => Tertiary,
        _ => Primary,
    };
}

/// <summary>A divider between two column headers: the pointer over it says that it can be dragged.</summary>
internal sealed class HeaderGrip : Grid
{
    public HeaderGrip()
    {
        Background = new SolidColorBrush(Microsoft.UI.Colors.Transparent);
        ProtectedCursor = InputSystemCursor.Create(InputSystemCursorShape.SizeWestEast);
    }
}

/// <summary>The lower edge of a map under a row: dragged, the map becomes higher or lower.</summary>
internal sealed class MapGrip : Grid
{
    public MapGrip()
    {
        Background = new SolidColorBrush(Microsoft.UI.Colors.Transparent);
        ProtectedCursor = InputSystemCursor.Create(InputSystemCursorShape.SizeNorthSouth);
    }

    /// <summary>(Known to a screen reader, and to what proves the window, as the edge that sizes the map.)</summary>
    protected override AutomationPeer OnCreateAutomationPeer() => new GripPeer(this);

    private sealed class GripPeer : FrameworkElementAutomationPeer
    {
        public GripPeer(FrameworkElement owner) : base(owner) { }
        protected override AutomationControlType GetAutomationControlTypeCore() => AutomationControlType.Thumb;
        protected override bool IsControlElementCore() => true;
        protected override bool IsContentElementCore() => false;
    }
}

/// <summary>One row in sight. To a screen reader it is an item of the grid that says its cells.</summary>
internal sealed class GridRowView : Canvas
{
    public int Row = -1;
    public string Signature = "";
    public string Spoken = "";
    public double RowHeight;
    public int Extra;
    public int MapColumn = -1;
    public double MapHeight;
    public long RowId = -1;
    public readonly Border Band = new() { Visibility = Visibility.Collapsed, IsHitTestVisible = false };
    public readonly Canvas Cells = new();
    public readonly Rectangle Selected = new() { IsHitTestVisible = false, Visibility = Visibility.Collapsed };
    public readonly Border FocusRing = new() { IsHitTestVisible = false, Visibility = Visibility.Collapsed, BorderThickness = new Thickness(1.5), CornerRadius = new CornerRadius(2) };
    public readonly Border GutterBack = new() { IsHitTestVisible = false };
    public readonly TextBlock Number = new() { FontSize = 12, TextAlignment = TextAlignment.Right, IsHitTestVisible = false };
    public readonly Border MapHost = new() { Visibility = Visibility.Collapsed };
    public readonly MapGrip Grip = new() { Visibility = Visibility.Collapsed, Height = 8 };
    public readonly RectangleGeometry CellsClip = new();
    public readonly TranslateTransform CellsShift = new();
    /// <summary>Where each line of each cell is, for the pointer: the cell's column, the line (0: the cell itself), whether it folds.</summary>
    public readonly List<(int Column, int Line, bool Folds, bool WholeLine)> Branches = new();

    public GridRowView()
    {
        Cells.Clip = CellsClip;
        Cells.RenderTransform = CellsShift;
        Children.Add(Band);
        Children.Add(Cells);
        Children.Add(GutterBack);
        Children.Add(Number);
        Children.Add(MapHost);
        Children.Add(Grip);
    }

    protected override AutomationPeer OnCreateAutomationPeer() => new GridRowPeer(this);
}

internal sealed class GridRowPeer : FrameworkElementAutomationPeer
{
    private readonly GridRowView row;
    public GridRowPeer(GridRowView row) : base(row) { this.row = row; }
    protected override AutomationControlType GetAutomationControlTypeCore() => AutomationControlType.DataItem;
    protected override string GetNameCore() => row.Spoken;
    protected override string GetClassNameCore() => "GridRow";
    protected override bool IsContentElementCore() => true;
    protected override bool IsControlElementCore() => true;
}

/// <summary>The part of the grid the rows are in: to a screen reader, the grid.</summary>
internal sealed class GridBody : Canvas
{
    public string Spoken = "Result";
    protected override AutomationPeer OnCreateAutomationPeer() => new GridBodyPeer(this);
}

internal sealed class GridBodyPeer : FrameworkElementAutomationPeer
{
    private readonly GridBody body;
    public GridBodyPeer(GridBody body) : base(body) { this.body = body; }
    protected override AutomationControlType GetAutomationControlTypeCore() => AutomationControlType.DataGrid;
    protected override string GetNameCore() => body.Spoken;
    protected override string GetClassNameCore() => "ResultGrid";
    protected override bool IsContentElementCore() => true;
    protected override bool IsControlElementCore() => true;
}

internal sealed class ResultGrid : UserControl
{
    public const double RowHeight = 28, LineHeight = 22, HeaderHeight = 44, BarSize = 14;
    /// <summary>The height a grid of so many rows asks for where it is given one (an answer's card).</summary>
    public static double HeightFor(int rows) => HeaderHeight + Math.Max(1, rows) * RowHeight + BarSize + 2;

    /// <summary>For a grid that is as high as its rows (in an answer, in a table's summary): the height of the rows
    /// as they are, what is folded out and the maps under them included, up to so many rows' height. It follows
    /// what is folded out and in from then on; beyond the limit the grid scrolls.</summary>
    public void Fit(int rows, int most)
    {
        fitMost = most;
        if (rowsHeight <= 0) rowsHeight = Math.Max(1, rows) * RowHeight;
        FitHeight();
    }

    private void FitHeight()
    {
        if (fitMost <= 0) return;
        // (What stands around the rows is measured, not assumed: the header, the bar that scrolls sideways when
        // there is one, and the line under the rows that says what is selected.)
        var around = ActualHeight > 0 && body.ActualHeight > 0 ? ActualHeight - body.ActualHeight : HeaderHeight + BarSize;
        var height = around + Math.Min(Math.Max(rowsHeight, RowHeight), fitMost * RowHeight) + 2;
        if (double.IsNaN(Height) || Math.Abs(Height - height) > 0.5) Height = height;
    }

    private int fitMost;
    private double rowsHeight;

    private static readonly Dictionary<string, WeakReference<ResultGrid>> Grids = new();
    private static readonly FontFamily Icons = new("Segoe Fluent Icons, Segoe MDL2 Assets");
    private static readonly string? TimingFile = Environment.GetEnvironmentVariable("DUX_GRID_TIMING");

    private Point downAt;

    /// <summary>Escape with nothing of the grid's to give up.</summary>
    public event Action? Escaped;

    private readonly string target;
    private readonly string id;
    private readonly Grid root = new();
    private readonly Grid header = new() { HorizontalAlignment = HorizontalAlignment.Left };
    private readonly Canvas headerCells = new();
    private readonly TranslateTransform headerShift = new();
    private readonly RectangleGeometry headerClip = new();
    private readonly GridBody body = new() { Background = new SolidColorBrush(Microsoft.UI.Colors.Transparent) };
    private readonly Canvas lines = new() { IsHitTestVisible = false };
    private readonly Canvas rowsHost = new();
    private readonly ScrollBar vertical = new() { Orientation = Orientation.Vertical, IndicatorMode = ScrollingIndicatorMode.MouseIndicator, Visibility = Visibility.Collapsed };
    private readonly ScrollBar horizontal = new() { Orientation = Orientation.Horizontal, IndicatorMode = ScrollingIndicatorMode.MouseIndicator, Visibility = Visibility.Collapsed };
    private readonly Grid status = new() { Visibility = Visibility.Collapsed, Height = 28, Padding = new Thickness(12, 0, 12, 0), ColumnSpacing = 8 };
    private readonly TextBlock summary = new() { VerticalAlignment = VerticalAlignment.Center, HorizontalAlignment = HorizontalAlignment.Right, FontSize = 12, TextTrimming = TextTrimming.CharacterEllipsis };
    private readonly TextBlock copyText = new() { VerticalAlignment = VerticalAlignment.Center, FontSize = 12 };
    private readonly ProgressBar copyBar = new() { Width = 120, Maximum = 1, VerticalAlignment = VerticalAlignment.Center };
    private readonly Button copyCancel = new() { Content = "Cancel", Padding = new Thickness(8, 1, 8, 2), MinHeight = 0, FontSize = 12 };
    private readonly TextBlock stateText = new() { Opacity = 0, IsHitTestVisible = false, Width = 1, Height = 1, HorizontalAlignment = HorizontalAlignment.Left, VerticalAlignment = VerticalAlignment.Top };
    private readonly TextBlock empty = new() { Text = "No rows", Margin = new Thickness(16, 12, 0, 0), Visibility = Visibility.Collapsed, IsHitTestVisible = false };
    private readonly RectangleGeometry bodyClip = new();
    private GridPalette palette = new(false);

    // What the core said last of this grid.
    private string key = "";
    private int order = -1;
    private int rowCount;
    private double gutter = 56;
    private string[] names = Array.Empty<string>();
    private string[] types = Array.Empty<string>();
    private string[] fullTypes = Array.Empty<string>();
    private string[] sorts = Array.Empty<string>();
    private bool[] right = Array.Empty<bool>();
    private bool[] geometry = Array.Empty<bool>();
    private bool[] nested = Array.Empty<bool>();
    private double[] widths = Array.Empty<double>();
    private double[] lefts = Array.Empty<double>();      // where each column begins, from the left edge of the first
    private double total;
    private (int ar, int ac, int fr, int fc, int child)? selection;
    private bool hasGeometry, onMap, oneColumn;
    private string headerSignature = "";

    // Where the grid is scrolled to: the first row in sight, and how much of it is above the edge.
    private int topRow;
    private double topOffset;
    private double left;
    private int themeVersion;
    private readonly Dictionary<int, GridRowView> shown = new();
    private readonly List<GridRowView> spare = new();
    private readonly Dictionary<long, FrameworkElement> maps = new();
    private readonly Dictionary<long, string> mapIds = new();
    private readonly Dictionary<string, string> mapNotes = new();
    private int c0, c1;
    private bool laying, pending;
    private bool dragging, movedSinceDown;
    private (int row, int column, int line, bool all)? clickedBranch;
    private (int column, double start, double width)? sizing;
    private (int column, long at) lastGripPress = (-1, 0);
    private (int row, double start, double height)? mapSizing;
    private bool shownMessage;
    private CellInspector? inspector;

    public ResultGrid(string target, string automationId)
    {
        this.target = target;
        id = automationId;
        Grids[target] = new WeakReference<ResultGrid>(this);
        IsTabStop = true;
        UseSystemFocusVisuals = true;
        root.RowDefinitions.Add(new RowDefinition { Height = new GridLength(HeaderHeight) });
        root.RowDefinitions.Add(new RowDefinition { Height = new GridLength(1, GridUnitType.Star) });
        root.RowDefinitions.Add(new RowDefinition { Height = GridLength.Auto });
        root.RowDefinitions.Add(new RowDefinition { Height = GridLength.Auto });
        root.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
        root.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
        header.Children.Add(headerCells);
        headerCells.RenderTransform = headerShift;
        headerCells.Clip = headerClip;
        root.Children.Add(header);
        Grid.SetRow(body, 1);
        body.Clip = bodyClip;
        body.Children.Add(lines);
        body.Children.Add(rowsHost);
        root.Children.Add(body);
        Grid.SetRow(empty, 1);
        root.Children.Add(empty);
        Grid.SetRow(vertical, 1);
        Grid.SetColumn(vertical, 1);
        root.Children.Add(vertical);
        Grid.SetRow(horizontal, 2);
        root.Children.Add(horizontal);
        Grid.SetRow(status, 3);
        Grid.SetColumnSpan(status, 2);
        status.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
        status.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
        status.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
        status.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
        status.Children.Add(copyText);
        Grid.SetColumn(copyBar, 1);
        status.Children.Add(copyBar);
        Grid.SetColumn(copyCancel, 2);
        status.Children.Add(copyCancel);
        Grid.SetColumn(summary, 3);
        status.Children.Add(summary);
        root.Children.Add(status);
        root.Children.Add(stateText);
        Content = root;

        AutomationProperties.SetAutomationId(body, id);
        // (The keyboard is in the control around the rows; a screen reader hears what it is.)
        AutomationProperties.SetAutomationId(this, id + ".View");
        AutomationProperties.SetName(this, "Result");
        AutomationProperties.SetAutomationId(stateText, id + ".State");
        AutomationProperties.SetAutomationId(summary, id + ".Selection");
        AutomationProperties.SetAutomationId(copyText, id + ".Copying");
        Ui.Name(copyCancel, id + ".CopyCancel", "Cancel");
        copyCancel.Click += (_, _) => Core.Call("gridCopyCancel", ("target", target));

        vertical.Scroll += (_, args) => { ScrollToRow(args.NewValue); };
        horizontal.Scroll += (_, args) => { left = args.NewValue; Lay(); };
        body.SizeChanged += (_, _) => Lay();
        header.PointerMoved += (_, args) =>
        {
            if (sizing is not var (column, start, was)) return;
            Core.Call("gridWidth", ("target", target), ("column", column), ("width", was + args.GetCurrentPoint(header).Position.X - start));
            Refresh();
        };
        header.PointerReleased += (_, args) => { if (sizing != null) { sizing = null; header.ReleasePointerCapture(args.Pointer); } };
        header.PointerCaptureLost += (_, _) => sizing = null;
        body.PointerPressed += OnPressed;
        body.PointerMoved += OnMoved;
        body.PointerReleased += OnReleased;
        body.PointerCaptureLost += (_, _) => { dragging = false; mapSizing = null; };
        body.DoubleTapped += OnDoubleTapped;
        PointerWheelChanged += OnWheel;
        KeyDown += OnKey;
        body.ContextRequested += OnContext;
        ActualThemeChanged += (_, _) => Themed();
        Loaded += (_, _) => Themed();
        // (The focus ring is the cell's; the grid itself shows none around all of it.)
        UseSystemFocusVisuals = false;
        GotFocus += (_, _) => ShowSelection();
        LostFocus += (_, _) => ShowSelection();
    }

    /// <summary>Something the core said about a grid: for the one that shows the target.</summary>
    public static bool Route(JsonElement e)
    {
        var name = e.Text("event");
        if (name == "mapWindow")
        {
            // A map in a window of its own; the core's panel goes with the window.
            var panelId = e.Text("id");
            var window = new MapWindow(panelId, e.Text("title"), "Map.Window");
            window.Closed += (_, _) => Core.Call("mapClose", ("id", panelId));
            window.Activate();
            return true;
        }
        if (name is not ("grid" or "gridMap" or "inspect")) return false;
        if (Grids.TryGetValue(e.Text("target"), out var reference) && reference.TryGetTarget(out var grid)) grid.Told(name, e);
        return true;
    }

    private void Told(string name, JsonElement e)
    {
        switch (name)
        {
            case "grid":
                if (e.Text("failure") is { Length: > 0 } failure) { summary.Text = failure; status.Visibility = Visibility.Visible; return; }
                Refresh();
                break;
            case "gridMap":
                if (e.Text("note") is { Length: > 0 } note) mapNotes[e.Text("id")] = note; else mapNotes.Remove(e.Text("id"));
                foreach (var view in shown.Values) view.Signature = "";
                Lay();
                break;
            case "inspect":
                inspector?.Refresh();
                break;
        }
    }

    private void Themed()
    {
        palette = new GridPalette(ActualTheme == ElementTheme.Dark);
        themeVersion++;
        header.BorderBrush = palette.Line;
        summary.Foreground = palette.Secondary;
        copyText.Foreground = palette.Secondary;
        empty.Foreground = palette.Secondary;
        headerSignature = "";
        foreach (var view in shown.Values) view.Signature = "";
        Lay();
    }

    public bool HasRows => rowCount > 0;

    /// <summary>Shows the result the core describes (null: nothing).</summary>
    public void Show(JsonElement? result)
    {
        if (result is not JsonElement)
        {
            if (key != "") { key = ""; rowCount = 0; Recycle(); headerCells.Children.Clear(); headerSignature = ""; stateText.Text = ""; }
            return;
        }
        Refresh();
    }

    /// <summary>Asks the core what the grid is now, and draws what changed.</summary>
    private void Refresh()
    {
        var state = Core.Call("gridState", ("target", target));
        if (state.Flag("gone")) return;
        Take(state);
        Lay();
    }

    private void Take(JsonElement state)
    {
        var newKey = state.Text("key");
        var newOrder = state.Number("order");
        if (newKey != key)
        {
            key = newKey;
            topRow = 0; topOffset = 0; left = 0; rowsHeight = 0;
            Recycle();
            foreach (var map in maps.Values) (map as IDisposable)?.Dispose();
            maps.Clear(); mapIds.Clear(); mapNotes.Clear();
            inspector?.Close();
        }
        else if (newOrder != order)
        {
            // (Another order of the same rows: from its top.)
            topRow = 0; topOffset = 0;
        }
        order = newOrder;
        rowCount = state.Number("rowCount");
        gutter = state.Part("gutter")?.GetDouble() ?? 56;
        var columns = state.Part("columns")!.Value.EnumerateArray().ToList();
        names = columns.Select(c => c.Text("name")).ToArray();
        types = columns.Select(c => c.Text("type")).ToArray();
        fullTypes = columns.Select(c => c.Text("fullType")).ToArray();
        sorts = columns.Select(c => c.Text("sort")).ToArray();
        right = columns.Select(c => c.Flag("right")).ToArray();
        geometry = columns.Select(c => c.Flag("geometry")).ToArray();
        nested = columns.Select(c => c.Flag("nested")).ToArray();
        widths = columns.Select(c => c.Part("width")?.GetDouble() ?? 100).ToArray();
        lefts = new double[widths.Length + 1];
        for (var i = 0; i < widths.Length; i++) lefts[i + 1] = lefts[i] + widths[i];
        total = lefts[^1];
        selection = state.Part("selection") is JsonElement s ? (s.Number("ar"), s.Number("ac"), s.Number("fr"), s.Number("fc"), s.Part("child") is JsonElement c ? c.GetInt32() : -1) : null;
        hasGeometry = state.Flag("hasGeometry");
        onMap = state.Flag("onMap");
        oneColumn = state.Flag("oneColumn");
        body.Spoken = "Result";

        // The line under the grid: what is selected, and a copy that takes its time.
        var said = state.Text("summary");
        var notice = state.Text("notice");
        summary.Text = notice.Length > 0 ? notice : said;
        var copy = state.Part("copy");
        copyText.Text = copy?.Text("text") ?? "";
        copyBar.Value = copy?.Part("fraction")?.GetDouble() ?? 0;
        copyBar.Visibility = copyCancel.Visibility = copyText.Visibility = copy != null ? Visibility.Visible : Visibility.Collapsed;
        status.Visibility = said.Length > 0 || notice.Length > 0 || copy != null ? Visibility.Visible : Visibility.Collapsed;
        if (state.Part("copyMessage") is JsonElement message && !shownMessage)
        {
            shownMessage = true;
            Core.Call("gridCopySeen", ("target", target));
            var dialog = new ContentDialog { XamlRoot = XamlRoot, Title = message.Text("title"), Content = new TextBlock { Text = message.Text("detail"), TextWrapping = TextWrapping.Wrap }, CloseButtonText = "OK", RequestedTheme = Ui.Theme };
            DispatcherQueue.TryEnqueue(async () => { try { await dialog.ShowAsync(); } catch { } shownMessage = false; });
        }
    }

    private void Recycle()
    {
        foreach (var view in shown.Values) { view.Visibility = Visibility.Collapsed; view.Row = -1; view.Signature = ""; view.MapHost.Child = null; spare.Add(view); }
        shown.Clear();
    }

    // MARK: laying out

    private double ViewWidth => body.ActualWidth;
    private double ViewHeight => body.ActualHeight;
    private int PageRows => Math.Max(1, (int)(ViewHeight / RowHeight));

    private double HeightOf(int row) => shown.TryGetValue(row, out var view) && view.RowHeight > 0 ? view.RowHeight : RowHeight;

    private void ScrollToRow(double value)
    {
        var row = Math.Max(0, Math.Min(rowCount - 1, (int)Math.Floor(value)));
        topRow = row;
        topOffset = (value - row) * HeightOf(row);
        Lay();
    }

    /// <summary>Moves what is in sight by so many pixels (down when positive).</summary>
    private void ScrollBy(double pixels)
    {
        topOffset += pixels;
        while (topOffset < 0 && topRow > 0) { topRow--; topOffset += HeightOf(topRow); }
        if (topOffset < 0) topOffset = 0;
        while (topOffset >= HeightOf(topRow) && topRow < rowCount - 1) { topOffset -= HeightOf(topRow); topRow++; }
        Lay();
    }

    private void Lay()
    {
        if (laying) { pending = true; return; }
        laying = true;
        try
        {
            var watch = TimingFile != null ? Stopwatch.StartNew() : null;
            for (var round = 0; round < 4; round++) { pending = false; LayOnce(); if (!pending) break; }
            if (watch != null) Timed(watch.Elapsed.TotalMilliseconds);
        }
        finally { laying = false; }
        FitHeight();
    }

    private void LayOnce()
    {
        var width = ViewWidth; var height = ViewHeight;
        if (key == "" || width < 1 || height < 1) return;
        empty.Visibility = rowCount == 0 ? Visibility.Visible : Visibility.Collapsed;
        bodyClip.Rect = new Rect(0, 0, width, height);

        // Sideways: the columns in sight.
        var room = Math.Max(0, width - gutter);
        left = Math.Max(0, Math.Min(left, Math.Max(0, total - room)));
        horizontal.Visibility = total > room + 0.5 ? Visibility.Visible : Visibility.Collapsed;
        horizontal.Maximum = Math.Max(0, total - room); horizontal.ViewportSize = room; horizontal.LargeChange = room; horizontal.SmallChange = 40; horizontal.Value = left;
        c0 = 0;
        while (c0 < widths.Length - 1 && lefts[c0 + 1] <= left) c0++;
        c1 = c0;
        while (c1 < widths.Length && lefts[c1] < left + room) c1++;
        LayHeader(width);

        // The rows from the first in sight down to the lower edge.
        topRow = Math.Max(0, Math.Min(topRow, Math.Max(0, rowCount - 1)));
        var most = (int)Math.Ceiling(height / RowHeight) + 2;
        var answer = Core.Call("gridRows", ("target", target), ("first", topRow), ("count", most), ("c0", c0), ("c1", c1));
        var described = answer.Part("rows")?.EnumerateArray().ToList() ?? new List<JsonElement>();
        var first = answer.Number("first");
        var wanted = new HashSet<int>();
        var y = -topOffset;
        var last = topRow - 1;
        var bound = new List<(GridRowView view, double y)>();
        for (var i = 0; i < described.Count && y < height; i++)
        {
            var row = first + i;
            var view = ViewFor(row);
            Bind(view, row, described[i], width);
            wanted.Add(row);
            bound.Add((view, y));
            y += view.RowHeight;
            last = row;
        }
        // (How high all rows are, for a grid that is as high as its rows: known with the first row at the top; the
        // rows below the edge count as plain ones until they are in sight.)
        if (topRow == 0 && topOffset == 0) rowsHeight = y + Math.Max(0, rowCount - 1 - last) * RowHeight;
        // (The first row may be higher than the offset into it, after something above the edge was folded in.)
        if (bound.Count > 0 && topOffset >= bound[0].view.RowHeight && rowCount > 1 && topRow < rowCount - 1) { topOffset = 0; pending = true; }
        // At the end of the result the last row stands at the lower edge, not above it.
        if (last == rowCount - 1 && y < height && (topRow > 0 || topOffset > 0))
        {
            var gap = Math.Min(height - y, topOffset + topRow * RowHeight);
            if (gap > 0.5)
            {
                topOffset -= gap;
                while (topOffset < 0 && topRow > 0) { topRow--; topOffset += HeightOf(topRow); }
                if (topOffset < 0) topOffset = 0;
                pending = true;
            }
        }
        foreach (var row in shown.Keys.Where(r => !wanted.Contains(r)).ToList())
        {
            var view = shown[row];
            shown.Remove(row);
            view.Visibility = Visibility.Collapsed; view.Row = -1; view.Signature = ""; view.MapHost.Child = null;
            spare.Add(view);
        }
        foreach (var (view, top) in bound)
        {
            Canvas.SetTop(view, Math.Round(top));
            view.Width = width;
            view.CellsShift.X = -left;
            view.CellsClip.Rect = new Rect(gutter + left, 0, Math.Max(0, width - gutter), view.RowHeight);
            view.Visibility = Visibility.Visible;
        }
        ShowSelection();
        LayLines(width, Math.Min(height, Math.Max(0, y)));

        var pageRows = height / RowHeight;
        vertical.Visibility = rowCount > pageRows || topRow > 0 ? Visibility.Visible : Visibility.Collapsed;
        vertical.Maximum = Math.Max(0, rowCount - pageRows); vertical.ViewportSize = pageRows; vertical.LargeChange = Math.Max(1, pageRows - 1); vertical.SmallChange = 1;
        vertical.Value = Math.Min(vertical.Maximum, topRow + topOffset / HeightOf(topRow));
        SayState();
    }

    // MARK: measuring (only with DUX_GRID_TIMING set: a file that gets a line for each layout and each late frame)

    private int lays;
    private double layMost, frameMost;
    private long lastLay, lastFrame;
    private bool framesWatched;

    private void Timed(double milliseconds)
    {
        lays++;
        layMost = Math.Max(layMost, milliseconds);
        lastLay = Stopwatch.GetTimestamp();
        if (!framesWatched) { framesWatched = true; Microsoft.UI.Xaml.Media.CompositionTarget.Rendering += OnFrame; }
        try { File.AppendAllText(TimingFile!, string.Create(CultureInfo.InvariantCulture, $"lay\t{rowCount}\t{topRow}\t{shown.Count}\t{shown.Count + spare.Count}\t{milliseconds:F2}\n")); } catch { }
    }

    /// <summary>The time between two frames while the grid is being moved: what a person would see as a stutter.</summary>
    private void OnFrame(object? sender, object args)
    {
        var now = Stopwatch.GetTimestamp();
        var gap = lastFrame == 0 ? 0 : Stopwatch.GetElapsedTime(lastFrame, now).TotalMilliseconds;
        var moving = lastLay != 0 && Stopwatch.GetElapsedTime(lastLay, now).TotalMilliseconds < 200;
        lastFrame = now;
        if (!moving || gap <= 0) return;
        if (gap > frameMost) frameMost = gap;
        if (gap > 34) { try { File.AppendAllText(TimingFile!, string.Create(CultureInfo.InvariantCulture, $"frame\t{rowCount}\t{topRow}\t{gap:F1}\n")); } catch { } }
    }

    private GridRowView ViewFor(int row)
    {
        if (shown.TryGetValue(row, out var view)) return view;
        if (spare.Count > 0) { view = spare[^1]; spare.RemoveAt(spare.Count - 1); }
        else { view = new GridRowView(); rowsHost.Children.Add(view); }
        view.Row = row;
        view.Signature = "";
        shown[row] = view;
        return view;
    }

    private void SayState()
    {
        var text = new StringBuilder();
        text.Append(CultureInfo.InvariantCulture, $"rows={rowCount} realized={shown.Count + spare.Count} shown={shown.Count} top={topRow} columns={c0}-{c1 - 1}");
        if (selection is var (ar, ac, fr, fc, child)) text.Append(CultureInfo.InvariantCulture, $" selection=r{Math.Min(ar, fr) + 1}c{Math.Min(ac, fc) + 1}:r{Math.Max(ar, fr) + 1}c{Math.Max(ac, fc) + 1} focus=r{fr + 1}c{fc + 1}{(child >= 0 ? "." + (child + 1) : "")}");
        else text.Append(" selection=none");
        text.Append(" widths=").Append(string.Join(",", widths.Select(w => ((int)w).ToString(CultureInfo.InvariantCulture))));
        text.Append(" sort=").Append(string.Join(",", sorts.Select((s, i) => s.Length > 0 ? $"{i + 1}{s[0]}" : "").Where(s => s.Length > 0)));
        text.Append(" open=").Append(string.Join(",", shown.Values.Where(v => v.Extra > 0).OrderBy(v => v.Row).Select(v => $"r{v.Row + 1}+{v.Extra}")));
        text.Append(" maps=").Append(string.Join(",", shown.Values.Where(v => v.MapColumn >= 0).OrderBy(v => v.Row).Select(v => $"r{v.Row + 1}:{(int)v.MapHeight}")));
        text.Append(" focused=").Append(FocusState != FocusState.Unfocused ? "yes" : "no");
        if (TimingFile != null) text.Append(CultureInfo.InvariantCulture, $" lays={lays} layMost={layMost:F0}ms frameMost={frameMost:F0}ms");
        if (stateText.Text != text.ToString()) { stateText.Text = text.ToString(); AutomationProperties.SetName(stateText, text.ToString()); }
    }

    // MARK: the header

    private void LayHeader(double width)
    {
        header.Width = width;
        header.Height = HeaderHeight;
        header.BorderThickness = new Thickness(0, 0, 0, 1);
        headerShift.X = -left;
        headerClip.Rect = new Rect(gutter + left, 0, Math.Max(0, width - gutter), HeaderHeight);
        var signature = $"{key}|{themeVersion}|{c0}|{c1}|{gutter}|" + string.Join(",", widths.Skip(c0).Take(c1 - c0)) + "|" + string.Join(",", sorts);
        if (signature == headerSignature) return;
        headerSignature = signature;
        headerCells.Children.Clear();
        for (var i = c0; i < c1; i++)
        {
            var column = i;
            var name = new TextBlock { Text = names[i], FontWeight = Ui.SemiBold, TextTrimming = TextTrimming.CharacterEllipsis, Foreground = palette.Primary };
            var type = new TextBlock { Text = types[i], FontSize = 11, TextTrimming = TextTrimming.CharacterEllipsis, Foreground = palette.Secondary };
            var texts = new StackPanel { VerticalAlignment = VerticalAlignment.Center };
            texts.Children.Add(name);
            texts.Children.Add(type);
            name.HorizontalAlignment = type.HorizontalAlignment = right[i] ? HorizontalAlignment.Right : HorizontalAlignment.Left;
            var content = new Grid { ColumnSpacing = 4 };
            content.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
            content.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
            content.Children.Add(texts);
            if (sorts[i].Length > 0)
            {
                // (Which way the column is sorted: the accent's arrow, as the Mac's header has it.)
                var arrow = new FontIcon { FontFamily = Icons, Glyph = sorts[i] == "ascending" ? "\uE70E" : "\uE70D", FontSize = 10, Foreground = palette.Accent, VerticalAlignment = VerticalAlignment.Center };
                Grid.SetColumn(arrow, 1);
                content.Children.Add(arrow);
            }
            var button = new Button
            {
                Content = content, Width = widths[i], Height = HeaderHeight - 1, Padding = new Thickness(12, 0, 10, 0), BorderThickness = new Thickness(0), CornerRadius = new CornerRadius(0),
                Background = new SolidColorBrush(Microsoft.UI.Colors.Transparent), HorizontalContentAlignment = HorizontalAlignment.Stretch, IsTabStop = false,
            };
            ToolTipService.SetToolTip(button, names[i] + "\n" + fullTypes[i]);
            Ui.Name(button, $"{id}.Header.{i}", names[i] + (sorts[i].Length > 0 ? ", sorted " + sorts[i] : ""));
            button.Click += (_, _) => Core.Call("sort", ("target", target), ("column", column));
            Canvas.SetLeft(button, gutter + lefts[i]);
            headerCells.Children.Add(button);
            var rule = new Rectangle { Width = 1, Height = HeaderHeight - 16, Fill = palette.Line, IsHitTestVisible = false };
            Canvas.SetLeft(rule, gutter + lefts[i + 1] - 1);
            Canvas.SetTop(rule, 8);
            headerCells.Children.Add(rule);
            var grip = new HeaderGrip { Width = 9, Height = HeaderHeight };
            Canvas.SetLeft(grip, gutter + lefts[i + 1] - 5);
            // (The header holds the pointer while a divider is dragged: its heads are made anew with every width.)
            // (A second press soon after the first, on the same divider, fits the column to what it holds: the header
            // holds the pointer, so the press is counted here.)
            grip.PointerPressed += (_, args) =>
            {
                args.Handled = true;
                var now = Environment.TickCount64;
                if (lastGripPress.column == column && now - lastGripPress.at < 500)
                {
                    lastGripPress = (-1, 0);
                    sizing = null;
                    Core.Call("gridFit", ("target", target), ("column", column), ("first", topRow), ("count", PageRows + 1));
                    Refresh();
                    return;
                }
                lastGripPress = (column, now);
                sizing = (column, args.GetCurrentPoint(header).Position.X, widths[column]);
                header.CapturePointer(args.Pointer);
            };
            // (Over the heads on both of its sides: a press a little right of the line sizes too, and does not sort.)
            Canvas.SetZIndex(grip, 1);
            headerCells.Children.Add(grip);
        }
    }

    /// <summary>The lines between the columns, behind the rows, as far down as there are rows.</summary>
    private void LayLines(double width, double height)
    {
        lines.Children.Clear();
        for (var i = c0; i < c1; i++)
        {
            var x = gutter + lefts[i + 1] - left - 1;
            if (x < gutter || x > width) continue;
            var line = new Rectangle { Width = 1, Height = height, Fill = palette.Line, Opacity = 0.6 };
            Canvas.SetLeft(line, x);
            lines.Children.Add(line);
        }
    }

    // MARK: a row

    private static TextBlock Chevron(bool open, Brush brush) => new() { FontFamily = Icons, Text = open ? "\uE70D" : "\uE76C", FontSize = 9, Foreground = brush, IsHitTestVisible = false };

    private void Place(GridRowView view, FrameworkElement element, double x, double top, double lineHeight)
    {
        Canvas.SetLeft(element, x);
        // (A line of text of this size is about 19 high; the glyph of a chevron 9.)
        var own = element is TextBlock { FontFamily: var family } && ReferenceEquals(family, Icons) ? 9 : element is Path or Canvas ? 18 : 19;
        Canvas.SetTop(element, top + Math.Floor((lineHeight - own) / 2));
        view.Cells.Children.Add(element);
    }

    private TextBlock Runs(JsonElement runs, double width)
    {
        var block = new TextBlock { Width = Math.Max(0, width), TextTrimming = TextTrimming.CharacterEllipsis, TextWrapping = TextWrapping.NoWrap, IsHitTestVisible = false };
        foreach (var run in runs.EnumerateArray())
        {
            var role = run[0].GetString() ?? "";
            var made = new Run { Text = run[1].GetString() ?? "", Foreground = palette.Role(role) };
            if (role == "null") made.FontStyle = Windows.UI.Text.FontStyle.Italic;
            block.Inlines.Add(made);
        }
        return block;
    }

    private Canvas Sketch(JsonElement sketch)
    {
        var figures = new PathGeometry { FillRule = FillRule.EvenOdd };
        static IEnumerable<Point> Points(JsonElement flat) { var a = flat.EnumerateArray().Select(v => v.GetDouble()).ToArray(); for (var i = 0; i + 1 < a.Length; i += 2) yield return new Point(a[i], a[i + 1]); }
        void Figure(JsonElement flat, bool closed)
        {
            var points = Points(flat).ToList();
            if (points.Count == 0) return;
            var figure = new PathFigure { StartPoint = points[0], IsClosed = closed, IsFilled = closed };
            var segment = new PolyLineSegment();
            foreach (var point in points.Skip(1)) segment.Points.Add(point);
            figure.Segments.Add(segment);
            figures.Figures.Add(figure);
        }
        var drawing = new Canvas { Width = 40, Height = 18, IsHitTestVisible = false };
        if (sketch.Part("polygons") is JsonElement polygons) foreach (var polygon in polygons.EnumerateArray()) foreach (var ring in polygon.EnumerateArray()) Figure(ring, true);
        if (sketch.Part("lines") is JsonElement drawn) foreach (var line in drawn.EnumerateArray()) Figure(line, false);
        if (figures.Figures.Count > 0)
        {
            drawing.Children.Add(new Path { Data = figures, Stroke = palette.Sketch, Fill = palette.SketchFill, StrokeThickness = 1.25, StrokeLineJoin = PenLineJoin.Round,
                                            StrokeStartLineCap = PenLineCap.Round, StrokeEndLineCap = PenLineCap.Round });
        }
        if (sketch.Part("dots") is JsonElement dots)
        {
            foreach (var dot in Points(dots))
            {
                var mark = new Ellipse { Width = 4.4, Height = 4.4, Fill = palette.Sketch };
                Canvas.SetLeft(mark, dot.X - 2.2); Canvas.SetTop(mark, dot.Y - 2.2);
                drawing.Children.Add(mark);
            }
        }
        return drawing;
    }

    private void Bind(GridRowView view, int row, JsonElement described, double width)
    {
        var signature = described.ValueKind == JsonValueKind.Null ? "-" : described.GetRawText();
        signature = $"{themeVersion}|{c0}|{c1}|{gutter}|{width}|" + string.Join(",", widths.Skip(c0).Take(c1 - c0)) + "|" + signature;
        if (view.Signature == signature) return;
        view.Signature = signature;
        view.Row = row;
        view.Cells.Children.Clear();
        view.Branches.Clear();
        view.Cells.Children.Add(view.Selected);
        view.Band.Visibility = row % 2 == 1 ? Visibility.Visible : Visibility.Collapsed;
        view.Band.Background = palette.Band;
        view.Number.Foreground = palette.Tertiary;
        view.Number.Width = Math.Max(0, gutter - 14);
        view.FocusRing.BorderBrush = palette.Accent;
        Canvas.SetTop(view.Number, 6);
        AutomationProperties.SetAutomationId(view.Number, $"{id}.Row.{row}");
        if (described.ValueKind == JsonValueKind.Null)
        {
            // (On its way: its number, and nothing in its cells yet.)
            view.Number.Text = (row + 1).ToString("N0", CultureInfo.InvariantCulture);
            view.Spoken = "";
            view.Extra = 0; view.MapColumn = -1; view.MapHeight = 0; view.RowId = -1;
            view.MapHost.Visibility = view.Grip.Visibility = Visibility.Collapsed;
            Size(view, width, RowHeight);
            view.Cells.Children.Add(view.FocusRing);
            return;
        }
        view.Number.Text = described.Text("n");
        view.Extra = described.Number("extra");
        view.RowId = described.Part("id")?.GetInt64() ?? row;
        var map = described.Part("map");
        view.MapColumn = map?.Number("column") ?? -1;
        view.MapHeight = map?.Part("height")?.GetDouble() ?? 0;
        var linesHeight = view.Extra * LineHeight;
        var spoken = new List<string>();
        var cells = described.Part("cells")!.Value;
        var index = 0;
        foreach (var cell in cells.EnumerateArray())
        {
            var column = c0 + index++;
            if (column >= widths.Length) break;
            var x = gutter + lefts[column];
            var room = widths[column] - 24;
            if (cell.ValueKind == JsonValueKind.Null)
            {
                var none = new TextBlock { Text = "NULL", FontStyle = Windows.UI.Text.FontStyle.Italic, FontSize = 13, Foreground = palette.Tertiary, Width = Math.Max(0, room), TextAlignment = right[column] ? TextAlignment.Right : TextAlignment.Left, IsHitTestVisible = false };
                AutomationProperties.SetAutomationId(none, $"{id}.Cell.{row}.{column}");
                // (Where a geometry's or a nested value's text begins in the rows that have a mark before it.)
                Place(view, none, x + 12 + (geometry[column] || nested[column] ? 16 : 0), 0, RowHeight);
                spoken.Add("NULL");
                view.Branches.Add((column, 0, false, false));
                continue;
            }
            if (cell.ValueKind == JsonValueKind.String)
            {
                var text = new TextBlock { Text = cell.GetString(), Width = Math.Max(0, room - (nested[column] ? 16 : 0)), TextTrimming = TextTrimming.CharacterEllipsis, TextWrapping = TextWrapping.NoWrap, Foreground = palette.Primary,
                                           TextAlignment = right[column] ? TextAlignment.Right : TextAlignment.Left, IsHitTestVisible = false };
                AutomationProperties.SetAutomationId(text, $"{id}.Cell.{row}.{column}");
                Place(view, text, x + 12 + (nested[column] ? 16 : 0), 0, RowHeight);
                spoken.Add(cell.GetString() ?? "");
                view.Branches.Add((column, 0, false, false));
                continue;
            }
            var folds = cell.Flag("x");
            var open = cell.Flag("o");
            if (folds)
            {
                var mark = Chevron(open, palette.Secondary);
                AutomationProperties.SetAutomationId(mark, $"{id}.Fold.{row}.{column}");
                AutomationProperties.SetName(mark, open ? "Fold in" : "Fold out");
                Place(view, mark, x + 10, 0, RowHeight);
            }
            if (cell.Part("g") is JsonElement shape)
            {
                // A geometry: its sketch, and beside it what it is.
                if (shape.Part("sketch") is JsonElement sketch) Place(view, Sketch(sketch), x + 28, 0, RowHeight);
                var label = new TextBlock { Text = shape.Text("label"), Width = Math.Max(0, room - 64), TextTrimming = TextTrimming.CharacterEllipsis, Foreground = palette.Primary, IsHitTestVisible = false };
                AutomationProperties.SetAutomationId(label, $"{id}.Cell.{row}.{column}");
                AutomationProperties.SetName(label, shape.Text("spoken"));
                Place(view, label, x + 28 + 40 + 8, 0, RowHeight);
                spoken.Add(shape.Text("label"));
                view.Branches.Add((column, 0, true, false));
                continue;
            }
            if (cell.Flag("wait"))
            {
                // (Its bytes are being read: a bar where the sketch will be.)
                var bar = new Rectangle { Width = 28, Height = 6, RadiusX = 3, RadiusY = 3, Fill = palette.Band };
                Canvas.SetLeft(bar, x + 28); Canvas.SetTop(bar, 11);
                view.Cells.Children.Add(bar);
                spoken.Add("");
                view.Branches.Add((column, 0, true, false));
                continue;
            }
            // A nested value: its summary on the row's line; folded out, what it holds on lines under it.
            TextBlock first;
            if (open) first = new TextBlock { Text = cell.Text("head"), Foreground = palette.Tertiary, Width = Math.Max(0, room - 16), TextTrimming = TextTrimming.CharacterEllipsis, IsHitTestVisible = false };
            else if (cell.Part("runs") is JsonElement runs) first = Runs(runs, room - 16);
            else first = new TextBlock { Text = cell.Text("t"), Foreground = palette.Primary, Width = Math.Max(0, room - 16), TextTrimming = TextTrimming.CharacterEllipsis, IsHitTestVisible = false };
            AutomationProperties.SetAutomationId(first, $"{id}.Cell.{row}.{column}");
            AutomationProperties.SetName(first, cell.Text("t"));
            Place(view, first, x + 28, 0, RowHeight);
            spoken.Add(cell.Text("t"));
            view.Branches.Add((column, 0, folds, true));
            if (open && cell.Part("lines") is JsonElement under)
            {
                var number = 0;
                foreach (var line in under.EnumerateArray())
                {
                    number++;
                    var indent = x + 28 + line.Number("d") * 14;
                    var top = RowHeight + (number - 1) * LineHeight;
                    var branch = line.Flag("c") || line.Flag("m");
                    if (line.Flag("c")) Place(view, Chevron(line.Flag("e"), palette.Secondary), indent, top, LineHeight);
                    var text = Runs(line.Part("runs")!.Value, x + widths[column] - 12 - indent - 16);
                    AutomationProperties.SetAutomationId(text, $"{id}.Line.{row}.{column}.{number - 1}");
                    Place(view, text, indent + 16, top, LineHeight);
                    view.Branches.Add((column, number, branch, true));
                }
            }
        }
        view.Spoken = string.Join(" | ", spoken);
        view.Cells.Children.Add(view.FocusRing);
        Size(view, width, RowHeight + linesHeight + view.MapHeight);

        // The map of the row's geometry, under its cells, from the row numbers to the right edge.
        if (view.MapColumn >= 0)
        {
            Canvas.SetLeft(view.MapHost, gutter);
            Canvas.SetTop(view.MapHost, RowHeight + linesHeight);
            view.MapHost.Width = Math.Max(0, width - gutter);
            view.MapHost.Height = view.MapHeight;
            view.MapHost.Background = palette.Ground;
            view.MapHost.BorderBrush = palette.Line;
            view.MapHost.BorderThickness = new Thickness(0, 1, 0, 1);
            view.MapHost.Visibility = Visibility.Visible;
            view.MapHost.Child = MapFor(view, row);
            Canvas.SetLeft(view.Grip, gutter);
            Canvas.SetTop(view.Grip, RowHeight + linesHeight + view.MapHeight - 5);
            view.Grip.Width = Math.Max(0, width - gutter);
            view.Grip.Visibility = Visibility.Visible;
            AutomationProperties.SetAutomationId(view.MapHost, $"{id}.Map.{row}");
            AutomationProperties.SetAutomationId(view.Grip, $"{id}.MapGrip.{row}");
            AutomationProperties.SetName(view.Grip, "Height of the map");
        }
        else
        {
            view.MapHost.Child = null;
            view.MapHost.Visibility = view.Grip.Visibility = Visibility.Collapsed;
            // (A map that was shut is given back by the core: opened again, it is another one.)
            if (mapIds.Remove(view.RowId, out var shut)) { maps.Remove(view.RowId); mapNotes.Remove(shut); }
        }
    }

    private void Size(GridRowView view, double width, double height)
    {
        view.RowHeight = height;
        view.Width = width;
        view.Height = height;
        view.Band.Width = width;
        view.Band.Height = height;
        view.GutterBack.Width = gutter;
        // (The tint of a selected row's number ends where the row's own lines end: beside a map under the row it
        // would read as one tinted block with the map's sea.)
        view.GutterBack.Height = Math.Max(0, height - view.MapHeight);
    }

    /// <summary>The map under a row: the panel the core has for it, or what there is to say while there is none.</summary>
    private FrameworkElement MapFor(GridRowView view, int row)
    {
        var rowId = view.RowId;
        if (!mapIds.TryGetValue(rowId, out var mapId) || !mapId.EndsWith(".c" + view.MapColumn, StringComparison.Ordinal))
        {
            var answer = Core.Call("gridMap", ("target", target), ("row", row));
            mapId = answer.Text("id");
            if (mapId.Length == 0) return Note("NULL", row);
            mapIds[rowId] = mapId;
            maps.Remove(rowId);
            if (answer.Text("note") is { Length: > 0 } reading) mapNotes[mapId] = reading;
        }
        if (mapNotes.TryGetValue(mapId, out var note)) return Note(note, row);
        if (!maps.TryGetValue(rowId, out var panel))
        {
            var made = new MapPanel(mapId, $"{id}.MapPanel.{row}", inline: true) { TrailingInset = BarSize + 6 };
            var column = view.MapColumn;
            made.OpenInWindow += () => Core.Call("gridMapWindow", ("target", target), ("row", row), ("column", column));
            // (Escape in the map gives the keyboard back to the grid, at the map's cell.)
            made.EscapePressed += () => Focus(FocusState.Keyboard);
            panel = made;
            maps[rowId] = panel;
        }
        // (A panel that was under this row before it left the screen is the same one again.)
        if (panel.Parent is Border before && !ReferenceEquals(before, view.MapHost)) before.Child = null;
        return panel;
    }

    private TextBlock Note(string text, int row)
    {
        var note = new TextBlock { Text = text, Foreground = palette.Secondary, HorizontalAlignment = HorizontalAlignment.Center, VerticalAlignment = VerticalAlignment.Center };
        AutomationProperties.SetAutomationId(note, $"{id}.MapNote.{row}");
        return note;
    }

    /// <summary>The selection, on the rows in sight: a tint over the selected cells, a frame around the one that has the focus.</summary>
    private void ShowSelection()
    {
        var focused = FocusState != FocusState.Unfocused;
        foreach (var view in shown.Values)
        {
            if (selection is not var (ar, ac, fr, fc, child) || view.Row < Math.Min(ar, fr) || view.Row > Math.Max(ar, fr))
            {
                view.Selected.Visibility = view.FocusRing.Visibility = Visibility.Collapsed;
                view.GutterBack.Background = null;
                continue;
            }
            int low = Math.Min(ac, fc), high = Math.Max(ac, fc);
            if (high >= widths.Length) continue;
            view.Selected.Fill = palette.Selection;
            view.Selected.Width = lefts[high + 1] - lefts[low];
            view.Selected.Height = view.RowHeight - view.MapHeight;
            Canvas.SetLeft(view.Selected, gutter + lefts[low]);
            view.Selected.Visibility = Visibility.Visible;
            view.GutterBack.Background = palette.GutterSelection;
            if (view.Row == fr)
            {
                var top = child >= 0 ? RowHeight + child * LineHeight : 0;
                view.FocusRing.Width = widths[fc];
                view.FocusRing.Height = child >= 0 ? LineHeight : RowHeight;
                Canvas.SetLeft(view.FocusRing, gutter + lefts[fc]);
                Canvas.SetTop(view.FocusRing, top);
                view.FocusRing.Opacity = focused ? 1 : 0.5;
                view.FocusRing.Visibility = Visibility.Visible;
            }
            else view.FocusRing.Visibility = Visibility.Collapsed;
        }
    }

    // MARK: the pointer

    /// <summary>The row, the column (-1: the row's number, -2: none) and the line under the pointer.</summary>
    private (GridRowView? view, int column, int line, double x, bool onMap) Hit(Point point)
    {
        foreach (var view in shown.Values)
        {
            var top = Canvas.GetTop(view);
            if (point.Y < top || point.Y >= top + view.RowHeight) continue;
            var within = point.Y - top;
            var linesEnd = RowHeight + view.Extra * LineHeight;
            if (view.MapColumn >= 0 && within >= linesEnd && point.X >= gutter) return (view, -2, 0, 0, true);
            if (point.X < gutter) return (view, -1, 0, 0, false);
            var x = point.X - gutter + left;
            var column = -2;
            for (var i = c0; i < c1; i++) if (x >= lefts[i] && x < lefts[i + 1]) { column = i; break; }
            var line = within < RowHeight ? 0 : Math.Min(view.Extra, (int)((within - RowHeight) / LineHeight) + 1);
            return (view, column, line, column >= 0 ? x - lefts[column] : 0, false);
        }
        return (null, -2, 0, 0, false);
    }

    private void OnPressed(object sender, PointerRoutedEventArgs args)
    {
        var point = args.GetCurrentPoint(body);
        Focus(FocusState.Pointer);
        var (view, column, line, x, map) = Hit(point.Position);
        // The lower edge of a map: dragged, it makes the map higher.
        if (view == null && shown.Values.FirstOrDefault(v => v.MapColumn >= 0 && Math.Abs(Canvas.GetTop(v) + v.RowHeight - point.Position.Y) < 6) is GridRowView edged) view = edged;
        if (view != null && view.MapColumn >= 0 && Math.Abs(Canvas.GetTop(view) + view.RowHeight - point.Position.Y) < 6 && point.Properties.IsLeftButtonPressed)
        {
            mapSizing = (view.Row, point.Position.Y, view.MapHeight);
            body.CapturePointer(args.Pointer);
            args.Handled = true;
            return;
        }
        if (map) return;
        if (!point.Properties.IsLeftButtonPressed) return;
        clickedBranch = null;
        movedSinceDown = false;
        downAt = point.Position;
        var keys = args.KeyModifiers;
        var shift = keys.HasFlag(VirtualKeyModifiers.Shift);
        if (view == null || column == -2) { Apply(Core.Call("gridPointer", ("target", target), ("kind", "clear"))); return; }
        // (A line under the cell that belongs to another, lower cell of the row: the cell itself.)
        var lineOfCell = line > 0 && view.Branches.Any(b => b.Column == column && b.Line == line) ? line : 0;
        var arguments = new List<(string, object?)> { ("target", target), ("kind", "down"), ("row", view.Row), ("column", column), ("shift", shift) };
        if (lineOfCell > 0) arguments.Add(("child", lineOfCell - 1));
        Apply(Core.Call("gridPointer", arguments.ToArray()));
        dragging = true;
        body.CapturePointer(args.Pointer);
        if (column >= 0 && !shift && !keys.HasFlag(VirtualKeyModifiers.Control))
        {
            var branch = view.Branches.FirstOrDefault(b => b.Column == column && b.Line == lineOfCell);
            // (A nested value folds by its line; a geometry by its mark and its sketch, its label selects as text does.)
            if (branch.Folds && (branch.WholeLine || x < 28 + 40 + 6)) clickedBranch = (view.Row, column, lineOfCell, keys.HasFlag(VirtualKeyModifiers.Menu));
        }
        args.Handled = true;
    }

    private void OnMoved(object sender, PointerRoutedEventArgs args)
    {
        var point = args.GetCurrentPoint(body).Position;
        if (mapSizing is var (row, start, was))
        {
            Core.Call("gridMapHeight", ("target", target), ("row", row), ("height", was + point.Y - start));
            Refresh();
            return;
        }
        if (!dragging) return;
        // (A hand is not still while it clicks: a few points are no drag.)
        if (!movedSinceDown && Math.Abs(point.X - downAt.X) < 4 && Math.Abs(point.Y - downAt.Y) < 4) return;
        movedSinceDown = true;
        clickedBranch = null;
        var inside = new Point(Math.Min(Math.Max(point.X, 1), ViewWidth - 1), Math.Min(Math.Max(point.Y, 1), ViewHeight - 1));
        var (view, column, _, _, _) = Hit(inside);
        if (view == null) return;
        Apply(Core.Call("gridPointer", ("target", target), ("kind", "drag"), ("row", view.Row), ("column", column == -2 ? widths.Length : column)));
        // (Past an edge, the grid follows the pointer.)
        if (point.Y > ViewHeight) ScrollBy(RowHeight); else if (point.Y < 0) ScrollBy(-RowHeight);
        if (point.X > ViewWidth) { left += 24; Lay(); } else if (point.X < gutter && left > 0) { left -= 24; Lay(); }
    }

    private void OnReleased(object sender, PointerRoutedEventArgs args)
    {
        body.ReleasePointerCapture(args.Pointer);
        if (mapSizing != null) { mapSizing = null; return; }
        dragging = false;
        if (clickedBranch is not var (row, column, line, all) || movedSinceDown) { clickedBranch = null; return; }
        clickedBranch = null;
        var (view, hitColumn, hitLine, _, _) = Hit(args.GetCurrentPoint(body).Position);
        if (view == null || view.Row != row || hitColumn != column) return;
        Toggle(row, column, line > 0 ? line - 1 : -1, all);
    }

    private void Toggle(int row, int column, int child, bool all)
    {
        var arguments = new List<(string, object?)> { ("target", target), ("row", row), ("column", column), ("all", all) };
        if (child >= 0) arguments.Add(("child", child));
        Core.Call("gridToggle", arguments.ToArray());
        Refresh();
    }

    private void OnDoubleTapped(object sender, DoubleTappedRoutedEventArgs args)
    {
        var (view, column, line, x, map) = Hit(args.GetPosition(body));
        if (view == null || column < 0 || map) return;
        // (A value that folds out does so with the click; any other is shown whole.)
        var branch = view.Branches.FirstOrDefault(b => b.Column == column && b.Line == 0);
        if (nested[column] || (branch.Folds && x < 28 + 40 + 6)) return;
        Inspect();
    }

    private void OnWheel(object sender, PointerRoutedEventArgs args)
    {
        var point = args.GetCurrentPoint(this);
        var delta = point.Properties.MouseWheelDelta;
        // (With Ctrl held the wheel is a map's, if the pointer is over one.)
        if (args.KeyModifiers.HasFlag(VirtualKeyModifiers.Control)) return;
        if (point.Properties.IsHorizontalMouseWheel || args.KeyModifiers.HasFlag(VirtualKeyModifiers.Shift))
        {
            if (horizontal.Visibility != Visibility.Visible) return;
            left -= delta / 120.0 * 80 * (point.Properties.IsHorizontalMouseWheel ? -1 : 1);
            Lay();
            args.Handled = true;
            return;
        }
        // (A grid that has nothing to scroll leaves the wheel to what it stands in: an answer, a summary.)
        var atTop = topRow == 0 && topOffset <= 0;
        var atEnd = vertical.Visibility != Visibility.Visible || vertical.Value >= vertical.Maximum - 0.001;
        if ((delta > 0 && atTop) || (delta < 0 && atEnd)) return;
        ScrollBy(-delta / 120.0 * 3 * RowHeight);
        args.Handled = true;
    }

    // MARK: the keyboard

    private void Apply(JsonElement state)
    {
        if (state.ValueKind != JsonValueKind.Object || state.Part("columns") == null) return;
        Take(state);
        Lay();
    }

    /// <summary>Brings the cell that has the focus (or the line of it that has) into sight.</summary>
    private void Reveal()
    {
        if (selection is not var (_, _, fr, fc, child)) return;
        var within = child >= 0 ? RowHeight + child * LineHeight : 0;
        var span = child >= 0 ? LineHeight : RowHeight;
        if (fr < topRow || (fr == topRow && within < topOffset)) { topRow = fr; topOffset = within; Lay(); }
        else
        {
            if (!shown.TryGetValue(fr, out var view)) { topRow = Math.Max(0, fr - PageRows + 1); topOffset = 0; Lay(); shown.TryGetValue(fr, out view); }
            if (view != null)
            {
                var bottom = Canvas.GetTop(view) + within + span;
                if (bottom > ViewHeight) ScrollBy(bottom - ViewHeight);
            }
        }
        if (fc < widths.Length)
        {
            var room = Math.Max(0, ViewWidth - gutter);
            if (lefts[fc] < left) { left = lefts[fc]; Lay(); }
            else if (lefts[fc + 1] > left + room) { left = Math.Min(lefts[fc], lefts[fc + 1] - room); Lay(); }
        }
    }

    private void OnKey(object sender, KeyRoutedEventArgs args)
    {
        if (key == "") return;
        bool Down(VirtualKey k) => InputKeyboardSource.GetKeyStateForCurrentThread(k).HasFlag(Windows.UI.Core.CoreVirtualKeyStates.Down);
        bool control = Down(VirtualKey.Control), shift = Down(VirtualKey.Shift), alt = Down(VirtualKey.Menu);
        if (control && args.Key == VirtualKey.C) { Copy(shift ? "header" : "tsv"); args.Handled = true; return; }
        // (Alt with Left, Right or Home is the Query menu's, here as in the editor: the result before this one, the
        // one after it, the latest. Every level of a nested value folds with Alt and a click.)
        if (alt && args.Key is VirtualKey.Left or VirtualKey.Right or VirtualKey.Home) return;
        var name = args.Key switch
        {
            VirtualKey.Left => "Left", VirtualKey.Right => "Right", VirtualKey.Up => "Up", VirtualKey.Down => "Down",
            VirtualKey.PageUp => "PageUp", VirtualKey.PageDown => "PageDown", VirtualKey.Home => "Home", VirtualKey.End => "End",
            VirtualKey.Space => "Space", VirtualKey.Enter => "Enter", VirtualKey.Escape => "Escape", VirtualKey.A when control => "A",
            _ => "",
        };
        if (name.Length == 0) return;
        var answer = Core.Call("gridKey", ("target", target), ("key", name), ("shift", shift), ("ctrl", control), ("alt", alt), ("pageRows", PageRows), ("first", topRow));
        var outcome = answer.Text("outcome");
        if (outcome == "none") return;
        if (outcome == "escape") { Escaped?.Invoke(); return; }       // (the window's: an earlier result goes back to the latest)
        args.Handled = true;
        Apply(answer);
        if (outcome == "inspect") { Inspect(); return; }
        // (All of it selected: the grid stays where it is.)
        if (name != "A") Reveal();
    }

    // MARK: the menu, copying, a value whole

    private void OnContext(UIElement sender, ContextRequestedEventArgs args)
    {
        if (key == "") return;
        Point at;
        if (args.TryGetPosition(body, out var point))
        {
            at = point;
            var (view, column, _, _, map) = Hit(point);
            if (map) return;
            if (view != null && column >= 0) Apply(Core.Call("gridPointer", ("target", target), ("kind", "context"), ("row", view.Row), ("column", column)));
        }
        else at = FocusPoint();
        var menu = new MenuFlyout();
        void Item(string title, string command, string format, bool enabled = true, string? keys = null, string? glyph = null)
        {
            var item = new MenuFlyoutItem { Text = title, IsEnabled = enabled && selection != null };
            if (keys != null) item.KeyboardAcceleratorTextOverride = keys;
            if (glyph != null) item.Icon = new FontIcon { Glyph = glyph };
            AutomationProperties.SetAutomationId(item, $"{id}.Menu.{command}");
            item.Click += (_, _) => { if (command == "inspect") Inspect(); else if (command == "map") Core.Call("gridShowOnMap", ("target", target)); else Copy(format); };
            menu.Items.Add(item);
        }
        // (The Mac's menu, word for word.)
        Item("Copy", "copy", "tsv", true, "Ctrl+C", "\uE8C8");
        Item("Copy with Column Names", "copyHeader", "header", true, "Ctrl+Shift+C");
        Item("Copy as CSV", "copyCsv", "csv");
        Item("Copy as Markdown", "copyMarkdown", "markdown");
        Item("Copy as SQL INSERT", "copyInsert", "sqlInsert");
        Item("Copy as IN (…) List", "copyInList", "inList", oneColumn);
        menu.Items.Add(new MenuFlyoutSeparator());
        Item("Inspect Value", "inspect", "", true, "Space");
        if (hasGeometry) Item("Show on Map", "map", "", onMap, null, "\uE707");
        menu.ShowAt(body, new FlyoutShowOptions { Position = at });
        args.Handled = true;
    }

    /// <summary>Where the focused cell is, for what opens at it.</summary>
    private Point FocusPoint()
    {
        if (selection is var (_, _, fr, fc, child) && shown.TryGetValue(fr, out var view) && fc < widths.Length)
            return new Point(Math.Max(gutter, gutter + lefts[fc] - left + 12), Canvas.GetTop(view) + (child >= 0 ? RowHeight + (child + 1) * LineHeight : RowHeight));
        return new Point(gutter + 12, RowHeight);
    }

    private void Copy(string format)
    {
        if (selection == null) return;
        Core.Call("gridCopy", ("target", target), ("format", format));
    }

    public void Inspect()
    {
        if (selection == null) return;
        Reveal();
        inspector?.Close();
        inspector = new CellInspector(target, id);
        inspector.ShowAt(body, FocusPoint());
    }

    /// <summary>The whole selection, for the window's menu (Edit > Select All).</summary>
    public void SelectAll() => Apply(Core.Call("gridSelectAll", ("target", target)));

    /// <summary>A column, selected and in sight (a card of the Column Explorer).</summary>
    public void RevealColumn(int column)
    {
        Apply(Core.Call("gridSelectColumn", ("target", target), ("column", column)));
        if (column < widths.Length) { var room = Math.Max(0, ViewWidth - gutter); if (lefts[column] < left || lefts[column + 1] > left + room) { left = lefts[column]; Lay(); } }
    }

    public int? SelectedColumn => selection is var (_, ac, _, fc, _) && ac == fc ? fc : null;
}
