using System.Globalization;
using System.Text;
using System.Text.Encodings.Web;
using System.Text.Json;

namespace BeepBar.App;

/// <summary>
/// What <c>beepbar-cli.exe</c> answers by itself (#985): <c>help</c> and <c>capabilities</c>, which must work with
/// agents off, when BeepBar is not started and no engine can be asked. Every text and list comes from
/// <c>cli-help.json</c>, written from the engine's table (<c>CLIHelp.swift</c>); a Swift test fails when it is out of date.
/// </summary>
internal static class CliHelp
{
    /// <summary>Null for a command BeepBar has to answer.</summary>
    /// <param name="agentAccess">Read only for <c>capabilities</c>.</param>
    public static CliAnswer? Answer(IReadOnlyList<string> arguments, string version, Func<bool> agentAccess, CultureInfo? culture = null)
    {
        if (!arguments.All(CliClient.IsText)) return null; // refused by CliClient
        string[] words = [.. arguments.Where(argument => argument != "--json")];
        bool asksCapabilities = words is ["capabilities", ..];
        // A command for BeepBar pays for none of what follows.
        if (words.Length > 0 && !asksCapabilities && !IsFirstWord(words[0]) && !words.Any(IsFlag)) return null;

        using var stream = typeof(CliHelp).Assembly.GetManifestResourceStream("BeepBar.Cli.Help.json")!;
        using var resource = JsonDocument.Parse(stream);
        string language = (culture ?? CultureInfo.CurrentUICulture).TwoLetterISOLanguageName == "it" ? "it" : "en";
        var texts = resource.RootElement.GetProperty(language);
        var topics = texts.GetProperty("topics");

        if (Topic(words, topics, resource.RootElement.GetProperty("textOptions")) is { } topic)
            return topics.TryGetProperty(topic, out var document)
                ? new(0, Compact(document.WriteTo))
                : new(2, Compact(texts.GetProperty("unknownTopic").WriteTo));
        if (!asksCapabilities) return null;
        if (words.Length > 1)
            return CliWire.Failure(2, "invalid_arguments", "Argomento inatteso. Uso: capabilities.", "Unexpected argument. Usage: capabilities.", culture);
        var capabilities = resource.RootElement.GetProperty("capabilities");
        return new(0, Compact(json =>
        {
            json.WriteStartObject();
            json.WriteBoolean("agentAccess", agentAccess());
            foreach (var field in capabilities.EnumerateObject()) field.WriteTo(json);
            json.WriteString("version", version);
            json.WriteEndObject();
        }));
    }

    /// <summary>The topic asked for, empty for the overview, null when this is no request for help. The rule and its
    /// reasons are in <c>CLIHelp.topic</c> (Swift); <c>cli-help-requests.json</c> holds both to it.</summary>
    private static string? Topic(string[] words, JsonElement topics, JsonElement textOptions)
    {
        if (words.Length == 0) return "";
        if (IsFirstWord(words[0])) return string.Join(' ', words.Skip(1).Where(word => !IsFlag(word)));
        bool asks = false;
        for (int i = 1; i < words.Length && !asks; i++)
        {
            string before = words[i - 1];
            asks = words[i] == "--help" || (words[i] == "-h" && !textOptions.EnumerateArray().Any(option => option.ValueEquals(before)));
        }
        if (!asks) return null;
        string command = string.Join(' ', words.Take(2));
        return topics.TryGetProperty(command, out _) ? command : words[0];
    }

    private static bool IsFlag(string word) => word is "--help" or "-h";
    private static bool IsFirstWord(string word) => word == "help" || IsFlag(word);

    /// <summary>On one line, with the texts as they are written: the output is UTF-8, never HTML.</summary>
    private static string Compact(Action<Utf8JsonWriter> write)
    {
        var bytes = new MemoryStream();
        using (var json = new Utf8JsonWriter(bytes, new JsonWriterOptions { Encoder = JavaScriptEncoder.UnsafeRelaxedJsonEscaping })) write(json);
        return Encoding.UTF8.GetString(bytes.ToArray());
    }
}
