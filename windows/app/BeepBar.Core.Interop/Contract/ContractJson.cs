using System.Text.Json;
using System.Text.Json.Serialization;

namespace BeepBar.Core.Interop.Contract;

public static class ContractJson
{
    public const int SchemaVersion = 1;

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

    // Schema-compatible additions can arrive as unknown members at runtime.
    internal static readonly JsonSerializerOptions Runtime = new(Strict)
    {
        UnmappedMemberHandling = JsonUnmappedMemberHandling.Skip,
    };

    public static T Parse<T>(string json) where T : IVersioned => Parse<T>(json, Strict);

    /// <summary>The same rules as <see cref="Runtime"/>, read directly. The serializer compiles thousands of small
    /// methods the first time it meets each model and enum, 4 to 40 ms on the UI thread for each page.</summary>
    internal static T ParseReadModel<T>(string json) where T : IReadModel
    {
        try
        {
            using var document = JsonDocument.Parse(json, new JsonDocumentOptions { AllowDuplicateProperties = false });
            return Checked((T)T.Read(document.RootElement));
        }
        catch (Exception error) when (error is InvalidOperationException or KeyNotFoundException or FormatException)
        {
            throw new JsonException("the document does not match the model", error);
        }
    }

    private static T Parse<T>(string json, JsonSerializerOptions options) where T : IVersioned
    {
        return Checked(JsonSerializer.Deserialize<T>(json, options) ?? throw new JsonException("null document"));
    }

    private static T Checked<T>(T doc) where T : IVersioned
    {
        if (doc.SchemaVersion != SchemaVersion) throw new JsonException($"unsupported schemaVersion {doc.SchemaVersion}");
        return doc;
    }
}

public interface IVersioned { int SchemaVersion { get; } }

public interface IReadModel : IVersioned
{
    static abstract int ModelId { get; }
    internal static abstract IReadModel Read(JsonElement json);
}

/// <summary>The readers of the plain types; the generator writes those of the models and of the enums.</summary>
internal static partial class ReadModelReader
{
    private static string Text(JsonElement json) => json.GetString() ?? throw new JsonException("a text is missing");
    private static bool Flag(JsonElement json) => json.GetBoolean();
    private static int Int(JsonElement json) => json.GetInt32();
    private static long Long(JsonElement json) => json.GetInt64();
    private static ulong Unsigned(JsonElement json) => json.GetUInt64();
    private static double Number(JsonElement json) => json.GetDouble();
    private static DateTimeOffset Date(JsonElement json) => UtcDateTimeOffsetConverter.Parse(Text(json));

    private static T[] Items<T>(JsonElement json, Func<JsonElement, T> read)
    {
        var items = new T[json.GetArrayLength()];
        int next = 0;
        foreach (var item in json.EnumerateArray()) items[next++] = read(item);
        return items;
    }
}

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
        return Parse(r.TokenType == JsonTokenType.String ? r.GetString() : null);
    }

    internal static DateTimeOffset Parse(string? s)
    {
        if (s is null || !DateTimeOffset.TryParseExact(s, Formats, System.Globalization.CultureInfo.InvariantCulture,
                System.Globalization.DateTimeStyles.AssumeUniversal | System.Globalization.DateTimeStyles.AdjustToUniversal, out var d))
            throw new JsonException("date must be ISO-8601 UTC with Z");
        return d;
    }

    public override void Write(Utf8JsonWriter w, DateTimeOffset value, JsonSerializerOptions o) =>
        w.WriteStringValue(value.UtcDateTime.ToString(Formats[1], System.Globalization.CultureInfo.InvariantCulture));
}
