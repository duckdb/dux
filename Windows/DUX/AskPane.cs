// Ask: the start page, the conversation, what waits, and the question's field. What it shows is the core's
// description of the conversation (Workbench's AskOutline: the same things, in the same order and words as the
// Mac's views); what is done in it goes to the core as commands.
using System;
using System.Collections.Generic;
using System.Linq;
using System.Text.Json;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Automation;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Input;
using Microsoft.UI.Xaml.Media;
using Microsoft.UI.Xaml.Shapes;
using Windows.System;

namespace Dux;

internal sealed class AskPane : UserControl
{
    /// <summary>"Open…" on the start page: the window's one way of choosing files.</summary>
    public event Action? OpenRequested;

    private readonly ScrollViewer scroll = new() { VerticalScrollBarVisibility = ScrollBarVisibility.Auto, HorizontalScrollBarVisibility = ScrollBarVisibility.Disabled, HorizontalScrollMode = ScrollMode.Disabled };
    private readonly StackPanel column = new() { HorizontalAlignment = HorizontalAlignment.Center, Width = 600, Margin = new Thickness(24, 20, 24, 12), Spacing = 10 };
    private readonly StackPanel bottom = new() { Spacing = 6, Margin = new Thickness(24, 4, 24, 14), HorizontalAlignment = HorizontalAlignment.Center };
    private readonly StackPanel subjects = new() { Orientation = Orientation.Horizontal, Spacing = 6 };
    private readonly Border queueBox = new() { CornerRadius = new CornerRadius(8), BorderThickness = new Thickness(1), Padding = new Thickness(12, 8, 12, 8), Visibility = Visibility.Collapsed };
    private readonly Grid progressRow = new() { ColumnSpacing = 8, MinHeight = 24, Visibility = Visibility.Collapsed };
    private readonly ProgressRing ring = new() { Width = 16, Height = 16, IsActive = false };
    private readonly TextBlock progress = Ui.Caption("");
    private readonly Grid editingRow = new() { ColumnSpacing = 8, Visibility = Visibility.Collapsed };
    private readonly TextBox input = new() { PlaceholderText = "Ask about your data", MinHeight = 44, VerticalContentAlignment = VerticalAlignment.Center, Padding = new Thickness(12, 11, 12, 11), TextWrapping = TextWrapping.Wrap, MaxHeight = 140 };
    private readonly Button send = new() { VerticalAlignment = VerticalAlignment.Stretch };
    private readonly TextBlock modelLine = Ui.Caption("", null);
    private readonly Grid footRow = new() { ColumnSpacing = 8 };
    private Button conversationsButton = null!;
    private readonly StackPanel footButtons = new() { Orientation = Orientation.Horizontal, Spacing = 6 };
    /// <summary>Whether the load bars are shown (the setting): the line under the field is then there for them alone, too.</summary>
    public bool ShowsLoad { get; set; }
    private Button newButton = null!;
    private JsonElement? conversations, conversationMenu;
    private string renameTitle = "", renameWords = "";
    private readonly Dictionary<string, TurnView> turnViews = new();
    /// <summary>The cards of the models that can be downloaded, while Ask has none: by the model's id.</summary>
    private readonly Dictionary<string, CardParts> modelCards = new();
    private Rectangle dropOutline = new();
    private FontIcon? dropIcon;
    private string shown = "", emptyShown = "", queueShown = "", subjectsShown = "";
    private string? editing;
    private bool dropTarget, running;

