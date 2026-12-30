// AppUpdater.cs: updates the app from inside it (Windows, .NET 8+). Kit 1.1, see updates/UPDATES.md.
//
// Copy this file into the app unchanged; everything app-specific goes in UpdateConfig. No packages needed.
//
//   var upd = new AppUpdater(new UpdateConfig("Ginkgo", "Sezekai/ginkgo", AppVersion.Current, s => Log.Info(s)));
//   var r = await upd.CheckAsync();                                   // in a background job
//   if (r.Newer) await upd.DownloadAsync(r, (done, total) => job.Report(done, total), job.Token);
//   upd.Install(restart: true); Application.Current.Shutdown();       // quit normally, straight away
//   var last = upd.FinishOnStart();                                    // a minute after start-up
//
// The release zip holds <Name>/App/ with the program, app-info.json and apply-update.ps1.
using System.Diagnostics;
using System.IO.Compression;
using System.Net.Http;
using System.Net.Http.Headers;
using System.Security.Cryptography;
using System.Text.Json;

namespace Sezekai.Updates;

public sealed record UpdateConfig(string AppName, string Repo, string Current, Action<string>? Log = null,
    string WindowsSuffix = "-windows.zip", string? Api = null);

/// <summary>Newer: newer than this copy, and its Windows file is there to download.</summary>
public sealed record Release(string Version, string Page, string Notes, string Asset, string Url, long Size, string? Sha256, bool Newer);

public sealed class UpdateException(string message) : Exception(message);

public sealed class AppUpdater(UpdateConfig cfg)
{
    static readonly HttpClient Http = new(new SocketsHttpHandler { AllowAutoRedirect = true, ConnectTimeout = TimeSpan.FromSeconds(20) })
    { Timeout = Timeout.InfiniteTimeSpan };

    public string? ReadyVersion { get; private set; }

    /// <summary>Downloading, checking or unpacking.</summary>
    public bool Busy { get; private set; }

    // Progress of the current download, for the progress display (bar, %, speed, elapsed, time left).
    public long Received { get; private set; }
    public long Total { get; private set; }
    public DateTime Started { get; private set; }
    readonly List<(DateTime At, long Bytes)> _samples = new();
    public double BytesPerSecond
    {
        get
        {
            lock (_samples)
            {
                if (_samples.Count < 2) return 0;
                var (t0, b0) = _samples[0]; var (t1, b1) = _samples[^1];
                var s = (t1 - t0).TotalSeconds;
                return s > 0 ? (b1 - b0) / s : 0;
            }
        }
    }
    public TimeSpan? TimeLeft => BytesPerSecond > 0 && Total > 0 ? TimeSpan.FromSeconds((Total - Received) / BytesPerSecond) : null;

    public static string Exe => Environment.ProcessPath!;
    public static string AppFolder => Path.GetDirectoryName(Exe)!;
    public static string Work => Path.Combine(Path.GetDirectoryName(AppFolder)!, ".update");

    void Log(string s) => cfg.Log?.Invoke(s);

    /// <summary>Why this copy can't update itself, or null.</summary>
    public string? CantUpdate()
    {
        if (cfg.Current == "dev") return "This is a development build, so it doesn't update itself.";
        if (!File.Exists(Path.Combine(AppFolder, "app-info.json")))
            return "This copy wasn't installed from a release zip (there's no app-info.json beside it), so update it by hand.";
        try
        {
            var probe = Path.Combine(Path.GetDirectoryName(AppFolder)!, $".write-test-{Environment.ProcessId}");
            File.WriteAllText(probe, "x"); File.Delete(probe);
        }
        catch { return $"Windows won't let {cfg.AppName} write beside its App folder, so update it by hand."; }
        return null;
    }

    public static bool IsNewer(string a, string b)
    {
        if (a.Length == 0 || b == "dev") return false;
        static int[] P(string v) => v.TrimStart('v', 'V').Split('.', '+', '-').Take(3)
            .Select(x => int.TryParse(new string(x.TakeWhile(char.IsDigit).ToArray()), out var n) ? n : 0).Concat(new[] { 0, 0, 0 }).Take(3).ToArray();
        var x = P(a); var y = P(b);
        for (int i = 0; i < 3; i++) if (x[i] != y[i]) return x[i] > y[i];
        return false;
    }

