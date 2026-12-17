// The window's part of what is around the three modes: the menu and its keys, the pages (Settings, Help), About,
// the list of models, the appearance, and the question before closing. A WinUI window has no menu bar; the
// commands of the Mac's menu bar are in one menu here, behind the button with the three dots in the title bar
// (F10), in the Mac's menus as menus inside it, and each has the key that is usual on Windows. Which commands
// there are, where they stand and what their keys are is the core's to say (Workbench's AppCommands); this file
// has what each of them does in this window.
using System;
using System.Collections.Generic;
using System.Linq;
using System.Text.Json;
using Microsoft.UI.Windowing;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Automation;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Input;
using Windows.Storage.Pickers;
using Windows.System;

namespace Dux;

public sealed partial class MainWindow
{
    private FrameworkElement? page;
    private string pageMode = "";
    private TextBox? lastText;
    private ModelsList? modelsShown;
    private Action? aboutThemed;
    private bool aroundKeys;
    [System.Runtime.InteropServices.DllImport("user32.dll")] private static extern bool PostMessage(IntPtr window, uint message, IntPtr w, IntPtr l);

    /// <summary>Closes the window as its own button does (the question before closing, the core's end).</summary>
    private void CloseAsThePersonDoes() => PostMessage(handle, 0x0010, IntPtr.Zero, IntPtr.Zero);
    private string appearance = "";

    private void AddAround()
    {
        // (The button and its menu are made in MainWindow.xaml, with the updater's commands in it; the menu is
        // filled anew whenever it opens, and those commands then stand in the dux menu, where the Mac has them.)
        var menu = (MenuFlyout)MoreButton.Flyout;
        updateItems = menu.Items.Where(item => item is not MenuFlyoutSeparator).ToList();
        menu.Opening += (_, _) => FillMenu(menu);
        // (The keyboard is in the menu when it opens, whatever opened it: the arrows work at once.)
        menu.Opened += (_, _) => (menu.Items.FirstOrDefault() as Control)?.Focus(FocusState.Keyboard);
        var open = new KeyboardAccelerator { Key = VirtualKey.F10 };
        open.Invoked += (_, args) => { if (menu.IsOpen) menu.Hide(); else menu.ShowAt(MoreButton); args.Handled = true; };
        Root.KeyboardAccelerators.Add(open);
        // (A key that is a mark and not a letter, the comma of Ctrl+, and Ctrl+Tab, which a text box would take:
        // the window listens for them here, before the control that has the keyboard.)
        Root.PreviewKeyDown += (_, e) =>
        {
            if (((int)e.Key < 186 && e.Key != VirtualKey.Tab) || marks.Count == 0) return;
            bool Down(VirtualKey key) => Microsoft.UI.Input.InputKeyboardSource.GetKeyStateForCurrentThread(key).HasFlag(Windows.UI.Core.CoreVirtualKeyStates.Down);
            var held = (Down(VirtualKey.Control) ? VirtualKeyModifiers.Control : 0) | (Down(VirtualKey.Shift) ? VirtualKeyModifiers.Shift : 0) | (Down(VirtualKey.Menu) ? VirtualKeyModifiers.Menu : 0);
            if (!marks.TryGetValue((e.Key, held), out var id)) return;
            e.Handled = true;
            Do(id);
        };
        // (What a dialog shows was given the brushes of the theme it was made in, and a dialog's parts do not hear
        // of another theme: the window tells them, a moment later, when the app's brushes are the new ones.)
        Root.ActualThemeChanged += (_, _) => DispatcherQueue.TryEnqueue(Microsoft.UI.Dispatching.DispatcherQueuePriority.Low, () => { modelsShown?.ThemeChanged(); aboutThemed?.Invoke(); });
        // (Edit's commands act on the text box that had the keyboard before the menu took it.)
        Root.GotFocus += (_, e) => { if (e.OriginalSource is TextBox box) lastText = box; };
        PageHost.KeyDown += (_, e) =>
        {
            if (e.Key == VirtualKey.Escape && !e.Handled && page is IPage shown && shown.Escape()) { ClosePage(); e.Handled = true; }
        };
    }

