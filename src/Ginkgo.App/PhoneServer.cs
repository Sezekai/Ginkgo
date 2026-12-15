using System.Collections.Concurrent;
using System.Diagnostics;
using System.IO;
using System.Net;
using System.Net.NetworkInformation;
using System.Net.Sockets;
using System.Security.Cryptography;
using System.Text;
using System.Text.Json;
using Microsoft.AspNetCore.Builder;
using Microsoft.AspNetCore.Hosting;
using Microsoft.AspNetCore.Http;
using Microsoft.Extensions.Logging;

namespace Ginkgo.App;

/// <summary>What the phone server asks of Ginkgo: the library as the phone sees it, and the file commands.</summary>
public interface IPhoneHost
{
    AppSettings Settings { get; }
    void SaveSettingsSoon();
    Task<object> List(PhoneQuery q);
    /// <summary>Home's folders with how many files each has (for the phone's folder chooser), and the PC's own choice.</summary>
    Task<object> HomeFolders();
    /// <summary>A thumbnail (WebP): tier m (112 px), s (192), f (320) or l (up to 1280; f when there is none).</summary>
    byte[]? Thumb(long id, char tier);
    /// <summary>The file behind an id (from the index only, so the phone can't ask for any other file).</summary>
    (string path, int kind, int w, int h)? FileOf(long id);
    Task<object> Info(long id);
    List<string> Folders();
    List<string> SubFolders(string rel);
    string? MakeFolder(string parent, string name, out string? error);
    Task<object> Options(long[] ids);
    Task<object> Check(PhoneOp op);
    Task<object> Run(PhoneOp op);
    Task<object> Favourite(long[] ids, bool on);
    object Status();
}

public sealed class PhoneQuery
{
    public string Section = "home", Folder = "", Search = "", Sort = "", Levels = "gnv", Types = "igv";
    public bool? Reverse;
    public int Seed = 1, Offset, Limit = 300;
    /// <summary>Home: the folders the phone leaves out (its own choice; null = the PC's).</summary>
    public List<string>? Off;
}

public sealed class PhoneOp
{
    public string Op { get; set; } = "";
    public long[] Ids { get; set; } = Array.Empty<long>();
    public string? Folder { get; set; }
    /// <summary>What to do about each name clash (file id → skip, both, incoming, existing), and for the rest.</summary>
    public Dictionary<string, string>? Decisions { get; set; }
    public string? Rest { get; set; }
}

/// <summary>
/// The PC side of the phone app: a small web server on the home network (HTTP for everything, a UDP reply so the phone can find
/// the PC). It is off until switched on in Settings, and only paired phones get anything from it.
/// </summary>
public sealed class PhoneServer
{
    public const int DefaultPort = 47831, DiscoveryPort = 47832;
    public const string DiscoverMessage = "GINKGO_DISCOVER";
    public const int ApiVersion = 1;

    private readonly IPhoneHost _host;
    private WebApplication? _app;
    private UdpClient? _udp;
    private CancellationTokenSource? _cts;

    public PhoneServer(IPhoneHost host) { _host = host; }

    public bool Running => _app is not null;
    public int Port { get; private set; }
    public string? Error { get; private set; }
    /// <summary>Something changed that the Settings page shows (call on any thread).</summary>
    public event Action? Changed;

    /// <summary>The 6-digit code shown while pairing, and until when it works.</summary>
    public string? PairCode { get; private set; }
    public DateTime PairUntil { get; private set; }

    // what phones are doing, for Settings: the last few requests, who was seen when, and what is being sent
    public readonly List<string> Activity = new();
    private readonly ConcurrentDictionary<string, DateTime> _seen = new();
    public IEnumerable<string> ConnectedNow => _seen.Where(e => (DateTime.UtcNow - e.Value).TotalSeconds < 60).Select(e => e.Key);
    private long _sentBytes;
    public long SentBytes => Interlocked.Read(ref _sentBytes);
    private int _sending;
    public int Sending => Volatile.Read(ref _sending);

    public static string Hash(string token) => Convert.ToHexString(SHA256.HashData(Encoding.UTF8.GetBytes(token)));

