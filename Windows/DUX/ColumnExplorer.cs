// The Column Explorer: a panel beside the result with one card for each of its columns: the name and the type,
// how many values are NULL, how many are distinct, the mean and the range, a histogram for numbers and dates or
// the most frequent values for text. A click on a card (Enter or Space with the keyboard) selects its column in
// the grid. What the panel and a card say, every number as text and how long every bar is, comes from the core
// (Sources/DuxCore/ExplorerCore.swift, in the words of Workbench's ExplorerOutline, which the Mac's view draws
// too); here it is drawn. The cards are the rows of a list, so a result with hundreds of columns makes only
// the cards in sight.
using System;
using System.Collections.Generic;
using System.Linq;
using System.Text;
using System.Text.Json;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Automation;
using Microsoft.UI.Xaml.Automation.Peers;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Controls.Primitives;
using Microsoft.UI.Xaml.Markup;
using Microsoft.UI.Xaml.Media;
using Microsoft.UI.Xaml.Shapes;
using Windows.Foundation;

namespace Dux;

internal sealed class ColumnExplorer : UserControl
{
    /// <summary>A card was chosen: its column is to be selected in the grid and brought into sight.</summary>
    public event Action<int>? Chosen;

    private const string Xmlns = "xmlns='http://schemas.microsoft.com/winfx/2006/xaml/presentation' xmlns:x='http://schemas.microsoft.com/winfx/2006/xaml'";
    private const int ValueRows = 6;
    private const double HistogramHeight = 42, CardMargin = 8, CardPadding = 10;

    private readonly string id;
    /// <summary>The result of an answer this explorer is about ("ask:r3"); null for the one beside the editor's result.</summary>
    private readonly string? target;
    /// <summary>The core says that the result of this explorer is gone (its rows are no longer kept).</summary>
    public event Action? Gone;
    private readonly TextBlock title, basis, notice;
    private readonly ProgressRing ring;
    private readonly Button retry;
    private readonly ListView list;
    private List<JsonElement> cards = new();
    private int? highlighted;
    private int shownRevision = -1;
    private bool reporting;
    private (int First, int Count) reported = (-1, 0);

