// The window of a database: one window, three modes (Ask, SQL, Terminal), as on the Mac. What it shows is
// the state of the core (the same models the Mac app's window has); what is done in it goes there as commands.
using System;
using System.Collections.Generic;
using System.IO;
using System.Linq;
using System.Runtime.InteropServices;
using System.Text.Json;
using Microsoft.UI.Input;
using Microsoft.UI.Windowing;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Automation;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Input;
using Microsoft.UI.Xaml.Media;
using Microsoft.UI.Xaml.Media.Imaging;
using Windows.ApplicationModel.DataTransfer;
using Windows.Storage.Pickers;
using Windows.System;

namespace Dux;

public sealed partial class MainWindow : Window
{
    private readonly DispatcherTimer timer = new();
    private readonly ResultGrid sqlGrid = new("sql", "Sql.Grid");
    private readonly AskPane askPane = new();
    private readonly SummaryPane summaryPane = new();
    private readonly SidebarPane sidebarPane;
    private readonly SidebarSizer sidebarSizer = new();
    private double sidebarWidth = SidebarPane.UsualWidth;
    private bool sidebarShown, sidebarDecided, summaryShown;
    private readonly TerminalPane terminal = new();
    private readonly SqlEditor editor = new();
    private readonly Splitter splitter = new();
    private double editorHeight = 240;
    private readonly IntPtr handle;
    private readonly WindowIcon windowIcon;
    private bool rendering, closed, reallyClosing;
    private string mode = "", tabsShown = "";
    private string sqlKey = "", sqlChartFor = "", textId = "";
    private readonly List<KeyboardAccelerator> editorKeys = new();
    // The load of dux itself: the bars at the status line's end and under Ask's input (LoadBars.cs).
    private readonly LoadMonitor loadMonitor;
    private readonly LoadBars sqlLoad, askLoad;

    public MainWindow(string[] arguments)
    {
        InitializeComponent();
        handle = WinRT.Interop.WindowNative.GetWindowHandle(this);
        ExtendsContentIntoTitleBar = true;
        SetTitleBar(TitleBarArea);
        Title = "dux";
        SqlGridHost.Content = sqlGrid;
        PlaceResultStrip();
        AddExecution();
        EditorHost.Content = editor;
        SplitterHost.Content = splitter;
        splitter.Moved += by => { editorHeight = Math.Max(60, EditorRow.ActualHeight + by); FitEditor(); };
        splitter.Settled += () => Core.Call("editorSet", ("editorHeight", (int)EditorRow.ActualHeight));
        // (What the status line could not show in its two lines is under the pointer.)
        SqlStatus.IsTextTrimmedChanged += (line, _) => ToolTipService.SetToolTip(line, line.IsTextTrimmed ? line.Text : null);
        SqlView.SizeChanged += (_, _) => FitEditor();
        loadMonitor = new LoadMonitor(this);
        sqlLoad = loadMonitor.Bars("Sql.Load");
        askLoad = loadMonitor.Bars("Ask.Load");
        SqlLoadHost.Content = sqlLoad.View;
        askPane.SetLoad(askLoad.View);
        AskView.Children.Add(askPane);
        askPane.OpenRequested += ChooseFile;
        SummaryHost.Children.Add(summaryPane);
        summaryPane.EditorFocusRequested += () => editor.FocusBox();
        sidebarPane = new SidebarPane(handle);
        AddSidebar();
        TerminalHost.Content = terminal;
        Placement.Restore(this, handle);
        // (The icons follow the surfaces they are on, and a change of them: WindowIcon.cs.)
        windowIcon = new WindowIcon(handle, Root, TitleIcon);
        windowIcon.Update();
        Placement.Message += message => { if (IconChoice.MayChangeTheIcon(message)) windowIcon.Changed(); };
        AddKeys();
        AddAround();
        AddExplorer();
        Root.Loaded += (_, _) => { PassModesThrough(); CaptionButtons(); windowIcon.Update(); Root.XamlRoot.Changed += (_, _) => windowIcon.Changed(); Render(); };
        Root.SizeChanged += (_, _) => PassModesThrough();
        Root.ActualThemeChanged += (_, _) => { windowIcon.Update(); sqlChartFor = ""; askPane.ThemeChanged(); summaryPane.Forget(); terminal.Changed(); CaptionButtons(); MapWindow.ThemeChanged(); Render(); };
        CaptionButtons();
        AppWindow.Closing += OnClosing;
        // (For the editor's log of what was typed: a key struck while another window is in front never arrives.)
        Activated += (_, e) => SqlEditor.Note("window " + e.WindowActivationState);

        Core.Event += OnEvent;
        arguments = WithoutUpdateArguments(arguments, out var updateFailed);
        var problem = Core.Start(arguments);
        if (problem != null)
        {
            SqlView.Visibility = Visibility.Visible;
            SqlError.Title = "dux cannot start";
            SqlError.Message = problem;
            SqlError.IsOpen = true;
            closed = true;
            return;
        }
        AddFiles();
        RestoreSidebar();
        timer.Interval = TimeSpan.FromMilliseconds(15);
        timer.Tick += (_, _) => { Core.Pump(); terminal.Paint(); };
        timer.Start();
        StartUpdates(updateFailed);
    }

