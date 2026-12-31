// SPDX-License-Identifier: GPL-3.0-only
using System.Diagnostics;
using LyricsAdapter.Core;

namespace LyricsAdapter.WinUI.Rendering;

// Opt-in counters for a single preview window. These are application draws,
// not GPU times or display presents (Composition animations can run on their own).
internal sealed class RenderStats : IDisposable
{
    public static RenderStats? Current { get; private set; }
    private readonly StreamWriter output;
    private readonly string log;
    private readonly List<double> work = [], gaps = [];
    private double since, lastFrame;
    private long start;
    private int canvas, library, flow, glass, labels, rows, sweeps, recoveries;
    public int LibraryDraws { get; private set; }
    public int GlassDraws { get; private set; }
    public int RimMasks { get; private set; }
    public int BackgroundDraws { get; private set; }
    public int BackgroundTransitions { get; private set; }
    public void Crossfade() => BackgroundTransitions++;
    public void Rim() => RimMasks++;
    public void Background() => BackgroundDraws++;
    public int Frames { get; private set; }

    private RenderStats(string path)
    {
        log = path + ".log";
        output = new StreamWriter(new FileStream(path + ".csv", FileMode.CreateNew, FileAccess.Write, FileShare.Read)) { AutoFlush = true };
        output.WriteLine("time,span,canvas,library,flow,glass,labels,rows,sweeps,fallbacks,callbacks,work_ms,work_p95,work_p99,gap_p95,gap_p99");
    }

    public static void Enable()
    {
        if (!Paths.Preview || Current != null) return;
        try
        {
            using var process = Process.GetCurrentProcess();
            Current = new(Path.Combine(Path.GetTempPath(), $"LyricsAdapter-render-{process.Id}-{process.StartTime.ToFileTimeUtc()}"));
        }
        catch (Exception ex) when (ex is IOException or UnauthorizedAccessException) { }
    }

    public void Begin(double now, bool full)
    {
        Frames++;
        if (full) canvas++;
        if (lastFrame > 0) gaps.Add(1000 * (now - lastFrame));
        lastFrame = now;
        start = Stopwatch.GetTimestamp();
    }

    public void End() => work.Add(Stopwatch.GetElapsedTime(start).TotalMilliseconds);
    public void Library() { library++; LibraryDraws++; }
    public void Flow() => flow++;
    public void Glass() { glass++; GlassDraws++; }
    public void Labels() => labels++;
    public void Row(bool sweep) { rows++; if (sweep) sweeps++; }
    public void Fallback(Exception ex)
    {
        recoveries++;
        try
        {
            File.AppendAllText(log, $"{ex.GetType().Name} 0x{ex.HResult:X} {ex.StackTrace}\n");
        }
        catch (Exception error) when (error is IOException or UnauthorizedAccessException) { }
    }

    public void Sample(double now)
    {
        if (now - since < 1) return;
        static double P(List<double> sorted, double q) =>
            sorted.Count == 0 ? 0 : sorted[(int)Math.Ceiling(sorted.Count * q) - 1];
        work.Sort(); gaps.Sort();
        try
        {
            output.WriteLine(FormattableString.Invariant(
                $"{now:F3},{now - since:F3},{canvas},{library},{flow},{glass},{labels},{rows},{sweeps},{recoveries},{work.Count},{work.Sum():F3},{P(work, .95):F3},{P(work, .99):F3},{P(gaps, .95):F3},{P(gaps, .99):F3}"));
        }
        catch (IOException) { Dispose(); }
        since = now;
        canvas = library = flow = glass = labels = rows = sweeps = recoveries = 0;
        work.Clear(); gaps.Clear();
    }

    public void Dispose()
    {
        Current = null;
        try { output.Dispose(); } catch (IOException) { }
    }
}