    public ColumnExplorer(string id, string? target = null)
    {
        this.id = id;
        this.target = target;
        IsTabStop = false;
        AutomationProperties.SetAutomationId(this, id);
        // (The brushes follow the theme: they are named in markup, not looked up once.)
        var root = (Grid)XamlReader.Load($"<Grid {Xmlns} BorderBrush='{{ThemeResource DividerStrokeColorDefaultBrush}}' BorderThickness='1,0,0,0'>" +
            "<Grid.RowDefinitions><RowDefinition Height='Auto'/><RowDefinition Height='*'/></Grid.RowDefinitions>" +
            "<Grid Margin='14,8,12,6' ColumnSpacing='6'><Grid.ColumnDefinitions><ColumnDefinition Width='Auto'/><ColumnDefinition Width='Auto'/><ColumnDefinition Width='Auto'/><ColumnDefinition Width='*'/></Grid.ColumnDefinitions>" +
            "<TextBlock x:Name='Title' FontSize='12' FontWeight='SemiBold' Foreground='{ThemeResource TextFillColorSecondaryBrush}' VerticalAlignment='Center'/>" +
            "<ProgressRing x:Name='Ring' Grid.Column='1' Width='14' Height='14' MinWidth='14' MinHeight='14' IsActive='False' VerticalAlignment='Center'/>" +
            "<Button x:Name='Retry' Grid.Column='2' Padding='8,1,8,2' MinHeight='0' FontSize='12' Visibility='Collapsed' VerticalAlignment='Center'/>" +
            "<TextBlock x:Name='Basis' Grid.Column='3' FontSize='12' Foreground='{ThemeResource TextFillColorTertiaryBrush}' TextTrimming='CharacterEllipsis' HorizontalAlignment='Right' VerticalAlignment='Center'/>" +
            "</Grid>" +
            "<ListView x:Name='List' Grid.Row='1' SelectionMode='None' IsItemClickEnabled='True' Padding='0,0,0,6'>" +
            "<ListView.Resources>" +
            "<SolidColorBrush x:Key='ListViewItemBackgroundPointerOver' Color='Transparent'/><SolidColorBrush x:Key='ListViewItemBackgroundPressed' Color='Transparent'/>" +
            "</ListView.Resources>" +
            "<ListView.ItemContainerStyle><Style TargetType='ListViewItem'><Setter Property='Padding' Value='0'/><Setter Property='Margin' Value='0'/><Setter Property='MinHeight' Value='0'/>" +
            "<Setter Property='HorizontalContentAlignment' Value='Stretch'/><Setter Property='VerticalContentAlignment' Value='Stretch'/></Style></ListView.ItemContainerStyle>" +
            "</ListView>" +
            "<TextBlock x:Name='Notice' Grid.Row='1' Margin='20,0,20,0' FontSize='13' TextWrapping='Wrap' TextAlignment='Center' VerticalAlignment='Center' HorizontalAlignment='Center' " +
            "Foreground='{ThemeResource TextFillColorSecondaryBrush}' Visibility='Collapsed'/>" +
            "</Grid>");
        title = (TextBlock)root.FindName("Title");
        ring = (ProgressRing)root.FindName("Ring");
        retry = (Button)root.FindName("Retry");
        basis = (TextBlock)root.FindName("Basis");
        list = (ListView)root.FindName("List");
        notice = (TextBlock)root.FindName("Notice");
        AutomationProperties.SetAutomationId(title, id + ".Title");
        AutomationProperties.SetAutomationId(basis, id + ".Basis");
        AutomationProperties.SetAutomationId(notice, id + ".Notice");
        AutomationProperties.SetAutomationId(retry, id + ".Retry");
        AutomationProperties.SetAutomationId(list, id + ".List");
        AutomationProperties.SetAutomationId(ring, id + ".Reading");
        list.ItemTemplate = (DataTemplate)XamlReader.Load(CardTemplate());
        list.ContainerContentChanging += (_, args) =>
        {
            if (args.InRecycleQueue) return;
            Fill(args.ItemContainer, args.ItemIndex);
            ReportSoon();
        };
        list.ItemClick += (_, e) => { if (e.ClickedItem is int index) Chosen?.Invoke(index); };
        list.SizeChanged += (_, _) => ReportSoon();
        retry.Click += (_, _) => { Ask("explorerRetry"); Refresh(); };
        Content = root;
    }

    protected override AutomationPeer OnCreateAutomationPeer() => new ColumnExplorerPeer(this);
    internal string Spoken { get; private set; } = "Column Explorer";

    /// <summary>The inside of a card is this wide: the panel without the card's margins, its line and its padding.</summary>
    private double Inner => Math.Max(40, (double.IsNaN(Width) ? ActualWidth : Width) - 1 - 2 * CardMargin - 2 - 2 * CardPadding);

