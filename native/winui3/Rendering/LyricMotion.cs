// SPDX-License-Identifier: GPL-3.0-only
using LyricsAdapter.Core;
using Microsoft.UI.Composition;
using System.Numerics;
using static System.Math;

namespace LyricsAdapter.WinUI.Rendering;

// Playback decides what is sung. The viewport follows the lead voice, even
// when a more recent backing or parallel line is also being highlighted.
internal readonly record struct LyricMotion(float Omega, float Damping, double Stagger)
{
    public static LyricMotion Browse => new(28, 1, 0);
    public static LyricMotion Return => new(13, 1, 0);
    public static LyricMotion Idle => new(0, 1, 0);

    public static int Lead(Line[] lines, int first, int latest, int position)
    {
        if (latest < 0) return 0;
        int index = first + latest;
        int lead = index;
        // A backing part can outlast its parent. Keep the two together.
        for (int i = index - 1; i >= first; i--)
        {
            var earlier = lines[i];
            if (earlier.Backing) continue;
            if (earlier.End > position || lines[lead].Backing && earlier.End >= lines[index].Start)
                lead = i;
        }
        return lead - first;
    }

    public static LyricMotion Follow(Line[] lines, int index)
    {
        // Tune to the spacing of adjacent lead cues. Short phrases should
        // settle before the next one. After a rest allow a softer landing.
        int before = index - 1, after = index + 1;
        while (before >= 0 && (lines[before].Backing || lines[before].Start == lines[index].Start)) before--;
        while (after < lines.Length && (lines[after].Backing || lines[after].Start == lines[index].Start)) after++;
        int interval = Min(before >= 0 ? lines[index].Start - lines[before].Start : int.MaxValue,
            after < lines.Length ? lines[after].Start - lines[index].Start : int.MaxValue);
        int gap = before >= 0 ? Max(0, lines[index].Start - lines[before].End) : 0;
        float fast = Clamp((1550 - interval) / 1100f, 0, 1);
        float rest = (1 - fast) * Clamp((gap - 180) / 600f, 0, 1);
        return new(11.6f + .8f * fast - 3.2f * rest, .91f + .04f * fast - .11f * rest,
            .045 - .025 * fast);
    }

    // Start above the anchor, then propagate down the viewport. Never let
    // the last visible row fall more than a quarter second behind.
    public double Delay(int relative) => relative < 0 ? 0 : Min(.24, Stagger * (1 + relative * .92));
    public double SettleTime => Omega <= 0 ? 0 : 11 / (Omega * Damping);

    public SpringVector3NaturalMotionAnimation Spring(Compositor compositor, double delay)
    {
        var spring = compositor.CreateSpringVector3Animation();
        // Calibrated against actual WinUI offsets at 100–1000 ms. The
        // compositor uses this as the time scale in exp(-ζ t / T).
        spring.Period = TimeSpan.FromSeconds(1d / Omega);
        spring.DampingRatio = Damping;
        spring.DelayTime = TimeSpan.FromSeconds(delay);
        return spring;
    }

    public static void Snap(Visual visual, string property, Vector3 target)
    {
        // Stopping a native spring and writing the property in the same
        // batch can leave its last sampled value on screen. Replace the
        // animation with a constant so even the first frame is at target.
        using var snap = visual.Compositor.CreateVector3KeyFrameAnimation();
        snap.InsertKeyFrame(0, target);
        snap.InsertKeyFrame(1, target);
        snap.Duration = TimeSpan.FromMilliseconds(1);
        visual.StartAnimation(property, snap);
    }

    // The compositor animates the actual visual. Use the corresponding
    // damped oscillator for a pointer hit, a glass sample or a retarget.
    public (float Offset, float Speed) At(double seconds, float distance, float speed)
    {
        if (Omega <= 0 || seconds >= SettleTime) return default;
        if (seconds <= 0) return (distance, speed);
        float time = (float)seconds;
        float decay = Omega * Damping;
        float w = Omega * MathF.Sqrt(Max(0, 1 - Damping * Damping));
        float c = MathF.Cos(w * time);
        float s = w < .001f ? time : MathF.Sin(w * time) / w;
        float envelope = MathF.Exp(-decay * time);
        return (envelope * (distance * c + (speed + decay * distance) * s),
            envelope * (speed * c - (decay * speed + Omega * Omega * distance) * s));
    }
}
