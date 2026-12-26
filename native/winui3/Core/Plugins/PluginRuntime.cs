// SPDX-License-Identifier: GPL-3.0-only
using System.IO.Compression;
using System.Security.Cryptography;

namespace LyricsAdapter.Core;

public sealed class PluginRuntimeException(Exception inner) : IOException("Plugin runtime unavailable", inner);

// The app never launches an executable from PATH, an Electron profile or a plugin.
// Pin both the official archive and the binary in the versioned per-user cache.
public static class PluginRuntime
{
    public const string Version = "24.19.0";
    private const string Name = $"node-v{Version}-win-x64";
    private const string ArchiveHash = "57F71AB3652E797D84ACDDC79C81CC9FF1C6DDB2A1974CDB83F00FEE9BFF4C73";
    private const string BinaryHash = "3602F2BB1A10F2CBAB4C36886218A33C1AB3DB87290E73B033C46C77147D0237";
    private const long ArchiveSize = 37_304_352, BinarySize = 92_825_416;
    private static readonly string Root = Path.Combine(Paths.Root, "Runtimes");
    private static readonly string Folder = Path.Combine(Root, Name);
    private static readonly string Binary = Path.Combine(Folder, "node.exe");
    private static readonly string License = Path.Combine(Folder, "LICENSE");
    public static bool Cached => File.Exists(Binary) && File.Exists(License);
    public static event Action<int?>? DownloadProgress;

    private sealed class Reporter : IProgress<double>
    {
        public void Report(double fraction) => DownloadProgress?.Invoke((int)(fraction * 100));
    }

    private static void RequireLocal(string path)
    {
        if ((File.GetAttributes(path) & FileAttributes.ReparsePoint) != 0)
            throw new IOException("Linked plugin runtime path");
    }

    private static async Task<FileStream> Acquire(CancellationToken ct)
    {
        // File sharing also serializes the first download across app instances.
        string path = Path.Combine(Root, Name + ".lock");
        while (true)
        {
            ct.ThrowIfCancellationRequested();
            try { return new FileStream(path, FileMode.OpenOrCreate, FileAccess.Write, FileShare.None); }
            catch (IOException ex) when ((ex.HResult & 0xffff) is 32 or 33)
            {
                await Task.Delay(150, ct).ConfigureAwait(false);
            }
        }
    }

    private static async Task<FileStream?> Verified(CancellationToken ct)
    {
        if (!Cached) return null;
        RequireLocal(Binary);
        RequireLocal(License);
        var file = new FileStream(Binary, FileMode.Open, FileAccess.Read, FileShare.Read, 65536, true);
        try
        {
            if (file.Length == BinarySize &&
                Convert.ToHexString(await SHA256.HashDataAsync(file, ct).ConfigureAwait(false)) == BinaryHash)
                return file;
        }
        catch { file.Dispose(); throw; }
        file.Dispose();
        return null;
    }

    // Keep the verified handle open without write/delete sharing through Process.Start.
    internal static async Task<FileStream> Open(CancellationToken ct)
    {
        using var timeout = CancellationTokenSource.CreateLinkedTokenSource(ct);
        timeout.CancelAfter(TimeSpan.FromMinutes(5));
        var token = timeout.Token;
        try
        {
            token.ThrowIfCancellationRequested();
            RequireLocal(Directory.CreateDirectory(Root).FullName);
            RequireLocal(Directory.CreateDirectory(Folder).FullName);
            using var guard = await Acquire(token).ConfigureAwait(false);
            var cached = await Verified(token).ConfigureAwait(false);
            if (cached != null) return cached;
            try
            {
                DownloadProgress?.Invoke(0);
                await Install(token).ConfigureAwait(false);
                return await Verified(token).ConfigureAwait(false) ?? throw new InvalidDataException("Node binary checksum");
            }
            finally { DownloadProgress?.Invoke(null); }
        }
        catch (OperationCanceledException) when (ct.IsCancellationRequested) { throw; }
        catch (Exception ex) when (ex is IOException or UnauthorizedAccessException or InvalidDataException or
            HttpRequestException or OperationCanceledException)
        {
            throw new PluginRuntimeException(ex);
        }
    }

    private static async Task Install(CancellationToken ct)
    {
        using var request = new HttpRequestMessage(HttpMethod.Get, $"https://nodejs.org/dist/v{Version}/{Name}.zip");
        using var response = await RemoteHttp.Send(request, ct).ConfigureAwait(false);
        response.EnsureSuccessStatusCode();
        string temp = Path.Combine(Folder, Guid.NewGuid().ToString("N"));
        await using var file = new FileStream(temp + ".zip", FileMode.CreateNew, FileAccess.ReadWrite,
            FileShare.None, 65536, FileOptions.Asynchronous | FileOptions.DeleteOnClose);
        if (await RemoteHttp.Copy(response, file, ArchiveSize, new Reporter(), ct).ConfigureAwait(false) != ArchiveSize)
            throw new InvalidDataException("Node archive length");
        file.Position = 0;
        if (Convert.ToHexString(await SHA256.HashDataAsync(file, ct).ConfigureAwait(false)) != ArchiveHash)
            throw new InvalidDataException("Node archive checksum");
        file.Position = 0;
        using var zip = new ZipArchive(file, ZipArchiveMode.Read, leaveOpen: true);
        // Never use archive paths as output paths. Commit the binary last.
        foreach (var destination in new[] { License, Binary })
        {
            string part = temp + ".part";
            var entry = zip.GetEntry(Name + "/" + Path.GetFileName(destination)) ?? throw new InvalidDataException("Node archive");
            try
            {
                await using (var input = await entry.OpenAsync(ct).ConfigureAwait(false))
                await using (var output = new FileStream(part, FileMode.CreateNew, FileAccess.Write, FileShare.None, 65536, true))
                    await input.CopyToAsync(output, ct).ConfigureAwait(false);
                ct.ThrowIfCancellationRequested();
                if (File.Exists(destination)) RequireLocal(destination);
                File.Move(part, destination, true);
            }
            finally { File.Delete(part); }
        }
    }
}
