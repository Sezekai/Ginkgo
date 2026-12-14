using System.Diagnostics;
using System.Net.Http;
using System.Reflection;
using System.Text.Json;

namespace Ginkgo.App;

/// <summary>
/// Which version this is, and whether a newer build is on the Releases page. Each build puts a small version.json beside its
/// downloads; this reads it (nothing else is sent). The update itself is installed by hand: the button opens the download page.
/// </summary>
public static class UpdateCheck
{
    public const string VersionUrl = "https://github.com/Sezekai/Ginkgo/releases/download/latest/version.json";
    public const string DownloadPage = "https://github.com/Sezekai/Ginkgo/releases/tag/latest";

    /// <summary>This build's version (1.0.n, n = the build's number); 0.0.0 for a build made on a computer, not by GitHub.</summary>
    public static Version Current
    {
        get
        {
            var v = Assembly.GetEntryAssembly()?.GetName().Version ?? new Version(0, 0, 0);
            return new Version(v.Major, v.Minor, Math.Max(0, v.Build));
        }
    }

    public static string CurrentText => Current.Major == 0 && Current.Minor == 0 ? "a build made outside GitHub" : Current.ToString(3);

    public sealed record Latest(Version Version, string Notes, DateTime Built);

    /// <summary>The newest build on the Releases page (null when it can't be reached).</summary>
    public static async Task<Latest?> FetchAsync()
    {
        try
        {
            using var http = new HttpClient { Timeout = TimeSpan.FromSeconds(15) };
            http.DefaultRequestHeaders.UserAgent.ParseAdd("Ginkgo/" + Current.ToString(3));
            var json = await http.GetStringAsync(VersionUrl + "?t=" + DateTime.UtcNow.Ticks);
            using var doc = JsonDocument.Parse(json.TrimStart('﻿'));
            var root = doc.RootElement;
            if (!Version.TryParse(root.GetProperty("version").GetString(), out var v)) return null;
            string notes = root.TryGetProperty("notes", out var n) ? n.GetString() ?? "" : "";
            DateTime built = root.TryGetProperty("built", out var b) && b.ValueKind == JsonValueKind.String && DateTime.TryParse(b.GetString(), out var d) ? d : DateTime.MinValue;
            return new Latest(v, notes, built);
        }
        catch { return null; }
    }

    public static bool IsNewer(Latest l) => Current.Major > 0 || Current.Minor > 0 ? l.Version > Current : false;

    public static void OpenDownloadPage()
    {
        try { Process.Start(new ProcessStartInfo(DownloadPage) { UseShellExecute = true }); } catch { }
    }
}
