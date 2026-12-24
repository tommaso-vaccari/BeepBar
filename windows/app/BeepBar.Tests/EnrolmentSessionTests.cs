using System.Xml.Linq;
using BeepBar.App;
using BeepBar.Core.Interop;
using Microsoft.Extensions.Time.Testing;

namespace BeepBar.Tests;

/// <summary>When the question about an enrolment is on screen, what it says and which answer goes to the engine.</summary>
public sealed class EnrolmentSessionTests : IDisposable
{
    private static readonly EnrolmentRequest Request = new("a", "WeBeep", "Politecnico di Milano", "Algebra", ["Ada Prova", "Leo Prova"], KeyRequired: false, OnSite: false);
    private readonly List<string> _sent = [];
    private readonly FakeTimeProvider _time = new();
    private readonly FakeDispatcher _ui = new();
    private readonly Engine _engine;
    private EnrolmentSession _session;
    private int _summoned, _changes, _status = Status.Ok;

    public EnrolmentSessionTests()
    {
        var native = new FixtureNative(new Dictionary<(int, long), string>()) { Folders = (name, arguments) => { _sent.Add($"{name}({string.Join(", ", arguments.Select(argument => argument ?? "null"))})"); return _status; } };
        _engine = Engine.Create(native, new FakeDispatcher(), new ParityClock(), "{}", out _)!;
        _session = Speaking("it");
    }

    private EnrolmentSession Speaking(string language)
    {
        var texts = XDocument.Load(Path.Combine(AppContext.BaseDirectory, $"Resources.{language}.resw")).Root!.Elements("data")
            .ToDictionary(data => (string)data.Attribute("name")!, data => data.Element("value")!.Value);
        var session = new EnrolmentSession(() => _engine, key => texts[key], () => _summoned++, _time, _ui);
        session.Changed += () => _changes++;
        return session;
    }

    /// <summary>The question is on screen, and long enough for a press to be meant for it.</summary>
    private void Open(string id)
    {
        _session.Opened(id);
        Wait(1000);
    }

    private void Wait(int milliseconds)
    {
        _time.Advance(TimeSpan.FromMilliseconds(milliseconds));
        _ui.Pump();
    }

    public void Dispose() => _engine.Dispose();

    [Fact]
    public void It_names_the_course_the_site_the_teachers_and_who_asks()
    {
        _session.Received(Request);
        var dialog = _session.Dialog!;
        Assert.Equal("Iscriverti a “Algebra”?", dialog.Title);
        Assert.Equal(["Lo ha chiesto un agente dal terminale.", "Sito: WeBeep (Politecnico di Milano)", "Docenti: Ada Prova, Leo Prova",
            "Il tuo nome comparirà tra i partecipanti del corso. BeepBar non può annullare l’iscrizione."], dialog.Lines);
        Assert.Equal("Iscrivimi", dialog.Confirm);
        Assert.Equal((1, 1), (_summoned, _changes));
    }

    [Fact]
    public void On_the_site_it_says_that_a_page_opens()
    {
        _session = Speaking("en");
        _session.Received(Request with { OnSite = true, Teachers = [] });
        var dialog = _session.Dialog!;
        Assert.Equal("Enrol in “Algebra”?", dialog.Title);
        Assert.Equal(["An agent asked for this from the terminal.", "Site: WeBeep (Politecnico di Milano)",
            "BeepBar will open the enrolment page in your browser: you finish enrolling on the site.",
            "Your name will appear among the course participants. BeepBar cannot undo the enrolment."], dialog.Lines);
        Assert.Equal("Open the page", dialog.Confirm);
    }

    [Fact]
    public void Names_written_by_others_are_bounded_and_never_a_format()
    {
        _session.Received(Request with { CourseName = "{0}{1}" + new string('x', 193) + "😀y", Teachers = ["1", "2", "3", "4", "5", "6"] });
        Assert.Equal("Iscriverti a “{0}{1}" + new string('x', 193) + "”?", _session.Dialog!.Title); // the face would be cut in half
        Assert.Equal("Docenti: 1, 2, 3, 4, 5", _session.Dialog.Lines[2]);
        _session.Received(Request with { Id = "b", Teachers = [new string('t', 150), new string('u', 150)] });
        Assert.Equal("Docenti: ".Length + 200, _session.Dialog.Lines[2].Length);
    }

