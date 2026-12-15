// What the editor shows above its text: the list of suggestions under the word that is being typed, and a card
// with the signature of the call the cursor is in, or with what the name under the pointer is. What is in them
// is the core's (`editorAssist`, Sources/DuxCore/Editing.swift); here they are drawn, kept inside the window, and
// said to screen readers. The keyboard stays in the text box all the while: the list is worked from there.
using System;
using System.Collections.Generic;
using System.Linq;
using System.Text.Json;
using Microsoft.UI.Text;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Automation;
using Microsoft.UI.Xaml.Automation.Peers;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Controls.Primitives;
using Microsoft.UI.Xaml.Documents;
using Microsoft.UI.Xaml.Input;
using Microsoft.UI.Xaml.Markup;
using Microsoft.UI.Xaml.Media;
using Windows.Foundation;

namespace Dux;

internal sealed class EditorPopups
{
    public const int MaxRows = 10;
    private const double RowHeight = 28, DocumentationWidth = 280;

    private readonly Popup listPopup = new(), cardPopup = new();
    private readonly ListView list = new();
    private readonly Grid listGrid = new();
    private readonly Border listFrame, cardFrame;
    private readonly StackPanel documentation = new() { Padding = new Thickness(12, 8, 12, 8), Spacing = 4, Width = DocumentationWidth };
    private readonly TextBlock documentationTitle = new() { TextWrapping = TextWrapping.Wrap, FontWeight = FontWeights.SemiBold };
    private readonly TextBlock documentationBody = new() { TextWrapping = TextWrapping.Wrap };
    private readonly TextBlock cardLine = new() { TextWrapping = TextWrapping.Wrap };
    private readonly TextBlock cardText = new() { TextWrapping = TextWrapping.Wrap };
    private readonly TextBlock cardCounter = new();
    private readonly FrameworkElement owner;
    private readonly TextBox box;

    private List<JsonElement> items = new();
    private int selected, top, shownTop = -1;
    private string shownKey = "", announced = "";

    /// <summary>Whether the list is open; whether a card is, and of what kind.</summary>
    public bool ListOpen { get; private set; }
    public bool CardOpen { get; private set; }
    public bool CardIsSignature { get; private set; }
    /// <summary>Where the signature is beside the line that is being typed, for the editor's summary of what it drew:
    /// " signature above, 1 line free", " signature under"; empty without one.</summary>
    public string SignaturePlace { get; private set; } = "";
    /// <summary>The stretch of the text the card is about (the name under the pointer).</summary>
    public (int Start, int Length) CardRange { get; private set; }
    /// <summary>Where in the text the list hangs; where the card does.</summary>
    public int ListAnchor { get; private set; }
    public int CardAnchor { get; private set; }

    /// <summary>A row was clicked: it is taken.</summary>
    public event Action<int>? Accepted;

    public FontFamily Font = new("Consolas");
    public double FontSize = 14, Advance = 7.7;
    public Brush[] RoleBrushes = Array.Empty<Brush>();
    public Brush Foreground = new SolidColorBrush(Microsoft.UI.Colors.Black);

    private static Style Themed(string type, string setters) => (Style)XamlReader.Load(
        $"<Style xmlns='http://schemas.microsoft.com/winfx/2006/xaml/presentation' TargetType='{type}'>{setters}</Style>");
    private static string Setter(string property, string resource) => $"<Setter Property='{property}' Value='{{ThemeResource {resource}}}'/>";

