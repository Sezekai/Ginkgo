using System.Windows;
using System.Windows.Controls;
using System.Windows.Media;
using System.Windows.Threading;

namespace Ginkgo.App;

/// <summary>Settings › Phone: switching the phone connection on, pairing, the paired phones, and what they're doing.</summary>
public partial class SettingsPage
{
    private readonly TextBlock _phoneState = new() { TextWrapping = TextWrapping.Wrap, Margin = new Thickness(0, 4, 0, 6) };
    private readonly TextBlock _phoneCode = new() { FontSize = 30, FontWeight = FontWeights.SemiBold, Margin = new Thickness(0, 4, 0, 0), Visibility = Visibility.Collapsed };
    private readonly TextBlock _phoneCodeNote = new() { TextWrapping = TextWrapping.Wrap, Visibility = Visibility.Collapsed };
    private readonly Button _pairBtn = new() { Content = "Pair a phone", Height = 28, Margin = new Thickness(0, 0, 6, 0) };
    private readonly StackPanel _phoneList = new() { Margin = new Thickness(0, 8, 0, 0) };
    private readonly TextBlock _phoneActivity = new() { TextWrapping = TextWrapping.Wrap, FontFamily = new FontFamily("Consolas"), FontSize = 11, Margin = new Thickness(0, 8, 0, 0) };
    private DispatcherTimer? _phoneTick;
    private long _sentAt, _sentBefore;
    private string _rate = "";

    private void BuildPhone()
    {
        var server = _main.Phone;
        _phoneState.Foreground = ThemeKit.Brush("Dim");
        _phoneCodeNote.Foreground = ThemeKit.Brush("Dim");
        _phoneActivity.Foreground = ThemeKit.Brush("Dim");
        _phoneCode.Foreground = ThemeKit.Brush("Text");

        var on = new CheckBox { Content = "Let the Ginkgo phone app connect", Foreground = ThemeKit.Brush("Text"), FontWeight = FontWeights.SemiBold, IsChecked = _s.PhoneServerOn };
        on.Click += async (_, _) => { await _main.SetPhoneServer(on.IsChecked == true); ShowPhone(); };
        PhonePanel.Children.Add(on); Reg(on, nameof(AppSettings.PhoneServerOn));
        PhonePanel.Children.Add(_phoneState);

        var port = new TextBox { Width = 70, Text = _s.PhonePort.ToString(), VerticalAlignment = VerticalAlignment.Center, ToolTip = "Change it only if another program uses this port. The phone finds the new one by itself." };
        port.LostFocus += async (_, _) =>
        {
            if (!int.TryParse(port.Text, out int p) || p < 1024 || p > 65000) { port.Text = _s.PhonePort.ToString(); return; }
            if (p == _s.PhonePort) return;
            _s.PhonePort = p; _main.ApplySettings();
            if (server.Running) { await server.StopAsync(); await server.StartAsync(); }
            ShowPhone();
        };
        PhonePanel.Children.Add(Row("Port", port)); Reg(port, nameof(AppSettings.PhonePort));

        var buttons = new WrapPanel { Margin = new Thickness(0, 4, 0, 0) };
        _pairBtn.Click += (_, _) =>
        {
            if (server.PairCode is not null) server.StopPairing();
            else if (server.Running) server.StartPairing();
            ShowPhone();
        };
        buttons.Children.Add(_pairBtn);
        PhonePanel.Children.Add(buttons);
        PhonePanel.Children.Add(_phoneCode);
        PhonePanel.Children.Add(_phoneCodeNote);
        PhonePanel.Children.Add(_phoneList);
        PhonePanel.Children.Add(_phoneActivity);

        server.Changed += () => Dispatcher.BeginInvoke(ShowPhone);
        Loaded += (_, _) =>
        {
            _phoneTick ??= new DispatcherTimer(TimeSpan.FromSeconds(1), DispatcherPriority.Background, (_, _) => ShowPhone(), Dispatcher);
            _phoneTick.Start(); ShowPhone();
        };
        Unloaded += (_, _) => _phoneTick?.Stop();
        ShowPhone();
    }