    private JsonElement MenuState() => Core.Call("menu");
    private readonly Dictionary<(VirtualKey, VirtualKeyModifiers), string> marks = new();

    private void AddKeysOf(JsonElement menu)
    {
        foreach (var item in menu.Part("items")?.EnumerateArray().ToList() ?? new List<JsonElement>())
        {
            if (item.Part("items") != null) { AddKeysOf(item); continue; }
            if (!item.Flag("listens")) continue;
            var id = item.Text("id");
            foreach (var key in item.Part("keys")!.Value.EnumerateArray())
            {
                if (Accelerator(key.GetString() ?? "") is not KeyboardAccelerator accelerator) continue;
                // (A mark is no key for an accelerator, and Tab is the text box's before it is an accelerator's.)
                if ((int)accelerator.Key >= 186 || accelerator.Key == VirtualKey.Tab) { marks[(accelerator.Key, accelerator.Modifiers)] = id; continue; }
                accelerator.Invoked += (_, args) =>
                {
                    // (Over a page, Alt+Left is the page's way back, not the result before this one; of two that
                    // listen for one key only the first is asked, so the way back is gone here.)
                    if (page != null && id is "query.older" or "query.newer" or "query.latest")
                    {
                        if (id == "query.older") { ClosePage(); args.Handled = true; }
                        return;
                    }
                    // (In the terminal the keys of the Query menu are the client's: Ctrl+D ends its input.)
                    if (mode == "terminal" && id.StartsWith("query.")) return;
                    Do(id);
                    args.Handled = true;
                };
                Root.KeyboardAccelerators.Add(accelerator);
            }
        }
    }

    /// <summary>"Ctrl+Shift+T" as a key the window listens for; null for one it does not know.</summary>
    private static KeyboardAccelerator? Accelerator(string keys)
    {
        var modifiers = VirtualKeyModifiers.None;
        var parts = keys.Split('+');
        // ("Ctrl++" would be Ctrl and the plus key: the list writes that one "Ctrl+Plus".)
        foreach (var part in parts.Take(parts.Length - 1))
        {
            modifiers |= part switch { "Ctrl" => VirtualKeyModifiers.Control, "Shift" => VirtualKeyModifiers.Shift, "Alt" => VirtualKeyModifiers.Menu, _ => VirtualKeyModifiers.None };
        }
        var name = parts[^1];
        VirtualKey key;
        if (name.Length == 1 && char.IsLetterOrDigit(name[0])) key = (VirtualKey)char.ToUpperInvariant(name[0]);
        else if (name == ",") key = (VirtualKey)188;
        else if (name == "Tab") key = VirtualKey.Tab;
        else if (name is "Left" or "Right" or "Home") key = name == "Left" ? VirtualKey.Left : name == "Right" ? VirtualKey.Right : VirtualKey.Home;
        else if (name.Length >= 2 && name[0] == 'F' && int.TryParse(name[1..], out var number) && number >= 1 && number <= 12) key = VirtualKey.F1 + (number - 1);
        else return null;
        return new KeyboardAccelerator { Key = key, Modifiers = modifiers };
    }

    // MARK: the menu

    /// <summary>The updater's commands (MainWindow.Updates.cs keeps them as they are to be). They are made in
    /// MainWindow.xaml and stand in the dux menu, where the Mac has them.</summary>
    private List<MenuFlyoutItemBase> updateItems = new();
    /// <summary>The menus inside the menu, by their titles. They are made once: an element that was shown cannot
    /// be put into another menu, so the menus stay, the updater's commands stay in theirs, and only the other
    /// commands are made anew whenever the menu opens.</summary>
    private readonly Dictionary<string, MenuFlyoutSubItem> menus = new();

