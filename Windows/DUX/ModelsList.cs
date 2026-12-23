// The list of models: which one answers, getting one (with how far the download is, Pause, Resume, Cancel),
// removing one, and taking a model file of one's own. It stands in the Ask section of Settings, and by itself in
// a dialog (the menu's DuckDB > Models…). The lines, their words and their buttons are the core's to say
// (Workbench's ModelSetupModel and ModelsOutline: the Mac's list is made of the same); a button here sends what
// it does, and the list follows what the core says then.
using System;
using System.Collections.Generic;
using System.Linq;
using System.Text.Json;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Automation;
using Microsoft.UI.Xaml.Automation.Peers;
using Microsoft.UI.Xaml.Controls;
using Windows.Storage.Pickers;

namespace Dux;

internal sealed class ModelsList : StackPanel
{
    private sealed class Parts
    {
        public TextBlock Status = new();
        public TextBlock Summary = new(), Badge = new();
        public ProgressBar Bar = new();
        public Button Primary = new(), Secondary = new();
        public string PrimaryAction = "", SecondaryAction = "";
    }

    private readonly IntPtr handle;
    private readonly bool inDialog;
    private readonly TextBlock about = new() { TextWrapping = TextWrapping.Wrap };
    private readonly StackPanel list = new();
    private readonly TextBlock memory, problem;
    private readonly Button import = new();
    private readonly Dictionary<string, Parts> rows = new();
    private string order = "\u0000";

    /// <summary>The help was asked for (in the dialog, which has to go first): where to open it.</summary>
    public string? WantsHelp { get; private set; }
    public event Action? HelpRequested;

    public ModelsList(IntPtr handle, MainWindow window, bool inDialog)
    {
        this.handle = handle;
        this.inDialog = inDialog;
        Spacing = 10;
        var state = Core.Call("models");
        var head = new Grid();
        head.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
        head.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
        var title = new TextBlock { Text = state.Text("title").Length > 0 ? state.Text("title") : "Models", Style = Ui.Style(inDialog ? "SubtitleTextBlockStyle" : "BodyStrongTextBlockStyle") };
        Ui.Name(title, "Models.Title", title.Text);
        head.Children.Add(title);
        if (inDialog && state.Text("help").Length > 0)
        {
            var link = state.Text("help");
            var help = Pages.Help("Models.Help", state.Text("helpLabel"), () => { WantsHelp = link; HelpRequested?.Invoke(); });
            Grid.SetColumn(help, 1);
            head.Children.Add(help);
        }
        Children.Add(head);
        about.Foreground = Ui.Secondary;
        AutomationProperties.SetAutomationId(about, "Models.About");
        Children.Add(about);
        Children.Add(list);
        problem = Ui.Caption("", Ui.Brush("SystemFillColorCriticalBrush"));
        problem.IsTextSelectionEnabled = true;
        AutomationProperties.SetAutomationId(problem, "Models.Problem");
        AutomationProperties.SetLiveSetting(problem, AutomationLiveSetting.Polite);
        Children.Add(problem);
        var foot = new Grid { ColumnSpacing = 12 };
        foot.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
        foot.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
        import.Click += (_, _) => Import();
        foot.Children.Add(import);
        memory = Ui.Caption("");
        AutomationProperties.SetAutomationId(memory, "Models.Memory");
        Grid.SetColumn(memory, 1);
        foot.Children.Add(memory);
        Children.Add(foot);
        Show(state);
    }

    /// <summary>The brushes are the theme's of the moment they were fetched in: with another theme the lines are
    /// made anew. (The window says so: an element inside a dialog does not hear of the change itself.)</summary>
    internal void ThemeChanged()
    {
        about.Foreground = Ui.Secondary;
        memory.Foreground = Ui.Secondary;
        problem.Foreground = Ui.Brush("SystemFillColorCriticalBrush");
        order = "\u0000";
        Refresh();
    }

    /// <summary>The list as the core has it now. Lines that are there stay (and keep the keyboard); only what they say changes.</summary>
    public void Refresh() => Show(Core.Call("models"));

    private void Show(JsonElement state)
    {
        if (state.Text("unavailable") is { Length: > 0 } why)
        {
            about.Text = why;
            list.Children.Clear();
            rows.Clear();
            import.Visibility = Visibility.Collapsed;
            problem.Visibility = Visibility.Collapsed;
            memory.Text = "";
            return;
        }
        about.Text = state.Text("about");
        memory.Text = state.Text("memory");
        AutomationProperties.SetName(memory, memory.Text);
        import.Content = state.Text("import");
        Ui.Name(import, "Models.Import", state.Text("import"));
        ToolTipService.SetToolTip(import, state.Text("importMessage"));
        problem.Text = state.Text("problem");
        AutomationProperties.SetName(problem, problem.Text);
        problem.Visibility = problem.Text.Length > 0 ? Visibility.Visible : Visibility.Collapsed;
        var listed = state.Part("rows")?.EnumerateArray().ToList() ?? new List<JsonElement>();
        var now = string.Join("\u001f", listed.Select(r => r.Text("id")));
        if (now != order)
        {
            order = now;
            list.Children.Clear();
            rows.Clear();
            if (listed.Count == 0 && !state.Flag("loaded")) list.Children.Add(Ui.Caption("Looking for models…"));
            foreach (var row in listed) list.Children.Add(Line(row, list.Children.Count > 0));
        }
        foreach (var row in listed) Update(row);
    }