    // MARK: what the core says

    private void OnEvent(JsonElement e)
    {
        // (What a grid is told goes to the grid that shows the result: the editor's, an answer's, a summary's.)
        if (ResultGrid.Route(e)) { ExplorerHeard(e); return; }
        switch (e.Text("event"))
        {
            case "state": Render(); break;
            case "editor": editor.Assist(); break;
            case "explorer": ExplorerHeard(e); break;
            case "chart": if (e.Text("target").StartsWith("ask:")) askPane.Chart(e); else ShowChart(e); break;
            case "askMapPanel": case "askMap": askPane.Map(e); break;
            case "askSource": askPane.Passage(e); break;
            case "alert": Alert(e.Text("title"), e.Text("text")); break;
            // (Saved from the question before closing: the closing goes on. The database is a file now.)
            case "saved": Render(); if (e.Flag("close")) CloseAsThePersonDoes(); break;
            case "terminal": terminal.Changed(); break;
            case "closed": reallyClosing = true; Close(); break;
        }
    }

    private void Render()
    {
        if (closed || Root.XamlRoot == null) return;
        // (The text comes with the state only when it is not the one the editor has: another tab, a file opened into this one.)
        var state = Core.Call("state", ("textHave", textId));
        rendering = true;
        try
        {
            Title = state.Text("windowTitle");
            TitleText.Text = state.Text("title");
            SubtitleText.Text = state.Text("subtitle");
            ToolTipService.SetToolTip(SubtitleText, state.Text("subtitle"));
            ShowMode(state.Text("mode"));
            RenderTabs(state);
            RenderSql(state.Part("sql")!.Value);
            // (Before Ask is shown: the line under its input is there for the bars alone, too.)
            var showsLoad = state.Part("around")?.Flag("showsLoad") ?? false;
            askPane.ShowsLoad = showsLoad;
            askPane.Show(state.Part("ask")!.Value);
            RenderSidebar(state);
            RenderAround(state);
            RenderFiles(state);
            RenderExplorer(state);
            var banner = state.Part("terminal")!.Value.Text("banner");
            TerminalBanner.Message = banner;
            TerminalBanner.IsOpen = banner.Length > 0;
            // The bars are read for while their place is in sight: the SQL view's status line, Ask's foot.
            sqlLoad.Sight(mode == "sql" && !summaryShown);
            askLoad.Sight(mode == "ask");
            loadMonitor.Setting(showsLoad);
        }
        finally { rendering = false; }
    }

