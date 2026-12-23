using System.Globalization;

namespace BeepBar.App;

/// <summary>The texts for engine values that several screens show, in one language.</summary>
/// <param name="text">Looks a key up in Strings/*/Resources.resw.</param>
/// <param name="culture">The user's region: how a clock and a number are written. The names of days and months follow the texts.</param>
internal sealed class EngineText(Func<string, string> text, CultureInfo culture, TimeProvider time)
{
    private readonly CultureInfo _language = CultureInfo.GetCultureInfo(text("LanguageTag"));

    public string this[string key] => text(key);

    /// <summary>The time of today, «ieri 18:20» or the date.</summary>
    public string Time(DateTimeOffset moment)
    {
        var local = TimeZoneInfo.ConvertTime(moment, time.LocalTimeZone);
        var today = time.GetLocalNow().Date;
        string clock = local.ToString("t", culture);
        return local.Date == today ? clock : local.Date == today.AddDays(-1) ? Format("yesterday_e82af5", clock) : $"{local.ToString("d MMM", _language)} {clock}";
    }

    /// <summary>«mercoledì 2 dicembre».</summary>
    public string Today() => time.GetLocalNow().ToString(_language.TwoLetterISOLanguageName == "it" ? "dddd d MMMM" : "dddd, MMMM d", _language);

    public string Files(long count) => Plural("new_file_4e303d_one", "new_file_4e303d_other", count);
    public string Plural(string one, string other, long count) => Format(count == 1 ? one : other, count);
    public string Format(string key, params object?[] values) => string.Format(culture, text(key), values);
    public static string Join(params string?[] parts) => string.Join(" · ", parts.Where(part => !string.IsNullOrEmpty(part)));
}