    private UIElement Line(JsonElement row, bool ruled)
    {
        var id = row.Text("id");
        var parts = new Parts();
        rows[id] = parts;
        var grid = new Grid { ColumnSpacing = 16, Padding = new Thickness(0, 12, 0, 12) };
        if (ruled) { grid.BorderBrush = Ui.Brush("DividerStrokeColorDefaultBrush"); grid.BorderThickness = new Thickness(0, 1, 0, 0); }
        grid.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
        grid.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
        var words = new StackPanel { Spacing = 3 };
        var head = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 10 };
        var name = new TextBlock { Text = row.Text("name"), Style = Ui.Style("BodyStrongTextBlockStyle") };
        Ui.Name(name, "Models.Row." + id, row.Text("name"));
        head.Children.Add(name);
        // (Which model is recommended, and what is said of each, can change while the list is open: once the model's
        // helper has found out what it computes on. Both are parts of the line that stay and say what holds now.)
        parts.Badge = Ui.Caption("", Ui.Brush("AccentTextFillColorPrimaryBrush"));
        AutomationProperties.SetAutomationId(parts.Badge, "Models.Badge." + id);
        head.Children.Add(parts.Badge);
        words.Children.Add(head);
        parts.Summary = new TextBlock { TextWrapping = TextWrapping.Wrap };
        AutomationProperties.SetAutomationId(parts.Summary, "Models.Summary." + id);
        AutomationProperties.SetLiveSetting(parts.Summary, AutomationLiveSetting.Polite);
        words.Children.Add(parts.Summary);
        words.Children.Add(Ui.Caption(row.Text("facts")));
        words.Children.Add(Ui.Caption(row.Text("terms"), Ui.Tertiary));
        parts.Status = Ui.Caption("");
        AutomationProperties.SetAutomationId(parts.Status, "Models.Status." + id);
        AutomationProperties.SetLiveSetting(parts.Status, AutomationLiveSetting.Polite);
        words.Children.Add(parts.Status);
        parts.Bar = new ProgressBar { Minimum = 0, Maximum = 100, Margin = new Thickness(0, 4, 0, 0) };
        Ui.Name(parts.Bar, "Models.Bar." + id, "Download of the model");
        words.Children.Add(parts.Bar);
        grid.Children.Add(words);
        var buttons = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 8, VerticalAlignment = VerticalAlignment.Center };
        parts.Primary.MinWidth = 88;
        parts.Secondary.MinWidth = 88;
        AutomationProperties.SetAutomationId(parts.Primary, "Models.Primary." + id);
        AutomationProperties.SetAutomationId(parts.Secondary, "Models.Secondary." + id);
        parts.Primary.Click += (_, _) => Act(id, parts.PrimaryAction);
        parts.Secondary.Click += (_, _) => Act(id, parts.SecondaryAction);
        buttons.Children.Add(parts.Primary);
        buttons.Children.Add(parts.Secondary);
        Grid.SetColumn(buttons, 1);
        grid.Children.Add(buttons);
        return grid;
    }

    private void Update(JsonElement row)
    {
        if (!rows.TryGetValue(row.Text("id"), out var parts)) return;
        var badge = row.Flag("recommended") ? row.Text("badge") : "";
        if (parts.Badge.Text != badge) { parts.Badge.Text = badge; AutomationProperties.SetName(parts.Badge, badge); }
        parts.Badge.Visibility = badge.Length > 0 ? Visibility.Visible : Visibility.Collapsed;
        var summary = row.Text("summary");
        if (parts.Summary.Text != summary) { parts.Summary.Text = summary; AutomationProperties.SetName(parts.Summary, summary); }
        parts.Summary.Visibility = summary.Length > 0 ? Visibility.Visible : Visibility.Collapsed;
        var status = row.Text("status");
        if (parts.Status.Text != status) { parts.Status.Text = status; AutomationProperties.SetName(parts.Status, status); }
        parts.Status.Visibility = status.Length > 0 ? Visibility.Visible : Visibility.Collapsed;
        parts.Status.Foreground = row.Flag("problem") ? Ui.Brush("SystemFillColorCriticalBrush") : Ui.Secondary;
        var bar = row.Text("bar");
        parts.Bar.Visibility = bar == "none" ? Visibility.Collapsed : Visibility.Visible;
        parts.Bar.IsIndeterminate = bar == "busy";
        if (bar == "fraction") parts.Bar.Value = 100 * (row.Part("fraction")?.GetDouble() ?? 0);
        Say(parts.Primary, row.Part("primary"), ref parts.PrimaryAction);
        Say(parts.Secondary, row.Part("secondary"), ref parts.SecondaryAction);
    }

    private static void Say(Button button, JsonElement? says, ref string action)
    {
        if (says is not JsonElement now) { button.Visibility = Visibility.Collapsed; action = ""; return; }
        button.Visibility = Visibility.Visible;
        var title = now.Text("title");
        if (button.Content as string != title) button.Content = title;
        button.IsEnabled = now.Flag("enabled");
        action = now.Text("action");
        AutomationProperties.SetName(button, now.Text("label").Length > 0 ? now.Text("label") : title);
        ToolTipService.SetToolTip(button, now.Text("tip").Length > 0 ? now.Text("tip") : null);
    }

    private void Act(string id, string action)
    {
        if (action.Length == 0) return;
        Core.Call("modelAction", ("id", id), ("action", action));
        Refresh();
    }

    /// <summary>"Import a Model File…": a file in the GGUF format, copied into the app's folder.</summary>
    private async void Import()
    {
        var picker = new FileOpenPicker { SuggestedStartLocation = PickerLocationId.Downloads, CommitButtonText = "Import" };
        WinRT.Interop.InitializeWithWindow.Initialize(picker, handle);
        picker.FileTypeFilter.Add(".gguf");
        var file = await picker.PickSingleFileAsync();
        if (file == null) return;
        Core.Call("modelImport", ("path", file.Path));
        Refresh();
    }
}
