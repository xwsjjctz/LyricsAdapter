// SPDX-License-Identifier: GPL-3.0-only
using LyricsAdapter.Core;
using Microsoft.UI.Dispatching;
using System.Diagnostics;
using System.Globalization;
using System.Text;
using System.Text.Json;
using System.Text.Json.Serialization;
using System.Threading.Channels;

namespace LyricsAdapter.WinUI.Playback;

internal sealed record TaskbarState(string ArtworkSource, string Title, string Artist, string Line, string NextLine,
    int? LineCursor, int? LineProgress, bool IsPlaying, string PlacementMode, double? ManualPosition);
internal sealed record TaskbarUpdate(string Type, TaskbarState State);
internal sealed record TaskbarVisibility(string Type, bool Visible);

[JsonSourceGenerationOptions(PropertyNamingPolicy = JsonKnownNamingPolicy.CamelCase)]
[JsonSerializable(typeof(TaskbarUpdate))]
[JsonSerializable(typeof(TaskbarVisibility))]
internal sealed partial class TaskbarJson : JsonSerializerContext { }

// The shipped Win32 host is shared with Electron. Protocol v2 counts grapheme
// clusters (not UTF-16 offsets) and expects a file: URI for local artwork.
internal sealed class TaskbarLyrics : IDisposable
{
    public static readonly string Host = Path.Combine(AppContext.BaseDirectory, "LyricsAdapter.TaskbarHost.exe");
    public bool Ready => ready;
    public static bool InUse()
    {
        using var current = Process.GetCurrentProcess();
        var hosts = Process.GetProcessesByName(Path.GetFileNameWithoutExtension(Host));
        try { return hosts.Any(host => host.SessionId == current.SessionId); }
        finally { foreach (var host in hosts) host.Dispose(); }
    }
    private readonly Process child = new();
    private readonly Channel<string> messages = Channel.CreateUnbounded<string>(new() { SingleReader = true, SingleWriter = true });
    private readonly DispatcherQueue ui;
    private readonly Library library;
    private readonly Player player;
    private readonly Action fault;
    private bool disposed, ready, visible;
    private double next;
    private string? last;
    private Line? cachedLine;
    private int[] boundaries = [];
    private readonly List<(Word Token, int Start, int End)> parts = [];
    public TaskbarLyrics(DispatcherQueue dispatcher, Library library, Player player, Action onError)
    {
        ui = dispatcher; this.library = library; this.player = player; fault = onError;
        child.StartInfo = new ProcessStartInfo(Host, "--protocol-version 2")
        {
            UseShellExecute = false,
            CreateNoWindow = true,
            RedirectStandardInput = true,
            RedirectStandardOutput = true,
            StandardInputEncoding = new UTF8Encoding(false),
            StandardOutputEncoding = Encoding.UTF8
        };
        child.EnableRaisingEvents = true;
        child.Exited += (_, _) => Failed();
        child.OutputDataReceived += (_, e) =>
        {
            if (e.Data is { Length: > 0 and < 32768 } line) ui.TryEnqueue(() => Receive(line));
        };
        try
        {
            child.Start();
            child.BeginOutputReadLine();
            _ = Write(child.StandardInput);
        }
        catch { disposed = true; child.Dispose(); throw; }
    }
    private void Failed() => ui.TryEnqueue(() => { if (!disposed) fault(); });
    private async Task Write(StreamWriter output)
    {
        try
        {
            await foreach (var command in messages.Reader.ReadAllAsync().ConfigureAwait(false))
                await output.WriteLineAsync(command).ConfigureAwait(false);
            await output.DisposeAsync().ConfigureAwait(false);
        }
        catch (Exception) { Failed(); }
    }
    private void Receive(string line)
    {
        if (disposed) return;
        try
        {
            using var doc = JsonDocument.Parse(line);
            var msg = doc.RootElement;
            switch (msg.GetProperty("type").GetString())
            {
                case "ready":
                    if (msg.GetProperty("apiVersion").GetInt32() != 2) { Failed(); return; }
                    ready = true;
                    break;
                case "action":
                    switch (msg.GetProperty("action").GetString())
                    {
                        case "previous": player.Step(-1); break;
                        case "next": player.Step(1); break;
                        case "toggle-play": player.Toggle(); break;
                    }
                    break;
                case "placement":
                    var prefs = library.Options;
                    prefs.TaskbarPosition = msg.GetProperty("mode").GetString() == "manual"
                        ? Math.Clamp(msg.GetProperty("position").GetDouble(), 0, 1) : null;
                    prefs.TaskbarPlacement = prefs.TaskbarPosition.HasValue ? "manual" : "auto";
                    break;
            }
        }
        catch (Exception ex) when (ex is JsonException or KeyNotFoundException or InvalidOperationException or FormatException)
        { Paths.Log("taskbar message", ex); }
    }
    private (int? Cursor, int? Progress) Progress(Line? line, int ms)
    {
        if (line == null || !library.Options.WordSync || line.Words.Length == 0) return (null, null);
        if (cachedLine != line)
        {
            cachedLine = line;
            boundaries = StringInfo.ParseCombiningCharacters(line.Text);
            parts.Clear();
            int offset = 0;
            int Count(int position)
            {
                var i = Array.BinarySearch(boundaries, position);
                return i >= 0 ? i : ~i;
            }
            foreach (var word in line.Words)
            {
                int start = line.Text.IndexOf(word.Text, offset, StringComparison.Ordinal);
                if (start < 0 || word.Text.Length == 0) continue;
                offset = start + word.Text.Length;
                parts.Add((word, Count(start), Count(offset)));
            }
        }
        int done = 0;
        foreach (var (word, start, end) in parts)
        {
            if (ms < word.Start) break;
            if (ms >= word.End) { done = end; continue; }
            double pct = (ms - word.Start) / (double)Math.Max(1, word.End - word.Start);
            int cursor = start + (int)((end - start) * pct);
            return (cursor, Math.Min(end, cursor + 1));
        }
        return (Math.Max(0, done - 1), done);
    }
    public void Tick(double now)
    {
        if (!ready || disposed || now < next) return;
        next = now + .055;
        var track = library.Current;
        if (track != null)
        {
            var lyrics = player.Captions;
            var ms = player.CaptionMs;
            var i = lyrics.Index(ms);
            Line? line = i >= 0 ? lyrics.Lines[i] : null;
            var (cursor, progress) = Progress(line, ms);
            var position = library.Options.TaskbarPlacement == "manual" ? library.Options.TaskbarPosition : null;
            var state = new TaskbarState(
                track.Cover is { } path && Path.IsPathFullyQualified(path) ? new Uri(path).AbsoluteUri : "",
                track.Title, track.Artist, line?.Text ?? "",
                i + 1 < lyrics.Lines.Length ? lyrics.Lines[i + 1].Text : "",
                cursor, progress, player.Playing, position == null ? "auto" : "manual", position);
            string update = JsonSerializer.Serialize(new TaskbarUpdate("update", state), TaskbarJson.Default.TaskbarUpdate);
            if (update != last) { messages.Writer.TryWrite(update); last = update; }
        }
        if (visible != (track != null))
        {
            visible = track != null;
            messages.Writer.TryWrite(JsonSerializer.Serialize(new TaskbarVisibility("visibility", visible), TaskbarJson.Default.TaskbarVisibility));
        }
    }
    public void Dispose()
    {
        if (disposed) return;
        disposed = true;
        messages.Writer.TryWrite("{\"type\":\"shutdown\"}");
        messages.Writer.Complete();
        _ = Task.Run(async () =>
        {
            try
            {
                using var timeout = new CancellationTokenSource(TimeSpan.FromSeconds(2));
                await child.WaitForExitAsync(timeout.Token);
            }
            catch (OperationCanceledException) { try { if (!child.HasExited) child.Kill(); } catch (InvalidOperationException) { } }
            finally { child.Dispose(); }
        });
    }
}