    public EditorPopups(Panel host, FrameworkElement owner, TextBox box)
    {
        this.owner = owner;
        this.box = box;
        // (Brushes that follow the theme: styles, not brushes looked up once.)
        var frame = Themed("Border", Setter("Background", "SolidBackgroundFillColorQuarternaryBrush") + Setter("BorderBrush", "SurfaceStrokeColorFlyoutBrush"));
        var secondary = Themed("TextBlock", Setter("Foreground", "TextFillColorSecondaryBrush"));
        listFrame = new Border { Style = frame, BorderThickness = new Thickness(1), CornerRadius = new CornerRadius(8), Padding = new Thickness(0, 4, 0, 4) };
        cardFrame = new Border { Style = frame, BorderThickness = new Thickness(1), CornerRadius = new CornerRadius(6), Padding = new Thickness(10, 6, 10, 7), MaxWidth = 520 };
        foreach (var border in new[] { listFrame, cardFrame }) { border.Shadow = new ThemeShadow(); border.Translation = new System.Numerics.Vector3(0, 0, 24); }

        list.SelectionMode = ListViewSelectionMode.Single;
        list.IsTabStop = false;
        list.AllowFocusOnInteraction = false;
        list.IsItemClickEnabled = true;
        list.ItemClick += (_, e) => { if (e.ClickedItem is FrameworkElement row && row.Tag is int index) Accepted?.Invoke(index); };
        list.PointerWheelChanged += (_, e) =>
        {
            // The rows on screen are a window on the list: the wheel moves the window.
            var by = e.GetCurrentPoint(list).Properties.MouseWheelDelta > 0 ? -3 : 3;
            top = Math.Max(0, Math.Min(Math.Max(0, items.Count - MaxRows), top + by));
            e.Handled = true;
            Rows();
        };
        ScrollViewer.SetVerticalScrollBarVisibility(list, ScrollBarVisibility.Disabled);
        ScrollViewer.SetVerticalScrollMode(list, ScrollMode.Disabled);
        AutomationProperties.SetAutomationId(list, "Sql.Completion");
        AutomationProperties.SetName(list, "Suggestions");
        listGrid.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
        listGrid.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
        listGrid.Children.Add(list);
        documentationBody.Style = secondary;
        AutomationProperties.SetAutomationId(documentationBody, "Sql.CompletionAbout");
        documentation.Children.Add(documentationTitle);
        documentation.Children.Add(documentationBody);
        documentation.BorderThickness = new Thickness(1, 0, 0, 0);
        documentation.Style = Themed("StackPanel", Setter("BorderBrush", "DividerStrokeColorDefaultBrush"));
        Grid.SetColumn(documentation, 1);
        listGrid.Children.Add(documentation);
        listFrame.Child = listGrid;
        listPopup.Child = listFrame;

        var lines = new StackPanel { Spacing = 3 };
        cardText.Style = secondary;
        cardCounter.Style = secondary;
        AutomationProperties.SetAutomationId(cardLine, "Sql.Signature");
        AutomationProperties.SetAutomationId(cardText, "Sql.SignatureText");
        AutomationProperties.SetAutomationId(cardCounter, "Sql.SignatureCounter");
        lines.Children.Add(cardLine);
        lines.Children.Add(cardText);
        lines.Children.Add(cardCounter);
        cardFrame.Child = lines;
        cardPopup.Child = cardFrame;
        // (The pointer goes through the card to the text under it: it is not something to click.)
        cardFrame.IsHitTestVisible = false;

        host.Children.Add(listPopup);
        host.Children.Add(cardPopup);
    }

