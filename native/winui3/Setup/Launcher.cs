// SPDX-License-Identifier: GPL-3.0-only
// Built by Installer.ps1 for the Windows inbox .NET Framework (x64).
using System;
using System.ComponentModel;
using System.Diagnostics;
using System.IO;
using System.Reflection;
using System.Runtime.InteropServices;
using System.Threading.Tasks;
using System.Windows.Forms;

[assembly: AssemblyProduct("LyricsAdapter")]
[assembly: AssemblyTitle("LyricsAdapter Setup")]
namespace LyricsAdapter.WinUI
{
    internal static class Launcher
    {
        private const string Bootstrap = "Microsoft.WindowsAppRuntime.Bootstrap.dll";
        [DllImport("kernel32.dll", CharSet = CharSet.Unicode, SetLastError = true)]
        private static extern IntPtr LoadLibraryEx(string path, IntPtr reserved, uint flags);
        [DllImport("kernel32.dll", ExactSpelling = true, SetLastError = true)]
        private static extern IntPtr GetProcAddress(IntPtr module, string name);
        [DllImport("kernel32.dll")]
        private static extern bool FreeLibrary(IntPtr module);
        private delegate int Initialize(uint majorMinor, IntPtr tag, ulong minimum, uint options);
        private delegate void Shutdown();

        private static void Extract(string name, string file)
        {
            var bytes = Lzms.Read(Assembly.GetExecutingAssembly(), name);
            using (var output = new FileStream(file, FileMode.CreateNew, FileAccess.Write, FileShare.None))
                output.Write(bytes, 0, bytes.Length);
        }

        private static void InstallRuntime(bool silent)
        {
            if (silent) { RuntimeDependency.Install(); return; }
            Application.EnableVisualStyles();
            using (var dialog = new Form {
                Text = "LyricsAdapter", StartPosition = FormStartPosition.CenterScreen,
                FormBorderStyle = FormBorderStyle.FixedDialog, ControlBox = false,
                Width = 440, Height = 126, Padding = new Padding(16)
            })
            {
                dialog.Controls.Add(new Label { Dock = DockStyle.Fill, Text = RuntimeDependency.Chinese
                    ? "正在下载并安装 Windows App Runtime，请稍候…"
                    : "Downloading and installing Windows App Runtime…" });
                dialog.Controls.Add(new ProgressBar { Dock = DockStyle.Bottom, Style = ProgressBarStyle.Marquee });
                Exception failure = null;
                dialog.Shown += async delegate {
                    try { await Task.Run((Action)RuntimeDependency.Install); }
                    catch (Exception error) { failure = error; }
                    finally { dialog.Close(); }
                };
                dialog.ShowDialog();
                if (failure != null) throw failure;
            }
        }

        private static int Prepare(string file, bool checkOnly, bool silent)
        {
            Extract(Bootstrap, file);
            // Restrict dependency resolution to the extracted DLL's directory and System32.
            IntPtr module = LoadLibraryEx(file, IntPtr.Zero, 0x100 | 0x800);
            if (module == IntPtr.Zero) throw new Win32Exception();
            try
            {
                var init = (Initialize)Marshal.GetDelegateForFunctionPointer(
                    GetProcAddress(module, "MddBootstrapInitialize2"), typeof(Initialize));
                var shutdown = (Shutdown)Marshal.GetDelegateForFunctionPointer(
                    GetProcAddress(module, "MddBootstrapShutdown"), typeof(Shutdown));
                var v = new Version(RuntimeDependency.Version);
                uint release = ((uint)v.Major << 16) | (uint)v.Minor;
                ulong minimum = ((ulong)release << 32) | ((ulong)v.Build << 16);
                Func<int> probe = () => init(release, IntPtr.Zero, minimum, 0);
                if (checkOnly)
                {
                    int hr = probe();
                    if (hr < 0) return hr;
                }
                else RuntimeDependency.Ensure(probe, () => InstallRuntime(silent));
                shutdown();
                return 0;
            }
            finally { FreeLibrary(module); }
        }

        [STAThread]
        private static int Main(string[] args)
        {
            bool checkOnly = args.Length == 1 && args[0] == "--check-runtime";
            bool silent = checkOnly || Array.Exists(args, x => x == "--silent" || x == "-s");
            string dir = Path.Combine(Path.GetTempPath(), "LyricsAdapter-Setup-" + Guid.NewGuid().ToString("N"));
            string bootstrap = Path.Combine(dir, Bootstrap);
            string setup = Path.Combine(dir, "Setup.exe");
            bool prepared = false;
            try
            {
                Directory.CreateDirectory(dir);
                int hr = Prepare(bootstrap, checkOnly, silent);
                if (checkOnly) return hr;
                prepared = true;
                Extract("Setup.exe", setup);
                // Pass the original argument tail through verbatim, including
                // --silent for the Electron handoff and quoted --installto paths.
                string command = Environment.CommandLine;
                int end = command[0] == '"' ? command.IndexOf('"', 1) + 1 : command.IndexOfAny(new[] { ' ', '\t' });
                string tail = end < 0 ? "" : command.Substring(end).TrimStart();
                using (var process = Process.Start(new ProcessStartInfo(setup, tail) { UseShellExecute = false }))
                {
                    process.WaitForExit();
                    return process.ExitCode;
                }
            }
            catch (Exception error)
            {
                if (!silent) MessageBox.Show(prepared ? error.Message : RuntimeDependency.Failure(error),
                    "LyricsAdapter", MessageBoxButtons.OK, MessageBoxIcon.Error);
                return 21;
            }
            finally
            {
                try { File.Delete(bootstrap); File.Delete(setup); Directory.Delete(dir); }
                catch (IOException) { }
                catch (UnauthorizedAccessException) { }
            }
        }
    }
}