    [Fact]
    public void Names_written_by_others_stay_on_their_own_line()
    {
        // Line breaks, a separator, a change of direction and an invisible tag beyond U+FFFF.
        _session.Received(Request with
        {
            CourseName = " Algebra”?\r\n\nSito:\u2028\u2029 \u202Ealtro\t\U000E0041 x ", SiteName = "We\u200BBeep\u0007", SiteArea = "a\n\nb", Teachers = ["Ada\nProva", "Leo\u2066 \u2069Prova"],
        });
        var dialog = _session.Dialog!;
        Assert.Equal("Iscriverti a “Algebra”? Sito: altro x”?", dialog.Title);
        Assert.Equal("Sito: We Beep (a b)", dialog.Lines[1]);
        Assert.Equal("Docenti: Ada Prova, Leo Prova", dialog.Lines[2]);
        _session.Received(Request with { Id = "b", CourseName = new string('\n', 300) + new string('x', 199) + "😀" });
        Assert.Equal("Iscriverti a “" + new string('x', 199) + "”?", _session.Dialog!.Title); // cleaned first, then cut
    }

    [Theory]
    [InlineData(true)]
    [InlineData(false)]
    public void An_answer_goes_out_once_and_is_not_asked_for_again(bool confirmed)
    {
        _session.Received(Request);
        Open("a");
        _session.Answer("a", confirmed);
        Assert.Null(_session.Dialog);
        _session.Received(null); // what the engine says after any answer
        Open("a");
        _session.Answer("a", !confirmed);
        _session.Received(Request); // the engine has not heard yet
        Assert.Null(_session.Dialog);
        _session.WindowClosed();
        Assert.Equal([$"EnrolmentAnswer(a, {confirmed}, null)"], _sent);
        Assert.Equal((1, 3), (_summoned, _changes)); // it came, it could be answered, it went

        _session.Received(Request with { Id = "b" });
        Assert.Equal("b", _session.Dialog!.Id);
    }

    [Fact]
    public void A_yes_counts_only_when_the_question_has_been_there_for_a_second()
    {
        _session.Received(Request);
        Wait(5000); // behind another dialog
        Assert.False(_session.CanConfirm(null));
        _session.Opened("a");
        Wait(999);
        Assert.False(_session.CanConfirm(null));
        _session.Answer("a", confirmed: true); // the second half of a double click
        Assert.Empty(_sent);
        Assert.Equal("a", _session.Dialog?.Id);
        int before = _changes;
        Wait(1);
        Assert.True(_session.CanConfirm(null));
        Assert.Equal(before + 1, _changes); // the button hears of it
        Wait(60_000);
        Assert.Equal(before + 1, _changes); // and then nothing runs
        _session.Answer("a", confirmed: true);
        Assert.Single(_sent);
        Assert.False(_session.CanConfirm(null));
    }

    [Fact]
    public void The_second_starts_again_with_the_window_and_with_another_request()
    {
        _session.Activated(true); // no question: nothing starts
        _session.Received(Request);
        Open("a");
        int before = _changes;
        _session.Activated(false); // the user is back in the terminal
        Assert.False(_session.CanConfirm(null));
        Assert.Equal(before + 1, _changes);
        Wait(5000);
        Assert.False(_session.CanConfirm(null));
        _session.Activated(true);
        Wait(600);
        _session.Activated(true);
        Wait(600);
        Assert.False(_session.CanConfirm(null));
        Wait(400);
        Assert.True(_session.CanConfirm(null));

        _session.Received(Request with { Id = "b" });
        Assert.False(_session.CanConfirm(null));
        _session.Opened("a"); // the animation of the one before
        Wait(1000);
        Assert.False(_session.CanConfirm(null));
        Open("b");
        Assert.True(_session.CanConfirm(null));
    }

    [Fact]
    public void A_second_that_ended_too_late_opens_nothing()
    {
        _session.Received(Request);
        _session.Opened("a");
        _time.Advance(TimeSpan.FromSeconds(1)); // on its way to the UI
        _session.Activated(true);
        _ui.Pump();
        Assert.False(_session.CanConfirm(null));
        _time.Advance(TimeSpan.FromSeconds(1));
        _session.Received(null);
        _session.Received(Request with { Id = "b" });
        _ui.Pump();
        Assert.False(_session.CanConfirm(null));
    }

    [Fact]
    public void A_no_waits_for_nothing()
    {
        _session.Received(Request);
        _session.Answer("a", confirmed: false);
        Assert.Single(_sent);
    }