    public async Task<Release> CheckAsync(CancellationToken ct = default)
    {
        using var req = new HttpRequestMessage(HttpMethod.Get, cfg.Api ?? $"https://api.github.com/repos/{cfg.Repo}/releases/latest");
        req.Headers.UserAgent.Add(new ProductInfoHeaderValue(cfg.AppName.Replace(" ", ""), cfg.Current));
        req.Headers.Accept.ParseAdd("application/vnd.github+json");
        using var cts = CancellationTokenSource.CreateLinkedTokenSource(ct);
        cts.CancelAfter(TimeSpan.FromSeconds(25));
        using var res = await Http.SendAsync(req, cts.Token);
        if ((int)res.StatusCode is 403 or 429) throw new UpdateException("GitHub says to wait a while before asking again.");
        res.EnsureSuccessStatusCode();
        using var doc = JsonDocument.Parse(await res.Content.ReadAsStringAsync(cts.Token));
        var r = doc.RootElement;
        static string S(JsonElement e, string k) => e.TryGetProperty(k, out var v) && v.ValueKind == JsonValueKind.String ? v.GetString() ?? "" : "";
        JsonElement? asset = null;
        if (r.TryGetProperty("assets", out var arr))
            foreach (var a in arr.EnumerateArray())
                if (S(a, "name").EndsWith(cfg.WindowsSuffix, StringComparison.OrdinalIgnoreCase)) { asset = a; break; }
        var version = S(r, "tag_name").TrimStart('v', 'V');
        var digest = asset is { } ad ? S(ad, "digest") : "";
        var rel = new Release(version, S(r, "html_url"), S(r, "body").Trim(),
            asset is { } a1 ? S(a1, "name") : "", asset is { } a2 ? S(a2, "browser_download_url") : "",
            asset is { } a3 && a3.TryGetProperty("size", out var sz) && sz.TryGetInt64(out var n) ? n : 0,
            digest.StartsWith("sha256:") ? digest[7..].ToLowerInvariant() : null, asset != null && IsNewer(version, cfg.Current));
        Log($"Newest {cfg.AppName}: {rel.Version} (this is {cfg.Current}).");
        if (asset == null && IsNewer(version, cfg.Current)) Log($"{cfg.AppName} {rel.Version} is out, but its Windows file isn't there yet.");
        return rel;
    }

    /// <summary>Downloads, checks and unpacks the release into &lt;AppParent&gt;\.update\App.</summary>
    public async Task DownloadAsync(Release r, Action<long, long>? progress, CancellationToken ct)
    {
        if (CantUpdate() is { } why) throw new UpdateException(why);
        if (r.Url.Length == 0) throw new UpdateException($"Release {r.Version} has no Windows download.");
        Busy = true;
        ReadyVersion = null;
        try
        {
            if (Directory.Exists(Work)) Directory.Delete(Work, true); // the app's own working folder from an earlier try
            Directory.CreateDirectory(Work);
            var file = Path.Combine(Work, r.Asset);
            Received = 0; Total = r.Size; Started = DateTime.UtcNow;
            lock (_samples) _samples.Clear();
            using (var req = new HttpRequestMessage(HttpMethod.Get, r.Url))
            {
                req.Headers.UserAgent.Add(new ProductInfoHeaderValue(cfg.AppName.Replace(" ", ""), cfg.Current));
                using var res = await Http.SendAsync(req, HttpCompletionOption.ResponseHeadersRead, ct);
                res.EnsureSuccessStatusCode();
                if (Total <= 0) Total = res.Content.Headers.ContentLength ?? 0;
                await using var src = await res.Content.ReadAsStreamAsync(ct);
                await using var dst = File.Create(file + ".part");
                var buf = new byte[1 << 20];
                var last = DateTime.MinValue;
                while (true)
                {
                    using var stall = CancellationTokenSource.CreateLinkedTokenSource(ct);
                    stall.CancelAfter(TimeSpan.FromSeconds(30)); // nothing for 30 s: stop with an error
                    int n;
                    try { n = await src.ReadAsync(buf, stall.Token); }
                    catch (OperationCanceledException) when (!ct.IsCancellationRequested) { throw new UpdateException("nothing has arrived for 30 seconds"); }
                    if (n == 0) break;
                    await dst.WriteAsync(buf.AsMemory(0, n), ct);
                    Received += n;
                    if ((DateTime.UtcNow - last).TotalMilliseconds >= 200)
                    {
                        last = DateTime.UtcNow;
                        lock (_samples)
                        {
                            _samples.Add((last, Received));
                            while (_samples.Count > 2 && (last - _samples[0].At).TotalSeconds > 5) _samples.RemoveAt(0);
                        }
                        progress?.Invoke(Received, Total);
                    }
                }
                progress?.Invoke(Received, Total);
            }
            File.Move(file + ".part", file, true);
            var len = new FileInfo(file).Length;
            if (r.Size > 0 && len != r.Size) throw new UpdateException($"the download is {len} bytes but should be {r.Size}, so it's incomplete");
            if (r.Sha256 != null)
            {
                await using var f = File.OpenRead(file);
                if (Convert.ToHexString(await SHA256.HashDataAsync(f, ct)).ToLowerInvariant() != r.Sha256)
                    throw new UpdateException("the download doesn't match GitHub's fingerprint for it (it was damaged on the way)");
            }
            Unpack(file, r.Version);
            File.Delete(file);
            ReadyVersion = r.Version;
            Log($"Downloaded and checked {cfg.AppName} {r.Version}.");
        }
        catch (OperationCanceledException) { try { Directory.Delete(Work, true); } catch { } throw; }
        catch (Exception ex) { throw new UpdateException($"The update couldn't be downloaded: {ex.Message}. Nothing was changed."); }
        finally { Busy = false; }
    }

