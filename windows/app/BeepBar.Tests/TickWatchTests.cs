using BeepBar.App;
using BeepBar.Core.Interop.Contract;

namespace BeepBar.Tests;

/// <summary>The table of states of the plan of #918 (step 5): one test for each row.</summary>
public sealed class TickWatchTests
{
    private readonly TickWatch _watch = new();
    private readonly List<TicksLessonsItem> _outcomes = [];
    private long _since, _serial;
    private int _sent;
    private bool? _done = true;

    private TicksModel Now => new(1, 1, _since, _serial, [.. _outcomes]);

    private TickClick Click(string lesson = "x", TickKind kind = TickKind.Done, bool accepted = true) =>
        _watch.Click(lesson, kind, Now, () => { _sent++; return accepted; });

    private void End(string lesson = "x", bool saved = true, bool canUndo = true)
    {
        _outcomes.RemoveAll(outcome => outcome.LessonId == lesson);
        _outcomes.Add(new(lesson, ++_serial, saved, canUndo));
        Read();
    }

    private void Read() => _watch.Read(Now, _ => _done);

    private void Clear()
    {
        _since = ++_serial;
        _outcomes.Clear();
    }

    private void Saved()
    {
        Click();
        End();
    }

    [Fact]
    public void Row1_a_saved_tick_is_offered_back_and_a_saved_untick_says_nothing()
    {
        End(); // asked by another page
        Assert.Null(_watch.Offer);
        Saved();
        Assert.Equal("x", _watch.Offer?.LessonId);
        Click(kind: TickKind.Undo);
        End(canUndo: false);
        Assert.Equal((null, null), (_watch.Offer, _watch.Error));
        Assert.False(_watch.Waits("x"));
    }

    [Fact]
    public void Row1_only_the_last_click_says_done_and_an_error_wins()
    {
        Click("x");
        Click("y");
        _outcomes.Add(new("x", ++_serial, true, true));
        _outcomes.Add(new("y", ++_serial, false, false));
        Read();
        Assert.Equal((null, TickError.NotSaved), (_watch.Offer, _watch.Error));
        Click("x", TickKind.NotDone);
        Click("y");
        End("y");
        End("x", canUndo: false);
        Assert.Equal("y", _watch.Offer?.LessonId);
    }

    [Fact]
    public void Row2_a_failure_says_so_and_a_failed_undo_can_be_tried_again()
    {
        End(saved: false); // of another page
        Assert.Null(_watch.Error);
        Click();
        End(saved: false);
        Assert.Equal((null, TickError.NotSaved), (_watch.Offer, _watch.Error));
        Saved();
        Click(kind: TickKind.Undo);
        End(saved: false);
        Assert.Equal((("x", _serial), TickError.NotUndone), (_watch.Offer, _watch.Error));
        Click(kind: TickKind.Undo);
        End(saved: false, canUndo: false);
        Assert.Equal((null, TickError.NotUndone), (_watch.Offer, _watch.Error));
    }

    [Fact]
    public void Rows3_4_and_6_a_cleared_history_drops_everything_in_silence()
    {
        Saved();
        Click("y", TickKind.NotDone);
        Clear();
        Read();
        Assert.Equal((null, null, false), (_watch.Offer, _watch.Error, _watch.Waits("y")));
    }

    [Fact]
    public void Row7_without_TICKS_the_click_is_refused_and_what_waits_still_waits()
    {
        Assert.Equal(TickClick.Refused, _watch.Click("x", TickKind.Done, null, () => throw new InvalidOperationException()));
        Click("y");
        _watch.Read(null, _ => true);
        Assert.True(_watch.Waits("y"));
    }

    [Fact]
    public void Row8_a_document_without_the_lesson_does_not_matter()
    {
        _done = null;
        Saved();
        Assert.Equal("x", _watch.Offer?.LessonId);
    }

    [Fact]
    public void Row9_reading_again_during_a_sync_changes_nothing()
    {
        Click();
        Read();
        Assert.True(_watch.Waits("x"));
        End();
        Read();
        Assert.Equal("x", _watch.Offer?.LessonId);
    }

    [Fact]
    public void Row10_a_second_click_on_a_lesson_that_waits_is_ignored_and_an_offer_can_be_taken()
    {
        Click();
        Assert.Equal((TickClick.Ignored, 1), (Click(kind: TickKind.NotDone), _sent));
        End();
        Assert.Equal(TickClick.Sent, Click(kind: TickKind.Undo));
        Assert.Null(_watch.Offer);
    }

    [Fact]
    public void Row11_a_refused_command_says_so_and_a_refused_undo_keeps_the_offer()
    {
        Assert.Equal((TickClick.Refused, false), (Click(accepted: false), _watch.Waits("x")));
        Assert.Equal(TickError.Refused, _watch.Error);
        Saved();
        Assert.Equal(TickClick.Refused, Click(kind: TickKind.Undo, accepted: false));
        Assert.Equal(("x", TickError.NotUndone), (_watch.Offer?.LessonId, _watch.Error));
    }

    [Fact]
    public void Row12_a_closed_page_forgets_in_silence()
    {
        Saved();
        Click("y");
        _watch.Forget();
        Assert.Equal((null, null, false), (_watch.Offer, _watch.Error, _watch.Waits("y")));
    }

    [Fact]
    public void Row13_another_lesson_takes_the_offer_away_and_the_first_still_waits()
    {
        Click("x");
        Click("y");
        End("x");
        Assert.Null(_watch.Offer); // the last click is y
        Assert.True(_watch.Waits("y"));
        End("y");
        Assert.Equal("y", _watch.Offer?.LessonId);
        Click("z");
        Assert.Null(_watch.Offer);
    }

    [Fact]
    public void Row14_a_lesson_that_left_the_list_still_ends()
    {
        _done = null;
        Click();
        Assert.True(_watch.Waits("x"));
        End();
        Assert.Equal("x", _watch.Offer?.LessonId);
    }

    [Fact]
    public void Row15_when_another_page_asked_the_opposite_done_is_said_only_if_the_document_says_it()
    {
        Click();
        _done = false; // the other page unticked it, and only its outcome is left
        End(canUndo: false);
        Assert.Equal((null, null, false), (_watch.Offer, _watch.Error, _watch.Waits("x")));
        Saved();
        Assert.Null(_watch.Offer);
        _done = true;
        Saved();
        End(); // a newer tick of the same lesson, asked elsewhere: the «Annulla» is not ours any more
        Assert.Null(_watch.Offer);
    }

    [Fact]
    public void A_click_on_a_page_of_another_history_is_ignored()
    {
        Saved();
        Clear();
        Assert.Equal((TickClick.Ignored, 1), (Click("y"), _sent));
        Assert.Null(_watch.Offer);
        _watch.Drawn(_since);
        Assert.Equal(TickClick.Sent, Click("y"));
    }
}