    [Fact]
    public void A_key_is_needed_when_the_course_has_one()
    {
        _session.Received(Request with { KeyRequired = true });
        Assert.True(_session.Dialog!.KeyRequired);
        _session.Opened("a");
        Assert.False(_session.CanConfirm("x"));
        Wait(1000);
        Assert.False(_session.CanConfirm(""));
        Assert.True(_session.CanConfirm("x"));
        Open("a");
        _session.Answer("a", confirmed: true, "");
        Assert.Empty(_sent);
        Assert.NotNull(_session.Dialog);
        Open("a");
        _session.Answer("a", confirmed: true, " chiàve ");
        Assert.Equal(["EnrolmentAnswer(a, True,  chiàve )"], _sent);
    }

    [Fact]
    public void A_yes_that_the_engine_does_not_take_leaves_the_question()
    {
        _status = Status.InvalidArgument;
        _session.Received(Request);
        Open("a");
        _session.Answer("a", confirmed: true);
        Assert.Equal("a", _session.Dialog?.Id);
        Assert.Single(_sent); // nothing is tried again by itself
        _status = Status.Ok;
        Open("a");
        _session.Answer("a", confirmed: true);
        Assert.Null(_session.Dialog);
        Assert.Equal(2, _sent.Count);

        _status = Status.State;
        _session.Received(Request with { Id = "b" });
        Open("b");
        _session.Answer("b", confirmed: true);
        _session.Received(null); // the engine no longer has it
        Assert.Null(_session.Dialog);
        _session.Received(Request with { Id = "c" });
        _session.Answer("c", confirmed: false); // a no needs nobody's leave
        Assert.Null(_session.Dialog);
    }

    [Fact]
    public void A_key_is_sent_only_with_a_yes_and_only_when_asked_for()
    {
        _session.Received(Request with { KeyRequired = true });
        _session.Answer("a", confirmed: false, "secret");
        _session.Received(Request with { Id = "b" });
        Open("b");
        _session.Answer("b", confirmed: true, "secret");
        Assert.Equal(["EnrolmentAnswer(a, False, null)", "EnrolmentAnswer(b, True, null)"], _sent);
    }

    [Fact]
    public void A_request_that_is_withdrawn_or_replaced_goes_without_an_answer()
    {
        _session.Received(Request);
        _session.Received(Request); // said again: nothing moves
        Assert.Equal((1, 1), (_summoned, _changes));
        _session.Received(Request with { Id = "b", CourseName = "Fisica" });
        Assert.Equal("Iscriverti a “Fisica”?", _session.Dialog!.Title);
        Open("a");
        _session.Answer("a", confirmed: true); // the click was on the one before
        Assert.Equal("b", _session.Dialog!.Id);
        _session.Received(null);
        Assert.Null(_session.Dialog);
        Open("b");
        _session.Answer("b", confirmed: true);
        Assert.Empty(_sent);
        Assert.Equal((2, 3), (_summoned, _changes));
    }

    [Fact]
    public void Closing_the_window_refuses_what_the_user_has_seen_and_nothing_else()
    {
        _session.WindowClosed();
        _session.Received(Request);
        _session.WindowClosed(); // it was waiting behind another dialog: asked again in a new window
        Assert.Empty(_sent);
        Assert.Equal(("a", 2), (_session.Dialog!.Id, _summoned));
        _session.Opened("a");
        _session.WindowClosed();
        Assert.Null(_session.Dialog);
        Assert.Equal(["EnrolmentAnswer(a, False, null)"], _sent);

        _session.Received(Request with { Id = "b" });
        _session.WindowClosed(); // having seen the other one is not having seen this one
        Assert.Equal("b", _session.Dialog!.Id);
    }

    [Theory]
    [InlineData(true)]
    [InlineData(false)]
    public void The_view_of_a_closed_window_hears_nothing_more(bool seen)
    {
        _session.Received(Request);
        if (seen) _session.Opened("a");
        _session.WindowClosed();
        Assert.Equal(1, _changes);
        _session.Received(Request with { Id = "b" });
        _session.Received(null);
        Assert.Equal(1, _changes);
    }

    [Theory]
    [InlineData("https://webeep.polimi.it/enrol/index.php?id=7", true)]
    [InlineData("http://moodle.test/", true)]
    [InlineData("file:///C:/Windows/System32/calc.exe", false)]
    [InlineData(@"C:\Windows\System32\calc.exe", false)]
    [InlineData(@"\\host\share\a.exe", false)]
    [InlineData("ms-settings:", false)]
    [InlineData("calc.exe", false)]
    [InlineData("", false)]
    public void Only_a_web_page_is_opened(string address, bool opens) => Assert.Equal(opens ? address : null, EnrolmentSession.WebPage(address));
}
