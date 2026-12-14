using System.Windows;

namespace Ginkgo.App;

/// <summary>Whether a newer build is out: looked at once, a little after start-up, and shown as a button in the status bar.</summary>
public partial class MainWindow
{
    public UpdateCheck.Latest? NewerBuild { get; private set; }
    public event Action? UpdateChecked;

    private void InitUpdates()
    {
        if (App.Smoke || !_settings.CheckForUpdates) return;
        // after the start-up's busy part, so it never slows it
        _ = Task.Delay(TimeSpan.FromSeconds(20)).ContinueWith(_ => Dispatcher.InvokeAsync(() => CheckForUpdatesAsync()));
    }

    /// <summary>Looks for a newer build; true when one was found.</summary>
    public async Task<bool?> CheckForUpdatesAsync()
    {
        var latest = await UpdateCheck.FetchAsync();
        if (latest is null) { UpdateChecked?.Invoke(); return null; }
        NewerBuild = UpdateCheck.IsNewer(latest) ? latest : null;
        if (NewerBuild is { } n)
        {
            NewBuildBtn.Content = $"Update available: {n.Version.ToString(3)}";
            NewBuildBtn.ToolTip = $"You have {UpdateCheck.CurrentText}. Opens the download page for {n.Version.ToString(3)} (you install it yourself)." +
                                (n.Notes.Length > 0 ? "\n\nLatest change: " + (n.Notes.Length > 300 ? n.Notes[..300] + "…" : n.Notes) : "");
            NewBuildBtn.Visibility = Visibility.Visible;
        }
        else NewBuildBtn.Visibility = Visibility.Collapsed;
        UpdateChecked?.Invoke();
        return NewerBuild is not null;
    }

    private void OnUpdateClick(object sender, RoutedEventArgs e) => UpdateCheck.OpenDownloadPage();
}
