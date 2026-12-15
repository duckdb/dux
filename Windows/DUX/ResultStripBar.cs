// The earlier results of the tab in front, as a row of cards over the result grid: "Latest" first, then the
// newest ones the strip has room for, and at its end the list of all of them. A click on a card shows that result
// again; a card's menu runs its statement again, copies or inserts its SQL, pins or removes it. What the cards
// are, which of them fit and what can be done with each is the core's (Workbench.ResultHistory, ResultStrip).
using System;
using System.Collections.Generic;
using System.Linq;
using System.Text.Json;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Automation;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Media;

namespace Dux;

internal sealed class ResultStripBar : Grid
{
    public const double BarHeight = 40;

    /// <summary>"Insert SQL into Editor": the text for the editor's selection.</summary>
    public Action<string>? Insert;
    /// <summary>Where the editor's selection is, for the text that is to go there.</summary>
    public Func<(int start, int length)>? Selection;
    /// <summary>How wide the strip may be.</summary>
    public Func<double>? Room;
    /// <summary>Something was chosen: the window shows the state again.</summary>
    public Action? Changed;

    private readonly StackPanel cards = new() { Orientation = Orientation.Horizontal, Spacing = 6, VerticalAlignment = VerticalAlignment.Center };
    private readonly TextBlock note = new() { VerticalAlignment = VerticalAlignment.Center, Margin = new Thickness(12, 0, 12, 0), TextTrimming = TextTrimming.CharacterEllipsis, HorizontalAlignment = HorizontalAlignment.Right };
    private readonly DropDownButton list = new() { VerticalAlignment = VerticalAlignment.Center, Padding = new Thickness(8, 4, 8, 5), MinHeight = 0 };
    private string shownAs = "";
    private double askedWidth = -1;
    private string said = "";

    public ResultStripBar()
    {
        Height = BarHeight;
        VerticalAlignment = VerticalAlignment.Top;
        Visibility = Visibility.Collapsed;
        Padding = new Thickness(8, 0, 4, 0);
        // (Not transparent to the pointer: the place beside the cards has the menu that clears.)
        Background = new SolidColorBrush(Microsoft.UI.Colors.Transparent);
        ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
        ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
        ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
        Children.Add(cards);
        SetColumn(note, 1);
        Children.Add(note);
        SetColumn(list, 2);
        Children.Add(list);
        Ui.Name(this, "Sql.Results", "Previous results");
        Ui.Name(list, "Sql.Results.List", "Earlier Results");
        AutomationProperties.SetAutomationId(note, "Sql.Results.Note");
        ActualThemeChanged += (_, _) => { shownAs = ""; Refresh(); };
    }