    private void FillMenu(MenuFlyout menu)
    {
        var state = MenuState();
        var ticked = state.Part("checked")?.EnumerateArray().Select(c => c.GetString()).ToHashSet() ?? new HashSet<string?>();
        var grey = state.Part("disabled")?.EnumerateArray().Select(c => c.GetString()).ToHashSet() ?? new HashSet<string?>();
        var titles = state.Part("titles");
        if (menus.Count == 0) menu.Items.Clear();
        void Fill(IList<MenuFlyoutItemBase> into, JsonElement items)
        {
            for (var i = into.Count - 1; i >= 0; i--) { if (!updateItems.Contains(into[i])) into.RemoveAt(i); }
            var at = 0;
            foreach (var item in items.EnumerateArray())
            {
                if (item.Flag("group") && at > 0) into.Insert(at++, new MenuFlyoutSeparator());
                if (item.Part("items") is JsonElement inside)
                {
                    var sub = new MenuFlyoutSubItem { Text = item.Text("title") };
                    Ui.Name(sub, "Menu." + item.Text("title"), item.Text("title"));
                    Fill(sub.Items, inside);
                    into.Insert(at++, sub);
                    continue;
                }
                var id = item.Text("id");
                if (id == "file.openRecent")
                {
                    var recent = new MenuFlyoutSubItem { Text = item.Text("title"), IsEnabled = !grey.Contains(id) && page == null };
                    Ui.Name(recent, "Menu." + id, item.Text("title"));
                    FillRecent(recent, state);
                    into.Insert(at++, recent);
                    continue;
                }
                if (id == "app.updates")
                {
                    // Check for Updates…, whether to check by itself, why not, and the version: the updater's own.
                    if (updateItems.Count > 0 && !into.Contains(updateItems[0])) { foreach (var own in updateItems) into.Insert(at++, own); }
                    else at += updateItems.Count;
                    continue;
                }
                var title = titles?.Text(id) is { Length: > 0 } now ? now : item.Text("title");
                // (A command that is on or off shows which: the appearance, the mode, the query log.)
                var ticks = id.StartsWith("view.appearance.") || id is "view.ask" or "view.editor" or "view.terminal" or "view.hideQueryLog" or "query.livePreview";
                MenuFlyoutItem entry = ticks ? new ToggleMenuFlyoutItem { IsChecked = ticked.Contains(id) } : new MenuFlyoutItem();
                entry.Text = title;
                entry.IsEnabled = !grey.Contains(id) && (page == null || WorksOverPage(id));
                // (As on the Mac: there has to be a selection to use.)
                if (id == "edit.useSelection" && !editor.HasSelectionForFind) entry.IsEnabled = false;
                var keys = string.Join(", ", item.Part("keys")!.Value.EnumerateArray().Select(k => k.GetString()));
                if (keys.Length > 0) entry.KeyboardAcceleratorTextOverride = keys;
                Ui.Name(entry, "Menu." + id, title);
                // (After the menu has closed: a dialog that opens while the menu is still closing is in its way.)
                entry.Click += (_, _) => DispatcherQueue.TryEnqueue(() => Do(id));
                into.Insert(at++, entry);
            }
        }
        foreach (var top in state.Part("menus")!.Value.EnumerateArray())
        {
            var name = top.Text("title");
            if (!menus.TryGetValue(name, out var sub))
            {
                sub = new MenuFlyoutSubItem { Text = name };
                Ui.Name(sub, "Menu." + name, name);
                menus[name] = sub;
                menu.Items.Add(sub);
            }
            Fill(sub.Items, top.Part("items")!.Value);
        }
    }

    /// <summary>While Settings or the help is in front, the commands of the modes behind it rest.</summary>
    private static bool WorksOverPage(string id) =>
        id.StartsWith("app.") || id.StartsWith("help.") || id.StartsWith("duckdb.") || id.StartsWith("view.appearance.") || id is "view.fullScreen" or "file.closeWindow" or "file.newWindow" or "file.newTerminalWindow";

