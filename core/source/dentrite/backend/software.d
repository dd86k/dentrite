/// CPU renderer: rasterizes a `FrameMesh` into RGBA8 pixels.
///
/// Follows the GL backend: pixel centers at half pixels, the top-left fill rule, bilinear texture sampling with
/// clamped edges, premultiplied blending in the framebuffer's gamma space, alpha included. Custom draw
/// batches are skipped. NOTE: channels can differ from GL's by a level where colors are interpolated, and by more
/// in mipmaps, which each GL driver makes its own way.
module dentrite.backend.software;

import dentrite.draw;
import dentrite.geom;
import dentrite.image : Image;
import dentrite.platform : Renderer;
import dentrite.text : GlyphAtlas;
import std.algorithm.comparison : max, min;
import std.math : abs, ceil, floor, log2, round, sqrt;

version (LittleEndian)
{
}
else
{
    static assert(false, "pixels are read as 0xAABBGGRR words");
}

/// Frames an image keeps its mipmaps after they were last drawn.
private enum ulong keepFrames = 120;

/// Draws frames into `pixels`.
final class SoftwareRenderer : Renderer
{
    uint[] pixels; /// last frame as 0xAABBGGRR, rows top first
    int width;     /// frame width in physical pixels
    int height;    /// frame height in physical pixels
    private Mipmaps[Image] mipmaps; /// smaller versions of images drawn below half size lately
    private ulong frame;            /// frames rendered

    /// Clears to `clear` and draws the triangle batches of `mesh`.
    void render(FrameMesh mesh, GlyphAtlas atlas, Color clear)
    {
        width = mesh.width;
        height = mesh.height;
        if (pixels.length != cast(size_t) width * height)
        {
            pixels = new uint[cast(size_t) width * height];
        }
        pixels[] = clear.r | clear.g << 8 | clear.b << 16 | clear.a << 24;
        ++frame;
        Texture glyphs = Texture(null, atlas.width, atlas.height, atlas.pixels);
        PixelRect screen = PixelRect(0, 0, width, height);
        foreach (ref const Batch b; mesh.batches)
        {
            PixelRect clip = intersectPixels(b.clip, screen);
            if (b.callback !is null || b.layer !is null || clip.empty)
            {
                continue;
            }
            Texture tex = glyphs;
            Mipmaps* mips;
            if (b.image !is null)
            {
                Image img = cast(Image) b.image;
                if (img.empty)
                {
                    continue;
                }
                tex = Texture(cast(const(uint)[]) img.pixels, img.width, img.height);
                if (b.minified)
                {
                    mips = mipmapsOf(img, tex);
                }
            }
            const FrameMesh src = b.source is null ? mesh : b.source;
            foreach (uint i; b.start / 3 .. (b.start + b.count) / 3)
            {
                const(uint)[] t = src.indices[i * 3 .. i * 3 + 3];
                Vertex[3] v = [src.vertices[t[0]], src.vertices[t[1]], src.vertices[t[2]]];
                if (b.dx != 0 || b.dy != 0)
                {
                    foreach (ref Vertex c; v)
                    {
                        c.x += b.dx;
                        c.y += b.dy;
                    }
                }
                triangle(v[0], v[1], v[2], clip, tex, mips);
            }
        }
        if (frame % keepFrames == 0)
        {
            dropStale();
        }
    }

    /// Mipmaps of `img` with pixels `full`, brought up to date.
    private Mipmaps* mipmapsOf(Image img, ref const Texture full)
    {
        Mipmaps* m = img in mipmaps;
        if (m is null)
        {
            mipmaps[img] = Mipmaps(img.revision);
            m = img in mipmaps;
        }
        else if (m.revision != img.revision)
        {
            img.areasSince(m.revision, (Rect r) {
                m.update(full, PixelRect(cast(int) r.x, cast(int) r.y, cast(int) r.w, cast(int) r.h));
            });
            m.revision = img.revision;
        }
        m.used = frame;
        return m;
    }

    /// Drops mipmaps not drawn in the last `keepFrames` frames.
    private void dropStale()
    {
        Image[] stale;
        foreach (Image img, ref Mipmaps m; mipmaps)
        {
            if (frame - m.used > keepFrames)
            {
                stale ~= img;
            }
        }
        foreach (Image img; stale)
        {
            mipmaps.remove(img);
        }
    }

