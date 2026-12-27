// SPDX-License-Identifier: GPL-3.0-only
namespace LyricsAdapter.WinUI.Playback;

// A reference for visual animations only. The media session remains the sole
// source of elapsed time for lyrics, persistence and taskbar updates.
internal sealed class PlaybackClock
{
    private double time, position, rate, checkAt;
    private int generation = -1;
    public int Revision { get; private set; }

    public bool Calibrate(double now, double actual, double speed, int seek)
    {
        if (generation == seek && speed == rate)
        {
            // A seek can complete after the first paused or buffering sample.
            if (speed <= 0)
            {
                if (Math.Abs(actual - position) < .001) return false;
            }
            else
            {
                if (now < checkAt) return false;
                checkAt = now + .5;
                if (Math.Abs(actual - position - (now - time) * rate) < .08) return false;
            }
        }
        generation = seek;
        Revision++;
        time = now;
        position = actual;
        rate = speed;
        checkAt = now + .5;
        return true;
    }
}
