// The sidebar: the databases of the window with their schemas, tables, views and columns, in the system's tree
// view, and a field that filters them. What it lists is the core's description of the catalog (Workbench's
// SidebarOutline, the Mac sidebar's rules: what is open, what a row says, what its menu holds); a click on a
// table or view shows its summary, a double click or Enter opens a query tab on it, and the menu of a row has
// the rest. The tree holds nothing of its own: what is opened and shut is the core's to remember.
using System;
using System.Collections.Generic;
using System.IO;
using System.Linq;
using System.Text.Json;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Automation;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Input;
using Microsoft.UI.Xaml.Markup;
using Windows.Storage.Pickers;
using Windows.System;

namespace Dux;

/// <summary>What a row of the tree shows (the template binds to these).</summary>
internal sealed class SidebarRow
{
    public string[] Path { get; init; } = Array.Empty<string>();
    public string Kind { get; init; } = "";
    public string Id { get; init; } = "";
    public string Glyph { get; init; } = "";
    /// <summary>A database's picture is drawn (the icon font has none): shown in place of the glyph.</summary>
    public Visibility Drawn => Kind == "database" ? Visibility.Visible : Visibility.Collapsed;
    public string Name { get; init; } = "";
    /// <summary>The name of a database, or of the schema in use: written strongly.</summary>
    public string Strong { get; init; } = "";
    public string Plain { get; init; } = "";
    /// <summary>" › main": the one schema of a database, which has no row of its own.</summary>
    public string Schema { get; init; } = "";
    public string Detail { get; init; } = "";
    public string DetailInUse { get; init; } = "";
    public string Label { get; init; } = "";
    public string Tip { get; init; } = "";
    public string Signature { get; init; } = "";
    public override string ToString() => Label;
}

internal sealed class SidebarPane : UserControl
{
    public const double LeastWidth = 190, MostWidth = 460, UsualWidth = 248;

    /// <summary>A name is to go into the editor; the editor is to have the keyboard; a part of the summary is to be brought into view.</summary>
    public event Action<string>? InsertRequested;
    public event Action? EditorFocusRequested;
    public event Action<string>? RevealRequested;

    private readonly TextBox filter = new() { PlaceholderText = "Filter", Margin = new Thickness(12, 4, 8, 8) };
    private readonly TreeView tree = new() { SelectionMode = TreeViewSelectionMode.Single, CanDragItems = false, CanReorderItems = false, AllowDrop = false };
    private readonly TextBlock notice = Ui.Caption("");
    private readonly IntPtr window;
    private string shown = "";
    private bool applying;
    private string typed = "";
    private DateTime typedAt = DateTime.MinValue;