    public async Task StartAsync()
    {
        if (Running) return;
        Error = null;
        Port = _host.Settings.PhonePort > 0 ? _host.Settings.PhonePort : DefaultPort;
        try
        {
            var b = WebApplication.CreateSlimBuilder(new WebApplicationOptions { ContentRootPath = AppContext.BaseDirectory });
            b.Logging.ClearProviders();
            b.WebHost.UseKestrel(o => { o.ListenAnyIP(Port); o.Limits.MaxRequestBodySize = 4 << 20; });
            var app = b.Build();
            app.Use(Gate);
            Map(app);
            await app.StartAsync();
            _app = app;
        }
        catch (Exception ex)
        {
            Error = ex is IOException || ex.InnerException is SocketException
                ? $"Port {Port} is in use by another program. Change the port in Settings."
                : "Couldn't start: " + ex.Message;
            _app = null;
            Note("couldn't start: " + ex.Message);
            Changed?.Invoke();
            return;
        }
        _cts = new CancellationTokenSource();
        try
        {
            _udp = new UdpClient(new IPEndPoint(IPAddress.Any, DiscoveryPort)) { EnableBroadcast = true };
            _ = Task.Run(() => Answer(_udp, _cts.Token));
        }
        catch (Exception ex) { Note($"can't be found automatically ({ex.Message}); type the PC's address on the phone"); }
        Note($"listening on port {Port}");
        Changed?.Invoke();
    }

    public async Task StopAsync()
    {
        _cts?.Cancel();
        try { _udp?.Dispose(); } catch { }
        _udp = null;
        var app = _app; _app = null;
        if (app is not null)
        {
            try { using var stopCts = new CancellationTokenSource(TimeSpan.FromSeconds(2)); await app.StopAsync(stopCts.Token); await app.DisposeAsync(); } catch { }
        }
        PairCode = null;
        Note("stopped");
        Changed?.Invoke();
    }

    /// <summary>Starts pairing: a new code that works for 5 minutes.</summary>
    public string StartPairing()
    {
        PairCode = RandomNumberGenerator.GetInt32(0, 1_000_000).ToString("D6");
        PairUntil = DateTime.UtcNow.AddMinutes(5);
        Changed?.Invoke();
        return PairCode;
    }

    public void StopPairing() { PairCode = null; Changed?.Invoke(); }

    /// <summary>This PC's addresses on the home network (to type in on the phone if it can't find the PC).</summary>
    public static List<string> Addresses()
    {
        var list = new List<string>();
        try
        {
            foreach (var ni in NetworkInterface.GetAllNetworkInterfaces())
            {
                if (ni.OperationalStatus != OperationalStatus.Up || ni.NetworkInterfaceType == NetworkInterfaceType.Loopback) continue;
                foreach (var a in ni.GetIPProperties().UnicastAddresses)
                    if (a.Address.AddressFamily == AddressFamily.InterNetwork && !IPAddress.IsLoopback(a.Address)) list.Add(a.Address.ToString());
            }
        }
        catch { }
        return list.Distinct().ToList();
    }

    private void Note(string s)
    {
        lock (Activity)
        {
            Activity.Insert(0, $"{DateTime.Now:HH:mm:ss}  {s}");
            if (Activity.Count > 30) Activity.RemoveAt(Activity.Count - 1);
        }
        Changed?.Invoke();
    }

    private async Task Answer(UdpClient udp, CancellationToken ct)
    {
        while (!ct.IsCancellationRequested)
        {
            try
            {
                var r = await udp.ReceiveAsync(ct);
                if (Encoding.UTF8.GetString(r.Buffer).Trim() != DiscoverMessage) continue;
                var reply = JsonSerializer.SerializeToUtf8Bytes(new { app = "ginkgo", name = Environment.MachineName, port = Port });
                await udp.SendAsync(reply, reply.Length, r.RemoteEndPoint);
            }
            catch (OperationCanceledException) { break; }
            catch (ObjectDisposedException) { break; }
            catch { await Task.Delay(200, CancellationToken.None); }
        }
    }

    // ------------------------------------------------------------------ who may ask