    /// Copy of the last frame as RGBA8 rows.
    ubyte[] readPixels()
    {
        return (cast(ubyte[]) pixels).dup;
    }

    /// Name for logs.
    string description()
    {
        return "software renderer";
    }

    /// Nothing to free.
    void dispose()
    {
    }

    /// Fills the pixels of triangle `a b c` inside `clip` from `full`, or its mipmaps `mips` if not null.
    private void triangle(ref const Vertex a, ref const Vertex b, ref const Vertex c, PixelRect clip,
        ref const Texture full, Mipmaps* mips)
    {
        long ax = fixed(a.x);
        long ay = fixed(a.y);
        long bx = fixed(b.x);
        long by = fixed(b.y);
        long cx = fixed(c.x);
        long cy = fixed(c.y);
        long area = (bx - ax) * (cy - ay) - (by - ay) * (cx - ax);
        if (area == 0)
        {
            return;
        }
        const(Vertex)* pa = &a;
        const(Vertex)* pb = &b;
        const(Vertex)* pc = &c;
        if (area < 0)
        {
            pb = &c;
            pc = &b;
            long tx = bx;
            long ty = by;
            bx = cx;
            by = cy;
            cx = tx;
            cy = ty;
        }
        int x0 = max(clip.x, cast(int) ceilDiv(min(ax, bx, cx) - half, one));
        int x1 = min(clip.x + clip.w - 1, cast(int) floorDiv(max(ax, bx, cx) - half, one));
        int y0 = max(clip.y, cast(int) ceilDiv(min(ay, by, cy) - half, one));
        int y1 = min(clip.y + clip.h - 1, cast(int) floorDiv(max(ay, by, cy) - half, one));
        if (x0 > x1 || y0 > y1)
        {
            return;
        }
        Edge[3] edges = [Edge(ax, ay, bx, by), Edge(bx, by, cx, cy), Edge(cx, cy, ax, ay)];
        Shading s = Shading(*pa, *pb, *pc);
        Texture tex = full;
        if (mips !is null)
        {
            tex = mips.level(full, mipLevel(s.texelsPerPixel));
            s.scaleTexels(cast(float) tex.w / full.w, cast(float) tex.h / full.h);
        }
        bool sameColor = a.rgba == b.rgba && b.rgba == c.rgba;
        bool sameUV = a.u == b.u && b.u == c.u && a.v == b.v && b.v == c.v;
        int offU;
        int offV;
        bool nearest = sameUV == false && s.texelAligned(offU, offV);
        foreach (int y; y0 .. y1 + 1)
        {
            long l = x0;
            long r = x1;
            bool empty;
            foreach (ref const Edge e; edges)
            {
                long er = e.e0 + y * e.sy;
                if (e.sx > 0)
                {
                    l = max(l, ceilDiv(e.bias - er, e.sx));
                }
                else if (e.sx < 0)
                {
                    r = min(r, floorDiv(er - e.bias, -e.sx));
                }
                else if (er < e.bias)
                {
                    empty = true;
                }
            }
            if (empty || l > r)
            {
                continue;
            }
            size_t at = cast(size_t) y * width;
            uint[] row = pixels[at + cast(size_t) l .. at + cast(size_t) r + 1];
            if (sameColor && sameUV)
            {
                span!(false, false, false)(row, s, cast(int) l, y, tex, 0, 0);
            }
            else if (sameColor && nearest)
            {
                span!(false, true, true)(row, s, cast(int) l, y, tex, offU, offV);
            }
            else if (sameColor)
            {
                span!(false, true, false)(row, s, cast(int) l, y, tex, 0, 0);
            }
            else if (sameUV)
            {
                span!(true, false, false)(row, s, cast(int) l, y, tex, 0, 0);
            }
            else if (nearest)
            {
                span!(true, true, true)(row, s, cast(int) l, y, tex, offU, offV);
            }
            else
            {
                span!(true, true, false)(row, s, cast(int) l, y, tex, 0, 0);
            }
        }
    }
}

/// Fractional bits of fixed point positions.
private enum int subBits = 8;
/// One pixel in fixed point.
private enum long one = 1L << subBits;
/// Half a pixel in fixed point.
private enum long half = one / 2;

/// `v` pixels in fixed point, rounded.
private long fixed(float v)
{
    return cast(long) floor(cast(double) v * one + 0.5);
}

