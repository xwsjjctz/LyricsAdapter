// SPDX-License-Identifier: GPL-3.0-only
// Both the packer and launcher target the inbox x64 .NET Framework.
using System;
using System.ComponentModel;
using System.IO;
using System.Linq;
using System.Reflection;
using System.Runtime.InteropServices;
using System.Security.Cryptography;

[assembly: DefaultDllImportSearchPaths(DllImportSearchPath.System32)]

namespace LyricsAdapter.WinUI
{
    internal static class Lzms
    {
        private const uint Algorithm = 5; // COMPRESS_ALGORITHM_LZMS, buffer mode
        private const int MaxBytes = 256 * 1024 * 1024;

        [DllImport("cabinet.dll", SetLastError = true)]
        private static extern bool CreateDecompressor(uint algorithm, IntPtr allocator, out IntPtr handle);
        [DllImport("cabinet.dll", SetLastError = true)]
        private static extern bool Decompress(IntPtr handle, byte[] source, long length, byte[] output, long capacity, out long written);
        [DllImport("cabinet.dll")]
        private static extern bool CloseDecompressor(IntPtr handle);

        // Validate each resource before writing an executable or loading a DLL.
        internal static byte[] Read(Assembly assembly, string name)
        {
            using (var stream = assembly.GetManifestResourceStream(name + ".lzms"))
            using (var reader = new BinaryReader(stream))
            using (var hash = SHA256.Create())
            {
                int size = reader.ReadInt32();
                if (size <= 0 || size > MaxBytes) throw new InvalidDataException(name);
                byte[] expected = reader.ReadBytes(32);
                byte[] data = reader.ReadBytes(checked((int)(stream.Length - stream.Position)));
                byte[] raw = new byte[size];
                IntPtr handle;
                if (!CreateDecompressor(Algorithm, IntPtr.Zero, out handle)) throw new Win32Exception();
                try
                {
                    long written;
                    if (!Decompress(handle, data, data.Length, raw, raw.Length, out written)) throw new Win32Exception();
                    if (written != size || !expected.SequenceEqual(hash.ComputeHash(raw)))
                        throw new InvalidDataException("Corrupt setup resource: " + name);
                    return raw;
                }
                finally { CloseDecompressor(handle); }
            }
        }

#if PACK_TOOL
        [DllImport("cabinet.dll", SetLastError = true)]
        private static extern bool CreateCompressor(uint algorithm, IntPtr allocator, out IntPtr handle);
        [DllImport("cabinet.dll", SetLastError = true)]
        private static extern bool SetCompressorInformation(IntPtr handle, uint type, ref int value, long length);
        [DllImport("cabinet.dll", SetLastError = true)]
        private static extern bool Compress(IntPtr handle, byte[] source, long length, byte[] output, long capacity, out long written);
        [DllImport("cabinet.dll")]
        private static extern bool CloseCompressor(IntPtr handle);

        private static void Pack(byte[] raw, string path)
        {
            if (raw.Length == 0 || raw.Length > MaxBytes) throw new InvalidDataException(path);
            IntPtr handle;
            if (!CreateCompressor(Algorithm, IntPtr.Zero, out handle)) throw new Win32Exception();
            try
            {
                int block = 32 * 1024 * 1024;
                if (!SetCompressorInformation(handle, 1, ref block, sizeof(int))) throw new Win32Exception();
                long size;
                Compress(handle, raw, raw.Length, null, 0, out size);
                if (size <= 0) throw new Win32Exception();
                var data = new byte[size];
                if (!Compress(handle, raw, raw.Length, data, size, out size)) throw new Win32Exception();
                using (var file = new BinaryWriter(File.Open(path, FileMode.CreateNew, FileAccess.Write)))
                using (var hash = SHA256.Create())
                {
                    file.Write(raw.Length);
                    file.Write(hash.ComputeHash(raw));
                    file.Write(data, 0, checked((int)size));
                }
            }
            finally { CloseCompressor(handle); }
        }

        // Run once before embedding, then compare the finished launcher's
        // resources against the exact inputs, including any Velopack signature.
        private static int Main(string[] args)
        {
            try
            {
                var assembly = args[0] == "pack" ? null : Assembly.Load(File.ReadAllBytes(args[0]));
                for (int i = 1; i < args.Length; i++)
                {
                    var raw = File.ReadAllBytes(args[i]);
                    if (assembly == null) Pack(raw, args[i] + ".lzms");
                    else if (!Read(assembly, Path.GetFileName(args[i])).SequenceEqual(raw))
                        throw new InvalidDataException(args[i]);
                }
                return 0;
            }
            catch (Exception error) { Console.Error.WriteLine(error); return 1; }
        }
#endif
    }
}