    private void ShowMode(string now)
    {
        var item = now == "ask" ? ModeAsk : now == "terminal" ? ModeTerminal : ModeSql;
        if (Modes.SelectedItem != item) Modes.SelectedItem = item;
        if (now == mode) return;
        mode = now;
        AskView.Visibility = now == "ask" ? Visibility.Visible : Visibility.Collapsed;
        SqlView.Visibility = now == "sql" ? Visibility.Visible : Visibility.Collapsed;
        TerminalView.Visibility = now == "terminal" ? Visibility.Visible : Visibility.Collapsed;
        // (In the terminal every key but the modes' is the client's.)
        foreach (var key in editorKeys) key.IsEnabled = now != "terminal";
        if (now == "ask") askPane.FocusInput();
        else if (now == "sql") editor.FocusBox();
        else { terminal.Changed(); terminal.Focus(FocusState.Programmatic); }
    }

    private void RenderTabs(JsonElement state)
    {
        var tabs = state.Part("tabs")!.Value.EnumerateArray().ToList();
        var summary = state.Part("summary");
        var signature = string.Join("\u001f", tabs.Select(t => t.Text("id") + "\u001e" + t.Text("title"))) + "\u001f" + (summary?.Text("name") ?? "");
        if (signature != tabsShown)
        {
            tabsShown = signature;
            Tabs.TabItems.Clear();
            foreach (var tab in tabs)
            {
                var item = new TabViewItem { Header = tab.Text("title"), IsClosable = tabs.Count > 1, IconSource = new SymbolIconSource { Symbol = Symbol.Document } };
                AutomationProperties.SetName(item, tab.Text("title"));
                Tabs.TabItems.Add(item);
            }
            if (summary is JsonElement of)
            {
                // The one transient tab: the summary of the table or view that was clicked last.
                var item = new TabViewItem { Header = new TextBlock { Text = of.Text("name"), FontStyle = Windows.UI.Text.FontStyle.Italic }, IsClosable = true, IconSource = new FontIconSource { Glyph = of.Text("kind") == "view" ? "\uE890" : "\uF0E2" } };
                AutomationProperties.SetName(item, of.Text("label"));
                AutomationProperties.SetAutomationId(item, "Sql.Tabs.Summary");
                ToolTipService.SetToolTip(item, of.Text("tooltip"));
                Tabs.TabItems.Add(item);
            }
        }
        summaryShown = summary != null && summary.Value.Flag("selected");
        foreach (var child in ((Grid)SummaryHost.Parent).Children.OfType<FrameworkElement>())
            child.Visibility = ReferenceEquals(child, SummaryHost) == summaryShown ? Visibility.Visible : Visibility.Collapsed;
        if (summaryShown) { summaryPane.Show(summary!.Value); if (Tabs.SelectedIndex != tabs.Count) Tabs.SelectedIndex = tabs.Count; return; }
        var selected = state.Number("selected");
        if (Tabs.SelectedIndex != selected && selected < Tabs.TabItems.Count) Tabs.SelectedIndex = selected;
        // The editor's text is the person's; it is replaced when another tab is shown, or when the text was changed behind it (a file opened into the tab).
        if (state.Part("text") != null) editor.Show(state.Text("tabId"), state.Text("text"));
        textId = state.Text("textId");
        var settings = state.Part("editor")!.Value;
        editor.Settings(settings);
        if (settings.Number("editorHeight") > 0 && Math.Abs(settings.Number("editorHeight") - editorHeight) >= 1) { editorHeight = settings.Number("editorHeight"); FitEditor(); }
    }

