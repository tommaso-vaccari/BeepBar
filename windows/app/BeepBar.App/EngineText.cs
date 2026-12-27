using System.Globalization;

namespace BeepBar.App;

/// <summary>The texts for engine values that several screens show, in the language that <paramref name="text"/> speaks now.</summary>
/// <param name="text">Looks a key up in Strings/*/Resources.resw.</param>
/// <param name="culture">The user's region: how a clock and a number are written. The names of days and months follow the texts.</param>
internal sealed class EngineText(Func<string, string> text, CultureInfo culture, TimeProvider time)
{
    private CultureInfo Language => CultureInfo.GetCultureInfo(text("LanguageTag")); // Windows keeps the ones it made

    public string this[string key] => text(key);

    internal const string WeBeep = "WeBeep";

    /// <summary>`MoodleSite.platformName` of the Core: only Politecnico calls its Moodle by a name of its own.</summary>
    public static string Platform(string? site) => site is null or "polimi" ? WeBeep : "Moodle";

    /// <summary>The texts name WeBeep, as the Mac's do for Politecnico. Another university reads the name of its platform, but for the text about Politecnico itself.</summary>
    public static string Named(string key, string value, string platform) => key == "webeep_plus_recorded_lectures_e304f9" ? value : value.Replace(WeBeep, platform, StringComparison.Ordinal);
    public DateTimeOffset Now => time.GetUtcNow();

    public DateTimeOffset Local(DateTimeOffset moment) => TimeZoneInfo.ConvertTime(moment, time.LocalTimeZone);
    public bool IsToday(DateTimeOffset moment) => DaysAgo(moment) == 0;
    private int DaysAgo(DateTimeOffset moment) => (time.GetLocalNow().Date - Local(moment).Date).Days;
    /// <summary>For a moment less than a day away, whatever side of midnight it is on.</summary>
    public string Clock(DateTimeOffset moment) => Local(moment).ToString("t", culture);

    /// <summary>The time of today, «ieri 18:20» or «28 nov 18:20».</summary>
    public string Time(DateTimeOffset moment) => IsToday(moment) ? Clock(moment) : When(moment);

    /// <summary>«oggi 10:42», «ieri 18:20» or «28 nov 18:20».</summary>
    public string When(DateTimeOffset moment) => Dated(moment, "today_ab4f8c", "yesterday_e82af5");

    /// <summary>«oggi 10:42», «ieri 18:20» or «sab 28 nov».</summary>
    public string Recent(DateTimeOffset moment) => DaysAgo(moment) is 0 or 1 ? When(moment) : Weekday(moment);

    /// <summary>«oggi 9:58», «ieri 18:20» or «6 ott».</summary>
    public string File(DateTimeOffset moment) => DaysAgo(moment) is 0 or 1 ? When(moment) : ShortDay(Local(moment).DateTime);
    public string ShortDay(DateTime day) => day.ToString("d MMM", Language);
    public string ShortDay(DateOnly day) => day.ToString("d MMM", Language);
    public string Month(DateOnly day) => day.ToString("MMM", Language);
    /// <summary>«MAR».</summary>
    public string WeekdayName(DateOnly day) => day.ToString("ddd", Language).ToUpper(Language);

    /// <summary>«4,0 MB», «420 KB»: always one decimal from a megabyte up, in thousands as on the Mac.</summary>
    public string Size(long bytes)
    {
        if (bytes < 1000) return $"{bytes} byte";
        double value = bytes / 1000.0;
        int unit = 0;
        while (value >= (unit == 0 ? 999.5 : 999.95) && unit < 3) (value, unit) = (value / 1000, unit + 1);
        return $"{value.ToString(unit == 0 ? "0" : "0.0", Language)} {(unit switch { 0 => "KB", 1 => "MB", 2 => "GB", _ => "TB" })}";
    }

    /// <summary>«36 min rimasti» of a lesson watched up to <paramref name="fraction"/>.</summary>
    public string Left(long minutes, double fraction) => Format("left_8e5ef6", PanelModelBuilder.Duration((long)Math.Round(minutes * (1 - Math.Clamp(fraction, 0, 1)), MidpointRounding.AwayFromZero)));

    /// <summary>«oggi alle 10:42», «ieri alle 18:20» or «28 nov 18:20».</summary>
    public string At(DateTimeOffset moment) => Dated(moment, "today_at_fb64e5", "yesterday_at_59d352");

    private string Dated(DateTimeOffset moment, string today, string yesterday) => DaysAgo(moment) switch
    {
        0 => Format(today, Clock(moment)),
        1 => Format(yesterday, Clock(moment)),
        _ => $"{Local(moment).ToString("d MMM", Language)} {Clock(moment)}",
    };

    /// <summary>«Oggi», «Ieri» or «28 nov 2026».</summary>
    /// <param name="inside">In the middle of a line: «ieri».</param>
    public string Day(DateTimeOffset moment, bool inside = false)
    {
        string day = DaysAgo(moment) switch { 0 => text("today_4ca2ca"), 1 => text("yesterday_0f9563"), _ => Local(moment).ToString("d MMM yyyy", Language) };
        return inside && DaysAgo(moment) is (0 or 1) ? day.ToLower(Language) : day;
    }

    /// <summary>«mar 1 dic».</summary>
    public string Weekday(DateTimeOffset moment) => Weekday(DateOnly.FromDateTime(Local(moment).DateTime));
    public string Weekday(DateOnly day) => day.ToString("ddd d MMM", Language);

    /// <summary>«mercoledì 2 dicembre».</summary>
    public string Today() => time.GetLocalNow().ToString(Language.TwoLetterISOLanguageName == "it" ? "dddd d MMMM" : "dddd, MMMM d", Language);

    public string Files(long count) => Plural("new_file_4e303d_one", "new_file_4e303d_other", count);
    public string Plural(string one, string other, long count) => Format(count == 1 ? one : other, count);
    public string Format(string key, params object?[] values) => string.Format(culture, text(key), values);
    public static string Join(params string?[] parts) => string.Join(" · ", parts.Where(part => !string.IsNullOrEmpty(part)));
}
