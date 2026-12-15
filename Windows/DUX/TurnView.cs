// One turn of a conversation: the question, the query log (one line that opens: the statements that ran, each in
// a code box, the rows the model read of them), then the answer: prose with the results where the model put them,
// each result in the window's own grid with its statement one click away and its chart behind a switch, proposals
// with "Run This", the questions to go on with, the sources, and what went wrong when something did.
using System;
using System.Collections.Generic;
using System.IO;
using System.Linq;
using System.Text.Json;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Automation;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Controls.Primitives;
using Microsoft.UI.Xaml.Documents;
using Microsoft.UI.Xaml.Media;
using Microsoft.UI.Xaml.Media.Imaging;

namespace Dux;

internal sealed class TurnView : StackPanel
{
    private readonly AskPane pane;
    private readonly string id;
    private readonly Dictionary<string, DataView> data = new();
    private string shown = "";

    public IEnumerable<DataView> Data => data.Values;

    /// <summary>Which turn of the conversation this is, from 1: it ends the names its parts have for screen readers and checks.</summary>
    public int Ordinal { get; set; } = 1;

    public TurnView(AskPane pane, string id)
    {
        this.pane = pane;
        this.id = id;
        Spacing = 8;
        Margin = new Thickness(0, 6, 0, 18);
    }

    /// <summary>What is shown was made for other colours: the next description is shown anew.</summary>
    public void Forget()
    {
        shown = "";
        foreach (var view in data.Values) view.Forget();
    }