/// `a / b` rounded down, for `b > 0`.
private long floorDiv(long a, long b)
{
    return a >= 0 ? a / b : -((-a + b - 1) / b);
}

/// `a / b` rounded up, for `b > 0`.
private long ceilDiv(long a, long b)
{
    return a >= 0 ? (a + b - 1) / b : -((-a) / b);
}

/// Edge function of a directed triangle edge at pixel centers: inside where `e0 + x * sx + y * sy >= bias`.
private struct Edge
{
    long e0;   /// value at the center of pixel 0, 0
    long sx;   /// change per pixel to the right
    long sy;   /// change per pixel down
    long bias; /// 0 on top and left edges, which own the pixel centers they pass through, else 1

    /// Edge from `p` to `q`, triangle interior on the side where the function is positive.
    this(long px, long py, long qx, long qy)
    {
        long dx = qx - px;
        long dy = qy - py;
        e0 = dx * (half - py) - dy * (half - px);
        sx = -dy * one;
        sy = dx * one;
        bias = dy < 0 || (dy == 0 && dx > 0) ? 0 : 1;
    }
}

/// Attribute planes of a triangle: color and texel coordinates as functions of the pixel position.
private struct Shading
{
    float[6] at;  /// r, g, b, a, u, v at the center of pixel 0, 0
    float[6] dx;  /// change per pixel to the right
    float[6] dy;  /// change per pixel down

    /// Planes through the vertices.
    this(ref const Vertex a, ref const Vertex b, ref const Vertex c)
    {
        float[6] va = attributes(a);
        float[6] vb = attributes(b);
        float[6] vc = attributes(c);
        float bx = b.x - a.x;
        float by = b.y - a.y;
        float cx = c.x - a.x;
        float cy = c.y - a.y;
        float det = bx * cy - cx * by;
        foreach (int i; 0 .. 6)
        {
            float db = vb[i] - va[i];
            float dc = vc[i] - va[i];
            dx[i] = (db * cy - dc * by) / det;
            dy[i] = (dc * bx - db * cx) / det;
            at[i] = va[i] + dx[i] * (0.5f - a.x) + dy[i] * (0.5f - a.y);
        }
    }

    /// Color channels and texel coordinates of `v`.
    static float[6] attributes(ref const Vertex v)
    {
        return [v.rgba & 0xff, (v.rgba >> 8) & 0xff, (v.rgba >> 16) & 0xff, v.rgba >> 24, v.u, v.v];
    }

    /// Texels a step of one pixel crosses, along the axis where it is more.
    float texelsPerPixel() const
    {
        return sqrt(max(dx[4] * dx[4] + dx[5] * dx[5], dy[4] * dy[4] + dy[5] * dy[5]));
    }

    /// Scales the texel coordinates, for a texture of another size.
    void scaleTexels(float ku, float kv)
    {
        at[4] *= ku;
        dx[4] *= ku;
        dy[4] *= ku;
        at[5] *= kv;
        dx[5] *= kv;
        dy[5] *= kv;
    }

    /// True if texels map one to one onto pixels with centers on texel centers, setting the texel offsets.
    bool texelAligned(out int offU, out int offV) const
    {
        enum float eps = 1e-3f;
        if (abs(dx[4] - 1) > eps || abs(dy[4]) > eps || abs(dx[5]) > eps || abs(dy[5] - 1) > eps)
        {
            return false;
        }
        float u = at[4] - 0.5f;
        float v = at[5] - 0.5f;
        if (abs(u - round(u)) > eps || abs(v - round(v)) > eps)
        {
            return false;
        }
        offU = cast(int) round(u);
        offV = cast(int) round(v);
        return true;
    }
}

/// Atlas or image texels with clamped lookups.
private struct Texture
{
    const(uint)[] texels;    /// 0xAABBGGRR rows, unless `coverage` is set
    int w;                   /// width
    int h;                   /// height
    const(ubyte)[] coverage; /// atlas coverage rows instead of `texels`, a byte `c` reads as `(c, c, c, c)`

    /// Texel at `x, y`, clamped to the edges.
    uint at(int x, int y) const
    {
        x = x < 0 ? 0 : (x >= w ? w - 1 : x);
        y = y < 0 ? 0 : (y >= h ? h - 1 : y);
        size_t i = cast(size_t) y * w + x;
        return coverage.length > 0 ? coverage[i] * 0x01010101u : texels[i];
    }

