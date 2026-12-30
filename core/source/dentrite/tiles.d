/// Log of which parts of a picture changed when, shared by `Image` and the software renderer.
module dentrite.tiles;

import dentrite.geom : Rect, intersect;
import std.algorithm.comparison : min;
import std.math : ceil, floor;

/// Side of the square tiles changes are logged in, in pixels.
enum int tileSide = 64;

/// Changes to a picture of `width` by `height` pixels, by tile. Whoever copies the picture keeps the `revision` it
/// copied, and later asks `areasSince` for the rest.
struct TileLog
{
    int width;      /// pixels across
    int height;     /// pixels down
    ulong revision; /// changes so far, 0 before the first
    private ulong whole;   /// revision of the last change to the whole picture
    private ulong[] tiles; /// revision each tile last changed in, row by row, null before the first partial change

    /// Tiles across.
    int across() const
    {
        return tileCount(width);
    }

    /// Tiles down.
    int down() const
    {
        return tileCount(height);
    }

    /// Log a change to the whole picture.
    void changed()
    {
        whole = ++revision;
    }

    /// Log a change to `area`, clipped to the picture. False if that leaves nothing.
    bool changed(Rect area)
    {
        Rect r = intersect(area, Rect(0, 0, width, height));
        if (r.empty)
        {
            return false;
        }
        ++revision;
        allocate();
        int left = cast(int) floor(r.x) / tileSide;
        int right = tileCount(cast(int) ceil(r.right));
        foreach (size_t y; cast(int) floor(r.y) / tileSide .. tileCount(cast(int) ceil(r.bottom)))
        {
            tiles[y * across + left .. y * across + right] = revision;
        }
        return true;
    }

    /// Log a change to every tile whose value differs between `a` and `b`, a value per tile, row by row.
    void changed(const(ulong)[] a, const(ulong)[] b)
    {
        assert(a.length == cast(size_t) across * down && b.length == a.length);
        if (a == b)
        {
            return;
        }
        ++revision;
        allocate();
        foreach (size_t i, ref ulong t; tiles)
        {
            if (a[i] != b[i])
            {
                t = revision;
            }
        }
    }

    /// Log a change to a new size, keeping the count so older revisions stay older.
    void resize(int w, int h)
    {
        width = w;
        height = h;
        tiles = null;
        changed();
    }

    /// Make room for a revision per tile.
    private void allocate()
    {
        if (tiles is null)
        {
            tiles = new ulong[cast(size_t) across * down];
        }
    }

    /// Call `fn` with each area changed after revision `since`. In whole pixels, none overlap.
    void areasSince(ulong since, scope void delegate(Rect) fn) const
    {
        if (whole > since)
        {
            fn(Rect(0, 0, width, height));
            return;
        }
        if (tiles is null)
        {
            return;
        }
        immutable int n = across;
        // open area, in tiles
        int left;
        int top;
        int right;
        int bottom;

        /// Pass the open area to `fn`, if any.
        void flush()
        {
            if (right > left)
            {
                int x = left * tileSide;
                int y = top * tileSide;
                fn(Rect(x, y, min(right * tileSide, width) - x, min(bottom * tileSide, height) - y));
            }
        }

        foreach (int y; 0 .. down)
        {
            const(ulong)[] row = tiles[cast(size_t) y * n .. cast(size_t)(y + 1) * n];
            int x;
            while (x < n)
            {
                if (row[x] <= since)
                {
                    ++x;
                    continue;
                }
                int start = x;
                while (x < n && row[x] > since)
                {
                    ++x;
                }
                if (start == left && x == right && y == bottom)
                {
                    ++bottom;
                    continue;
                }
                flush();
                left = start;
                top = y;
                right = x;
                bottom = y + 1;
            }
        }
        flush();
    }
}

/// Tiles needed to cover `length` pixels.
int tileCount(int length)
{
    return (length + tileSide - 1) / tileSide;
}

// Tiles with other values are logged, equal ones are no change. A new size is newer than anything before it.
unittest
{
    TileLog l = TileLog(130, 64);

    /// Areas changed after `since`.
    Rect[] areas(ulong since)
    {
        Rect[] all;
        l.areasSince(since, (Rect r) { all ~= r; });
        return all;
    }

    l.changed([1, 2, 3], [1, 2, 3]);
    assert(l.revision == 0 && areas(0) == []);
    l.changed([1, 2, 3], [1, 2, 4]);
    l.changed([1, 2, 4], [5, 2, 4]);
    assert(areas(0) == [Rect(0, 0, 64, 64), Rect(128, 0, 2, 64)]);
    assert(areas(1) == [Rect(0, 0, 64, 64)] && areas(2) == []);
    l.resize(10, 10);
    assert(areas(2) == [Rect(0, 0, 10, 10)] && areas(3) == []);
}