    private void RenderSql(JsonElement sql)
    {
        var running = sql.Flag("running");
        RunText.Text = running ? "Cancel" : "Run";
        RunAllButton.IsEnabled = !running;
        RunIcon.Glyph = running ? "\uE71A" : "\uE768";
        AutomationProperties.SetName(RunButton, running ? "Cancel" : "Run");
        SqlStatus.Text = sql.Text("status");
        editor.Preview(sql.Part("preview"));
        // A query reads a remote file, and remote previews ask first: the bar that asks.
        var asks = running ? "" : sql.Text("consent");
        SqlConsentText.Text = asks;
        SqlConsentBar.Visibility = asks.Length > 0 ? Visibility.Visible : Visibility.Collapsed;
        // Statements above the one that is previewed have not been run: a button runs them.
        var pending = running ? "" : sql.Text("pendingRun");
        RunPendingButton.Content = pending;
        RunPendingButton.Visibility = pending.Length > 0 ? Visibility.Visible : Visibility.Collapsed;
        var live = Core.Call("state").Part("editor")!.Value.Flag("livePreview");
        if (LiveToggle.IsChecked != live) LiveToggle.IsChecked = live;
        ToolTipService.SetToolTip(LiveToggle, live ? "Live Preview is on: queries are previewed as you type (Ctrl+Shift+L)" : "Live Preview is off: queries run with Ctrl+Enter only (Ctrl+Shift+L)");
        // (While a newer text is previewed, or it is wrong, the last result stays, dimmed.)
        sqlGrid.Opacity = sql.Flag("dimmed") ? 0.55 : 1;
        var body = sql.Text("body");
        var result = body == "grid" ? sql.Part("result") : null;
        sqlGrid.Show(result);
        SqlChartToggle.IsEnabled = result != null;
        var chart = result != null && SqlChartToggle.IsChecked == true;
        sqlGrid.Visibility = result != null && !chart ? Visibility.Visible : Visibility.Collapsed;
        SqlChart.Visibility = chart ? Visibility.Visible : Visibility.Collapsed;
        SqlError.IsOpen = body == "error";
        if (body == "error") { SqlError.Title = sql.Text("errorTitle"); SqlError.Message = sql.Text("message"); }
        SqlMessage.Text = body is "empty" or "message" or "running" ? sql.Text("message") : chart ? sqlChartNote : "";
        // (With nothing to say it is not there: a text that can be selected takes the pointer over all of its place, above the grid.)
        SqlMessage.Visibility = SqlMessage.Text.Length > 0 ? Visibility.Visible : Visibility.Collapsed;
        sqlKey = result?.Text("key") ?? "";
        RenderResultStrip();
        if (chart) RequestChart("sql", sqlKey, SqlResultArea, ref sqlChartFor); else sqlChartFor = "";
        RenderExecution(sql);
    }

    private string sqlChartNote = "";

    private static Brush Brush(string name) => (Brush)Application.Current.Resources[name];

    // MARK: charts

    private void RequestChart(string target, string key, FrameworkElement area, ref string askedFor)
    {
        if (area.ActualWidth < 60 || area.ActualHeight < 60) return;
        var dark = Root.ActualTheme == ElementTheme.Dark;
        var wanted = $"{key}|{(int)area.ActualWidth}x{(int)area.ActualHeight}|{dark}";
        if (wanted == askedFor) return;
        askedFor = wanted;
        Core.Call("chart", ("target", target), ("width", (int)area.ActualWidth - 24), ("height", (int)area.ActualHeight - 16),
                  ("scale", Root.XamlRoot.RasterizationScale), ("dark", dark));
    }

    private void ShowChart(JsonElement e)
    {
        var image = SqlChart;
        var file = e.Text("file");
        var note = e.Text("note");
        if (file.Length > 0)
        {
            var bitmap = new BitmapImage();
            using (var stream = File.OpenRead(file)) bitmap.SetSource(stream.AsRandomAccessStream());
            image.Source = bitmap;
            image.Stretch = Stretch.Fill;
            // The picture at its own size; smaller, in proportion, where the place for it is smaller than the chart can be.
            var area = SqlResultArea;
            double width = e.Part("width")?.GetDouble() ?? 0, height = e.Part("height")?.GetDouble() ?? 0;
            if (width > 0 && height > 0)
            {
                var fit = Math.Min(1, Math.Min((area.ActualWidth - 24) / width, (area.ActualHeight - 16) / height));
                if (fit > 0) { width *= fit; height *= fit; }
                image.Width = width; image.Height = height;
            }
            image.Margin = new Thickness(12, 8, 12, 8);
            AutomationProperties.SetName(image, e.Text("summary"));
            try { File.Delete(file); } catch (IOException) { }
        }
        else image.Source = null;
        sqlChartNote = note;
        if (SqlChartToggle.IsChecked == true) { SqlMessage.Text = note; SqlMessage.Visibility = note.Length > 0 ? Visibility.Visible : Visibility.Collapsed; }
    }

