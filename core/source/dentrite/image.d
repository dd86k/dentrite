/// Pictures to draw: premultiplied RGBA8 pixels in memory, which each renderer uploads when first drawn.
///
/// `dentrite.png` decodes PNG files, `dentrite.sdlimage` in `dentrite:sdl3` the other formats. A renderer keeps a
/// texture per image while it is drawn and frees it some frames after it stops being drawn, so images need no
/// disposing.
module dentrite.image;

import dentrite.geom : Rect, Size, intersect;
import std.algorithm.comparison : max, min;
import std.algorithm.mutation : swap;
import std.math : ceil, floor, round;

/// Side of the square tiles `Image` tracks changes in, in pixels.
private enum int tileSide = 64;
/// Bytes of redrawn sizes an `Image` keeps, besides the last one.
private enum size_t redrawnBytes = 16 << 20;

/// Picture with a fixed size. Change pixels in place, then call `changed` and repaint what shows it.
final class Image
{
    ubyte[] pixels;         /// premultiplied R, G, B, A bytes, rows top first, no padding
    immutable int width;    /// pixels across
    immutable int height;   /// pixels down
    private ulong revision_; /// bumped by `changed`
    private ulong whole;    /// revision of the last change to the whole image
    private ulong[] tiles;  /// revision each tile last changed in, row by row, null before the first partial change
    private Image delegate(int w, int h) redraw; /// see `drawWith`, null for plain pixels
    private Image[] redrawn; /// sizes made by `redraw`, last used first

    /// Transparent image of `w` by `h` pixels.
    this(int w, int h)
    {
        assert(w >= 0 && h >= 0);
        width = w;
        height = h;
        pixels = new ubyte[cast(size_t) w * h * 4];
    }

    /// Image from straight alpha RGBA8 `rgba`, `pitch` bytes per row or 0 for packed rows.
    static Image fromStraight(const(ubyte)[] rgba, int w, int h, size_t pitch = 0)
    {
        Image img = new Image(w, h);
        size_t row = cast(size_t) w * 4;
        pitch = pitch == 0 ? row : pitch;
        assert(pitch >= row && rgba.length >= (h > 0 ? pitch * (h - 1) + row : 0));
        foreach (size_t y; 0 .. h)
        {
            const(ubyte)[] src = rgba[y * pitch .. y * pitch + row];
            ubyte[] dst = img.pixels[y * row .. (y + 1) * row];
            for (size_t i = 0; i < row; i += 4)
            {
                uint a = src[i + 3];
                dst[i] = premultiply(src[i], a);
                dst[i + 1] = premultiply(src[i + 1], a);
                dst[i + 2] = premultiply(src[i + 2], a);
                dst[i + 3] = cast(ubyte) a;
            }
        }
        return img;
    }

    /// Image from premultiplied RGBA8 `rgba`, `pitch` bytes per row or 0 for packed rows.
    static Image fromPremultiplied(const(ubyte)[] rgba, int w, int h, size_t pitch = 0)
    {
        Image img = new Image(w, h);
        size_t row = cast(size_t) w * 4;
        pitch = pitch == 0 ? row : pitch;
        assert(pitch >= row && rgba.length >= (h > 0 ? pitch * (h - 1) + row : 0));
        foreach (size_t y; 0 .. h)
        {
            img.pixels[y * row .. (y + 1) * row] = rgba[y * pitch .. y * pitch + row];
        }
        return img;
    }

    /// Size in pixels.
    Size size() const
    {
        return Size(width, height);
    }

    /// True if there is nothing to draw.
    bool empty() const
    {
        return width == 0 || height == 0;
    }

    /// Makes renderers draw the picture again with `draw` at the size it shows, for vector pictures such as SVGs.
    /// `pixels` stays the natural size. `draw` returns an image of `w` by `h`, or null to use `pixels` from then on.
    /// NOTE: `draw` runs on the UI thread while painting. A call to `changed` drops it.
    void drawWith(Image delegate(int w, int h) draw)
    {
        redraw = draw;
        redrawn = null;
    }

