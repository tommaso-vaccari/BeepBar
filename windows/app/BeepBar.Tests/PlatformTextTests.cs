using System.Globalization;
using System.Xml.Linq;
using BeepBar.App;
using BeepBar.Core.Interop;

namespace BeepBar.Tests;

/// <summary>A student of another university reads «Moodle» where Politecnico reads «WeBeep» (#825).</summary>
public class PlatformTextTests
{
    private static Dictionary<string, string> Texts(string language) => XDocument.Load(Path.Combine(AppContext.BaseDirectory, $"Resources.{language}.resw")).Root!.Elements("data")
        .ToDictionary(data => (string)data.Attribute("name")!, data => data.Element("value")!.Value);

    /// <summary>The Mac has these twice: for WeBeep, and with the name of the platform. Ours must read as its own.</summary>
    [Theory]
    [InlineData("as_on_webeep_c228d7", "as_on_37cc1d", "Moodle")]
    [InlineData("as_on_webeep_da76ef", "as_on_a1cfff", "Moodle")]
    [InlineData("follows_webeep_again_54f569", "follows_again_470db8", "{0}", "Moodle")]
    [InlineData("new_files_from_webeep_land_in_the_right_folder_o_5ecf63", "new_files_from_land_in_the_right_folder_on_their_e3913f", "Moodle")]
    [InlineData("open_on_webeep_e1842d", "open_on_4c0d6f", "Moodle")]
    [InlineData("sign_in_to_webeep_to_see_your_courses_02c456", "sign_in_to_to_see_your_courses_448ee7", "Moodle")]
    [InlineData("updated_on_webeep_c5704a", "updated_on_cbc806", "Moodle")]
    [InlineData("webeep_isn_t_answering_for_e63abe", "isn_t_answering_for_322a72", "Moodle", "{0}")]
    [InlineData("webeep_sign_in_expired_c25ad5", "sign_in_expired_5a7cb9", "Moodle")]
    [InlineData("webeep_splits_files_into_the_sections_of_the_cou_a83587", "splits_files_into_the_sections_of_the_course_pag_f0ed89", "Moodle")]
    public void Another_university_reads_what_the_Mac_says(string webeep, string named, params string[] values)
    {
        foreach (string language in new[] { "it", "en" })
        {
            var texts = Texts(language);
            Assert.Equal(string.Format(CultureInfo.InvariantCulture, texts[named], values), EngineText.Named(webeep, texts[webeep], EngineText.Platform("unito")));
            Assert.Equal(texts[webeep], EngineText.Named(webeep, texts[webeep], EngineText.Platform("polimi")));
        }
    }

    /// <summary>A name that a page puts in by itself does not go through <see cref="EngineText.Named"/>.</summary>
    [Theory]
    [InlineData("unito", "Accedi a Moodle")]
    [InlineData("polimi", "Accedi a WeBeep")]
    public void A_refused_page_asks_for_the_account_of_the_chosen_university(string site, string problem)
    {
        var (texts, platform) = (Texts("it"), EngineText.Platform(site));
        var builder = new OrganizeBuilder(new EngineText(key => EngineText.Named(key, texts[key], platform), CultureInfo.GetCultureInfo("it-IT"), TimeProvider.System));
        Assert.Equal(problem, builder.RefusedModules("Analisi 2", Status.NotSignedIn, recovering: false).Problem);
    }

    [Fact]
    public void Politecnico_keeps_its_name_in_the_list_of_the_universities()
        => Assert.Contains("WeBeep", EngineText.Named("webeep_plus_recorded_lectures_e304f9", Texts("it")["webeep_plus_recorded_lectures_e304f9"], EngineText.Platform("unito")));

    [Fact]
    public void Before_a_university_is_chosen_it_is_Politecnico() => Assert.Equal("WeBeep", EngineText.Platform(null));
}
