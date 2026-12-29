using System.Diagnostics;
using System.Text.Json;
using BeepBar.Core.Interop;
using BeepBar.Core.Interop.Contract;

namespace BeepBar.App;

/// <summary>«Apri nel browser» and «Copia link» of a lesson, wherever it is listed. The engine can need some seconds to find the page on Webex. UI thread only.</summary>
/// <param name="engine">Null until the engine runs, and with a Core that has none.</param>
internal sealed class LessonLinks(Func<Engine?> engine, EngineText text, Action<string> open, Action<string> copy)
{
    /// <summary>Only the last click counts, as on the Mac.</summary>
    private (string Id, bool Copies, Action<string?> Done)? _wanted;
    /// <summary>The generation in which it was asked: a link published until then answers an earlier click.</summary>
    private ulong _asked;

    /// <param name="done">Gets null when the link is open or copied, otherwise what to say.</param>
    public void Ask(string id, bool copies, Action<string?> done)
    {
        // It takes seconds and shows nothing: a second click is impatience, and would start the search again.
        // Not when the engine has let the search go, as it does when a lecture starts: no link will come of it.
        bool isCut = Read() is { } now && now.Generation > _asked && now.Link?.LessonId != id;
        if (_wanted is { } wanted && wanted.Id == id && wanted.Copies == copies && !isCut) { _wanted = wanted with { Done = done }; return; }
        _wanted = null;
        _asked = Read()?.Generation ?? 0;
        int status = engine()?.FindLessonLink(id) ?? Status.State;
        if (status == Status.Ok) _wanted = (id, copies, done);
        else done(text[status switch
        {
            Status.Busy => "NewsBusy",
            Status.NotFound => "no_longer_available_in_the_archive_39e8b3",
            _ => "sign_in_with_polimi_to_play_this_lesson_abd59b",
        }]);
    }

    /// <summary>The page that asked is gone: the link is still wanted, but nobody is told.</summary>
    public void Quiet()
    {
        if (_wanted is { } wanted) _wanted = wanted with { Done = _ => { } };
    }

    /// <summary>The engine published something of this <see cref="EngineEventKind"/>.</summary>
    public void Published(int kind)
    {
        if (kind != EngineEventKind.Recordings || _wanted is not { } wanted || Read() is not { Link: { } link } model || model.Generation <= _asked || link.LessonId != wanted.Id || link is { Url: null, Problem: null }) return;
        _wanted = null;
        if (Uri.TryCreate(link.Url, UriKind.Absolute, out var address) && address.Scheme == Uri.UriSchemeHttps)
        {
            (wanted.Copies ? copy : open)(address.AbsoluteUri);
            wanted.Done(null);
        }
        else wanted.Done(link.Problem ?? text["operation_failed_try_again_d9a59d"]);
    }

    private PlaybackModel? Read()
    {
        try { return engine()?.Read<PlaybackModel>(0, out var model) == Status.Ok ? model : null; }
        catch (JsonException error) { Debug.WriteLine(error); return null; }
    }
}
