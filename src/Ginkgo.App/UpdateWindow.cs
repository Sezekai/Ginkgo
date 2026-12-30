using System.Windows;
using System.Windows.Controls;
using System.Windows.Threading;
using Sezekai.Updates;

namespace Ginkgo.App;

/// <summary>
/// The update, start to finish: what's new and how big it is (nothing downloads until Update is pressed), then the download with
/// its full progress (bar, %, MB, speed, time so far, time left, Stop), then "Restart now" or "When I quit". It can be closed while
/// downloading: the status bar keeps showing the progress, and its button brings this back.
/// </summary>
public sealed class UpdateWindow : Window
{
    private readonly MainWindow _main;
    private readonly TextBlock _head = new() { FontSize = 15, FontWeight = FontWeights.SemiBold, TextWrapping = TextWrapping.Wrap };
    private readonly TextBlock _body = new() { TextWrapping = TextWrapping.Wrap, Margin = new Thickness(0, 8, 0, 0) };
    private readonly TextBox _notes = new() { IsReadOnly = true, TextWrapping = TextWrapping.Wrap, MaxHeight = 200, VerticalScrollBarVisibility = ScrollBarVisibility.Auto, BorderThickness = new Thickness(0), Margin = new Thickness(0, 4, 0, 0) };
    private readonly TextBlock _notesHead = new() { Text = "What's new", FontWeight = FontWeights.SemiBold, Margin = new Thickness(0, 12, 0, 0) };
    private readonly ProgressBar _bar = new() { Height = 8, Minimum = 0, Maximum = 1, Margin = new Thickness(0, 14, 0, 0) };
    private readonly TextBlock _line = new() { Margin = new Thickness(0, 6, 0, 0) };
    private readonly WrapPanel _buttons = new() { Margin = new Thickness(0, 16, 0, 0) };
    private readonly DispatcherTimer _tick;

    public UpdateWindow(MainWindow main)
    {
        _main = main;
        Title = "Update Ginkgo";
        Width = 560; SizeToContent = SizeToContent.Height; ResizeMode = ResizeMode.NoResize;
        WindowStartupLocation = WindowStartupLocation.CenterOwner; ShowInTaskbar = false;
        SetResourceReference(BackgroundProperty, "WindowBg");
        SetResourceReference(FontFamilyProperty, "AppFont");
        SetResourceReference(ForegroundProperty, "Text");
        Theme.DarkTitleBar(this);
        _body.SetResourceReference(TextBlock.ForegroundProperty, "Dim");
        _line.SetResourceReference(TextBlock.ForegroundProperty, "Dim");
        _notes.SetResourceReference(BackgroundProperty, "Surface2");
        _notes.SetResourceReference(ForegroundProperty, "Text");
        var st = new StackPanel { Margin = new Thickness(18) };
        foreach (var c in new UIElement[] { _head, _body, _notesHead, _notes, _bar, _line, _buttons }) st.Children.Add(c);
        Content = st;
        _tick = new DispatcherTimer(TimeSpan.FromMilliseconds(250), DispatcherPriority.Background, (_, _) => Show2(), Dispatcher);
        _main.UpdateChanged += OnChanged;
        Closed += (_, _) => { _tick.Stop(); _main.UpdateChanged -= OnChanged; };
        _tick.Start();
        Show2();
    }

    private void OnChanged() => Dispatcher.BeginInvoke(Show2);

    private Button Btn(string text, Action click, bool main = false)
    {
        var b = new Button { Content = text, Height = 30, Padding = new Thickness(14, 0, 14, 0), Margin = new Thickness(0, 0, 8, 0), IsDefault = main };
        b.Click += (_, _) => click();
        return b;
    }

    private static string Mb(long b) => $"{b / 1048576.0:0.0} MB";
    private static string Clock(TimeSpan t) => t.TotalHours >= 1 ? t.ToString(@"h\:mm\:ss") : t.ToString(@"m\:ss");

    private string _shown = "";

