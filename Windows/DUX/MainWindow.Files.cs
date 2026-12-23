// The window's part of files, windows and what is kept between launches: the commands of the File menu that
// need a panel of the system's (New Database File…, Save Database…), the recent files in the menu, the files
// another copy of the program hands over, where the window was, what the window says once under its views, and
// the questions before it closes. What each of them does, and when, is the core's (Sources/DuxCore/SessionCore.swift,
// on the shared code of the Mac's windows); here are the panels, the dialogs and the window's place.
using System;
using System.Collections.Generic;
using System.Linq;
using System.Text.Json;
using Microsoft.UI.Windowing;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Automation;
using Microsoft.UI.Xaml.Controls;
using Windows.Storage.Pickers;

namespace Dux;

public sealed partial class MainWindow
{
    private readonly InfoBar notice = new() { IsOpen = false, IsClosable = true, Severity = InfoBarSeverity.Informational, VerticalAlignment = VerticalAlignment.Bottom, Margin = new Thickness(12, 0, 12, 12) };
    private string noticeShown = "";
    private bool closeCleared, closeAsking;
    private JsonElement? placed;

    /// <summary>After the core has started: the window says that it is there, and takes the place it had.</summary>
    private void AddFiles()
    {
        Grid.SetRow(notice, 1);
        Grid.SetColumn(notice, 2);
        Canvas.SetZIndex(notice, 5);
        // (Above the pages, which are above the sidebar: Canvas.ZIndex of PageHost in MainWindow.xaml.)
        Ui.Name(notice, "Window.Notice", "Notice");
        // (The window's name and what it is on, for a screen reader and for the scenes.)
        AutomationProperties.SetAutomationId(TitleText, "Window.Title");
        AutomationProperties.SetAutomationId(SubtitleText, "Window.Subtitle");
        notice.Closed += (_, _) => { if (!closed) Core.Call("noticeSeen"); };
        Root.Children.Add(notice);
        var answer = Core.Call("windowReady", ("handle", ((long)handle).ToString()));
        placed = answer;
        Placement.Apply(this, answer);
        Placement.HandedOver += json =>
        {
            if (closed) return;
            try
            {
                using var document = JsonDocument.Parse(json);
                var paths = document.RootElement.Part("paths")?.EnumerateArray().Select(p => p.GetString() ?? "").Where(p => p.Length > 0).ToArray() ?? Array.Empty<string>();
                Placement.ComeForward(this, handle);
                if (paths.Length > 0) Core.Call("handedOver", ("paths", paths));
            }
            catch (JsonException) { }
        };
        // (Where the window is goes into the session a moment after it was moved or sized, so that a window whose
        // program is ended from outside comes back where it was.)
        var later = new DispatcherTimer { Interval = TimeSpan.FromMilliseconds(700) };
        later.Tick += (_, _) => { later.Stop(); TellPlace(false); };
        AppWindow.Changed += (_, e) => { if (!closed && (e.DidPositionChange || e.DidSizeChange || e.DidPresenterChange)) { later.Stop(); later.Start(); } };
    }

    private void TellPlace(bool now)
    {
        if (closed && !now) return;
        var presenter = AppWindow.Presenter as OverlappedPresenter;
        if (presenter?.State == OverlappedPresenterState.Minimized) return;
        var maximized = presenter?.State == OverlappedPresenterState.Maximized;
        var arguments = new List<(string, object?)> { ("maximized", maximized), ("now", now), ("sidebarWidth", sidebarWidth), ("sidebarCollapsed", !sidebarShown), ("sidebarDecided", sidebarDecided) };
        // (A maximized window's own size is not kept: it comes back maximized over the size it had before.)
        if (!maximized && AppWindow.Presenter.Kind != AppWindowPresenterKind.FullScreen)
        {
            arguments.Add(("x", AppWindow.Position.X)); arguments.Add(("y", AppWindow.Position.Y));
            arguments.Add(("width", AppWindow.Size.Width)); arguments.Add(("height", AppWindow.Size.Height));
        }
        Core.Call("windowPlaced", arguments.ToArray());
    }

    private void RenderFiles(JsonElement state)
    {
        if (state.Part("files") is not JsonElement files) return;
        var text = files.Text("saving") is { Length: > 0 } saving ? saving : files.Text("notice");
        if (text == noticeShown) return;
        noticeShown = text;
        notice.Message = text;
        AutomationProperties.SetName(notice, text.Length > 0 ? text : "Notice");
        notice.IsClosable = files.Text("saving").Length == 0;
        notice.IsOpen = text.Length > 0;
    }

    // MARK: the File menu

