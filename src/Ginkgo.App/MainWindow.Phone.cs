using System.IO;
using Ginkgo.Core;

namespace Ginkgo.App;

/// <summary>
/// The phone app's view of the library: the same sections, folders, order and file commands as here, worked out on this PC.
/// Each request reads the library as it is now; the work runs where it runs for the mouse (file commands on this window's thread).
/// </summary>
public partial class MainWindow : IPhoneHost
{
    private PhoneServer _phone = null!;
    public PhoneServer Phone => _phone;
    /// <summary>Goes up each time the library is read again (the phone asks for its lists again when it changes).</summary>
    private int _modelVersion;

    private void InitPhone()
    {
        _phone = new PhoneServer(this);
        if (_settings.PhoneServerOn) _ = _phone.StartAsync();
    }

    public async Task SetPhoneServer(bool on)
    {
        _settings.PhoneServerOn = on;
        SaveSettings();
        if (on) await _phone.StartAsync(); else await _phone.StopAsync();
    }

    AppSettings IPhoneHost.Settings => _settings;

    private int _saveQueued;
    void IPhoneHost.SaveSettingsSoon()
    {
        if (Interlocked.Exchange(ref _saveQueued, 1) == 1) return;
        Dispatcher.BeginInvoke(async () => { await Task.Delay(1000); Interlocked.Exchange(ref _saveQueued, 0); SaveSettings(); });
    }

    // ---- finding files by id ----

    private (int version, Dictionary<long, (LibraryModel m, int row)> map, Dictionary<string, long> byPath)? _idMap;
    private readonly object _idLock = new();

    private (Dictionary<long, (LibraryModel m, int row)> map, Dictionary<string, long> byPath) Ids()
    {
        lock (_idLock)
        {
            int v = Volatile.Read(ref _modelVersion);
            if (_idMap is { } x && x.version == v) return (x.map, x.byPath);
            var map = new Dictionary<long, (LibraryModel, int)>();
            var byPath = new Dictionary<string, long>(StringComparer.OrdinalIgnoreCase);
            foreach (var m in new[] { _libModel, _favModel })
            {
                if (m is null) continue;
                for (int r = 0; r < m.Count; r++) { map[m.Id[r]] = (m, r); byPath[m.Path[r]] = m.Id[r]; }
            }
            _idMap = (v, map, byPath);
            return (map, byPath);
        }
    }

    private (LibraryModel m, int row)? RowOf(long id) => Ids().map.TryGetValue(id, out var x) ? x : null;

    private List<OpFile> FilesFor(IEnumerable<long> ids)
    {
        var list = new List<OpFile>();
        foreach (var id in ids.Distinct()) if (RowOf(id) is { } x && FileOf(x.m, x.row) is { } f) list.Add(f);
        return list;
    }

    // ---- lists ----

    private sealed record PhoneList(int[] Order, LibraryModel Model, List<object> Tiles, string Folder, string Parent);
    private readonly List<(string key, PhoneList list)> _phoneLists = new();

