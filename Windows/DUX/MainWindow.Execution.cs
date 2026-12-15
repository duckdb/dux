// The head of the editor's result: what the result is, and the switch between its rows ("Results") and how the
// statement ran ("Execution", ExecutionView.cs). Which side a tab shows is the tab's, kept by the core.
using System.Text.Json;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Controls;

namespace Dux;

public sealed partial class MainWindow
{
    private readonly ExecutionView executionView = new() { Visibility = Visibility.Collapsed };

    private void AddExecution() => SqlResultArea.Children.Add(executionView);

    /// <summary>After the result's own parts are shown: with "Execution" chosen they give way to the picture of the trace.</summary>
    private void RenderExecution(JsonElement sql)
    {
        var execution = sql.Part("execution");
        if (execution == null) return;
        SqlPaneTitle.Text = execution.Value.Text("title");
        var shown = execution.Value.Flag("shown");
        var item = shown ? SqlShowExecution : SqlShowResults;
        if (SqlShow.SelectedItem != item) SqlShow.SelectedItem = item;
        executionView.Visibility = shown ? Visibility.Visible : Visibility.Collapsed;
        if (!shown) return;
        sqlGrid.Visibility = Visibility.Collapsed;
        SqlChart.Visibility = Visibility.Collapsed;
        SqlMessage.Visibility = Visibility.Collapsed;
        SqlError.IsOpen = false;
        SqlChartToggle.IsEnabled = false;
        executionView.Show(Root.ActualTheme == ElementTheme.Dark);
    }

    private void OnSqlShowSelected(SelectorBar sender, SelectorBarSelectionChangedEventArgs args)
    {
        if (rendering || closed) return;
        Core.Call("executionShow", ("shown", sender.SelectedItem == SqlShowExecution));
    }
}