    public AskPane()
    {
        var root = new Grid();
        root.RowDefinitions.Add(new RowDefinition { Height = new GridLength(1, GridUnitType.Star) });
        root.RowDefinitions.Add(new RowDefinition { Height = GridLength.Auto });
        scroll.Content = column;
        AutomationProperties.SetAutomationId(column, "Ask.Conversation");
        AutomationProperties.SetName(column, "Conversation");
        root.Children.Add(scroll);

        queueBox.Background = Ui.Brush("CardBackgroundFillColorDefaultBrush");
        queueBox.BorderBrush = Ui.Brush("CardStrokeColorDefaultBrush");
        AutomationProperties.SetAutomationId(queueBox, "Ask.Queue");
        AutomationProperties.SetName(queueBox, "Messages that wait");

        progressRow.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
        progressRow.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
        progressRow.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
        AutomationProperties.SetAutomationId(progress, "Ask.Progress");
        var stop = Ui.Small("Stop", "\uE71A", "Ask.Stop", () => Core.Call("askCancel"), "Stop working on this question (Esc)");
        Grid.SetColumn(progress, 1);
        Grid.SetColumn(stop, 2);
        progressRow.Children.Add(ring);
        progressRow.Children.Add(progress);
        progressRow.Children.Add(stop);

        editingRow.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
        editingRow.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
        editingRow.Children.Add(Ui.Caption("Asking again replaces this answer and the ones after it."));
        var keep = Ui.Small("Keep as It Is", null, "Ask.KeepAsItIs", StopEditing);
        Grid.SetColumn(keep, 1);
        editingRow.Children.Add(keep);

        var inputRow = new Grid { ColumnSpacing = 8 };
        inputRow.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
        inputRow.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
        Ui.Name(input, "Ask.Input", "Question");
        input.KeyDown += OnInputKey;
        send.Style = Ui.Style("AccentButtonStyle");
        var sendContent = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 8 };
        sendContent.Children.Add(Ui.Icon("\uE724"));
        sendContent.Children.Add(new TextBlock { Text = "Ask" });
        send.Content = sendContent;
        Ui.Name(send, "Ask.Send", "Ask");
        send.Click += (_, _) => Send();
        Grid.SetColumn(send, 1);
        inputRow.Children.Add(input);
        inputRow.Children.Add(send);
        AutomationProperties.SetAutomationId(modelLine, "Ask.Model");

        // Under the field: which model answers, and at the right the window's conversations and a new one.
        modelLine.VerticalAlignment = VerticalAlignment.Center;
        footRow.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
        footRow.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
        footRow.Children.Add(modelLine);
        conversationsButton = Ui.Small("Conversations", "\uE8F2", "Ask.Conversations", ShowConversations, "The conversations of this window");
        newButton = Ui.Small("New Conversation", "\uE710", "Ask.New", () => Core.Call("askNew"), "Start a new conversation; this one is kept under Conversations");
        footButtons.Children.Add(conversationsButton);
        footButtons.Children.Add(newButton);
        Grid.SetColumn(footButtons, 1);
        footRow.Children.Add(footButtons);