    /// Bilinear sample at texel coordinates `u, v` into `o` as r, g, b, a in 0 to 255.
    void sample(float u, float v, ref float[4] o) const
    {
        float s = u - 0.5f;
        float t = v - 0.5f;
        float fs = floor(s);
        float ft = floor(t);
        int i = cast(int) fs;
        int j = cast(int) ft;
        float wx = s - fs;
        float wy = t - ft;
        uint t00 = at(i, j);
        uint t10 = at(i + 1, j);
        uint t01 = at(i, j + 1);
        uint t11 = at(i + 1, j + 1);
        foreach (int k; 0 .. 4)
        {
            int sh = k * 8;
            float top = ((t00 >> sh) & 0xff) * (1 - wx) + ((t10 >> sh) & 0xff) * wx;
            float bottom = ((t01 >> sh) & 0xff) * (1 - wx) + ((t11 >> sh) & 0xff) * wx;
            o[k] = top * (1 - wy) + bottom * wy;
        }
    }
}

/// Mipmap to sample at `ratio` texels per pixel, 0 for full size. The largest that leaves at most 2 texels per
/// pixel, which bilinear sampling covers. NOTE: the GL shader picks the same with its bias.
private int mipLevel(float ratio)
{
    enum float eps = 1e-3f;
    return ratio > 2 ? max(0, cast(int) ceil(log2(ratio) - eps) - 1) : 0;
}

/// Smaller versions of an image, each half the one before, made when first sampled.
private struct Mipmaps
{
    ulong revision;           /// image revision they show
    ulong used;               /// frame they were last drawn in
    private Texture[] levels; /// half size first

    /// Level `n` of the image with pixels `full`, 0 for `full` itself, or the smallest there is.
    Texture level(ref const Texture full, int n)
    {
        while (levels.length < n)
        {
            Texture from = levels.length > 0 ? levels[$ - 1] : full;
            if (from.w == 1 && from.h == 1)
            {
                break;
            }
            int w = max(1, from.w / 2);
            int h = max(1, from.h / 2);
            uint[] texels = new uint[cast(size_t) w * h];
            halve(from, texels, w, h, PixelRect(0, 0, w, h));
            levels ~= Texture(texels, w, h);
        }
        n = min(n, cast(int) levels.length);
        return n > 0 ? levels[n - 1] : full;
    }

    /// Makes the texels over `area` of the image again from its pixels `full`.
    void update(ref const Texture full, PixelRect area)
    {
        Texture from = full;
        foreach (ref Texture to; levels)
        {
            int x0 = cast(int)(cast(long) area.x * to.w / from.w);
            int y0 = cast(int)(cast(long) area.y * to.h / from.h);
            int x1 = cast(int) ceilDiv(cast(long)(area.x + area.w) * to.w, from.w);
            int y1 = cast(int) ceilDiv(cast(long)(area.y + area.h) * to.h, from.h);
            area = PixelRect(x0, y0, x1 - x0, y1 - y0);
            halve(from, cast(uint[]) to.texels, to.w, to.h, area);
            from = to;
        }
    }
}

/// Source texels one halved texel covers along an axis, and how much of each.
private struct Taps
{
    int first;       /// first source texel
    int count;       /// source texels, 1 to 3
    float[3] weight; /// share of each, 1 in total

    /// Taps of texel `i` when `n` texels become `half`.
    this(int n, int half, int i)
    {
        first = n == 1 ? 0 : i * 2;
        count = n == 1 ? 1 : 2 + n % 2;
        final switch (count)
        {
        case 1:
            weight = [1, 0, 0];
            break;
        case 2:
            weight = [0.5f, 0.5f, 0];
            break;
        case 3:
            weight = [cast(float)(half - i) / n, cast(float) half / n, cast(float)(i + 1) / n];
            break;
        }
    }
}