    /// Picture drawn at `scale` times its size, such as a larger cursor of an SVG. The image itself without
    /// `drawWith`.
    Image at(float scale)
    {
        if (redraw is null || empty)
        {
            return this;
        }
        int w = max(1, cast(int) round(width * scale));
        int h = max(1, cast(int) round(height * scale));
        if (w == width && h == height)
        {
            return this;
        }
        size_t bytes;
        Image[] kept;
        foreach (size_t i, Image img; redrawn)
        {
            if (img.width == w && img.height == h)
            {
                swap(redrawn[0], redrawn[i]);
                return redrawn[0];
            }
            if (bytes + img.pixels.length <= redrawnBytes)
            {
                bytes += img.pixels.length;
                kept ~= img;
            }
        }
        Image made = redraw(w, h);
        if (made is null || made.width != w || made.height != h)
        {
            drawWith(null);
            return this;
        }
        redrawn = made ~ kept;
        return made;
    }

    /// Tells renderers the pixels changed, so they upload them again.
    void changed()
    {
        drawWith(null);
        whole = ++revision_;
    }

    /// Tells renderers the pixels in `area` changed, so they upload only the tiles it touches. In image pixels,
    /// clipped to the image.
    void changed(Rect area)
    {
        Rect r = intersect(area, Rect(0, 0, width, height));
        if (r.empty)
        {
            return;
        }
        drawWith(null);
        ++revision_;
        int across = tileCount(width);
        if (tiles is null)
        {
            tiles = new ulong[cast(size_t) across * tileCount(height)];
        }
        int left = cast(int) floor(r.x) / tileSide;
        int right = tileCount(cast(int) ceil(r.right));
        foreach (size_t y; cast(int) floor(r.y) / tileSide .. tileCount(cast(int) ceil(r.bottom)))
        {
            tiles[y * across + left .. y * across + right] = revision_;
        }
    }

    /// Changes so far, for renderers.
    ulong revision() const
    {
        return revision_;
    }

    /// Calls `fn` with each area changed after revision `since`, for renderers. In whole pixels, none overlap.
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
        int across = tileCount(width);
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