    /// <summary>What the core says is to be shown now.</summary>
    public void Show(JsonElement assist)
    {
        if (assist.Part("completion") is JsonElement completion)
        {
            items = completion.Part("items")!.Value.EnumerateArray().ToList();
            selected = Math.Max(0, Math.Min(items.Count - 1, completion.Number("selected")));
            ListAnchor = completion.Number("anchor");
            // The selected row is among the rows on screen.
            if (!ListOpen) top = 0;
            if (selected < top) top = selected;
            if (selected >= top + MaxRows) top = selected - MaxRows + 1;
            top = Math.Max(0, Math.Min(Math.Max(0, items.Count - MaxRows), top));
            ListOpen = items.Count > 0;
            Rows();
        }
        else CloseList();

        JsonElement? card = assist.Part("signature") ?? assist.Part("documentation");
        if (card is JsonElement shown)
        {
            CardIsSignature = assist.Part("signature") != null;
            CardAnchor = CardIsSignature ? shown.Number("anchor") : shown.Number("start");
            CardRange = CardIsSignature ? (shown.Number("anchor"), 0) : (shown.Number("start"), shown.Number("length"));
            var line = CardIsSignature ? shown.Text("text") : shown.Text("signature").Length > 0 ? shown.Text("signature") : shown.Text("name");
            cardLine.Inlines.Clear();
            cardLine.FontFamily = Font;
            cardLine.FontSize = Math.Max(10, FontSize - 1);
            int strongStart = shown.Number("strongStart"), strongLength = shown.Number("strongLength");
            if (CardIsSignature && strongLength > 0 && strongStart + strongLength <= line.Length)
            {
                // The argument that is being written stands out; the rest steps back.
                cardLine.Inlines.Add(new Run { Text = line.Substring(0, strongStart) });
                cardLine.Inlines.Add(new Run { Text = line.Substring(strongStart, strongLength), FontWeight = FontWeights.Bold, Foreground = Foreground });
                cardLine.Inlines.Add(new Run { Text = line.Substring(strongStart + strongLength) });
                cardLine.Foreground = RoleBrushes.Length > 4 ? RoleBrushes[4] : Foreground;
                // (What is bold on screen is said in words to whoever does not see it.)
                AutomationProperties.SetName(cardLine, line + ", now: " + line.Substring(strongStart, strongLength));
            }
            else
            {
                cardLine.Inlines.Add(new Run { Text = line });
                cardLine.Foreground = Foreground;
                AutomationProperties.SetName(cardLine, line);
            }
            var text = CardIsSignature ? "" : shown.Text("text");
            cardText.Text = text;
            cardText.FontSize = Math.Max(10, FontSize - 2);
            cardText.Visibility = text.Length > 0 ? Visibility.Visible : Visibility.Collapsed;
            var counter = shown.Text("counter");
            cardCounter.Text = counter.Length > 0 ? counter + "   Shift+Alt+Up, Shift+Alt+Down" : "";
            cardCounter.FontSize = Math.Max(10, FontSize - 2);
            cardCounter.Visibility = counter.Length > 0 ? Visibility.Visible : Visibility.Collapsed;
            CardOpen = true;
            var say = (CardIsSignature ? "Signature: " : "") + line + (text.Length > 0 ? ". " + text : "");
            if (!ListOpen) Announce(say);
        }
        else CloseCard();
    }

    /// <summary>The colours changed (light became dark): what is shown is made again at the next <see cref="Show"/>.</summary>
    public void Rethemed()
    {
        shownKey = "";
        shownTop = -1;
    }

    public void CloseList()
    {
        ListOpen = false;
        if (listPopup.IsOpen) listPopup.IsOpen = false;
        shownKey = "";
        shownTop = -1;
    }

    public void CloseCard()
    {
        CardOpen = false;
        if (cardPopup.IsOpen) cardPopup.IsOpen = false;
    }

    private static string Spoken(string kind) => kind switch
    {
        "tableFunction" => "table function",
        "directory" => "folder",
        "other" => "name",
        _ => kind,
    };

    private static (string Letter, int Role) Badge(string kind) => kind switch
    {
        "keyword" => ("K", 1),
        "table" => ("T", 3),
        "view" => ("V", 3),
        "column" => ("C", 0),
        "function" => ("f", 5),
        "tableFunction" => ("f", 5),
        "type" => ("Y", 1),
        "schema" => ("S", 3),
        "database" => ("D", 3),
        "setting" => ("=", 4),
        "pragma" => ("P", 4),
        "file" => ("F", 2),
        "directory" => ("/", 2),
        "variable" => ("$", 4),
        _ => ("a", 4),
    };

    private Brush Role(int role) => role > 0 && role < RoleBrushes.Length ? RoleBrushes[role] : Foreground;

