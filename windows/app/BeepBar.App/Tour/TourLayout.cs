using System.Drawing;
using BeepBar.Core.Interop.Contract;

namespace BeepBar.App;

/// <summary>A label of the step: the element it speaks of, and its own size.</summary>
/// <param name="IsUnder">Under the cut-out, below its element: a toolbar has no room beside it.</param>
internal readonly record struct TourLabel(RectangleF Target, SizeF Size, TourStepsItemTagsItemSide Side, bool IsUnder = false);

/// <param name="Labels">Where they are, and on which side of their element: neutral when there was no room beside it.</param>
internal sealed record TourPlaces(RectangleF Card, IReadOnlyList<(RectangleF Place, TourStepsItemTagsItemSide Side)> Labels);

/// <summary>Where the card and the labels go around the cut-out. DIPs of the window.</summary>
internal static class TourLayout
{
    internal const float Margin = 16, Gap = 6;
    /// <summary>The title bar with the system buttons, which are drawn over everything.</summary>
    internal const float Top = 48;
    /// <summary>A narrower card is not worth what it leaves free.</summary>
    internal const float Narrowest = 220;

    /// <param name="hole">Null when the step points at nothing that is on screen.</param>
    /// <param name="width">What the card would like.</param>
    /// <param name="height">Of the card, when it is that wide.</param>
    public static TourPlaces Place(SizeF window, RectangleF? hole, float width, Func<float, float> height, TourStepsItemAnchor anchor, IReadOnlyList<TourLabel> labels)
    {
        var view = RectangleF.FromLTRB(Margin, Top, Math.Max(Margin + 1, window.Width - Margin), Math.Max(Top + 1, window.Height - Margin));
        var places = labels.Select(label => Beside(label, hole, view)).ToArray();
        width = Math.Min(width, view.Width);
        if (hole is not { } open)
        {
            var size = new SizeF(width, height(width));
            var middle = Inside(new(new PointF((window.Width - size.Width) / 2, (window.Height - size.Height) / 2), size), view);
            return new(middle, places);
        }

        var room = Free(open, view, new SizeF(width, height(width)), anchor);
        width = Math.Min(width, room.Width);
        float high = height(width);
        bool isSide = room.Height == view.Height;
        var card = new RectangleF(
            !isSide ? open.X + (open.Width - width) / 2 : room.X > open.X ? room.X : room.Right - width,
            isSide ? open.Y + (open.Height - high) / 2 : room.Y > open.Y ? room.Y : room.Bottom - high, width, high);
        if (room == view) (card.X, card.Y) = (view.Right - width, view.Bottom - high); // no room: over the cut-out, in the corner
        card = Inside(card, view);

        // The labels are where their elements are; the card gives way first.
        var near = places.Where(place => place.Place.Right > card.X && place.Place.X < card.Right).Select(place => place.Place).ToArray();
        if (near.Any(place => place.IntersectsWith(card)))
        {
            card = Inside(card with { Y = near.Max(place => place.Bottom) + Margin }, view);
            view.Height = card.Y - Margin - view.Y;
        }
        var stacked = Stack([.. places.Select(place => place.Place)], view.Y, Math.Max(view.Bottom, view.Y));
        return new(card, [.. places.Select((place, i) => (stacked[i], place.Side))]);
    }

    /// <summary>The side of the cut-out with room for the card; a narrower one next to it; else all of the window.</summary>
    private static RectangleF Free(RectangleF hole, RectangleF view, SizeF card, TourStepsItemAnchor anchor)
    {
        var left = RectangleF.FromLTRB(view.X, view.Y, Math.Max(view.X, hole.X - Margin), view.Bottom);
        var right = RectangleF.FromLTRB(Math.Min(view.Right, hole.Right + Margin), view.Y, view.Right, view.Bottom);
        var above = RectangleF.FromLTRB(view.X, view.Y, view.Right, Math.Max(view.Y, hole.Y - Margin));
        var below = RectangleF.FromLTRB(view.X, Math.Min(view.Bottom, hole.Bottom + Margin), view.Right, view.Bottom);
        // The anchor is the edge that the cut-out is at.
        RectangleF[] order = anchor switch
        {
            TourStepsItemAnchor.Leading => [right, left, below, above],
            TourStepsItemAnchor.Trailing => [left, right, below, above],
            _ => [below, above, right, left],
        };
        foreach (var side in order) if (side.Width >= card.Width && side.Height >= card.Height) return side;
        foreach (var side in order) if (side.Width is >= Narrowest && side.Height == view.Height) return side;
        return view;
    }

    private static (RectangleF Place, TourStepsItemTagsItemSide Side) Beside(TourLabel label, RectangleF? hole, RectangleF view)
    {
        var (target, size) = (label.Target, label.Size);
        var edge = hole ?? target;
        if (label.IsUnder) return (Inside(new(new PointF(target.X, edge.Bottom + Gap), size), view), TourStepsItemTagsItemSide.Neutral);
        float y = target.Y + (target.Height - size.Height) / 2;
        if (label.Side == TourStepsItemTagsItemSide.Left && edge.Right + size.Width <= view.Right) return (Inside(new(new PointF(edge.Right, y), size), view), label.Side);
        if (label.Side == TourStepsItemTagsItemSide.Right && edge.X - size.Width >= view.X) return (Inside(new(new PointF(edge.X - size.Width, y), size), view), label.Side);
        y = target.Y - Gap - size.Height;
        if (y < view.Y) y = target.Bottom + Gap;
        return (Inside(new(new PointF(target.X, y), size), view), TourStepsItemTagsItemSide.Neutral);
    }

    /// <summary>One below the other where they would touch, in the order they have on screen, between two heights.</summary>
    internal static RectangleF[] Stack(RectangleF[] labels, float top, float bottom)
    {
        var order = Enumerable.Range(0, labels.Length).OrderBy(i => labels[i].Y).ToArray();
        foreach (int i in order.Reverse())
        {
            labels[i].Y = Math.Min(labels[i].Y, Below(i, bottom) - labels[i].Height);
            float Below(int i, float end) => order.SkipWhile(j => j != i).Skip(1).Where(j => Shares(i, j)).Select(j => labels[j].Y - Gap).Append(end).Min();
        }
        foreach (int i in order)
            labels[i].Y = order.TakeWhile(j => j != i).Where(j => Shares(i, j)).Select(j => labels[j].Bottom + Gap).Append(Math.Max(top, labels[i].Y)).Max();
        return labels;

        bool Shares(int i, int j) => labels[i].X < labels[j].Right && labels[j].X < labels[i].Right;
    }

    private static RectangleF Inside(RectangleF place, RectangleF view) => place with
    {
        X = Math.Max(view.X, Math.Min(place.X, view.Right - place.Width)),
        Y = Math.Max(view.Y, Math.Min(place.Y, view.Bottom - place.Height)),
    };
}