        foreach (int y; 0 .. tileCount(height))
        {
            const(ulong)[] row = tiles[cast(size_t) y * across .. cast(size_t)(y + 1) * across];
            int x;
            while (x < across)
            {
                if (row[x] <= since)
                {
                    ++x;
                    continue;
                }
                int start = x;
                while (x < across && row[x] > since)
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

    /// Sets pixel `x, y` to straight alpha `r, g, b, a`, for generated images.
    void set(int x, int y, ubyte r, ubyte g, ubyte b, ubyte a)
    {
        size_t i = (cast(size_t) y * width + x) * 4;
        pixels[i] = premultiply(r, a);
        pixels[i + 1] = premultiply(g, a);
        pixels[i + 2] = premultiply(b, a);
        pixels[i + 3] = a;
    }

    /// Copy of the pixels with straight alpha, for APIs that take it such as window icons.
    ubyte[] straight() const
    {
        ubyte[] s = new ubyte[pixels.length];
        for (size_t i = 0; i < pixels.length; i += 4)
        {
            uint a = pixels[i + 3];
            foreach (size_t c; 0 .. 3)
            {
                s[i + c] = a == 0 ? 0 : cast(ubyte) min(255, (pixels[i + c] * 255 + a / 2) / a);
            }
            s[i + 3] = cast(ubyte) a;
        }
        return s;
    }
}

/// Straight alpha becomes premultiplied and back, and pitch padding is dropped.
unittest
{
    ubyte[] rows = [255, 128, 0, 128, 9, 9, 9, 9, 10, 20, 30, 255, 9, 9, 9, 9];
    Image img = Image.fromStraight(rows, 1, 2, 8);
    assert(img.pixels == [128, 64, 0, 128, 10, 20, 30, 255]);
    Image same = Image.fromPremultiplied(rows, 1, 2, 8);
    assert(same.pixels == [255, 128, 0, 128, 10, 20, 30, 255]);
    ulong r = img.revision;
    img.set(0, 0, 255, 255, 255, 0);
    img.changed();
    assert(img.pixels[0 .. 4] == [0, 0, 0, 0] && img.revision == r + 1);
    img.set(0, 1, 100, 50, 0, 128);
    assert(img.straight() == [0, 0, 0, 0, 100, 50, 0, 128]);
}

/// Partial changes: repaint a brush dab without uploading the whole canvas.
unittest
{
    Image canvas = new Image(1024, 1024);
    canvas.set(500, 300, 255, 0, 0, 255);
    canvas.changed(Rect(500, 300, 1, 1));
}

// Changed areas are whole tiles clipped to the image, joined where they line up, and counted from any revision.
unittest
{
    Image img = new Image(200, 150);

    /// Areas changed after `since`.
    Rect[] areas(ulong since)
    {
        Rect[] all;
        img.areasSince(since, (Rect r) { all ~= r; });
        return all;
    }

    img.changed(Rect(-10, -10, 5, 5));
    img.changed(Rect(200, 0, 5, 5));
    img.changed(Rect(10, 10, 0, 5));
    assert(img.revision == 0 && areas(0) == [], "nothing inside the image");
    img.changed(Rect(63, 0, 1, 64));
    assert(areas(0) == [Rect(0, 0, 64, 64)], "edges excluded");
    img.changed(Rect(190, 140, 50, 50));
    assert(areas(0) == [Rect(0, 0, 64, 64), Rect(128, 128, 72, 22)]);
    assert(areas(1) == [Rect(128, 128, 72, 22)] && areas(2) == [], "only what is newer");
    img.changed(Rect(63.5, 63.5, 1, 1));
    assert(areas(2) == [Rect(0, 0, 128, 128)], "fractions round outward, equal rows join");
    img.changed();
    assert(areas(2) == [Rect(0, 0, 200, 150)] && areas(img.revision) == []);
    img.changed(Rect(0, 0, 1, 1));
    assert(areas(3) == [Rect(0, 0, 200, 150)] && areas(4) == [Rect(0, 0, 64, 64)]);
    img.changed(Rect(-1e9, -1e9, 2e9, 2e9));
    assert(areas(5) == [Rect(0, 0, 200, 150)]);
}

// Sizes are drawn once each, the natural one never. Old ones go when they take too much memory, and changed pixels
// or a failed draw leave the plain image.
unittest
{
    int draws;
    Image img = new Image(10, 4);
    assert(img.at(2) is img, "plain pixels");

    /// Count and return a blank image.
    Image draw(int w, int h)
    {
        ++draws;
        return new Image(w, h);
    }

    img.drawWith(&draw);
    assert(img.at(1) is img && draws == 0);
    Image twice = img.at(2);
    assert(twice.width == 20 && twice.height == 8);
    Image tiny = img.at(0.01);
    assert(tiny.width == 1 && tiny.height == 1);
    assert(img.at(2) is twice && img.at(0.01) is tiny && draws == 2);
    Image big = img.at(500);
    assert(img.at(500) is big && img.at(2) is twice && draws == 3);
    img.at(501);
    assert(img.at(2) is twice && draws == 4);
    img.at(500);
    assert(img.at(2) is twice && draws == 5, "only the large one was dropped");
    img.changed(Rect(0, 0, 1, 1));
    assert(img.at(2) is img && draws == 5);
    img.drawWith((int w, int h) => null);
    assert(img.at(3) is img && img.redraw is null);
}

/// Tiles needed to cover `length` pixels.
private int tileCount(int length)
{
    return (length + tileSide - 1) / tileSide;
}

/// Channel `c` times alpha `a`, rounded.
private ubyte premultiply(uint c, uint a)
{
    return cast(ubyte)((c * a + 127) / 255);
}