    private void OnSqlChartToggled(object sender, RoutedEventArgs e) { sqlChartFor = ""; Render(); }
    private void OnSqlResultResized(object sender, SizeChangedEventArgs e) { if (SqlChartToggle.IsChecked == true) Render(); }

    // MARK: what is done in the window

    // The commands of the editor (SqlEditor.cs has their keys): Run and Run All, Cancel, Format SQL and when it formats by itself.
    private void OnRun(object sender, RoutedEventArgs e) { if (RunText.Text == "Cancel") Core.Call("cancel"); else editor.Run(false); editor.FocusBox(); }
    private void OnRunAll(object sender, RoutedEventArgs e) { editor.Run(true); editor.FocusBox(); }
    private void OnRunPending(object sender, RoutedEventArgs e) { Core.Call("runPending"); editor.FocusBox(); }
    private void OnConsentAllow(object sender, RoutedEventArgs e) { Core.Call("remoteConsent", ("allow", true)); editor.FocusBox(); }
    private void OnConsentNotNow(object sender, RoutedEventArgs e) { Core.Call("remoteConsent", ("allow", false)); editor.FocusBox(); }
    private void OnLivePreview(object sender, RoutedEventArgs e) { Core.Call("editorSet", ("livePreview", LiveToggle.IsChecked == true)); editor.FocusBox(); }
    private void OnFormat(object sender, RoutedEventArgs e) { editor.Format(false); editor.FocusBox(); }
    private void OnFormatAll(object sender, RoutedEventArgs e) { editor.Format(true); editor.FocusBox(); }
    private void OnAutoFormat(object sender, RoutedEventArgs e) { Core.Call("editorSet", ("autoFormat", (string)((FrameworkElement)sender).Tag)); editor.FocusBox(); }
    private void OnFormatPasted(object sender, RoutedEventArgs e) { Core.Call("editorSet", ("formatOnPaste", FormatPasted.IsChecked)); editor.FocusBox(); }
    private void OnClosePairs(object sender, RoutedEventArgs e) { Core.Call("editorSet", ("autoClose", ClosePairs.IsChecked)); editor.FocusBox(); }

    private void OnFormatMenuOpening(object sender, object e)
    {
        var settings = Core.Call("state").Part("editor")!.Value;
        var mode = settings.Text("autoFormat");
        foreach (var item in new[] { FormatTyping, FormatEnd, FormatRun, FormatNever }) item.IsChecked = (string)item.Tag == mode;
        FormatPasted.IsChecked = settings.Flag("formatOnPaste");
        ClosePairs.IsChecked = settings.Flag("autoClose");
    }

    private void OnAddTab(TabView sender, object args) { Core.Call("newTab"); editor.FocusBox(); }
    private bool IsSummaryTab(object? tab) => tab is TabViewItem item && AutomationProperties.GetAutomationId(item) == "Sql.Tabs.Summary";
    private void OnCloseTab(TabView sender, TabViewTabCloseRequestedEventArgs args)
    {
        if (IsSummaryTab(args.Tab)) Core.Call("summaryClose"); else Core.Call("closeTab", ("index", sender.TabItems.IndexOf(args.Tab)));
    }
    private void OnTabSelected(object sender, SelectionChangedEventArgs e)
    {
        if (rendering || Tabs.SelectedIndex < 0) return;
        if (IsSummaryTab(Tabs.SelectedItem)) Core.Call("summarySelect"); else Core.Call("selectTab", ("index", Tabs.SelectedIndex));
    }

    private async void OnModeSelected(SelectorBar sender, SelectorBarSelectionChangedEventArgs args)
    {
        if (rendering || closed) return;
        var target = sender.SelectedItem == ModeAsk ? "ask" : sender.SelectedItem == ModeTerminal ? "terminal" : "sql";
        if (target == mode) return;
        var question = Core.Call("modeQuestion", ("to", target));
        if (question.Text("title").Length > 0)
        {
            var dialog = new ContentDialog
            {
                XamlRoot = Root.XamlRoot, Title = question.Text("title"), Content = new TextBlock { Text = question.Text("text"), TextWrapping = TextWrapping.Wrap },
                PrimaryButtonText = question.Text("confirm"), CloseButtonText = "Cancel", DefaultButton = ContentDialogButton.Close,
            };
            if (await dialog.ShowAsync() != ContentDialogResult.Primary) { Render(); return; }
        }
        Core.Call("switchMode", ("to", target));
    }

