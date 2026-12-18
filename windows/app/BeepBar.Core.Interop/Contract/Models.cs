using System.Text.Json;
using System.Text.Json.Serialization;

namespace BeepBar.Core.Interop.Contract;

// TODO(#461): these records are hand-written from the example documents in docs/windows-c-api.md ("Schemas").
// #461 creates docs/windows/contract/*.schema.json and the golden fixtures; generate the records from those
// schemas then, and fail CI when a Swift model changes without regeneration. Until then fields typed
// JsonElement? are shapes the document does not define yet.

public static class ContractJson
{
    /// <summary>Strict: an unknown member, a missing required member or an unknown enum string is an error.</summary>
    public static readonly JsonSerializerOptions Strict = new(JsonSerializerDefaults.Web)
    {
        UnmappedMemberHandling = JsonUnmappedMemberHandling.Disallow,
        RespectNullableAnnotations = true,
        RespectRequiredConstructorParameters = true,
        Converters = { new JsonStringEnumConverter(JsonNamingPolicy.CamelCase, allowIntegerValues: false) },
    };

    public static T Parse<T>(string json) =>
        JsonSerializer.Deserialize<T>(json, Strict) ?? throw new JsonException("null document");
}

public enum Language { It, En }

public enum AccountState { Connected, NotConnected, Expired }

public enum SyncPhase { Idle, Running, Cancelling, Failed, Completed, Paused }

public sealed record AutoSync(bool Enabled, int IntervalMinutes);

/// <summary>SETTINGS (model 5), schemaVersion 1: engine settings only.</summary>
public sealed record SettingsModel(
    int SchemaVersion, ulong Generation, Language Language, AutoSync AutoSync, bool DataSaver,
    bool NotificationsEnabled, string MoodleSite, string RootPath, bool OnboardingCompleted);

/// <summary>ACCOUNT (model 8), schemaVersion 1.</summary>
public sealed record AccountModel(int SchemaVersion, ulong Generation, AccountState State, string? DisplayName);

public sealed record SyncProgress(int Done, int Total, long CurrentCourseId);

/// <summary>SYNC_STATUS (model 7), schemaVersion 1. Summary and failure shapes are not defined yet (#461).</summary>
public sealed record SyncStatusModel(
    int SchemaVersion, ulong Generation, SyncPhase Phase, SyncProgress? Progress, JsonElement? Summary,
    JsonElement? Failure, DateTimeOffset? NextAutomaticRun);
