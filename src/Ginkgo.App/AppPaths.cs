using System.IO;

namespace Ginkgo.App;

/// <summary>
/// Where Ginkgo keeps its own files (settings, the index, logs): %LOCALAPPDATA%\Ginkgo, outside the program's App folder, so an
/// update (which replaces App) never touches them. GINKGO_DATA points it elsewhere (the build's update test uses this).
/// </summary>
public static class AppPaths
{
    public static string Data { get; } =
        Environment.GetEnvironmentVariable("GINKGO_DATA") is { Length: > 0 } d
            ? Path.GetFullPath(d)
            : Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData), "Ginkgo");

    public static string Logs => Path.Combine(Data, "logs");
}
