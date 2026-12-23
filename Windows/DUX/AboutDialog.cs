// About dux: the app's name and what it stands for, its version, the DuckDB inside, and whose work is in it,
// each with its licence (the files are beside the program, in Licenses). The words are the core's (Workbench's
// AboutOutline, which also has the Mac's).
using System;
using System.IO;
using System.Text.Json;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Automation;
using Microsoft.UI.Xaml.Automation.Peers;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Media.Imaging;

namespace Dux;

internal static class AboutDialog
{
    public static ContentDialog Make(FrameworkElement root, out Action themed)
    {
        var about = Core.Call("about");
        var panel = new StackPanel { Spacing = 6, MinWidth = 420, Margin = new Thickness(0, 0, 18, 0) };
        var head = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 14, Margin = new Thickness(0, 0, 0, 6) };
        // (The icon as the title bar has it: the one for the window's surface, from the icon file's large picture.)
        var picture = new Image { Width = 56, Height = 56 };
        void Icon()
        {
            try { picture.Source = WindowIcon.PictureOf(WindowIcon.ForWindow(root.ActualTheme == ElementTheme.Dark), 128); } catch (Exception) { picture.Source = null; }
            picture.Visibility = picture.Source != null ? Visibility.Visible : Visibility.Collapsed;
        }
        Icon();
        head.Children.Add(picture);
        var names = new StackPanel { VerticalAlignment = VerticalAlignment.Center };
        var name = new TextBlock { Text = about.Text("name"), Style = Ui.Style("TitleTextBlockStyle") };
        Ui.Name(name, "About.Name", about.Text("name"));
        names.Children.Add(name);
        var version = new TextBlock { Text = about.Text("version"), Foreground = Ui.Secondary, IsTextSelectionEnabled = true };
        Ui.Name(version, "About.Version", about.Text("version"));
        names.Children.Add(version);
        head.Children.Add(names);
        panel.Children.Add(head);
        var credits = new TextBlock { Text = about.Text("credits"), TextWrapping = TextWrapping.Wrap, IsTextSelectionEnabled = true, LineHeight = 20 };
        Ui.Name(credits, "About.Credits", about.Text("credits"));
        panel.Children.Add(credits);

        var title = new TextBlock { Text = "Acknowledgements", Style = Ui.Style("BodyStrongTextBlockStyle"), Margin = new Thickness(0, 12, 0, 2) };
        AutomationProperties.SetHeadingLevel(title, AutomationHeadingLevel.Level2);
        panel.Children.Add(title);
        var quiet = new System.Collections.Generic.List<TextBlock> { version };
        var number = 0;
        var parts = about.Part("parts") is JsonElement listed ? new System.Collections.Generic.List<JsonElement>(listed.EnumerateArray()) : new System.Collections.Generic.List<JsonElement>();
        foreach (var part in parts)
        {
            var row = new Grid { ColumnSpacing = 12 };
            row.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
            row.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
            var words = new StackPanel { VerticalAlignment = VerticalAlignment.Center };
            words.Children.Add(new TextBlock { Text = part.Text("name") });
            var what = Ui.Caption(part.Text("what"));
            quiet.Add(what);
            words.Children.Add(what);
            row.Children.Add(words);
            var file = part.Text("file");
            if (file.Length > 0)
            {
                var licence = new HyperlinkButton { Content = "Licence", Padding = new Thickness(8, 4, 8, 4), VerticalAlignment = VerticalAlignment.Center };
                Ui.Name(licence, "About.Licence." + number, "Licence of " + part.Text("name"));
                licence.Click += (_, _) => Open(file);
                Grid.SetColumn(licence, 1);
                row.Children.Add(licence);
            }
            number++;
            panel.Children.Add(row);
        }
        var source = new HyperlinkButton { Content = "Source code: github.com/duckdb/dux", Padding = new Thickness(0, 4, 8, 4), Margin = new Thickness(0, 8, 0, 0) };
        Ui.Name(source, "About.Source", "Source code: github.com/duckdb/dux");
        var address = about.Text("source");
        source.Click += (_, _) => MainWindow.Browse(address);
        panel.Children.Add(source);

        var dialog = new ContentDialog
        {
            XamlRoot = root.XamlRoot, RequestedTheme = Ui.Theme, CloseButtonText = "OK", DefaultButton = ContentDialogButton.Close,
            Content = new ScrollViewer { Content = panel, VerticalScrollBarVisibility = ScrollBarVisibility.Auto, MaxHeight = 520 },
        };
        // (A brush fetched in code is the theme's of that moment: the window says when there is another.)
        themed = () => { foreach (var text in quiet) text.Foreground = Ui.Secondary; Icon(); };
        AutomationProperties.SetAutomationId(dialog, "About.Dialog");
        AutomationProperties.SetName(dialog, "About " + about.Text("name"));
        return dialog;
    }

    /// <summary>A licence's file, in the program the person reads text files with. Only a file of the app's own folder of licences.</summary>
    private static async void Open(string file)
    {
        try
        {
            var folder = Path.GetFullPath(Path.Combine(AppContext.BaseDirectory, "Licenses")) + Path.DirectorySeparatorChar;
            var full = Path.GetFullPath(file);
            if (!full.StartsWith(folder, StringComparison.OrdinalIgnoreCase) || !File.Exists(full)) return;
            await Windows.System.Launcher.LaunchFileAsync(await Windows.Storage.StorageFile.GetFileFromPathAsync(full));
        }
        catch (Exception) { }
    }
}
