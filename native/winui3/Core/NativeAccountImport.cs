// SPDX-License-Identifier: GPL-3.0-only
using System.Text.Json;
using System.Text.RegularExpressions;

namespace LyricsAdapter.Core;

public sealed record NativeAccountResult(int Imported, int Skipped, int Disabled,
    bool ImportedDav, bool ImportedDrive, string[] ImportedPlugins);

/// <summary>Import the snapshot from the trusted Electron process into a private
/// staging directory. Only the caller may publish it after all stores succeed.</summary>
public static class NativeAccountImport
{
    private static void Require(bool valid)
    {
        if (!valid) throw new InvalidDataException("Invalid account or plugin snapshot");
    }

    private static string Text(JsonElement data, string name, string? fallback = null)
    {
        var value = data.Field(name);
        if (fallback != null && value.ValueKind == JsonValueKind.Undefined) return fallback;
        Require(value.ValueKind == JsonValueKind.String);
        var text = value.GetString()!;
        Require(text.Length <= 65536 && !text.Contains('\0'));
        return text;
    }

    private static WebDavAccount WebDavSettings(JsonElement data)
    {
        var account = new WebDavAccount(Text(data, "serverUrl"), Text(data, "username"), Text(data, "password"));
        Require(!string.IsNullOrWhiteSpace(account.Username));
        _ = new WebDav(account); // Enforce the native transport and path policy, no request.
        return account;
    }

    private static DriveAccount DriveSettings(JsonElement data, JsonElement tokens)
    {
        var client = Text(data, "clientId").Trim();
        var folder = Text(data, "folderId", "root");
        Require(Drive.ValidId(folder));
        var account = new DriveAccount(client, Text(data, "clientSecret", ""), folder, Text(data, "folderName", "Google Drive"));
        // The Electron settings form can contain an incomplete, signed-out draft.
        if (tokens.ValueKind == JsonValueKind.Null) return account;
        Require(client.Length <= 256 && client.EndsWith(".apps.googleusercontent.com", StringComparison.Ordinal));
        var refresh = Text(tokens, "refreshToken", "");
        var access = Text(tokens, "accessToken", "");
        var scope = Text(tokens, "scope", "");
        Require(scope == "" || scope.Split(' ').Contains("https://www.googleapis.com/auth/drive.readonly"));
        Require((refresh != "" || access != "") && !access.Any(char.IsControl) && !refresh.Any(char.IsControl));
        long milliseconds = tokens.GetProperty("expiresAt").GetInt64();
        Require(milliseconds >= 0);
        return account with { RefreshToken = refresh, AccessToken = access, ExpiresAt = milliseconds / 1000 };
    }

    private static PluginManager.Data Data(JsonElement item, string id)
    {
        var secrets = item.GetProperty("secrets").Deserialize(PluginJson.Default.StringMap)!;
        var settings = item.GetProperty("settings").Deserialize(PluginJson.Default.StringMap)!;
        Require(secrets != null && settings != null);
        foreach (var (key, value) in secrets!)
            Require(PluginManager.ValidId(key) && value is { Length: <= 65536 });
        foreach (var (key, value) in settings!)
            Require(key.StartsWith($"plugin:{id}:", StringComparison.Ordinal) && key.Length <= 256 &&
                value is { Length: <= 1048576 });
        return new PluginManager.Data(secrets, settings);
    }