        foreach (var view in new FrameworkElement[] { subjects, queueBox, progressRow, editingRow, inputRow, footRow }) bottom.Children.Add(view);
        Grid.SetRow(bottom, 1);
        root.Children.Add(bottom);
        Content = root;
        SizeChanged += (_, _) => Fit();
    }

    public void FocusInput() => input.Focus(FocusState.Programmatic);
    public bool InputHasFocus => ReferenceEquals(FocusManager.GetFocusedElement(XamlRoot), input);

    /// <summary>F6 from the question: the newest result of the conversation.</summary>
    public bool FocusResult()
    {
        var last = turnViews.Values.SelectMany(t => t.Data).LastOrDefault(d => d.HasGrid);
        return last != null && last.FocusGrid();
    }

    /// <summary>Something that can be opened is being dragged over the window: the start page shows where it goes.</summary>
    public void SetDropTarget(bool over)
    {
        if (dropTarget == over) return;
        dropTarget = over;
        PaintDropArea();
    }

    private void PaintDropArea()
    {
        dropOutline.Stroke = dropTarget ? Ui.Brush("AccentFillColorDefaultBrush") : Ui.Brush("ControlStrongStrokeColorDefaultBrush");
        dropOutline.StrokeThickness = dropTarget ? 2 : 1.5;
        dropOutline.StrokeDashArray = dropTarget ? null : new DoubleCollection { 4, 3.4 };
        dropOutline.Fill = dropTarget ? Ui.Brush("AccentFillColorTertiaryBrush") : null;
        dropOutline.Opacity = 1;
        if (dropOutline.Fill != null) dropOutline.Fill = new SolidColorBrush(((SolidColorBrush)Ui.Brush("AccentFillColorDefaultBrush")).Color) { Opacity = 0.08 };
        if (dropIcon != null) dropIcon.Foreground = dropTarget ? Ui.Brush("AccentTextFillColorPrimaryBrush") : Ui.Tertiary;
    }

    /// <summary>The colours were made for light or for dark: everything is made again.</summary>
    /// <summary>The load of dux itself (LoadBars.cs), at the right of the line under the field, before its buttons.</summary>
    public void SetLoad(FrameworkElement bars)
    {
        bars.Margin = new Thickness(0, 0, 2, 0);
        footButtons.Children.Insert(0, bars);
    }

    public void ThemeChanged()
    {
        shown = ""; emptyShown = ""; queueShown = ""; subjectsShown = "";
        foreach (var view in turnViews.Values) view.Forget();
        queueBox.Background = Ui.Brush("CardBackgroundFillColorDefaultBrush");
        queueBox.BorderBrush = Ui.Brush("CardStrokeColorDefaultBrush");
        // (What stays on screen was given its colours when it was made: they are the other theme's now.)
        modelLine.Foreground = Ui.Secondary;
        progress.Foreground = Ui.Secondary;
        foreach (var line in editingRow.Children.OfType<TextBlock>()) line.Foreground = Ui.Secondary;
    }

    private void Fit()
    {
        // The conversation is a column in the middle, as wide as reads well; the question's field is under it, as wide.
        var width = Math.Max(200, Math.Min(880, ActualWidth - 48));
        column.Width = width;
        bottom.Width = width;
    }

    // MARK: what the core says

    public void Chart(JsonElement e)
    {
        var id = e.Text("target");
        foreach (var data in turnViews.Values.SelectMany(t => t.Data)) if (data.Target == id) data.ShowChart(e);
    }

    /// <summary>Something about a result of an answer that its open Column Explorer follows: its numbers, or the selection of its rows.</summary>
    public void Explorer(JsonElement e)
    {
        var id = e.Text("target");
        foreach (var data in turnViews.Values.SelectMany(t => t.Data)) if (data.Target == id) data.ExplorerHeard(e);
    }

    /// <summary>The passage a source of an answer names has been read (or the documentation has none): its turn shows it.</summary>
    public void Passage(JsonElement e)
    {
        if (turnViews.TryGetValue(e.Text("turn"), out var view)) view.ShowPassage(e);
    }

    /// <summary>The map of a result: its panel is there (or the sentence that says why it is not), or its switch brought none.</summary>
    public void Map(JsonElement e)
    {
        var id = "ask:" + e.Text("id");
        foreach (var data in turnViews.Values.SelectMany(t => t.Data))
        {
            if (data.Target != id) continue;
            if (e.Text("event") == "askMap") data.MapSwitchSaid(e.Text("problem")); else data.MapTold(e);
        }
    }

    /// <summary>The window's conversations, the one in front ticked; choosing one brings it in front. Under them what
    /// the core offers for the one in front: a name, a place up or down in the list, closing it.</summary>
    private void ShowConversations()
    {
        if (conversations is not { ValueKind: JsonValueKind.Array } list) return;
        var menu = new MenuFlyout();
        var index = 0;
        foreach (var one in list.EnumerateArray())
        {
            var at = index++;
            var item = new ToggleMenuFlyoutItem { Text = one.Text("title") + (one.Flag("running") ? "  \u00B7  working" : ""), IsChecked = one.Flag("current") };
            AutomationProperties.SetAutomationId(item, "Ask.Conversation." + (at + 1));
            item.Click += (_, _) => Core.Call("askSelect", ("index", at));
            menu.Items.Add(item);
        }
        menu.Items.Add(new MenuFlyoutSeparator());
        if (conversationMenu is { ValueKind: JsonValueKind.Array } offered)
        {
            foreach (var one in offered.EnumerateArray())
            {
                var id = one.Text("id");
                var item = new MenuFlyoutItem { Text = one.Text("title"), IsEnabled = one.Flag("enabled") };
                AutomationProperties.SetAutomationId(item, "Ask.Conversation." + char.ToUpperInvariant(id[0]) + id.Substring(1));
                item.Click += (_, _) =>
                {
                    switch (id)
                    {
                        // (A dialog opens when the menu has closed.)
                        case "rename": DispatcherQueue.TryEnqueue(RenameConversation); break;
                        case "moveUp": Core.Call("askMove", ("by", -1)); break;
                        case "moveDown": Core.Call("askMove", ("by", 1)); break;
                        case "close": Core.Call("askClose"); break;
                    }
                };
                if (id == "close") menu.Items.Add(new MenuFlyoutSeparator());
                menu.Items.Add(item);
            }
        }
        menu.ShowAt(conversationsButton);
    }

    /// <summary>Asks for the name of the conversation in front. An empty name gives it its first question back.</summary>
    public async void RenameConversation()
    {
        if (conversations is not { ValueKind: JsonValueKind.Array } list || XamlRoot == null) return;
        var current = list.EnumerateArray().FirstOrDefault(one => one.Flag("current"));
        if (current.ValueKind != JsonValueKind.Object) return;
        var name = new TextBox { Text = current.Text("title"), SelectionStart = 0 };
        Ui.Name(name, "Ask.Rename.Name", "Name of the conversation");
        name.Loaded += (_, _) => { name.Focus(FocusState.Programmatic); name.SelectAll(); };
        var content = new StackPanel { Spacing = 8 };
        content.Children.Add(name);
        if (renameWords.Length > 0) content.Children.Add(Ui.Caption(renameWords));
        var dialog = new ContentDialog { XamlRoot = XamlRoot, RequestedTheme = Ui.Theme, Title = renameTitle, Content = content, PrimaryButtonText = "Rename", CloseButtonText = "Cancel", DefaultButton = ContentDialogButton.Primary };
        ContentDialogResult answer;
        try { answer = await dialog.ShowAsync(); } catch (Exception) { return; }
        if (answer == ContentDialogResult.Primary) Core.Call("askRename", ("title", name.Text));
        FocusInput();
    }

    public void Show(JsonElement ask)
    {
        var unavailable = ask.Text("unavailable");
        running = ask.Flag("running");
        var ready = ask.Flag("ready");
        input.IsEnabled = ready;
        send.IsEnabled = ready;
        ToolTipService.SetToolTip(send, running ? "Send when dux is ready (Enter)" : "Ask (Enter)");
        ring.IsActive = running;
        progress.Text = ask.Text("progress");
        progressRow.Visibility = running ? Visibility.Visible : Visibility.Collapsed;
        editingRow.Visibility = editing != null && !running ? Visibility.Visible : Visibility.Collapsed;
        modelLine.Text = ask.Text("model");
        conversations = ask.Part("conversations");
        conversationMenu = ask.Part("conversationMenu");
        renameTitle = ask.Text("renameTitle");
        renameWords = ask.Text("renameWords");
        var several = conversations is { ValueKind: JsonValueKind.Array } list && list.GetArrayLength() > 1;
        var asked = ask.Part("turns") is { ValueKind: JsonValueKind.Array } all && all.GetArrayLength() > 0;
        conversationsButton.Visibility = several ? Visibility.Visible : Visibility.Collapsed;
        newButton.Visibility = ready && (asked || several) ? Visibility.Visible : Visibility.Collapsed;
        newButton.IsEnabled = asked;
        footRow.Visibility = modelLine.Text.Length > 0 || several || ShowsLoad ? Visibility.Visible : Visibility.Collapsed;
        ShowSubjects(ask.Part("subjects"));
        ShowQueue(ask.Part("queue"));

        var turns = ask.Part("turns")!.Value;
        var models = ask.Part("models");
        var start = ask.Part("start");
        var hasTurns = turns.GetArrayLength() > 0;
        // (Of the models, what their cards are made of: how far a download is, and what the card says and offers
        // then, is shown in the cards that are there.)
        var cards = models == null ? "" : string.Join("\u001e", models.Value.EnumerateArray().Select(row =>
            string.Join("\u001d", row.Text("id"), row.Text("name"), row.Text("summary"), row.Text("facts"), row.Text("origin"), row.Flag("recommended") ? "r" : "")));
        var empty = hasTurns ? "" : unavailable + "\u001f" + (models == null ? "none" : cards) + "\u001f" + (start?.GetRawText() ?? "") + "\u001f" + ask.Text("memory");
        if (!hasTurns)
        {
            if (empty != emptyShown || shown != "")
            {
                shown = "";
                turnViews.Clear();
                modelCards.Clear();
                column.Children.Clear();
                if (unavailable.Length > 0)
                    column.Children.Add(new InfoBar { Severity = InfoBarSeverity.Informational, IsOpen = true, IsClosable = false, Title = "Asking is not ready", Message = unavailable });
                if (models != null)
                {
                    foreach (var row in models.Value.EnumerateArray()) column.Children.Add(ModelCard(row));
                    column.Children.Add(Ui.Caption(ask.Text("memory")));
                }
                else if (start is JsonElement page) column.Children.Add(StartPage(page));
            }
            else if (models != null)
            {
                foreach (var row in models.Value.EnumerateArray()) ShowModel(row);
            }
            emptyShown = empty;
            return;
        }
        emptyShown = "";
        var raw = turns.GetRawText();
        if (raw == shown) return;
        var first = shown == "";
        shown = raw;
        var atEnd = first || scroll.VerticalOffset >= scroll.ScrollableHeight - 48;
        var ids = new List<string>();
        var grew = false;
        foreach (var turn in turns.EnumerateArray())
        {
            var id = turn.Text("id");
            ids.Add(id);
            if (!turnViews.TryGetValue(id, out var view)) { view = new TurnView(this, id); turnViews[id] = view; grew = true; }
            if (view.Ordinal != ids.Count) { view.Ordinal = ids.Count; view.Forget(); }
            view.Update(turn);
        }
        foreach (var gone in turnViews.Keys.Where(k => !ids.Contains(k)).ToList()) turnViews.Remove(gone);
        var wanted = ids.Select(id => (UIElement)turnViews[id]).ToList();
        if (!column.Children.SequenceEqual(wanted))
        {
            column.Children.Clear();
            foreach (var view in wanted) column.Children.Add(view);
        }
        // (The end stays in sight while an answer is being written, and when a question was added; what a person
        // opens or closes in an earlier answer does not move the view.)
        if (grew || (atEnd && running))
        {
            scroll.UpdateLayout();
            scroll.ChangeView(null, scroll.ScrollableHeight, null, true);
        }
    }

    // MARK: the start page

    private UIElement StartPage(JsonElement page)
    {
        var panel = new StackPanel { Spacing = 12, Margin = new Thickness(0, 28, 0, 0) };
        var heading = new TextBlock { Text = page.Text("heading"), FontSize = 24, FontWeight = Ui.SemiBold, HorizontalAlignment = HorizontalAlignment.Center };
        AutomationProperties.SetAutomationId(heading, "Ask.Start");
        AutomationProperties.SetHeadingLevel(heading, Microsoft.UI.Xaml.Automation.Peers.AutomationHeadingLevel.Level1);
        panel.Children.Add(heading);
        panel.Children.Add(new TextBlock { Text = page.Text("words"), TextWrapping = TextWrapping.Wrap, TextAlignment = TextAlignment.Center, MaxWidth = 560, Foreground = Ui.Secondary, Margin = new Thickness(0, 0, 0, 6) });

        // Where files go: a rounded, dashed area with the page's one button in it. (The whole window takes the drop.)
        var inside = new StackPanel { Spacing = 5, HorizontalAlignment = HorizontalAlignment.Center, Margin = new Thickness(16, 18, 16, 18) };
        dropIcon = Ui.Icon("\uE896", 26, Ui.Tertiary);
        dropIcon.Margin = new Thickness(0, 0, 0, 3);
        inside.Children.Add(dropIcon);
        inside.Children.Add(new TextBlock { Text = page.Text("drop"), FontSize = 15, Foreground = Ui.Secondary, HorizontalAlignment = HorizontalAlignment.Center });
        inside.Children.Add(new TextBlock { Text = page.Text("kinds"), Style = Ui.Style("CaptionTextBlockStyle"), Foreground = Ui.Tertiary, HorizontalAlignment = HorizontalAlignment.Center, TextWrapping = TextWrapping.Wrap, TextAlignment = TextAlignment.Center });
        var open = new Button { Style = Ui.Style("AccentButtonStyle"), HorizontalAlignment = HorizontalAlignment.Center, Margin = new Thickness(0, 9, 0, 0), Padding = new Thickness(16, 6, 18, 7) };
        var openContent = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 8 };
        openContent.Children.Add(Ui.Icon("\uE838"));
        openContent.Children.Add(new TextBlock { Text = page.Text("open") });
        open.Content = openContent;
        Ui.Name(open, "Ask.Start.Open", page.Text("open"));
        ToolTipService.SetToolTip(open, "Open files, folders or DuckDB databases (Ctrl+O)");
        open.Click += (_, _) => OpenRequested?.Invoke();
        inside.Children.Add(open);
        // (As wide as the Mac's, and narrower in a window that has no room for that.)
        var area = new Grid { MaxWidth = 520, Margin = new Thickness(0, 0, 0, 4) };
        dropOutline = new Rectangle { RadiusX = 12, RadiusY = 12 };
        area.Children.Add(dropOutline);
        area.Children.Add(inside);
        PaintDropArea();
        panel.Children.Add(area);

        // The suggestions: one under the other, each a line that asks when it is clicked; the first the sample that comes with the app.
        var lines = new StackPanel { Spacing = 2, HorizontalAlignment = HorizontalAlignment.Center };
        if (page.Part("sample") is JsonElement sample)
        {
            var line = Suggestion(sample.Text("title"), "Ask.Start.Sample", () => { Core.Call("askSample"); FocusInput(); });
            ToolTipService.SetToolTip(line, sample.Text("about"));
            AutomationProperties.SetName(line, sample.Text("title"));
            lines.Children.Add(line);
        }
        var number = 0;
        foreach (var question in page.Part("questions")!.Value.EnumerateArray())
        {
            var text = question.GetString() ?? "";
            lines.Children.Add(Suggestion(text, "Ask.Start.Suggestion." + ++number, () => { Core.Call("ask", ("text", text)); FocusInput(); }));
        }
        panel.Children.Add(lines);

        // What was opened last: two beside each other, as on the Mac's page; a click opens it again.
        if (page.Part("recent") is JsonElement recent && recent.GetArrayLength() > 0)
        {
            var heading2 = new TextBlock { Text = page.Text("recentHeading"), Style = Ui.Style("CaptionTextBlockStyle"), Foreground = Ui.Secondary, Margin = new Thickness(4, 8, 0, 0) };
            AutomationProperties.SetAutomationId(heading2, "Ask.Start.Recent");
            var cards = new Grid { ColumnSpacing = 8, RowSpacing = 8 };
            cards.ColumnDefinitions.Add(new ColumnDefinition());
            cards.ColumnDefinitions.Add(new ColumnDefinition());
            var at = 0;
            foreach (var item in recent.EnumerateArray())
            {
                var path = item.Text("path");
                var words = new StackPanel { Spacing = 1 };
                words.Children.Add(new TextBlock { Text = item.Text("name"), TextTrimming = TextTrimming.CharacterEllipsis });
                words.Children.Add(new TextBlock { Text = item.Text("detail"), Style = Ui.Style("CaptionTextBlockStyle"), Foreground = Ui.Secondary, TextTrimming = TextTrimming.CharacterEllipsis });
                var card = new Button { Content = words, HorizontalAlignment = HorizontalAlignment.Stretch, HorizontalContentAlignment = HorizontalAlignment.Left, Padding = new Thickness(12, 7, 12, 8) };
                Ui.Name(card, "Ask.Start.Recent." + (at + 1), item.Text("name") + ", " + item.Text("detail"));
                ToolTipService.SetToolTip(card, path);
                card.Click += (_, _) => Core.Call("open", ("paths", new[] { path }));
                if (at / 2 >= cards.RowDefinitions.Count) cards.RowDefinitions.Add(new RowDefinition { Height = GridLength.Auto });
                Grid.SetRow(card, at / 2);
                Grid.SetColumn(card, at % 2);
                cards.Children.Add(card);
                at++;
            }
            var recentPanel = new StackPanel { Spacing = 6, MaxWidth = 520 };
            recentPanel.Children.Add(heading2);
            recentPanel.Children.Add(cards);
            panel.Children.Add(recentPanel);
        }
        return panel;
    }

    /// <summary>A question that is asked by a click: on the start page and under an answer, the same control.</summary>
    internal static Button Suggestion(string text, string id, Action action)
    {
        var accent = Ui.Brush("AccentTextFillColorPrimaryBrush");
        var row = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 8 };
        row.Children.Add(new TextBlock { Text = "↳", Foreground = accent, VerticalAlignment = VerticalAlignment.Center });
        row.Children.Add(new TextBlock { Text = text, Foreground = accent, TextWrapping = TextWrapping.Wrap, VerticalAlignment = VerticalAlignment.Center });
        var button = Ui.Quiet(row, id, "Ask: " + text, action);
        ToolTipService.SetToolTip(button, "Ask this");
        return button;
    }

    /// <summary>What of a model's card changes while it is downloaded.</summary>
    private sealed class CardParts
    {
        public ProgressBar Bar = new();
        public TextBlock Status = new();
        public Button Button = new();
        public string Label = "";
    }

    /// <summary>One model that can be downloaded: what it is, how large, where it comes from, and how far its download
    /// is. The card is made once; a download then moves its bar and changes its words (ShowModel): a bar that
    /// was made anew for every step would start at nothing each time and run up to where the download is.</summary>
    private UIElement ModelCard(JsonElement row)
    {
        var id = row.Text("id");
        var parts = new CardParts();
        modelCards[id] = parts;
        var text = new StackPanel { Spacing = 4 };
        var title = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 8 };
        title.Children.Add(new TextBlock { Text = row.Text("name"), Style = Ui.Style("BodyStrongTextBlockStyle") });
        if (row.Flag("recommended")) title.Children.Add(Ui.Caption("Recommended for this computer", Ui.Brush("AccentTextFillColorPrimaryBrush")));
        text.Children.Add(title);
        foreach (var line in new[] { row.Text("summary"), row.Text("facts"), row.Text("origin") })
            if (line.Length > 0) text.Children.Add(Ui.Caption(line));
        parts.Bar = new ProgressBar { Minimum = 0, Maximum = 1, Margin = new Thickness(0, 6, 0, 2), Visibility = Visibility.Collapsed };
        Ui.Name(parts.Bar, "Model.Bar." + id, "Download of " + row.Text("name"));
        text.Children.Add(parts.Bar);
        parts.Status = Ui.Caption("", Ui.Brush("TextFillColorPrimaryBrush"));
        AutomationProperties.SetAutomationId(parts.Status, "Model.Status." + id);
        text.Children.Add(parts.Status);
        var card = new Grid { Padding = new Thickness(16, 12, 16, 12), ColumnSpacing = 16, CornerRadius = new CornerRadius(8), BorderThickness = new Thickness(1),
                              Background = Ui.Brush("CardBackgroundFillColorDefaultBrush"), BorderBrush = Ui.Brush("CardStrokeColorDefaultBrush") };
        card.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
        card.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
        card.Children.Add(text);
        // (As wide for Pause as for Resume: the bar beside it keeps its length.)
        parts.Button = new Button { VerticalAlignment = VerticalAlignment.Center, MinWidth = 88, Visibility = Visibility.Collapsed };
        parts.Button.Click += (_, _) => { if (parts.Label.Length > 0) Core.Call(parts.Label == "Pause" ? "modelPause" : "modelDownload", ("id", id)); };
        Grid.SetColumn(parts.Button, 1);
        card.Children.Add(parts.Button);
        ShowModel(row);
        return card;
    }

    /// <summary>What the card of a model says now: only what is different is set, so that the bar goes from where it
    /// was to where the download is, and the button that has the keyboard keeps it.</summary>
    private void ShowModel(JsonElement row)
    {
        var id = row.Text("id");
        if (!modelCards.TryGetValue(id, out var parts)) return;
        var state = row.Text("state");
        var busy = state == "verifying";
        if (parts.Bar.IsIndeterminate != busy) parts.Bar.IsIndeterminate = busy;
        if (parts.Bar.ShowPaused != (state == "paused")) parts.Bar.ShowPaused = state == "paused";
        // (How far it is, is said while it is downloaded or paused; a bar that is not shown keeps what it had.)
        if (state is "downloading" or "paused")
        {
            var fraction = row.Part("fraction")?.GetDouble() ?? 0;
            if (parts.Bar.Value != fraction) parts.Bar.Value = fraction;
        }
        parts.Bar.Visibility = state is "downloading" or "paused" or "verifying" ? Visibility.Visible : Visibility.Collapsed;
        var status = row.Text("status");
        if (parts.Status.Text != status) parts.Status.Text = status;
        parts.Status.Visibility = status.Length > 0 ? Visibility.Visible : Visibility.Collapsed;
        var label = state switch { "none" or "failed" => row.Flag("fits") ? "Download" : "", "paused" => "Resume", "downloading" => "Pause", _ => "" };
        if (label != parts.Label)
        {
            parts.Label = label;
            parts.Button.Content = label;
            parts.Button.Style = Ui.Style(label == "Download" && row.Flag("recommended") ? "AccentButtonStyle" : "DefaultButtonStyle");
            if (label.Length > 0) Ui.Name(parts.Button, "Model." + label + "." + id, label + " " + row.Text("name"));
        }
        parts.Button.Visibility = label.Length > 0 ? Visibility.Visible : Visibility.Collapsed;
    }

    // MARK: what the conversation is about, and what waits

    private void ShowSubjects(JsonElement? list)
    {
        var raw = list?.GetRawText() ?? "";
        if (raw == subjectsShown) return;
        subjectsShown = raw;
        subjects.Children.Clear();
        if (list != null)
            foreach (var subject in list.Value.EnumerateArray())
            {
                var path = subject.Text("path");
                var chip = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 2 };
                var label = new Border { CornerRadius = new CornerRadius(4), BorderThickness = new Thickness(1), BorderBrush = Ui.Brush("ControlStrokeColorDefaultBrush"), Background = Ui.Brush("ControlFillColorDefaultBrush"), Padding = new Thickness(8, 3, 9, 4) };
                var words = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 6 };
                words.Children.Add(Ui.Icon(subject.Flag("missing") ? "\uE783" : subject.Flag("folder") ? "\uE8B7" : "\uE8A5", 12));
                words.Children.Add(Ui.Caption(subject.Text("name") + "  ·  " + subject.Text("detail"), Ui.Brush("TextFillColorPrimaryBrush")));
                label.Child = words;
                ToolTipService.SetToolTip(label, subject.Flag("missing") ? path + " is not there any more" : path);
                chip.Children.Add(label);
                var remove = Ui.Quiet(Ui.Icon("\uE711", 9, Ui.Secondary), "Ask.Subject.Remove." + subject.Text("name"), "Remove " + subject.Text("name"), () => Core.Call("askRemoveSubject", ("path", path)));
                ToolTipService.SetToolTip(remove, "No longer part of this conversation");
                chip.Children.Add(remove);
                subjects.Children.Add(chip);
            }
        subjects.Visibility = subjects.Children.Count > 0 ? Visibility.Visible : Visibility.Collapsed;
    }

    private void ShowQueue(JsonElement? queue)
    {
        var raw = queue?.GetRawText() ?? "";
        if (raw == queueShown) return;
        queueShown = raw;
        queueBox.Visibility = queue != null ? Visibility.Visible : Visibility.Collapsed;
        if (queue is not JsonElement waiting) { queueBox.Child = null; return; }
        var panel = new StackPanel { Spacing = 4 };
        var head = new Grid { ColumnSpacing = 8 };
        head.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
        head.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
        var title = Ui.Caption(waiting.Text("title"));
        AutomationProperties.SetAutomationId(title, "Ask.Queue.Title");
        head.Children.Add(title);
        if (waiting.Flag("held"))
        {
            var now = Ui.Small("Send", null, "Ask.Queue.Send", () => Core.Call("askQueueSend"), "Ask these now, together (Enter in the empty field)");
            Grid.SetColumn(now, 1);
            head.Children.Add(now);
        }
        panel.Children.Add(head);
        var number = 0;
        foreach (var item in waiting.Part("items")!.Value.EnumerateArray())
        {
            var id = item.Text("id");
            var words = item.Text("words");
            var line = new Grid { ColumnSpacing = 6 };
            line.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
            line.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
            var remove = Ui.Quiet(Ui.Icon("\uE711", 9, Ui.Secondary), "Ask.Queue.Remove." + ++number, "Remove “" + words + "”", () => Core.Call("askQueueRemove", ("id", id)));
            ToolTipService.SetToolTip(remove, "Do not send this");
            line.Children.Add(remove);
            var text = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 6 };
            if (item.Flag("dropped")) text.Children.Add(Ui.Icon("\uE8A5", 11, Ui.Secondary));
            text.Children.Add(new TextBlock { Text = words, TextTrimming = TextTrimming.CharacterEllipsis, MaxLines = 2, TextWrapping = TextWrapping.Wrap, VerticalAlignment = VerticalAlignment.Center });
            Grid.SetColumn(text, 1);
            line.Children.Add(text);
            panel.Children.Add(line);
        }
        queueBox.Child = panel;
    }

    // MARK: asking

    private void OnInputKey(object sender, KeyRoutedEventArgs e)
    {
        if (e.Key == VirtualKey.Enter) { e.Handled = true; Send(); }
        else if (e.Key == VirtualKey.Escape)
        {
            // As on the Mac: Esc stops what is being worked on; while a question is being changed, it leaves that.
            if (running) { e.Handled = true; Core.Call("askCancel"); }
            else if (editing != null) { e.Handled = true; StopEditing(); }
        }
    }

    private void Send()
    {
        var text = input.Text;
        if (editing != null && !running)
        {
            if (text.Trim().Length == 0) return;
            Core.Call("askReask", ("turn", editing), ("text", text));
            editing = null;
            input.Text = "";
            return;
        }
        if (Core.Call("ask", ("text", text)).Flag("asked")) input.Text = "";
    }

    /// <summary>The pencil beside a question: it goes back into the field, to be changed and asked again.</summary>
    internal void Edit(string turn, string question)
    {
        editing = turn;
        input.Text = question;
        input.SelectionStart = question.Length;
        input.Focus(FocusState.Programmatic);
        editingRow.Visibility = running ? Visibility.Collapsed : Visibility.Visible;
    }

    private void StopEditing()
    {
        editing = null;
        input.Text = "";
        editingRow.Visibility = Visibility.Collapsed;
    }

    internal double ColumnWidth => column.Width;
    internal bool Dark => ActualTheme == ElementTheme.Dark;
    internal double PixelScale => XamlRoot?.RasterizationScale ?? 1;
}
