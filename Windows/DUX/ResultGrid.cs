// A result's rows on screen. The list holds no rows itself: it asks for the ones it shows, and those come
// from the core in pages as the list scrolls (a result of a hundred million rows costs what is on screen).
using System;
using System.Collections;
using System.Collections.Generic;
using System.Linq;
using System.Text;
using System.Text.Json;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Automation;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Input;
using Microsoft.UI.Xaml.Markup;
using Microsoft.UI.Xaml.Media;
using Windows.ApplicationModel.DataTransfer;

namespace Dux;

internal sealed class GridRow
{
    public int Index;
    public string?[]? Cells;       // null: on its way
}

/// <summary>The rows as a list the system's list view can ask by number.</summary>
internal sealed class RowSource : IList
{
    public const int PageSize = 200;
    private readonly Dictionary<int, GridRow> rows = new();
    private readonly HashSet<int> asked = new();
    private readonly Action<int> request;
    public int Count { get; }

    public RowSource(int count, Action<int> request) { Count = count; this.request = request; }

    public GridRow Row(int index)
    {
        if (!rows.TryGetValue(index, out var row))
        {
            // (What is far from where the list is now goes.)
            if (rows.Count > 6000) foreach (var key in rows.Keys.Where(k => Math.Abs(k - index) > 2000).ToList()) { rows.Remove(key); asked.Remove(key / PageSize); }
            row = new GridRow { Index = index };
            rows[index] = row;
        }
        if (row.Cells == null && asked.Add(index / PageSize)) request(index / PageSize * PageSize);
        return row;
    }

    public GridRow? Known(int index) => rows.TryGetValue(index, out var row) ? row : null;
    public void Fill(int index, string?[] cells) { Row(index).Cells = cells; }

    public object? this[int index] { get => Row(index); set => throw new NotSupportedException(); }
    public bool IsFixedSize => true;
    public bool IsReadOnly => true;
    public bool IsSynchronized => false;
    public object SyncRoot => this;
    public int Add(object? value) => throw new NotSupportedException();
    public void Clear() => throw new NotSupportedException();
    public bool Contains(object? value) => value is GridRow;
    public int IndexOf(object? value) => value is GridRow row ? row.Index : -1;
    public void Insert(int index, object? value) => throw new NotSupportedException();
    public void Remove(object? value) => throw new NotSupportedException();
    public void RemoveAt(int index) => throw new NotSupportedException();
    public void CopyTo(Array array, int index) { }
    public IEnumerator GetEnumerator() { for (var i = 0; i < Count; i++) yield return Row(i); }
}

internal sealed class ResultGrid : UserControl
{
    private readonly string target;
    private readonly ScrollViewer scroller = new() { HorizontalScrollBarVisibility = ScrollBarVisibility.Auto, VerticalScrollBarVisibility = ScrollBarVisibility.Disabled, HorizontalScrollMode = ScrollMode.Auto, VerticalScrollMode = ScrollMode.Disabled };
    // (Brushes come from styles and templates, which follow the theme; one looked up in code is the theme's of that moment.)
    private readonly Grid header = (Grid)XamlReader.Load("<Grid xmlns='http://schemas.microsoft.com/winfx/2006/xaml/presentation' Height='44' BorderThickness='0,0,0,1' BorderBrush='{ThemeResource DividerStrokeColorDefaultBrush}'/>");
    private static readonly Style Missing = (Style)XamlReader.Load("<Style xmlns='http://schemas.microsoft.com/winfx/2006/xaml/presentation' TargetType='TextBlock'>" +
        "<Setter Property='Foreground' Value='{ThemeResource TextFillColorTertiaryBrush}'/></Style>");
    private readonly ListView list = new() { SelectionMode = ListViewSelectionMode.Extended, IsItemClickEnabled = false };
    private RowSource? source;
    private string key = "";
    private string signature = "";
    private double[] widths = Array.Empty<double>();
    private bool[] right = Array.Empty<bool>();
    private bool fitted;
    private const double NumberWidth = 56;