    public SidebarPane(IntPtr window)
    {
        this.window = window;
        var root = new Grid();
        root.RowDefinitions.Add(new RowDefinition { Height = GridLength.Auto });
        root.RowDefinitions.Add(new RowDefinition { Height = new GridLength(1, GridUnitType.Star) });
        Ui.Name(filter, "Sidebar.Filter", "Filter tables and columns");
        filter.TextChanged += (_, _) => { if (!applying) Core.Call("sidebarFilter", ("text", filter.Text)); };
        root.Children.Add(filter);

        Ui.Name(tree, "Sidebar.Tree", "Databases, tables and columns");
        tree.ItemTemplate = (DataTemplate)XamlReader.Load(
            "<DataTemplate xmlns='http://schemas.microsoft.com/winfx/2006/xaml/presentation'>" +
            "<TreeViewItem AutomationProperties.Name='{Binding Content.Label}' AutomationProperties.AutomationId='{Binding Content.Id}' ToolTipService.ToolTip='{Binding Content.Tip}' " +
            "IsExpanded='{Binding IsExpanded, Mode=TwoWay}' HasUnrealizedChildren='{Binding HasUnrealizedChildren}'>" +
            "<Grid ColumnSpacing='8' Margin='0,0,10,0'><Grid.ColumnDefinitions><ColumnDefinition Width='18'/><ColumnDefinition Width='*'/><ColumnDefinition Width='Auto'/></Grid.ColumnDefinitions>" +
            "<FontIcon Glyph='{Binding Content.Glyph}' FontSize='14' Foreground='{ThemeResource TextFillColorSecondaryBrush}' VerticalAlignment='Center'/>" +
            "<Path Visibility='{Binding Content.Drawn}' Data='M2.5,3.5 C2.5,1.5 11.5,1.5 11.5,3.5 L11.5,10.5 C11.5,12.5 2.5,12.5 2.5,10.5 Z M2.5,3.5 C2.5,5.5 11.5,5.5 11.5,3.5 M2.5,7 C2.5,9 11.5,9 11.5,7' " +
            "Width='14' Height='14' Stroke='{ThemeResource TextFillColorSecondaryBrush}' StrokeThickness='1' VerticalAlignment='Center' HorizontalAlignment='Center'/>" +
            "<TextBlock Grid.Column='1' VerticalAlignment='Center' TextTrimming='CharacterEllipsis'>" +
            "<Run Text='{Binding Content.Strong}' FontWeight='SemiBold'/><Run Text='{Binding Content.Plain}'/><Run Text='{Binding Content.Schema}' Foreground='{ThemeResource TextFillColorSecondaryBrush}'/></TextBlock>" +
            "<StackPanel Grid.Column='2' Orientation='Horizontal' VerticalAlignment='Center'>" +
            "<TextBlock Text='{Binding Content.Detail}' Style='{ThemeResource CaptionTextBlockStyle}' Foreground='{ThemeResource TextFillColorTertiaryBrush}'/>" +
            "<TextBlock Text='{Binding Content.DetailInUse}' Style='{ThemeResource CaptionTextBlockStyle}' Foreground='{ThemeResource AccentTextFillColorPrimaryBrush}'/>" +
            "</StackPanel></Grid></TreeViewItem></DataTemplate>");
        // A row can be dragged into the editor (or anywhere that takes text): it writes its name there.
        tree.CanDragItems = true;
        tree.DragItemsStarting += (_, args) =>
        {
            var name = args.Items.Count == 1 && args.Items[0] is TreeViewNode { Content: SidebarRow row } ? Core.Call("sidebarDragName", ("path", row.Path)).Text("text") : "";
            if (name.Length == 0) { args.Cancel = true; return; }
            args.Data.SetText(name);
            args.Data.RequestedOperation = Windows.ApplicationModel.DataTransfer.DataPackageOperation.Copy;
        };
        tree.Expanding += (_, args) => Opened(args.Node, true);
        tree.Collapsed += (_, args) => Opened(args.Node, false);
        tree.ItemInvoked += (_, args) => { if (args.InvokedItem is TreeViewNode node && node.Content is SidebarRow row) Select(row, false); };
        tree.SelectionChanged += (_, args) =>
        {
            // The selection moved (the arrow keys): the summary follows once they rest.
            if (!applying && args.AddedItems.Count > 0 && args.AddedItems[0] is TreeViewNode node && !ReferenceEquals(node, revealing) && node.Content is SidebarRow row) Select(row, true);
        };
        tree.DoubleTapped += (_, args) =>
        {
            if (RowOf(args.OriginalSource) is SidebarRow row && row.Kind is "table" or "view" or "column") { args.Handled = true; Open(row); }
        };
        tree.PreviewKeyDown += OnKey;
        tree.CharacterReceived += OnCharacter;
        tree.ContextRequested += OnContext;
        Grid.SetRow(tree, 1);
        root.Children.Add(tree);
        notice.Margin = new Thickness(16, 12, 16, 0);
        notice.TextAlignment = TextAlignment.Center;
        notice.HorizontalAlignment = HorizontalAlignment.Center;
        notice.VerticalAlignment = VerticalAlignment.Top;
        AutomationProperties.SetAutomationId(notice, "Sidebar.Notice");
        Grid.SetRow(notice, 1);
        root.Children.Add(notice);
        Content = root;
    }

    public void FocusTree()
    {
        if (tree.SelectedNode == null && tree.RootNodes.Count > 0) tree.SelectedNode = tree.RootNodes[0];
        var container = tree.SelectedNode != null ? tree.ContainerFromNode(tree.SelectedNode) as Control : null;
        if (container == null || !container.Focus(FocusState.Keyboard)) tree.Focus(FocusState.Keyboard);
    }

    public bool HasFocus
    {
        get
        {
            var focus = FocusManager.GetFocusedElement(XamlRoot) as DependencyObject;
            for (; focus != null; focus = Microsoft.UI.Xaml.Media.VisualTreeHelper.GetParent(focus)) if (ReferenceEquals(focus, this)) return true;
            return false;
        }
    }

    // MARK: what the core says