    static void Unpack(string zip, string version)
    {
        var outDir = Path.GetFullPath(Path.Combine(Work, "unzipped"));
        using (var a = ZipFile.OpenRead(zip))
            foreach (var e in a.Entries)
            {
                var dest = Path.GetFullPath(Path.Combine(outDir, e.FullName));
                if (!dest.StartsWith(outDir + Path.DirectorySeparatorChar, StringComparison.OrdinalIgnoreCase)) throw new UpdateException($"the download has a file outside its folder ({e.FullName})");
                if (e.FullName.EndsWith('/') || e.FullName.EndsWith('\\')) { Directory.CreateDirectory(dest); continue; }
                Directory.CreateDirectory(Path.GetDirectoryName(dest)!);
                e.ExtractToFile(dest, true);
            }
        var info = Directory.EnumerateFiles(outDir, "app-info.json", SearchOption.AllDirectories).OrderBy(p => p.Length).FirstOrDefault()
            ?? throw new UpdateException("the download has no app-info.json");
        using (var doc = JsonDocument.Parse(File.ReadAllText(info).TrimStart('\uFEFF')))
        {
            var v = doc.RootElement.TryGetProperty("version", out var ve) ? ve.GetString() : null;
            if (v != version) throw new UpdateException($"the download says it's version {v}, not {version}");
        }
        var newApp = Path.GetDirectoryName(info)!;
        if (!File.Exists(Path.Combine(newApp, Path.GetFileName(Exe)))) throw new UpdateException($"{Path.GetFileName(Exe)} is missing from the download");
        if (!File.Exists(Path.Combine(newApp, "apply-update.ps1"))) throw new UpdateException("apply-update.ps1 is missing from the download");
        Directory.Move(newApp, Path.Combine(Work, "App"));
        try { Directory.Delete(outDir, true); } catch { }
    }

    /// <summary>Starts apply-update.ps1, which waits for this copy to close. Quit the app normally right after.</summary>
    public void Install(bool restart = true, string restartArgs = "")
    {
        var staged = Path.Combine(Work, "App");
        if (ReadyVersion == null || !Directory.Exists(staged)) throw new UpdateException("Nothing has been downloaded yet.");
        var script = Path.Combine(Work, "apply-update.ps1");
        File.Copy(Path.Combine(staged, "apply-update.ps1"), script, true); // run a copy: the script moves the new folder
        var result = Path.Combine(Work, "result.json");
        if (File.Exists(result)) File.Delete(result);
        // CreateNoWindow gives PowerShell a hidden console. (Without any console it silently doesn't run.)
        var psi = new ProcessStartInfo("powershell.exe") { UseShellExecute = false, CreateNoWindow = true, WorkingDirectory = Path.GetDirectoryName(AppFolder)! };
        foreach (var a in new[] { "-NoProfile", "-NonInteractive", "-ExecutionPolicy", "Bypass", "-WindowStyle", "Hidden", "-File", script,
                     "-Target", AppFolder, "-Staged", staged, "-WaitPid", Environment.ProcessId.ToString(), "-Result", result })
            psi.ArgumentList.Add(a);
        if (restart) { psi.ArgumentList.Add("-Start"); psi.ArgumentList.Add(Path.GetFileName(Exe)); }
        if (restart && restartArgs.Length > 0) { psi.ArgumentList.Add("-StartArgs"); psi.ArgumentList.Add(restartArgs); }
        Process.Start(psi)?.Dispose();
        Log($"Installing {cfg.AppName} {ReadyVersion}: closing now{(restart ? " and opening again" : "")}.");
    }

    /// <summary>About a minute after start-up: removes App.old / App.failed and .update (keeping update.log), and
    /// returns what happened to the last update started from here, or null. Leaves .update alone while an update is
    /// downloading or waiting to be installed: it's tidied next time instead.</summary>
    public (bool Ok, string Message)? FinishOnStart()
    {
        try
        {
            var parent = Path.GetDirectoryName(AppFolder)!;
            var app = Path.GetFileName(AppFolder);
            foreach (var d in Directory.EnumerateDirectories(parent))
            {
                var n = Path.GetFileName(d);
                if (n == app + ".failed" || n.StartsWith(app + ".old", StringComparison.OrdinalIgnoreCase))
                    try { Directory.Delete(d, true); } catch { } // old program files, kept until now in case they were needed
            }
            if (Busy || ReadyVersion != null || !Directory.Exists(Work)) return null;
            (bool, string)? outcome = null;
            var res = Path.Combine(Work, "result.json");
            if (File.Exists(res))
            {
                using var doc = JsonDocument.Parse(File.ReadAllText(res).TrimStart('\uFEFF'));
                outcome = (doc.RootElement.TryGetProperty("ok", out var o) && o.ValueKind == JsonValueKind.True,
                    doc.RootElement.TryGetProperty("message", out var m) ? m.GetString() ?? "" : "");
            }
            foreach (var e in Directory.EnumerateFileSystemEntries(Work))
            {
                if (Path.GetFileName(e) == "update.log") continue;
                try { if (Directory.Exists(e)) Directory.Delete(e, true); else File.Delete(e); } catch { }
            }
            return outcome;
        }
        catch { return null; }
    }
}