    private void SwitchTo(string target)
    {
        Modes.SelectedItem = target == "ask" ? ModeAsk : target == "terminal" ? ModeTerminal : ModeSql;
    }

    private async void ChooseFile()
    {
        var picker = new FileOpenPicker { SuggestedStartLocation = PickerLocationId.DocumentsLibrary };
        WinRT.Interop.InitializeWithWindow.Initialize(picker, handle);
        picker.FileTypeFilter.Add("*");
        var files = await picker.PickMultipleFilesAsync();
        if (files.Count > 0) Core.Call("open", ("paths", files.Select(f => f.Path).ToArray()));
    }

    private void OnDragOver(object sender, DragEventArgs e)
    {
        if (!e.DataView.Contains(StandardDataFormats.StorageItems)) return;
        e.AcceptedOperation = DataPackageOperation.Copy;
        e.DragUIOverride.Caption = "Open in dux";
        askPane.SetDropTarget(true);
    }

    private async void OnDrop(object sender, DragEventArgs e)
    {
        askPane.SetDropTarget(false);
        if (!e.DataView.Contains(StandardDataFormats.StorageItems)) return;
        var items = await e.DataView.GetStorageItemsAsync();
        if (items.Count > 0) Core.Call("open", ("paths", items.Select(i => i.Path).ToArray()));
    }

    private void AddKeys()
    {
        void Key(VirtualKey key, VirtualKeyModifiers modifiers, Action action, bool editorOnly = true)
        {
            var accelerator = new KeyboardAccelerator { Key = key, Modifiers = modifiers };
            accelerator.Invoked += (_, args) => { action(); args.Handled = true; };
            Root.KeyboardAccelerators.Add(accelerator);
            if (editorOnly) editorKeys.Add(accelerator);
        }
        Key(VirtualKey.Number1, VirtualKeyModifiers.Control, () => SwitchTo("ask"), false);
        Key(VirtualKey.Number2, VirtualKeyModifiers.Control, () => SwitchTo("sql"), false);
        Key(VirtualKey.Number3, VirtualKeyModifiers.Control, () => SwitchTo("terminal"), false);
        Key(VirtualKey.T, VirtualKeyModifiers.Control, () => Do("file.newTab"), false);
        Key(VirtualKey.W, VirtualKeyModifiers.Control, () => { if (mode == "sql") Core.Call(summaryShown ? "summaryClose" : "closeTab"); });
        Key(VirtualKey.B, VirtualKeyModifiers.Control, () => Core.Call("sidebarToggle"));
        Key(VirtualKey.O, VirtualKeyModifiers.Control, ChooseFile);
        Key(VirtualKey.N, VirtualKeyModifiers.Control, () => Core.Call("newWindow"));
        Key(VirtualKey.F6, VirtualKeyModifiers.None, () =>
        {
            // Between the panes of the mode: the editor and its result; the question and the conversation's result.
            // With the sidebar in sight it is one of them: the sidebar, the editor (the question), the result.
            var focus = FocusManager.GetFocusedElement(Root.XamlRoot);
            if (sidebarShown && sidebarPane.HasFocus) { if (mode == "ask") askPane.FocusInput(); else if (summaryShown) summaryPane.Focus(FocusState.Keyboard); else editor.Box.Focus(FocusState.Keyboard); }
            else if (mode == "sql")
            {
                if (ReferenceEquals(focus, editor.Box) && !summaryShown) sqlGrid.Focus(FocusState.Keyboard);
                else if (sidebarShown) sidebarPane.FocusTree();
                else editor.Box.Focus(FocusState.Keyboard);
            }
            else if (mode == "ask")
            {
                if (askPane.InputHasFocus) { if (!askPane.FocusResult() && sidebarShown) sidebarPane.FocusTree(); }
                else if (sidebarShown) sidebarPane.FocusTree();
                else askPane.FocusInput();
            }
        });
        Root.KeyboardAcceleratorPlacementMode = KeyboardAcceleratorPlacementMode.Hidden;
    }

