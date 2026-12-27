// SPDX-License-Identifier: GPL-3.0-only
using Microsoft.UI.Xaml;
using LyricsAdapter.Core;

namespace LyricsAdapter.WinUI;

internal static class Program
{
    private static DesktopActivation? desktop;
    private static string? receipt;

    private static void ConfirmHandoff()
    {
        if (receipt != null) File.WriteAllText(receipt, "ready");
    }

    public static void WindowReady(MainWindow window)
    {
        if (desktop == null) return;
        var queue = window.DispatcherQueue;
        desktop.Listen(confirm => queue.TryEnqueue(() =>
        {
            if (window.ShowExisting()) confirm();
        }));
        ConfirmHandoff();
    }

    [STAThread]
    private static void Main(string[] args)
    {
        if (args is ["--migrate-electron"])
        {
            try
            {
                using var guard = ProfileMigration.Enter(Paths.Root, migrate: true);
                using var input = Console.OpenStandardInput();
                ProfileMigration.Apply(Paths.Root, input);
            }
            catch { Environment.ExitCode = 20; }
            return;
        }
        if (args is ["--handoff", var token] && Guid.TryParseExact(token, "N", out var id))
            receipt = Path.Combine(Paths.Root, $"ready-{id:N}");
        // A pending update can restart this process before it acknowledges the
        // Electron launch. Keep this instance alive and apply on orderly exit.
        if (!args.Contains("--preview", StringComparer.OrdinalIgnoreCase))
            Velopack.VelopackApp.Build().SetAutoApplyOnStartup(receipt == null).Run();
        using var instance = Paths.Preview ? null : new DesktopActivation("LyricsAdapter.Desktop");
        if (instance is { Primary: false })
        {
            if (instance.Redirect(TimeSpan.FromSeconds(20))) ConfirmHandoff();
            return;
        }
        desktop = instance;
        using var lease = Paths.Preview ? null : ProfileMigration.Enter(Paths.Root, migrate: false);
        XamlGeneratedProgram.XamlGeneratedMain();
    }
}

public sealed partial class App : Application
{
    private Window? window;
    public App()
    {
        UnhandledException += (_, args) => Paths.Log("UI", args.Exception);
        AppDomain.CurrentDomain.UnhandledException += (_, args) =>
        {
            if (args.ExceptionObject is Exception error) Paths.Log("process", error);
        };
        InitializeComponent();
    }
    protected override void OnLaunched(LaunchActivatedEventArgs args)
    {
        window = new MainWindow();
        window.Activate();
    }
}