    public void Update(JsonElement turn)
    {
        var raw = turn.GetRawText();
        if (raw == shown) return;
        shown = raw;
        // (The results keep their views, with their grids and charts; everything else is light and made anew.)
        foreach (var view in data.Values) if (view.Parent is Panel parent) parent.Children.Remove(view);
        Children.Clear();

        // The question, and the pencil that puts it back into the field.
        var head = new Grid { ColumnSpacing = 8 };
        head.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
        head.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
        var question = turn.Text("question");
        var title = new TextBlock { Text = question, FontSize = 16, FontWeight = Ui.SemiBold, TextWrapping = TextWrapping.Wrap, IsTextSelectionEnabled = true };
        AutomationProperties.SetAutomationId(title, "Ask.Question." + Ordinal);
        AutomationProperties.SetHeadingLevel(title, Microsoft.UI.Xaml.Automation.Peers.AutomationHeadingLevel.Level2);
        head.Children.Add(title);
        if (turn.Flag("editable"))
        {
            var edit = Ui.Quiet(Ui.Icon("\uE70F", 12, Ui.Secondary), "Ask.Edit." + Ordinal, "Edit and ask again", () => pane.Edit(id, question));
            ToolTipService.SetToolTip(edit, "Edit this question and ask again");
            edit.VerticalAlignment = VerticalAlignment.Top;
            Grid.SetColumn(edit, 1);
            head.Children.Add(edit);
        }
        Children.Add(head);

        // The query log.
        if (turn.Part("trace") is JsonElement trace)
        {
            var expanded = trace.Flag("expanded");
            var line = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 6 };
            line.Children.Add(Ui.Icon(expanded ? "\uE70D" : "\uE76C", 10, Ui.Secondary));
            line.Children.Add(Ui.Caption(trace.Text("title")));
            var button = Ui.Quiet(line, "Ask.Log." + Ordinal, trace.Text("title"), () => Core.Call("askLog", ("turn", id), ("expanded", !expanded)));
            AutomationProperties.SetHelpText(button, expanded ? "Hide the query log" : "Show the query log");
            button.Margin = new Thickness(-4, -2, 0, 0);
            Children.Add(button);
        }
        if (turn.Text("pending") is { Length: > 0 } pending) Children.Add(Ui.CodeBox(pending, sql: true));
        var steps = turn.Part("steps")!.Value;
        if (steps.GetArrayLength() > 0 || turn.Part("attempts") != null)
        {
            var list = new StackPanel { Spacing = 6, Margin = new Thickness(18, 0, 0, 4) };
            var number = 0;
            foreach (var step in steps.EnumerateArray()) list.Children.Add(Step(step, ++number));
            if (turn.Part("attempts") is JsonElement attempts)
            {
                var shownNow = attempts.Flag("shown");
                var line = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 6 };
                line.Children.Add(Ui.Icon(shownNow ? "\uE70D" : "\uE76C", 8, Ui.Tertiary));
                line.Children.Add(Ui.Caption(attempts.Text("title"), Ui.Tertiary));
                list.Children.Add(Ui.Quiet(line, "Ask.Attempts." + Ordinal, attempts.Text("title"), () => Core.Call("askAttempts", ("turn", id), ("shown", !shownNow))));
            }
            Children.Add(list);
        }

        // The answer.
        var places = new List<string>();
        var proposals = 0;
        foreach (var block in turn.Part("blocks")!.Value.EnumerateArray())
        {
            switch (block.Text("kind"))
            {
                case "prose":
                    foreach (var piece in block.Part("blocks")!.Value.EnumerateArray()) Children.Add(Prose(piece));
                    break;
                case "data":
                    var place = block.Text("place");
                    places.Add(place);
                    if (!data.TryGetValue(place, out var view)) { view = new DataView(pane, id, place); data[place] = view; }
                    view.Update(block);
                    Children.Add(view);
                    break;
                case "proposal":
                    Children.Add(Proposal(block, ++proposals));
                    break;
            }
        }
        foreach (var gone in data.Keys.Where(k => !places.Contains(k)).ToList()) data.Remove(gone);

        // The sources an answer cites.
        var sources = turn.Part("sources")!.Value;
        if (sources.GetArrayLength() > 0)
        {
            Children.Add(Ui.Caption("Sources"));
            foreach (var source in sources.EnumerateArray())
            {
                var line = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 6 };
                line.Children.Add(Ui.Icon("\uE82D", 12, Ui.Secondary));
                line.Children.Add(Ui.Caption(source.Text("title")));
                Children.Add(line);
            }
        }

        // Questions to go on with: a click asks one.
        var offered = turn.Part("suggestions")!.Value;
        if (offered.GetArrayLength() > 0)
        {
            var lines = new StackPanel { Spacing = 2, Margin = new Thickness(-4, 2, 0, 0) };
            var number = 0;
            foreach (var suggestion in offered.EnumerateArray())
            {
                var text = suggestion.GetString() ?? "";
                lines.Children.Add(AskPane.Suggestion(text, "Ask.Suggestion." + ++number, () => { Core.Call("ask", ("text", text)); pane.FocusInput(); }));
            }
            Children.Add(lines);
        }

        // What went wrong, said where it happened.
        if (turn.Part("failure") is JsonElement failure)
        {
            var line = new Grid { ColumnSpacing = 8 };
            line.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
            line.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
            var mark = Ui.Icon("\uE7BA", 14, Ui.Brush("SystemFillColorCautionBrush"));
            mark.VerticalAlignment = VerticalAlignment.Top;
            mark.Margin = new Thickness(0, 3, 0, 0);
            line.Children.Add(mark);
            var words = new TextBlock { Text = failure.Text("text"), TextWrapping = TextWrapping.Wrap, IsTextSelectionEnabled = true };
            AutomationProperties.SetAutomationId(words, "Ask.Failure." + Ordinal);
            Grid.SetColumn(words, 1);
            line.Children.Add(words);
            Children.Add(line);
            if (failure.Text("sql") is { Length: > 0 } sql)
            {
                Children.Add(new TextBlock { Text = failure.Text("said"), Foreground = Ui.Secondary, TextWrapping = TextWrapping.Wrap });
                Children.Add(Ui.CodeBox(sql, sql: true));
                var open = Ui.Small("Open in SQL Editor", "\uE70F", "Ask.Failure.Open." + Ordinal, () => Core.Call("askOpenInEditor", ("sql", sql)));
                open.HorizontalAlignment = HorizontalAlignment.Left;
                Children.Add(open);
            }
        }
        if (turn.Text("note") is { Length: > 0 } note)
        {
            var said = Ui.Caption(note);
            AutomationProperties.SetAutomationId(said, "Ask.Note." + Ordinal);
            Children.Add(said);
        }
    }

    private static string Glyph(string kind) => kind switch
    {
        "error" => "\uE783", "tables" or "describe" => "\uF0E2", "sample" => "\uE8FD", "profile" => "\uE9D2", "query" => "\uE768", "repair" => "\uE90F",
        "propose" => "\uE70F", "search" => "\uE721", "read" => "\uE82D", "thought" => "\uE8BD", _ => "\uEA3A",
    };

    private UIElement Step(JsonElement step, int number)
    {
        var kind = step.Text("kind");
        var row = new Grid { ColumnSpacing = 8 };
        row.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(16) });
        row.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
        FrameworkElement mark = step.Flag("running") ? new ProgressRing { Width = 12, Height = 12, IsActive = true }
                                                     : Ui.Icon(Glyph(kind), 12, kind == "error" ? Ui.Brush("SystemFillColorCriticalBrush") : Ui.Secondary);
        mark.VerticalAlignment = VerticalAlignment.Top;
        mark.Margin = new Thickness(0, 3, 0, 0);
        row.Children.Add(mark);
        var lines = new StackPanel { Spacing = 4 };
        var head = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 8 };
        var title = Ui.Caption(step.Text("title"), kind == "thought" ? Ui.Tertiary : Ui.Secondary);
        AutomationProperties.SetAutomationId(title, "Ask.Step." + Ordinal + "." + number);
        head.Children.Add(title);
        var rows = step.Text("rows");
        var stepId = step.Text("id");
        if (rows.Length > 0)
        {
            var open = step.Flag("rowsOpen");
            var line = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 4 };
            line.Children.Add(Ui.Icon(open ? "\uE70D" : "\uE76C", 8, Ui.Tertiary));
            line.Children.Add(Ui.Caption(open ? "Hide rows" : "Rows", Ui.Tertiary));
            head.Children.Add(Ui.Quiet(line, "Ask.Step.Rows." + Ordinal + "." + number, open ? "Hide rows" : "Rows", () => Core.Call("askRows", ("turn", id), ("step", stepId), ("open", !open))));
        }
        lines.Children.Add(head);
        // Long statements wrap; a very long one is cut after a dozen lines (the whole of it is with the answer's result, or in the editor).
        if (step.Text("sql") is { Length: > 0 } sql) lines.Children.Add(Ui.CodeBox(sql, 12, 12, "Ask.Step.Sql." + Ordinal + "." + number, sql: true));
        if (step.Text("error") is { Length: > 0 } error)
            lines.Children.Add(new TextBlock { Text = error, Style = Ui.Style("CaptionTextBlockStyle"), Foreground = Ui.Brush("SystemFillColorCriticalBrush"), TextWrapping = TextWrapping.Wrap, MaxLines = 4, TextTrimming = TextTrimming.CharacterEllipsis, IsTextSelectionEnabled = true });
        if (rows.Length > 0 && step.Flag("rowsOpen"))
            lines.Children.Add(new TextBlock { Text = rows, FontFamily = Ui.Mono, FontSize = 11, Foreground = Ui.Secondary, TextWrapping = TextWrapping.Wrap, MaxLines = 24, IsTextSelectionEnabled = true });
        Grid.SetColumn(lines, 1);
        row.Children.Add(lines);
        return row;
    }

    // MARK: prose

    private static void Fill(InlineCollection inlines, JsonElement runs)
    {
        foreach (var run in runs.EnumerateArray())
        {
            var text = run.Text("s");
            switch (run.Text("k"))
            {
                case "bold": inlines.Add(new Run { Text = text, FontWeight = Ui.SemiBold }); break;
                case "italic": inlines.Add(new Run { Text = text, FontStyle = Windows.UI.Text.FontStyle.Italic }); break;
                case "code": inlines.Add(new Run { Text = text, FontFamily = Ui.Mono, FontSize = 13 }); break;
                case "cite": inlines.Add(new Run { Text = " [" + text + "]", Foreground = Ui.Brush("AccentTextFillColorPrimaryBrush"), FontSize = 12 }); break;
                default: inlines.Add(new Run { Text = text }); break;
            }
        }
    }

    private static TextBlock Words(JsonElement runs)
    {
        var block = new TextBlock { TextWrapping = TextWrapping.Wrap, IsTextSelectionEnabled = true, LineHeight = 20 };
        Fill(block.Inlines, runs);
        return block;
    }

    private static UIElement Prose(JsonElement piece)
    {
        switch (piece.Text("kind"))
        {
            case "h":
                var heading = Words(piece.Part("runs")!.Value);
                heading.FontWeight = Ui.SemiBold;
                heading.FontSize = piece.Number("level") <= 1 ? 18 : 16;
                heading.Margin = new Thickness(0, 4, 0, 0);
                return heading;
            case "list":
                var list = new StackPanel { Spacing = 4 };
                var ordered = piece.Flag("ordered");
                var number = piece.Number("start");
                foreach (var item in piece.Part("items")!.Value.EnumerateArray())
                {
                    var row = new Grid { ColumnSpacing = 6 };
                    row.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(ordered ? 26 : 16) });
                    row.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
                    row.Children.Add(new TextBlock { Text = ordered ? number++ + "." : "•", HorizontalAlignment = HorizontalAlignment.Right, LineHeight = 20, Foreground = Ui.Secondary });
                    var words = Words(item);
                    Grid.SetColumn(words, 1);
                    row.Children.Add(words);
                    list.Children.Add(row);
                }
                return list;
            case "code":
                return Ui.CodeBox(piece.Text("text"), sql: piece.Flag("sql"));
            case "table":
                return Table(piece);
            default:
                return Words(piece.Part("runs")!.Value);
        }
    }

    /// <summary>A table the model typed: its own text, not a result of DuckDB's.</summary>
    private static UIElement Table(JsonElement table)
    {
        var grid = new Grid { ColumnSpacing = 18, RowSpacing = 5 };
        var numeric = table.Part("numeric")?.EnumerateArray().Select(n => n.ValueKind == JsonValueKind.True).ToList() ?? new List<bool>();
        var lines = new List<(List<string> Cells, bool Head)>();
        if (table.Part("header") is JsonElement header) lines.Add((header.EnumerateArray().Select(c => c.GetString() ?? "").ToList(), true));
        foreach (var row in table.Part("rows")!.Value.EnumerateArray()) lines.Add((row.EnumerateArray().Select(c => c.GetString() ?? "").ToList(), false));
        var columns = lines.Count == 0 ? 0 : lines.Max(l => l.Cells.Count);
        for (var c = 0; c < columns; c++) grid.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
        for (var r = 0; r < lines.Count; r++)
        {
            grid.RowDefinitions.Add(new RowDefinition { Height = GridLength.Auto });
            for (var c = 0; c < lines[r].Cells.Count; c++)
            {
                var cell = new TextBlock { Text = lines[r].Cells[c], IsTextSelectionEnabled = true, TextWrapping = TextWrapping.Wrap, MaxWidth = 320,
                                           HorizontalAlignment = c < numeric.Count && numeric[c] ? HorizontalAlignment.Right : HorizontalAlignment.Left };
                if (lines[r].Head) cell.FontWeight = Ui.SemiBold;
                Grid.SetRow(cell, r);
                Grid.SetColumn(cell, c);
                grid.Children.Add(cell);
            }
        }
        return new Border { Child = grid, Padding = new Thickness(12, 8, 12, 9), CornerRadius = new CornerRadius(6), BorderThickness = new Thickness(1), BorderBrush = Ui.Brush("CardStrokeColorDefaultBrush"),
                            Background = Ui.Brush("CardBackgroundFillColorDefaultBrush"), HorizontalAlignment = HorizontalAlignment.Left };
    }

    // MARK: a statement that is proposed, not run

    private UIElement Proposal(JsonElement proposal, int number)
    {
        var id = proposal.Text("id");
        var panel = new StackPanel { Spacing = 8 };
        if (proposal.Text("reason") is { Length: > 0 } reason) panel.Children.Add(new TextBlock { Text = reason, TextWrapping = TextWrapping.Wrap, IsTextSelectionEnabled = true });
        panel.Children.Add(Ui.CodeBox(proposal.Text("sql"), 13, 0, "Ask.Proposal.Sql." + Ordinal + "." + number, sql: true));
        var row = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 8 };
        if (proposal.Text("run") is { Length: > 0 } run)
        {
            var button = new Button { Content = run, Style = Ui.Style("AccentButtonStyle") };
            Ui.Name(button, "Ask.Proposal.Run." + Ordinal + "." + number, run);
            button.Click += (_, _) => Core.Call("askRunProposal", ("id", id));
            row.Children.Add(button);
        }
        if (proposal.Text("dismiss") is { Length: > 0 } dismiss)
        {
            var button = new Button { Content = dismiss };
            Ui.Name(button, "Ask.Proposal.Dismiss." + Ordinal + "." + number, dismiss);
            button.Click += (_, _) => Core.Call("askDismissProposal", ("id", id));
            row.Children.Add(button);
        }
        if (proposal.Text("state") == "running") row.Children.Add(new ProgressRing { Width = 16, Height = 16, IsActive = true });
        var status = Ui.Caption(proposal.Text("status"), proposal.Text("state") == "failed" ? Ui.Brush("SystemFillColorCriticalBrush") : Ui.Secondary);
        AutomationProperties.SetAutomationId(status, "Ask.Proposal.Status." + Ordinal + "." + number);
        row.Children.Add(status);
        panel.Children.Add(row);
        return new Border
        {
            Child = panel, Padding = new Thickness(14, 12, 14, 12), CornerRadius = new CornerRadius(8), BorderThickness = new Thickness(1),
            BorderBrush = Ui.Brush("CardStrokeColorDefaultBrush"), Background = Ui.Brush("CardBackgroundFillColorDefaultBrush"),
        };
    }
}