    /// <summary>One card, with every part it can have; a card shows the parts it has something for.</summary>
    private static string CardTemplate()
    {
        const string quiet = "Background='{ThemeResource TextFillColorPrimaryBrush}' Opacity='0.1'";
        const string small = "FontSize='12' TextTrimming='CharacterEllipsis'";
        var xaml = new StringBuilder();
        xaml.Append($"<DataTemplate {Xmlns}><Grid Margin='8,4,8,4'>");
        xaml.Append("<Border CornerRadius='8' Background='{ThemeResource CardBackgroundFillColorDefaultBrush}' BorderBrush='{ThemeResource CardStrokeColorDefaultBrush}' BorderThickness='1'/>");
        xaml.Append("<Border x:Name='Mark' CornerRadius='8' BorderBrush='{ThemeResource AccentFillColorDefaultBrush}' BorderThickness='1.5' Visibility='Collapsed'/>");
        xaml.Append("<StackPanel Margin='11,9,11,10'>");
        // The name, and the type as a badge at the right.
        xaml.Append("<Grid ColumnSpacing='8'><Grid.ColumnDefinitions><ColumnDefinition Width='*'/><ColumnDefinition Width='Auto'/></Grid.ColumnDefinitions>");
        xaml.Append("<TextBlock x:Name='Name' FontSize='13' FontWeight='SemiBold' TextTrimming='CharacterEllipsis' VerticalAlignment='Center'/>");
        xaml.Append("<Grid Grid.Column='1' MaxWidth='124' VerticalAlignment='Center'>");
        xaml.Append($"<Border CornerRadius='4' {quiet}/>");
        xaml.Append("<TextBlock x:Name='Badge' Margin='5,1,5,2' FontFamily='Cascadia Mono, Consolas' FontSize='10' Foreground='{ThemeResource TextFillColorSecondaryBrush}' TextTrimming='CharacterEllipsis'/>");
        xaml.Append("</Grid></Grid>");
        // The share of NULLs: a thin bar, filled for the values that are there.
        xaml.Append("<Grid Height='4' Margin='0,7,0,0'>");
        xaml.Append($"<Border CornerRadius='2' {quiet}/>");
        xaml.Append("<Border x:Name='Present' CornerRadius='2' HorizontalAlignment='Left' Background='{ThemeResource AccentFillColorDefaultBrush}' Opacity='0.75'/>");
        xaml.Append("</Grid>");
        // Not computed yet: a placeholder line.
        xaml.Append($"<Border x:Name='Waiting' Height='7' CornerRadius='3.5' Margin='0,8,0,3' HorizontalAlignment='Left' {quiet}/>");
        xaml.Append("<Grid x:Name='Counts' Margin='0,4,0,0' ColumnSpacing='8'><Grid.ColumnDefinitions><ColumnDefinition Width='*'/><ColumnDefinition Width='Auto'/></Grid.ColumnDefinitions>");
        xaml.Append($"<TextBlock x:Name='Nulls' {small} Foreground='{{ThemeResource TextFillColorSecondaryBrush}}'/>");
        xaml.Append($"<TextBlock x:Name='NoNulls' {small} Foreground='{{ThemeResource TextFillColorTertiaryBrush}}'/>");
        xaml.Append($"<TextBlock x:Name='Distinct' Grid.Column='1' {small} Foreground='{{ThemeResource TextFillColorSecondaryBrush}}'/>");
        xaml.Append("</Grid>");
        xaml.Append("<Grid x:Name='Numbers' Margin='0,1,0,0' ColumnSpacing='8'><Grid.ColumnDefinitions><ColumnDefinition Width='Auto'/><ColumnDefinition Width='*'/></Grid.ColumnDefinitions>");
        xaml.Append($"<TextBlock x:Name='Mean' {small} Foreground='{{ThemeResource TextFillColorSecondaryBrush}}'/>");
        xaml.Append($"<TextBlock x:Name='Range' Grid.Column='1' {small} Foreground='{{ThemeResource TextFillColorSecondaryBrush}}'/>");
        xaml.Append("</Grid>");
        // The histogram: its bars, the line they stand on, and what stands under its two ends.
        xaml.Append("<StackPanel x:Name='Histogram' Margin='0,6,0,0'>");
        xaml.Append($"<Canvas Height='{HistogramHeight}'><Path x:Name='Bars' Fill='{{ThemeResource AccentFillColorDefaultBrush}}' Opacity='0.8'/></Canvas>");
        xaml.Append("<Border Height='1' Background='{ThemeResource DividerStrokeColorDefaultBrush}'/>");
        xaml.Append("<Grid Margin='0,2,0,0' ColumnSpacing='8'><Grid.ColumnDefinitions><ColumnDefinition Width='*'/><ColumnDefinition Width='*'/></Grid.ColumnDefinitions>");
        xaml.Append($"<TextBlock x:Name='Low' {small} Foreground='{{ThemeResource TextFillColorTertiaryBrush}}'/>");
        xaml.Append($"<TextBlock x:Name='High' Grid.Column='1' {small} HorizontalAlignment='Right' Foreground='{{ThemeResource TextFillColorTertiaryBrush}}'/>");
        xaml.Append("</Grid></StackPanel>");
        // The most frequent values: each with a bar as long as its share of the longest, and how often it occurs.
        xaml.Append("<StackPanel x:Name='Values' Margin='0,6,0,0' Spacing='3'>");
        for (var row = 0; row < ValueRows; row++)
        {
            xaml.Append($"<Grid x:Name='Value{row}' Height='19'><Grid.ColumnDefinitions><ColumnDefinition Width='*'/><ColumnDefinition Width='Auto'/></Grid.ColumnDefinitions>");
            xaml.Append($"<Border x:Name='Muted{row}' Grid.ColumnSpan='2' CornerRadius='3' HorizontalAlignment='Left' {quiet}/>");
            xaml.Append($"<Border x:Name='Share{row}' Grid.ColumnSpan='2' CornerRadius='3' HorizontalAlignment='Left' Background='{{ThemeResource AccentFillColorDefaultBrush}}' Opacity='0.2'/>");
            xaml.Append($"<TextBlock x:Name='Label{row}' Margin='6,0,8,1' {small} VerticalAlignment='Center'/>");
            xaml.Append($"<TextBlock x:Name='Quiet{row}' Margin='6,0,8,1' {small} VerticalAlignment='Center' Foreground='{{ThemeResource TextFillColorSecondaryBrush}}'/>");
            xaml.Append($"<TextBlock x:Name='Count{row}' Grid.Column='1' Margin='0,0,5,1' {small} VerticalAlignment='Center' Foreground='{{ThemeResource TextFillColorSecondaryBrush}}'/>");
            xaml.Append("</Grid>");
        }
        xaml.Append("</StackPanel></StackPanel></Grid></DataTemplate>");
        return xaml.ToString();
    }