/// Fills `area` of `to`, `w` by `h` texels, with the averages of the `from` texels each covers.
private void halve(ref const Texture from, uint[] to, int w, int h, PixelRect area)
{
    bool even = from.w == w * 2 && from.h == h * 2;
    foreach (int y; area.y .. area.y + area.h)
    {
        uint[] row = to[cast(size_t) y * w .. cast(size_t)(y + 1) * w];
        if (even)
        {
            const(uint)[] top = from.texels[cast(size_t) y * 2 * from.w .. $][0 .. from.w];
            const(uint)[] bottom = from.texels[(cast(size_t) y * 2 + 1) * from.w .. $][0 .. from.w];
            foreach (size_t x; area.x .. area.x + area.w)
            {
                row[x] = average(top[x * 2], top[x * 2 + 1], bottom[x * 2], bottom[x * 2 + 1]);
            }
            continue;
        }
        Taps v = Taps(from.h, h, y);
        foreach (int x; area.x .. area.x + area.w)
        {
            Taps u = Taps(from.w, w, x);
            float[4] sum = 0;
            foreach (int j; 0 .. v.count)
            {
                foreach (int i; 0 .. u.count)
                {
                    uint t = from.texels[cast(size_t)(v.first + j) * from.w + u.first + i];
                    float k = v.weight[j] * u.weight[i];
                    foreach (int c; 0 .. 4)
                    {
                        sum[c] += ((t >> (c * 8)) & 0xff) * k;
                    }
                }
            }
            row[x] = to8(sum[0]) | to8(sum[1]) << 8 | to8(sum[2]) << 16 | to8(sum[3]) << 24;
        }
    }
}

/// Average of four texels per channel, rounded.
private uint average(uint a, uint b, uint c, uint d)
{
    enum uint mask = 0x00ff00ff;
    uint low = (a & mask) + (b & mask) + (c & mask) + (d & mask) + 0x00020002;
    uint high = ((a >> 8) & mask) + ((b >> 8) & mask) + ((c >> 8) & mask) + ((d >> 8) & mask) + 0x00020002;
    return ((low >> 2) & mask) | ((high >> 2) & mask) << 8;
}

/// Shades and blends `row`, pixels `x` onward of row `y`. Colors and texel coordinates come from the planes
/// where they vary, texels from `offU, offV` when `nearest`.
private void span(bool varyColor, bool varyUV, bool nearest)(uint[] row, ref const Shading s, int x, int y,
    ref const Texture tex, int offU, int offV)
{
    float[6] p;
    foreach (int i; 0 .. 6)
    {
        p[i] = s.at[i] + s.dx[i] * x + s.dy[i] * y;
    }
    float[4] t = [255, 255, 255, 255];
    static if (varyUV == false)
    {
        tex.sample(p[4], p[5], t);
    }
    const(uint)[] texRow;
    const(ubyte)[] coverRow;
    static if (nearest)
    {
        int ty = y + offV;
        ty = ty < 0 ? 0 : (ty >= tex.h ? tex.h - 1 : ty);
        size_t from = cast(size_t) ty * tex.w;
        if (tex.coverage.length > 0)
        {
            coverRow = tex.coverage[from .. from + tex.w];
        }
        else
        {
            texRow = tex.texels[from .. from + tex.w];
        }
    }
    float[4] src;
    foreach (int k; 0 .. 4)
    {
        src[k] = p[k] * t[k] * (1 / 255.0f);
    }
    static if (varyColor == false && varyUV == false)
    {
        if (src[3] > 254.99f)
        {
            row[] = to8(src[0]) | to8(src[1]) << 8 | to8(src[2]) << 16 | 0xff000000;
            return;
        }
    }
    foreach (size_t i, ref uint d; row)
    {
        static if (nearest)
        {
            int tx = x + cast(int) i + offU;
            tx = tx < 0 ? 0 : (tx >= tex.w ? tex.w - 1 : tx);
            uint texel = coverRow.length > 0 ? coverRow[tx] * 0x01010101u : texRow[tx];
            foreach (int k; 0 .. 4)
            {
                t[k] = (texel >> (k * 8)) & 0xff;
            }
        }
        else static if (varyUV)
        {
            tex.sample(p[4] + s.dx[4] * i, p[5] + s.dx[5] * i, t);
        }
        static if (varyColor || varyUV)
        {
            foreach (int k; 0 .. 4)
            {
                float c = varyColor ? p[k] + s.dx[k] * i : p[k];
                src[k] = c * t[k] * (1 / 255.0f);
            }
        }
        if (src[3] > 254.99f)
        {
            d = to8(src[0]) | to8(src[1]) << 8 | to8(src[2]) << 16 | 0xff000000;
        }
        else if (src[3] > 0 || src[0] > 0 || src[1] > 0 || src[2] > 0)
        {
            float k = 1 - src[3] * (1 / 255.0f);
            d = to8(src[0] + (d & 0xff) * k) | to8(src[1] + ((d >> 8) & 0xff) * k) << 8
                | to8(src[2] + ((d >> 16) & 0xff) * k) << 16 | to8(src[3] + (d >> 24) * k) << 24;
        }
    }
}