/// <summary>A result in an answer: its statement (folded or not), its chart when the switch is on, its rows, and the line of its switches.</summary>
internal sealed class DataView : StackPanel
{
    private const double ChartHeight = 300;
    private readonly AskPane pane;
    private readonly string turn, place;
    private ResultGrid? grid;
    private readonly Border card = new() { CornerRadius = new CornerRadius(8), BorderThickness = new Thickness(1), Visibility = Visibility.Collapsed };
    private readonly Grid chartBox = new() { Height = ChartHeight };
    private readonly Border chartCard = new() { CornerRadius = new CornerRadius(8), BorderThickness = new Thickness(1), Padding = new Thickness(16), Visibility = Visibility.Collapsed };
    private readonly Image chart = new() { Stretch = Stretch.Fill, HorizontalAlignment = HorizontalAlignment.Left, VerticalAlignment = VerticalAlignment.Top };
    private readonly TextBlock chartNote = Ui.Caption("");
    private readonly StackPanel sqlRow = new() { Spacing = 6 };
    private readonly StackPanel tools = new() { Orientation = Orientation.Horizontal, Spacing = 8 };
    private readonly TextBlock value = new() { FontSize = 30, FontWeight = Ui.SemiBold, IsTextSelectionEnabled = true, Visibility = Visibility.Collapsed };
    private string shown = "", chartFor = "", key = "", id = "";
    private bool showsChart;