    private static string Ago(long unix)
    {
        if (unix <= 0) return "never";
        var t = DateTimeOffset.UtcNow - DateTimeOffset.FromUnixTimeSeconds(unix);
        return t.TotalMinutes < 2 ? "just now" : t.TotalHours < 1 ? $"{(int)t.TotalMinutes} minutes ago" : t.TotalDays < 1 ? $"{(int)t.TotalHours} hours ago" : $"{(int)t.TotalDays} days ago";
    }

    private void ShowPhone()
    {
        var server = _main.Phone;
        if (!server.Running)
            _phoneState.Text = server.Error ?? (_s.PhoneServerOn ? "Starting…" : "Off. Switch it on to pair a phone or let a paired phone in.");
        else
        {
            var addr = PhoneServer.Addresses();
            _phoneState.Text = $"On. This PC is {Environment.MachineName}" + (addr.Count > 0 ? $" at {string.Join(" or ", addr)}" : "") + $", port {server.Port}. " +
                "If Windows asks, allow Ginkgo on private networks.";
        }
        _pairBtn.IsEnabled = server.Running;
        if (server.PairCode is { } code && DateTime.UtcNow < server.PairUntil)
        {
            var left = server.PairUntil - DateTime.UtcNow;
            _phoneCode.Text = code[..3] + " " + code[3..];
            _phoneCodeNote.Text = $"In the phone app, choose this PC and type this code. It works for {left:m\\:ss} more.";
            _phoneCode.Visibility = _phoneCodeNote.Visibility = Visibility.Visible;
            _pairBtn.Content = "Stop pairing";
        }
        else
        {
            if (server.PairCode is not null) server.StopPairing();
            _phoneCode.Visibility = _phoneCodeNote.Visibility = Visibility.Collapsed;
            _pairBtn.Content = "Pair a phone";
        }

        _phoneList.Children.Clear();
        List<PhoneDevice> devices;
        lock (_s.PhoneDevices) devices = _s.PhoneDevices.ToList();
        if (devices.Count == 0) _phoneList.Children.Add(new TextBlock { Text = "No phones paired yet.", Foreground = ThemeKit.Brush("Dim") });
        var now = server.ConnectedNow.ToHashSet();
        foreach (var d in devices)
        {
            var rm = new Button { Content = "Remove", Height = 24, Padding = new Thickness(8, 0, 8, 0), ToolTip = "This phone has to pair again to connect" };
            rm.Click += (_, _) =>
            {
                lock (_s.PhoneDevices) _s.PhoneDevices.RemoveAll(x => x.TokenHash == d.TokenHash);
                _main.ApplySettings(); ShowPhone();
            };
            var line = new DockPanel { Margin = new Thickness(0, 2, 0, 2) };
            DockPanel.SetDock(rm, Dock.Right);
            line.Children.Add(rm);
            line.Children.Add(new TextBlock
            {
                Text = $"{d.Name}  ·  " + (now.Contains(d.Name) ? "connected now" : "last connected " + Ago(d.LastSeen)),
                Foreground = ThemeKit.Brush(now.Contains(d.Name) ? "Text" : "Dim"), VerticalAlignment = VerticalAlignment.Center,
            });
            _phoneList.Children.Add(line);
        }

        // what's being sent: a running count, so you can see it moving
        long sent = server.SentBytes;
        long t = Environment.TickCount64;
        if (t - _sentAt >= 2000) { _rate = sent > _sentBefore && _sentAt > 0 ? $"  ·  {(sent - _sentBefore) / 1048576.0 / ((t - _sentAt) / 1000.0):0.0} MB/s" : ""; _sentAt = t; _sentBefore = sent; }
        var lines = new List<string>();
        if (server.Running) lines.Add($"Sent to phones since Ginkgo started: {BrowsePage.SizeText(sent)}{(server.Sending > 0 ? $"  ·  sending {server.Sending} file{(server.Sending == 1 ? "" : "s")} now" : "")}{_rate}");
        lock (server.Activity) lines.AddRange(server.Activity.Take(6));
        _phoneActivity.Text = string.Join("\n", lines);
    }
}