    async Task<object> IPhoneHost.List(PhoneQuery pq)
    {
        // what this window's settings say, read on its own thread
        var snap = await Dispatcher.InvokeAsync(() => new
        {
            lib = _libModel, fav = _favModel, version = _modelVersion,
            off = new HashSet<string>(_settings.OffFolders, StringComparer.OrdinalIgnoreCase),
            nsfwOff = new HashSet<string>(_settings.NsfwOff, StringComparer.OrdinalIgnoreCase),
            veryOff = new HashSet<string>(_settings.VeryOff, StringComparer.OrdinalIgnoreCase),
            hide = _settings.HideCopies, setLimit = Math.Max(1, _settings.SetLimit), byFirst = _settings.SetsByFirst,
            own = _settings.BrowseOwnOnly,
        });
        Func<long, bool> starred = _fav.IsStarred;
        string section = pq.Section is "favourites" or "browse" ? pq.Section : "home";
        var model = section == "favourites" ? snap.fav : snap.lib;
        if (model is null) return new { version = snap.version, total = 0, items = Array.Empty<object>(), tiles = Array.Empty<object>(), folder = "", parent = "", loading = true };
        string sort = pq.Sort.Length > 0 ? pq.Sort : section == "browse" && pq.Folder.Length > 0 ? "Name" : "FirstSeen";
        bool rev = pq.Reverse ?? false;
        // Home leaves out the folders the phone chose (or the PC's choice when it sent none); NSFW and Very follow the phone's
        // switches only (the PC's per-folder NSFW / Very choices are for the PC's Home)
        var homeOff = pq.Off is { } po ? new HashSet<string>(po, StringComparer.OrdinalIgnoreCase) : snap.off;
        string offKey = pq.Off is null ? "pc" : string.Join('\u0001', pq.Off.OrderBy(x => x, StringComparer.OrdinalIgnoreCase)).GetHashCode().ToString();
        string key = string.Join('|', snap.version, section, pq.Folder, pq.Search, sort, rev, pq.Levels, pq.Types, pq.Seed, offKey);

        var list = await Task.Run(() =>
        {
            lock (_phoneLists)
            {
                var hit = _phoneLists.FirstOrDefault(e => e.key == key);
                if (hit.list is not null) return hit.list;
            }
            var q = new ViewQuery
            {
                General = pq.Levels.Contains('g'), Nsfw = pq.Levels.Contains('n'), Very = pq.Levels.Contains('v'),
                Images = pq.Types.Contains('i'), Gifs = pq.Types.Contains('g'), Videos = pq.Types.Contains('v'),
                OffFolders = section == "home" ? homeOff : new(StringComparer.OrdinalIgnoreCase),
                Search = pq.Search, Sort = sort, Reverse = rev, RandomSeed = pq.Seed, IsFavourite = starred,
                SetLimit = snap.setLimit, SetsByFirst = snap.byFirst, HideCopies = snap.hide, PlainSets = true,
            };
            PhoneList made;
            if (section == "browse")
            {
                q.PlainSets = true;
                var page = BrowsePage.Build(model, q, pq.Folder, snap.own, "Name", false, _covers, new HashSet<string>());
                var tiles = new List<object>();
                for (int k = 0; k < page.Tiles.Count; k++)
                {
                    var t = page.Tiles[k]; int row = page.Order[k];
                    tiles.Add(new
                    {
                        path = t.Path, name = t.Name, images = t.Images, gifs = t.Gifs, videos = t.Videos, size = t.Size, sub = t.Subfolders,
                        cover = row >= 0 ? model.Id[row] : -1, cw = row >= 0 ? model.W[row] : 0, ch = row >= 0 ? model.H[row] : 0,
                    });
                }
                made = new PhoneList(page.Order.Skip(page.FirstFile).ToArray(), model, tiles, page.Folder, page.Folder.Length == 0 ? "" : FolderPaths.Parent(page.Folder));
            }
            else
            {
                var a = model.Select(q);
                made = new PhoneList(a.Order, model, new List<object>(), "", "");
            }
            lock (_phoneLists)
            {
                _phoneLists.Insert(0, (key, made));
                while (_phoneLists.Count > 8) _phoneLists.RemoveAt(_phoneLists.Count - 1);
            }
            return made;
        });

        var items = new List<object>();
        var o = list.Order; var m = list.Model;
        for (int k = pq.Offset; k < Math.Min(o.Length, pq.Offset + pq.Limit); k++)
        {
            int r = o[k];
            if (r < 0) continue;
            items.Add(Item(m, r, starred));
        }
        return new
        {
            version = snap.version, total = o.Length, offset = pq.Offset, items,
            tiles = pq.Offset == 0 ? list.Tiles : new List<object>(), folder = list.Folder, parent = list.Parent, sort, rev,
        };
    }

    async Task<object> IPhoneHost.HomeFolders()
    {
        var snap = await Dispatcher.InvokeAsync(() => (lib: _libModel, off: _settings.OffFolders.ToList()));
        if (snap.lib is null) return new { folders = Array.Empty<object>(), pcOff = snap.off };
        var stats = await Task.Run(() => snap.lib.FolderStats(new ViewQuery { General = true, Nsfw = true, Very = true }));
        var folders = stats.Where(kv => kv.Key.Length > 0).OrderBy(kv => kv.Key, StringComparer.OrdinalIgnoreCase)
                           .Select(kv => (object)new { path = kv.Key, own = kv.Value.Own }).ToList();
        return new { folders, pcOff = snap.off };
    }

    private static object Item(LibraryModel m, int r, Func<long, bool> starred) => new
    {
        id = m.Id[r], w = m.W[r], h = m.H[r], k = m.Kind[r], l = m.Level[r], n = Path.GetFileName(m.Path[r]), f = m.Display[r],
        s = m.Size[r], d = m.Duration[r], t = m.Mtime[r], fav = m.Favourites || starred(m.Id[r]),
    };