    /// <summary>A command of the menu, by its name in the list of commands (Workbench's AppCommands).</summary>
    internal void Do(string id)
    {
        if (closed) return;
        if (page != null && !WorksOverPage(id)) return;
        if (mode == "terminal" && (id.StartsWith("query.") || id.StartsWith("edit.find") || id == "edit.replace")) return;
        var box = lastText;
        switch (id)
        {
            case "app.about": ShowAbout(); break;
            case "app.settings": ShowSettings(); break;
            case "file.newWindow": Core.Call("newWindow"); break;
            case "file.newTab":
                if (mode == "terminal") break;
                Core.Call("command", ("id", id));
                if (mode == "ask") askPane.FocusInput(); else editor.FocusBox();
                break;
            case "file.newTerminalWindow": case "file.reopenTab": case "view.hideQueryLog": case "query.nextTab": case "query.previousTab": case "query.livePreview":
            case "query.keep": case "query.older": case "query.newer": case "query.latest": case "query.clearResults": case "query.clearAll":
                Core.Call("command", ("id", id));
                break;
            case "file.open": ChooseFile(); break;
            case "file.newDatabaseFile": NewDatabaseFile(); break;
            case "file.saveAs": case "file.save":
                // (As on the Mac: Save Database… is for a database that has no file; one that has is saved as it goes.)
                if (id == "file.save" && !Core.Call("state").Part("files")!.Value.Flag("isScratch")) break;
                SaveDatabaseAs();
                break;
            case "file.reopenWindow": Core.Call("reopenWindow"); break;
            case "file.reopenSession": Core.Call("reopenSession"); break;
            case "file.attach": sidebarPane.Attach(Core.Call("sidebarAction", ("id", "attach"))); break;
            case "file.closeTab": if (mode == "sql") Core.Call(summaryShown ? "summaryClose" : "closeTab"); break;
            case "file.closeWindow": CloseAsThePersonDoes(); break;
            case "edit.undo": if (box != null && box.CanUndo) box.Undo(); box?.Focus(FocusState.Programmatic); break;
            case "edit.redo": if (box != null && box.CanRedo) box.Redo(); box?.Focus(FocusState.Programmatic); break;
            case "edit.cut": box?.CutSelectionToClipboard(); box?.Focus(FocusState.Programmatic); break;
            case "edit.copy": box?.CopySelectionToClipboard(); box?.Focus(FocusState.Programmatic); break;
            case "edit.paste": box?.Focus(FocusState.Programmatic); box?.PasteFromClipboard(); break;
            case "edit.delete": if (box != null && box.SelectionLength > 0 && !box.IsReadOnly) box.SelectedText = ""; box?.Focus(FocusState.Programmatic); break;
            case "edit.selectAll": box?.Focus(FocusState.Programmatic); box?.SelectAll(); break;
            case "edit.find": if (mode == "sql") editor.OpenFind(false); break;
            case "edit.replace": if (mode == "sql") editor.OpenFind(true); break;
            case "edit.useSelection": if (mode == "sql") { editor.UseSelectionForFind(); editor.FocusBox(); } break;
            case "view.clear": if (mode == "terminal") terminal.Clear(); break;
            case "query.run": if (RunText.Text != "Cancel") editor.Run(false); editor.FocusBox(); break;
            case "query.runAll": if (RunText.Text != "Cancel") editor.Run(true); editor.FocusBox(); break;
            case "query.cancel": Core.Call("cancel"); break;
            case "query.format": editor.Format(false); editor.FocusBox(); break;
            case "query.formatAll": editor.Format(true); editor.FocusBox(); break;
            case "query.selectStatement": SelectStatement(); break;
            case "query.rename": if (mode == "sql") { editor.FocusBox(); editor.Rename(); } break;
            case "query.definition": if (mode == "sql") { editor.FocusBox(); editor.GoToDefinition(); } break;
            case "query.applyFix": if (mode == "sql") { editor.FocusBox(); editor.ApplyFix(); } break;
            case "query.renameTab": RenameTab(); break;
            case "view.ask": SwitchTo("ask"); break;
            case "view.editor": SwitchTo("sql"); break;
            case "view.terminal": SwitchTo("terminal"); break;
            case "view.sidebar": Core.Call("sidebarToggle"); break;
            case "view.columnExplorer": ToggleExplorer(); break;
            case "view.bigger": case "view.smaller": case "view.defaultSize":
                var size = Core.Call("state").Part("editor")!.Value.Number("fontSize");
                editor.SetFontSize(id == "view.bigger" ? size + 1 : id == "view.smaller" ? size - 1 : 0);
                break;
            case "view.appearance.system": case "view.appearance.light": case "view.appearance.dark":
                Core.Call("settingSet", ("key", "Appearance"), ("value", id[(id.LastIndexOf('.') + 1)..]));
                (page as SettingsPage)?.Refresh();
                break;
            case "view.fullScreen":
                AppWindow.SetPresenter(AppWindow.Presenter.Kind == AppWindowPresenterKind.FullScreen ? AppWindowPresenterKind.Default : AppWindowPresenterKind.FullScreen);
                break;
            case "duckdb.documentation": Browse("https://duckdb.org/docs/stable/"); break;
            case "duckdb.models": ShowModels(); break;
            case "help.help": ShowHelp(""); break;
            case "help.client": Browse("https://duckdb.org/docs/stable/clients/cli/overview"); break;
        }
    }

