using BeepBar.App;

namespace BeepBar.Tests;

/// <summary>What keeps the pictures of the files (#810).</summary>
public sealed class BoundedCacheTests
{
    [Fact]
    public void The_one_used_longest_ago_goes_first()
    {
        var cache = new BoundedCache<string, int>(most: 2, mostBytes: 100);
        cache.Add("a", 1, 10);
        cache.Add("b", 2, 10);
        Assert.True(cache.TryGet("a", out int a) && a == 1);
        cache.Add("c", 3, 10);
        Assert.False(cache.TryGet("b", out _));
        Assert.True(cache.TryGet("a", out _) && cache.TryGet("c", out _));
        Assert.Equal(20, cache.Bytes);
    }

    [Fact]
    public void Large_ones_make_room_for_themselves()
    {
        var cache = new BoundedCache<string, int>(most: 10, mostBytes: 100);
        cache.Add("a", 1, 40);
        cache.Add("b", 2, 40);
        cache.Add("c", 3, 90);
        Assert.False(cache.TryGet("a", out _) || cache.TryGet("b", out _));
        Assert.Equal(90, cache.Bytes);
        cache.Add("d", 4, 101); // more than there is room for: not kept, and nothing goes for it
        Assert.False(cache.TryGet("d", out _));
        Assert.True(cache.TryGet("c", out _));
    }

    [Fact]
    public void The_same_key_is_counted_once()
    {
        var cache = new BoundedCache<string, int>(most: 10, mostBytes: 100);
        cache.Add("a", 1, 60);
        cache.Add("a", 2, 50);
        Assert.True(cache.TryGet("a", out int a) && a == 2);
        Assert.Equal(50, cache.Bytes);
        cache.Clear();
        Assert.False(cache.TryGet("a", out _));
        Assert.Equal(0, cache.Bytes);
    }
}
