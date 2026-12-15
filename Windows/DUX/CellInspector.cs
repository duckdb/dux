// The whole value of a cell, in a flyout at the cell: what the column is called, a line about the value (its
// type, its row, how much it holds), and the value itself: text that can be selected, or for a value with
// something inside it an outline whose lines fold. What it shows and what its buttons copy is the core's
// (Workbench.CellInspection, the words of the Mac's inspector); this draws it.
using System;
using System.Collections.Generic;
using System.Linq;
using System.Text.Json;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Automation;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Controls.Primitives;
using Microsoft.UI.Xaml.Documents;
using Microsoft.UI.Xaml.Media;
using Windows.Foundation;

namespace Dux;

internal sealed class CellInspector
{
    private readonly string target;
    private readonly string id;
    private readonly Flyout flyout = new() { Placement = FlyoutPlacementMode.BottomEdgeAlignedLeft };
    private readonly TextBlock title = new() { FontWeight = Ui.SemiBold, TextTrimming = TextTrimming.CharacterEllipsis, VerticalAlignment = VerticalAlignment.Center };
    private readonly TextBlock detail = new() { FontSize = 12, TextWrapping = TextWrapping.Wrap };
    private readonly ScrollViewer scroller = new() { HorizontalScrollBarVisibility = ScrollBarVisibility.Auto, VerticalScrollBarVisibility = ScrollBarVisibility.Auto, MaxHeight = 380 };
    private readonly ListView outline = new() { SelectionMode = ListViewSelectionMode.Single, MaxHeight = 380 };
    private readonly Grid panel = new() { MinWidth = 360, MaxWidth = 620, RowSpacing = 6 };
    private bool closed;

    public CellInspector(string target, string id)
    {
        this.target = target;
        this.id = id + ".Inspector";
        panel.RowDefinitions.Add(new RowDefinition { Height = GridLength.Auto });
        panel.RowDefinitions.Add(new RowDefinition { Height = GridLength.Auto });
        panel.RowDefinitions.Add(new RowDefinition { Height = GridLength.Auto });
        var head = new Grid { ColumnSpacing = 6 };
        head.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
        head.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
        head.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
        head.Children.Add(title);
        var copy = Ui.Small("Copy value", "\uE8C8", this.id + ".CopyValue", () => Copy("value"), "Copies the selected line’s value, or the whole cell: text as it is, a nested value in SQL notation");
        var path = Ui.Small("Copy path", null, this.id + ".CopyPath", () => Copy("path"), "Copies the expression that leads to the selected line, starting at the column");
        Grid.SetColumn(copy, 1);
        Grid.SetColumn(path, 2);
        head.Children.Add(copy);
        head.Children.Add(path);
        panel.Children.Add(head);
        Grid.SetRow(detail, 1);
        panel.Children.Add(detail);
        AutomationProperties.SetAutomationId(title, this.id + ".Title");
        AutomationProperties.SetAutomationId(detail, this.id + ".Detail");
        AutomationProperties.SetAutomationId(outline, this.id + ".Outline");
        AutomationProperties.SetName(outline, "Value");
        outline.ItemContainerStyle = (Style)Microsoft.UI.Xaml.Markup.XamlReader.Load(
            "<Style xmlns='http://schemas.microsoft.com/winfx/2006/xaml/presentation' TargetType='ListViewItem'>" +
            "<Setter Property='MinHeight' Value='24'/><Setter Property='Padding' Value='4,0,8,0'/></Style>");
        flyout.Content = panel;
        flyout.Closed += (_, _) => { if (!closed) { closed = true; Core.Call("inspectClose"); } };
    }

    public void ShowAt(FrameworkElement element, Point at)
    {
        var state = Core.Call("gridInspect", ("target", target));
        if (state.Flag("none")) { closed = true; return; }
        Fill(state);
        flyout.ShowAt(element, new FlyoutShowOptions { Position = at, Placement = FlyoutPlacementMode.BottomEdgeAlignedLeft });
    }

    public void Close() { if (!closed) flyout.Hide(); }

