/// Geometry and color types shared by layout, drawing and themes. Logical pixels unless noted.
module dentrite.geom;

import std.algorithm.comparison : max, min;
import std.typecons : Nullable, nullable;

/// Width and height, in logical pixels unless documented as physical.
struct Size
{
    float w = 0; /// width
    float h = 0; /// height
}

/// Position, in logical pixels unless documented as physical.
struct Point
{
    float x = 0; /// horizontal
    float y = 0; /// vertical

    /// Component-wise sum or difference.
    Point opBinary(string op)(Point o) const if (op == "+" || op == "-")
    {
        return Point(mixin("x " ~ op ~ " o.x"), mixin("y " ~ op ~ " o.y"));
    }
}

/// Axis-aligned rectangle, in logical pixels unless documented as physical.
struct Rect
{
    float x = 0; /// left
    float y = 0; /// top
    float w = 0; /// width
    float h = 0; /// height

    /// Right edge.
    float right() const
    {
        return x + w;
    }

    /// Bottom edge.
    float bottom() const
    {
        return y + h;
    }

    /// True if `p` lies inside, right and bottom edges excluded.
    bool contains(Point p) const
    {
        return p.x >= x && p.y >= y && p.x < x + w && p.y < y + h;
    }

    /// True if the area is zero.
    bool empty() const
    {
        return w <= 0 || h <= 0;
    }

    /// Rect shrunk by `i`.
    Rect inset(Insets i) const
    {
        return Rect(x + i.left, y + i.top, max(0f, w - i.left - i.right), max(0f, h - i.top - i.bottom));
    }

    /// Rect shrunk by `d` on every side, or grown for negative `d`.
    Rect inset(float d) const
    {
        return inset(Insets.all(d));
    }

    /// Rect moved by `p`.
    Rect translate(Point p) const
    {
        return Rect(x + p.x, y + p.y, w, h);
    }

    /// Top-left corner.
    Point pos() const
    {
        return Point(x, y);
    }
}

/// Intersection of two rects, empty if they do not overlap.
Rect intersect(Rect a, Rect b)
{
    float x0 = max(a.x, b.x);
    float y0 = max(a.y, b.y);
    float x1 = min(a.x + a.w, b.x + b.w);
    float y1 = min(a.y + a.h, b.y + b.h);
    return Rect(x0, y0, max(0f, x1 - x0), max(0f, y1 - y0));
}

/// Space around a child, in logical pixels.
struct Insets
{
    float left = 0;   /// left inset
    float top = 0;    /// top inset
    float right = 0;  /// right inset
    float bottom = 0; /// bottom inset

    /// Same inset on all four sides.
    static Insets all(float v)
    {
        return Insets(v, v, v, v);
    }

    /// `x` left and right, `y` top and bottom.
    static Insets xy(float x, float y)
    {
        return Insets(x, y, x, y);
    }
}

/// RGBA color, 8 bits per channel, straight alpha. `Color.init` is transparent.
struct Color
{
    ubyte r; /// red
    ubyte g; /// green
    ubyte b; /// blue
    ubyte a; /// alpha

    /// Premultiplied and packed as 0xAABBGGRR, the byte order of an RGBA8 vertex attribute.
    uint premul() const
    {
        uint pr = (r * a + 127) / 255;
        uint pg = (g * a + 127) / 255;
        uint pb = (b * a + 127) / 255;
        return pr | (pg << 8) | (pb << 16) | (a << 24);
    }

    /// Same color with alpha scaled by `f`.
    Color fade(float f) const
    {
        return Color(r, g, b, cast(ubyte)(a * f + 0.5f));
    }

    /// Linear mix toward `o` by `t` in 0 to 1.
    Color mix(Color o, float t) const
    {
        ubyte lerp(ubyte p, ubyte q)
        {
            return cast(ubyte)(p + (q - p) * t + 0.5f);
        }

        return Color(lerp(r, o.r), lerp(g, o.g), lerp(b, o.b), lerp(a, o.a));
    }

    /// Written as `#rrggbb`, or `#rrggbbaa` with `alpha`.
    string hex(bool alpha = false) const
    {
        import std.format : format;

        return alpha ? format("#%02x%02x%02x%02x", r, g, b, a) : format("#%02x%02x%02x", r, g, b);
    }
}

