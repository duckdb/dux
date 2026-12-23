using System.Linq;
using System.Runtime.InteropServices;
using Microsoft.UI.Xaml;

namespace Dux;

public partial class App : Application
{
    private Window? window;
    /// The app's identity on the task bar: its windows are one group, and the Start menu's shortcut (which carries the same name) is theirs.
    public const string Identity = "DuckDB.DUX";
    [DllImport("shell32.dll", CharSet = CharSet.Unicode)] private static extern int SetCurrentProcessExplicitAppUserModelID(string id);

    public App()
    {
        SetCurrentProcessExplicitAppUserModelID(Identity);
        InitializeComponent();
        // (What the window says when it stops goes beside the log that DUX_LOG names, as the core's does.)
        UnhandledException += (_, e) => Say(e.Message + "\n" + e.Exception);
        System.AppDomain.CurrentDomain.UnhandledException += (_, e) => Say(e.ExceptionObject?.ToString() ?? "");
    }
    /// A line for the window's log, when DUX_LOG names one.
    public static void Say(string text)
    {
        var log = System.Environment.GetEnvironmentVariable("DUX_LOG");
        if (string.IsNullOrEmpty(log)) return;
        try { System.IO.File.AppendAllText(log + ".window", text + "\n"); } catch (System.IO.IOException) { }
    }

    protected override void OnLaunched(LaunchActivatedEventArgs args)
    {
        var arguments = System.Environment.GetCommandLineArgs().Skip(1).ToArray();
        // (Every window is a copy of the program. One that is started while others run and has only files for
        // them, or a database that a window has open, gives them to that window and ends: the core decides.)
        if (!Core.Launch(arguments)) { Exit(); return; }
        window = new MainWindow(arguments);
        window.Activate();
    }
}