    private PhoneDevice? DeviceFor(HttpContext c)
    {
        string auth = c.Request.Headers.Authorization.ToString();
        string token = auth.StartsWith("Bearer ", StringComparison.OrdinalIgnoreCase) ? auth[7..].Trim() : c.Request.Query["t"].ToString();
        if (token.Length < 16) return null;
        string h = Hash(token);
        lock (_host.Settings.PhoneDevices) return _host.Settings.PhoneDevices.FirstOrDefault(d => d.TokenHash == h);
    }

    private async Task Gate(HttpContext c, Func<Task> next)
    {
        string path = c.Request.Path.Value ?? "";
        if (path is "/api/hello" or "/api/pair") { await next(); return; }
        var dev = DeviceFor(c);
        if (dev is null) { c.Response.StatusCode = 401; await c.Response.WriteAsJsonAsync(new { error = "This phone isn't paired with Ginkgo on this PC. Pair it again." }); return; }
        var now = DateTime.UtcNow;
        bool fresh = !_seen.TryGetValue(dev.Name, out var last) || (now - last).TotalSeconds > 60;
        _seen[dev.Name] = now;
        if (fresh) { dev.LastSeen = DateTimeOffset.UtcNow.ToUnixTimeSeconds(); _host.SaveSettingsSoon(); Note($"{dev.Name} connected"); }
        c.Items["device"] = dev;
        try { await next(); }
        catch (Exception ex) when (!c.Response.HasStarted)
        {
            c.Response.StatusCode = 500;
            await c.Response.WriteAsJsonAsync(new { error = ex.Message });
            Note($"{dev.Name}: {path} failed: {ex.Message}");
        }
    }

    // ------------------------------------------------------------------ what can be asked

    private static IResult Bad(string why, int code = 400) => Results.Json(new { error = why }, statusCode: code);