    public ResultGrid(string target, string automationId)
    {
        this.target = target;
        var panel = new Grid { HorizontalAlignment = HorizontalAlignment.Left };
        panel.RowDefinitions.Add(new RowDefinition { Height = GridLength.Auto });
        panel.RowDefinitions.Add(new RowDefinition { Height = new GridLength(1, GridUnitType.Star) });
        panel.Children.Add(header);
        Grid.SetRow(list, 1);
        panel.Children.Add(list);
        scroller.Content = panel;
        Content = scroller;
        AutomationProperties.SetAutomationId(list, automationId);
        AutomationProperties.SetName(list, "Result");
        list.ContainerContentChanging += (_, args) =>
        {
            if (args.Item is GridRow row) Paint(args.ItemContainer, row);
            args.Handled = true;
        };
        list.ItemContainerStyle = (Style)XamlReader.Load(
            "<Style xmlns='http://schemas.microsoft.com/winfx/2006/xaml/presentation' TargetType='ListViewItem'>" +
            "<Setter Property='MinHeight' Value='28'/><Setter Property='Padding' Value='0'/><Setter Property='HorizontalContentAlignment' Value='Stretch'/></Style>");
        var copy = new KeyboardAccelerator { Key = Windows.System.VirtualKey.C, Modifiers = Windows.System.VirtualKeyModifiers.Control };
        copy.Invoked += (_, args) => { CopySelection(); args.Handled = true; };
        list.KeyboardAccelerators.Add(copy);
        var menu = new MenuFlyout();
        var copyItem = new MenuFlyoutItem { Text = "Copy", Icon = new SymbolIcon(Symbol.Copy) };
        copyItem.Click += (_, _) => CopySelection();
        var all = new MenuFlyoutItem { Text = "Select All" };
        all.Click += (_, _) => list.SelectAll();
        menu.Items.Add(copyItem);
        menu.Items.Add(all);
        list.ContextFlyout = menu;
    }

    /// <summary>Shows the result the core describes (null: nothing).</summary>
    public void Show(JsonElement? result)
    {
        if (result is not JsonElement described)
        {
            if (key != "") { key = ""; signature = ""; source = null; list.ItemsSource = null; header.Children.Clear(); }
            return;
        }
        var columns = described.Part("columns")!.Value.EnumerateArray().ToList();
        var newSignature = string.Join("\u001f", columns.Select(c => c.Text("name") + "\u001e" + c.Text("sort")));
        var newKey = described.Text("key");
        if (newKey == key && newSignature == signature) return;
        key = newKey;
        signature = newSignature;
        fitted = false;
        widths = columns.Select(c => Math.Min(360, Math.Max(80, Math.Max(c.Text("name").Length * 8.0, c.Text("type").Length * 6.5) + 52))).ToArray();
        right = columns.Select(c => c.Flag("right")).ToArray();
        BuildHeader(columns);
        list.ItemTemplate = RowTemplate();
        var count = described.Number("rowCount");
        source = new RowSource(count, offset => Core.Call("rows", ("target", target), ("key", key), ("offset", offset), ("count", RowSource.PageSize)));
        list.ItemsSource = source;
    }

    private double Total => NumberWidth + widths.Sum() + 24;

