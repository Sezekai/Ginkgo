using System.IO;
using System.Runtime.InteropServices;
using System.Windows.Media.Imaging;

namespace Ginkgo.App;

/// <summary>
/// The file changes Ginkgo makes when asked (delete, rotate). Deleting only ever sends files to the Recycle Bin: on a drive
/// without one nothing is deleted and the reason is given.
/// </summary>
public static class FileOps
{
    [DllImport("kernel32.dll", CharSet = CharSet.Unicode, SetLastError = true)]
    private static extern bool GetVolumeNameForVolumeMountPoint(string mountPoint, System.Text.StringBuilder volumeName, int length);

    private static readonly System.Collections.Concurrent.ConcurrentDictionary<string, string?> _bins = new(StringComparer.OrdinalIgnoreCase);

    /// <summary>
    /// Null when the file's drive has a Recycle Bin, else why not. Quick: it looks at the kind of drive and at the drive's Recycle
    /// Bin setting ("Don't move files to the Recycle Bin"), not at what is in the bin (asking Windows about that adds up the whole
    /// bin, which can take minutes). Each drive is looked at once a run. If Windows would still delete a file for good (it is too
    /// big for the bin), Windows asks first and nothing is deleted without a yes.
    /// </summary>
    public static string? NoRecycleBin(string path)
    {
        string? root;
        try { root = Path.GetPathRoot(Path.GetFullPath(path)); }
        catch (Exception ex) { return ex.Message; }
        if (string.IsNullOrEmpty(root)) return "Windows can't tell which drive it is on";
        if (root.StartsWith(@"\\")) return "it is on a network drive, which has no Recycle Bin";
        return _bins.GetOrAdd(root, BinOf);
    }

