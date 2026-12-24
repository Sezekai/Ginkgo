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
        var args = Environment.GetCommandLineArgs();
        // --quit: ask the Ginkgo that's open to close properly; never opens a window (updates and Tether use this)
        if (args.Contains("--quit")) { AskToQuit(); Shutdown(0); return; }
        // the build's update test (UPDATES.md "Test hooks"): no window, an exit code says how it went
        if (args.Contains("--selftest-update-done")) { Shutdown(SelfTestDone()); return; }
        if (args.Contains("--selftest-update")) { ShutdownMode = ShutdownMode.OnExplicitShutdown; _ = RunUpdateSelfTest(); return; }
        if (!Smoke && !TakeInstance()) { Shutdown(); return; }
        // scroll bars reach the edge of the window or pop-out they are in
        EventManager.RegisterClassHandler(typeof(System.Windows.Controls.ScrollViewer), FrameworkElement.LoadedEvent, new RoutedEventHandler((s2, _) => EdgeScroll.Fit((System.Windows.Controls.ScrollViewer)s2)));
        var settings = AppSettings.Load();
        ThemeKit.Apply(settings.Theme, settings.Look);
        if (!AppSettings.Exists && Environment.GetEnvironmentVariable("GINKGO_ROOT") is { Length: > 0 } testRoot)
        {
            // a library named from outside (the build's update test): no first-run questions
            settings.LibraryRoot = testRoot; settings.CacheDir = System.IO.Path.Combine(AppPaths.Data, "cache");
            System.IO.Directory.CreateDirectory(testRoot);
            settings.Save();
        }
        else if (!AppSettings.Exists && !Smoke)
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

    // ---- updates: --quit and the build's update test ----

    /// <summary>This build's version for updates ("1.0.n"), or "dev" for a build made outside GitHub.</summary>
    public static string AppVersion
    {
        get
        {
            var v = System.Reflection.Assembly.GetEntryAssembly()?.GetName().Version;
            return v is null || (v.Major == 0 && v.Minor == 0 && v.Build <= 0) ? "dev" : $"{v.Major}.{v.Minor}.{Math.Max(0, v.Build)}";
        }
    }

    /// <summary>Tells the open Ginkgo (if there is one) to close the normal way, as if its window was closed.</summary>
    private static void AskToQuit()
    {
        try
        {
            string user = Environment.UserName.Replace('\\', '_');
            if (System.Threading.EventWaitHandle.TryOpenExisting($"Local\\{InstanceName}.{user}.quit", out var quit))
                using (quit) quit.Set();
        }
        catch { }
    }

    /// <summary>Closes this Ginkgo the normal way (everything saved): any dialogs first, then the main window.</summary>
    public static void QuitProperly()
    {
        var app = Current;
        if (app is null) return;
        foreach (Window w in app.Windows.Cast<Window>().ToList())
            if (!ReferenceEquals(w, app.MainWindow)) try { w.Close(); } catch { }
        if (app.MainWindow is { IsLoaded: true } main) main.Close(); else app.Shutdown();
    }

    private static int SelfTestDone()
    {
        try
        {
            System.IO.Directory.CreateDirectory(AppPaths.Logs);
            System.IO.File.WriteAllText(System.IO.Path.Combine(AppPaths.Logs, "update-selftest.txt"), $"UPDATED {AppVersion}");
            return 0;
        }
        catch { return 4; }
    }

    private async System.Threading.Tasks.Task RunUpdateSelfTest()
    {
        int code = 0;
        string pretend = Environment.GetEnvironmentVariable("GINKGO_PRETEND_VERSION") is { Length: > 0 } pv ? pv : "0.0.1";
        string? api = Environment.GetEnvironmentVariable("GINKGO_UPDATE_API") is { Length: > 0 } a ? a : null;
        var log = new System.Text.StringBuilder();
        var upd = new Sezekai.Updates.AppUpdater(new Sezekai.Updates.UpdateConfig("Ginkgo", "Sezekai/Ginkgo", pretend, s => log.AppendLine(s), Api: api));
        try
        {
            var r = await upd.CheckAsync();
            if (!r.Newer) { code = 2; log.AppendLine($"not newer: {r.Version}"); }
            else
            {
                try { await upd.DownloadAsync(r, null, default); }
                catch (Exception ex) { code = 3; log.AppendLine(ex.Message); }
                if (code == 0)
                {
                    try { upd.Install(restart: true, restartArgs: "--selftest-update-done"); }
                    catch (Exception ex) { code = 4; log.AppendLine(ex.Message); }
                }
            }
        }
        catch (Exception ex) { code = 2; log.AppendLine(ex.Message); }
        try { System.IO.Directory.CreateDirectory(AppPaths.Logs); System.IO.File.WriteAllText(System.IO.Path.Combine(AppPaths.Logs, "update-selftest-old.txt"), log.ToString()); } catch { }
        Shutdown(code);
    }

    // ---- one Ginkgo at a time: starting it again brings the open one forward ----

    private static System.Threading.Mutex? _instance;
    private static System.Threading.EventWaitHandle? _wake;
    private static System.Threading.EventWaitHandle? _quit;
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
            // --quit from another start (an update, or Tether): close the normal way
            _quit = new System.Threading.EventWaitHandle(false, System.Threading.EventResetMode.AutoReset, $"Local\\{InstanceName}.{user}.quit");
            new System.Threading.Thread(() =>
            {
                try { _quit.WaitOne(); } catch { return; }
                Current?.Dispatcher.BeginInvoke(QuitProperly);
            }) { IsBackground = true, Name = "Ginkgo: asked to quit" }.Start();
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
    private static string LogPath => System.IO.Path.Combine(AppPaths.Data, "crash.log");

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
        string log = System.IO.Path.Combine(AppPaths.Data, "crash.log");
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
