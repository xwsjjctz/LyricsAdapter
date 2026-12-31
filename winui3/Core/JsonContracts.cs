// SPDX-License-Identifier: GPL-3.0-only
using System.Text.Json;
using System.Text.Json.Serialization;
using System.Text.Json.Serialization.Metadata;

namespace LyricsAdapter.Core;

// Keep the on-disk property names and numeric enums of the original stores.
// The plugin protocol is camelCase and has a separate contract below.
[JsonSourceGenerationOptions(GenerationMode = JsonSourceGenerationMode.Metadata)]
[JsonSerializable(typeof(Store.State))]
[JsonSerializable(typeof(Store.RemoteRow[]))]
[JsonSerializable(typeof(Song))]
[JsonSerializable(typeof(WebDavAccount))]
[JsonSerializable(typeof(DriveAccount))]
[JsonSerializable(typeof(PluginInfo[]))]
[JsonSerializable(typeof(PluginManager.Data))]
internal sealed partial class StoreJson : JsonSerializerContext
{
    public static JsonTypeInfo<T> Contract<T>() => Default.GetTypeInfo(typeof(T)) as JsonTypeInfo<T>
        ?? throw new NotSupportedException($"No storage contract for {typeof(T).Name}");
}

internal sealed record PluginRequest(string Op, object[]? Args = null, JsonElement? Manifest = null,
    string? Entry = null, string? Cache = null, string? Digest = null,
    Dictionary<string, string>? Secrets = null, Dictionary<string, string>? Settings = null);

internal sealed record TranslationLine(string Id, string Text, int StartMs, int EndMs);
internal sealed record TranslationDocument(string Id, string TrackId, string Revision, TranslationLine[] Lines);
internal sealed record TranslationRequest(TranslationDocument Document, string TargetLanguage);

// Args contains primitives, configuration fields and the translation request.
// Register their run-time types explicitly so the linker can see the whole wire format.
[JsonSourceGenerationOptions(JsonSerializerDefaults.Web, GenerationMode = JsonSourceGenerationMode.Metadata,
    DefaultIgnoreCondition = JsonIgnoreCondition.WhenWritingNull)]
[JsonSerializable(typeof(PluginRequest))]
[JsonSerializable(typeof(CatalogItem[]))]
[JsonSerializable(typeof(string[]))]
[JsonSerializable(typeof(Dictionary<string, string>), TypeInfoPropertyName = "StringMap")]
[JsonSerializable(typeof(Dictionary<string, object>))]
[JsonSerializable(typeof(TranslationRequest))]
[JsonSerializable(typeof(TranslationLine[]))]
[JsonSerializable(typeof(int))]
[JsonSerializable(typeof(double))]
[JsonSerializable(typeof(bool))]
[JsonSerializable(typeof(string))]
[JsonSerializable(typeof(JsonElement))]
internal sealed partial class PluginJson : JsonSerializerContext { }
