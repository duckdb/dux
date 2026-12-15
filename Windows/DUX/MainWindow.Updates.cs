// Updates, in the window: the menu behind "More" in the title bar (Check for Updates…, Check for updates
// automatically, and the version of this copy), the check the app makes by itself about once a day, and what
// happens when the person says Install and Relaunch. What is looked for, checked and run is in Updates\.
using System;
using System.Linq;
using System.Threading;
using System.Threading.Tasks;
using Dux.Updates;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Controls;

namespace Dux;

public sealed partial class MainWindow
{
    private Updater? updater;
    private UpdateSettings updateSettings = new();
    private string updatesOff = "";
    private bool updateDialogOpen, updateLooking;
    private readonly DispatcherTimer updateTimer = new();

    /// <summary>Takes what is for the updater out of the program's arguments (the rest are files to open).</summary>
    private static string[] WithoutUpdateArguments(string[] arguments, out string? failed)
    {
        failed = arguments.FirstOrDefault(a => a.StartsWith(Updater.FailedArgument, StringComparison.Ordinal))?.Substring(Updater.FailedArgument.Length);
        return arguments.Where(a => !a.StartsWith(Updater.FailedArgument, StringComparison.Ordinal)).ToArray();
    }

    private void StartUpdates(string? failed)
    {
        var build = UpdateBuild.OfThisApp();
        var version = $"dux {build.Version.Major}.{build.Version.Minor}.{build.Version.Build} (build {build.Version.Revision})";
        UpdateVersionItem.Text = version;
        // A copy updates itself when it was built with a feed and a key, and is where the installer put it.
        if (!build.IsOn) updatesOff = "This build of dux does not update itself";
        else if (!Updater.IsInstalledCopy(AppContext.BaseDirectory, Updater.InstalledFolder())) updatesOff = "This copy was not installed, and does not update itself";
        UpdateCheckItem.IsEnabled = updatesOff.Length == 0;
        UpdateAutomaticItem.IsEnabled = updatesOff.Length == 0;
        UpdateOffItem.Text = updatesOff;
        UpdateOffItem.Visibility = updatesOff.Length > 0 ? Visibility.Visible : Visibility.Collapsed;
        if (updatesOff.Length > 0) return;

        updater = new Updater(build, UpdateBuild.Architecture, UpdateSettings.Folder);
        updateSettings = UpdateSettings.Load(updater.Folder);
        UpdateAutomaticItem.IsChecked = updateSettings.Automatic;
        ToolTipService.SetToolTip(UpdateAutomaticItem, $"About once a day dux asks {build.Feed!.Host} for a small file that names the newest version. The request says that dux asks, and its version; nothing about you or your data.");
        if (failed != null)
            Root.Loaded += async (_, _) => await SayAboutUpdates("The update was not installed", $"Windows Installer could not install the update (it answered {failed}). This is the version that was here before. Check for Updates… tries again.", true);
        else updater.Tidy();
        // By itself: a little after the window is there, and then whenever a day has gone by since the last time.
        updateTimer.Interval = TimeSpan.FromSeconds(8);
        updateTimer.Tick += async (_, _) =>
        {
            updateTimer.Interval = TimeSpan.FromMinutes(30);
            await CheckForUpdates(false);
        };
        updateTimer.Start();
    }

    private void OnMoreOpening(object sender, object e)
    {
        if (updater == null) return;
        updateSettings = UpdateSettings.Load(updater.Folder);
        UpdateAutomaticItem.IsChecked = updateSettings.Automatic;
    }

    private void OnUpdateAutomatic(object sender, RoutedEventArgs e)
    {
        if (updater == null) return;
        updateSettings = UpdateSettings.Load(updater.Folder);
        updateSettings.Automatic = UpdateAutomaticItem.IsChecked;
        updateSettings.Save(updater.Folder);
    }

    private async void OnCheckForUpdates(object sender, RoutedEventArgs e) => await CheckForUpdates(true);

    /// <summary>Looks for an update. By hand: says what it does and what it found, whatever that is. By itself: only
    /// when a day has gone by and the checks are on, and it speaks up only for an update the person did not skip.</summary>
    private async Task CheckForUpdates(bool byHand)
    {
        if (updater == null || closed || updateDialogOpen || Root.XamlRoot == null) return;
        // (Read anew: another window of the app may have looked, or the person switched the checks off there.)
        updateSettings = UpdateSettings.Load(updater.Folder);
        UpdateAnswer? found = null;
        if (!byHand)
        {
            // By itself: quietly. While it asks, a check made by hand is not held up; when that one came first, this one is dropped.
            if (updateLooking || !updateSettings.IsDue(DateTime.UtcNow)) return;
            updateLooking = true;
            try { found = await Look(); }
            catch (UpdateException) { return; }     // (it fails quietly, and tries again later)
            finally { updateLooking = false; }
            if (found.Kind != UpdateAnswerKind.Newer || found.Release.Version.ToString() == updateSettings.Skipped) return;
            if (updateDialogOpen || closed || Root.XamlRoot == null) return;
        }
        updateDialogOpen = true;
        try
        {
            var dialog = new UpdateDialog(updater, Root.XamlRoot);
            var choice = found == null ? await dialog.LookAndShowAsync(Look) : await dialog.OfferAsync(found);
            if (choice == UpdateChoice.Skip && dialog.Answer != null)
            {
                updateSettings.Skipped = dialog.Answer.Release.Version.ToString();
                updateSettings.Save(updater.Folder);
            }
            else if (choice == UpdateChoice.Install && dialog.File != null && dialog.Answer?.Installer != null)
            {
                try
                {
                    updater.Install(dialog.File, dialog.Answer.Installer, AppContext.BaseDirectory);
                    LeaveForUpdate();
                }
                catch (UpdateException problem) { await new UpdateDialog(updater, Root.XamlRoot).SayAsync("The update was not installed", problem.Message, true); }
            }
        }
        // (Another dialog of the window is open: a check made by hand cannot be, and one made by itself comes again.)
        catch (System.Runtime.InteropServices.COMException) { }
        finally { updateDialogOpen = false; }
    }

    private async Task<UpdateAnswer> Look()
    {
        var found = await updater!.CheckAsync(CancellationToken.None);
        updateSettings.LastCheck = DateTime.UtcNow;
        updateSettings.Save(updater.Folder);
        return found;
    }

    private async Task SayAboutUpdates(string title, string words, bool failure)
    {
        if (updater == null || updateDialogOpen || Root.XamlRoot == null) return;
        updateDialogOpen = true;
        try { await new UpdateDialog(updater, Root.XamlRoot).SayAsync(title, words, failure); }
        catch (System.Runtime.InteropServices.COMException) { }
        finally { updateDialogOpen = false; }
    }

    /// <summary>Every window of the app closes, as when a person closes it (the database is closed and the model's
    /// helper stopped first); what was started in Updater.Install waits for that and then runs the installer.</summary>
    private void LeaveForUpdate()
    {
        Updater.CloseOtherWindows(AppContext.BaseDirectory);
        if (closed) return;
        closed = true;
        Placement.Save(this, handle);
        foreach (var map in System.Linq.Enumerable.ToList(MapWindow.Open)) map.Close();
        AppWindow.Hide();
        Core.Call("close");
    }
}
