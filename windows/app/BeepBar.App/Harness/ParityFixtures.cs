using System.Globalization;
using System.Text.Json;
using System.Text.Json.Nodes;
using BeepBar.Core.Interop;

namespace BeepBar.App;

/// <summary>
/// The engine state behind each board: Fixtures.json holds one state, and for each board only the members that differ.
/// The documents have the shape of the real read models (ParityFixtureTests), so a page cannot tell them from the Core's.
/// </summary>
internal sealed class ParityFixtures
{
    /// <summary>A board can start from another one instead of the base state.</summary>
    private const string Like = "like";
    private readonly JsonObject _base;
    private readonly JsonObject _boards;

    public ParityFixtures(Stream json)
    {
        var root = JsonNode.Parse(json)!;
        (_base, _boards) = (root["base"]!.AsObject(), root["boards"]!.AsObject());
    }

    public IEnumerable<string> Boards => _boards.Select(board => board.Key);

    /// <summary>The read model documents of a board, by <see cref="Model"/> id and argument (the course of <see cref="Model.Course"/>, else 0).</summary>
    public Dictionary<(int Model, long Argument), string> Documents(string board)
    {
        var changes = (_boards[board] ?? throw new ArgumentException($"No fixture for the board {board}.")).AsObject();
        if (changes.FirstOrDefault(change => change.Key != Like && !_base.ContainsKey(change.Key)).Key is { } unknown)
            throw new JsonException($"{board} changes the model {unknown}, which the base state does not have.");
        var start = changes[Like] is { } other ? Documents((string)other!) : null;
        return _base.ToDictionary(model => Key(model.Key), model =>
        {
            var document = (start is null ? model.Value!.DeepClone() : JsonNode.Parse(start[Key(model.Key)])!).AsObject();
            if (changes[model.Key] is JsonObject changed)
                foreach (var (member, value) in changed) document[member] = value?.DeepClone();
            return document.ToJsonString();
        });
    }

    private static (int, long) Key(string name) =>
        name.StartsWith("course:", StringComparison.Ordinal) ? (Model.Course, long.Parse(name.AsSpan(7), CultureInfo.InvariantCulture)) : (ModelId(name), 0);

    private static int ModelId(string name) => name switch
    {
        "home" => Model.Home,
        "studyTimer" => Model.StudyTimer,
        "courses" => Model.Courses,
        "news" => Model.News,
        "settings" => Model.Settings,
        "tray" => Model.Tray,
        "syncStatus" => Model.SyncStatus,
        "account" => Model.Account,
        "pendingChoices" => Model.PendingChoices,
        "tour" => Model.Tour,
        "notifications" => Model.Notifications,
        "organize" => Model.Organize,
        "moduleFolders" => Model.ModuleFolders,
        "watchlist" => Model.Watchlist,
        "playback" => Model.Playback,
        "root" => Model.Root,
        _ => throw new JsonException($"Unknown read model {name}."),
    };
}