/// Channel value rounded and clamped to a byte.
private uint to8(float v)
{
    int i = cast(int)(v + 0.5f);
    return i < 0 ? 0 : (i > 255 ? 255 : i);
}

// Quads cover the pixels whose centers they contain, a translucent quad blends once along its diagonal,
// clips cut, and glyph texels map one to one.
unittest
{
    GlyphAtlas atlas = new GlyphAtlas(64, 64);
    atlas.pixels[10 * 64 + 10] = 0x40;
    atlas.pixels[10 * 64 + 11] = 0xff;
    FrameMesh m = new FrameMesh;
    m.width = 8;
    m.height = 8;
    void quad(float x0, float y0, float x1, float y1, uint rgba, float u0 = 2, float v0 = 2, float u1 = 2,
        float v1 = 2)
    {
        uint b = cast(uint) m.vertices.length;
        m.vertices ~= [Vertex(x0, y0, u0, v0, rgba), Vertex(x1, y0, u1, v0, rgba), Vertex(x1, y1, u1, v1, rgba),
            Vertex(x0, y1, u0, v1, rgba)];
        m.indices ~= [b, b + 1, b + 2, b, b + 2, b + 3];
    }

    quad(1, 1, 3, 3, 0xff0000ff);
    quad(4, 0, 8, 4, 0x80808080);
    quad(5, 5, 7, 6, 0xffffffff, 10, 10, 12, 11);
    m.batches ~= Batch(PixelRect(0, 0, 8, 8), 0, cast(uint) m.indices.length);
    quad(0, 6, 8, 8, 0xff00ff00);
    m.batches ~= Batch(PixelRect(0, 7, 2, 1), 18, 6);
    SoftwareRenderer r = new SoftwareRenderer;
    r.render(m, atlas, Color(0, 0, 0, 255));
    uint px(int x, int y)
    {
        return r.pixels[y * 8 + x];
    }

    assert(px(1, 1) == 0xff0000ff && px(2, 2) == 0xff0000ff);
    assert(px(0, 1) == 0xff000000 && px(3, 2) == 0xff000000 && px(1, 3) == 0xff000000 && px(1, 0) == 0xff000000);
    foreach (int y; 0 .. 4)
    {
        foreach (int x; 4 .. 8)
        {
            assert(px(x, y) == 0xff808080, "half white once, no seam");
        }
    }
    assert(px(5, 5) == 0xff404040 && px(6, 5) == 0xffffffff, "texels one to one");
    assert(px(0, 7) == 0xff00ff00 && px(1, 7) == 0xff00ff00 && px(2, 7) == 0xff000000 && px(0, 6) == 0xff000000);
}

// A fade ramps a rect to transparent at both edges, linear in x, and leaves the middle alone.
unittest
{
    DrawList l;
    l.pushFade(Rect(0, 0, 100, 10), 20, 40);
    l.rect(Rect(0, 0, 100, 10), Color(255, 255, 255, 255));
    l.popFade();
    l.rect(Rect(0, 10, 100, 10), Color(255, 255, 255, 255));
    FrameMesh m = new FrameMesh;
    Tessellator t;
    t.run(l, m, 100, 20);
    SoftwareRenderer r = new SoftwareRenderer;
    r.render(m, new GlyphAtlas(64, 64), Color(0, 0, 0, 255));
    foreach (int x; 2 .. 98)
    {
        float k = x < 20 ? (x + 0.5f) / 20 : x >= 60 ? (100 - x - 0.5f) / 40 : 1;
        int red = r.pixels[5 * 100 + x] & 0xff;
        assert(abs(red - k * 255) <= 2, "faded");
        assert((r.pixels[15 * 100 + x] & 0xff) == 255, "not faded after popFade");
    }
}

