// The strip of earlier results over the SQL result (ResultStripBar.cs) in the window: where it stands, and what
// it needs of the editor and the grid.
using System;
using Microsoft.UI.Xaml;

namespace Dux;

public sealed partial class MainWindow
{
    private readonly ResultStripBar resultStrip = new();

    /// <summary>The strip stands in the head of the result, beside the switch between the rows and the execution.</summary>
    private void PlaceResultStrip()
    {
        ResultStripHost.Content = resultStrip;
        // (What the head has beside the switch at its right end.)
        resultStrip.Room = () => Math.Max(0, SqlResultHead.ActualWidth - SqlShow.ActualWidth - 18);
        SqlResultHead.SizeChanged += (_, _) => resultStrip.Refresh();
        resultStrip.Selection = () => (editor.Box.SelectionStart, editor.Box.SelectionLength);
        resultStrip.Insert = text =>
        {
            editor.FocusBox();
            editor.Box.SelectedText = text;
            editor.Box.Select(editor.Box.SelectionStart + editor.Box.SelectionLength, 0);
        };
        resultStrip.Changed = Render;
        // Escape in a result that is an earlier one goes back to the latest.
        sqlGrid.Escaped += () => { if (resultStrip.Visibility == Visibility.Visible) { Core.Call("historyView", ("index", -1)); Render(); } };
    }

    private void RenderResultStrip()
    {
        resultStrip.Refresh();
        // (While there are cards they stand where the result's title is.)
        SqlPaneTitle.Visibility = resultStrip.Visibility == Visibility.Visible ? Visibility.Collapsed : Visibility.Visible;
    }
}