    private void Map(WebApplication app)
    {
        app.MapGet("/api/hello", (HttpContext c) => Results.Json(new
        {
            app = "ginkgo", api = ApiVersion, name = Environment.MachineName, paired = DeviceFor(c) is not null,
        }));

        app.MapPost("/api/pair", async (HttpContext c) =>
        {
            var body = await JsonSerializer.DeserializeAsync<Dictionary<string, string>>(c.Request.Body) ?? new();
            body.TryGetValue("code", out var code); body.TryGetValue("device", out var device);
            if (PairCode is null || DateTime.UtcNow > PairUntil) return Bad("Pairing isn't on. In Ginkgo on the PC: Settings › Phone › Pair a phone.", 403);
            if (!CryptographicOperations.FixedTimeEquals(Encoding.UTF8.GetBytes(code ?? ""), Encoding.UTF8.GetBytes(PairCode)))
            {
                Note("a phone typed a wrong code");
                await Task.Delay(800);
                return Bad("That code isn't right. Check the code on the PC.", 403);
            }
            string token = Convert.ToBase64String(RandomNumberGenerator.GetBytes(32)).Replace('+', '-').Replace('/', '_').TrimEnd('=');
            string name = string.IsNullOrWhiteSpace(device) ? "Phone" : device!.Trim();
            if (name.Length > 60) name = name[..60];
            lock (_host.Settings.PhoneDevices)
            {
                _host.Settings.PhoneDevices.RemoveAll(d => d.Name == name);
                _host.Settings.PhoneDevices.Add(new PhoneDevice { Name = name, TokenHash = Hash(token), Added = DateTimeOffset.UtcNow.ToUnixTimeSeconds(), LastSeen = DateTimeOffset.UtcNow.ToUnixTimeSeconds() });
            }
            _host.SaveSettingsSoon();
            PairCode = null;
            Note($"paired with {name}");
            return Results.Json(new { token, name = Environment.MachineName });
        });

        app.MapGet("/api/list", async (HttpContext c) =>
        {
            var qs = c.Request.Query;
            var q = new PhoneQuery
            {
                Section = qs["section"].ToString() is { Length: > 0 } s ? s.ToLowerInvariant() : "home",
                Folder = qs["folder"].ToString(), Search = qs["search"].ToString(), Sort = qs["sort"].ToString(),
                Levels = qs["levels"].ToString() is { Length: > 0 } l ? l : "gnv", Types = qs["types"].ToString() is { Length: > 0 } t ? t : "igv",
                Reverse = qs["rev"].ToString() switch { "1" => true, "0" => false, _ => null },
                Seed = int.TryParse(qs["seed"], out int sd) ? sd : 1,
                Offset = int.TryParse(qs["offset"], out int o) ? Math.Max(0, o) : 0,
                Limit = int.TryParse(qs["limit"], out int li) ? Math.Clamp(li, 1, 2000) : 300,
            };
            return Results.Json(await _host.List(q));
        });

        // the same list, asked with a body (Home's folder choice can be long)
        app.MapPost("/api/list", async (HttpContext c) =>
        {
            var b = await JsonSerializer.DeserializeAsync<ListBody>(c.Request.Body, JsonOpts) ?? new();
            var q = new PhoneQuery
            {
                Section = string.IsNullOrEmpty(b.Section) ? "home" : b.Section.ToLowerInvariant(), Folder = b.Folder ?? "", Search = b.Search ?? "", Sort = b.Sort ?? "",
                Levels = string.IsNullOrEmpty(b.Levels) ? "gnv" : b.Levels, Types = string.IsNullOrEmpty(b.Types) ? "igv" : b.Types,
                Reverse = b.Rev, Seed = b.Seed == 0 ? 1 : b.Seed, Offset = Math.Max(0, b.Offset), Limit = Math.Clamp(b.Limit <= 0 ? 300 : b.Limit, 1, 2000), Off = b.Off,
            };
            return Results.Json(await _host.List(q));
        });
        app.MapGet("/api/homefolders", async () => Results.Json(await _host.HomeFolders()));

        app.MapGet("/api/thumb/{id:long}", (long id, HttpContext c) =>
        {
            char tier = c.Request.Query["t"].ToString() is { Length: > 0 } t ? t[0] : 'f';
            var b = _host.Thumb(id, tier);
            if (b is null) return Results.NotFound();
            c.Response.Headers.CacheControl = "private, max-age=86400";
            Count(b.Length);
            return Results.Bytes(b, "image/webp");
        });

        // the picture made to fit the phone's screen (pictures only); the original when it already fits
        app.MapGet("/api/pic/{id:long}", async (long id, HttpContext c) =>
        {
            if (_host.FileOf(id) is not { } f) return Bad("That file isn't in the library any more.", 404);
            int max = int.TryParse(c.Request.Query["max"], out int m) ? Math.Clamp(m, 256, 8192) : 2560;
            if (f.kind != 0) return await SendFile(c, f.path, download: false);
            var fitted = await Task.Run(() => PhonePictures.Fit(f.path, max));
            if (fitted is null) return await SendFile(c, f.path, download: false);
            Count(fitted.Length);
            return Results.Bytes(fitted, "image/jpeg");
        });

        app.MapGet("/api/file/{id:long}", async (long id, HttpContext c) =>
        {
            if (_host.FileOf(id) is not { } f) return Bad("That file isn't in the library any more.", 404);
            return await SendFile(c, f.path, download: c.Request.Query["dl"] == "1");
        });

        app.MapGet("/api/info/{id:long}", async (long id) => Results.Json(await _host.Info(id)));
        app.MapGet("/api/folders", () => Results.Json(new { folders = _host.Folders() }));
        app.MapGet("/api/subfolders", (HttpContext c) => Results.Json(new { folders = _host.SubFolders(c.Request.Query["rel"].ToString()) }));
        app.MapPost("/api/mkdir", async (HttpContext c) =>
        {
            var body = await JsonSerializer.DeserializeAsync<Dictionary<string, string>>(c.Request.Body) ?? new();
            body.TryGetValue("parent", out var parent); body.TryGetValue("name", out var name);
            var made = _host.MakeFolder(parent ?? "", name ?? "", out var err);
            return made is null ? Bad(err ?? "Couldn't make the folder.") : Results.Json(new { folder = made });
        });
        app.MapPost("/api/options", async (HttpContext c) =>
        {
            var op = await JsonSerializer.DeserializeAsync<PhoneOp>(c.Request.Body, JsonOpts) ?? new();
            return Results.Json(await _host.Options(op.Ids));
        });
        app.MapPost("/api/check", async (HttpContext c) =>
        {
            var op = await JsonSerializer.DeserializeAsync<PhoneOp>(c.Request.Body, JsonOpts) ?? new();
            return Results.Json(await _host.Check(op));
        });
        app.MapPost("/api/op", async (HttpContext c) =>
        {
            var op = await JsonSerializer.DeserializeAsync<PhoneOp>(c.Request.Body, JsonOpts) ?? new();
            var dev = c.Items["device"] as PhoneDevice;
            Note($"{dev?.Name}: {op.Op} ({op.Ids.Length} file{(op.Ids.Length == 1 ? "" : "s")})");
            return Results.Json(await _host.Run(op));
        });
        app.MapPost("/api/fav", async (HttpContext c) =>
        {
            var body = await JsonSerializer.DeserializeAsync<FavBody>(c.Request.Body, JsonOpts) ?? new();
            return Results.Json(await _host.Favourite(body.Ids, body.On));
        });
        app.MapGet("/api/status", () => Results.Json(_host.Status()));
    }

