// SPDX-License-Identifier: GPL-3.0-only
using Microsoft.UI.Xaml;
using LyricsAdapter.Core;

namespace LyricsAdapter.WinUI;

internal static class Program
{
#if INSTALLED_BUILD
    [System.Runtime.InteropServices.DllImport("user32.dll", CharSet = System.Runtime.InteropServices.CharSet.Unicode)]
    private static extern int MessageBox(nint window, string message, string title, uint flags);

    private static int InitializeRuntime()
    {
        // Same version and architecture check as the SDK's module initializer,
        // without opening its download prompt.
        Microsoft.Windows.ApplicationModel.DynamicDependency.Bootstrap.TryInitialize(
            Microsoft.WindowsAppSDK.Release.MajorMinor, Microsoft.WindowsAppSDK.Release.VersionTag,
            new Microsoft.Windows.ApplicationModel.DynamicDependency.PackageVersion(Microsoft.WindowsAppSDK.Runtime.Version.UInt64),
            Microsoft.Windows.ApplicationModel.DynamicDependency.Bootstrap.InitializeOptions.None, out int hr);
        return hr;
    }
#endif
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
#if INSTALLED_BUILD
        if (args is ["--check-runtime"])
        {
            Environment.ExitCode = InitializeRuntime();
            return;
        }
#endif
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
#if INSTALLED_BUILD
        try { RuntimeDependency.Ensure(InitializeRuntime, RuntimeDependency.Install); }
        catch (Exception error)
        {
            Paths.Log("Windows App Runtime", error);
            MessageBox(0, RuntimeDependency.Failure(error), "LyricsAdapter", 0x10);
            Environment.ExitCode = 21;
            return;
        }
#endif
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
