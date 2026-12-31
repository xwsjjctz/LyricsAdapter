// SPDX-License-Identifier: GPL-3.0-only
// Shared by the inbox .NET Framework setup launcher (C# 5) and installed .NET player.
using System;
using System.Diagnostics;
using System.Globalization;
using System.IO;
using System.Net.Http;
using System.Security.Cryptography;
using System.Threading;
using System.Threading.Tasks;

namespace LyricsAdapter.WinUI
{
    internal static class RuntimeDependency
    {
        // Pin the Microsoft-signed x64 installer from the Windows App SDK download page.
        // Update the SDK, URL and digest together. Never run an unverified redirect target.
        internal const string Version = "2.7.2";
        internal const string Url = "https://aka.ms/windowsappsdk/2.7/" + Version + "/windowsappruntimeinstall-x64.exe";
        private const string Sha256 = "868F590FB7C3D714F00DE4131B2C2B7108147FE3F52E4C6CB00A343918305F4F";
        private const int Size = 125485368;
        internal static bool Chinese { get { return CultureInfo.CurrentUICulture.TwoLetterISOLanguageName == "zh"; } }

        internal static string Failure(Exception error)
        {
            return (Chinese ? "无法准备 Windows App Runtime。请检查网络或手动安装后重试。" :
                "Could not prepare Windows App Runtime. Check your connection or install it manually and retry.")
                + "\n\n" + Url + "\n\n" + error.Message;
        }

        // Keep probing on the calling thread. A successful bootstrap also
        // initializes the package graph used by WinUI for this process.
        internal static void Ensure(Func<int> initialize, Action install)
        {
            if (initialize() >= 0) return;
            install();
            int hr = initialize();
            if (hr < 0) throw new InvalidOperationException("Windows App Runtime x64: 0x" + hr.ToString("X8"));
        }

        internal static void Install()
        {
            string dir = Path.Combine(Path.GetTempPath(), "LyricsAdapter-Runtime-" + Guid.NewGuid().ToString("N"));
            Directory.CreateDirectory(dir);
            string file = Path.Combine(dir, "WindowsAppRuntimeInstall.exe");
            try
            {
                Download(file).GetAwaiter().GetResult();
                using (var locked = File.Open(file, FileMode.Open, FileAccess.Read, FileShare.Read))
                {
                    Verify(locked);
                    using (var process = Process.Start(new ProcessStartInfo(file, "--quiet")
                    {
                        UseShellExecute = false, CreateNoWindow = true, WorkingDirectory = dir
                    }))
                    {
                        if (process == null) throw new IOException("Cannot start Windows App Runtime setup.");
                        process.WaitForExit();
                        if (process.ExitCode != 0)
                            throw new InvalidOperationException("Windows App Runtime setup: 0x" + process.ExitCode.ToString("X8"));
                    }
                }
            }
            finally
            {
                try { File.Delete(file); Directory.Delete(dir); }
                catch (IOException) { }
                catch (UnauthorizedAccessException) { }
            }
        }

        private static void Verify(Stream installer)
        {
            using (var hash = SHA256.Create())
                if (installer.Length != Size || BitConverter.ToString(hash.ComputeHash(installer)).Replace("-", "") != Sha256)
                    throw new InvalidDataException("Windows App Runtime SHA-256 mismatch.");
        }

        private static async Task Download(string path)
        {
#if !INSTALLED_BUILD
            // The inbox csc launcher otherwise inherits legacy .NET Framework TLS defaults.
            System.Net.ServicePointManager.SecurityProtocol = System.Net.SecurityProtocolType.SystemDefault;
#endif
            using (var client = new HttpClient())
            using (var timeout = new CancellationTokenSource(TimeSpan.FromMinutes(3)))
            using (var response = await client.GetAsync(Url, HttpCompletionOption.ResponseHeadersRead, timeout.Token).ConfigureAwait(false))
            {
                response.EnsureSuccessStatusCode();
                if (response.RequestMessage == null || response.RequestMessage.RequestUri == null ||
                    response.RequestMessage.RequestUri.Scheme != Uri.UriSchemeHttps)
                    throw new InvalidDataException("Expected HTTPS.");
                using (var source = await response.Content.ReadAsStreamAsync().ConfigureAwait(false))
                using (timeout.Token.Register(source.Dispose))
                using (var output = new FileStream(path, FileMode.CreateNew, FileAccess.Write, FileShare.None))
                {
                    byte[] buffer = new byte[81920];
                    int read;
                    while ((read = await source.ReadAsync(buffer, 0, buffer.Length, timeout.Token).ConfigureAwait(false)) > 0)
                    {
                        if (output.Length + read > Size) throw new InvalidDataException("Unexpected installer size.");
                        output.Write(buffer, 0, read);
                    }
                }
            }
        }
    }
}
