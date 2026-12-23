// The window's part of the sidebar: where it stands (a column at the left, as wide as the person made it, with a
// line between it and the mode's view that is dragged), its button in the title bar, and how it was left.
// Whether it shows is the core's to say (it shows itself when there is something to list, until the person
// decides); what it lists is in SidebarPane.cs.
using System;
using System.Text.Json;
using Microsoft.UI.Input;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Automation;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Input;
using Microsoft.UI.Xaml.Media;
using Windows.System;

namespace Dux;

/// <summary>The line between the sidebar and the rest: the pointer shows that it can be dragged.</summary>
internal sealed class SidebarSizer : Grid
{
    public SidebarSizer()
    {
        Width = 7;
        Background = new SolidColorBrush(Microsoft.UI.Colors.Transparent);
        ProtectedCursor = InputSystemCursor.Create(InputSystemCursorShape.SizeWestEast);
        Children.Add(new Border { Width = 1, HorizontalAlignment = HorizontalAlignment.Right, Background = (Brush)Application.Current.Resources["CardStrokeColorDefaultBrush"] });
    }
}

public sealed partial class MainWindow
{
    private void AddSidebar()
    {
        Grid.SetRow(sidebarPane, 1);
        sidebarPane.Visibility = Visibility.Collapsed;
        Root.Children.Add(sidebarPane);
        Grid.SetRow(sidebarSizer, 1);
        Grid.SetColumn(sidebarSizer, 1);
        sidebarSizer.Visibility = Visibility.Collapsed;
        Root.Children.Add(sidebarSizer);
        sidebarPane.InsertRequested += text =>
        {
            editor.FocusBox();
            editor.Box.SelectedText = text;
            editor.Box.SelectionStart += editor.Box.SelectionLength;
            editor.Box.SelectionLength = 0;
        };
        sidebarPane.EditorFocusRequested += () => editor.FocusBox();
        sidebarPane.RevealRequested += part => summaryPane.Reveal(part);

        var dragging = false;
        double from = 0, widthAtStart = 0;
        sidebarSizer.PointerPressed += (_, e) =>
        {
            dragging = sidebarSizer.CapturePointer(e.Pointer);
            from = e.GetCurrentPoint(Root).Position.X;
            widthAtStart = sidebarWidth;
            e.Handled = true;
        };
        sidebarSizer.PointerMoved += (_, e) =>
        {
            if (!dragging) return;
            SetSidebarWidth(widthAtStart + e.GetCurrentPoint(Root).Position.X - from);
            e.Handled = true;
        };
        sidebarSizer.PointerReleased += (_, e) => { dragging = false; sidebarSizer.ReleasePointerCapture(e.Pointer); e.Handled = true; };
        sidebarSizer.PointerCaptureLost += (_, _) => dragging = false;
        Root.SizeChanged += (_, _) => { if (sidebarShown) SetSidebarWidth(sidebarWidth); };
    }

    /// <summary>The sidebar leaves the mode's view at least as much room as it takes itself.</summary>
    private void SetSidebarWidth(double width)
    {
        var most = Math.Min(SidebarPane.MostWidth, Math.Max(SidebarPane.LeastWidth, Root.ActualWidth - 420));
        var shown = Math.Max(SidebarPane.LeastWidth, Math.Min(most, width));
        if (Root.ActualWidth > 0 && width >= SidebarPane.LeastWidth && width <= SidebarPane.MostWidth && Math.Abs(shown - width) < 0.5) sidebarWidth = width;
        SidebarColumn.Width = new GridLength(sidebarShown ? shown : 0);
        PassModesThrough();
    }

    private void RestoreSidebar()
    {
        var (width, decided, collapsed) = SidebarPane.Restore();
        // (A window that comes back has its own: how wide its sidebar was, and whether the person had shown or hidden it.)
        if (placed?.Part("sidebarWidth") is JsonElement own) width = Math.Max(SidebarPane.LeastWidth, Math.Min(SidebarPane.MostWidth, own.GetDouble()));
        if (placed?.Part("sidebarDecided") is JsonElement) { decided = placed.Value.Flag("sidebarDecided"); collapsed = placed.Value.Flag("sidebarCollapsed"); }
        sidebarWidth = width;
        if (decided) Core.Call("sidebarRestore", ("decided", true), ("collapsed", collapsed));
    }

    private void RenderSidebar(JsonElement state)
    {
        var sidebar = state.Part("sidebar")!.Value;
        var shows = sidebar.Flag("shown");
        sidebarDecided = sidebar.Flag("decided");
        SidebarToggle.IsEnabled = sidebar.Flag("allowed");
        var words = shows ? "Hide Sidebar" : "Show Sidebar";
        AutomationProperties.SetName(SidebarToggle, words);
        ToolTipService.SetToolTip(SidebarToggle, words + " (Ctrl+B)");
        if (shows != sidebarShown)
        {
            var hadFocus = sidebarShown && sidebarPane.HasFocus;
            sidebarShown = shows;
            sidebarPane.Visibility = shows ? Visibility.Visible : Visibility.Collapsed;
            sidebarSizer.Visibility = shows ? Visibility.Visible : Visibility.Collapsed;
            SetSidebarWidth(sidebarWidth);
            if (hadFocus) { if (mode == "ask") askPane.FocusInput(); else editor.FocusBox(); }
        }
        if (shows) sidebarPane.Show(sidebar);
    }

    private void OnSidebarToggle(object sender, RoutedEventArgs e) => Core.Call("sidebarToggle");

    private async void Alert(string title, string text)
    {
        var dialog = new ContentDialog { XamlRoot = Root.XamlRoot, Title = title, Content = new TextBlock { Text = text, TextWrapping = TextWrapping.Wrap, IsTextSelectionEnabled = true }, CloseButtonText = "OK" };
        try { await dialog.ShowAsync(); } catch (Exception) { }
    }
}
