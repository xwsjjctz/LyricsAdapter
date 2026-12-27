// SPDX-License-Identifier: GPL-3.0-only
using LyricsAdapter.Core;

internal static class LyricsChecks
{
    private static void Check(bool ok, string detail)
    {
        if (!ok) throw new InvalidOperationException("Lyric timing: " + detail);
    }

    public static void Run()
    {
        // Keep the playback clock untouched. A negative LRC offset delays the
        // file's own timestamps, a positive one advances them.
        foreach (var (header, start) in new[]
        {
            ("", 5000), ("[offset:-200]", 5200), ("[offset:  -500 ]", 5500),
            ("[OFFSET:+2500]", 2500), ("[offset:2500]", 2500)
        })
        {
            var lines = Lyrics.Parse(header + "\n[00:05.000]A\n[00:08.25]B", "lrc", 15);
            var doc = new Captions("test", lines);
            Check(lines.Length == 2 && lines[0].Start == start && lines[0].End == start + 3250 &&
                lines[1].End == 15000 && !lines[0].Estimated && lines[0].Words.Length == 0, "LRC " + header);
            Check(doc.Index(start - 1) == -1 && doc.Index(start) == 0 &&
                doc.Index(start + 3250) == 1 && doc.Index(start + 60) == 0, "onset and seek " + header);
        }

        var repeated = Lyrics.Parse("[offset:100]\n[00:01.10][00:03.10]A\n[00:01.10]B", "lrc", 5);
        Check(repeated.Select(l => l.Start).SequenceEqual([1000, 1000, 3000]) &&
            repeated.Select(l => l.End).SequenceEqual([3000, 3000, 5000]), "duplicate line timestamps");
        var clamped = Lyrics.Parse("[offset:+2000]\n[00:00]A\n[00:01]B\n[00:03]C", "lrc", 8);
        Check(clamped[0].Start == 0 && clamped[0].End == 1000 && clamped[1].Start == 0, "offset before zero");

        var timed = Lyrics.Parse("[offset:-200]\n[00:01.00][00:05.00]<00:01.25>A <00:01.50>B<00:01.75>\n[00:08]C", "lrc", 10);
        Check(timed.Length == 3 && timed[0].Start == 1200 && timed[1].Start == 5200 &&
            timed[2].Start == 8200 && timed[2].Words.Length == 0, "line and word clocks must be independent");
        Check(timed.SelectMany(l => l.Words).SequenceEqual([new Word(1450, 1700, "A "), new(1700, 1950, "B"),
            new(5450, 5700, "A "), new(5700, 5950, "B")]), "offset and repeated enhanced-LRC timestamps");
        var open = Lyrics.Parse("[00:02.00]<00:02.00>A <00:02.50>B\n[00:03.00]<00:03.00>C", "lrc", 6);
        Check(open.SelectMany(l => l.Words).SequenceEqual([new Word(2000, 2500, "A "), new(2500, 3000, "B"),
            new(3000, 6000, "C")]), "missing final word timestamp");
        var plain = Lyrics.Parse("[offset:100]\nA\n//\nB", "txt", 8);
        Check(plain.Length == 2 && plain[1].Estimated && plain[1].Start == 4000, "untimed fallback");
    }
}
