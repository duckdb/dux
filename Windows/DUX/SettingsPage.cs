// Settings: a page over the mode's view, as Windows apps have it, with the Mac's four panes as sections under
// each other. Which lines a section has, what each says and what it is set to is the core's to say (Workbench's
// SettingsOutline, over the same preferences as on the Mac); a control here writes one setting when it is
// changed, at once. A line the Mac has and Windows cannot mean is not in the outline for Windows.
using System;
using System.Collections.Generic;
using System.Linq;
using System.Text.Json;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Automation;
using Microsoft.UI.Xaml.Automation.Peers;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Input;
using Microsoft.UI.Xaml.Media;

namespace Dux;

/// <summary>What the pages share: the line at their top with the way back and their name.</summary>
internal static class Pages
{
    public static Grid Header(string title, Action close, UIElement? right = null)
    {
        var row = new Grid { Padding = new Thickness(12, 8, 16, 8), ColumnSpacing = 8, BorderBrush = Ui.Brush("DividerStrokeColorDefaultBrush"), BorderThickness = new Thickness(0, 0, 0, 1) };
        row.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
        row.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
        row.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
        var back = new Button { Content = Ui.Icon("\uE72B", 14), Width = 36, Height = 32, Padding = new Thickness(0), BorderThickness = new Thickness(0), Background = new SolidColorBrush(Microsoft.UI.Colors.Transparent) };
        Ui.Name(back, "Page.Back", "Back");
        ToolTipService.SetToolTip(back, "Back (Esc)");
        back.Click += (_, _) => close();
        var left = new KeyboardAccelerator { Key = Windows.System.VirtualKey.Left, Modifiers = Windows.System.VirtualKeyModifiers.Menu };
        left.Invoked += (_, args) => { close(); args.Handled = true; };
        back.KeyboardAccelerators.Add(left);
        back.KeyboardAcceleratorPlacementMode = KeyboardAcceleratorPlacementMode.Hidden;
        row.Children.Add(back);
        var name = new TextBlock { Text = title, Style = Ui.Style("SubtitleTextBlockStyle"), VerticalAlignment = VerticalAlignment.Center };
        Ui.Name(name, "Page.Title", title);
        AutomationProperties.SetHeadingLevel(name, AutomationHeadingLevel.Level1);
        Grid.SetColumn(name, 1);
        row.Children.Add(name);
        if (right is FrameworkElement extra) { Grid.SetColumn(extra, 2); row.Children.Add(extra); }
        return row;
    }

    /// <summary>A small round button with a question mark: the help, at the place that explains what is beside it.</summary>
    public static Button Help(string id, string label, Action open)
    {
        var button = new Button { Content = Ui.Icon("\uE897", 14), Width = 32, Height = 28, Padding = new Thickness(0), BorderThickness = new Thickness(0), Background = new SolidColorBrush(Microsoft.UI.Colors.Transparent) };
        Ui.Name(button, id, label);
        ToolTipService.SetToolTip(button, label);
        button.Click += (_, _) => open();
        return button;
    }
}

internal sealed class SettingsPage : Grid, IPage
{
    private readonly MainWindow window;
    private readonly IntPtr handle;
    private readonly StackPanel body = new() { Spacing = 4, MaxWidth = 780, Margin = new Thickness(24, 12, 24, 28) };
    private readonly ScrollViewer scroll = new() { VerticalScrollBarVisibility = ScrollBarVisibility.Auto, HorizontalScrollBarVisibility = ScrollBarVisibility.Disabled };
    private readonly Dictionary<string, Control> controls = new();
    private bool filling;
    private ElementTheme builtFor;

    /// <summary>The list of models in the Ask section.</summary>
    public ModelsList? Models { get; private set; }

    public SettingsPage(MainWindow window, IntPtr handle)
    {
        this.window = window;
        this.handle = handle;
        RowDefinitions.Add(new RowDefinition { Height = GridLength.Auto });
        RowDefinitions.Add(new RowDefinition { Height = new GridLength(1, GridUnitType.Star) });
        scroll.Content = body;
        Grid.SetRow(scroll, 1);
        Children.Add(scroll);
        Fill();
        Loaded += (_, _) => controls.Values.FirstOrDefault()?.Focus(FocusState.Programmatic);
        ActualThemeChanged += (_, _) => { if (builtFor != ActualTheme) Refresh(); };
    }

    public bool Escape() => true;

    /// <summary>The page again, as the settings are now (and in the colours of the appearance that was chosen); the keyboard stays where it was.</summary>
    public void Refresh()
    {
        var focused = XamlRoot != null && FocusManager.GetFocusedElement(XamlRoot) is DependencyObject element ? AutomationProperties.GetAutomationId(element) : "";
        Fill();
        if (focused.Length > 0 && controls.Values.FirstOrDefault(c => AutomationProperties.GetAutomationId(c) == focused) is Control again) again.Focus(FocusState.Programmatic);
    }

    public void StateChanged() { }

