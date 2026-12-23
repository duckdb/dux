// The window's part of the Column Explorer: where it stands (at the right of the editor's result, as wide as the
// core says), its button over the editor, and what goes between it and the grid: a card that is chosen selects
// its column there, a column selected there marks its card. Whether it is in sight is the core's to say (it is
// wanted, the place for a result is wide enough, there is a result with rows): the window says how wide that place is.
using System;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Controls.Primitives;
using Microsoft.UI.Xaml.Markup;
using System.Text.Json;

namespace Dux;

public sealed partial class MainWindow
{
    private readonly ColumnExplorer sqlExplorer = new("Sql.Explorer") { Visibility = Visibility.Collapsed };
    // (Made as "Chart" is: chosen, it is a pressed button, not an accent one. The brushes are named in markup, so they follow the theme.)
    private readonly ToggleButton explorerToggle = (ToggleButton)XamlReader.Load(
        "<ToggleButton xmlns='http://schemas.microsoft.com/winfx/2006/xaml/presentation' xmlns:x='http://schemas.microsoft.com/winfx/2006/xaml' AccessKey='O'><ToggleButton.Resources>" +
        "<StaticResource x:Key='ToggleButtonBackgroundChecked' ResourceKey='ControlFillColorTertiaryBrush'/>" +
        "<StaticResource x:Key='ToggleButtonBackgroundCheckedPointerOver' ResourceKey='ControlFillColorSecondaryBrush'/>" +
        "<StaticResource x:Key='ToggleButtonBackgroundCheckedPressed' ResourceKey='ControlFillColorTertiaryBrush'/>" +
        "<StaticResource x:Key='ToggleButtonForegroundChecked' ResourceKey='TextFillColorPrimaryBrush'/>" +
        "<StaticResource x:Key='ToggleButtonForegroundCheckedPointerOver' ResourceKey='TextFillColorPrimaryBrush'/>" +
        "<StaticResource x:Key='ToggleButtonForegroundCheckedPressed' ResourceKey='TextFillColorSecondaryBrush'/>" +
        "<StaticResource x:Key='ToggleButtonBorderBrushChecked' ResourceKey='AccentFillColorDefaultBrush'/>" +
        "<StaticResource x:Key='ToggleButtonBorderBrushCheckedPointerOver' ResourceKey='AccentFillColorDefaultBrush'/>" +
        "</ToggleButton.Resources></ToggleButton>");
    private double explorerArea = -1;

    private void AddExplorer()
    {
        SqlExplorerHost.Content = sqlExplorer;
        sqlExplorer.Chosen += column =>
        {
            sqlGrid.RevealColumn(column);
            sqlExplorer.Highlight(sqlGrid.SelectedColumn);
        };
        var content = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 8 };
        content.Children.Add(new FontIcon { Glyph = "\uE90D", FontSize = 14 });
        content.Children.Add(new TextBlock { Text = "Columns" });
        explorerToggle.Content = content;
        Ui.Name(explorerToggle, "Sql.ExplorerToggle", "Column Explorer");
        explorerToggle.Click += (_, _) => Core.Call("explorerToggle");
    }

    /// <summary>The button stands after "Chart"; what comes after it in the row moves one place on. (Once the
    /// window is loaded: before that an element does not say what it is in.)</summary>
    private bool PlaceExplorer()
    {
        if (explorerPlaced) return true;
        if (SqlChartToggle.Parent is not Grid bar || SqlResultArea.Parent is not FrameworkElement area) return false;
        explorerPlaced = true;
        var place = Grid.GetColumn(SqlChartToggle) + 1;
        bar.ColumnDefinitions.Insert(place, new ColumnDefinition { Width = GridLength.Auto });
        foreach (var child in bar.Children)
        {
            if (child is FrameworkElement element && Grid.GetColumn(element) >= place) Grid.SetColumn(element, Grid.GetColumn(element) + 1);
        }
        Grid.SetColumn(explorerToggle, place);
        bar.Children.Add(explorerToggle);
        area.SizeChanged += (_, _) => TellExplorerArea();
        return true;
    }

    private bool explorerPlaced;

    /// <summary>The core hears how wide the place for a result is: below a least width the explorer is not shown.</summary>
    private void TellExplorerArea()
    {
        if (closed || SqlResultArea.Parent is not FrameworkElement area) return;
        var width = area.ActualWidth;
        if (width <= 0 || Math.Abs(width - explorerArea) < 0.5) return;
        explorerArea = width;
        Core.Call("explorerArea", ("width", width));
    }

    private void RenderExplorer(JsonElement state)
    {
        if (state.Part("explorer") is not JsonElement explorer || !PlaceExplorer()) return;
        TellExplorerArea();
        var shown = explorer.Flag("shown");
        explorerToggle.IsChecked = explorer.Flag("wanted");
        ToolTipService.SetToolTip(explorerToggle, explorer.Text("tip"));
        var width = shown ? explorer.Number("width") : 0;
        if (Math.Abs(SqlResultArea.Margin.Right - width) >= 0.5) SqlResultArea.Margin = new Thickness(0, SqlResultArea.Margin.Top, width, 0);
        var before = sqlExplorer.Visibility == Visibility.Visible;
        sqlExplorer.Opacity = explorer.Flag("dimmed") ? 0.6 : 1;
        if (!shown) { sqlExplorer.Visibility = Visibility.Collapsed; return; }
        sqlExplorer.Width = width;
        sqlExplorer.Visibility = Visibility.Visible;
        if (!before || sqlExplorer.IsBehind(explorer.Number("revision"))) sqlExplorer.Refresh();
        sqlExplorer.Highlight(sqlGrid.SelectedColumn);
    }

    /// <summary>The core said something about the statistics, or about a grid: the explorer follows.</summary>
    private void ExplorerHeard(JsonElement e)
    {
        // (The explorer of an answer's result is the answer's own: TurnView.cs.)
        if (e.Text("target").StartsWith("ask:")) { askPane.Explorer(e); return; }
        if (sqlExplorer.Visibility != Visibility.Visible) return;
        if (e.Text("event") == "explorer") sqlExplorer.Refresh();
        else if (e.Text("event") == "grid" && e.Text("target") == "sql") sqlExplorer.Highlight(sqlGrid.SelectedColumn);
    }

    /// <summary>View > Show Column Explorer, and its key.</summary>
    private void ToggleExplorer()
    {
        if (mode == "sql" && !summaryShown) Core.Call("explorerToggle");
    }
}
