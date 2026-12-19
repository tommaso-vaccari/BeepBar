using System.Text.Json;
using System.Text.Json.Serialization;

namespace BeepBar.Core.Interop.Contract;

// TODO(#461): these records are hand-written from the example documents in docs/windows-c-api.md ("Schemas").
// #461 creates docs/windows/contract/*.schema.json and the golden fixtures; generate the records from those
// schemas then, and fail CI when a Swift model changes without regeneration. Until then fields typed
// JsonElement? are shapes the document does not define yet.

public static class ContractJson
{
    public const int SchemaVersion = 1;

    // TODO(#477): this reader is strict, for fixtures and CI. Screens need a lenient runtime variant that ignores
    // unknown fields (a minor change adds fields; docs/windows-c-api.md, versioning rule).
    /// <summary>Strict: exact camelCase keys, no duplicate keys, no unknown member, no missing required member,
    /// exact-case enum names, JSON numbers only, ISO-8601 UTC dates with Z.</summary>
    public static readonly JsonSerializerOptions Strict = new()
    {
        PropertyNamingPolicy = JsonNamingPolicy.CamelCase,
        PropertyNameCaseInsensitive = false,
        NumberHandling = JsonNumberHandling.Strict,
        AllowDuplicateProperties = false,
        UnmappedMemberHandling = JsonUnmappedMemberHandling.Disallow,
        RespectNullableAnnotations = true,
        RespectRequiredConstructorParameters = true,
        Converters = { new StrictEnumConverterFactory(), new UtcDateTimeOffsetConverter() },
    };

    public static T Parse<T>(string json) where T : IVersioned
    {
        var doc = JsonSerializer.Deserialize<T>(json, Strict) ?? throw new JsonException("null document");
        if (doc.SchemaVersion != SchemaVersion) throw new JsonException($"unsupported schemaVersion {doc.SchemaVersion}");
        return doc;
    }
}

public interface IVersioned { int SchemaVersion { get; } }

/// <summary>Enum as its camelCase name, exact case: no integers, no comma lists, no other casing.</summary>
internal sealed class StrictEnumConverterFactory : JsonConverterFactory
{
    public override bool CanConvert(Type t) => t.IsEnum;

    public override JsonConverter CreateConverter(Type t, JsonSerializerOptions options) =>
        (JsonConverter)Activator.CreateInstance(typeof(StrictEnumConverter<>).MakeGenericType(t))!;

    private sealed class StrictEnumConverter<T> : JsonConverter<T> where T : struct, Enum
    {
        private static readonly Dictionary<string, T> ByName = Enum.GetValues<T>()
            .ToDictionary(v => JsonNamingPolicy.CamelCase.ConvertName(v.ToString()), StringComparer.Ordinal);
        private static readonly Dictionary<T, string> ByValue = ByName.ToDictionary(p => p.Value, p => p.Key);

        public override T Read(ref Utf8JsonReader r, Type t, JsonSerializerOptions o) =>
            r.TokenType == JsonTokenType.String && ByName.TryGetValue(r.GetString()!, out var v)
                ? v : throw new JsonException($"unknown {typeof(T).Name} value");

        public override void Write(Utf8JsonWriter w, T value, JsonSerializerOptions o) => w.WriteStringValue(ByValue[value]);
    }
}

/// <summary>Dates are ISO-8601 UTC strings ending in Z (encoding convention, docs/windows-c-api.md).</summary>
internal sealed class UtcDateTimeOffsetConverter : JsonConverter<DateTimeOffset>
{
    private static readonly string[] Formats = ["yyyy-MM-dd'T'HH:mm:ss'Z'", "yyyy-MM-dd'T'HH:mm:ss.FFFFFFF'Z'"];

    public override DateTimeOffset Read(ref Utf8JsonReader r, Type t, JsonSerializerOptions o)
    {
        var s = r.TokenType == JsonTokenType.String ? r.GetString() : null;
        if (s is null || !DateTimeOffset.TryParseExact(s, Formats, System.Globalization.CultureInfo.InvariantCulture,
                System.Globalization.DateTimeStyles.AssumeUniversal | System.Globalization.DateTimeStyles.AdjustToUniversal, out var d))
            throw new JsonException("date must be ISO-8601 UTC with Z");
        return d;   }

    public override void Write(Utf8JsonWriter w, DateTimeOffset value, JsonSerializerOptions o) =>
        w.WriteStringValue(value.UtcDateTime.ToString("yyyy-MM-dd'T'HH:mm:ss'Z'", System.Globalization.CultureInfo.InvariantCulture));
}
public enum Language { It, En }

public enum AccountState { Connected, NotConnected, Expired }

public enum SyncPhase { Idle, Running, Cancelling, Failed, Completed, Paused }

public sealed record AutoSync(bool Enabled, int IntervalMinutes);

/// <summary>SETTINGS (model 5), schemaVersion 1: engine settings only.</summary>
public sealed record SettingsModel(
    int SchemaVersion, ulong Generation, Language Language, AutoSync AutoSync, bool DataSaver,
    bool NotificationsEnabled, string MoodleSite, string RootPath, bool OnboardingCompleted) : IVersioned;

/// <summary>ACCOUNT (model 8), schemaVersion 1.</summary>
public sealed record AccountModel(int SchemaVersion, ulong Generation, AccountState State, string? DisplayName) : IVersioned;

public sealed record SyncProgress(int Done, int Total, long CurrentCourseId);

/// <summary>SYNC_STATUS (model 7), schemaVersion 1. Summary and failure shapes are not defined yet (#461).</summary>
public sealed record SyncStatusModel(
    int SchemaVersion, ulong Generation, SyncPhase Phase, SyncProgress? Progress, JsonElement? Summary,
    JsonElement? Failure, DateTimeOffset? NextAutomaticRun) : IVersioned;
