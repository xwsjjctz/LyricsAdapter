// SPDX-License-Identifier: GPL-3.0-only
using Velopack;
using Velopack.Locators;
using Velopack.Logging;
using Velopack.Sources;

// Run next to the real installed app on a disposable CI runner. Only the
// source is different. No test URLs or alternate keys enter the shipped app.
if (Environment.GetEnvironmentVariable("RUNNER_ENVIRONMENT") != "github-hosted" ||
    Environment.GetEnvironmentVariable("GITHUB_ACTIONS") != "true")
    throw new InvalidOperationException("Hosted Windows runner required");
var source = new TestFeed(new DirectoryInfo(args[0]));
var manager = new UpdateManager(source, new UpdateOptions { ExplicitChannel = "win" },
    VelopackLocator.CreateDefaultForPlatform());
if (!manager.IsInstalled || manager.IsPortable || manager.AppId != "LyricsAdapter.Desktop" ||
    manager.UpdatePendingRestart != null)
    throw new InvalidOperationException("Expected an installed player without a pending update");
var update = await manager.CheckForUpdatesAsync() ?? throw new InvalidOperationException("No update");
await manager.DownloadUpdatesAsync(update);
if (!source.DownloadedDelta || manager.UpdatePendingRestart?.Version.ToString() != args[1])
    throw new InvalidOperationException("Delta update not staged");

sealed class TestFeed(DirectoryInfo folder) : SimpleFileSource(folder)
{
    public bool DownloadedDelta { get; private set; }

    public override async Task DownloadReleaseEntry(IVelopackLogger logger, VelopackAsset asset,
        string destination, Action<int> progress, CancellationToken cancel)
    {
        if (!asset.FileName.EndsWith("-delta.nupkg", StringComparison.Ordinal))
            throw new InvalidOperationException("Unexpected full download");
        await base.DownloadReleaseEntry(logger, asset, destination, progress, cancel);
        DownloadedDelta = true;
        Console.WriteLine($"Staged {asset.FileName} ({asset.Size} bytes)");
    }
}