    /// <summary>The rows on screen: at most ten of the list, from `top`.</summary>
    private void Rows()
    {
        if (!ListOpen) return;
        var count = Math.Min(MaxRows, items.Count - top);
        var key = string.Join("\u001f", items.Skip(top).Take(count).Select(i => i.Text("label") + "\u001e" + i.Text("kind") + "\u001e" + i.Text("detail"))) + "\u001d" + FontSize + "\u001d" + items.Count;
        if (key != shownKey || top != shownTop)
        {
            shownKey = key;
            shownTop = top;
            double widest = 0;
            foreach (var item in items)
            {
                var detail = item.Text("detail");
                widest = Math.Max(widest, item.Text("label").Length * Advance * 1.03 + (detail.Length > 0 ? Math.Min(260, detail.Length * (FontSize - 2) * 0.56 + 20) : 0));
            }
            var width = Math.Max(230, Math.Min(560, widest + 62));
            list.Items.Clear();
            for (var i = 0; i < count; i++)
            {
                var item = items[top + i];
                var (letter, role) = Badge(item.Text("kind"));
                var row = new Grid { ColumnSpacing = 8, Tag = top + i };
                row.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
                row.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
                row.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
                var badge = new Border { Width = 16, Height = 16, CornerRadius = new CornerRadius(3), VerticalAlignment = VerticalAlignment.Center, BorderThickness = new Thickness(1), BorderBrush = Role(role), Opacity = 0.9 };
                badge.Child = new TextBlock { Text = letter, FontSize = 10, FontWeight = FontWeights.SemiBold, Foreground = Role(role), HorizontalAlignment = HorizontalAlignment.Center, VerticalAlignment = VerticalAlignment.Center, Margin = new Thickness(0, -1, 0, 0) };
                AutomationProperties.SetAccessibilityView(badge.Child, AccessibilityView.Raw);
                row.Children.Add(badge);
                var label = new TextBlock { FontFamily = Font, FontSize = Math.Max(10, FontSize - 1), VerticalAlignment = VerticalAlignment.Center, Foreground = Foreground };
                var text = item.Text("label");
                var matches = item.Part("matches")?.EnumerateArray().Select(v => v.GetInt32()).ToArray() ?? Array.Empty<int>();
                var at = 0;
                for (var m = 0; m + 1 < matches.Length; m += 2)
                {
                    int from = Math.Max(at, Math.Min(text.Length, matches[m])), to = Math.Min(text.Length, from + matches[m + 1]);
                    if (from > at) label.Inlines.Add(new Run { Text = text.Substring(at, from - at) });
                    if (to > from) label.Inlines.Add(new Run { Text = text.Substring(from, to - from), FontWeight = FontWeights.Bold });
                    at = Math.Max(at, to);
                }
                if (at < text.Length) label.Inlines.Add(new Run { Text = text.Substring(at) });
                AutomationProperties.SetAccessibilityView(label, AccessibilityView.Raw);
                Grid.SetColumn(label, 1);
                row.Children.Add(label);
                var detailText = item.Text("detail");
                if (detailText.Length > 0)
                {
                    var detail = new TextBlock { Text = detailText, FontSize = Math.Max(10, FontSize - 2), VerticalAlignment = VerticalAlignment.Center, HorizontalAlignment = HorizontalAlignment.Right,
                                                 TextTrimming = TextTrimming.CharacterEllipsis, MaxWidth = 260, Margin = new Thickness(12, 0, 0, 0), Style = Themed("TextBlock", Setter("Foreground", "TextFillColorSecondaryBrush")) };
                    AutomationProperties.SetAccessibilityView(detail, AccessibilityView.Raw);
                    Grid.SetColumn(detail, 2);
                    row.Children.Add(detail);
                }
                var container = new ListViewItem { Content = row, MinHeight = 0, Height = RowHeight, Padding = new Thickness(10, 0, 12, 0), IsTabStop = false, AllowFocusOnInteraction = false,
                                                   HorizontalContentAlignment = HorizontalAlignment.Stretch, Tag = top + i };
                // (A table's detail begins with what it is: "table, about 6 rows".)
                var kind = Spoken(item.Text("kind"));
                AutomationProperties.SetName(container, text + (detailText.StartsWith(kind) ? "" : ", " + kind) + (detailText.Length > 0 ? ", " + detailText : ""));
                AutomationProperties.SetPositionInSet(container, top + i + 1);
                AutomationProperties.SetSizeOfSet(container, items.Count);
                list.Items.Add(container);
            }
            list.Width = width;
            list.Height = count * RowHeight;
        }
        var index = selected - top;
        list.SelectedIndex = index >= 0 && index < list.Items.Count ? index : -1;

        // Beside the list: what the selected row is, when DuckDB says more about it than fits a row.
        var about = selected < items.Count ? items[selected].Text("doc") : "";
        if (about.Length > 0)
        {
            documentationTitle.Text = items[selected].Text("detail").Length > 0 ? items[selected].Text("detail") : items[selected].Text("label");
            documentationTitle.FontFamily = Font;
            documentationTitle.FontSize = Math.Max(10, FontSize - 2);
            documentationBody.Text = about;
            documentationBody.FontSize = Math.Max(10, FontSize - 2);
            documentation.MaxHeight = Math.Max(list.Height, 4 * RowHeight);
            documentation.Visibility = Visibility.Visible;
        }
        else documentation.Visibility = Visibility.Collapsed;

        if (selected < items.Count)
        {
            var item = items[selected];
            Announce($"{item.Text("label")}, {Spoken(item.Text("kind"))}{(item.Text("detail").Length > 0 ? ", " + item.Text("detail") : "")}, {selected + 1} of {items.Count}");
        }
    }