    private void BuildHeader(List<JsonElement> columns)
    {
        header.Children.Clear();
        header.ColumnDefinitions.Clear();
        header.Width = Total;
        list.Width = Total;
        header.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(NumberWidth) });
        for (var i = 0; i < columns.Count; i++)
        {
            header.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(widths[i]) });
            var sort = columns[i].Text("sort");
            var name = columns[i].Text("name");
            var button = new Button
            {
                Content = HeaderText(name + (sort == "ascending" ? "  ↑" : sort == "descending" ? "  ↓" : ""), columns[i].Text("type"), right[i]),
                HorizontalAlignment = HorizontalAlignment.Stretch, HorizontalContentAlignment = right[i] ? HorizontalAlignment.Right : HorizontalAlignment.Left,
                VerticalAlignment = VerticalAlignment.Stretch, Padding = new Thickness(12, 0, 12, 0), BorderThickness = new Thickness(0),
                Background = new SolidColorBrush(Microsoft.UI.Colors.Transparent), CornerRadius = new CornerRadius(4),
            };
            ToolTipService.SetToolTip(button, name + "  " + columns[i].Text("type") + "\nClick to sort");
            AutomationProperties.SetName(button, name);
            var column = i;
            button.Click += (_, _) => Core.Call("sort", ("target", target), ("column", column));
            Grid.SetColumn(button, i + 1);
            header.Children.Add(button);
        }
    }

    /// <summary>A column's name, and under it its type, as the Mac's grid has them.</summary>
    private static UIElement HeaderText(string name, string type, bool right)
    {
        var panel = (StackPanel)XamlReader.Load("<StackPanel xmlns='http://schemas.microsoft.com/winfx/2006/xaml/presentation'>" +
            "<TextBlock FontWeight='SemiBold' TextTrimming='CharacterEllipsis'/>" +
            "<TextBlock Style='{ThemeResource CaptionTextBlockStyle}' FontSize='11' Foreground='{ThemeResource TextFillColorSecondaryBrush}' TextTrimming='CharacterEllipsis'/></StackPanel>");
        ((TextBlock)panel.Children[0]).Text = name;
        ((TextBlock)panel.Children[1]).Text = type;
        foreach (var child in panel.Children) ((TextBlock)child).HorizontalAlignment = right ? HorizontalAlignment.Right : HorizontalAlignment.Left;
        return panel;
    }

    private DataTemplate RowTemplate()
    {
        var xaml = new StringBuilder("<DataTemplate xmlns='http://schemas.microsoft.com/winfx/2006/xaml/presentation'><Grid Height='28'><Grid.ColumnDefinitions>");
        xaml.Append($"<ColumnDefinition Width='{NumberWidth}'/>");
        foreach (var width in widths) xaml.Append(FormattableString.Invariant($"<ColumnDefinition Width='{width}'/>"));
        // (The room behind the last column, which the header's line under the names has too.)
        xaml.Append("<ColumnDefinition Width='24'/></Grid.ColumnDefinitions>");
        // (Every other row has a faint band behind it, to follow a row across: as far as the header's line goes.)
        xaml.Append($"<Border Grid.ColumnSpan='{widths.Length + 2}' Background='{{ThemeResource SubtleFillColorTertiaryBrush}}' Visibility='Collapsed'/>");
        xaml.Append("<TextBlock Grid.Column='0' VerticalAlignment='Center' HorizontalAlignment='Right' Margin='0,0,12,0' Foreground='{ThemeResource TextFillColorSecondaryBrush}' Style='{ThemeResource CaptionTextBlockStyle}'/>");
        for (var i = 0; i < widths.Length; i++)
            xaml.Append($"<TextBlock Grid.Column='{i + 1}' VerticalAlignment='Center' Margin='12,0,12,0' TextTrimming='CharacterEllipsis' HorizontalAlignment='{(right[i] ? "Right" : "Left")}'/>");
        xaml.Append("</Grid></DataTemplate>");
        return (DataTemplate)XamlReader.Load(xaml.ToString());
    }

    private void Paint(DependencyObject? container, GridRow row)
    {
        if (container is not ListViewItem item || item.ContentTemplateRoot is not Grid grid) return;
        if (grid.Children[0] is Border band) band.Visibility = row.Index % 2 == 1 ? Visibility.Visible : Visibility.Collapsed;
        for (var i = 1; i < grid.Children.Count; i++)
        {
            if (grid.Children[i] is not TextBlock block) continue;
            if (i == 1) { block.Text = (row.Index + 1).ToString(); continue; }
            var cells = row.Cells;
            if (cells == null || i - 2 >= cells.Length) { block.Text = ""; continue; }
            var value = cells[i - 2];
            block.Text = value ?? "NULL";
            // (A value's text has the list's own colour, which is the theme's; NULL is dimmer.)
            block.Style = value == null ? Missing : null;
        }
        AutomationProperties.SetName(item, row.Cells == null ? "" : string.Join(" | ", row.Cells.Select(c => c ?? "NULL")));
    }

    /// <summary>A page of rows arrived from the core.</summary>
    public void Rows(JsonElement page)
    {
        if (source == null || page.Text("key") != key) return;
        var offset = page.Number("offset");
        var index = offset;
        var first = new List<string?[]>();
        foreach (var row in page.Part("rows")!.Value.EnumerateArray())
        {
            var cells = row.EnumerateArray().Select(c => c.ValueKind == JsonValueKind.String ? c.GetString() : null).ToArray();
            source.Fill(index, cells);
            if (first.Count < 60) first.Add(cells);
            index++;
        }
        if (!fitted && offset == 0) { fitted = true; Fit(first); return; }
        for (var i = offset; i < index; i++)
            if (source.Known(i) is GridRow known && list.ContainerFromIndex(i) is DependencyObject container) Paint(container, known);
    }

    /// <summary>The columns as wide as what the first rows hold (to a limit).</summary>
    private void Fit(List<string?[]> rows)
    {
        var changed = false;
        for (var column = 0; column < widths.Length; column++)
        {
            var longest = rows.Count == 0 ? 0 : rows.Max(r => column < r.Length ? (r[column] ?? "NULL").Length : 0);
            var width = Math.Min(360, Math.Max(widths[column], longest * 8.4 + 32));
            if (Math.Abs(width - widths[column]) > 1) { widths[column] = width; changed = true; }
        }
        if (changed)
        {
            header.Width = Total;
            list.Width = Total;
            for (var i = 0; i < widths.Length; i++) header.ColumnDefinitions[i + 1].Width = new GridLength(widths[i]);
            list.ItemTemplate = RowTemplate();
            var keep = source;
            list.ItemsSource = null;
            list.ItemsSource = keep;
        }
        else if (source != null)
        {
            for (var i = 0; i < rows.Count; i++)
                if (source.Known(i) is GridRow known && list.ContainerFromIndex(i) is DependencyObject container) Paint(container, known);
        }
    }

    private void CopySelection()
    {
        var rows = list.SelectedItems.OfType<GridRow>().Where(r => r.Cells != null).OrderBy(r => r.Index).ToList();
        if (rows.Count == 0) return;
        var text = string.Join("\r\n", rows.Select(r => string.Join("\t", r.Cells!.Select(c => c ?? ""))));
        var package = new DataPackage();
        package.SetText(text);
        Clipboard.SetContent(package);
    }
}
