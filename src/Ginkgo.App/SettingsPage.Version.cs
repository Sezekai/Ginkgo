using System.Windows;
using System.Windows.Controls;

namespace Ginkgo.App;

/// <summary>Settings › Version: which build this is, and a newer one if there is one.</summary>
public partial class SettingsPage
{
    private readonly TextBlock _verState = new() { TextWrapping = TextWrapping.Wrap, Margin = new Thickness(0, 4, 0, 6) };
    private readonly Button _verUpdate = new() { Height = 28, Margin = new Thickness(0, 0, 6, 0), Visibility = Visibility.Collapsed };

    private void BuildVersion()
    {
        _verState.Foreground = ThemeKit.Brush("Dim");
        VersionPanel.Children.Add(new TextBlock { Text = "Ginkgo " + UpdateCheck.CurrentText, Foreground = ThemeKit.Brush("Text"), FontWeight = FontWeights.SemiBold });
        VersionPanel.Children.Add(_verState);
        var check = new Button { Content = "Check for updates", Height = 28, Margin = new Thickness(0, 0, 6, 0) };
        check.Click += async (_, _) =>
        {
            check.IsEnabled = false; _verState.Text = "Looking…";
            var r = await _main.CheckForUpdatesAsync();
            check.IsEnabled = true;
            if (r is null) _verState.Text = "Couldn't reach GitHub just now. Try again later.";
            ShowVersion(r is not null);
        };
        _verUpdate.Click += (_, _) => UpdateCheck.OpenDownloadPage();
        var row = new WrapPanel();
        row.Children.Add(_verUpdate); row.Children.Add(check);
        VersionPanel.Children.Add(row);
        var auto = new CheckBox { Content = "Look for updates when Ginkgo starts", Foreground = ThemeKit.Brush("Text"), IsChecked = _s.CheckForUpdates, Margin = new Thickness(0, 8, 0, 0) };
        auto.Click += (_, _) => { _s.CheckForUpdates = auto.IsChecked == true; _main.ApplySettings(); };
        VersionPanel.Children.Add(auto); Reg(auto, nameof(AppSettings.CheckForUpdates));
        _main.UpdateChecked += () => Dispatcher.BeginInvoke(() => ShowVersion(true));
        ShowVersion(false);
    }

    private void ShowVersion(bool looked)
    {
        if (_main.NewerBuild is { } n)
        {
            _verState.Text = $"A newer build is out: {n.Version.ToString(3)}" + (n.Built > DateTime.MinValue ? $" (made {n.Built.ToLocalTime():d MMM yyyy HH:mm})" : "") + ".";
            _verUpdate.Content = $"Download {n.Version.ToString(3)}";
            _verUpdate.Visibility = Visibility.Visible;
        }
        else
        {
            _verUpdate.Visibility = Visibility.Collapsed;
            if (looked && _verState.Text != "Couldn't reach GitHub just now. Try again later.") _verState.Text = "This is the newest build.";
            else if (!looked) _verState.Text = "";
        }
    }
}