    /// <summary>File > Open Recent: the files that were opened last, and Clear Menu.</summary>
    private void FillRecent(MenuFlyoutSubItem into, JsonElement state)
    {
        into.Items.Clear();
        var number = 0;
        foreach (var item in state.Part("recent")?.EnumerateArray().ToList() ?? new List<JsonElement>())
        {
            var path = item.Text("path");
            var entry = new MenuFlyoutItem { Text = item.Text("title") };
            ToolTipService.SetToolTip(entry, path);
            Ui.Name(entry, "Menu.Recent." + ++number, item.Text("title"));
            entry.Click += (_, _) => DispatcherQueue.TryEnqueue(() => { if (!closed) Core.Call("open", ("paths", new[] { path })); });
            into.Items.Add(entry);
        }
        into.Items.Add(new MenuFlyoutSeparator());
        var clear = new MenuFlyoutItem { Text = state.Text("clearRecent"), IsEnabled = number > 0 };
        Ui.Name(clear, "Menu.Recent.Clear", state.Text("clearRecent"));
        clear.Click += (_, _) => Core.Call("clearRecent");
        into.Items.Add(clear);
    }

    private async void NewDatabaseFile()
    {
        var words = Core.Call("newDatabaseQuestion");
        var picker = new FileSavePicker { SuggestedStartLocation = PickerLocationId.DocumentsLibrary, SuggestedFileName = words.Text("name"), CommitButtonText = words.Text("prompt") };
        WinRT.Interop.InitializeWithWindow.Initialize(picker, handle);
        picker.FileTypeChoices.Add("DuckDB database", new List<string> { ".duckdb" });
        var file = await picker.PickSaveFileAsync();
        if (file != null && !closed) Core.Call("newDatabase", ("path", file.Path));
    }

    /// <summary>File > Save Database As…. `thenClose`: chosen in the question before closing; the window closes
    /// when the database is in the file, and stays when no file is chosen or the save fails.</summary>
    private async void SaveDatabaseAs(bool thenClose = false)
    {
        if (mode == "terminal") return;
        var words = Core.Call("saveQuestion");
        var picker = new FileSavePicker { SuggestedStartLocation = PickerLocationId.DocumentsLibrary, SuggestedFileName = words.Text("name"), CommitButtonText = words.Text("prompt") };
        WinRT.Interop.InitializeWithWindow.Initialize(picker, handle);
        picker.FileTypeChoices.Add("DuckDB database", new List<string> { ".duckdb" });
        var file = await picker.PickSaveFileAsync();
        if (file != null && !closed) Core.Call("saveDatabase", ("path", file.Path), ("thenClose", thenClose));
    }

    // MARK: closing

    /// <summary>True: the person is being asked something before the window closes; it stays until the answers.</summary>
    private bool AsksBeforeClosing()
    {
        if (closeCleared) return false;
        if (!closeAsking) AskBeforeClosing();
        return !closeCleared;
    }

    /// <summary>The questions before the window closes, one after the other, as the core has them: DuckDB that
    /// runs in the terminal, statements that run, and what becomes of a window that has no file of the person's.</summary>
    private async void AskBeforeClosing()
    {
        closeAsking = true;
        var asked = false;
        try
        {
            while (true)
            {
                var question = Core.Call("closeQuestion");
                var kind = question.Text("kind");
                if (kind.Length == 0) { closeCleared = true; break; }
                var panel = new StackPanel { Spacing = 12 };
                panel.Children.Add(new TextBlock { Text = question.Text("text"), TextWrapping = TextWrapping.Wrap });
                CheckBox? again = null;
                if (question.Text("doNotAsk").Length > 0)
                {
                    again = new CheckBox { Content = question.Text("doNotAsk") };
                    Ui.Name(again, "Close.DoNotAsk", question.Text("doNotAsk"));
                    panel.Children.Add(again);
                }
                var answer = "cancel";
                var dialog = new ContentDialog { XamlRoot = Root.XamlRoot, RequestedTheme = Ui.Theme, Title = question.Text("title"), Content = panel, PrimaryButtonText = question.Text("confirm"), CloseButtonText = "Cancel", DefaultButton = ContentDialogButton.Close };
                if (question.Text("discard").Length > 0) dialog.SecondaryButtonText = question.Text("discard");
                else if (question.Text("saveAs").Length > 0) dialog.SecondaryButtonText = question.Text("saveAs");
                if (question.Text("discard").Length > 0 && question.Text("saveAs").Length > 0)
                {
                    // (A dialog has three buttons; the fourth choice stands in it as a link.)
                    var save = new HyperlinkButton { Content = question.Text("saveAs"), Padding = new Thickness(0) };
                    Ui.Name(save, "Close.SaveAs", question.Text("saveAs"));
                    save.Click += (_, _) => { answer = "saveAs"; dialog.Hide(); };
                    panel.Children.Add(save);
                }
                ContentDialogResult result;
                asked = true;
                try { result = await dialog.ShowAsync(); } catch (Exception) { break; }
                if (result == ContentDialogResult.Primary) answer = "go";
                else if (result == ContentDialogResult.Secondary) answer = question.Text("discard").Length > 0 ? "discard" : "saveAs";
                Core.Call("closeAnswered", ("kind", kind), ("answer", answer), ("doNotAskAgain", again?.IsChecked == true));
                if (answer == "saveAs") { SaveDatabaseAs(thenClose: true); break; }
                if (answer == "cancel") break;
            }
        }
        finally { closeAsking = false; }
        // (Without a question the closing that asked goes on by itself.)
        if (closeCleared && asked) CloseAsThePersonDoes();
    }
}