    // MARK: what the core says

    /// <summary>A command about this explorer: the editor's, or the one of the answer's result it was opened on.</summary>
    private JsonElement Ask(string command, params (string Key, object? Value)[] values) =>
        target == null ? Core.Call(command, values) : Core.Call(command, values.Append(("target", (object?)target)).ToArray());

    /// <summary>The panel and its cards as the core has them now.</summary>
    public void Refresh() => Show(Ask("explorer"));

    /// <summary>The panel and its cards as the core said them.</summary>
    public void Show(JsonElement state)
    {
        if (state.Flag("gone")) { Gone?.Invoke(); return; }
        shownRevision = state.Number("revision");
        Spoken = state.Text("name");
        title.Text = state.Text("title");
        AutomationProperties.SetName(list, state.Text("listName"));
        basis.Text = state.Text("basis");
        ToolTipService.SetToolTip(basis, state.Text("basisTip") is { Length: > 0 } tip ? tip : null);
        ring.IsActive = state.Flag("loading");
        ring.Visibility = ring.IsActive ? Visibility.Visible : Visibility.Collapsed;
        AutomationProperties.SetName(ring, state.Text("reading"));
        retry.Content = state.Text("retry");
        AutomationProperties.SetName(retry, state.Text("retry"));
        retry.Visibility = state.Flag("canRetry") ? Visibility.Visible : Visibility.Collapsed;
        notice.Text = state.Text("notice");
        notice.Visibility = notice.Text.Length > 0 ? Visibility.Visible : Visibility.Collapsed;
        list.Visibility = state.Flag("showsCards") ? Visibility.Visible : Visibility.Collapsed;

        var old = cards;
        cards = state.Part("cards")?.EnumerateArray().ToList() ?? new List<JsonElement>();
        var sameColumns = old.Count == cards.Count && Enumerable.Range(0, cards.Count).All(i => old[i].Text("name") == cards[i].Text("name") && old[i].Text("type") == cards[i].Text("type"));
        if (!sameColumns)
        {
            // Other columns: other cards, from the top.
            highlighted = null;
            reported = (-1, 0);
            list.ItemsSource = Enumerable.Range(0, cards.Count).Select(i => (object)i).ToList();
        }
        else if (list.ItemsPanelRoot is ItemsStackPanel panel && cards.Count > 0)
        {
            // The same columns with more numbers: the cards that are made say them; where the list stands stays.
            for (var i = Math.Max(0, panel.FirstCacheIndex); i <= panel.LastCacheIndex && i < cards.Count; i++)
            {
                if (list.ContainerFromIndex(i) is ListViewItem container) Fill(container, i);
            }
        }
        ReportSoon();
    }