    private static string Glyph(JsonElement node) => node.Text("kind") switch
    {
        "database" => "", "schema" => "\uE81E", "table" => "\uF0E2", "view" => "\uE890",
        _ => node.Text("class") switch { "number" => "\uE8EF", "text" => "\uE8D2", "boolean" => "\uE73A", "temporal" => "\uE787", "nested" => "\uE943", "binary" => "\uE74C", _ => "\uE8EC" },
    };

    private static SidebarRow Row(JsonElement node)
    {
        var path = node.Part("path")!.Value.EnumerateArray().Select(p => p.GetString() ?? "").ToArray();
        var kind = node.Text("kind");
        var name = node.Text("name");
        var strong = kind == "database" || (kind == "schema" && node.Flag("current"));
        var inUse = kind == "database" && node.Flag("current");
        var schema = node.Text("schema");
        return new SidebarRow
        {
            Path = path, Kind = kind, Id = "Sidebar.Item." + string.Join(".", path), Glyph = Glyph(node), Name = name, Strong = strong ? name : "", Plain = strong ? "" : name,
            Schema = schema.Length > 0 ? " › " + schema : "", Detail = inUse ? "" : node.Text("detail"), DetailInUse = inUse ? node.Text("detail") : "",
            Label = node.Text("label"), Tip = node.Text("tooltip"),
            Signature = string.Join("\u001f", kind, name, schema, node.Text("detail"), node.Text("label"), node.Text("class"), node.Flag("current") ? "1" : "0"),
        };
    }

    public void Show(JsonElement sidebar)
    {
        var raw = sidebar.GetRawText();
        if (raw == shown) return;
        shown = raw;
        applying = true;
        try
        {
            if (filter.Text != sidebar.Text("filter") && !ReferenceEquals(FocusManager.GetFocusedElement(XamlRoot), filter)) filter.Text = sidebar.Text("filter");
            notice.Text = sidebar.Text("notice");
            Reconcile(tree.RootNodes, sidebar.Part("nodes")!.Value);
            // A row that was asked for from the editor (Go to Definition): selected and brought into sight, once.
            if (sidebar.Part("select") is JsonElement select && select.Number("count") != revealCount)
            {
                revealCount = select.Number("count");
                Reveal(select.Part("path")!.Value.EnumerateArray().Select(p => p.GetString() ?? "").ToArray());
            }
        }
        finally { applying = false; }
    }

    private int revealCount;
    private TreeViewNode? revealing;

    /// <summary>Selects the row at a path and scrolls the tree to it. No summary follows: the person asked where the table is.</summary>
    private void Reveal(string[] path)
    {
        TreeViewNode? Find(IList<TreeViewNode> nodes)
        {
            foreach (var node in nodes)
            {
                if (node.Content is not SidebarRow row || row.Path.Length > path.Length || !row.Path.SequenceEqual(path.Take(row.Path.Length))) continue;
                if (row.Path.Length == path.Length) return node;
                if (Find(node.Children) is TreeViewNode below) return below;
            }
            return null;
        }
        if (Find(tree.RootNodes) is not TreeViewNode found) return;
        revealing = found;
        tree.SelectedNode = found;
        // (A row far down the tree has no view yet: the list makes one when it is scrolled to, after this layout.)
        DispatcherQueue.TryEnqueue(Microsoft.UI.Dispatching.DispatcherQueuePriority.Low, () =>
        {
            revealing = null;
            if (!ReferenceEquals(tree.SelectedNode, found)) return;
            if (Inner<ListViewBase>(tree) is ListViewBase list) list.ScrollIntoView(found);
            (tree.ContainerFromNode(found) as UIElement)?.StartBringIntoView();
        });
    }

    private static T? Inner<T>(DependencyObject from) where T : DependencyObject
    {
        for (var i = 0; i < Microsoft.UI.Xaml.Media.VisualTreeHelper.GetChildrenCount(from); i++)
        {
            var child = Microsoft.UI.Xaml.Media.VisualTreeHelper.GetChild(from, i);
            if (child is T wanted) return wanted;
            if (Inner<T>(child) is T below) return below;
        }
        return null;
    }