    /// <summary>Asks the core for the strip as it is now, for the width there is; hidden while the tab has no earlier result.</summary>
    public void Refresh()
    {
        // (The room the window has for the strip, not the strip's own width: its cards would hold that open.)
        var width = Room?.Invoke() ?? ActualWidth;
        askedWidth = width;
        MaxWidth = Math.Max(0, width);
        var state = Core.Call("history", ("width", width));
        if (state.Flag("none")) { Visibility = Visibility.Collapsed; shownAs = ""; cards.Children.Clear(); return; }
        Visibility = Visibility.Visible;
        var now = state.GetRawText() + "|" + said;
        if (now == shownAs) return;
        shownAs = now;

        // (The card that has the keyboard has it again after the cards were made anew.)
        var focused = XamlRoot != null && (Microsoft.UI.Xaml.Input.FocusManager.GetFocusedElement(XamlRoot) as FrameworkElement) is { } has && cards.Children.Contains(has) ? AutomationProperties.GetAutomationId(has) : null;
        cards.Children.Clear();
        var entries = state.Part("entries")!.Value.EnumerateArray().ToList();
        var viewed = state.Part("viewed")!.Value.GetInt32();
        var latest = state.Part("latest")!.Value;
        cards.Children.Add(Card("Sql.Results.Latest", latest.Text("title"), latest.Text("detail"), latest.Flag("newer") ? "\uEA3B" : "\uE945", latest.Flag("newer") ? "accent" : "", viewed < 0, false, false,
                                latest.Text("help"), latest.Text("spoken") + (viewed < 0 ? ", shown" : ""), latest.Part("width")!.Value.GetDouble(), () => View(-1), null));
        foreach (var index in state.Part("shown")!.Value.EnumerateArray().Select(i => i.GetInt32()))
        {
            var entry = entries[index];
            var mark = entry.Text("mark");
            var glyph = mark switch { "failed" => "\uE7BA", "expired" => "\uE81C", "message" => "\uE73E", "preview" => "\uE945", _ => "\uF0E2" };
            cards.Children.Add(Card($"Sql.Results.Card.{index}", entry.Text("title"), entry.Text("detail"), glyph, mark == "failed" ? "critical" : "", entry.Flag("viewed"), entry.Flag("pinned"), entry.Flag("expired"),
                                    entry.Text("sql"), entry.Text("spoken"), entry.Part("width")!.Value.GetDouble(), () => View(index), () => MenuFor(index, entry)));
        }
        if (focused != null && cards.Children.OfType<Button>().FirstOrDefault(b => AutomationProperties.GetAutomationId(b) == focused) is Button again) again.Focus(FocusState.Programmatic);

        var warning = state.Text("warning");
        note.Text = said.Length > 0 ? said : warning;
        note.Foreground = Ui.Brush("SystemFillColorCautionBrush");
        note.Style = Ui.Style("CaptionTextBlockStyle");
        AutomationProperties.SetName(note, note.Text);
        ToolTipService.SetToolTip(note, note.Text.Length > 0 ? note.Text : null);

        // The list of all: a line for each, the one on screen ticked; and what clears.
        var about = state.Part("list")!.Value;
        var title = about.Text("button");
        var content = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 6 };
        content.Children.Add(Ui.Icon("\uE81C", 13, state.Flag("viewedIsHidden") ? Ui.Brush("AccentTextFillColorPrimaryBrush") : null));
        if (title.Length > 0) content.Children.Add(new TextBlock { Text = title, Style = Ui.Style("CaptionTextBlockStyle"), VerticalAlignment = VerticalAlignment.Center });
        list.Content = content;
        ToolTipService.SetToolTip(list, about.Text("help"));
        AutomationProperties.SetName(list, about.Text("title") + ", " + about.Text("help"));
        var menu = new MenuFlyout { Placement = Microsoft.UI.Xaml.Controls.Primitives.FlyoutPlacementMode.BottomEdgeAlignedRight };
        for (var i = 0; i < entries.Count; i++)
        {
            var index = i;
            var entry = entries[i];
            var item = new ToggleMenuFlyoutItem { Text = entry.Text("line"), IsChecked = entry.Flag("viewed") };
            if (entry.Flag("pinned")) item.Icon = new FontIcon { Glyph = "\uE718" };
            if (entry.Flag("expired")) item.Foreground = Ui.Tertiary;
            ToolTipService.SetToolTip(item, entry.Text("sql"));
            Ui.Name(item, $"Sql.Results.Line.{index}", entry.Text("spoken"));
            item.Click += (_, _) => View(index);
            menu.Items.Add(item);
        }
        menu.Items.Add(new MenuFlyoutSeparator());
        AddClear(menu, state);
        list.Flyout = menu;
        var beside = new MenuFlyout();
        AddClear(beside, state);
        ContextFlyout = beside;
    }

    private void AddClear(MenuFlyout menu, JsonElement state)
    {
        var titles = state.Part("clear")!.Value.EnumerateArray().Select(t => t.GetString() ?? "").ToList();
        var some = new MenuFlyoutItem { Text = titles[0], IsEnabled = state.Flag("canClear") };
        Ui.Name(some, "Sql.Results.Clear", titles[0]);
        some.Click += (_, _) => { Core.Call("historyClear", ("all", false)); Done(); };
        var all = new MenuFlyoutItem { Text = titles[1], IsEnabled = state.Flag("canClearAll") };
        Ui.Name(all, "Sql.Results.ClearAll", titles[1]);
        all.Click += (_, _) => { Core.Call("historyClear", ("all", true)); Done(); };
        menu.Items.Add(some);
        menu.Items.Add(all);
    }

    private Button Card(string id, string title, string detail, string glyph, string tone, bool selected, bool pinned, bool dimmed, string tip, string spoken, double width, Action choose, Func<MenuFlyout>? menu)
    {
        var accent = Ui.Brush("AccentTextFillColorPrimaryBrush");
        var icon = Ui.Icon(glyph, 13, tone == "critical" ? Ui.Brush("SystemFillColorCriticalBrush") : tone == "accent" ? accent : dimmed ? Ui.Tertiary : Ui.Secondary);
        icon.VerticalAlignment = VerticalAlignment.Center;
        var words = new StackPanel { Spacing = -1, VerticalAlignment = VerticalAlignment.Center };
        words.Children.Add(new TextBlock { Text = title, FontSize = 12, FontWeight = Ui.SemiBold, TextTrimming = TextTrimming.CharacterEllipsis, Foreground = dimmed ? Ui.Tertiary : Ui.Brush("TextFillColorPrimaryBrush") });
        words.Children.Add(new TextBlock { Text = detail, FontSize = 10.5, TextTrimming = TextTrimming.CharacterEllipsis, Foreground = dimmed ? Ui.Tertiary : Ui.Secondary });
        var row = new Grid { ColumnSpacing = 7 };
        row.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
        row.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
        row.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
        row.Children.Add(icon);
        SetColumn(words, 1);
        row.Children.Add(words);
        if (pinned) { var pin = Ui.Icon("\uE718", 10, Ui.Secondary); pin.VerticalAlignment = VerticalAlignment.Center; SetColumn(pin, 2); row.Children.Add(pin); }
        var button = new Button
        {
            Content = row, Width = width, Height = 32, Padding = new Thickness(8, 0, 8, 1), MinHeight = 0, HorizontalContentAlignment = HorizontalAlignment.Stretch, CornerRadius = new CornerRadius(5),
        };
        if (selected)
        {
            // (The result on screen: the accent around its card, as a chosen item has it.)
            button.BorderBrush = accent;
            button.BorderThickness = new Thickness(1.5);
            button.Background = Ui.Brush("AccentFillColorDefaultBrush") is SolidColorBrush fill ? new SolidColorBrush(fill.Color) { Opacity = 0.16 } : button.Background;
            button.Resources["ButtonBorderBrushPointerOver"] = accent;
            button.Resources["ButtonBackgroundPointerOver"] = button.Background;
        }
        Ui.Name(button, id, spoken);
        if (tip.Length > 0) ToolTipService.SetToolTip(button, tip.Length > 600 ? tip[..600] + "…" : tip);
        button.Click += (_, _) => choose();
        if (menu != null) button.ContextRequested += (sender, args) =>
        {
            var flyout = menu();
            if (args.TryGetPosition(button, out var at)) flyout.ShowAt(button, new Microsoft.UI.Xaml.Controls.Primitives.FlyoutShowOptions { Position = at });
            else flyout.ShowAt(button);
            args.Handled = true;
        };
        return button;
    }

    private MenuFlyout MenuFor(int index, JsonElement entry)
    {
        var menu = new MenuFlyout();
        foreach (var action in entry.Part("actions")!.Value.EnumerateArray())
        {
            if (action.Flag("group")) menu.Items.Add(new MenuFlyoutSeparator());
            var name = action.Text("action");
            var item = new MenuFlyoutItem { Text = action.Text("title"), IsEnabled = action.Flag("enabled") };
            Ui.Name(item, $"Sql.Results.Menu.{name}", action.Text("title"));
            item.Click += (_, _) => Act(index, name);
            menu.Items.Add(item);
        }
        return menu;
    }

    private void View(int index)
    {
        Core.Call("historyView", ("index", index));
        Done();
    }

    private void Act(int index, string action)
    {
        var (start, length) = Selection?.Invoke() ?? (0, 0);
        var answer = Core.Call("historyAction", ("index", index), ("action", action), ("start", start), ("length", length));
        if (answer.Text("insert") is { Length: > 0 } text) Insert?.Invoke(text);
        // (What was refused is said in the strip, where it was asked for.)
        Done(answer.Text("note"));
    }

    private void Done(string says = "")
    {
        said = says;
        Changed?.Invoke();
        Refresh();
    }
}
