using System.IO;
using System.Text.Json;
using System.Windows;
using System.Windows.Threading;
using Sezekai.Updates;

namespace Ginkgo.App;

/// <summary>
/// Updates from inside Ginkgo (app-standards updates kit): a look a few seconds after start-up and twice a day, a button in the
/// status bar when there's a newer version, the download with its progress, then the swap by the new release's apply-update.ps1.
/// After an update: "Updated to X" once; if the swap failed, why. Old program folders are tidied a minute after start-up.
/// </summary>
public partial class MainWindow
{
    public AppUpdater Updater { get; private set; } = null!;
    public Release? LatestRelease { get; private set; }
    /// <summary>"" (nothing going on), "downloading" or "ready".</summary>
    public string UpdateState { get; private set; } = "";
    public string? UpdateError { get; private set; }
    public event Action? UpdateChanged;
    private CancellationTokenSource? _updCts;
    private bool _installOnQuit;
    private UpdateWindow? _updWindow;
    private DispatcherTimer? _updTimer;

    private void InitUpdates()
    {
        Updater = new AppUpdater(new UpdateConfig("Ginkgo", "Sezekai/Ginkgo", App.AppVersion, s => UiWatch.Note("update: " + s)));
        if (App.Smoke) return;
        Loaded += (_, _) => ReportLastUpdate();
        // a minute after start-up: the old program folders go (the swap may still have needed them just after starting)
        _ = Task.Delay(TimeSpan.FromMinutes(1)).ContinueWith(_ => Updater.FinishOnStart());
        if (!_settings.CheckForUpdates) return;
        _ = Task.Delay(TimeSpan.FromSeconds(8)).ContinueWith(_ => Dispatcher.InvokeAsync(() => CheckForUpdatesAsync(quiet: true)));
        _updTimer = new DispatcherTimer(TimeSpan.FromHours(12), DispatcherPriority.Background, async (_, _) => { if (_settings.CheckForUpdates) await CheckForUpdatesAsync(quiet: true); }, Dispatcher);
        _updTimer.Start();
    }

    /// <summary>"Updated to X" once after an update; and if the last update didn't go in, why.</summary>
    private void ReportLastUpdate()
    {
        string now = App.AppVersion;
        try
        {
            var result = Path.Combine(AppUpdater.Work, "result.json");
            if (File.Exists(result))
            {
                using var doc = JsonDocument.Parse(File.ReadAllText(result).TrimStart('\uFEFF'));
                bool ok = doc.RootElement.TryGetProperty("ok", out var o) && o.ValueKind == JsonValueKind.True;
                string msg = doc.RootElement.TryGetProperty("message", out var m) ? m.GetString() ?? "" : "";
                if (!ok && msg.Length > 0)
                    MessageBox.Show(this, "The last update didn't go in.\n\n" + msg + "\n\nYou're still on " + now + ". The details are in update.log beside Ginkgo's App folder.", "Ginkgo update", MessageBoxButton.OK, MessageBoxImage.Warning);
            }
        }
        catch { }
        if (now != "dev" && _settings.LastVersion.Length > 0 && AppUpdater.IsNewer(now, _settings.LastVersion))
        {
            StatusText.Text = $"Updated to {now}.";
            NewBuildBtn.Content = $"Updated to {now}";
            NewBuildBtn.ToolTip = $"Ginkgo was updated from {_settings.LastVersion} to {now}.";
            NewBuildBtn.Visibility = Visibility.Visible;
            _ = Task.Delay(TimeSpan.FromSeconds(20)).ContinueWith(_ => Dispatcher.InvokeAsync(() => { if (LatestRelease is not { Newer: true }) NewBuildBtn.Visibility = Visibility.Collapsed; }));
        }
        if (now != "dev" && _settings.LastVersion != now) { _settings.LastVersion = now; SaveSettings(); }
    }

    /// <summary>Looks for a newer version; true when there is one, null when GitHub couldn't be reached.</summary>
    public async Task<bool?> CheckForUpdatesAsync(bool quiet = false)
    {
        try
        {
            LatestRelease = await Updater.CheckAsync();
            if (UpdateState == "") UpdateError = null;
        }
        catch (Exception ex)
        {
            if (!quiet) UpdateError = "GitHub couldn't be reached just now: " + ex.Message;
            ShowUpdateChip();
            return null;
        }
        ShowUpdateChip();
        if (quiet && LatestRelease is { Newer: true } r && UpdateState == "")
            StatusText.Text = $"Ginkgo {r.Version} is out (you have {App.AppVersion}): press Update in the status bar.";
        return LatestRelease.Newer;
    }