    /// <summary>The nodes of one level are made what the core lists: those that are there already stay (with their place in the tree and the selection).</summary>
    private void Reconcile(IList<TreeViewNode> nodes, JsonElement wanted)
    {
        var list = wanted.EnumerateArray().ToList();
        for (var i = 0; i < list.Count; i++)
        {
            var row = Row(list[i]);
            TreeViewNode? node = null;
            for (var j = i; j < nodes.Count; j++)
                if (nodes[j].Content is SidebarRow have && have.Id == row.Id) { node = nodes[j]; if (j != i) { nodes.RemoveAt(j); nodes.Insert(i, node); } break; }
            if (node == null) { node = new TreeViewNode { Content = row }; nodes.Insert(i, node); }
            else if (node.Content is SidebarRow old && old.Signature != row.Signature) node.Content = row;
            var open = list[i].Flag("expanded");
            var children = list[i].Part("children")!.Value;
            if (open)
            {
                node.HasUnrealizedChildren = false;
                Reconcile(node.Children, children);
                if (!node.IsExpanded) node.IsExpanded = true;
            }
            else
            {
                if (node.IsExpanded) node.IsExpanded = false;
                if (node.Children.Count > 0) node.Children.Clear();
                node.HasUnrealizedChildren = list[i].Flag("hasChildren");
            }
        }
        while (nodes.Count > list.Count) nodes.RemoveAt(nodes.Count - 1);
    }

    // MARK: what is done in it

    private void Opened(TreeViewNode node, bool open)
    {
        if (applying || node.Content is not SidebarRow row) return;
        Core.Call("sidebarExpand", ("path", row.Path), ("open", open));
    }

    private void Select(SidebarRow row, bool debounced)
    {
        // (The second click of a double click is a click too: what the double click opened stays in front.)
        if ((DateTime.UtcNow - opened).TotalMilliseconds < 600) return;
        if (row.Kind is "table" or "view") Core.Call("sidebarSelect", ("path", row.Path), ("debounced", debounced));
    }

    private DateTime opened = DateTime.MinValue;
    private void Open(SidebarRow row) { opened = DateTime.UtcNow; Act(Core.Call("sidebarOpen", ("path", row.Path))); }

    /// <summary>What the core answered to something done with a row: text for the editor or the clipboard, where the keyboard goes.</summary>
    private void Act(JsonElement answer)
    {
        if (answer.Text("insert") is { Length: > 0 } insert) InsertRequested?.Invoke(insert);
        if (answer.Text("copy") is { Length: > 0 } copy) Ui.Copy(copy);
        if (answer.Text("focus") == "editor") EditorFocusRequested?.Invoke();
        if (answer.Text("reveal") is { Length: > 0 } part) RevealRequested?.Invoke(part);
        if (answer.Flag("attach")) Attach(answer);
    }

    private static SidebarRow? RowOf(object source)
    {
        for (var element = source as DependencyObject; element != null; element = Microsoft.UI.Xaml.Media.VisualTreeHelper.GetParent(element))
            if (element is FrameworkElement { DataContext: TreeViewNode { Content: SidebarRow row } }) return row;
        return null;
    }

    private void OnKey(object sender, KeyRoutedEventArgs e)
    {
        if (e.Key == VirtualKey.Enter && tree.SelectedNode?.Content is SidebarRow row && row.Kind is "table" or "view" or "column")
        {
            e.Handled = true;
            Open(row);
        }
    }

    /// <summary>Typing letters goes to the next row that is in sight and whose name begins with them.</summary>
    private void OnCharacter(UIElement sender, CharacterReceivedRoutedEventArgs e)
    {
        if (char.IsControl(e.Character)) return;
        var now = DateTime.UtcNow;
        typed = (now - typedAt).TotalSeconds > 1 ? e.Character.ToString() : typed + e.Character;
        typedAt = now;
        var visible = new List<TreeViewNode>();
        void Walk(IList<TreeViewNode> nodes) { foreach (var node in nodes) { visible.Add(node); if (node.IsExpanded) Walk(node.Children); } }
        Walk(tree.RootNodes);
        if (visible.Count == 0) return;
        var from = tree.SelectedNode != null ? visible.IndexOf(tree.SelectedNode) : -1;
        // (One letter typed again goes on to the next match; more letters refine the match where it stands.)
        var start = typed.Length == 1 ? from + 1 : Math.Max(0, from);
        for (var i = 0; i < visible.Count; i++)
        {
            var node = visible[(start + i + visible.Count) % visible.Count];
            if (node.Content is SidebarRow row && row.Name.StartsWith(typed, StringComparison.CurrentCultureIgnoreCase))
            {
                tree.SelectedNode = node;
                (tree.ContainerFromNode(node) as Control)?.Focus(FocusState.Keyboard);
                e.Handled = true;
                return;
            }
        }
    }

