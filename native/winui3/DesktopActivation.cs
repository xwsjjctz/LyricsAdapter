// SPDX-License-Identifier: GPL-3.0-only
namespace LyricsAdapter.WinUI;

// Both the old Electron shortcut and the Velopack shortcut can start the player.
// Keep a single writer per interactive session, even when both are used at once.
internal sealed class DesktopActivation : IDisposable
{
    private readonly EventWaitHandle request, acknowledged;
    private RegisteredWaitHandle? listener;
    public bool Primary { get; }

    public DesktopActivation(string name)
    {
        var scope = new NamedWaitHandleOptions { CurrentUserOnly = true, CurrentSessionOnly = true };
        request = new(false, EventResetMode.AutoReset, name + ".activate", scope, out var primary);
        Primary = primary;
        acknowledged = new(false, EventResetMode.ManualReset, name + ".activated", scope);
    }

    public bool Redirect(TimeSpan timeout)
    {
        acknowledged.Reset();
        request.Set();
        return acknowledged.WaitOne(timeout);
    }

    public void Listen(Action<Action> show)
    {
        listener = ThreadPool.RegisterWaitForSingleObject(request,
            (_, _) => show(() => acknowledged.Set()), null, Timeout.Infinite, executeOnlyOnce: false);
    }

    public void Dispose()
    {
        listener?.Unregister(null);
        acknowledged.Dispose();
        request.Dispose();
    }
}
