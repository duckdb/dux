// The built-in help: the pages that come with the app, shown by the app itself (nothing is fetched, and there is
// no web view). At the left the topics, and over them a field that searches every page; at the right the page.
// The pages are files beside the program (Help\*.md), read, checked and searched by the core with the code the
// Mac's help window uses (Workbench's HelpDocument, HelpSearch); this view draws their pieces and follows links.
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
using Microsoft.UI.Xaml.Media;
using Windows.System;

namespace Dux;

internal sealed class HelpPage : Grid, IPage
{
    private readonly MainWindow window;
    private readonly TextBox search = new() { PlaceholderText = "Search Help" };
    private readonly ListView list = new() { SelectionMode = ListViewSelectionMode.Single, IsItemClickEnabled = true };
    private readonly ScrollViewer scroll = new() { VerticalScrollBarVisibility = ScrollBarVisibility.Auto, HorizontalScrollBarVisibility = ScrollBarVisibility.Disabled };
    private readonly StackPanel pageBody = new() { Spacing = 10, MaxWidth = 760, Margin = new Thickness(28, 18, 28, 36), HorizontalAlignment = HorizontalAlignment.Left };
    private readonly List<FrameworkElement> pieces = new();
    private readonly List<(string Topic, int Piece)> entries = new();
    private List<JsonElement> topics = new();
    private List<string> words = new();
    private string shown = "";
    private bool filling;
    private ElementTheme builtFor;

    private static string Glyph(string topic) => topic switch
    {
        "getting-started" => "\uE7C1", "asking" => "\uE8F2", "files" => "\uE8A5", "editor" => "\uE943", "charts" => "\uE9D2", "terminal" => "\uE756",
        "model" => "\uE950", "privacy" => "\uE72E", "settings" => "\uE713", "shortcuts" => "\uE765", "updates" => "\uE896", _ => "\uE90F",
    };