    /// <summary>The whole value arrived: what is shown is the core's again.</summary>
    public void Refresh() { if (!closed) Fill(Core.Call("inspectToggle", ("line", -1))); }

    private void Copy(string what)
    {
        var arguments = new List<(string, object?)> { ("what", what) };
        if (outline.Parent != null && outline.SelectedIndex >= 0) arguments.Add(("line", outline.SelectedIndex));
        Core.Call("inspectCopy", arguments.ToArray());
    }

    private void Fill(JsonElement state)
    {
        if (state.Flag("none")) return;
        title.Text = state.Text("title");
        detail.Text = state.Text("detail");
        detail.Foreground = Ui.Secondary;
        var palette = new GridPalette(panel.ActualTheme == ElementTheme.Dark || (panel.ActualTheme == ElementTheme.Default && Application.Current.RequestedTheme == ApplicationTheme.Dark));
        if (panel.Children.Count > 2) panel.Children.RemoveAt(2);
        if (state.Part("lines") is JsonElement lines)
        {
            var chosen = outline.SelectedIndex;
            outline.Items.Clear();
            var number = 0;
            foreach (var line in lines.EnumerateArray())
            {
                var index = number++;
                var row = new StackPanel { Orientation = Orientation.Horizontal, Margin = new Thickness(line.Number("d") * 16, 0, 0, 0) };
                var mark = new TextBlock { FontFamily = new FontFamily("Segoe Fluent Icons, Segoe MDL2 Assets"), FontSize = 9, Width = 16, VerticalAlignment = VerticalAlignment.Center,
                                           Text = line.Flag("c") ? (line.Flag("e") ? "\uE70D" : "\uE76C") : "", Foreground = palette.Secondary };
                row.Children.Add(mark);
                var text = new TextBlock { TextWrapping = TextWrapping.NoWrap, VerticalAlignment = VerticalAlignment.Center };
                var spoken = "";
                foreach (var run in line.Part("runs")!.Value.EnumerateArray())
                {
                    var role = run[0].GetString() ?? "";
                    var made = new Run { Text = run[1].GetString() ?? "", Foreground = palette.Role(role) };
                    if (role == "null") made.FontStyle = Windows.UI.Text.FontStyle.Italic;
                    text.Inlines.Add(made);
                    spoken += made.Text;
                }
                row.Children.Add(text);
                var item = new ListViewItem { Content = row };
                ToolTipService.SetToolTip(item, line.Text("path"));
                Ui.Name(item, $"{id}.Line.{index}", spoken);
                if (line.Flag("c"))
                {
                    // (A line with something inside folds with a click on its mark, a double click, or the arrows.)
                    void Toggle() => Fill(Core.Call("inspectToggle", ("line", index)));
                    mark.Tapped += (_, args) => { Toggle(); args.Handled = true; };
                    item.DoubleTapped += (_, args) => { Toggle(); args.Handled = true; };
                    var open = line.Flag("e");
                    item.KeyDown += (_, args) =>
                    {
                        if ((args.Key == Windows.System.VirtualKey.Right && !open) || (args.Key == Windows.System.VirtualKey.Left && open)) { Toggle(); args.Handled = true; }
                    };
                }
                outline.Items.Add(item);
            }
            if (chosen >= 0 && chosen < outline.Items.Count) outline.SelectedIndex = chosen;
            Grid.SetRow(outline, 2);
            panel.Children.Add(outline);
        }
        else
        {
            var value = new TextBlock { Text = state.Text("text"), IsTextSelectionEnabled = true, FontFamily = Ui.Mono, FontSize = 13, TextWrapping = TextWrapping.NoWrap };
            if (state.Flag("null")) { value.FontStyle = Windows.UI.Text.FontStyle.Italic; value.Foreground = Ui.Tertiary; }
            AutomationProperties.SetAutomationId(value, id + ".Text");
            AutomationProperties.SetName(value, value.Text.Length > 2000 ? value.Text[..2000] : value.Text);
            scroller.Content = value;
            Grid.SetRow(scroller, 2);
            panel.Children.Add(scroller);
        }
    }
}