    /// <summary>Said to a screen reader, whose place is the text box: the row that is selected, the signature.</summary>
    private void Announce(string text)
    {
        if (text == announced) return;
        announced = text;
        try { FrameworkElementAutomationPeer.FromElement(box)?.RaiseNotificationEvent(AutomationNotificationKind.Other, AutomationNotificationProcessing.MostRecent, text, "DuxEditorAssist"); }
        catch (Exception) { }
    }

    /// <summary>Puts what is open where its place in the text is now: `place` says where a character stands in the
    /// editor's area (and how high its line is); `null`: it is out of sight.</summary>
    /// <param name="caret">Where the cursor is: the line that is being typed.</param>
    public void Place(Func<int, Rect?> place, FrameworkElement area, int caret)
    {
        SignaturePlace = "";
        double listTop = double.NaN, listBottom = double.NaN;
        var root = area.XamlRoot;
        if (root == null) return;
        var origin = area.TransformToVisual(null).TransformPoint(new Point(0, 0));
        Size window = root.Size;
        if (ListOpen)
        {
            if (place(ListAnchor) is Rect at)
            {
                listFrame.Measure(new Size(double.PositiveInfinity, double.PositiveInfinity));
                Size size = listFrame.DesiredSize;
                // Under the word; above it when there is no room below. Never over the window's edge.
                double x = at.X - 34, y = at.Y + at.Height + 3;
                if (origin.Y + y + size.Height > window.Height - 6 && origin.Y + at.Y - 3 - size.Height >= 4) y = at.Y - 3 - size.Height;
                x = Math.Max(4 - origin.X, Math.Min(x, window.Width - 6 - size.Width - origin.X));
                listPopup.HorizontalOffset = Math.Round(x);
                listPopup.VerticalOffset = Math.Round(y);
                listTop = y; listBottom = y + size.Height;
                if (!listPopup.IsOpen) listPopup.IsOpen = true;
            }
            else if (listPopup.IsOpen) listPopup.IsOpen = false;
        }
        if (CardOpen)
        {
            if (place(CardAnchor) is Rect at)
            {
                cardFrame.Measure(new Size(520, double.PositiveInfinity));
                Size size = cardFrame.DesiredSize;
                double x = at.X, y;
                if (CardIsSignature)
                {
                    // Above the line that is being typed, with the line before it left free: what was written a moment
                    // ago is what is looked at while the arguments are typed. (The call's name can be lines further
                    // up: the line is the cursor's.) Under the line where the editor has no room above (the
                    // card would lie over the commands), and then under the list when that is there.
                    Rect line = place(caret) ?? at;
                    if (line.Y < at.Y) line = at;
                    y = line.Y - line.Height - 4 - size.Height;
                    if (y < 0 || origin.Y + y < 4)
                    {
                        y = line.Y + line.Height + 4;
                        if (!double.IsNaN(listTop) && y < listBottom && y + size.Height > listTop) y = listBottom + 4;
                    }
                    int free = (int)Math.Floor((line.Y - (y + size.Height)) / Math.Max(1, line.Height) + 0.01);
                    SignaturePlace = y < line.Y ? $" signature above, {free} line{(free == 1 ? "" : "s")} free" : " signature under";
                }
                else
                {
                    // Under the name; above it when there is no room below.
                    y = at.Y + at.Height + 4;
                    if (origin.Y + y + size.Height > window.Height - 6 && origin.Y + at.Y - 4 - size.Height >= 4) y = at.Y - 4 - size.Height;
                }
                x = Math.Max(4 - origin.X, Math.Min(x, window.Width - 6 - size.Width - origin.X));
                cardPopup.HorizontalOffset = Math.Round(x);
                cardPopup.VerticalOffset = Math.Round(y);
                if (!cardPopup.IsOpen) cardPopup.IsOpen = true;
            }
            else if (cardPopup.IsOpen) cardPopup.IsOpen = false;
        }
    }
}
