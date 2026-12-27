// SPDX-License-Identifier: GPL-3.0-only
using System.Globalization;
using LyricsAdapter.Core;
using static LyricsAdapter.WinUI.Rendering.Geometry;
using static System.Math;

namespace LyricsAdapter.WinUI.Rendering;

// All positions are in em, all times in the player's caption clock. Sweeping,
// rising and singing a sustained note have independent envelopes. In particular,
// a seek doesn't need any animation state from before the seek.
internal readonly record struct WordPose(float X, float Y, float Scale, float Glow);

internal readonly record struct WordMotion(int Start, int End, int AccentStart = 0, float Duration = 0,
    float Strength = 0, float Bloom = 0, int Index = 0, int Count = 1)
{
    private float Onset => AccentStart + .4f * Duration * Index / Count;
    public int First => Duration > 0 ? Min(Start, (int)Floor(Onset - 400)) : Start;
    public int Last => Duration > 0 ? Max(Max(End, Start + 1000), (int)Ceiling(Onset + 1.4f * Duration - 400))
        : Max(End, Start + 1000);

    public WordPose At(int ms, bool backing, bool reduced)
    {
        if (reduced) return new(0, 0, 1, 0);
        float rise = backing ? .1f : .05f;
        float y = -rise * Ease((ms - Start) / (double)Max(1000, End - Start), 0, .58);
        if (Duration <= 0) return new(0, y, 1, 0);

        float elapsed = ms - Onset;
        float lift = (elapsed + 400) / (1.4f * Duration);
        if (lift is > 0 and < 1) y -= rise * MathF.Sin(MathF.PI * lift);
        float t = elapsed / Duration;
        if (t is <= 0 or >= 1) return new(0, y, 1, 0);
        float weight = t < .5f ? Ease(2 * t, .2, .58, .4) : 1 - Ease(2 * t - 1, .3, .58);
        float amount = weight * Strength;
        return new((Index - Count * .5f) * .03f * amount, y - .025f * amount,
            1 + .1f * amount, weight * Bloom);
    }

    public WordMotion Emphasize(int start, int end, bool final, int index, int count)
    {
        float length = Max(1000, end - start);
        static float Shape(float ratio) => ratio > 1 ? MathF.Sqrt(ratio) : ratio * ratio * ratio;
        return new(Start, End, start, length * (final ? 1.2f : 1),
            Min(1.2f, Shape(length / 2000) * (final ? .96f : .6f)),
            Min(.8f, Shape(length / 3000) * (final ? .75f : .5f)), index, count);
    }
}

// Text offsets refer to the original UTF-16 string. Never re-shape a substring
// to measure a word: that would change kerning, joining and soft breaks.
internal readonly record struct Syllable(int From, int To, int Start, int End, bool Cjk)
{
    public static Syllable[] Split(Line line)
    {
        List<Syllable> result = [];
        int cursor = 0;
        foreach (var word in line.Words)
        {
            var text = word.Text;
            if (string.IsNullOrWhiteSpace(text)) continue;
            int match = line.Text.IndexOf(text, cursor, StringComparison.Ordinal);
            if (match < 0)
            {
                // Some providers strip outer whitespace from the display
                // line but keep it on the first or last syllable.
                text = text.Trim();
                match = line.Text.IndexOf(text, cursor, StringComparison.Ordinal);
            }
            if (match < 0) continue;
            cursor = match + text.Length;
            if (word.End <= word.Start) continue;
            int units = 0;
            var offsets = StringInfo.ParseCombiningCharacters(text);
            foreach (int at in offsets) if (!char.IsWhiteSpace(text, at)) units++;
            if (units == 0) continue;
            int used = 0;
            int Time(int n) => word.Start + (int)((long)(word.End - word.Start) * n / units);
            int Offset(int n) => n == offsets.Length ? text.Length : offsets[n];
            for (int i = 0; i < offsets.Length;)
            {
                int at = offsets[i];
                if (char.IsWhiteSpace(text, at)) { i++; continue; }
                bool cjk = IsCjk(text, at);
                int begin = used;
                do { i++; used++; }
                while (!cjk && i < offsets.Length && !char.IsWhiteSpace(text, offsets[i]) && !IsCjk(text, offsets[i]));
                result.Add(new(match + at, match + Offset(i), Time(begin), Time(used), cjk));
            }
        }
        return result.ToArray();
    }

    private static bool IsCjk(string text, int at)
    {
        // Include extension ideographs, kana and hangul. Keep combining marks
        // and variation selectors with their base, even across surrogate pairs.
        int c = System.Text.Rune.TryGetRuneAt(text, at, out var rune) ? rune.Value : text[at];
        return c is >= 0x2e80 and <= 0x9fff or >= 0xac00 and <= 0xd7af or >= 0xf900 and <= 0xfaff
            or >= 0x20000 and <= 0x323af;
    }
}