    private void OnContext(UIElement sender, ContextRequestedEventArgs e)
    {
        // (With the keyboard there is no place: the menu is the selected row's.)
        var hasPoint = e.TryGetPosition(tree, out var point);
        var row = hasPoint ? RowOf(e.OriginalSource) : tree.SelectedNode?.Content as SidebarRow;
        var answer = row != null ? Core.Call("sidebarMenu", ("path", row.Path)) : Core.Call("sidebarMenu");
        var menu = new MenuFlyout();
        foreach (var item in answer.Part("items")!.Value.EnumerateArray())
        {
            var id = item.Text("id");
            if (id == "-") { if (menu.Items.Count > 0 && menu.Items[^1] is not MenuFlyoutSeparator) menu.Items.Add(new MenuFlyoutSeparator()); continue; }
            var entry = new MenuFlyoutItem { Text = item.Text("title") };
            AutomationProperties.SetAutomationId(entry, "Sidebar.Menu." + id);
            entry.Click += (_, _) => Act(row != null ? Core.Call("sidebarAction", ("path", row.Path), ("id", id)) : Core.Call("sidebarAction", ("id", id)));
            menu.Items.Add(entry);
        }
        e.Handled = true;
        if (hasPoint) menu.ShowAt(tree, new Microsoft.UI.Xaml.Controls.Primitives.FlyoutShowOptions { Position = point });
        else menu.ShowAt(tree.SelectedNode != null && tree.ContainerFromNode(tree.SelectedNode) is FrameworkElement container ? container : tree);
    }

    /// <summary>"Attach Database…": a database file is chosen, and whether it is attached read-only.</summary>
    internal async void Attach(JsonElement words)
    {
        var picker = new FileOpenPicker { SuggestedStartLocation = PickerLocationId.DocumentsLibrary, CommitButtonText = words.Text("prompt") };
        WinRT.Interop.InitializeWithWindow.Initialize(picker, window);
        foreach (var kind in new[] { ".duckdb", ".db", ".ddb", "*" }) picker.FileTypeFilter.Add(kind);
        var file = await picker.PickSingleFileAsync();
        if (file == null) return;
        var readOnly = new CheckBox { Content = words.Text("readOnly") };
        AutomationProperties.SetAutomationId(readOnly, "Sidebar.Attach.ReadOnly");
        var panel = new StackPanel { Spacing = 10 };
        panel.Children.Add(new TextBlock { Text = file.Path, TextWrapping = TextWrapping.Wrap, IsTextSelectionEnabled = true });
        panel.Children.Add(readOnly);
        var dialog = new ContentDialog { XamlRoot = XamlRoot, Title = words.Text("message"), Content = panel, PrimaryButtonText = words.Text("prompt"), CloseButtonText = "Cancel", DefaultButton = ContentDialogButton.Primary };
        if (await dialog.ShowAsync() != ContentDialogResult.Primary) return;
        Core.Call("sidebarAttach", ("file", file.Path), ("readOnly", readOnly.IsChecked == true));
    }

    // MARK: how it was left

    private static string StateFile
    {
        get
        {
            // (DUX_WINDOW_STATE: another folder for it, so that a check of the window does not change the person's own.)
            var folder = Environment.GetEnvironmentVariable("DUX_WINDOW_STATE");
            if (string.IsNullOrEmpty(folder)) folder = Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData), "DuckDB");
            return Path.Combine(folder, "sidebar.json");
        }
    }

    /// <summary>The width the sidebar had, and whether the person had shown or hidden it by hand.</summary>
    public static (double Width, bool Decided, bool Collapsed) Restore()
    {
        try
        {
            if (File.Exists(StateFile))
            {
                using var document = JsonDocument.Parse(File.ReadAllText(StateFile));
                var saved = document.RootElement;
                var width = saved.Part("width")?.GetDouble() ?? UsualWidth;
                return (Math.Max(LeastWidth, Math.Min(MostWidth, width)), saved.Flag("decided"), saved.Flag("collapsed"));
            }
        }
        catch (Exception) { }
        return (UsualWidth, false, false);
    }

    public static void Save(double width, bool decided, bool collapsed)
    {
        try
        {
            Directory.CreateDirectory(Path.GetDirectoryName(StateFile)!);
            File.WriteAllText(StateFile, JsonSerializer.Serialize(new { width, decided, collapsed }));
        }
        catch (Exception) { }
    }
}
