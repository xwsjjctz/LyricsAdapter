// SPDX-License-Identifier: GPL-3.0-only
using System.Diagnostics;
using System.Text;
using System.Text.Json;

namespace LyricsAdapter.Core;

// A helper process limits the effects of a crash or a hung plugin. The Node
// permission model is a guardrail, not a sandbox for untrusted JavaScript.
internal sealed class PluginGuest : IDisposable
{
    private readonly Process child;
    private static readonly string Folder = Path.Combine(AppContext.BaseDirectory, "Plugins");
    private static readonly string Script = Path.Combine(Folder, "guest.mjs");
    public static bool Available => File.Exists(Script);
    public bool Alive => !child.HasExited;
    public static Task<FileStream> OpenRuntime(CancellationToken ct) => Available
        ? PluginRuntime.Open(ct) : throw new NotSupportedException("Plugin support is disabled");

    public PluginGuest(FileStream runtime, string? entry = null, string? cache = null)
    {
        var utf8 = new UTF8Encoding(false, true);
        var start = new ProcessStartInfo(runtime.Name)
        {
            WorkingDirectory = Folder,
            UseShellExecute = false,
            CreateNoWindow = true,
            RedirectStandardInput = true,
            RedirectStandardOutput = true,
            RedirectStandardError = true,
            StandardInputEncoding = utf8,
            StandardOutputEncoding = utf8,
            StandardErrorEncoding = Encoding.UTF8
        };
        start.Environment.Clear();
        start.Environment["SystemRoot"] = Environment.GetFolderPath(Environment.SpecialFolder.Windows);
        start.ArgumentList.Add("--max-old-space-size=320");
        start.ArgumentList.Add("--permission");
        start.ArgumentList.Add("--allow-fs-read=" + Script);
        if (entry != null) start.ArgumentList.Add("--allow-fs-read=" + entry);
        if (cache != null)
        {
            start.ArgumentList.Add("--allow-fs-read=" + cache);
            start.ArgumentList.Add("--allow-fs-write=" + cache);
        }
        start.ArgumentList.Add(Script);
        child = Process.Start(start) ?? throw new IOException("Plugin process");
        _ = Drain(child.StandardError.BaseStream);
    }
    private static async Task Drain(Stream stream)
    {
        try { await stream.CopyToAsync(Stream.Null).ConfigureAwait(false); }
        catch (IOException) { }
        catch (ObjectDisposedException) { }
    }
    public async Task<JsonElement> Exchange(PluginRequest request, int limit, double seconds, CancellationToken token)
    {
        using var budget = CancellationTokenSource.CreateLinkedTokenSource(token);
        budget.CancelAfter(TimeSpan.FromSeconds(seconds));
        var ct = budget.Token;
        using var cancel = ct.Register(Stop);
        try
        {
            string json = JsonSerializer.Serialize(request, PluginJson.Default.PluginRequest);
            if (json.Length > 10 * 1024 * 1024) throw new InvalidDataException("Plugin request too large");
            await child.StandardInput.WriteLineAsync(json.AsMemory(), ct).ConfigureAwait(false);
            await child.StandardInput.FlushAsync(ct).ConfigureAwait(false);
            var builder = new StringBuilder();
            var buffer = new char[16384];
            while (builder.Length <= limit)
            {
                int n = await child.StandardOutput.ReadAsync(buffer.AsMemory(), ct).ConfigureAwait(false);
                if (n <= 0) throw new EndOfStreamException();
                int lf = Array.IndexOf(buffer, '\n', 0, n);
                builder.Append(buffer, 0, lf < 0 ? n : lf);
                if (lf < 0) continue;
                if (builder.Length > limit || lf != n - 1) break;
                using var response = JsonDocument.Parse(builder.ToString());
                var root = response.RootElement;
                if (root.GetProperty("ok").ValueKind != JsonValueKind.True) throw new InvalidDataException("Plugin rejected request");
                return root.Clone();
            }
            throw new InvalidDataException("Plugin output too large");
        }
        catch
        {
            Stop();
            ct.ThrowIfCancellationRequested();
            throw;
        }
    }
    private void Stop()
    {
        try { if (!child.HasExited) child.Kill(entireProcessTree: true); }
        catch (Exception ex) when (ex is InvalidOperationException or System.ComponentModel.Win32Exception or NotSupportedException) { }
    }
    public void Dispose() { Stop(); child.Dispose(); }
}
