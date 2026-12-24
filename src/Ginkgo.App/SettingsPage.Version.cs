using System.Windows;
using System.Windows.Controls;

namespace Ginkgo.App;

/// <summary>Settings › Version: which build this is, Check for updates, and Update to X.</summary>
public partial class SettingsPage
{
    private readonly TextBlock _verState = new() { TextWrapping = TextWrapping.Wrap, Margin = new Thickness(0, 4, 0, 6) };
    private readonly Button _verUpdate = new() { Height = 28, Margin = new Thickness(0, 0, 6, 0), Visibility = Visibility.Collapsed };

    private void BuildVersion()
    {
        _verState.Foreground = ThemeKit.Brush("Dim");
        VersionPanel.Children.Add(new TextBlock { Text = "Ginkgo " + (App.AppVersion == "dev" ? "(a build made outside GitHub)" : App.AppVersion), Foreground = ThemeKit.Brush("Text"), FontWeight = FontWeights.SemiBold });
        VersionPanel.Children.Add(_verState);
        var check = new Button { Content = "Check for updates", Height = 28, Margin = new Thickness(0, 0, 6, 0) };
        check.Click += async (_, _) =>
        {
            check.IsEnabled = false; _verState.Text = "Looking…";
            var r = await _main.CheckForUpdatesAsync();
            check.IsEnabled = true;
            if (r is null) _verState.Text = _main.UpdateError ?? "GitHub couldn't be reached just now. Try again later.";
            else ShowVersion();
        };
        _verUpdate.Click += (_, _) => _main.OpenUpdateWindow();
        var row = new WrapPanel();
        row.Children.Add(_verUpdate); row.Children.Add(check);
        VersionPanel.Children.Add(row);
        var auto = new CheckBox { Content = "Look for updates when Ginkgo starts (and twice a day)", Foreground = ThemeKit.Brush("Text"), IsChecked = _s.CheckForUpdates, Margin = new Thickness(0, 8, 0, 0) };
        auto.Click += (_, _) => { _s.CheckForUpdates = auto.IsChecked == true; _main.ApplySettings(); };
        VersionPanel.Children.Add(auto); Reg(auto, nameof(AppSettings.CheckForUpdates));
        _main.UpdateChanged += () => Dispatcher.BeginInvoke(ShowVersion);
        ShowVersion();
    }

    private void ShowVersion()
    {
        var r = _main.LatestRelease;
        switch (_main.UpdateState)
        {
            case "downloading": _verState.Text = $"Downloading {r?.Version}…"; _verUpdate.Content = "Show the download"; _verUpdate.Visibility = Visibility.Visible; return;
            case "ready": _verState.Text = $"{r?.Version} is downloaded and checked."; _verUpdate.Content = "Install…"; _verUpdate.Visibility = Visibility.Visible; return;
        }
        if (r is { Newer: true })
        {
            _verState.Text = $"A newer version is out: {r.Version}.";
            _verUpdate.Content = $"Update to {r.Version}";
            _verUpdate.Visibility = Visibility.Visible;
        }
        else
        {
            _verUpdate.Visibility = Visibility.Collapsed;
            _verState.Text = r is null ? (_main.UpdateError ?? "") : "This is the newest version.";
        }
    }
}