    private sealed class ListBody
    {
        public string? Section { get; set; } public string? Folder { get; set; } public string? Search { get; set; } public string? Sort { get; set; }
        public string? Levels { get; set; } public string? Types { get; set; } public bool? Rev { get; set; }
        public int Seed { get; set; } public int Offset { get; set; } public int Limit { get; set; } public List<string>? Off { get; set; }
    }
    private sealed class FavBody { public long[] Ids { get; set; } = Array.Empty<long>(); public bool On { get; set; } }
    private static readonly JsonSerializerOptions JsonOpts = new() { PropertyNameCaseInsensitive = true };

    private void Count(long bytes) { Interlocked.Add(ref _sentBytes, bytes); }

    /// <summary>A file from the library, in pieces when the phone asks for a range (videos seek this way).</summary>
    private async Task<IResult> SendFile(HttpContext c, string path, bool download)
    {
        if (!File.Exists(path)) return Bad("The file isn't there any more.", 404);
        string mime = Mime(path);
        Interlocked.Increment(ref _sending);
        Changed?.Invoke();
        try
        {
            var fi = new FileInfo(path);
            if (download) Note($"{(c.Items["device"] as PhoneDevice)?.Name}: downloading {fi.Name} ({BrowsePage.SizeText(fi.Length)})");
            // read the whole range the phone asked for, so the count of what was sent is right
            var range = c.Request.Headers.Range.ToString();
            long len = fi.Length;
            if (range.StartsWith("bytes=")) { var parts = range[6..].Split('-'); if (long.TryParse(parts[0], out long a)) len = (parts.Length > 1 && long.TryParse(parts[1], out long bEnd) ? bEnd + 1 : fi.Length) - a; }
            Count(Math.Max(0, len));
            var stream = new FileStream(path, FileMode.Open, FileAccess.Read, FileShare.ReadWrite | FileShare.Delete, 1 << 16, useAsync: true);
            return Results.Stream(stream, mime, download ? fi.Name : null, enableRangeProcessing: true);
        }
        finally
        {
            _ = Task.Delay(1500).ContinueWith(_ => { Interlocked.Decrement(ref _sending); Changed?.Invoke(); });
            await Task.CompletedTask;
        }
    }

    public static string Mime(string path) => Path.GetExtension(path).ToLowerInvariant() switch
    {
        ".jpg" or ".jpeg" or ".jfif" => "image/jpeg",
        ".png" => "image/png",
        ".gif" => "image/gif",
        ".webp" => "image/webp",
        ".bmp" => "image/bmp",
        ".avif" => "image/avif",
        ".heic" => "image/heic",
        ".tif" or ".tiff" => "image/tiff",
        ".mp4" or ".m4v" => "video/mp4",
        ".webm" => "video/webm",
        ".mkv" => "video/x-matroska",
        ".mov" => "video/quicktime",
        ".avi" => "video/x-msvideo",
        ".wmv" => "video/x-ms-wmv",
        ".flv" => "video/x-flv",
        _ => "application/octet-stream",
    };
}

