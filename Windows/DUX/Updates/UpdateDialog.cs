// The dialog of an update, from looking to installing: "Checking for updates…", then what was found (the new
// version with its release notes, or that this is the newest, or why it could not look), then the download with
// its progress, then "Install and Relaunch". As on the Mac, nothing is fetched or installed without the person's
// word: Install Update, Skip This Version or Remind Me Later.
using System;
using System.Threading;
using System.Threading.Tasks;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Automation;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Markup;
using Microsoft.UI.Xaml.Media;

namespace Dux.Updates;

public enum UpdateChoice { Nothing, Later, Skip, Install }

public sealed class UpdateDialog
{
    private enum Stage { Looking, Told, Offer, Fetching, Ready, Failed }
    private const string Markup = "<Border xmlns='http://schemas.microsoft.com/winfx/2006/xaml/presentation'";

    private readonly ContentDialog dialog = new();
    private readonly Updater updater;
    private readonly TextBlock text = new() { TextWrapping = TextWrapping.Wrap };
    private readonly TextBlock notesTitle = new() { Text = "Release notes", Margin = new Thickness(0, 14, 0, 6) };
    private readonly TextBlock notes = new() { TextWrapping = TextWrapping.Wrap, IsTextSelectionEnabled = true };
    // (The two whose colours are the theme's are made from markup: a brush looked up in code stays what it was when the theme changes.)
    private readonly Border notesBox = (Border)XamlReader.Load(Markup + " CornerRadius='6' BorderThickness='1' Background='{ThemeResource CardBackgroundFillColorDefaultBrush}' BorderBrush='{ThemeResource CardStrokeColorDefaultBrush}' />");
    private readonly ProgressBar bar = new() { Minimum = 0, Maximum = 1, Margin = new Thickness(0, 16, 0, 6), Visibility = Visibility.Collapsed };
    private readonly ProgressRing ring = new() { Width = 20, Height = 20, IsActive = false, Visibility = Visibility.Collapsed, VerticalAlignment = VerticalAlignment.Top, Margin = new Thickness(0, 0, 12, 0) };
    private readonly TextBlock status = (TextBlock)XamlReader.Load(Markup.Replace("<Border", "<TextBlock") + " TextWrapping='Wrap' Visibility='Collapsed' Style='{ThemeResource CaptionTextBlockStyle}' Foreground='{ThemeResource TextFillColorSecondaryBrush}' />");
    private readonly InfoBar problem = new() { Severity = InfoBarSeverity.Error, IsOpen = false, IsClosable = false, Margin = new Thickness(0, 14, 0, 0) };
    private CancellationTokenSource cancel = new();
    private Stage stage;
    private UpdateAnswer? answer;

    /// <summary>What the person chose; with Install, the verified installer is `File`.</summary>
    public UpdateChoice Choice { get; private set; } = UpdateChoice.Nothing;
    public string? File { get; private set; }
    public UpdateAnswer? Answer => answer;

    private static Style Style(string name) => (Style)Application.Current.Resources[name];

    public UpdateDialog(Updater updater, XamlRoot root)
    {
        this.updater = updater;
        dialog.XamlRoot = root;
        dialog.DefaultButton = ContentDialogButton.Primary;
        AutomationProperties.SetAutomationId(dialog, "Update.Dialog");
        AutomationProperties.SetAutomationId(text, "Update.Text");
        AutomationProperties.SetAutomationId(notes, "Update.Notes");
        AutomationProperties.SetAutomationId(status, "Update.Status");
        AutomationProperties.SetAutomationId(problem, "Update.Problem");
        AutomationProperties.SetAutomationId(bar, "Update.Progress");
        AutomationProperties.SetName(bar, "Download");
        notesTitle.Style = Style("BodyStrongTextBlockStyle");
        notesBox.Child = new ScrollViewer { MaxHeight = 220, VerticalScrollBarVisibility = ScrollBarVisibility.Auto, HorizontalScrollMode = ScrollMode.Disabled, Padding = new Thickness(14, 10, 14, 10), Content = notes };
        var first = new Grid();
        first.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
        first.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
        first.Children.Add(ring);
        Grid.SetColumn(text, 1);
        first.Children.Add(text);
        var panel = new StackPanel { MinWidth = 420, MaxWidth = 500 };
        panel.Children.Add(first);
        panel.Children.Add(notesTitle);
        panel.Children.Add(notesBox);
        panel.Children.Add(bar);
        panel.Children.Add(status);
        panel.Children.Add(problem);
        dialog.Content = panel;
        dialog.PrimaryButtonClick += OnPrimary;
        dialog.SecondaryButtonClick += (_, _) => { if (stage == Stage.Offer) Choice = UpdateChoice.Skip; };
        dialog.CloseButtonClick += (_, _) => { if (stage is Stage.Offer or Stage.Ready or Stage.Fetching) Choice = UpdateChoice.Later; };
        dialog.Closed += (_, _) => cancel.Cancel();
    }