    // ---- pictures and files ----

    byte[]? IPhoneHost.Thumb(long id, char tier)
    {
        var stores = _engine.Stores;
        if (stores is null || RowOf(id) is not { } x) return null;
        var (m, r) = x;
        try
        {
            return tier switch
            {
                'm' => stores.Micro.Read(m.MicroPack[r], m.MicroOff[r], m.MicroLen[r]),
                's' => stores.Small.Read(m.SmallPack[r], m.SmallOff[r], m.SmallLen[r]),
                'l' => (m.LargeLen[r] > 0 ? stores.Large.Read(m.LargePack[r], m.LargeOff[r], m.LargeLen[r]) : null) ?? stores.Full.Read(m.FullPack[r], m.FullOff[r], m.FullLen[r]),
                _ => stores.Full.Read(m.FullPack[r], m.FullOff[r], m.FullLen[r]),
            };
        }
        catch { return null; }
    }

    (string path, int kind, int w, int h)? IPhoneHost.FileOf(long id) => RowOf(id) is { } x ? (x.m.Path[x.row], x.m.Kind[x.row], x.m.W[x.row], x.m.H[x.row]) : null;

    Task<object> IPhoneHost.Info(long id)
    {
        if (RowOf(id) is not { } x) return Task.FromResult<object>(new { error = "That file isn't in the library any more." });
        var (m, r) = x;
        string rel = Inside(m.Path[r]) is { } d ? Path.Combine(d, Path.GetFileName(m.Path[r])) : m.Path[r];
        return Task.FromResult<object>(new
        {
            id, name = Path.GetFileName(m.Path[r]), path = rel, folder = m.Display[r], size = m.Size[r], w = m.W[r], h = m.H[r], k = m.Kind[r], l = m.Level[r],
            modified = m.Mtime[r], created = m.Ctime[r], taken = m.Taken[r] > 0 ? m.Taken[r] : 0, firstSeen = m.FirstSeen[r], d = m.Duration[r],
            fav = m.Favourites || _fav.IsStarred(id),
        });
    }

    // ---- folders ----

    private (DateTime at, List<string> list)? _allFolders;

    List<string> IPhoneHost.Folders()
    {
        if (_allFolders is { } c && (DateTime.UtcNow - c.at).TotalSeconds < 90) return c.list;
        var root = Path.GetFullPath(_settings.LibraryRoot).TrimEnd('\\');
        var list = new List<string>();
        try
        {
            var opts = new EnumerationOptions { RecurseSubdirectories = true, IgnoreInaccessible = true, AttributesToSkip = FileAttributes.Hidden | FileAttributes.System };
            foreach (var d in Directory.EnumerateDirectories(root, "*", opts))
            {
                string rel = d[(root.Length + 1)..];
                if (rel.Split('\\').Any(p => p.StartsWith('.'))) continue;
                list.Add(rel);
            }
        }
        catch { }
        list.Sort(StringComparer.OrdinalIgnoreCase);
        _allFolders = (DateTime.UtcNow, list);
        return list;
    }

    List<string> IPhoneHost.SubFolders(string rel) => SafeRel(rel) is { } r ? SubFolders(r) : new List<string>();

    /// <summary>A folder path from the phone, if it stays inside the library ("" = the library itself).</summary>
    private string? SafeRel(string? rel)
    {
        rel = (rel ?? "").Replace('/', '\\').Trim('\\', ' ');
        if (rel.Length == 0) return "";
        string root = Path.GetFullPath(_settings.LibraryRoot).TrimEnd('\\');
        string full = Path.GetFullPath(Path.Combine(root, rel));
        return full.StartsWith(root + "\\", StringComparison.OrdinalIgnoreCase) ? full[(root.Length + 1)..] : null;
    }

    string? IPhoneHost.MakeFolder(string parent, string name, out string? error)
    {
        error = null;
        name = (name ?? "").Trim().TrimEnd('.');
        if (name.Length == 0) { error = "Type a name for the folder."; return null; }
        if (name.IndexOfAny(Path.GetInvalidFileNameChars()) >= 0 || name is "." or "..") { error = "A folder name can't have any of these: \\ / : * ? \" < > |"; return null; }
        if (SafeRel(parent) is not { } p) { error = "That folder isn't in the library."; return null; }
        string rel = p.Length == 0 ? name : Path.Combine(p, name);
        try { Directory.CreateDirectory(Abs(rel)); }
        catch (Exception ex) { error = ex.Message; return null; }
        _allFolders = null;
        Dispatcher.BeginInvoke(FolderPickerWindow.Forget);
        return rel;
    }

