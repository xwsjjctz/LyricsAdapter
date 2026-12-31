// SPDX-License-Identifier: GPL-3.0-only
using LyricsAdapter.Core;
using System.Security.Cryptography;
using System.Text;
using System.Text.Json;
using System.Text.Json.Nodes;

internal static class AccountChecks
{
    private static void Check(bool ok)
    {
        if (!ok) throw new InvalidOperationException("Account migration invariant failed");
    }

    internal static JsonElement Snapshot(bool enable = false, Action<JsonNode>? edit = null)
    {
        var code = "throw new Error('never execute')"u8.ToArray();
        var digest = Convert.ToHexStringLower(SHA256.HashData(code));
        var manifest = new
        {
            id = "qq", name = "Fixture", main = "main.cjs", version = "1.0.0", apiVersion = 1,
            capabilities = new[] { "search", "stream" }, requiresCookie = true
        };
        var plugin = new
        {
            manifest, manifest.id, manifest.name, manifest.main, manifest.version, manifest.capabilities,
            manifest.requiresCookie, digest, source = code, wasEnabled = true, enabled = enable,
            settings = new Dictionary<string, string> { ["plugin:qq:configuration:locale"] = "\"zh\"" },
            secrets = new { cookie = "fixture-qq-cookie", credential = "fixture-credential" }
        };
        var snapshot = new
        {
            version = 1,
            dav = new { serverUrl = "https://example.invalid/dav", username = "fixture", password = "fixture-password" },
            drive = new { clientId = "fixture.apps.googleusercontent.com", clientSecret = "fixture-secret", folderId = "folder-id" },
            tokens = new { accessToken = "fixture-access", refreshToken = "fixture-refresh", expiresAt = 1900000000123L },
            plugins = new[] { plugin },
            unbound = new[] { new { id = "missing", secrets = new { cookie = "fixture-unbound" }, settings = new { } } }
        };
        var node = JsonSerializer.SerializeToNode(snapshot)!;
        edit?.Invoke(node);
        return JsonSerializer.SerializeToElement(node);
    }

    public static void Run(string root)
    {
        if (!OperatingSystem.IsWindows()) return; // CurrentUser DPAPI is a Windows boundary.
        Check(!Path.Exists(root));
        var snapshot = Snapshot();
        var plugin = snapshot.GetProperty("plugins")[0];
        var code = plugin.GetProperty("source").GetBytesFromBase64();
        var digest = plugin.GetProperty("digest").GetString();
        var result = NativeAccountImport.Apply(snapshot, root);
        Check(result is { Imported: 3, Disabled: 1, Skipped: 1, ImportedDav: true, ImportedDrive: true });
        Check(result.ImportedPlugins.SequenceEqual(["qq"]));
        var store = new SecretStore(root);
        Check(store.Read<WebDavAccount>("dav")?.Password == "fixture-password");
        Check(store.Read<DriveAccount>("drive") is { ExpiresAt: 1900000000L, FolderId: "folder-id", RefreshToken: "fixture-refresh" });
        using (var manager = new PluginManager(root))
        {
            var installed = manager.Installed.Single();
            Check(!installed.Enabled && installed.Digest == digest && manager.HasSecret("qq", "cookie"));
        }
        Check(File.ReadAllBytes(Path.Combine(root, "Plugins", $"pkg_qq_{digest}.cjs")).SequenceEqual(code));
        string directory = Path.Combine(root, "Secrets");
        Check(File.Exists(Path.Combine(directory, "unbound-missing.bin")) && !File.Exists(Path.Combine(directory, "plugin-missing.bin")));
        foreach (string file in Directory.EnumerateFiles(directory))
            Check(!Encoding.UTF8.GetString(File.ReadAllBytes(file)).Contains("fixture-"));
        var before = File.ReadAllBytes(Path.Combine(directory, "plugin-qq.bin"));
        byte[] clear = ProtectedData.Unprotect(before, null, DataProtectionScope.CurrentUser);
        try
        {
            using var json = JsonDocument.Parse(clear);
            Check(json.RootElement.GetProperty("Settings").GetProperty("plugin:qq:configuration:locale").GetString() == "\"zh\"");
        }
        finally { CryptographicOperations.ZeroMemory(clear); }

        var changed = Snapshot(true, data =>
        {
            data["dav"]!["password"] = "different";
            data["plugins"]![0]!["secrets"]!["cookie"] = "different";
        });
        result = NativeAccountImport.Apply(changed, root);
        Check(result is { Imported: 0, Skipped: 4, ImportedDav: false, ImportedDrive: false } && result.ImportedPlugins.Length == 0);
        Check(store.Read<WebDavAccount>("dav")?.Password == "fixture-password");
        Check(File.ReadAllBytes(Path.Combine(directory, "plugin-qq.bin")).SequenceEqual(before));
        using (var manager = new PluginManager(root)) Check(!manager.Installed.Single().Enabled);

        foreach (var invalidate in new Action<JsonNode>[]
        {
            item => item["digest"] = new string('0', 64),
            item => item["wasEnabled"] = false,
            item => item["id"] = "other",
            item => item["settings"]!["plugin:other:storage:item"] = "1"
        })
        {
            try
            {
                NativeAccountImport.Apply(Snapshot(true, data => invalidate(data["plugins"]![0]!)), root);
                throw new InvalidOperationException("An invalid plugin passed validation");
            }
            catch (InvalidDataException) { }
        }

        var platform = Snapshot(true, data =>
        {
            var item = data["plugins"]![0]!;
            item["manifest"] = JsonNode.Parse("""
                {"manifestVersion":1,"id":"translator","name":"Translator","version":"1.0.0","main":"bundle.cjs",
                 "coreApi":"^1.0.0","extensionApis":{"lyrics.translation":"^1.0.0"},"permissions":{"secrets":"own"},
                 "contributes":{"providers":[{"type":"lyrics.translation","id":"default","name":"Translation"}]}}
                """);
            foreach (var key in new[] { "id", "name", "version", "main" })
                item[key] = item["manifest"]![key]!.DeepClone();
            item["capabilities"] = new JsonArray();
            item["requiresCookie"] = false;
            item["settings"] = new JsonObject { ["plugin:translator:storage:page"] = "1" };
            item["secrets"] = new JsonObject { ["apikey"] = "fake-key" };
        });
        result = NativeAccountImport.Apply(platform, root);
        Check(result.ImportedPlugins.SequenceEqual(["translator"]));
        using (var manager = new PluginManager(root))
        {
            var installed = manager.Installed.Single(p => p.Id == "translator");
            Check(installed.Platform && installed.Enabled && !installed.Music && installed.Translators.SequenceEqual(["default"]));
            Check(manager.HasSecret("translator", "apikey") && !manager.HasSecret("translator", "cookie"));
            Check(manager.Installed.Single(p => p.Id == "qq").Enabled == false);
        }
    }
}