    /// <summary>Looks for an update while saying so, then shows what was found. For "Check for Updates…".</summary>
    public async Task<UpdateChoice> LookAndShowAsync(Func<Task<UpdateAnswer>> look)
    {
        Show(Stage.Looking);
        var shown = dialog.ShowAsync();
        try
        {
            var found = await look();
            if (cancel.IsCancellationRequested) return Choice;
            if (found.Kind == UpdateAnswerKind.Newer) Offer(found);
            else Tell("You're up to date", found.Kind == UpdateAnswerKind.NotForThisComputer
                ? $"DUX {found.Release.Name(updater.Build.Version)} is out, but not yet for this kind of processor. DUX {UpdateFeed.Name(updater.Build.Version, found.Release.Version)} is the newest version for this PC."
                : $"DUX {UpdateFeed.Name(updater.Build.Version, found.Release.Version)} is the newest version there is.");
        }
        catch (UpdateException e) { if (!cancel.IsCancellationRequested) Fail("DUX could not look for updates", e.Message); }
        catch (OperationCanceledException) { }
        await shown;
        return Choice;
    }

    /// <summary>Shows an update that was found. For the check the app makes by itself.</summary>
    public async Task<UpdateChoice> OfferAsync(UpdateAnswer found)
    {
        Offer(found);
        await dialog.ShowAsync();
        return Choice;
    }

    /// <summary>Says one thing, with a button to close. For what there is to say when no update is at hand.</summary>
    public async Task SayAsync(string title, string words, bool failure)
    {
        if (failure) Fail(title, words); else Tell(title, words);
        await dialog.ShowAsync();
    }

    private void Tell(string title, string words)
    {
        dialog.Title = title;
        text.Text = words;
        Show(Stage.Told);
    }

    private void Fail(string title, string words)
    {
        dialog.Title = title;
        text.Text = "";
        problem.Message = words;
        Show(Stage.Failed);
    }

    private void Offer(UpdateAnswer found)
    {
        answer = found;
        dialog.Title = "A new version of DUX is available";
        text.Text = $"DUX {found.Release.Name(updater.Build.Version)} is available. You have {UpdateFeed.Name(updater.Build.Version, found.Release.Version)}. Would you like to install it now?";
        notes.Text = found.Release.Notes;
        Show(Stage.Offer);
    }

    private void Show(Stage now)
    {
        stage = now;
        var offered = now is Stage.Offer or Stage.Fetching or Stage.Ready || (now == Stage.Failed && answer != null);
        var hasNotes = offered && notes.Text.Length > 0;
        ring.IsActive = now == Stage.Looking;
        ring.Visibility = now == Stage.Looking ? Visibility.Visible : Visibility.Collapsed;
        text.Visibility = text.Text.Length > 0 || now == Stage.Looking ? Visibility.Visible : Visibility.Collapsed;
        notesTitle.Visibility = notesBox.Visibility = hasNotes ? Visibility.Visible : Visibility.Collapsed;
        bar.Visibility = now is Stage.Fetching or Stage.Ready ? Visibility.Visible : Visibility.Collapsed;
        status.Visibility = now is Stage.Fetching or Stage.Ready ? Visibility.Visible : Visibility.Collapsed;
        problem.IsOpen = now == Stage.Failed;
        dialog.IsPrimaryButtonEnabled = now != Stage.Fetching;
        switch (now)
        {
            case Stage.Looking:
                dialog.Title = "Checking for updates…";
                text.Text = "Asking for the newest version of DUX.";
                Buttons("", "", "Cancel");
                break;
            case Stage.Told: Buttons("", "", "OK"); break;
            case Stage.Failed: Buttons(answer != null ? "Try Again" : "", "", "Close"); break;
            case Stage.Offer: Buttons("Install Update", "Skip This Version", "Remind Me Later"); break;
            case Stage.Fetching: Buttons("", "", "Cancel"); break;
            case Stage.Ready: Buttons("Install and Relaunch", "", "Later"); break;
        }
    }

    private void Buttons(string primary, string secondary, string close)
    {
        dialog.PrimaryButtonText = primary;
        dialog.SecondaryButtonText = secondary;
        dialog.CloseButtonText = close;
        dialog.DefaultButton = primary.Length > 0 ? ContentDialogButton.Primary : ContentDialogButton.Close;
    }

    private void OnPrimary(ContentDialog sender, ContentDialogButtonClickEventArgs args)
    {
        if (stage == Stage.Ready) { Choice = UpdateChoice.Install; return; }
        if (answer?.Installer == null) return;
        // Install Update, or Try Again: the dialog stays, and shows the download.
        args.Cancel = true;
        _ = Fetch(answer.Installer);
    }

    private static string Megabytes(long bytes) => (bytes / (1024.0 * 1024.0)).ToString("0", System.Globalization.CultureInfo.InvariantCulture);

    private async Task Fetch(UpdateInstaller installer)
    {
        cancel = new CancellationTokenSource();
        bar.IsIndeterminate = false;
        bar.Value = 0;
        status.Text = $"Downloading DUX {answer!.Release.Name(updater.Build.Version)}…";
        Show(Stage.Fetching);
        // (Progress is reported on the window's thread: the object is made on it.)
        var progress = new Progress<long>(done =>
        {
            if (stage != Stage.Fetching) return;
            bar.Value = Math.Min(1, done / (double)installer.Size);
            status.Text = $"Downloading DUX {answer!.Release.Name(updater.Build.Version)}: {Megabytes(done)} of {Megabytes(installer.Size)} MB";
        });
        try
        {
            File = await updater.DownloadAsync(installer, progress, cancel.Token);
            bar.Value = 1;
            status.Text = $"DUX {answer!.Release.Name(updater.Build.Version)} is downloaded and checked. Installing closes DUX, runs the installer and opens the new version.";
            Show(Stage.Ready);
        }
        catch (UpdateException e) { problem.Title = "The update was not installed"; problem.Message = e.Message; Show(Stage.Failed); }
        catch (OperationCanceledException) { }
    }
}