    // ---- file commands ----

    /// <summary>What each file command would do with these files (the same rules as the right-click menu).</summary>
    Task<object> IPhoneHost.Options(long[] ids) => Dispatcher.InvokeAsync<object>(() =>
    {
        var t = FilesFor(ids);
        var lib = t.Where(f => Inside(f.Path) is not null).ToList();
        int Can(ContentLevel level, bool into) => t.Count(f => Inside(f.Path) is not null && (into ? f.Level < level : f.Level > level) && FileDestinations.ForLevel(f.Folder, level, ExistsRel) is not null);
        bool combinable = lib.Count > 1 && FileDestinations.SameFolder(lib.Select(f => f.Folder));
        return new
        {
            count = t.Count, busy = _opRunning,
            rotate = t.Count(f => FileOps.CanRotate(f.Path)),
            nsfw = Can(ContentLevel.Nsfw, true), very = Can(ContentLevel.Very, true),
            upGeneral = Can(ContentLevel.General, false), upNsfw = Can(ContentLevel.Nsfw, false),
            library = lib.Count, combine = combinable,
            combineTo = combinable ? Path.Combine(FileDestinations.SortFolder, FileDestinations.Combine, FileDestinations.CombineName(lib[0].Folder)) + " …" : "",
            average = FileDestinations.Average,
            fav = t.Count(f => _fav.IsStarred(f.Id) || f.Path.StartsWith(_settings.FavRoot, StringComparison.OrdinalIgnoreCase)),
        };
    }).Task;

    /// <summary>Where each file goes for a move or copy command (null: the command isn't a move).</summary>
    private List<(OpFile file, string destDir)>? WorkFor(PhoneOp op, List<OpFile> t, out string? error)
    {
        error = null;
        var lib = t.Where(f => Inside(f.Path) is not null).ToList();
        List<(OpFile, string)> ByRule(IEnumerable<OpFile> files, Func<OpFile, string?> rule) =>
            files.Select(f => (f, rule(f) is { } rel ? Abs(rel) : null)).Where(x => x.Item2 is not null).Select(x => (x.f, x.Item2!)).ToList();
        switch (op.Op)
        {
            case "move":
            case "copy":
                if (SafeRel(op.Folder) is not { } dest) { error = "That folder isn't in the library."; return null; }
                return t.Select(f => (f, Abs(dest))).ToList();
            case "nsfw": return ByRule(lib.Where(f => f.Level < ContentLevel.Nsfw), f => FileDestinations.ForLevel(f.Folder, ContentLevel.Nsfw, ExistsRel));
            case "very": return ByRule(lib.Where(f => f.Level < ContentLevel.Very), f => FileDestinations.ForLevel(f.Folder, ContentLevel.Very, ExistsRel));
            case "upGeneral": return ByRule(lib.Where(f => f.Level > ContentLevel.General), f => FileDestinations.ForLevel(f.Folder, ContentLevel.General, ExistsRel));
            case "upNsfw": return ByRule(lib.Where(f => f.Level > ContentLevel.Nsfw), f => FileDestinations.ForLevel(f.Folder, ContentLevel.Nsfw, ExistsRel));
            case "findhq": return ByRule(lib, f => FileDestinations.SortTarget(FileDestinations.FindHigherQuality, f.Folder));
            case "upscale": return ByRule(lib, f => FileDestinations.SortTarget(FileDestinations.Upscale, f.Folder));
            case "combine":
                if (!(lib.Count > 1 && FileDestinations.SameFolder(lib.Select(f => f.Folder)))) { error = "Combine needs two or more files from the same folder."; return null; }
                string target = FileDestinations.CombineTarget(lib[0].Folder, ExistsRel);
                return ByRule(lib, _ => target);
            case "average":
                string sub = SafeRel(op.Folder is { Length: > 0 } fo ? fo : FileDestinations.Average) ?? FileDestinations.Average;
                if (!FolderPaths.IsUnder(sub, FileDestinations.Average)) sub = FileDestinations.Average;
                return ByRule(lib, f => FileDestinations.AverageTarget(sub, f.Level, ExistsRel));
        }
        return null;
    }

