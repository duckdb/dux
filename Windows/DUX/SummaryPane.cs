// The summary of a table or view (a click on it in the sidebar): its name and what it is, its columns with how
// many of their values are missing and how many differ, its first rows in the window's grid, and its definition.
// It stands in the place of the editor and the result while its tab is in front. What it shows is the core's
// description of the summary (Workbench's SummaryOutline over TableSummaryModel, in the words of the Mac's view).
using System;
using System.Linq;
using System.Text.Json;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Automation;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Media;

namespace Dux;

internal sealed class SummaryPane : UserControl
{
    public event Action? EditorFocusRequested;

    private readonly ScrollViewer scroll = new() { VerticalScrollBarVisibility = ScrollBarVisibility.Auto, HorizontalScrollBarVisibility = ScrollBarVisibility.Disabled };
    private readonly StackPanel panel = new() { Spacing = 10, Margin = new Thickness(24, 18, 24, 24) };
    private readonly ResultGrid grid = new("summary", "Summary.Grid");
    private readonly Border card = new() { CornerRadius = new CornerRadius(8), BorderThickness = new Thickness(1) };
    private FrameworkElement? rowsHead, definitionHead;
    private string shown = "", path = "";
    private bool definitionOpen;

    public SummaryPane()
    {
        scroll.Content = panel;
        Content = scroll;
        card.Child = grid;
        AutomationProperties.SetAutomationId(this, "Summary");
        AutomationProperties.SetName(this, "Table summary");
    }

    public void Forget() => shown = "";

    /// <summary>"Preview Data", "Show Definition": that part comes into view.</summary>
    public void Reveal(string part)
    {
        if (part == "definition" && !definitionOpen) { definitionOpen = true; shown = ""; }
        DispatcherQueue.TryEnqueue(() =>
        {
            var target = part == "definition" ? definitionHead : rowsHead;
            if (target == null) return;
            scroll.UpdateLayout();
            var top = target.TransformToVisual(panel).TransformPoint(new Windows.Foundation.Point(0, 0)).Y;
            scroll.ChangeView(null, Math.Max(0, top - 8), null, false);
        });
    }

    private void Act(JsonElement answer)
    {
        if (answer.Text("copy") is { Length: > 0 } copy) Ui.Copy(copy);
        if (answer.Text("focus") == "editor") EditorFocusRequested?.Invoke();
    }

    private static TextBlock Section(string title) => new() { Text = title, Style = Ui.Style("BodyStrongTextBlockStyle"), Margin = new Thickness(0, 10, 0, 0) };

    private const double SpreadWidth = 110, SpreadHeight = 16;

    /// <summary>How a column's values are spread, at the end of its line: the histogram of a number or a date, or the
    /// most frequent values as shares of one bar (Workbench's ColumnSpread says which, and what it says in words).</summary>
    private static FrameworkElement Spread(JsonElement column, int line)
    {
        var cell = new Grid { Width = SpreadWidth, Height = SpreadHeight, VerticalAlignment = VerticalAlignment.Center, Background = new SolidColorBrush(Microsoft.UI.Colors.Transparent) };
        var accent = Ui.Brush("AccentFillColorDefaultBrush");
        var drawn = new Canvas();
        if (column.Part("bars") is JsonElement bars && bars.GetArrayLength() > 0)
        {
            var step = SpreadWidth / bars.GetArrayLength();
            var n = 0;
            foreach (var bar in bars.EnumerateArray())
            {
                var share = bar.GetDouble();
                if (share > 0)
                {
                    var height = Math.Max(1.5, SpreadHeight * share);
                    var mark = new Microsoft.UI.Xaml.Shapes.Rectangle { Width = Math.Max(1, step - 1), Height = height, Fill = accent, Opacity = 0.8 };
                    Canvas.SetLeft(mark, n * step);
                    Canvas.SetTop(mark, SpreadHeight - height);
                    drawn.Children.Add(mark);
                }
                n++;
            }
        }
        else if (column.Part("shares") is JsonElement shares && shares.GetArrayLength() > 0)
        {
            const double thick = 8;
            var top = (SpreadHeight - thick) / 2;
            var track = new Microsoft.UI.Xaml.Shapes.Rectangle { Width = SpreadWidth, Height = thick, RadiusX = 2, RadiusY = 2, Fill = Ui.Brush("ControlStrongFillColorDisabledBrush") };
            Canvas.SetTop(track, top);
            drawn.Children.Add(track);
            double x = 0;
            var place = 0;
            foreach (var share in shares.EnumerateArray())
            {
                var width = SpreadWidth * share.GetDouble();
                var mark = new Microsoft.UI.Xaml.Shapes.Rectangle { Width = Math.Max(0, width - 1), Height = thick, Fill = accent, Opacity = Math.Max(0.25, 0.85 - 0.15 * place) };
                Canvas.SetLeft(mark, x);
                Canvas.SetTop(mark, top);
                drawn.Children.Add(mark);
                x += width;
                place++;
            }
        }
        cell.Children.Add(drawn);
        // (What the drawing says, for a screen reader: a text without letters over it carries the words.)
        var spoken = new TextBlock { Text = " ", HorizontalAlignment = HorizontalAlignment.Stretch, VerticalAlignment = VerticalAlignment.Stretch };
        AutomationProperties.SetAutomationId(spoken, "Summary.Distribution." + line);
        AutomationProperties.SetName(spoken, column.Text("spread"));
        cell.Children.Add(spoken);
        if (column.Text("spread") is { Length: > 0 } says) ToolTipService.SetToolTip(cell, says);
        return cell;
    }

