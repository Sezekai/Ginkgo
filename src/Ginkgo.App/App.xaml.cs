using System.Runtime;
using System.Windows;
namespace Ginkgo.App;
public partial class App : Application
{
    protected override void OnStartup(StartupEventArgs e)
    {
        // avoid long, screen-stopping full collections while the app is in use
        GCSettings.LatencyMode = GCLatencyMode.SustainedLowLatency;
        DispatcherUnhandledException += (_, a) => { Crashed(a.Exception); a.Handled = true; Shutdown(1); };
        MasonryView.ErrorLog = LogError;
        AppDomain.CurrentDomain.UnhandledException += (_, a) => Crashed(a.ExceptionObject as Exception);
        base.OnStartup(e);
        if (!Smoke && !TakeInstance()) { Shutdown(); return; }
        // scroll bars reach the edge of the window or pop-out they are in
        EventManager.RegisterClassHandler(typeof(System.Windows.Controls.ScrollViewer), FrameworkElement.LoadedEvent, new RoutedEventHandler((s2, _) => EdgeScroll.Fit((System.Windows.Controls.ScrollViewer)s2)));
        var settings = AppSettings.Load();
        ThemeKit.Apply(settings.Theme, settings.Look);
        if (!AppSettings.Exists && !Smoke)
        {
            // first run: library, folders to leave out, where the thumbnails go, and a theme
            ShutdownMode = ShutdownMode.OnExplicitShutdown;
            var first = new FirstRunWindow(settings);
            if (first.ShowDialog() != true) { Shutdown(); return; }
            settings.Save();
            ShutdownMode = ShutdownMode.OnMainWindowClose;
        }
        var w = new MainWindow();
        MainWindow = w;
        ShutdownMode = ShutdownMode.OnMainWindowClose;
        if (Smoke)
        {
            // the build's start-up check: open, run for a while, close (any error on the way fails the build)
            w.ContentRendered += async (_, _) => { await w.SmokeShots(); await System.Threading.Tasks.Task.Delay(8000); w.Close(); };
        }
        using (UiWatch.Step("showing the window: laying it out and drawing it the first time")) w.Show();
    }

    // ---- one Ginkgo at a time: starting it again brings the open one forward ----

    private static System.Threading.Mutex? _instance;
    private static System.Threading.EventWaitHandle? _wake;
    private const string InstanceName = "Ginkgo.SingleInstance.6f1c";

    /// <summary>True when this is the only Ginkgo. Otherwise the open one is told to come forward and this one ends. A restart
    /// (--restart) waits for the closing copy instead.</summary>
    private bool TakeInstance()
    {
        try
        {
            string user = Environment.UserName.Replace('\\', '_');
            _instance = new System.Threading.Mutex(false, $"Local\\{InstanceName}.{user}");
            bool mine;
            try { mine = _instance.WaitOne(Environment.GetCommandLineArgs().Contains("--restart") ? 15000 : 0); }
            catch (System.Threading.AbandonedMutexException) { mine = true; }
            _wake = new System.Threading.EventWaitHandle(false, System.Threading.EventResetMode.AutoReset, $"Local\\{InstanceName}.{user}.wake");
            if (!mine) { AllowSetForegroundWindow(-1); _wake.Set(); return false; }
            var t = new System.Threading.Thread(() =>
            {
                while (true)
                {
                    try { _wake.WaitOne(); } catch { return; }
                    Current?.Dispatcher.BeginInvoke(() => BringForward(Current.MainWindow));
                }
            }) { IsBackground = true, Name = "Ginkgo: another start" };
            t.Start();
            return true;
        }
        catch { return true; }          // if Windows won't say, just start
    }

    [System.Runtime.InteropServices.DllImport("user32.dll")] private static extern bool AllowSetForegroundWindow(int pid);

    private static void BringForward(Window? w)
    {
        if (w is null) return;
        if (w.WindowState == WindowState.Minimized) w.WindowState = WindowState.Normal;
        w.Show();
        w.Activate();
        w.Topmost = true; w.Topmost = false;           // past Windows' rule against windows taking focus
        w.Focus();
    }

    protected override void OnExit(ExitEventArgs e)
    {
        try { _instance?.ReleaseMutex(); } catch { }
        base.OnExit(e);
    }

    /// <summary>Started with --smoke (the build's start-up check): errors end the process with code 3 instead of showing a message.</summary>
    public static bool Smoke => Environment.GetCommandLineArgs().Contains("--smoke");
    private static int _crashed;
    private static string LogPath => System.IO.Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData), "Ginkgo", "crash.log");

    /// <summary>An error Ginkgo got past (it carries on): written to crash.log, at most a few times per run.</summary>
    public static void LogError(string where, Exception ex)
    {
        if (System.Threading.Interlocked.Increment(ref _logged) > 5) return;
        try
        {
            System.IO.Directory.CreateDirectory(System.IO.Path.GetDirectoryName(LogPath)!);
            System.IO.File.AppendAllText(LogPath, $"---- {DateTime.Now:yyyy-MM-dd HH:mm:ss} (carried on) {where}{Environment.NewLine}{ex}{Environment.NewLine}");
        }
        catch { }
    }
    private static int _logged;
    /// <summary>Something went wrong that nothing else caught: it is written to crash.log in Ginkgo's data folder and shown,
    /// instead of Ginkgo vanishing without a word.</summary>
    private static void Crashed(Exception? ex)
    {
        if (System.Threading.Interlocked.Exchange(ref _crashed, 1) == 1) return;
        string text = ex?.ToString() ?? "Unknown error";
        string log = System.IO.Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData), "Ginkgo", "crash.log");
        try
        {
            System.IO.Directory.CreateDirectory(System.IO.Path.GetDirectoryName(log)!);
            System.IO.File.AppendAllText(log, $"---- {DateTime.Now:yyyy-MM-dd HH:mm:ss}{Environment.NewLine}{text}{Environment.NewLine}");
        }
        catch { }
        if (Smoke) Environment.Exit(3);
        try { MessageBox.Show($"Ginkgo hit an error and has to close.\n\n{ex?.Message}\n\nThe details are in:\n{log}", "Ginkgo", MessageBoxButton.OK, MessageBoxImage.Error); }
        catch { }
    }

    /// <summary>Starts Ginkgo again (after something that needs a fresh start: a reset, moving the cache, a new library folder).</summary>
    public static void Restart()
    {
        try
        {
            string? exe = Environment.ProcessPath;
            // a moment's wait, so this copy has closed its files before the next one opens them
            if (exe is not null)
                System.Diagnostics.Process.Start(new System.Diagnostics.ProcessStartInfo("cmd.exe", $"/c ping 127.0.0.1 -n 3 > nul & start \"\" \"{exe}\" --restart")
                { CreateNoWindow = true, UseShellExecute = false, WindowStyle = System.Diagnostics.ProcessWindowStyle.Hidden });
        }
        catch { }
        Current.Shutdown();
    }
}