    // MARK: the window itself

    /// <summary>The editor as high as it was left, and never so high that its result has no room.</summary>
    private void FitEditor()
    {
        var room = SqlView.ActualHeight - 150;
        if (room <= 0) return;
        EditorRow.Height = new GridLength(Math.Max(60, Math.Min(editorHeight, room * 0.7)));
    }

    /// <summary>The buttons of the window's corner are drawn by the system, in the colours it is given: the theme's.</summary>
    private void CaptionButtons()
    {
        var dark = Root.ActualTheme == ElementTheme.Dark;
        var bar = AppWindow.TitleBar;
        var ink = dark ? Microsoft.UI.Colors.White : Microsoft.UI.Colors.Black;
        bar.ButtonForegroundColor = ink;
        bar.ButtonHoverForegroundColor = ink;
        bar.ButtonPressedForegroundColor = ink;
        bar.ButtonInactiveForegroundColor = dark ? Windows.UI.Color.FromArgb(255, 0x9A, 0x9A, 0x9A) : Windows.UI.Color.FromArgb(255, 0x6E, 0x6E, 0x6E);
        bar.ButtonBackgroundColor = Microsoft.UI.Colors.Transparent;
        bar.ButtonInactiveBackgroundColor = Microsoft.UI.Colors.Transparent;
        bar.ButtonHoverBackgroundColor = dark ? Windows.UI.Color.FromArgb(0x26, 255, 255, 255) : Windows.UI.Color.FromArgb(0x1A, 0, 0, 0);
        bar.ButtonPressedBackgroundColor = dark ? Windows.UI.Color.FromArgb(0x1A, 255, 255, 255) : Windows.UI.Color.FromArgb(0x10, 0, 0, 0);
    }

    /// <summary>The mode switch and the "More" button sit in the title bar: clicks on them are their own, not the title bar's.</summary>
    private void PassModesThrough()
    {
        if (Root.XamlRoot == null || Modes.ActualWidth == 0) return;
        var scale = Root.XamlRoot.RasterizationScale;
        // (The window's own buttons are at the right end; "More" stands beside them.)
        MoreButton.Margin = new Thickness(0, 0, AppWindow.TitleBar.RightInset / scale + 8, 0);
        MoreButton.UpdateLayout();
        Windows.Graphics.RectInt32 Rect(FrameworkElement element)
        {
            var origin = element.TransformToVisual(null).TransformPoint(new Windows.Foundation.Point(0, 0));
            return new Windows.Graphics.RectInt32((int)(origin.X * scale), (int)(origin.Y * scale), (int)(element.ActualWidth * scale), (int)(element.ActualHeight * scale));
        }
        // (And the sidebar's button, which sits there as well.)
        InputNonClientPointerSource.GetForWindowId(AppWindow.Id).SetRegionRects(NonClientRegionKind.Passthrough, new[] { Rect(Modes), Rect(SidebarToggle), Rect(MoreButton) });
    }

    private void OnClosing(AppWindow sender, AppWindowClosingEventArgs args)
    {
        if (reallyClosing || closed) return;
        // (While DuckDB runs in the terminal, the person is asked first: MainWindow.Around.cs.)
        if (AsksBeforeClosing()) { args.Cancel = true; return; }
        // The database is closed and the model's helper stopped first; the core says when that is done.
        args.Cancel = true;
        closed = true;
        loadMonitor.End();
        Placement.Save(this, handle);
        foreach (var map in System.Linq.Enumerable.ToList(MapWindow.Open)) map.Close();
        SidebarPane.Save(sidebarWidth, sidebarDecided, !sidebarShown);
        TellPlace(true);
        AppWindow.Hide();
        Core.Call("close");
    }
}