/// <summary>Pictures made to fit a phone's screen: decoded at a reduced size, turned the right way up, saved as JPEG.</summary>
public static class PhonePictures
{
    /// <summary>The picture fitted within <paramref name="max"/> pixels (longest side), or null when the original can be sent as it is
    /// (already small enough, the right way up, and a type phones show) or can't be read here.</summary>
    public static byte[]? Fit(string path, int max)
    {
        try
        {
            string ext = Path.GetExtension(path).ToLowerInvariant();
            bool phoneReads = ext is ".jpg" or ".jpeg" or ".jfif" or ".png" or ".webp" or ".gif" or ".bmp";
            using var codec = SkiaSharp.SKCodec.Create(path);
            if (codec is null) return null;
            var info = codec.Info;
            bool upright = codec.EncodedOrigin == SkiaSharp.SKEncodedOrigin.TopLeft;
            long bytes = new FileInfo(path).Length;
            if (phoneReads && upright && Math.Max(info.Width, info.Height) <= max && bytes < 8 << 20) return null;
            float scale = Math.Min(1f, max / (float)Math.Max(info.Width, info.Height));
            var want = codec.GetScaledDimensions(scale);
            using var bmp = new SkiaSharp.SKBitmap(new SkiaSharp.SKImageInfo(want.Width, want.Height, SkiaSharp.SKColorType.Rgba8888, SkiaSharp.SKAlphaType.Premul));
            var r = codec.GetPixels(bmp.Info, bmp.GetPixels());
            if (r is not (SkiaSharp.SKCodecResult.Success or SkiaSharp.SKCodecResult.IncompleteInput)) return null;
            int tw = Math.Max(1, (int)Math.Round(info.Width * scale)), th = Math.Max(1, (int)Math.Round(info.Height * scale));
            SkiaSharp.SKBitmap src = bmp;
            SkiaSharp.SKBitmap? resized = null;
            if (tw != bmp.Width || th != bmp.Height)
            {
                resized = bmp.Resize(new SkiaSharp.SKImageInfo(tw, th, SkiaSharp.SKColorType.Rgba8888, SkiaSharp.SKAlphaType.Premul), SkiaSharp.SKFilterQuality.High);
                if (resized is not null) src = resized;
            }
            using var turned = Orient(src, codec.EncodedOrigin);
            using var img = SkiaSharp.SKImage.FromBitmap(turned ?? src);
            using var data = img.Encode(SkiaSharp.SKEncodedImageFormat.Jpeg, 90);
            resized?.Dispose();
            return data?.ToArray();
        }
        catch { return null; }
    }

    private static SkiaSharp.SKBitmap? Orient(SkiaSharp.SKBitmap src, SkiaSharp.SKEncodedOrigin o)
    {
        if (o == SkiaSharp.SKEncodedOrigin.TopLeft) return null;
        bool swap = o is SkiaSharp.SKEncodedOrigin.LeftTop or SkiaSharp.SKEncodedOrigin.RightTop or SkiaSharp.SKEncodedOrigin.RightBottom or SkiaSharp.SKEncodedOrigin.LeftBottom;
        int w = swap ? src.Height : src.Width, h = swap ? src.Width : src.Height;
        var dst = new SkiaSharp.SKBitmap(w, h, src.ColorType, src.AlphaType);
        using var c = new SkiaSharp.SKCanvas(dst);
        switch (o)
        {
            case SkiaSharp.SKEncodedOrigin.TopRight: c.Scale(-1, 1, w / 2f, 0); break;
            case SkiaSharp.SKEncodedOrigin.BottomRight: c.RotateDegrees(180, w / 2f, h / 2f); break;
            case SkiaSharp.SKEncodedOrigin.BottomLeft: c.Scale(1, -1, 0, h / 2f); break;
            case SkiaSharp.SKEncodedOrigin.LeftTop: c.RotateDegrees(90); c.Scale(1, -1); break;                       // (x,y) → (y,x)
            case SkiaSharp.SKEncodedOrigin.RightTop: c.Translate(w, 0); c.RotateDegrees(90); break;
            case SkiaSharp.SKEncodedOrigin.RightBottom: c.Translate(w, h); c.Scale(1, -1); c.RotateDegrees(90); break;   // (x,y) → (w−y, h−x)
            case SkiaSharp.SKEncodedOrigin.LeftBottom: c.Translate(0, h); c.RotateDegrees(270); break;
        }
        c.DrawBitmap(src, 0, 0);
        return dst;
    }
}