    /// <summary>Whether the core has said something since the cards were last asked for.</summary>
    public bool IsBehind(int revision) => revision != shownRevision;

    /// <summary>The grid's selection is one column: its card is marked and brought into sight. Null: none is.</summary>
    public void Highlight(int? column)
    {
        if (column == highlighted) return;
        var before = highlighted;
        highlighted = column;
        foreach (var index in new[] { before, column })
        {
            if (index is int i && i < cards.Count && list.ContainerFromIndex(i) is ListViewItem container) Fill(container, i);
        }
        if (column is int shown && shown < cards.Count) list.ScrollIntoView(shown);
    }

    // MARK: a card

    private void Fill(SelectorItem container, int index)
    {
        if (index < 0 || index >= cards.Count || container.ContentTemplateRoot is not FrameworkElement root) return;
        var card = cards[index];
        var marked = highlighted == index;
        var signature = (marked ? "1" : "0") + Inner + card.GetRawText();
        if (root.Tag as string == signature && AutomationProperties.GetAutomationId(container) == $"{id}.Card.{index}") return;
        root.Tag = signature;
        T Part<T>(string name) where T : class => (T)root.FindName(name);
        void Show(string name, bool shown) => Part<FrameworkElement>(name).Visibility = shown ? Visibility.Visible : Visibility.Collapsed;
        TextBlock Say(string name, string text, string? part = null)
        {
            var block = Part<TextBlock>(name);
            block.Text = text;
            AutomationProperties.SetAutomationId(block, $"{id}.Card.{index}.{part ?? name}");
            return block;
        }

        var prefix = $"{id}.Card.{index}";
        AutomationProperties.SetAutomationId(container, prefix);
        AutomationProperties.SetName(container, card.Text("spoken"));
        Show("Mark", marked);
        Say("Name", card.Text("name"));
        ToolTipService.SetToolTip(Say("Badge", card.Text("badge"), "Type"), card.Text("type"));

        var inner = Inner;
        var waiting = card.Flag("waiting");
        var present = Part<Border>("Present");
        var share = waiting ? 0 : card.Part("present")?.GetDouble() ?? 0;
        present.Width = share > 0 ? Math.Max(4, inner * share) : 0;
        present.Visibility = share > 0 ? Visibility.Visible : Visibility.Collapsed;
        Part<Border>("Waiting").Width = inner * 0.6;
        Show("Waiting", waiting);
        Show("Counts", !waiting);
        var mean = card.Text("mean");
        var range = card.Text("range");
        Show("Numbers", !waiting && (mean.Length > 0 || range.Length > 0));
        var bars = waiting ? null : card.Part("bars");
        var values = waiting ? null : card.Part("values");
        Show("Histogram", bars != null);
        Show("Values", values != null);
        if (waiting) return;

        // (A column without NULLs says so quietly. The two colours are two texts: a brush given in code would stay the theme's of that moment.)
        var some = card.Flag("hasNulls");
        Say(some ? "Nulls" : "NoNulls", card.Text("nulls"), "Nulls");
        Show("Nulls", some);
        Show("NoNulls", !some);
        Say("Distinct", card.Text("distinct"));
        Say("Mean", mean);
        Show("Mean", mean.Length > 0);
        // (Beside the mean the range stands at the right; alone it begins the line.)
        var spread = Say("Range", range);
        spread.HorizontalAlignment = mean.Length > 0 ? HorizontalAlignment.Right : HorizontalAlignment.Left;
        Grid.SetColumn(spread, mean.Length > 0 ? 1 : 0);
        Grid.SetColumnSpan(spread, mean.Length > 0 ? 1 : 2);
        ToolTipService.SetToolTip(spread, range.Length > 0 ? range : null);

        if (bars is JsonElement heights)
        {
            var shares = heights.EnumerateArray().Select(h => h.GetDouble()).ToList();
            var drawn = new GeometryGroup { FillRule = FillRule.Nonzero };
            var step = inner / Math.Max(1, shares.Count);
            var gap = step > 4 ? 1.5 : 0.5;
            for (var i = 0; i < shares.Count; i++)
            {
                if (shares[i] <= 0) continue;
                var height = Math.Max(1.5, HistogramHeight * shares[i]);
                drawn.Children.Add(new RectangleGeometry { Rect = new Rect(i * step, HistogramHeight - height, Math.Max(1, step - gap), height) });
            }
            Part<Path>("Bars").Data = drawn;
            Say("Low", card.Text("low"));
            Say("High", card.Text("high"));
        }
        if (values is JsonElement rows)
        {
            var listed = rows.EnumerateArray().ToList();
            for (var row = 0; row < ValueRows; row++)
            {
                Show($"Value{row}", row < listed.Count);
                if (row >= listed.Count) continue;
                var value = listed[row];
                var muted = value.Flag("muted");
                var width = Math.Max(3, inner * (value.Part("fraction")?.GetDouble() ?? 0));
                Part<Border>($"Muted{row}").Width = width;
                Part<Border>($"Share{row}").Width = width;
                Show($"Muted{row}", muted);
                Show($"Share{row}", !muted);
                var label = Say(muted ? $"Quiet{row}" : $"Label{row}", value.Text("label"), $"Value.{row}");
                Show($"Label{row}", !muted);
                Show($"Quiet{row}", muted);
                ToolTipService.SetToolTip(label, value.Text("label"));
                Say($"Count{row}", value.Text("count"), $"Count.{row}");
            }
        }
    }

