using System.Collections.Concurrent;
using System.Diagnostics;
using System.IO;
using System.Windows.Threading;

namespace Ginkgo.App;

/// <summary>
/// Notes when the window stops answering, and what Ginkgo was doing on the window's thread at the time, in perf.log (Ginkgo's
/// data folder), so a slow spot can be found from one run. A quiet thread asks the window's thread to answer 10 times a second;
/// when an answer takes longer than a quarter of a second, the time and the step under way go in the log. Steps are short names
/// set around the bigger pieces of work (<see cref="Step"/>), and the start-up's milestones are timed from the program's start.
/// </summary>
public static class UiWatch
{
    private static readonly string LogPath = Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData), "Ginkgo", "perf.log");
    private static readonly Stopwatch Since = Stopwatch.StartNew();
    private static readonly ConcurrentQueue<string> Lines = new();
    private static volatile string _step = "idle";
    private static volatile string? _job;
    private static string Now => _step == "idle" && _job is { } j ? "job " + j : _step;
    private static string _worstStep = "";
    private static Dispatcher? _ui;
    private static int _started;

    /// <summary>Starts watching the window's thread (call on it).</summary>
    public static void Start(Dispatcher ui)
    {
        if (Interlocked.Exchange(ref _started, 1) == 1) return;
        _ui = ui;
        // what each piece of queued work on the window's thread is (shown when the window stops answering outside a named step)
        try
        {
            var field = typeof(DispatcherOperation).GetField("_method", System.Reflection.BindingFlags.Instance | System.Reflection.BindingFlags.NonPublic);
            ui.Hooks.OperationStarted += (_, e) =>
            {
                string what = e.Operation.Priority.ToString();
                try { if (field?.GetValue(e.Operation) is Delegate d) what = $"{d.Method.DeclaringType?.Name}.{d.Method.Name} ({e.Operation.Priority})"; } catch { }
                _job = what;
            };
            ui.Hooks.OperationCompleted += (_, _) => _job = null;
            ui.Hooks.OperationAborted += (_, _) => _job = null;
        }
        catch { }
        try
        {
            // the log keeps the last few runs only
            if (File.Exists(LogPath) && new FileInfo(LogPath).Length > 512 * 1024)
            {
                var keep = File.ReadAllLines(LogPath); File.WriteAllLines(LogPath, keep.Skip(keep.Length / 2));
            }
        }
        catch { }
        Note($"==== Ginkgo started {DateTime.Now:yyyy-MM-dd HH:mm:ss} ({Environment.ProcessorCount} cores)");
        new Thread(Watch) { IsBackground = true, Name = "ui-watch", Priority = ThreadPriority.AboveNormal }.Start();
        new Thread(Writer) { IsBackground = true, Name = "ui-watch-log", Priority = ThreadPriority.BelowNormal }.Start();
    }

    /// <summary>A start-up milestone or a timing, with the time since the program started.</summary>
    public static void Note(string what) => Lines.Enqueue($"{DateTime.Now:HH:mm:ss.fff} +{Since.Elapsed.TotalSeconds,7:F2}s  {what}");

    /// <summary>Names the work the window's thread is doing until the returned object is disposed; slow steps are timed in the log.</summary>
    public static StepScope Step(string name) => new(name);

    public readonly struct StepScope : IDisposable
    {
        private readonly string _prev, _name;
        private readonly long _t0;
        private readonly TimeSpan _gc0;
        public StepScope(string name) { _name = name; _prev = _step; _step = name; _t0 = Stopwatch.GetTimestamp(); _gc0 = GC.GetTotalPauseDuration(); }
        public void Dispose()
        {
            double ms = (Stopwatch.GetTimestamp() - _t0) * 1000.0 / Stopwatch.Frequency;
            if (ms >= 60)
            {
                double gc = (GC.GetTotalPauseDuration() - _gc0).TotalMilliseconds;
                Note($"step {_name}: {ms:F0} ms" + (gc >= 5 ? $" (of which memory clean-up {gc:F0} ms)" : ""));
            }
            _step = _prev;
        }
    }

    private static void Watch()
    {
        var answered = new ManualResetEventSlim(false);
        while (true)
        {
            Thread.Sleep(100);
            var ui = _ui;
            if (ui is null || ui.HasShutdownStarted) return;
            answered.Reset();
            long t0 = Stopwatch.GetTimestamp();
            var gc0 = GC.GetTotalPauseDuration(); int g2 = GC.CollectionCount(2);
            ui.BeginInvoke(DispatcherPriority.Input, () => answered.Set());
            if (answered.Wait(250)) continue;
            // blocked: note what was going on, and how long it lasted
            var seen = new HashSet<string> { Now };
            while (!answered.Wait(50)) { seen.Add(Now); if (ui.HasShutdownStarted) return; }
            double ms = (Stopwatch.GetTimestamp() - t0) * 1000.0 / Stopwatch.Frequency;
            double gcMs = (GC.GetTotalPauseDuration() - gc0).TotalMilliseconds;
            Note($"WINDOW NOT ANSWERING {ms:F0} ms during: {string.Join(", ", seen)}  (memory clean-up paused everything for {gcMs:F0} ms; full clean-ups {GC.CollectionCount(2) - g2}; memory in use {GC.GetTotalMemory(false) / 1048576:N0} MB)");
        }
    }

    private static void Writer()
    {
        while (true)
        {
            Thread.Sleep(1000);
            if (Lines.IsEmpty) continue;
            var batch = new List<string>();
            while (Lines.TryDequeue(out var l)) batch.Add(l);
            try { Directory.CreateDirectory(Path.GetDirectoryName(LogPath)!); File.AppendAllLines(LogPath, batch); } catch { }
        }
    }
}