    private void Show2()
    {
        var u = _main.Updater;
        var r = _main.LatestRelease;
        string state = _main.UpdateState;
        bool downloading = state == "downloading";
        _bar.Visibility = _line.Visibility = downloading || state == "ready" ? Visibility.Visible : Visibility.Collapsed;
        if (downloading)
        {
            double f = u.Total > 0 ? (double)u.Received / u.Total : 0;
            _bar.IsIndeterminate = u.Total <= 0; _bar.Value = f;
            var el = DateTime.UtcNow - u.Started;
            _line.Text = $"{f * 100:0}%  ·  {Mb(u.Received)} of {Mb(u.Total)}  ·  {u.BytesPerSecond / 1048576:0.0} MB/s  ·  {Clock(el)} so far" +
                         (u.TimeLeft is { } left ? $"  ·  {Clock(left)} left" : "");
        }
        else if (state == "ready") { _bar.IsIndeterminate = false; _bar.Value = 1; _line.Text = "Downloaded and checked."; }
        // the words and buttons only change when the stage does
        string key = state + "|" + r?.Version + "|" + _main.UpdateError;
        if (key == _shown) return;
        _shown = key;
        _buttons.Children.Clear();
        bool hasNotes = r is not null && r.Notes.Length > 0;
        _notes.Text = r is null ? "" : string.Join(Environment.NewLine, r.Notes.Split('\n').Select(l => l.TrimEnd()).Where(l => l.Length > 0).Take(12));
        _notes.Visibility = _notesHead.Visibility = hasNotes && state != "ready" ? Visibility.Visible : Visibility.Collapsed;
        string size = r is { Size: > 0 } ? Mb(r.Size) : "size not known";
        if (r is null || !r.Newer)
        {
            _head.Text = $"This is the newest Ginkgo ({App.AppVersion}).";
            _body.Text = _main.UpdateError ?? "";
            _buttons.Children.Add(Btn("Close", Close, true));
            return;
        }
        if (u.CantUpdate() is { } why)
        {
            _head.Text = $"Ginkgo {r.Version} is out (you have {App.AppVersion}).";
            _body.Text = why;
            _buttons.Children.Add(Btn("Open the download page", () => { MainWindow.OpenPage(r.Page); Close(); }, true));
            _buttons.Children.Add(Btn("Close", Close));
            return;
        }
        switch (state)
        {
            case "downloading":
                _head.Text = $"Downloading Ginkgo {r.Version}…";
                _body.Text = "You can close this window and carry on: the status bar shows how it's going.";
                _buttons.Children.Add(Btn("Stop", _main.StopUpdate));
                _buttons.Children.Add(Btn("Hide", Close, true));
                break;
            case "ready":
                _head.Text = $"Ginkgo {r.Version} is ready to install.";
                _body.Text = (_main.UpdateError is { } failed ? $"The install couldn't be started, so Ginkgo stayed open: {failed}\n\n" : "") +
                    "Ginkgo closes, the new version goes in place of this one, and Ginkgo opens again. Your settings, index and library aren't touched, and if anything goes wrong the old version is put back.";
                _buttons.Children.Add(Btn(_main.UpdateError is null ? "Restart now" : "Try again", () => { Close(); _main.InstallUpdate(restartNow: true); }, true));
                _buttons.Children.Add(Btn("When I quit", () => { _main.InstallUpdate(restartNow: false); Close(); }));
                break;
            default:
                _head.Text = $"Update to Ginkgo {r.Version}? (you have {App.AppVersion})";
                _body.Text = (_main.UpdateError is { } err ? err + "\n\n" : "") +
                    $"It downloads from GitHub ({size}) and is checked. Then Ginkgo closes, the new version goes in place of this one, and Ginkgo opens again. " +
                    "Your settings, index and library aren't touched, and if anything goes wrong the old version is put back.";
                _buttons.Children.Add(Btn(_main.UpdateError is null ? "Update" : "Try again", _main.StartDownload, true));
                _buttons.Children.Add(Btn("Later", Close));
                break;
        }
    }
}