    /// <summary>The status bar's button: the newer version, the download's progress, or "ready".</summary>
    private void ShowUpdateChip()
    {
        UpdateChanged?.Invoke();
        if (UpdateState == "downloading")
        {
            var u = Updater;
            double f = u.Total > 0 ? (double)u.Received / u.Total : 0;
            NewBuildBtn.Content = $"Downloading update {f * 100:0}%";
            NewBuildBtn.ToolTip = $"{u.Received / 1048576.0:0.0} MB of {u.Total / 1048576.0:0.0} MB" + (u.TimeLeft is { } left ? $", {left:m\\:ss} left" : "") + ". Click for details or to stop.";
            NewBuildBtn.Visibility = Visibility.Visible;
            return;
        }
        if (UpdateState == "ready")
        {
            NewBuildBtn.Content = _installOnQuit ? $"Updates to {LatestRelease?.Version} when you quit" : $"Restart to update to {LatestRelease?.Version}";
            NewBuildBtn.ToolTip = "Downloaded and checked. Click to restart now.";
            NewBuildBtn.Visibility = Visibility.Visible;
            return;
        }
        if (LatestRelease is { Newer: true } r)
        {
            NewBuildBtn.Content = $"Update to {r.Version}";
            NewBuildBtn.ToolTip = $"You have {App.AppVersion}." + (r.Notes.Length > 0 ? "\n\nWhat's new: " + (r.Notes.Length > 300 ? r.Notes[..300] + "…" : r.Notes) : "");
            NewBuildBtn.Visibility = Visibility.Visible;
        }
        else if (!(NewBuildBtn.Content is string s && s.StartsWith("Updated to"))) NewBuildBtn.Visibility = Visibility.Collapsed;
    }

    private void OnUpdateClick(object sender, RoutedEventArgs e) => OpenUpdateWindow();

    /// <summary>The update window (asks first; shows the download; then restart or later).</summary>
    public void OpenUpdateWindow()
    {
        if (_updWindow is { IsLoaded: true }) { _updWindow.Activate(); return; }
        _updWindow = new UpdateWindow(this) { Owner = this };
        _updWindow.Closed += (_, _) => _updWindow = null;
        _updWindow.Show();
    }

    public async void StartDownload()
    {
        if (LatestRelease is not { Newer: true } r || UpdateState != "") return;
        UpdateState = "downloading"; UpdateError = null;
        _updCts = new CancellationTokenSource();
        ShowUpdateChip();
        var tick = new DispatcherTimer(TimeSpan.FromMilliseconds(300), DispatcherPriority.Background, (_, _) => ShowUpdateChip(), Dispatcher);
        tick.Start();
        try
        {
            await Task.Run(() => Updater.DownloadAsync(r, null, _updCts.Token));
            UpdateState = "ready";
        }
        catch (OperationCanceledException) { UpdateState = ""; StatusText.Text = "The update was stopped. Nothing was changed."; }
        catch (Exception ex) { UpdateState = ""; UpdateError = ex.Message; StatusText.Text = ex.Message; }
        finally { tick.Stop(); _updCts = null; }
        ShowUpdateChip();
        if (UpdateState == "ready" || UpdateError is not null) OpenUpdateWindow();
    }

    public void StopUpdate() => _updCts?.Cancel();

    /// <summary>Restart now: the install is started first. Only once it has started does Ginkgo stop its running file command
    /// (between files) and close the normal way (everything saved), then the new version opens. If the install can't start, the
    /// error is shown and Ginkgo, its jobs and the downloaded update stay as they were, ready to try again. "When I quit": the
    /// install starts as Ginkgo closes.</summary>
    public async void InstallUpdate(bool restartNow)
    {
        if (UpdateState != "ready") return;
        if (!restartNow) { _installOnQuit = true; ShowUpdateChip(); StatusText.Text = $"Ginkgo {LatestRelease?.Version} goes in when you quit."; return; }
        try { Updater.Install(restart: true); }
        catch (Exception ex)
        {
            UpdateError = ex.Message;          // UpdateState stays "ready": the same download can be tried again
            ShowUpdateChip();
            UiWatch.Note("update: couldn't start the install: " + ex.Message);
            MessageBox.Show(this, $"The update couldn't be started, so Ginkgo is staying open.\n\n{ex.Message}\n\nThe update is still downloaded: press Restart now to try again.", "Ginkgo update");
            OpenUpdateWindow();
            return;
        }
        _installOnQuit = false;
        if (_opRunning)
        {
            StatusText.Text = "Updating: stopping the file command after the file it's on…";
            _opStop = true;
            while (_opRunning) await Task.Delay(100);
        }
        App.QuitProperly();
    }

    /// <summary>On closing: an update kept for "When I quit" goes in now (Ginkgo isn't started again). An error is written to
    /// the log (crash.log, as an error Ginkgo carried on past).</summary>
    private void InstallOnQuit()
    {
        if (!_installOnQuit || UpdateState != "ready") return;
        _installOnQuit = false;
        try { Updater.Install(restart: false); }
        catch (Exception ex)
        {
            UiWatch.Note("update: couldn't start the install on quitting: " + ex.Message);
            App.LogError("installing the update when Ginkgo quit", ex);
        }
    }

    public static void OpenPage(string url)
    {
        try { System.Diagnostics.Process.Start(new System.Diagnostics.ProcessStartInfo(url.Length > 0 ? url : "https://github.com/Sezekai/Ginkgo/releases/latest") { UseShellExecute = true }); } catch { }
    }
}