    internal static async void Browse(string address)
    {
        if (!address.StartsWith("https://")) return;
        // (A scene that works the window by its keys opens no browser on the desktop it shares: the address is written down.)
        if (Environment.GetEnvironmentVariable("DUX_NO_BROWSER") is { Length: > 0 }) { App.Say("browse: " + address); return; }
        try { await Launcher.LaunchUriAsync(new Uri(address)); } catch (Exception) { }
    }

    /// <summary>The statement the cursor is in becomes the selection.</summary>
    private void SelectStatement()
    {
        if (mode != "sql" || summaryShown) return;
        var answer = Core.Call("editorView", ("from", 0), ("count", 0), ("start", editor.Box.SelectionStart), ("length", editor.Box.SelectionLength));
        editor.FocusBox();
        if (answer.Part("statement") is not JsonElement statement || statement.GetArrayLength() < 2) return;
        editor.Box.Select(statement[0].GetInt32(), statement[1].GetInt32());
    }

    private async void RenameTab()
    {
        // (With a conversation in front the command is "Rename Conversation…", as on the Mac.)
        if (mode == "ask") { askPane.RenameConversation(); return; }
        if (mode != "sql" || summaryShown) return;
        var state = Core.Call("state");
        var tabs = state.Part("tabs")!.Value.EnumerateArray().ToList();
        var index = state.Number("selected");
        if (index < 0 || index >= tabs.Count) return;
        var name = new TextBox { Text = tabs[index].Text("title"), SelectionStart = 0 };
        Ui.Name(name, "Rename.Name", "Name of the query tab");
        name.Loaded += (_, _) => { name.Focus(FocusState.Programmatic); name.SelectAll(); };
        var dialog = new ContentDialog { XamlRoot = Root.XamlRoot, RequestedTheme = Ui.Theme, Title = "Rename Query Tab", Content = name, PrimaryButtonText = "Rename", CloseButtonText = "Cancel", DefaultButton = ContentDialogButton.Primary };
        ContentDialogResult answer;
        try { answer = await dialog.ShowAsync(); } catch (Exception) { return; }
        if (answer == ContentDialogResult.Primary) Core.Call("command", ("id", "query.renameTab"), ("title", name.Text));
        editor.FocusBox();
    }

    // MARK: what follows the state

    private void RenderAround(JsonElement state)
    {
        var around = state.Part("around");
        // The keys the menu has to listen for itself (the others are the editor's, the text box's or the window's already).
        if (!aroundKeys)
        {
            aroundKeys = true;
            foreach (var top in MenuState().Part("menus")?.EnumerateArray().ToList() ?? new List<JsonElement>()) AddKeysOf(top);
        }
        var chosen = around?.Text("appearance") ?? "system";
        if (chosen != appearance)
        {
            appearance = chosen;
            // (The brushes that are fetched in code follow the choice too: Ui.Brush.)
            Ui.Theme = chosen == "dark" ? ElementTheme.Dark : chosen == "light" ? ElementTheme.Light : ElementTheme.Default;
            Root.RequestedTheme = Ui.Theme;
        }
        // A page is over the mode it was opened in: when the mode changes behind it, it goes.
        if (page != null && pageMode != state.Text("mode")) ClosePage();
        modelsShown?.Refresh();
        (page as SettingsPage)?.StateChanged();
    }