    public void Show(JsonElement summary)
    {
        var raw = summary.GetRawText() + definitionOpen;
        if (raw == shown) return;
        var newPath = summary.Part("path")?.GetRawText() ?? "";
        if (newPath != path) { path = newPath; definitionOpen = summary.Flag("definitionOpen"); raw = summary.GetRawText() + definitionOpen; scroll.ChangeView(null, 0, null, true); }
        shown = raw;
        if (card.Parent is Panel parent) parent.Children.Remove(card);
        panel.Children.Clear();

        // What it is.
        var head = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 10 };
        head.Children.Add(Ui.Icon(summary.Text("kind") == "view" ? "\uE890" : "\uF0E2", 18));
        var title = new TextBlock { Text = summary.Text("title"), FontSize = 20, FontWeight = Ui.SemiBold, IsTextSelectionEnabled = true };
        AutomationProperties.SetAutomationId(title, "Summary.Title");
        AutomationProperties.SetHeadingLevel(title, Microsoft.UI.Xaml.Automation.Peers.AutomationHeadingLevel.Level1);
        head.Children.Add(title);
        panel.Children.Add(head);
        var facts = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 8 };
        var said = new TextBlock { Text = summary.Text("facts"), Foreground = Ui.Secondary };
        AutomationProperties.SetAutomationId(said, "Summary.Facts");
        facts.Children.Add(said);
        if (summary.Flag("counting")) { var ring = new ProgressRing { Width = 14, Height = 14, IsActive = true }; AutomationProperties.SetName(ring, "Counting the rows"); facts.Children.Add(ring); }
        panel.Children.Add(facts);
        if (summary.Text("comment") is { Length: > 0 } comment) panel.Children.Add(new TextBlock { Text = comment, TextWrapping = TextWrapping.Wrap, MaxLines = 4, Foreground = Ui.Secondary });

        var buttons = new Grid { ColumnSpacing = 8, Margin = new Thickness(0, 4, 0, 0) };
        buttons.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
        buttons.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
        var left = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 8 };
        left.Children.Add(Ui.Small("Query", "\uE768", "Summary.Query", () => Act(Core.Call("summaryQuery")), "A new query tab on it (Enter in the sidebar)"));
        left.Children.Add(Ui.Small("Copy Name", "\uE8C8", "Summary.CopyName", () => Act(Core.Call("summaryCopyName")), "Its name as a statement writes it"));
        left.Children.Add(Ui.Small("Copy SELECT", "\uE8C8", "Summary.CopySelect", () => Act(Core.Call("summaryCopySelect")), "A SELECT that names every column"));
        left.Children.Add(Ui.Small("Summarize", "\uE9D2", "Summary.Summarize", () => Core.Call("summarySummarize"), "Runs SUMMARIZE in a query tab"));
        buttons.Children.Add(left);
        var keep = Ui.Small("Keep", "\uE718", "Summary.Keep", () => Act(Core.Call("summaryKeep")), "Keep as a query tab");
        Grid.SetColumn(keep, 1);
        buttons.Children.Add(keep);
        panel.Children.Add(buttons);

        // The columns: from the catalog at once, their profile as it arrives.
        var columnsHead = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 10 };
        columnsHead.Children.Add(Section("Columns"));
        var basis = Ui.Caption(summary.Text("basis"));
        basis.VerticalAlignment = VerticalAlignment.Bottom;
        basis.Margin = new Thickness(0, 0, 0, 2);
        AutomationProperties.SetAutomationId(basis, "Summary.Basis");
        columnsHead.Children.Add(basis);
        panel.Children.Add(columnsHead);
        var captions = summary.Part("captions")!.Value.EnumerateArray().Select(c => c.GetString() ?? "").ToList();
        var table = new Grid { ColumnSpacing = 20, RowSpacing = 6 };
        foreach (var caption in captions) table.ColumnDefinitions.Add(new ColumnDefinition { Width = caption is "Comment" or "Values" ? new GridLength(1, GridUnitType.Star) : caption == "Distribution" ? new GridLength(SpreadWidth) : GridLength.Auto });
        table.RowDefinitions.Add(new RowDefinition { Height = GridLength.Auto });
        for (var c = 0; c < captions.Count; c++)
        {
            var label = Ui.Caption(captions[c]);
            if (captions[c] is "NULLs" or "Distinct") label.HorizontalAlignment = HorizontalAlignment.Right;
            Grid.SetColumn(label, c);
            table.Children.Add(label);
        }
        var line = 0;
        foreach (var column in summary.Part("columns")!.Value.EnumerateArray())
        {
            table.RowDefinitions.Add(new RowDefinition { Height = GridLength.Auto });
            line++;
            for (var c = 0; c < captions.Count; c++)
            {
                FrameworkElement cell;
                switch (captions[c])
                {
                    case "Distribution": cell = Spread(column, line); break;
                    case "Name": cell = new TextBlock { Text = column.Text("name"), IsTextSelectionEnabled = true }; AutomationProperties.SetAutomationId(cell, "Summary.Column." + line); break;
                    case "Type": cell = new TextBlock { Text = column.Text("type"), FontFamily = Ui.Mono, FontSize = 12, Foreground = Ui.Secondary, VerticalAlignment = VerticalAlignment.Center }; ToolTipService.SetToolTip(cell, column.Text("fullType")); break;
                    case "Comment": cell = new TextBlock { Text = column.Text("comment"), Foreground = Ui.Secondary, TextTrimming = TextTrimming.CharacterEllipsis }; break;
                    case "NULLs": cell = new TextBlock { Text = column.Text("nulls"), HorizontalAlignment = HorizontalAlignment.Right, Foreground = column.Text("nulls") == "none" ? Ui.Tertiary : Ui.Brush("TextFillColorPrimaryBrush") }; break;
                    case "Distinct": cell = new TextBlock { Text = column.Text("distinct"), HorizontalAlignment = HorizontalAlignment.Right }; break;
                    default: cell = new TextBlock { Text = column.Text("values"), Foreground = Ui.Secondary, TextTrimming = TextTrimming.CharacterEllipsis }; break;
                }
                Grid.SetRow(cell, line);
                Grid.SetColumn(cell, c);
                table.Children.Add(cell);
            }
        }
        panel.Children.Add(new Border { Child = table, Padding = new Thickness(14, 10, 14, 12), CornerRadius = new CornerRadius(8), BorderThickness = new Thickness(1),
                                        BorderBrush = Ui.Brush("CardStrokeColorDefaultBrush"), Background = Ui.Brush("CardBackgroundFillColorDefaultBrush") });

        // The first rows.
        var rowsTitle = Section(summary.Text("rowsTitle"));
        AutomationProperties.SetAutomationId(rowsTitle, "Summary.RowsTitle");
        rowsHead = rowsTitle;
        panel.Children.Add(rowsTitle);
        var result = summary.Part("result");
        grid.Show(result);
        if (result is JsonElement rows)
        {
            card.BorderBrush = Ui.Brush("CardStrokeColorDefaultBrush");
            card.Background = Ui.Brush("CardBackgroundFillColorDefaultBrush");
            grid.Fit(rows.Number("rowCount"), 12);
            panel.Children.Add(card);
        }
        else if (summary.Text("rowsMessage") is { Length: > 0 } message)
        {
            var words = new TextBlock { Text = message, Foreground = Ui.Secondary, TextWrapping = TextWrapping.Wrap };
            AutomationProperties.SetAutomationId(words, "Summary.RowsMessage");
            panel.Children.Add(words);
            if (summary.Text("runAnyway") is { Length: > 0 } run)
            {
                var button = Ui.Small(run, "\uE768", "Summary.Run", () => Core.Call("summaryRun"), "Reads its first rows and a profile of some thousand rows now");
                button.HorizontalAlignment = HorizontalAlignment.Left;
                panel.Children.Add(button);
            }
        }

        // The definition: open for a view, one click away for a table.
        if (summary.Text("definition") is { Length: > 0 } definition)
        {
            var row = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 8, Margin = new Thickness(0, 10, 0, 0) };
            var open = definitionOpen;
            var toggle = Ui.Small("Definition", open ? "\uE70D" : "\uE76C", "Summary.Definition", () => { definitionOpen = !open; shown = ""; Show(summary); }, open ? "Hide the definition" : "Show the definition");
            row.Children.Add(toggle);
            if (open) row.Children.Add(Ui.Small("Copy", "\uE8C8", "Summary.Definition.Copy", () => Ui.Copy(definition)));
            definitionHead = row;
            panel.Children.Add(row);
            if (open) panel.Children.Add(Ui.CodeBox(definition, 13, 0, "Summary.Definition.Text"));
        }
        else definitionHead = null;
    }
}
