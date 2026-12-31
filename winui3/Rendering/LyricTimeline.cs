// SPDX-License-Identifier: GPL-3.0-only
using LyricsAdapter.Core;
using static System.Math;

namespace LyricsAdapter.WinUI.Rendering;

// Only the viewport uses these cues. A click, a mask and the taskbar all keep
// the original media timestamps. A backing voice travels with its main line.
internal readonly record struct LyricCue(int First, int Last, int Start, int End, int Group);

internal sealed class LyricTimeline
{
    private readonly LyricCue[] cues;
    public LyricCue this[int i] => cues[i];

    public LyricTimeline(Line[] lines)
    {
        cues = new LyricCue[lines.Length];
        int group = 0, previousStart = 0, previousEnd = 0, occupiedUntil = 0;
        for (int i = 0; i < lines.Length;)
        {
            int last = i;
            int begin = lines[i].Start, end = lines[i].End;
            while (last + 1 < lines.Length && lines[last + 1].Backing && lines[last + 1].Start <= end)
                end = Max(end, lines[++last].End);

            if (last + 1 < lines.Length)
            {
                var next = lines[last + 1];
                int overlap = end - next.Start;
                if (next.Start > begin && overlap > 0 && (overlap <= 100 || overlap <= (next.End - next.Start) / 10))
                    end = next.Start;
            }
            // Use up to 600 ms of silence for the approach. In a duet the
            // next voice can enter early, after the first 30% of its partner.
            int start = begin >= previousEnd
                ? Max(occupiedUntil, begin - 600)
                : Max(previousStart + (int)((previousEnd - previousStart) * .3), begin - 400);
            start = Clamp(start, i == 0 ? 0 : cues[i - 1].Start, begin);
            var cue = new LyricCue(i, last, start, end, group++);
            Array.Fill(cues, cue, i, last - i + 1);
            occupiedUntil = Max(occupiedUntil, end);
            previousStart = begin;
            previousEnd = end;
            i = last + 1;
        }
    }

    public int Index(int ms)
    {
        int lo = 0, hi = cues.Length;
        while (lo < hi)
        {
            int mid = (lo + hi) / 2;
            if (cues[mid].Start <= ms) lo = mid + 1;
            else hi = mid;
        }
        return lo - 1;
    }

    public int Next(int latest) => latest + 1 < cues.Length ? cues[latest + 1].Start : int.MaxValue;

    public (int Start, int End) Interlude(int latest, int focusEnd, int position)
    {
        int next = Next(latest);
        if (next == int.MaxValue) return default;
        int start = Max(0, focusEnd), end = next - 250;
        return end - start >= 4000 && position >= start && position < end ? (start, end) : default;
    }

    // Hold an overlapping block until a new group enters or the whole block
    // finishes. At a seek use the voices actually sounding at the destination.
    public (int Lead, int End) Focus(int first, int latest, int position, bool seek)
    {
        if (latest < first) return (first, int.MinValue);
        var current = cues[latest];
        int lead = Max(current.First, first), end = current.End;
        int cutoff = seek ? position : current.Start;
        for (int i = current.First - 1; i >= first; i = cues[i].First - 1)
        {
            if (cues[i].End <= cutoff) continue;
            lead = Max(first, cues[i].First);
            end = Max(end, cues[i].End);
        }
        return (lead, end);
    }

    public LyricMotion Follow(int lead)
    {
        int first = cues[lead].First;
        if (first == 0) return LyricMotion.Return;
        var previous = cues[first - 1];
        return LyricMotion.Follow(cues[first].Start - previous.Start);
    }
}
