// SPDX-License-Identifier: GPL-3.0-only
using Microsoft.UI.Composition;
using System.Numerics;
using static System.Math;

namespace LyricsAdapter.WinUI.Rendering;

internal readonly record struct LyricMotion(float Omega, float Damping, double Stagger)
{
    public static LyricMotion Browse => new(28, 1, 0);
    public static LyricMotion Seek => new(14, .88f, .012);
    public static LyricMotion Return => new(10, 15f / 18, .05);
    public static LyricMotion Scale => new(MathF.Sqrt(50), 25 / MathF.Sqrt(800), 0);
    public static LyricMotion Idle => new(0, 1, 0);

    // The vertical spring has mass 0.9. Faster consecutive lines increase
    // stiffness, with critical damping so a new target doesn't ring.
    public static LyricMotion Follow(int interval)
    {
        float rapid = MathF.Pow(Clamp((800 - interval) / 700f, 0, 1), .2f);
        return new(MathF.Sqrt((170 + 50 * rapid) / .9f), 1, .05);
    }

    // Count rows from the top edge of the viewport, not the start of the
    // song. Below the anchor each subsequent delay is slightly shorter.
    public double Delay(int above, int relative)
    {
        if (Stagger == 0) return 0;
        double steps = relative <= 0 ? Max(0, above + relative)
            : above + 21 * (1 - Pow(1 / 1.05, relative));
        return Stagger * steps;
    }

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
