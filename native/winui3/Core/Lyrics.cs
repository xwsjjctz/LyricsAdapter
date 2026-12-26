// SPDX-License-Identifier: GPL-3.0-only
using System.Net;
using System.Text.RegularExpressions;
using Lyricify.Lyrics.Models;
using Lyricify.Lyrics.Parsers;

namespace LyricsAdapter.Core;

public record Word(int Start, int End, string Text);
public record Line(int Start, int End, string Text, Word[] Words, bool Right = false, bool Backing = false, string? Translation = null, bool Estimated = false);
public record Captions(string Source, Line[] Lines)
{
    public static readonly Captions Empty = new("", []);
    public int Index(int ms)
    {
        int lo = 0, hi = Lines.Length;
        while (lo < hi)
        {
            var mid = (lo + hi) / 2;
            if (Lines[mid].Start <= ms) lo = mid + 1;
            else hi = mid;
        }
        return lo - 1;
    }
}

public static partial class Lyrics
{
    public const int Limit = 2097152;
    public static int Ms(double seconds) => (int)Math.Clamp(Math.Round(seconds * 1000), 0, 86400000);
    public static Line[] Normalize(IEnumerable<Line> source, double duration)
    {
        var lines = source.Where(l => !string.IsNullOrWhiteSpace(l.Text) && l.Text.Length <= 16384)
            .Take(30000).OrderBy(l => l.Start).ToArray();
        int next = Ms(duration);
        for (int i = lines.Length - 1; i >= 0; i--)
        {
            var l = lines[i];
            if (i + 1 < lines.Length && lines[i + 1].Start > l.Start) next = lines[i + 1].Start;
            int start = Math.Clamp(l.Start, 0, 86400000);
            int end = l.End > start ? l.End : next > start ? next : start + 4000;
            var words = l.Words.Length > 1024 ? [] : l.Words.ToArray();
            for (int j = 0; j < words.Length; j++)
            {
                var w = words[j];
                int begin = Math.Clamp(w.Start, 0, 86400000);
                int stop = w.End > begin ? w.End : string.IsNullOrWhiteSpace(w.Text) ? begin : j + 1 < words.Length ? words[j + 1].Start : end;
                words[j] = w with { Start = begin, End = Math.Clamp(stop, begin, 86400000) };
                end = Math.Max(end, words[j].End);
            }
            lines[i] = l with { Start = start, End = Math.Clamp(end, start + 1, 86400001), Words = words };
        }
        return lines;
    }

    [GeneratedRegex(@"(?:\[|<)(\d+):(\d{1,2})(?:[.:](\d{1,3}))?(?:\]|>)")]
    private static partial Regex Stamp();
    [GeneratedRegex(@"(?im)^\s*\[(?:ti|ar|al|by|offset|re|ve|length|sign):[^\]\n]*\]\s*$")]
    private static partial Regex Header();
    private static int Timestamp(Match m)
    {
        int ms = int.TryParse(m.Groups[1].Value, out var v) ? Math.Clamp(v, 0, 1440) * 60000 : 0;
        return ms + int.Parse(m.Groups[2].Value) * 1000 + int.Parse(m.Groups[3].Value.PadRight(3, '0'));
    }
    private static IEnumerable<Line> Enhanced(string raw)
    {
        foreach (var row in raw.Split('\n'))
        {
            var stamps = Stamp().Matches(row);
            if (stamps.Count == 0) continue;
            List<Word> words = [];
            for (int i = 0; i < stamps.Count; i++)
            {
                var m = stamps[i];
                var text = row[(m.Index + m.Length)..(i + 1 == stamps.Count ? row.Length : stamps[i + 1].Index)].TrimEnd('\r');
                if (text.Length > 0) words.Add(new(Timestamp(m), i + 1 == stamps.Count ? 0 : Timestamp(stamps[i + 1]), text));
            }
            if (words.Count > 0) yield return new(Timestamp(stamps[0]), 0, string.Concat(words.Select(w => w.Text)), words.ToArray());
        }
    }
    private static Line ConvertLine(ILineInfo line, bool backing)
    {
        var words = line is SyllableLineInfo syllables
            ? syllables.Syllables.Select(w => new Word(w.StartTime, w.EndTime, w.Text)).ToArray() : [];
        return new(line.StartTime ?? 0, line.EndTime ?? 0, line.Text, words, line.LyricsAlignment == LyricsAlignment.Right,
            backing, (line as IFullLineInfo)?.ChineseTranslation);
    }
    private static IEnumerable<Line> ConvertLines(LyricsData doc)
    {
        if (doc.Lines == null) yield break;
        foreach (var l in doc.Lines)
        {
            if (l.StartTime == null) continue;
            yield return ConvertLine(l, false);
            if (l.SubLine?.StartTime != null) yield return ConvertLine(l.SubLine, true);
        }
    }