    private void Fill()
    {
        filling = true;
        builtFor = ActualTheme;
        try
        {
            var settings = Core.Call("settings");
            if (Children.Count > 1) Children.RemoveAt(1);
            var header = Pages.Header(settings.Text("title"), window.ClosePage);
            Children.Add(header);
            body.Children.Clear();
            controls.Clear();
            Models = null;
            foreach (var pane in settings.Part("panes")!.Value.EnumerateArray())
            {
                var id = pane.Text("id");
                var head = new Grid { Margin = new Thickness(2, body.Children.Count == 0 ? 4 : 22, 0, 4) };
                head.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
                head.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
                var title = new TextBlock { Text = pane.Text("title"), Style = Ui.Style("BodyStrongTextBlockStyle"), VerticalAlignment = VerticalAlignment.Center };
                Ui.Name(title, "Settings.Section." + id, pane.Text("title"));
                AutomationProperties.SetHeadingLevel(title, AutomationHeadingLevel.Level2);
                head.Children.Add(title);
                var link = pane.Text("help");
                var help = Pages.Help("Settings.Help." + id, pane.Text("helpLabel"), () => window.ShowHelp(link));
                Grid.SetColumn(help, 1);
                head.Children.Add(help);
                body.Children.Add(head);
                foreach (var row in pane.Part("rows")!.Value.EnumerateArray()) { if (Row(row) is UIElement line) body.Children.Add(line); }
            }
            var version = Ui.Caption(settings.Text("version"));
            version.Margin = new Thickness(2, 18, 0, 0);
            version.IsTextSelectionEnabled = true;
            Ui.Name(version, "Settings.Version", settings.Text("version"));
            body.Children.Add(version);
        }
        finally { filling = false; }
    }

    private void Set(string key, string value)
    {
        if (filling) return;
        Core.Call("settingSet", ("key", key), ("value", value));
        // (A line may hang on another: the rows and the time of a preview rest while there is no preview.)
        foreach (var pane in Core.Call("settings").Part("panes")!.Value.EnumerateArray())
        {
            foreach (var row in pane.Part("rows")!.Value.EnumerateArray())
            {
                var kind = row.Text("kind");
                if (kind is "button" or "place" or "models") continue;
                if (controls.TryGetValue(row.Text("key"), out var control) && control.IsEnabled != row.Flag("enabled")) control.IsEnabled = row.Flag("enabled");
            }
        }
    }

    private static Border Card(UIElement content) => new()
    {
        Background = Ui.Brush("CardBackgroundFillColorDefaultBrush"), BorderBrush = Ui.Brush("CardStrokeColorDefaultBrush"), BorderThickness = new Thickness(1),
        CornerRadius = new CornerRadius(6), Padding = new Thickness(16, 10, 16, 10), MinHeight = 56, Child = content,
    };

    private static Border Line(string title, string note, FrameworkElement control)
    {
        var grid = new Grid { ColumnSpacing = 24 };
        grid.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
        grid.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
        var words = new StackPanel { VerticalAlignment = VerticalAlignment.Center, Spacing = 2 };
        words.Children.Add(new TextBlock { Text = title, TextWrapping = TextWrapping.Wrap });
        if (note.Length > 0) words.Children.Add(Ui.Caption(note));
        grid.Children.Add(words);
        control.VerticalAlignment = VerticalAlignment.Center;
        control.HorizontalAlignment = HorizontalAlignment.Right;
        Grid.SetColumn(control, 1);
        grid.Children.Add(control);
        return Card(grid);
    }

    private UIElement? Row(JsonElement row)
    {
        var key = row.Text("key");
        var title = row.Text("title").TrimEnd(':');
        var note = row.Text("note");
        var tip = row.Text("tip");
        var id = "Setting." + key;
        Control control;
        switch (row.Text("kind"))
        {
            case "toggle":
                var toggle = new ToggleSwitch { IsOn = row.Text("value") == "true", OnContent = "On", OffContent = "Off", MinWidth = 0 };
                toggle.Toggled += (_, _) => Set(key, toggle.IsOn ? "true" : "false");
                control = toggle;
                break;
            case "choice":
                var choices = row.Part("choices")!.Value.EnumerateArray().ToList();
                var box = new ComboBox { MinWidth = 220 };
                foreach (var choice in choices) box.Items.Add(choice.Text("title"));
                box.SelectedIndex = choices.FindIndex(c => c.Text("value") == row.Text("value"));
                box.SelectionChanged += (_, _) => { if (box.SelectedIndex >= 0) Set(key, choices[box.SelectedIndex].Text("value")); };
                control = box;
                break;
            case "number":
                var number = new NumberBox
                {
                    Minimum = row.Number("least"), Maximum = row.Number("most"), Value = double.TryParse(row.Text("value"), out var now) ? now : row.Number("least"),
                    SpinButtonPlacementMode = NumberBoxSpinButtonPlacementMode.Inline, SmallChange = 1, LargeChange = 4, MinWidth = 150,
                };
                number.ValueChanged += (_, e) =>
                {
                    if (double.IsNaN(e.NewValue)) { number.Value = e.OldValue; return; }
                    Set(key, ((int)Math.Round(e.NewValue)).ToString(System.Globalization.CultureInfo.InvariantCulture));
                };
                if (row.Text("unit").Length > 0) title += " (" + row.Text("unit") + ")";
                control = number;
                break;
            case "button":
                var button = new Button { Content = row.Text("button"), IsEnabled = row.Flag("enabled") };
                button.Click += (_, _) => { Core.Call("settingsAction", ("key", key)); Refresh(); };
                note = row.Text("value");
                Ui.Name(button, id, row.Text("button"));
                if (tip.Length > 0) ToolTipService.SetToolTip(button, tip);
                controls[key] = button;
                return Line(title, note, button);
            case "place":
                // (The updates: whether the app looks for them by itself. The updater keeps that, not the core.)
                var updates = window.UpdatesSwitch(out var why);
                Ui.Name(updates, id, title);
                controls[key] = updates;
                return Line(title, why, updates);
            case "models":
                Models = new ModelsList(handle, window, inDialog: false);
                return Card(Models);
            default:
                return null;
        }
        control.IsEnabled = row.Flag("enabled");
        Ui.Name(control, id, title);
        if (tip.Length > 0) ToolTipService.SetToolTip(control, tip);
        controls[key] = control;
        return Line(title, note, control);
    }
}
