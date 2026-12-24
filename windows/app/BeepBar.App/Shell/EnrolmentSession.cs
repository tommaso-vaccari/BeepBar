using System.Globalization;
using System.Text;
using BeepBar.Core.Interop;

namespace BeepBar.App;

/// <summary>The question about an enrolment, in the words it is shown with.</summary>
internal sealed record EnrolmentDialog(string Id, string Title, Values<string> Lines, string Confirm, bool KeyRequired)
{
    public bool CanConfirm(string? key) => !KeyRequired || !string.IsNullOrEmpty(key);
}

/// <summary>
/// The enrolment that an agent asked for from the terminal, as the Mac's AgentEnrolmentDialog: when the question is on screen
/// and which answer goes to the engine, once. It lives as long as BeepBar, not as its window. The key passes through and is
/// not kept; nothing in it is logged. UI thread only.
/// </summary>
/// <param name="summon">Brings the window in front, opening it when there is none.</param>
/// <param name="time">For the one timer, which runs only for a second after the question opens or its window comes to the front.</param>
internal sealed class EnrolmentSession(Func<Engine?> engine, Func<string, string> text, Action summon, TimeProvider time, IUiDispatcher ui)
{
    private const int Longest = 200, MostTeachers = 5;
    /// <summary>A click, a double click or a Space that was meant for something else is over by then.</summary>
    private static readonly TimeSpan Pause = TimeSpan.FromSeconds(1);
    /// <summary>Answered here: the engine may still report it until it has heard.</summary>
    private string? _answered;
    private string? _seen;
    private ITimer? _pause;
    private bool _isReady;
    /// <summary>Another window has the focus. Not known, so false, until the window has had it once.</summary>
    private bool _isAway;

    public event Action? Changed;

    public EnrolmentDialog? Dialog { get; private set; }

    /// <summary>What the engine asks for now, null when that is nothing.</summary>
    public void Received(EnrolmentRequest? request)
    {
        if (request?.Id == _answered) request = null;
        if (request?.Id == Dialog?.Id) return;
        EndPause();
        Dialog = request is null ? null : Make(request);
        Changed?.Invoke();
        if (Dialog is not null) summon();
    }

    /// <summary>The user sees the question: from here on closing the window is an answer.</summary>
    public void Opened(string id)
    {
        if (Dialog?.Id != id) return;
        _seen = id;
        StartPause();
    }

    public void Activated(bool active)
    {
        _isAway = !active;
        if (Dialog is null || Dialog.Id != _seen) return;
        bool wasReady = _isReady;
        StartPause();
        if (wasReady) Changed?.Invoke();
    }

    public bool CanConfirm(string? key) => _isReady && Dialog?.CanConfirm(key) == true;

    private void StartPause()
    {
        EndPause();
        if (_isAway) return;
        ITimer? pause = null;
        pause = _pause = time.CreateTimer(_ => ui.TryEnqueue(() =>
        {
            if (pause is null || _pause != pause) return; // it started again, or the question is gone
            EndPause();
            _isReady = true;
            Changed?.Invoke();
        }), null, Pause, Timeout.InfiniteTimeSpan);
    }

    private void EndPause()
    {
        _pause?.Dispose();
        (_pause, _isReady) = (null, false);
    }

    public void WindowClosed()
    {
        Changed = null; // first: Windows does not always say that the view of a closed window is gone
        _isAway = false;
        if (Dialog is not { } open) return;
        if (_seen == open.Id) Answer(open.Id, confirmed: false);
        else summon(); // it was waiting behind another dialog
    }

    /// <summary>Only for the question on screen: another one was answered, replaced or withdrawn.</summary>
    public void Answer(string id, bool confirmed, string? key = null)
    {
        if (Dialog is not { } open || open.Id != id || (confirmed && !CanConfirm(key))) return;
        int status = engine()?.AnswerEnrolment(id, confirmed, confirmed && open.KeyRequired ? key : null) ?? Status.State;
        if (confirmed && status != Status.Ok) return; // the engine still has it, and says when it no longer does
        _answered = id;
        EndPause();
        Dialog = null;
        Changed?.Invoke();
    }

    /// <summary>The address when it is one for a browser. Windows would start a program for others.</summary>
    public static string? WebPage(string address) =>
        Uri.TryCreate(address, UriKind.Absolute, out var page) && (page.Scheme == Uri.UriSchemeHttps || page.Scheme == Uri.UriSchemeHttp) ? page.AbsoluteUri : null;

    private EnrolmentDialog Make(EnrolmentRequest request)
    {
        // The names are written by others on the site.
        List<string> lines = [text("EnrolAsker"), Format("EnrolSite", Plain(request.SiteName), Plain(request.SiteAddress))];
        if (request.Teachers.Count > 0) lines.Add(Format("EnrolTeachers", Plain(string.Join(", ", request.Teachers.Take(MostTeachers)))));
        if (request.OnSite) lines.Add(text("EnrolOnSite"));
        lines.Add(text("EnrolWarning"));
        return new(request.Id, Format("EnrolTitle", Plain(request.CourseName)), new(lines), text(request.OnSite ? "EnrolOpenPage" : "EnrolConfirm"), request.KeyRequired);
    }

    private string Format(string key, params object[] values) => string.Format(text(key), values);

    /// <summary>On one line, without characters that nobody sees, and not too long: a name must not pass for a line of the question.</summary>
    private static string Plain(string name)
    {
        var plain = new StringBuilder();
        foreach (var rune in name.EnumerateRunes())
        {
            if (Rune.IsWhiteSpace(rune) || Rune.GetUnicodeCategory(rune) is UnicodeCategory.Control or UnicodeCategory.Format)
            {
                if (plain.Length > 0 && plain[^1] != ' ') plain.Append(' ');
            }
            else if (plain.Length + rune.Utf16SequenceLength > Longest) break; // never half a character
            else plain.Append(rune.ToString());
        }
        return plain.ToString().TrimEnd();
    }
}