    public static Line[] Parse(string? text, string format, double duration)
    {
        if (string.IsNullOrWhiteSpace(text) || text.Length > Limit) return [];
        string raw = text.TrimStart('\uFEFF').Trim();
        string kind = format.TrimStart('.').ToLowerInvariant();
        try
        {
            if (kind == "qrc")
            {
                var index = raw.IndexOf("LyricContent=\"", StringComparison.OrdinalIgnoreCase);
                if (index >= 0)
                {
                    raw = raw[(index + 14)..];
                    int end = raw.LastIndexOf('"');
                    if (end >= 0) raw = WebUtility.HtmlDecode(raw[..end]);
                }
            }
            if (kind is "ttml" && raw.Contains("<!DOCTYPE", StringComparison.OrdinalIgnoreCase)) return [];
            if (kind is "lrc" or "txt" && raw.Contains('<') && Stamp().Matches(raw).Any(m => m.Value[0] == '<'))
                return Normalize(Enhanced(raw), duration);
            var parsed = kind switch
            {
                "ttml" => TtmlParser.Parse(raw, true),
                "qrc" => QrcParser.Parse(raw),
                "yrc" => YrcParser.Parse(raw),
                _ => LrcParser.Parse(raw)
            };
            if (parsed?.Lines is { Count: > 0 })
            {
                var result = Normalize(ConvertLines(parsed), duration);
                if (result.Length > 0) return result;
            }
        }
        catch (Exception ex) when (ex is not OutOfMemoryException) { Paths.Log("caption parser", ex); }
        if (kind is "qrc" or "yrc" or "ttml") return [];
        var plain = Header().Replace(raw, "").Split(['\r', '\n'], StringSplitOptions.RemoveEmptyEntries | StringSplitOptions.TrimEntries)
            .Where(s => s != "//").ToArray();
        double length = duration > 0 ? duration / Math.Max(1, plain.Length) : 4;
        return Normalize(plain.Select((s, i) => new Line(Ms(i * length), Ms((i + 1) * length), s, [], Estimated: true)), duration);
    }

    public static Captions Load(Song song, bool matchSidecars = true)
    {
        Captions? Side(string? file)
        {
            if (string.IsNullOrEmpty(file)) return null;
            try
            {
                if (new System.IO.FileInfo(file) is not { Exists: true, Length: > 0 and <= Limit }) return null;
                var lines = Parse(File.ReadAllText(file), Path.GetExtension(file), song.Duration);
                return lines.Length > 0 ? new(Path.GetFileName(file), lines) : null;
            }
            catch (Exception ex) when (ex is IOException or UnauthorizedAccessException)
            { Paths.Log("sidecar", ex); return null; }
        }
        if (Side(song.CaptionFile) is { } preferred) return preferred;
        if (song.Source != Origin.Local) return Captions.Empty;
        if (matchSidecars)
        {
            foreach (string ext in new[] { "ttml", "qrc", "yrc" })
                if (Side(Path.ChangeExtension(song.FilePath, ext)) is { } side) return side;
        }
        var cached = song.CachedLyrics ?? [];
        if (cached.Any(l => l.Words.Length > 0)) return new("Electron", cached);
        var embedded = Metadata.Captions(song);
        if (embedded.Lines.Any(l => l.Words.Length > 0)) return embedded;
        var lrc = matchSidecars ? Side(Path.ChangeExtension(song.FilePath, "lrc")) : null;
        if (lrc?.Lines.Any(l => !l.Estimated) == true) return lrc;
        if (cached.Length > 0) return new("Electron", cached);
        return embedded.Lines.Length > 0 ? embedded : lrc ?? Captions.Empty;
    }
}