// Images sample their own texels: one to one, stretched from a source rect, and tinted. Shapes after them
// sample the atlas again.
unittest
{
    Image img = new Image(2, 2);
    img.set(0, 0, 255, 0, 0, 255);
    img.set(1, 0, 0, 255, 0, 255);
    img.set(0, 1, 0, 0, 255, 255);
    img.set(1, 1, 255, 255, 255, 128);
    DrawList l;
    l.image(Rect(1, 1, 2, 2), img);
    l.image(Rect(4, 0, 4, 4), img, Color(255, 255, 255, 255), Rect(0, 0, 1, 1));
    l.image(Rect(0, 4, 2, 2), img, Color(255, 255, 255, 128));
    l.rect(Rect(4, 4, 2, 2), Color(0, 255, 255, 255));
    FrameMesh m = new FrameMesh;
    Tessellator t;
    t.run(l, m, 8, 8);
    SoftwareRenderer r = new SoftwareRenderer;
    r.render(m, new GlyphAtlas(64, 64), Color(0, 0, 0, 255));
    uint px(int x, int y)
    {
        return r.pixels[y * 8 + x];
    }

    assert(px(1, 1) == 0xff0000ff && px(2, 1) == 0xff00ff00 && px(1, 2) == 0xffff0000);
    assert(px(2, 2) == 0xff808080, "half white over black");
    assert(px(0, 1) == 0xff000000 && px(3, 3) == 0xff000000);
    assert(px(4, 0) == 0xff0000ff && px(5, 1) == 0xff0000ff, "red texel stretched");
    assert(px(0, 4) == 0xff000080, "tinted to half");
    assert(px(4, 4) == 0xffffff00 && px(5, 5) == 0xffffff00);
}

// Below half size an image shows the average of what it covers, odd sizes too. Changed pixels reach the mipmaps, the
// same as making them afresh.
unittest
{
    /// Pixels of `img` drawn into `w` by `h` by `r`.
    uint[] shrunk(SoftwareRenderer r, Image img, int w, int h)
    {
        DrawList l;
        l.image(Rect(0, 0, w, h), img);
        FrameMesh m = new FrameMesh;
        Tessellator t;
        t.run(l, m, w, h);
        r.render(m, new GlyphAtlas(64, 64), Color(0, 0, 0, 255));
        return r.pixels.dup;
    }

    /// Stripes a pixel wide, white where `x` is a multiple of `every`.
    Image stripes(int w, int h, int every)
    {
        Image img = new Image(w, h);
        foreach (int y; 0 .. h)
        {
            foreach (int x; 0 .. w)
            {
                ubyte c = x % every == 0 ? 255 : 0;
                img.set(x, y, c, c, c, 255);
            }
        }
        return img;
    }

    assert(mipLevel(1) == 0 && mipLevel(2) == 0 && mipLevel(2.1) == 1 && mipLevel(4) == 1 && mipLevel(4.1) == 2);
    SoftwareRenderer r = new SoftwareRenderer;
    foreach (uint p; shrunk(r, stripes(64, 64, 8), 8, 8))
    {
        assert(abs(cast(int)(p & 0xff) - 32) <= 2, "one in eight white");
    }
    foreach (uint p; shrunk(r, stripes(203, 77, 2), 29, 11))
    {
        assert(abs(cast(int)(p & 0xff) - 128) <= 12, "even gray");
    }
    Image line = new Image(100, 1);
    line.pixels[] = 255;
    foreach (uint p; shrunk(r, line, 10, 1))
    {
        assert(p == 0xffffffff);
    }

    Image img = stripes(203, 150, 5);
    shrunk(r, img, 20, 15);
    foreach (int y; 60 .. 71)
    {
        foreach (int x; 60 .. 141)
        {
            img.set(x, y, 255, 0, 0, 255);
        }
    }
    img.changed(Rect(60, 60, 81, 11));
    assert(shrunk(r, img, 20, 15) == shrunk(new SoftwareRenderer, img, 20, 15));
}

// A shadow with a blur wider than twice its radius blends every pixel once, so none is darker than its core.
unittest
{
    DrawList l;
    l.shadow(Rect(20, 20, 60, 40), 8, 24, Color(0, 0, 0, 0x80));
    FrameMesh m = new FrameMesh;
    Tessellator t;
    t.run(l, m, 100, 80);
    SoftwareRenderer r = new SoftwareRenderer;
    r.render(m, new GlyphAtlas(64, 64), Color(255, 255, 255, 255));
    foreach (uint p; r.pixels)
    {
        assert((p & 0xff) >= 127, "blended twice");
    }
    assert((r.pixels[40 * 100 + 50] & 0xff) == 127, "solid core");
}