    /// <summary>The name clashes a move or copy would meet, with both files, so the phone can ask about each.</summary>
    Task<object> IPhoneHost.Check(PhoneOp op) => Dispatcher.InvokeAsync<object>(() =>
    {
        var t = FilesFor(op.Ids);
        var work = WorkFor(op, t, out var err);
        if (work is null) return new { error = err ?? "", clashes = Array.Empty<object>(), count = 0 };
        var byPath = Ids().byPath;
        var clashes = new List<object>();
        var planned = new HashSet<string>(StringComparer.OrdinalIgnoreCase);
        int count = 0;
        foreach (var (f, dir) in work)
        {
            if (SameDir(f.Path, dir)) continue;
            count++;
            string name = Path.GetFileName(f.Path), dst = Path.Combine(dir, name);
            if (!File.Exists(dst)) { planned.Add(dst); continue; }
            string free = FileDestinations.FreeName(name, x => File.Exists(Path.Combine(dir, x)) || planned.Contains(Path.Combine(dir, x)));
            long existingId = byPath.TryGetValue(dst, out var eid) ? eid : -1;
            var fi = new FileInfo(dst);
            var (m, r) = RowOf(f.Id)!.Value;
            (int ew, int eh) = existingId >= 0 && RowOf(existingId) is { } ex ? (ex.m.W[ex.row], ex.m.H[ex.row]) : (0, 0);
            clashes.Add(new
            {
                id = f.Id, name, to = Inside(dst) is { } d ? d : dir, free,
                size = m.Size[r], w = m.W[r], h = m.H[r], modified = m.Mtime[r],
                existingId, existingSize = fi.Exists ? fi.Length : 0, ew, eh,
                existingModified = fi.Exists ? new DateTimeOffset(fi.LastWriteTimeUtc).ToUnixTimeSeconds() : 0,
            });
        }
        return new { error = "", clashes, count };
    }).Task;

    Task<object> IPhoneHost.Run(PhoneOp op) => Dispatcher.InvokeAsync(async () =>
    {
        if (_opRunning) return (object)new { ok = false, message = "Another file command is still running on the PC.", done = 0, failed = Array.Empty<object>() };
        var t = FilesFor(op.Ids);
        if (t.Count == 0) return new { ok = false, message = "Those files aren't in the library any more.", done = 0, failed = Array.Empty<object>() };
        OpOutcome res;
        switch (op.Op)
        {
            case "rotateCw": res = await Rotate(t, clockwise: true, quiet: true); break;
            case "rotateCcw": res = await Rotate(t, clockwise: false, quiet: true); break;
            case "delete": res = await Delete(t, quiet: true); break;
            default:
                var work = WorkFor(op, t, out var err);
                if (work is null) return new { ok = false, message = err ?? $"Ginkgo doesn't know the command \"{op.Op}\".", done = 0, failed = Array.Empty<object>() };
                static Clash Parse(string? s) => s switch { "both" => Clash.KeepBoth, "incoming" => Clash.KeepIncoming, "existing" => Clash.KeepExisting, _ => Clash.Skip };
                var dec = op.Decisions ?? new();
                res = await Transfer(work, op.Op == "copy", (f, _, _, _) =>
                    dec.TryGetValue(f.Id.ToString(), out var d) ? (Parse(d), false) : op.Rest is { } rest ? (Parse(rest), false) : (Clash.Skip, false), quiet: true);
                break;
        }
        return new
        {
            ok = res.Failed.Count == 0, message = res.Message, done = res.Done,
            failed = res.Failed.Select(f => (object)new { name = Path.GetFileName(f.path), why = f.why }).ToList(),
        };
    }).Task.Unwrap();

    Task<object> IPhoneHost.Favourite(long[] ids, bool on) => Dispatcher.InvokeAsync<object>(() =>
    {
        int changed = 0;
        foreach (var id in ids.Distinct())
        {
            if (RowOf(id) is not { } x) continue;
            var (m, r) = x;
            bool now = m.Favourites || _fav.IsStarred(id);
            if (now == on) continue;
            _fav.Toggle(id, m.Path[r], (MediaKind)m.Kind[r], (ContentLevel)m.Level[r]);
            changed++;
        }
        return new { ok = true, changed };
    }).Task;

    object IPhoneHost.Status() => new
    {
        version = Volatile.Read(ref _modelVersion), busy = _opRunning, verb = _opVerb, done = Volatile.Read(ref _opDone), count = _opCount,
        elapsedMs = (long)_opWatch.Elapsed.TotalMilliseconds, favBusy = _fav.Progress.Running,
    };
}