    private static string? BinOf(string root)
    {
        string drive = root.TrimEnd('\\');
        try
        {
            var d = new DriveInfo(root);
            if (d.DriveType is DriveType.Network) return $"{drive} is a network drive, which has no Recycle Bin";
            if (d.DriveType is DriveType.CDRom) return $"{drive} is a disc drive";
            if (d.DriveType is not (DriveType.Fixed or DriveType.Removable)) return $"Windows has no Recycle Bin for {drive}";
            // the drive's own setting: "Don't move files to the Recycle Bin. Remove files immediately when deleted."
            var sb = new System.Text.StringBuilder(64);
            if (GetVolumeNameForVolumeMountPoint(root, sb, sb.Capacity))
            {
                string vol = sb.ToString();
                int a = vol.IndexOf('{'), b = vol.IndexOf('}');
                if (a >= 0 && b > a)
                {
                    using var key = Microsoft.Win32.Registry.CurrentUser.OpenSubKey(
                        @"Software\Microsoft\Windows\CurrentVersion\Explorer\BitBucket\Volume\" + vol[a..(b + 1)]);
                    if (key?.GetValue("NukeOnDelete") is int nuke && nuke != 0)
                        return $"the Recycle Bin is switched off for {drive} (Recycle Bin › Properties)";
                }
            }
            return null;
        }
        catch (Exception ex) { return $"Windows couldn't say whether {drive} has a Recycle Bin ({ex.Message})"; }
    }

    /// <summary>Sends files to the Recycle Bin, one at a time. Returns the ones that went and the ones that didn't (with why).</summary>
    public static (List<string> done, List<(string path, string why)> failed) Recycle(IEnumerable<string> paths, Action<int>? progress = null)
    {
        var done = new List<string>(); var failed = new List<(string, string)>();
        int n = 0;
        foreach (var p in paths)
        {
            n++;
            if (!File.Exists(p)) { done.Add(p); progress?.Invoke(n); continue; }
            if (NoRecycleBin(p) is { } why) { failed.Add((p, why + ", so it was left where it is")); progress?.Invoke(n); continue; }
            if (FavouritesService.Recycle(p)) done.Add(p);
            else failed.Add((p, File.Exists(p) ? "Windows couldn't put it in the Recycle Bin (it may be open in another program)" : "it was already gone"));
            progress?.Invoke(n);
        }
        return (done, failed);
    }

    /// <summary>Kinds of file that can be turned (and saved back in the same format).</summary>
    public static bool CanRotate(string path) => Path.GetExtension(path).ToLowerInvariant() is ".jpg" or ".jpeg" or ".jfif" or ".jpe" or ".png" or ".bmp" or ".tif" or ".tiff" or ".gif" or ".jxr" or ".wdp";

    /// <summary>
    /// Turns a picture a quarter turn and saves it in its own format. A JPEG is turned without losing quality (Windows moves its
    /// blocks rather than saving it again) and its orientation tag, if it has one, is reset; PNG, BMP, TIFF and still GIFs are saved
    /// again without loss. The new file is written next to the old one and then takes its place, so a failure leaves the original.
    /// </summary>
    public static void Rotate(string path, bool clockwise)
    {
        string ext = Path.GetExtension(path).ToLowerInvariant();
        if (!CanRotate(path)) throw new InvalidOperationException($"Ginkgo can't save {ext} files, so it can't turn them");
        byte[] bytes = File.ReadAllBytes(path);
        var created = File.GetCreationTimeUtc(path);
        BitmapDecoder dec;
        using (var ms = new MemoryStream(bytes, writable: false))
        {
            dec = BitmapDecoder.Create(ms, BitmapCreateOptions.PreservePixelFormat | BitmapCreateOptions.IgnoreColorProfile, BitmapCacheOption.OnLoad);
            if (dec.Frames.Count > 1) throw new InvalidOperationException("it is animated (only still pictures can be turned)");
            var frame = dec.Frames[0];
            var turn = clockwise ? Rotation.Rotate90 : Rotation.Rotate270;
            BitmapEncoder enc;
            BitmapMetadata? meta = null;
            try { meta = frame.Metadata is BitmapMetadata m0 ? m0.Clone() : null; } catch { meta = null; }
            switch (ext)
            {
                case ".jpg": case ".jpeg": case ".jfif": case ".jpe":
                    enc = new JpegBitmapEncoder { QualityLevel = 96, Rotation = turn };
                    // the pixels are turned, so an orientation tag (which tells other programs to turn it) is put back to "as is"
                    try { if (meta?.GetQuery("/app1/ifd/{ushort=274}") is not null) meta.SetQuery("/app1/ifd/{ushort=274}", (ushort)1); } catch { }
                    enc.Frames.Add(BitmapFrame.Create(frame, null, meta, frame.ColorContexts));
                    break;
                default:
                    var turned = new TransformedBitmap(frame, new System.Windows.Media.RotateTransform(clockwise ? 90 : 270));
                    enc = ext switch
                    {
                        ".png" => new PngBitmapEncoder(),
                        ".bmp" => new BmpBitmapEncoder(),
                        ".tif" or ".tiff" => new TiffBitmapEncoder(),
                        ".gif" => new GifBitmapEncoder(),
                        _ => new WmpBitmapEncoder(),
                    };
                    BitmapMetadata? keep = null;
                    try { if (ext is ".png" or ".tif" or ".tiff") keep = meta; } catch { }
                    try { enc.Frames.Add(BitmapFrame.Create(turned, null, keep, frame.ColorContexts)); }
                    catch { enc.Frames.Clear(); enc.Frames.Add(BitmapFrame.Create(turned)); }
                    break;
            }
            byte[] turnedBytes;
            using (var outMs = new MemoryStream()) { enc.Save(outMs); turnedBytes = outMs.ToArray(); }
            // written into the same file (not a new file put in its place), so Windows keeps it as the same file: Ginkgo's index,
            // the favourite link and its place in every list stay. The original is kept beside it until the new one is in.
            string backup = Path.Combine(Path.GetDirectoryName(path)!, "." + Path.GetFileName(path) + ".ginkgo-was");
            File.WriteAllBytes(backup, bytes);
            File.SetAttributes(backup, FileAttributes.Hidden);
            try
            {
                using (var f = new FileStream(path, FileMode.Open, FileAccess.Write, FileShare.None))
                {
                    f.SetLength(0);
                    f.Write(turnedBytes, 0, turnedBytes.Length);
                    f.Flush(true);
                }
                try { File.SetCreationTimeUtc(path, created); } catch { }
            }
            catch
            {
                try { using var f = new FileStream(path, FileMode.Open, FileAccess.Write, FileShare.None); f.SetLength(0); f.Write(bytes, 0, bytes.Length); } catch { }
                try { File.SetAttributes(backup, FileAttributes.Normal); File.Delete(backup); } catch { }
                throw;
            }
            try { File.SetAttributes(backup, FileAttributes.Normal); File.Delete(backup); } catch { }
        }
    }

    /// <summary>Moves or copies one file. Throws with the reason when it can't.</summary>
    public static void Transfer(string src, string dst, bool copy)
    {
        Directory.CreateDirectory(Path.GetDirectoryName(dst)!);
        if (copy) File.Copy(src, dst, overwrite: false);
        else File.Move(src, dst, overwrite: false);
    }
}