    public string Target => "ask:" + id;
    public bool HasGrid => grid != null && card.Visibility == Visibility.Visible;
    public bool FocusGrid() => grid != null && grid.Focus(FocusState.Keyboard);

    public DataView(AskPane pane, string turn, string place)
    {
        this.pane = pane;
        this.turn = turn;
        this.place = place;
        Spacing = 6;
        Margin = new Thickness(0, 2, 0, 2);
        chartBox.Children.Add(chart);
        chartBox.Children.Add(chartNote);
        chartBox.SizeChanged += (_, _) => RequestChart();
        chartCard.Child = chartBox;
        foreach (var view in new FrameworkElement[] { value, sqlRow, chartCard, card, tools }) Children.Add(view);
    }

    public void Forget() { shown = ""; chartFor = ""; }

    public void Rows(JsonElement page) => grid?.Rows(page);

    public void Update(JsonElement block)
    {
        var raw = block.GetRawText();
        if (raw == shown) return;
        shown = raw;
        id = block.Text("id");
        var sql = block.Text("sql");
        var result = block.Part("result");
        key = result?.Text("key") ?? "";

        value.Visibility = block.Part("value") != null ? Visibility.Visible : Visibility.Collapsed;
        value.Text = block.Text("value");
        AutomationProperties.SetAutomationId(value, "Ask.Value." + place);

        // The statement first, in sight (it folds away), then what DuckDB returned for it.
        var showsSql = block.Flag("showsSQL");
        sqlRow.Children.Clear();
        var head = new Grid { ColumnSpacing = 8 };
        head.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
        head.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
        head.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
        head.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
        var toggle = Ui.Small("SQL", showsSql ? "\uE70D" : "\uE76C", "Ask.Sql." + place, () => Core.Call("askStatement", ("turn", turn), ("place", place), ("shown", !showsSql)),
                              showsSql ? "Hide the statement" : "Show the statement that gave this result");
        AutomationProperties.SetHelpText(toggle, showsSql ? "expanded" : "collapsed");
        head.Children.Add(toggle);
        var copy = Ui.Small("Copy", "\uE8C8", "Ask.Sql.Copy." + place, () => Ui.Copy(sql), "Copy the statement");
        Grid.SetColumn(copy, 2);
        head.Children.Add(copy);
        var open = Ui.Small("Open in SQL Editor", "\uE70F", "Ask.Sql.Open." + place, () => Core.Call("askOpenInEditor", ("sql", sql)));
        Grid.SetColumn(open, 3);
        head.Children.Add(open);
        sqlRow.Children.Add(head);
        if (showsSql) sqlRow.Children.Add(Ui.CodeBox(sql, 13, 0, "Ask.Sql.Text." + place, sql: true));

        // The rows, in the window's grid: as high as they are, to a limit.
        var showsGrid = block.Flag("grid") && result != null;
        card.Visibility = showsGrid ? Visibility.Visible : Visibility.Collapsed;
        card.BorderBrush = Ui.Brush("CardStrokeColorDefaultBrush");
        card.Background = Ui.Brush("CardBackgroundFillColorDefaultBrush");
        if (showsGrid)
        {
            if (grid == null) { grid = new ResultGrid(Target, "Ask.Grid." + place); card.Child = grid; }
            grid.Show(result);
            var count = result!.Value.Number("rowCount");
            var most = block.Flag("compact") ? 6 : 12;
            // (The header, the rows, and room for the bar that scrolls sideways.)
            grid.Height = 33 + Math.Max(1, Math.Min(count, most)) * 28 + 14;
        }
        else grid?.Show(null);

        // The result as a chart when its switch is on: above its table, or in its place when the chart was asked for.
        showsChart = block.Flag("chart") && result != null;
        chartCard.Visibility = showsChart ? Visibility.Visible : Visibility.Collapsed;
        chartCard.BorderBrush = Ui.Brush("CardStrokeColorDefaultBrush");
        chartCard.Background = Ui.Brush("CardBackgroundFillColorDefaultBrush");
        AutomationProperties.SetAutomationId(chart, "Ask.Chart." + place);
        if (showsChart) RequestChart(); else { chartFor = ""; chart.Source = null; }

        tools.Children.Clear();
        var caption = Ui.Caption(block.Text("caption"));
        AutomationProperties.SetAutomationId(caption, "Ask.Caption." + place);
        tools.Children.Add(caption);
        if (block.Flag("chartOffered"))
        {
            var on = showsChart;
            var button = new ToggleButton { IsChecked = on, Padding = new Thickness(8, 3, 10, 4), MinHeight = 0 };
            Ui.Fill(button, "Chart", "\uE9D2");
            Ui.Name(button, "Ask.ChartToggle." + place, "Chart");
            ToolTipService.SetToolTip(button, on ? "Hide the chart" : "Show the result as a chart");
            var result_id = id;
            button.Click += (_, _) => Core.Call("askChart", ("id", result_id), ("on", !on));
            tools.Children.Add(button);
        }
        if (block.Flag("rerunOffered"))
        {
            var result_id = id;
            tools.Children.Add(Ui.Small("Run Again", "\uE72C", "Ask.Rerun." + place, () => Core.Call("askRerun", ("id", result_id)), "Run the statement again to see its rows"));
        }
    }

