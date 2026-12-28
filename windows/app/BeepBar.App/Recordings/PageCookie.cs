using System.Text.Json;
using System.Text.Json.Serialization;

namespace BeepBar.App;

/// <summary>A cookie as the engine reads and writes it. <see cref="Expires"/> is in seconds since 1970, null for a session cookie.</summary>
internal sealed record PageCookie(string Name, string Value, string Domain, string Path, bool Secure, bool HttpOnly,
    [property: JsonIgnore(Condition = JsonIgnoreCondition.WhenWritingNull)] double? Expires = null)
{
    public static readonly JsonSerializerOptions Json = new(JsonSerializerDefaults.Web);

    public static string Write(IEnumerable<PageCookie> cookies) => JsonSerializer.Serialize(cookies, Json);

    /// <summary>The name only: a record would print the value too.</summary>
    public override string ToString() => $"{nameof(PageCookie)} {Name}";
}