    private static Package ReadPlugin(JsonElement item)
    {
        var manifest = item.GetProperty("manifest");
        Require(manifest.ValueKind == JsonValueKind.Object && !manifest.TryGetProperty("platform", out _));
        foreach (var key in new[] { "id", "name", "version", "main" })
            Require(Text(item, key) == Text(manifest, key));
        Require(!string.IsNullOrWhiteSpace(item.Str("name")) && item.Str("version").Length is > 0 and <= 128 &&
            Regex.IsMatch(item.Str("main"), @"\A[a-zA-Z0-9_.-]{1,250}\.cjs\z"));
        if (manifest.TryGetProperty("manifestVersion", out var version))
        {
            Require(version.GetInt32() == 1);
            foreach (var provider in manifest.GetProperty("contributes").GetProperty("providers").EnumerateArray())
                Require(PluginManager.ValidId(Text(provider, "id")) && Text(provider, "type").Length > 0);
        }
        else
        {
            Require(manifest.GetProperty("apiVersion").GetInt32() == 1 &&
                manifest.GetProperty("requiresCookie").GetBoolean() == item.GetProperty("requiresCookie").GetBoolean() &&
                JsonElement.DeepEquals(manifest.GetProperty("capabilities"), item.GetProperty("capabilities")));
        }
        bool enabled = item.GetProperty("enabled").GetBoolean();
        Require(item.GetProperty("wasEnabled").GetBoolean() || !enabled);
        var source = item.GetProperty("source").GetBytesFromBase64();
        PluginManager.ValidateContent(manifest, source);
        var package = PluginManager.InspectedPackage(manifest, source, item, enabled);
        Require(package.Info.Digest == Text(item, "digest"));
        return package;
    }

    public static NativeAccountResult Apply(JsonElement accounts, string root)
    {
        Require(accounts.GetProperty("version").GetInt32() == 1);
        var dav = accounts.GetProperty("dav");
        var drive = accounts.GetProperty("drive");
        var tokens = accounts.GetProperty("tokens");
        Require(drive.ValueKind != JsonValueKind.Null || tokens.ValueKind == JsonValueKind.Null);

        Directory.CreateDirectory(root);
        var secrets = Path.Combine(root, "Secrets");
        var plugins = Path.Combine(root, "Plugins");
        foreach (var folder in new[] { root, secrets, plugins })
            if (Path.Exists(folder))
                Require((File.GetAttributes(folder) & (FileAttributes.ReparsePoint | FileAttributes.Directory)) == FileAttributes.Directory);
        bool Exists(string id)
        {
            var path = Path.Combine(secrets, id + ".bin");
            if (!Path.Exists(path)) return false;
            Require((File.GetAttributes(path) & (FileAttributes.ReparsePoint | FileAttributes.Directory)) == 0);
            return true;
        }

        _ = Exists("approved");
        using var manager = new PluginManager(root); // Reads local approvals only, never starts Node.
        var store = new SecretStore(root);
        int skipped = 0;
        bool Save<T>(string id, T account) where T : class
        {
            if (Exists(id)) { skipped++; return false; }
            store.Write(id, account);
            return true;
        }
        bool importedDav = dav.ValueKind != JsonValueKind.Null && Save("dav", WebDavSettings(dav));
        bool importedDrive = drive.ValueKind != JsonValueKind.Null && Save("drive", DriveSettings(drive, tokens));
        var imported = new List<string>();
        int disabled = 0;
        var seen = new HashSet<string>();
        foreach (var item in accounts.GetProperty("plugins").EnumerateArray())
        {
            var package = ReadPlugin(item);
            var id = package.Info.Id;
            Require(seen.Add(id));
            var data = Data(item, id);
            // Never give an existing package a different account, even when
            // its id matches. An orphaned native secret also blocks installation.
            if (manager.Installed.Any(p => p.Id == id) || Exists("plugin-" + id)) { skipped++; continue; }
            manager.Install(package);
            store.Write("plugin-" + id, data);
            imported.Add(id);
            if (!package.Info.Enabled) disabled++;
        }
        foreach (var item in accounts.GetProperty("unbound").EnumerateArray())
        {
            var id = Text(item, "id");
            Require(PluginManager.ValidId(id) && seen.Add(id));
            // No executable at import time. Never expose this data to a later
            // install that happens to use the same name.
            if (Save("unbound-" + id, Data(item, id))) skipped++;
        }
        int total = imported.Count + (importedDav ? 1 : 0) + (importedDrive ? 1 : 0);
        return new(total, skipped, disabled, importedDav, importedDrive, imported.ToArray());
    }
}