/// Color written as `rgb`, `rgba`, `rrggbb` or `rrggbbaa` in hex digits, with or without a leading `#`, or null.
/// Opaque without alpha digits.
Nullable!Color hexColor(string s)
{
    if (s.length > 0 && s[0] == '#')
    {
        s = s[1 .. $];
    }
    bool brief = s.length == 3 || s.length == 4;
    if (brief == false && s.length != 6 && s.length != 8)
    {
        return Nullable!Color.init;
    }
    ubyte[4] v = [0, 0, 0, 0xff];
    foreach (size_t i, char c; s)
    {
        int digit = c >= '0' && c <= '9' ? c - '0' : c >= 'a' && c <= 'f' ? c - 'a' + 10
            : c >= 'A' && c <= 'F' ? c - 'A' + 10 : -1;
        if (digit < 0)
        {
            return Nullable!Color.init;
        }
        if (brief)
        {
            v[i] = cast(ubyte)(digit * 17);
        }
        else
        {
            v[i / 2] = cast(ubyte)(i % 2 == 0 ? digit << 4 : v[i / 2] | digit);
        }
    }
    return nullable(Color(v[0], v[1], v[2], v[3]));
}

/// Hex colors read back as written, short forms double their digits, anything else is null.
unittest
{
    assert(hexColor("#3b82f6").get == Color(0x3b, 0x82, 0xf6, 0xff));
    assert(hexColor("3B82F680").get == Color(0x3b, 0x82, 0xf6, 0x80));
    assert(hexColor("#f80").get == Color(0xff, 0x88, 0, 0xff) && hexColor("0008").get == Color(0, 0, 0, 0x88));
    assert(hexColor("").isNull && hexColor("#12345").isNull && hexColor("#ggg").isNull);
    assert(Color(0x3b, 0x82, 0xf6, 0x80).hex == "#3b82f6" && Color(0x3b, 0x82, 0xf6, 0x80).hex(true) == "#3b82f680");
}

/// Color as hue, saturation and value, the axes of a color picker.
struct Hsv
{
    float h = 0; /// hue in degrees, 0 to 360
    float s = 0; /// saturation, 0 to 1
    float v = 0; /// value or brightness, 0 to 1

    /// The color, with alpha `a`.
    Color color(ubyte a = 0xff) const
    {
        /// Channel whose hue sector is `n`.
        ubyte channel(float n)
        {
            float k = (n + h / 60) % 6;
            return cast(ubyte)((v - v * s * max(0f, min(k, 4 - k, 1f))) * 255 + 0.5f);
        }

        return Color(channel(5), channel(3), channel(1), a);
    }

    /// `c` without its alpha. What `c` leaves open comes from `keep`: the hue of a gray, and the saturation of black.
    static Hsv of(Color c, Hsv keep = Hsv.init)
    {
        int hi = max(c.r, c.g, c.b);
        int span = hi - min(c.r, c.g, c.b);
        if (hi == 0)
        {
            return Hsv(keep.h, keep.s, 0);
        }
        if (span == 0)
        {
            return Hsv(keep.h, 0, hi / 255f);
        }
        float h = hi == c.r ? cast(float)(c.g - c.b) / span
            : hi == c.g ? cast(float)(c.b - c.r) / span + 2 : cast(float)(c.r - c.g) / span + 4;
        return Hsv((h < 0 ? h + 6 : h) * 60, cast(float) span / hi, hi / 255f);
    }
}

/// Primary hues, and grays and black keep what they do not say.
unittest
{
    assert(Hsv(0, 1, 1).color == Color(255, 0, 0, 255) && Hsv(360, 1, 1).color == Color(255, 0, 0, 255));
    assert(Hsv(60, 1, 1).color == Color(255, 255, 0, 255) && Hsv(240, 1, 0.5).color(9) == Color(0, 0, 128, 9));
    assert(Hsv.of(Color(0, 255, 255, 255)) == Hsv(180, 1, 1));
    assert(Hsv.of(Color(255, 255, 255, 255), Hsv(200, 0.5, 0.5)) == Hsv(200, 0, 1));
    assert(Hsv.of(Color(0, 0, 0, 255), Hsv(200, 0.5, 0.5)) == Hsv(200, 0.5, 0));
}

// Every channel combination in steps of 5 survives the way to HSV and back.
unittest
{
    for (int r = 0; r < 256; r += 5)
    {
        for (int g = 0; g < 256; g += 5)
        {
            for (int b = 0; b < 256; b += 5)
            {
                Color c = Color(cast(ubyte) r, cast(ubyte) g, cast(ubyte) b, 255);
                assert(Hsv.of(c).color == c);
            }
        }
    }
}

/// Premultiplying keeps opaque colors and scales translucent ones.
unittest
{
    assert(Color(255, 128, 0, 255).premul == 0xFF0080FF);
    assert(Color(255, 255, 255, 128).premul == 0x80808080);
    assert(Color.init.premul == 0);
}