    // MARK: the cards in sight

    /// <summary>Histograms are computed for the cards in sight: the core hears which those are, once things have settled.</summary>
    private void ReportSoon()
    {
        if (reporting) return;
        reporting = true;
        DispatcherQueue.TryEnqueue(Microsoft.UI.Dispatching.DispatcherQueuePriority.Low, () =>
        {
            reporting = false;
            if (Visibility != Visibility.Visible || list.ItemsPanelRoot is not ItemsStackPanel panel || cards.Count == 0) return;
            int first = panel.FirstVisibleIndex, last = panel.LastVisibleIndex;
            if (first < 0 || last < first) return;
            var now = (first, last - first + 1);
            if (now == reported) return;
            reported = now;
            Ask("explorerVisible", ("first", first), ("count", last - first + 1));
        });
    }
}

/// <summary>The explorer to a screen reader: a group with its name, the cards inside it.</summary>
internal sealed class ColumnExplorerPeer : FrameworkElementAutomationPeer
{
    private readonly ColumnExplorer explorer;
    public ColumnExplorerPeer(ColumnExplorer explorer) : base(explorer) { this.explorer = explorer; }
    protected override AutomationControlType GetAutomationControlTypeCore() => AutomationControlType.Group;
    protected override string GetNameCore() => explorer.Spoken;
    protected override string GetClassNameCore() => "ColumnExplorer";
    protected override bool IsContentElementCore() => true;
    protected override bool IsControlElementCore() => true;
}
