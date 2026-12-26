// SPDX-License-Identifier: GPL-3.0-only
using Microsoft.UI.Xaml;
using LyricsAdapter.Core;

namespace LyricsAdapter.WinUI;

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
