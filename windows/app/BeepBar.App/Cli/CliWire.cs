using System.Buffers.Binary;
using System.Globalization;
using System.Security.Cryptography;
using System.Text;
using System.Text.Json;

namespace BeepBar.App;

/// <summary>
/// What <c>beepbar-cli.exe</c> and the running BeepBar say to each other (#595), compiled into both: one request and
/// one answer per connection, each a 32-bit little-endian length followed by that many bytes of UTF-8 JSON. The
/// request is the array of arguments; the answer is <c>{"exitCode":n,"json":{…}}</c>.
/// </summary>
internal static class CliWire
{
    public const int MaxRequest = 512 * 1024;
    public const int MaxResponse = 4 * 1024 * 1024;
    /// <summary>Connections the app serves at once; a client above them waits.</summary>
    public const int MaxClients = 16;

    /// <summary>One pipe per data folder, as <see cref="DataFolderLock.Name"/> has one mutex.</summary>
    public static string PipeName(string dataFolder) => "BeepBar.Cli." + Convert.ToHexString(SHA256.HashData(
        Encoding.UTF8.GetBytes(Path.TrimEndingDirectorySeparator(Path.GetFullPath(dataFolder)).ToUpperInvariant())));

    /// <summary>One write, so a frame is never split by another writer.</summary>
    public static async Task WriteAsync(Stream stream, ReadOnlyMemory<byte> payload, CancellationToken cancel)
    {
        var frame = new byte[4 + payload.Length];
        BinaryPrimitives.WriteInt32LittleEndian(frame, payload.Length);
        payload.CopyTo(frame.AsMemory(4));
        await stream.WriteAsync(frame, cancel).ConfigureAwait(false);
        await stream.FlushAsync(cancel).ConfigureAwait(false);
    }

    /// <summary>Null when the other side closes early or announces more than <paramref name="max"/> bytes.</summary>
    public static async Task<byte[]?> ReadAsync(Stream stream, int max, CancellationToken cancel)
    {
        var header = new byte[4];
        if (!await FillAsync(stream, header, cancel).ConfigureAwait(false)) return null;
        int length = BinaryPrimitives.ReadInt32LittleEndian(header);
        if (length < 0 || length > max) return null;
        var payload = new byte[length];
        return await FillAsync(stream, payload, cancel).ConfigureAwait(false) ? payload : null;
    }

    private static async Task<bool> FillAsync(Stream stream, Memory<byte> buffer, CancellationToken cancel) =>
        await stream.ReadAtLeastAsync(buffer, buffer.Length, throwOnEndOfStream: false, cancel).ConfigureAwait(false) == buffer.Length;

    public static byte[] Request(IReadOnlyList<string> arguments)
    {
        var bytes = new MemoryStream();
        using (var json = new Utf8JsonWriter(bytes))
        {
            json.WriteStartArray();
            foreach (var argument in arguments) json.WriteStringValue(argument);
            json.WriteEndArray();
        }
        return bytes.ToArray();
    }

    /// <param name="document">The engine's JSON document, copied as it is.</param>
    public static byte[] Response(int exitCode, string document)
    {
        var bytes = new MemoryStream();
        using (var json = new Utf8JsonWriter(bytes))
        {
            json.WriteStartObject();
            json.WriteNumber("exitCode", exitCode);
            json.WritePropertyName("json");
            json.WriteRawValue(document);
            json.WriteEndObject();
        }
        return bytes.ToArray();
    }

    public static CliAnswer? ParseResponse(byte[] payload)
    {
        try
        {
            using var response = JsonDocument.Parse(payload);
            return new(response.RootElement.GetProperty("exitCode").GetInt32(), response.RootElement.GetProperty("json").GetRawText());
        }
        catch (Exception error) when (error is JsonException or KeyNotFoundException or InvalidOperationException or FormatException) { return null; }
    }

    /// <summary>A failure of the program itself, in the engine's envelope (<c>docs/windows-c-api.md</c>, "Agent CLI").</summary>
    public static CliAnswer Failure(int exitCode, string code, string italian, string english, CultureInfo? culture = null)
    {
        var bytes = new MemoryStream();
        using (var json = new Utf8JsonWriter(bytes))
        {
            json.WriteStartObject();
            json.WriteStartObject("error");
            json.WriteString("code", code);
            json.WriteString("message", (culture ?? CultureInfo.CurrentUICulture).TwoLetterISOLanguageName == "it" ? italian : english);
            json.WriteEndObject();
            json.WriteNumber("schemaVersion", 1);
            json.WriteEndObject();
        }
        return new(exitCode, Encoding.UTF8.GetString(bytes.ToArray()));
    }
}

/// <summary>What the program prints and the code it exits with.</summary>
internal readonly record struct CliAnswer(int ExitCode, string Json);
