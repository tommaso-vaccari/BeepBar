using BeepBar.Core.Interop.Contract;

namespace BeepBar.App;

/// <summary>What a page does to a file, from the click until the engine says how it went in <c>COURSE.materials</c>. UI thread only.</summary>
internal sealed class FileAction
{
    internal sealed record Rename(string Id, string Name, bool IsConfirmed);

    /// <param name="Done">What was done, in the engine's words; null for a failure.</param>
    /// <param name="Trashed">The file that went to the Recycle Bin, null for any other action.</param>
    /// <param name="Failed">Why it was not done.</param>
    /// <param name="Rename">The rename that was not done.</param>
    /// <param name="AsksExtension">It only waits for the user to accept another extension.</param>
    internal sealed record Outcome(string? Done, string? Trashed, string? Failed = null, Rename? Rename = null, bool AsksExtension = false);

    /// <param name="Before">What the engine said of the action before, null once it began with this one.</param>
    private sealed record Doing(Rename? Rename, string? Trashed, CourseMaterialsStatusProblem? Before, bool HasBegun = false);

    private Doing? _doing;
    /// <summary>How many actions could be undone at the last look. More means that one has just succeeded.</summary>
    private long? _depth;
    /// <summary>The engine had read the files of the course when it took the command.</summary>
    private bool _wasLoaded;

    /// <summary>The engine has not said yet how it went.</summary>
    public bool IsRunning => _doing is not null;

    /// <summary>The engine took the command.</summary>
    public void Begin(CourseMaterialsStatus? now, Rename? rename = null, string? trashed = null)
    {
        _doing = new(rename, trashed, now?.Problem);
        (_depth, _wasLoaded) = (now?.Undo?.Depth ?? 0, now?.IsLoaded == true);
    }

    public void Forget() => _doing = null;

    /// <summary>What the engine published about the last action, whatever page or course asked for it; null while there is nothing to say.</summary>
    public Outcome? Follow(CourseMaterialsStatus files)
    {
        long depth = files.Undo?.Depth ?? 0;
        bool succeeded = depth > _depth, undone = depth < _depth;
        _depth = depth;
        if (_doing is not { } doing) return null;
        if (succeeded)
        {
            _doing = null;
            return new(files.Undo!.Text, doing.Trashed);
        }
        // Until the engine begins, it still says how the action before this one went. A name can be refused before the page hears
        // that the engine was busy; but at the end of an action it drops the files of a course whose page is not open.
        if (files.IsBusy || files.Problem != doing.Before || _wasLoaded && !files.IsLoaded) _doing = doing = doing with { Before = null, HasBegun = true };
        if (files.IsBusy) return null;
        if (files.Problem is not { } problem)
        {
            if (doing.HasBegun || undone) _doing = null; // an Undo that went well, or an action that was given up
            return null;
        }
        if (problem == doing.Before) return null;
        _doing = null;
        return new(null, null, problem.Text, doing.Rename, problem.Kind == CourseMaterialsStatusProblemKind.ConfirmExtension && doing.Rename is { IsConfirmed: false });
    }
}