    private void RequestChart()
    {
        if (!showsChart || key.Length == 0 || chartBox.ActualWidth < 80) return;
        var wanted = $"{key}|{(int)chartBox.ActualWidth}|{pane.Dark}|{shown.GetHashCode()}";
        if (wanted == chartFor) return;
        chartFor = wanted;
        Core.Call("chart", ("target", Target), ("width", (int)chartBox.ActualWidth), ("height", (int)ChartHeight), ("scale", pane.PixelScale), ("dark", pane.Dark));
    }

    public void ShowChart(JsonElement e)
    {
        if (!showsChart || e.Text("key") != key) return;
        var file = e.Text("file");
        chartNote.Text = e.Text("note");
        if (file.Length == 0) { chart.Source = null; return; }
        if (!File.Exists(file)) return;       // (another view of the same result took the picture)
        var bitmap = new BitmapImage();
        using (var stream = File.OpenRead(file)) bitmap.SetSource(stream.AsRandomAccessStream());
        chart.Source = bitmap;
        // The picture at its own size; smaller, in proportion, where the place for it is smaller than the chart can be.
        double width = e.Part("width")?.GetDouble() ?? 0, height = e.Part("height")?.GetDouble() ?? 0;
        if (width > 0 && height > 0)
        {
            var fit = Math.Min(1, Math.Min(chartBox.ActualWidth / width, ChartHeight / height));
            if (fit > 0) { width *= fit; height *= fit; }
            chart.Width = width; chart.Height = height;
        }
        AutomationProperties.SetName(chart, e.Text("summary"));
    }
}