    // MARK: pages

    /// <summary>A page over the mode's view: it has the keyboard until it is closed (Esc, its button, Alt+Left).</summary>
    private void ShowPage(FrameworkElement shown)
    {
        PageHost.Children.Clear();
        modelsShown = null;
        page = shown;
        pageMode = mode;
        PageHost.Children.Add(shown);
        PageHost.Visibility = Visibility.Visible;
        foreach (var key in editorKeys) key.IsEnabled = false;
    }

    internal void ClosePage()
    {
        if (page == null) return;
        if (ReferenceEquals(modelsShown, (page as SettingsPage)?.Models)) modelsShown = null;
        PageHost.Children.Clear();
        PageHost.Visibility = Visibility.Collapsed;
        page = null;
        foreach (var key in editorKeys) key.IsEnabled = mode != "terminal";
        if (mode == "ask") askPane.FocusInput();
        else if (mode == "sql") editor.FocusBox();
        else terminal.Focus(FocusState.Programmatic);
    }

    private void ShowSettings()
    {
        if (page is SettingsPage) return;
        var settings = new SettingsPage(this, handle);
        ShowPage(settings);
        modelsShown = settings.Models;
    }

    internal void ShowHelp(string link)
    {
        if (page is HelpPage help) { help.Open(link); return; }
        ShowPage(new HelpPage(this, link));
    }

    private async void ShowAbout()
    {
        var dialog = AboutDialog.Make(Root, out var themed);
        aboutThemed = themed;
        try { await dialog.ShowAsync(); } catch (Exception) { }
        aboutThemed = null;
    }

    private async void ShowModels()
    {
        if (page is SettingsPage) return;
        // (The list can be longer than the window is tall: it scrolls inside the dialog, as the words of About do.
        // The content dialog itself does not scroll its content.)
        var list = new ModelsList(handle, this, inDialog: true) { Margin = new Thickness(0, 0, 18, 0) };
        var scroll = new ScrollViewer
        {
            Content = list, MaxHeight = 520,
            VerticalScrollBarVisibility = ScrollBarVisibility.Auto,
            HorizontalScrollBarVisibility = ScrollBarVisibility.Disabled, HorizontalScrollMode = ScrollMode.Disabled,
        };
        var dialog = new ContentDialog { XamlRoot = Root.XamlRoot, RequestedTheme = Ui.Theme, Content = scroll, CloseButtonText = "Done", DefaultButton = ContentDialogButton.Close };
        dialog.Resources["ContentDialogMaxWidth"] = 720.0;
        AutomationProperties.SetAutomationId(dialog, "Models.Dialog");
        list.HelpRequested += () => { dialog.Hide(); };
        modelsShown = list;
        try { await dialog.ShowAsync(); } catch (Exception) { }
        if (ReferenceEquals(modelsShown, list)) modelsShown = null;
        if (list.WantsHelp is string link) ShowHelp(link);
    }

    /// <summary>The line of Settings about updates: the same switch as in the menu, kept by the updater's own settings.</summary>
    internal ToggleSwitch UpdatesSwitch(out string note)
    {
        note = updatesOff;
        var toggle = new ToggleSwitch { OnContent = "On", OffContent = "Off", MinWidth = 0, IsEnabled = updater != null };
        if (updater != null) toggle.IsOn = Dux.Updates.UpdateSettings.Load(updater.Folder).Automatic;
        toggle.Toggled += (_, _) =>
        {
            if (updater == null) return;
            updateSettings = Dux.Updates.UpdateSettings.Load(updater.Folder);
            updateSettings.Automatic = toggle.IsOn;
            updateSettings.Save(updater.Folder);
            UpdateAutomaticItem.IsChecked = toggle.IsOn;
        };
        return toggle;
    }

    // MARK: closing

    // (The questions before the window closes are in MainWindow.Files.cs.)
}

/// <summary>A page that is shown over the mode's view.</summary>
internal interface IPage
{
    /// <summary>Esc was pressed: true when the page is to be closed (false: the page used the key itself).</summary>
    bool Escape();
}