    public HelpPage(MainWindow window, string link)
    {
        this.window = window;
        RowDefinitions.Add(new RowDefinition { Height = GridLength.Auto });
        RowDefinitions.Add(new RowDefinition { Height = new GridLength(1, GridUnitType.Star) });
        ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(264) });
        ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
        var first = Core.Call("help", ("link", link));
        topics = first.Part("topics")?.EnumerateArray().ToList() ?? new List<JsonElement>();
        var header = Pages.Header(first.Text("title"), window.ClosePage);
        Grid.SetColumnSpan(header, 2);
        Children.Add(header);

        var side = new Grid { Padding = new Thickness(12, 12, 8, 8), RowSpacing = 8, BorderBrush = Ui.Brush("DividerStrokeColorDefaultBrush"), BorderThickness = new Thickness(0, 0, 1, 0) };
        side.RowDefinitions.Add(new RowDefinition { Height = GridLength.Auto });
        side.RowDefinitions.Add(new RowDefinition { Height = new GridLength(1, GridUnitType.Star) });
        search.PlaceholderText = first.Text("search");
        Ui.Name(search, "Help.Search", first.Text("search"));
        search.TextChanged += (_, _) => { if (!filling) Search(); };
        search.KeyDown += (_, e) =>
        {
            // The list is worked from the field: Down and Up choose, Return opens what is chosen.
            if (e.Key == VirtualKey.Down) { Step(1); e.Handled = true; }
            else if (e.Key == VirtualKey.Up) { Step(-1); e.Handled = true; }
            else if (e.Key == VirtualKey.Enter) { Choose(list.SelectedIndex < 0 ? 0 : list.SelectedIndex, focusPage: true); e.Handled = true; }
        };
        side.Children.Add(search);
        Ui.Name(list, "Help.List", "Topics");
        list.ItemClick += (_, e) => Choose(list.Items.IndexOf(e.ClickedItem), focusPage: false);
        list.SelectionChanged += (_, _) => { if (!filling && list.SelectedIndex >= 0) Choose(list.SelectedIndex, focusPage: false); };
        Grid.SetRow(list, 1);
        side.Children.Add(list);
        Grid.SetRow(side, 1);
        Children.Add(side);

        scroll.Content = pageBody;
        Ui.Name(scroll, "Help.Page", "Page");
        Grid.SetRow(scroll, 1);
        Grid.SetColumn(scroll, 1);
        Children.Add(scroll);

        var find = new KeyboardAccelerator { Key = VirtualKey.F, Modifiers = VirtualKeyModifiers.Control };
        find.Invoked += (_, args) => { search.Focus(FocusState.Keyboard); search.SelectAll(); args.Handled = true; };
        KeyboardAccelerators.Add(find);
        KeyboardAcceleratorPlacementMode = KeyboardAcceleratorPlacementMode.Hidden;

        FillList(null);
        Show(first.Part("page")!.Value, first.Part("piece") is JsonElement at ? at.GetInt32() : -1);
        Loaded += (_, _) => search.Focus(FocusState.Programmatic);
        ActualThemeChanged += (_, _) => { if (builtFor != ActualTheme) { var topic = shown; shown = ""; Open("help:" + topic); FillList(null); if (search.Text.Length > 0) Search(); } };
    }

    /// <summary>Esc clears a search first; with none, it closes the help.</summary>
    public bool Escape()
    {
        if (search.Text.Length == 0) return true;
        search.Text = "";
        search.Focus(FocusState.Programmatic);
        return false;
    }

    /// <summary>Opens a place of the help ("help:settings#data"); with nothing named, the page stays.</summary>
    public void Open(string link)
    {
        if (link.Length == 0) return;
        var answer = Core.Call("help", ("link", link));
        Show(answer.Part("page")!.Value, answer.Part("piece") is JsonElement at ? at.GetInt32() : -1);
        Mark();
    }

    // MARK: the list

    private void FillList(List<JsonElement>? hits)
    {
        filling = true;
        try
        {
            list.Items.Clear();
            entries.Clear();
            if (hits == null)
            {
                foreach (var topic in topics)
                {
                    var id = topic.Text("id");
                    var row = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 10 };
                    row.Children.Add(Ui.Icon(Glyph(id), 15, Ui.Secondary));
                    row.Children.Add(new TextBlock { Text = topic.Text("title"), VerticalAlignment = VerticalAlignment.Center });
                    var item = new ListViewItem { Content = row };
                    Ui.Name(item, "Help.Topic." + id, topic.Text("title"));
                    list.Items.Add(item);
                    entries.Add((id, -1));
                }
                Mark();
                return;
            }
            var number = 0;
            foreach (var hit in hits)
            {
                var row = new StackPanel { Spacing = 1, Padding = new Thickness(0, 5, 0, 6) };
                var where = hit.Text("heading").Length > 0 ? hit.Text("title") + " › " + hit.Text("heading") : hit.Text("title");
                row.Children.Add(new TextBlock { Text = where, TextTrimming = TextTrimming.CharacterEllipsis, FontWeight = Ui.SemiBold });
                var snippet = Ui.Caption(hit.Text("snippet"));
                snippet.MaxLines = 2;
                snippet.TextTrimming = TextTrimming.CharacterEllipsis;
                row.Children.Add(snippet);
                var item = new ListViewItem { Content = row };
                Ui.Name(item, "Help.Hit." + number++, where + ": " + hit.Text("snippet"));
                list.Items.Add(item);
                entries.Add((hit.Text("topic"), hit.Number("piece")));
            }
            if (hits.Count == 0)
            {
                var none = new ListViewItem { Content = Ui.Caption("Nothing in the help has these words."), IsEnabled = false };
                Ui.Name(none, "Help.NoHits", "Nothing in the help has these words.");
                list.Items.Add(none);
            }
            else list.SelectedIndex = 0;
        }
        finally { filling = false; }
    }

    /// <summary>The line of the list that is the page in front.</summary>
    private void Mark()
    {
        if (search.Text.Trim().Length > 0) return;
        var index = entries.FindIndex(e => e.Topic == shown);
        var was = filling;
        filling = true;
        if (list.SelectedIndex != index) list.SelectedIndex = index;
        filling = was;
    }

    private void Step(int by)
    {
        if (entries.Count == 0) return;
        var next = Math.Max(0, Math.Min(entries.Count - 1, list.SelectedIndex + by));
        if (next != list.SelectedIndex) list.SelectedIndex = next;
        if (list.Items[next] is ListViewItem item) item.StartBringIntoView();
    }

    private void Choose(int index, bool focusPage)
    {
        if (index < 0 || index >= entries.Count) return;
        var (topic, piece) = entries[index];
        var answer = Core.Call("help", ("topic", topic), ("words", string.Join(" ", words)));
        Show(answer.Part("page")!.Value, piece);
        if (focusPage) scroll.Focus(FocusState.Programmatic);
    }

    private void Search()
    {
        var query = search.Text.Trim();
        if (query.Length == 0)
        {
            words = new List<string>();
            FillList(null);
            var topic = shown;
            shown = "";
            Open("help:" + topic);
            return;
        }
        var found = Core.Call("helpSearch", ("query", query));
        words = found.Part("words")?.EnumerateArray().Select(w => w.GetString() ?? "").ToList() ?? new List<string>();
        var hits = found.Part("hits")?.EnumerateArray().ToList() ?? new List<JsonElement>();
        FillList(hits);
        if (hits.Count > 0) { var (topic, piece) = entries[0]; Show(Core.Call("help", ("topic", topic), ("words", string.Join(" ", words))).Part("page")!.Value, piece); }
    }

    // MARK: the page

    private void Show(JsonElement page, int piece)
    {
        builtFor = ActualTheme;
        var id = page.Text("id");
        if (id != shown || words.Count > 0 || marked)
        {
            shown = id;
            marked = words.Count > 0;
            pageBody.Children.Clear();
            pieces.Clear();
            // (The page's name stands above its pieces; it is none of them, so a place's number is a piece's.)
            var title = new TextBlock { Text = page.Text("title"), TextWrapping = TextWrapping.Wrap, IsTextSelectionEnabled = true, FontSize = 26, LineHeight = 36, FontWeight = Ui.SemiBold, Margin = new Thickness(0, 0, 0, 4) };
            AutomationProperties.SetHeadingLevel(title, AutomationHeadingLevel.Level1);
            Ui.Name(title, "Help.Title", page.Text("title"));
            pageBody.Children.Add(title);
            foreach (var one in page.Part("pieces")!.Value.EnumerateArray())
            {
                var element = Piece(one);
                pieces.Add(element);
                pageBody.Children.Add(element);
            }
            AutomationProperties.SetName(scroll, page.Text("title"));
        }
        if (piece > 0 && piece < pieces.Count)
        {
            var target = pieces[piece];
            // (After the page is laid out: where the piece is, is not known before.)
            DispatcherQueue.TryEnqueue(Microsoft.UI.Dispatching.DispatcherQueuePriority.Low, () =>
            {
                if (target.XamlRoot == null) return;
                var top = target.TransformToVisual(pageBody).TransformPoint(new Windows.Foundation.Point(0, 0)).Y;
                scroll.ChangeView(null, Math.Max(0, top + pageBody.Margin.Top - 12), null, true);
            });
        }
        else scroll.ChangeView(null, 0, null, true);
    }

    private bool marked;

    private TextBlock Words(JsonElement unit, double size = 14)
    {
        var block = new TextBlock { TextWrapping = TextWrapping.Wrap, IsTextSelectionEnabled = true, LineHeight = size * 1.5, FontSize = size };
        foreach (var run in unit.Part("runs")!.Value.EnumerateArray())
        {
            var text = run.Text("s");
            switch (run.Text("k"))
            {
                case "bold": block.Inlines.Add(new Run { Text = text, FontWeight = Ui.SemiBold }); break;
                case "italic": block.Inlines.Add(new Run { Text = text, FontStyle = Windows.UI.Text.FontStyle.Italic }); break;
                case "code": block.Inlines.Add(new Run { Text = text, FontFamily = Ui.Mono, FontSize = size - 1 }); break;
                case "link":
                    var to = run.Text("to");
                    var link = new Hyperlink();
                    link.Inlines.Add(new Run { Text = text });
                    link.Click += (_, _) => Follow(to);
                    AutomationProperties.SetName(link, text);
                    block.Inlines.Add(link);
                    break;
                default: block.Inlines.Add(new Run { Text = text }); break;
            }
        }
        // Where the words of a search stand.
        if (unit.Part("marks") is JsonElement marks && marks.GetArrayLength() >= 2)
        {
            var highlighter = new TextHighlighter { Background = Ui.Brush("AccentFillColorDefaultBrush"), Foreground = Ui.Brush("TextOnAccentFillColorPrimaryBrush") };
            var places = marks.EnumerateArray().Select(m => m.GetInt32()).ToList();
            for (var i = 0; i + 1 < places.Count; i += 2) highlighter.Ranges.Add(new TextRange { StartIndex = places[i], Length = places[i + 1] });
            block.TextHighlighters.Add(highlighter);
        }
        return block;
    }

    private FrameworkElement Piece(JsonElement piece)
    {
        switch (piece.Text("kind"))
        {
            case "h":
                var level = piece.Number("level");
                var heading = Words(piece, level <= 1 ? 26 : level == 2 ? 19 : 16);
                heading.FontWeight = Ui.SemiBold;
                heading.Margin = new Thickness(0, level <= 1 ? 0 : 14, 0, level <= 1 ? 4 : 0);
                AutomationProperties.SetHeadingLevel(heading, level <= 1 ? AutomationHeadingLevel.Level1 : level == 2 ? AutomationHeadingLevel.Level2 : AutomationHeadingLevel.Level3);
                if (piece.Text("anchor").Length > 0) Ui.Name(heading, "Help.Heading." + piece.Text("anchor"), piece.Text("text"));
                else if (level <= 1) Ui.Name(heading, "Help.Title", piece.Text("text"));
                return heading;
            case "list":
                var items = new StackPanel { Spacing = 6 };
                var ordered = piece.Flag("ordered");
                var number = piece.Number("start");
                foreach (var item in piece.Part("items")!.Value.EnumerateArray())
                {
                    var row = new Grid { ColumnSpacing = 6 };
                    row.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(ordered ? 26 : 16) });
                    row.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
                    row.Children.Add(new TextBlock { Text = ordered ? number++ + "." : "•", HorizontalAlignment = HorizontalAlignment.Right, LineHeight = 21, Foreground = Ui.Secondary });
                    var text = Words(item);
                    Grid.SetColumn(text, 1);
                    row.Children.Add(text);
                    items.Children.Add(row);
                }
                return items;
            case "code":
                return Ui.CodeBox(piece.Text("text"));
            case "table":
                return Table(piece);
            default:
                return Words(piece);
        }
    }

    private FrameworkElement Table(JsonElement table)
    {
        var grid = new Grid { ColumnSpacing = 24, RowSpacing = 0 };
        var lines = new List<(List<JsonElement> Cells, bool Head)>();
        if (table.Part("header") is JsonElement header) lines.Add((header.EnumerateArray().ToList(), true));
        foreach (var row in table.Part("rows")!.Value.EnumerateArray()) lines.Add((row.EnumerateArray().ToList(), false));
        var columns = lines.Count == 0 ? 0 : lines.Max(l => l.Cells.Count);
        for (var c = 0; c < columns; c++) grid.ColumnDefinitions.Add(new ColumnDefinition { Width = c == columns - 1 ? new GridLength(1, GridUnitType.Star) : GridLength.Auto });
        for (var r = 0; r < lines.Count; r++)
        {
            grid.RowDefinitions.Add(new RowDefinition { Height = GridLength.Auto });
            if (r > 0)
            {
                var rule = new Border { BorderBrush = Ui.Brush("DividerStrokeColorDefaultBrush"), BorderThickness = new Thickness(0, 1, 0, 0) };
                Grid.SetRow(rule, r);
                Grid.SetColumnSpan(rule, Math.Max(1, columns));
                grid.Children.Add(rule);
            }
            for (var c = 0; c < lines[r].Cells.Count; c++)
            {
                var cell = Words(lines[r].Cells[c]);
                cell.Margin = new Thickness(0, 7, 0, 7);
                cell.MaxWidth = c == columns - 1 ? double.PositiveInfinity : 300;
                if (lines[r].Head) cell.FontWeight = Ui.SemiBold;
                Grid.SetRow(cell, r);
                Grid.SetColumn(cell, c);
                grid.Children.Add(cell);
            }
        }
        return new Border { Child = grid, Padding = new Thickness(14, 4, 14, 4), CornerRadius = new CornerRadius(6), BorderThickness = new Thickness(1), BorderBrush = Ui.Brush("CardStrokeColorDefaultBrush"),
                            Background = Ui.Brush("CardBackgroundFillColorDefaultBrush"), HorizontalAlignment = HorizontalAlignment.Stretch };
    }

    /// <summary>A link of a page: another place of the help, or an address that the browser opens. Nothing else.</summary>
    private void Follow(string to)
    {
        var where = Core.Call("helpLink", ("to", to));
        if (where.Text("url") is { Length: > 0 } address) { MainWindow.Browse(address); return; }
        if (where.Text("topic").Length == 0) return;
        filling = true;
        search.Text = "";
        filling = false;
        words = new List<string>();
        FillList(null);
        Open(to);
    }
}
