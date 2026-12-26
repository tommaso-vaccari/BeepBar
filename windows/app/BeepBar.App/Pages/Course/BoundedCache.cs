using System.Diagnostics.CodeAnalysis;

namespace BeepBar.App;

/// <summary>Keeps what was used last, up to a number and a size. Used from one thread.</summary>
internal sealed class BoundedCache<TKey, TValue>(int most, long mostBytes) where TKey : notnull
{
    // ponytail: finding the place of a key to move is linear; a linked list if there are ever many more than some hundreds.
    private readonly OrderedDictionary<TKey, (TValue Value, long Bytes)> _kept = [];

    public long Bytes { get; private set; }

    public bool TryGet(TKey key, [MaybeNullWhen(false)] out TValue value)
    {
        bool isKept = _kept.Remove(key, out var kept);
        if (isKept) _kept.Add(key, kept); // to the end
        value = kept.Value;
        return isKept;
    }

    public void Clear()
    {
        _kept.Clear();
        Bytes = 0;
    }

    public void Add(TKey key, TValue value, long bytes)
    {
        if (_kept.Remove(key, out var old)) Bytes -= old.Bytes;
        if (bytes > mostBytes) return;
        _kept.Add(key, (value, bytes));
        Bytes += bytes;
        while (_kept.Count > most || Bytes > mostBytes)
        {
            Bytes -= _kept.GetAt(0).Value.Bytes;
            _kept.RemoveAt(0);
        }
    }
}
