/// Text rendering: font files, shaping with HarfBuzz, rasterizing with FreeType into a glyph atlas.
///
/// Characters the slot's font lacks come from the first fallback file that has them, as runs shaped apart.
/// Emoji prefer a fallback with color glyphs, which draw in their own colors at whole pixels.
/// NOTE: fallback glyphs use the slot font's line metrics.
///
/// Glyphs of a run stay in text order, also where they run right to left. `ShapedRun.place` puts those of one line in
/// the order they show, as that depends on where lines break.
///
/// Shaping runs at the physical pixel size, so runs and metrics are in physical
/// pixels and callers divide by `ppp` for layout. Glyphs are rasterized with light
/// (vertical only) hinting at one of four horizontal subpixel offsets. A scale
/// change drops every cache.
module dentrite.text;

import core.stdc.config : c_long;
import dentrite.bidi : bidiClass, BidiText, isBidiControl, LevelRun, resolveBidi, trailsLine, visualOrder;
import dentrite.c.freetype;
import dentrite.c.harfbuzz;
import dentrite.geom : Rect;
import dentrite.image : Image;
import dentrite.utf : charLength, nextChar;
import std.algorithm.comparison : max, min;
import std.array : uninitializedArray;
import std.datetime.systime : SysTime;
import std.encoding : sanitize;
import std.exception : enforce;
import std.format : format;
import std.math : ceil, floor, pow, round;
import std.mmfile : MmFile;
import std.string : indexOf, stripRight, toStringz;
import std.uni : graphemeStride, isMark;

/// Font slots that styles name. Slots past `mono` come from `TextSystem.addFont`.
enum FontKind : ushort
{
    ui,       /// proportional body text
    uiStrong, /// proportional, heavier, for headers and buttons
    mono,     /// fixed pitch, for addresses, bytes and code
}

/// Font file by path or by its bytes, such as `FontFile(data: import("Inter.otf"))`. `findFont` finds one by
/// family name.
struct FontFile
{
    string path;             /// file to open, when `data` is empty
    immutable(ubyte)[] data; /// font file bytes, kept for the life of the text system
    int face;                /// face in a `.ttc` collection, a variable font's named instance in the high 16 bits

    /// Font file bytes: `data`, else `path` mapped read-only, see `mapFont`. Throws if the file cannot be read.
    immutable(ubyte)[] bytes() const
    {
        return data.length > 0 ? data : mapFont(path);
    }

    /// Opens it as `ft`. False when FreeType cannot.
    private bool open(FT_Library lib, out FT_Face ft) const
    {
        if (data.length > 0)
        {
            return FT_New_Memory_Face(lib, data.ptr, cast(c_long) data.length, face, &ft) == 0;
        }
        return FT_New_Face(lib, path.toStringz, face, &ft) == 0;
    }
}

/// Font file mapped into memory, and the modification time it was mapped at.
private struct MappedFont
{
    MmFile file;      /// the mapping
    SysTime modified; /// file time when mapped
}

/// Newest mapping of each font file, by absolute path.
private __gshared MappedFont[string] mappedFonts;

/// Every font file mapping made. Kept for the life of the process, since text systems hand the bytes to each other.
private __gshared MmFile[] keptFonts;

/// Bytes of font file `path`, mapped read-only once per path and modification time, so they stay in the page
/// cache and count as shared. Empty for an empty file. Throws if the file cannot be opened.
private immutable(ubyte)[] mapFont(string path)
{
    import std.file : getSize, timeLastModified;
    import std.path : absolutePath, buildNormalizedPath;

    path = buildNormalizedPath(absolutePath(path));
    SysTime modified = timeLastModified(path);
    synchronized
    {
        MappedFont* m = path in mappedFonts;
        if (m is null || m.modified != modified)
        {
            if (getSize(path) == 0)
            {
                return null;
            }
            MmFile file = new MmFile(path);
            keptFonts ~= file;
            mappedFonts[path] = MappedFont(file, modified);
            m = path in mappedFonts;
        }
        return cast(immutable(ubyte)[]) m.file[];
    }
}

/// OpenType features to shape with, combined with `|`. Each member names its tag. Color fonts shape without them.
/// NOTE: `ccmp`, `kern` and the mark features stay on, text needs them.
enum Features : ulong
{
    none = 0,                 /// the font's defaults
    tabular = 1UL << 0,       /// `tnum`, equal-width digits
    proportional = 1UL << 1,  /// `pnum`, digits of their own widths
    lining = 1UL << 2,        /// `lnum`, digits at cap height
    oldstyle = 1UL << 3,      /// `onum`, digits with ascenders and descenders
    slashedZero = 1UL << 4,   /// `zero`
    fractions = 1UL << 5,     /// `frac`, digits around a slash as a fraction
    ordinals = 1UL << 6,      /// `ordn`, 1st and 2nd with raised letters
    superscript = 1UL << 7,   /// `sups`
    subscript = 1UL << 8,     /// `subs`
    caseForms = 1UL << 9,     /// `case`, punctuation placed for capitals
    smallCaps = 1UL << 10,    /// `smcp`, lowercase as small capitals
    capsToSmall = 1UL << 11,  /// `c2sc`, capitals as small capitals
    discretionary = 1UL << 12, /// `dlig` on, rare ligatures
    noLigatures = 1UL << 13,  /// `liga` and `clig` off
    noContextual = 1UL << 14, /// `calt` off, also the code ligatures of fonts like JetBrains Mono
    ss01 = 1UL << 15,         /// stylistic set 1
    ss02 = 1UL << 16,         /// stylistic set 2
    ss03 = 1UL << 17,         /// stylistic set 3
    ss04 = 1UL << 18,         /// stylistic set 4
    ss05 = 1UL << 19,         /// stylistic set 5
    ss06 = 1UL << 20,         /// stylistic set 6
    ss07 = 1UL << 21,         /// stylistic set 7
    ss08 = 1UL << 22,         /// stylistic set 8
    ss09 = 1UL << 23,         /// stylistic set 9
    ss10 = 1UL << 24,         /// stylistic set 10
    ss11 = 1UL << 25,         /// stylistic set 11
    ss12 = 1UL << 26,         /// stylistic set 12
    ss13 = 1UL << 27,         /// stylistic set 13
    ss14 = 1UL << 28,         /// stylistic set 14
    ss15 = 1UL << 29,         /// stylistic set 15
    ss16 = 1UL << 30,         /// stylistic set 16
    ss17 = 1UL << 31,         /// stylistic set 17
    ss18 = 1UL << 32,         /// stylistic set 18
    ss19 = 1UL << 33,         /// stylistic set 19
    ss20 = 1UL << 34,         /// stylistic set 20
}

/// Tags of `Features` bit `i`, in bit order. `noLigatures` and `noContextual` turn theirs off.
private immutable string[][] featureTags = [["tnum"], ["pnum"], ["lnum"], ["onum"], ["zero"], ["frac"], ["ordn"],
    ["sups"], ["subs"], ["case"], ["smcp"], ["c2sc"], ["dlig"], ["liga", "clig"], ["calt"], ["ss01"], ["ss02"],
    ["ss03"], ["ss04"], ["ss05"], ["ss06"], ["ss07"], ["ss08"], ["ss09"], ["ss10"], ["ss11"], ["ss12"], ["ss13"],
    ["ss14"], ["ss15"], ["ss16"], ["ss17"], ["ss18"], ["ss19"], ["ss20"]];

static assert(featureTags.length == __traits(allMembers, Features).length - 1, "a tag list per feature");

/// Most HarfBuzz features one `Features` value turns into.
private enum size_t maxFeatures = __traits(allMembers, Features).length;

/// Fills `buf` with the HarfBuzz features of `f`, over the whole text, and returns the used part.
private hb_feature_t[] hbFeatures(Features f, return ref hb_feature_t[maxFeatures] buf)
{
    size_t n;
    foreach (size_t i, const string[] tags; featureTags)
    {
        if ((f & (1UL << i)) == 0)
        {
            continue;
        }
        Features bit = cast(Features)(1UL << i);
        uint value = bit == Features.noLigatures || bit == Features.noContextual ? 0 : 1;
        foreach (string t; tags)
        {
            buf[n++] = hb_feature_t(hbTag(t), value, 0, uint.max);
        }
    }
    return buf[0 .. n];
}

/// Set in a `FontKind` from `TextSystem.faceOf` when the font of the slot is slanted.
private enum ushort slantBit = 0x8000;

/// Slant of upright glyphs standing in for italics, sideways per height in 16.16, about 12 degrees.
private enum c_long slantShear = 0x3700;

/// Font file index of the first fallback, past every `FontKind` slot.
enum size_t fallbackBase = ushort.max + 1;

/// Horizontal subpixel positions per pixel.
enum int subpixelBins = 4;

/// One font face at one physical pixel size.
final class SizedFont
{
    uint id;        /// index in `TextSystem.sized`, part of glyph keys
    size_t file;    /// font file index: a `FontKind` slot, or a fallback numbered from `fallbackBase`
    float px;       /// physical pixel size
    FT_Face face;   /// FreeType face, size set to `px`
    hb_font_t* hb;  /// HarfBuzz font over `face`
    float ascent;   /// physical pixels above the baseline
    float descent;  /// physical pixels below the baseline, positive
    float lineGap;  /// extra physical pixels between lines
    bool color;     /// has color glyphs, such as emoji
    bool slanted;   /// draws slanted, in place of an italic face
    float strikeScale = 1; /// physical pixels per bitmap pixel of a bitmap-only font, else 1
}

/// Script of characters many share, such as spaces.
private enum uint commonScript = hbTag("Zyyy");

/// Script of marks, which take the one of their letter.
private enum uint inheritedScript = hbTag("Zinh");

/// Columns between tab stops unless told otherwise, each as wide as a space.
enum size_t tabColumns = 4;

/// Shaped text in physical pixels from the run's pen start. Glyphs, pens and clusters are in text order, so pens tell
/// widths, and where things show only on a line without right to left text. Else ask with a `Line`.
final class ShapedRun
{
    string text;      /// source text, UTF-8
    SizedFont font;   /// slot font it was shaped with, the one outside the spans when mixed
    SizedFont[] faces; /// font of each glyph when others than `font` were used, else empty
    uint[] glyphs;    /// glyph indices
    float[] pens;     /// pen x before each glyph
    float[] xs;       /// draw x of each glyph, the pen plus its x offset
    float[] ys;       /// y offset of each glyph, down positive
    uint[] clusters;  /// byte offset in `text` of each glyph's cluster
    float width = 0;  /// total advance in physical pixels
    Line whole;       /// all of the run as one line
    private BidiText bidi; /// levels of `text`, empty when all of it runs left to right
    private size_t tab = tabColumns; /// spaces between tab stops
    private float space = 0;     /// width of a space, 0 for text without tabs
    private float lineStart = 0; /// pen x after the last `\n`, where tab stops count from

    /// X of a caret before the character at byte `index` with all of the run on one line. `text.length` gives the end.
    float caretX(size_t index) const
    {
        if (whole.lefts.length > 0)
        {
            return caretX(whole, index);
        }
        foreach (size_t i, uint c; clusters)
        {
            if (c >= index)
            {
                return pens[i];
            }
        }
        return width;
    }

    /// Pen before each character of bytes `from .. to`, then the one at `to`, in logical pixels from physical
    /// `origin` at `ppp` physical pixels per logical one. Characters inside a ligature after its first are empty.
    private float[] charEdges(size_t from, size_t to, float origin, float ppp) const
    {
        float[] edges;
        size_t g;
        /// Edge before byte `b`, moving `g` forward to the first glyph at or after it.
        float at(size_t b)
        {
            while (g < clusters.length && clusters[g] < b)
            {
                ++g;
            }
            return ((g < clusters.length ? pens[g] : width) - origin) / ppp;
        }

        for (size_t p = from; p < to; p += charLength(text, p))
        {
            edges ~= at(p);
        }
        edges ~= at(to);
        return edges;
    }

    /// Byte offset of the caret position nearest to physical `x` with all of the run on one line.
    size_t indexAt(float x) const
    {
        if (whole.lefts.length > 0)
        {
            bool past;
            return indexAt(whole, x, past);
        }
        if (glyphs.length == 0 || x <= 0)
        {
            return 0;
        }
        foreach (size_t i; 0 .. glyphs.length)
        {
            float start = pens[i];
            float end = i + 1 < glyphs.length ? pens[i + 1] : width;
            if (x < (start + end) / 2)
            {
                return clusters[i];
            }
        }
        return text.length;
    }

    /// Line of glyphs `first .. last`, `width` wide without the spaces at its end, each where it shows.
    Line place(size_t first, size_t last, float width) const
    {
        Line l = Line(first, last, penOf(first), width);
        if (bidi.levels.length == 0)
        {
            return l;
        }
        ubyte base = bidi.paragraphLevel(byteOf(first));
        l.rtl = base == 1;
        if (first >= last)
        {
            return l;
        }
        l.levels = new ubyte[last - first];
        bool trailing = true; // spaces at the end of a line are on the side it ends at
        foreach_reverse (size_t k, ref ubyte level; l.levels)
        {
            size_t at = clusters[first + k];
            size_t next = at;
            trailing = trailing && trailsLine(bidiClass(nextChar(text, next)));
            level = trailing ? base : bidi.levels[at];
        }
        LevelRun[] runs;
        foreach (size_t k, ubyte level; l.levels)
        {
            if (k == 0 || level != runs[$ - 1].level)
            {
                runs ~= LevelRun(k, k, level);
            }
            ++runs[$ - 1].last;
        }
        visualOrder(runs);
        l.lefts = new float[last - first];
        float x = l.rtl ? width - (penOf(last) - penOf(first)) : 0;
        foreach (ref const LevelRun r; runs)
        {
            foreach (size_t i; r.first .. r.last)
            {
                size_t k = r.level % 2 == 1 ? r.last - 1 - (i - r.first) : i;
                l.lefts[k] = x;
                x += advance(first + k);
            }
        }
        return l;
    }

    /// X of a caret before the character at byte `index` on `l`, from its left end. Where the direction changes two
    /// places are possible, and the one beside the more deeply nested text is taken.
    float caretX(ref const Line l, size_t index) const
    {
        if (l.lefts.length == 0)
        {
            return l.first < l.last ? caretX(index) - l.x0 : 0;
        }
        size_t next = l.first;
        while (next < l.last && clusters[next] < index)
        {
            ++next;
        }
        size_t k = next - l.first;
        if (k == l.lefts.length || (k > 0 && l.levels[k - 1] > l.levels[k]))
        {
            // after the character before
            return l.lefts[k - 1] + (l.levels[k - 1] % 2 == 1 ? 0 : advance(next - 1));
        }
        return l.lefts[k] + (l.levels[k] % 2 == 1 ? advance(next) : 0);
    }

    /// Byte offset of the caret position on `l` nearest to physical `x` from its left end, with `past` set at the end
    /// of the line.
    size_t indexAt(ref const Line l, float x, out bool past) const
    {
        size_t near = l.last; // first glyph after the position
        if (l.lefts.length == 0)
        {
            foreach (size_t i; l.first .. l.last)
            {
                if (x + l.x0 < (penOf(i) + penOf(i + 1)) / 2)
                {
                    near = i;
                    break;
                }
            }
            past = near == l.last;
            return byteOf(near);
        }
        float least = float.infinity;
        float low = float.infinity;
        float high = -float.infinity;
        size_t i = l.first;
        while (i < l.last)
        {
            size_t from = i;
            float left = float.infinity;
            float right = -float.infinity;
            for (; i < l.last && clusters[i] == clusters[from]; ++i)
            {
                left = min(left, l.lefts[i - l.first]);
                right = max(right, l.lefts[i - l.first] + advance(i));
            }
            low = min(low, left);
            high = max(high, right);
            float away = max(left - x, x - right, 0f);
            if (away < least)
            {
                least = away;
                bool rtl = l.levels[from - l.first] % 2 == 1;
                near = (x < (left + right) / 2) == rtl ? i : from;
            }
        }
        if (x <= low || x >= high)
        {
            near = (x <= low) == l.rtl ? l.last : l.first;
        }
        past = near == l.last;
        return byteOf(near);
    }

    /// Parts of glyphs `first .. last` of `l` that show in one piece, in text order.
    GlyphSpan[] pieces(ref const Line l, size_t first, size_t last) const
    {
        first = max(first, l.first);
        last = min(last, l.last);
        if (first >= last)
        {
            return null;
        }
        if (l.lefts.length == 0)
        {
            return [GlyphSpan(first, last, penOf(first) - l.x0, penOf(last) - l.x0)];
        }
        GlyphSpan[] o;
        foreach (size_t i; first .. last)
        {
            size_t k = i - l.first;
            float left = l.lefts[k];
            float right = left + advance(i);
            if (i == first || l.levels[k] != l.levels[k - 1])
            {
                o ~= GlyphSpan(i, i + 1, left, right);
                continue;
            }
            o[$ - 1].last = i + 1;
            o[$ - 1].left = min(o[$ - 1].left, left);
            o[$ - 1].right = max(o[$ - 1].right, right);
        }
        return o;
    }

    /// Left and right ends of what bytes `from .. to` cover on `l`, from its left end, in order from the left. Empty
    /// ones are left out.
    float[2][] extents(ref const Line l, size_t from, size_t to) const
    {
        import std.algorithm.sorting : sort;

        if (l.lefts.length == 0)
        {
            float a = caretX(l, from);
            float b = caretX(l, to);
            float[2] all = [a, b];
            return b > a ? [all] : null;
        }
        size_t first = l.first;
        while (first < l.last && clusters[first] < from)
        {
            ++first;
        }
        size_t last = first;
        while (last < l.last && clusters[last] < to)
        {
            ++last;
        }
        GlyphSpan[] parts = pieces(l, first, last);
        sort!((ref const GlyphSpan a, ref const GlyphSpan b) => a.left < b.left)(parts);
        float[2][] o;
        foreach (ref const GlyphSpan p; parts)
        {
            enum float touching = 0.01f;
            if (p.right <= p.left)
            {
                continue;
            }
            if (o.length > 0 && p.left <= o[$ - 1][1] + touching)
            {
                o[$ - 1][1] = p.right;
                continue;
            }
            float[2] own = [p.left, p.right];
            o ~= own;
        }
        return o;
    }

    /// Where `l` ends, from its left end: the right side, or the left one for a right to left line, past the spaces
    /// ending it.
    float endX(ref const Line l) const
    {
        float all = penOf(l.last) - penOf(l.first);
        return l.rtl ? l.width - all : all;
    }

    /// Characters of bytes `from .. to` on `l` in parts that run one way, in text order, at `ppp` physical pixels per
    /// logical one. At least one part, without characters on an empty line.
    CharSpan[] charSpans(ref const Line l, size_t from, size_t to, float ppp) const
    {
        if (l.lefts.length == 0)
        {
            return [CharSpan(from, to, l.rtl, 0, charEdges(from, to, l.x0, ppp))];
        }
        CharSpan[] o;
        GlyphSpan[] parts = pieces(l, l.first, l.last);
        foreach (size_t i, ref const GlyphSpan p; parts)
        {
            // characters without a glyph, such as a space the line broke at, go with the part before
            size_t a = i == 0 ? from : clusters[p.first];
            size_t b = i + 1 == parts.length ? to : clusters[p.last];
            float[] edges = charEdges(a, b, penOf(p.first), ppp);
            foreach (ref float e; edges)
            {
                e = min(e, (p.right - p.left) / ppp);
            }
            o ~= CharSpan(a, b, l.levels[p.first - l.first] % 2 == 1, p.left / ppp, edges);
        }
        return o;
    }

    /// Pen before glyph `i`, or the run's width at its end.
    private float penOf(size_t i) const
    {
        return i < pens.length ? pens[i] : width;
    }

    /// Advance of glyph `i`.
    private float advance(size_t i) const
    {
        return penOf(i + 1) - pens[i];
    }

    /// Byte where glyph `i` starts, or the end of the text.
    size_t byteOf(size_t i) const
    {
        return i < clusters.length ? clusters[i] : text.length;
    }
}

/// One line of wrapped text: glyphs `[first, last)` of a run. `ShapedRun.place` makes it.
struct Line
{
    size_t first;  /// index of the first glyph in the run
    size_t last;   /// index one past the last glyph in the run
    float x0 = 0;  /// run x of the first glyph, subtract to start the line at zero
    float width = 0; /// advance of the line without trailing spaces
    bool rtl;      /// its paragraph runs right to left, so it starts at the right
    float[] lefts; /// left edge of each glyph from the left end, spaces ending a right to left line are below 0.
                   /// Empty when the run has no right to left text.
    ubyte[] levels; /// bidi level of each glyph, odd for right to left, empty like `lefts`
}

/// Glyphs of a line that show in one piece, from its left end in physical pixels.
struct GlyphSpan
{
    size_t first; /// index of the first glyph in the run
    size_t last;  /// index one past the last one
    float left;   /// left end
    float right;  /// right end
}

/// Characters of a line that run one way, in logical pixels.
struct CharSpan
{
    size_t from;   /// first byte
    size_t to;     /// one past the last byte
    bool rtl;      /// runs right to left
    float left;    /// left end, from the left end of the line
    float[] edges; /// distance of each character's start from the side the text starts at, then of the end
}

/// Lines of `run` no wider than `maxWidth` physical pixels. A line breaks at `\n` or `\r\n`, after its last space, else
/// after its last `/`, `\`, `_` or `-`, else between two characters. A character with its accents stays whole, so a
/// single one wider than the width overflows. A space with an accent shows, so it starts the next line instead of
/// ending there. Spaces ending the text make no line of their own, unless `keepSpaces`, for a caret after them.
Line[] wrap(const ShapedRun run, float maxWidth, bool keepSpaces = false)
{
    Line[] lines;
    size_t n = run.glyphs.length;
    if (n == 0)
    {
        return [run.place(0, 0, 0)];
    }

    /// Run x where glyph `i` starts, or the run end.
    float startOf(size_t i)
    {
        return i < n ? run.pens[i] : run.width;
    }

    /// Character of glyph `i`, the first of its cluster.
    char charOf(size_t i)
    {
        uint c = run.clusters[i];
        return c < run.text.length ? run.text[c] : '\0';
    }

    /// True if glyph `i` is a space or tab with an accent on it.
    bool accented(size_t i)
    {
        size_t next = run.clusters[i] + 1;
        char c = charOf(i);
        return (c == ' ' || c == '\t') && next < run.text.length && run.text[next] >= 0x80
            && isMark(nextChar(run.text, next));
    }

    /// True if glyph `i` is a space without an accent.
    bool space(size_t i)
    {
        char c = charOf(i);
        return (c == ' ' || c == '\t') && accented(i) == false;
    }

    /// True if a line may break after glyph `i` when it has no space.
    bool separator(size_t i)
    {
        char c = charOf(i);
        return c == '/' || c == '\\' || c == '_' || c == '-';
    }

    /// True if glyph `i` starts a new cluster, so a line may start there.
    bool boundary(size_t i)
    {
        return run.clusters[i] != run.clusters[i - 1];
    }

    size_t stop = n; // end of the glyphs that can start a line
    while (keepSpaces == false && stop > 0 && space(stop - 1))
    {
        --stop;
    }

    size_t first;
    /// Ends the current line before glyph `end` and starts the next at `next`.
    void cut(size_t end, size_t next)
    {
        lines ~= run.place(first, end, startOf(end) - startOf(first));
        first = next;
    }

    size_t spaceEnd;  // where the line ends when it breaks at its last space
    size_t spaceNext; // first glyph of the line after that break
    size_t lastSep = size_t.max;
    bool soft; // the current line follows a break at a space
    foreach (size_t i; 0 .. stop)
    {
        if (charOf(i) == '\r' && i + 1 < n && charOf(i + 1) == '\n')
        {
            continue; // part of the break, takes no room
        }
        if (charOf(i) == '\n')
        {
            size_t end = i > first && charOf(i - 1) == '\r' ? i - 1 : i;
            while (end > first && space(end - 1))
            {
                --end;
            }
            // Spaces that did not fit before the break make no line of their own.
            if (soft && end == first)
            {
                first = i + 1;
            }
            else
            {
                cut(end, i + 1);
            }
            soft = false;
            continue;
        }
        if (space(i))
        {
            spaceEnd = i;
            spaceNext = i + 1;
        }
        else if (i > first && boundary(i) && accented(i))
        {
            spaceEnd = i;
            spaceNext = i;
        }
        while (i > first && startOf(i + 1) - startOf(first) > maxWidth)
        {
            if (spaceNext > first)
            {
                cut(spaceEnd, spaceNext);
                soft = true;
                continue;
            }
            if (lastSep != size_t.max && lastSep >= first && boundary(lastSep + 1))
            {
                cut(lastSep + 1, lastSep + 1);
                soft = false;
                continue;
            }
            size_t at = i;
            while (at > first && boundary(at) == false)
            {
                --at;
            }
            if (at == first)
            {
                break;
            }
            cut(at, at);
            soft = false;
        }
        if (separator(i))
        {
            lastSep = i;
        }
    }
    size_t end = n;
    while (end > first && space(end - 1))
    {
        --end;
    }
    size_t last = startOf(n) - startOf(first) > maxWidth ? stop : n;
    lines ~= run.place(first, last, startOf(end) - startOf(first));
    return lines;
}

/// `text` cut between graphemes with an ellipsis added to fit `maxW`, whole when it fits or `maxW` is 0.
/// Invalid UTF-8 in a cut text turns into U+FFFD.
string shorten(TextSystem t, FontKind font, float size, string text, float maxW,
    Features features = Features.none)
{
    if (maxW <= 0 || t.measure(font, size, text, features) <= maxW)
    {
        return text;
    }
    text = sanitize(text); // graphemeStride throws on invalid UTF-8
    size_t[] cuts;
    for (size_t i = 0; i < text.length; i += graphemeStride(text, i))
    {
        cuts ~= i;
    }
    size_t lo = 0;
    size_t hi = cuts.length - 1;
    while (lo < hi)
    {
        size_t mid = (lo + hi + 1) / 2;
        if (t.measure(font, size, text[0 .. cuts[mid]].stripRight ~ "…", features) <= maxW)
        {
            lo = mid;
        }
        else
        {
            hi = mid - 1;
        }
    }
    return text[0 .. cuts[lo]].stripRight ~ "…";
}

/// Atlas cache key: font, glyph and subpixel bin.
struct GlyphKey
{
    uint font;  /// `SizedFont.id` of the font
    uint glyph; /// glyph index
    ubyte bin;  /// horizontal offset in 1/subpixelBins of a pixel
}

/// Glyph bitmap placed in the atlas.
struct GlyphSlot
{
    short x;    /// left edge in the atlas, in texels
    short y;    /// top edge in the atlas, in texels
    short w;    /// bitmap width in texels, zero for blank glyphs
    short h;    /// bitmap height in texels
    short left; /// distance from the pen x to the left edge of the bitmap
    short top;  /// distance from the baseline up to the top edge of the bitmap
    bool color; /// texels in `GlyphAtlas.colors` hold the glyph's own colors, drawn with a white vertex color
}

/// Free space of shelf packing: bitmaps left to right in rows, a new row below when one is full.
private struct Shelves
{
    int x; /// next free x on the current shelf
    int y; /// top of the current shelf
    int h; /// height of the current shelf

    /// Moves to a new shelf when `w` texels and a gap no longer fit in `width`.
    void wrap(int w, int width)
    {
        if (x + w + 1 > width)
        {
            y += h;
            x = 0;
            h = 0;
        }
    }

    /// Bottom of a `bh` texels tall bitmap on the current shelf, gap included.
    int bottom(int bh) const
    {
        return y + bh + 1;
    }

    /// Takes a `w` by `bh` spot on the current shelf, returning its top left in `px`, `py`.
    void take(int w, int bh, out int px, out int py)
    {
        px = x;
        py = y;
        x += w + 1;
        h = max(h, bh + 1);
    }
}

/// Glyph coverage, one byte per texel: a white block for untextured shapes, then glyphs packed in shelves.
/// Renderers read a texel `c` as premultiplied white `(c, c, c, c)`. Color glyphs go to `colors`, an RGBA image
/// made at the first one. Both grow by doubling their height, so texel coordinates stay valid until `clear`.
final class GlyphAtlas
{
    int width;            /// width in texels
    int height;           /// height in texels
    ubyte[] pixels;       /// coverage rows, top first
    Image colors;         /// premultiplied RGBA texels of color glyphs, `width` across, or null before the first
    int dirtyTop = int.max; /// first row of `pixels` changed this frame, see `endFrame`
    int dirtyBottom;      /// one past the last row changed this frame
    bool full;            /// true when out of space, cleared before the next frame
    uint generation;      /// bumped by `clear`, meshes made before hold stale texel coordinates
    ulong frames;         /// frames ended so far, see `changedRows`
    enum int maxHeight = 4096; /// tallest either part grows, in texels
    enum int colorHeight = 64; /// height of `colors` when made, in texels

    private GlyphSlot[GlyphKey] slots; /// placed glyphs
    private Shelves shelves;      /// free space in `pixels`
    private Shelves colorShelves; /// free space in `colors`
    private ulong[] rowFrame; /// per row of `pixels`, the value of `frames` when it last changed

    /// Creates an empty atlas `width` texels wide.
    this(int width = 1024, int height = 256)
    {
        this.width = width;
        this.height = height;
        clear();
    }

    /// Drops every glyph and keeps the white block.
    void clear()
    {
        ++generation;
        if (pixels.length == width * height)
        {
            pixels[] = 0;
        }
        else
        {
            pixels = new ubyte[width * height];
            rowFrame = new ulong[height];
        }
        rowFrame[] = frames;
        slots = null;
        colors = null;
        foreach (int y; 0 .. 4)
        {
            pixels[y * width .. y * width + 4] = 0xff;
        }
        shelves = Shelves(5, 0, 5);
        colorShelves = Shelves.init;
        full = false;
        dirtyTop = 0;
        dirtyBottom = height;
    }

    /// Texel center of the white block, the UV of untextured vertices.
    static float whiteUV()
    {
        return 2;
    }

    /// Slot of `key`, or null if not placed yet.
    GlyphSlot* find(GlyphKey key)
    {
        return key in slots;
    }

    /// Places a `w` by `h` coverage bitmap with `pitch` bytes per row. Null when out of space.
    GlyphSlot* place(GlyphKey key, int w, int h, int pitch, const(ubyte)* src, int left, int top,
        const ref ubyte[256] curve)
    {
        GlyphSlot* s = reserve(key, w, h, left, top, false);
        if (s is null || s.w == 0)
        {
            return s;
        }
        foreach (int row; 0 .. h)
        {
            const(ubyte)* line = src + row * pitch;
            size_t at = cast(size_t)(s.y + row) * width + s.x;
            foreach (int col; 0 .. w)
            {
                pixels[at + col] = curve[line[col]];
            }
        }
        return s;
    }

    /// Places a `w` by `h` premultiplied RGBA bitmap with packed rows in `colors`. Null when out of space.
    GlyphSlot* placeColor(GlyphKey key, int w, int h, const(ubyte)[] rgba, int left, int top)
    {
        GlyphSlot* s = reserve(key, w, h, left, top, true);
        if (s is null || s.w == 0)
        {
            return s;
        }
        foreach (int row; 0 .. h)
        {
            size_t at = (cast(size_t)(s.y + row) * width + s.x) * 4;
            colors.pixels[at .. at + w * 4] = rgba[row * w * 4 .. (row + 1) * w * 4];
        }
        colors.changed(Rect(s.x, s.y, w, h));
        return s;
    }

    /// Slot for a `w` by `h` bitmap on the shelves of `pixels` or `colors`, marked dirty. Blank when wider than
    /// the atlas, null when out of space.
    private GlyphSlot* reserve(GlyphKey key, int w, int h, int left, int top, bool color)
    {
        if (w == 0 || h == 0 || w + 1 > width)
        {
            slots[key] = GlyphSlot(0, 0, 0, 0, cast(short) left, cast(short) top, color);
            return key in slots;
        }
        Shelves* sh = color ? &colorShelves : &shelves;
        sh.wrap(w, width);
        int limit = color ? (colors is null ? 0 : colors.height) : height;
        while (sh.bottom(h) > limit)
        {
            if (limit >= maxHeight)
            {
                full = true;
                return null;
            }
            if (color)
            {
                growColors();
                limit = colors.height;
            }
            else
            {
                grow();
                limit = height;
            }
        }
        int x;
        int y;
        sh.take(w, h, x, y);
        if (color == false)
        {
            dirtyTop = min(dirtyTop, y);
            dirtyBottom = max(dirtyBottom, y + h);
            rowFrame[y .. y + h] = frames;
        }
        slots[key] = GlyphSlot(cast(short) x, cast(short) y, cast(short) w, cast(short) h,
            cast(short) left, cast(short) top, color);
        return key in slots;
    }

    /// Doubles the height of `pixels`, keeping texel coordinates.
    private void grow()
    {
        height *= 2;
        pixels.length = width * height;
        size_t old = rowFrame.length;
        rowFrame.length = height;
        rowFrame[old .. $] = frames;
    }

    /// Makes `colors`, or replaces it with a copy twice as tall. Meshes drawing the old one stay valid.
    private void growColors()
    {
        Image bigger = new Image(width, colors is null ? colorHeight : colors.height * 2);
        if (colors !is null)
        {
            bigger.pixels[0 .. colors.pixels.length] = colors.pixels;
        }
        colors = bigger;
    }

    /// Rows changed this frame as `[top, bottom)`, empty when clean. Every renderer drawing this frame reads them.
    void dirtyRows(out int top, out int bottom) const
    {
        top = dirtyTop == int.max ? 0 : dirtyTop;
        bottom = dirtyTop == int.max ? 0 : dirtyBottom;
    }

    /// Rows changed since frame `since` of `frames`, this one included, as `[top, bottom)`, empty when clean. For a
    /// renderer that skips frames, such as one of a window drawn less often.
    void changedRows(ulong since, out int top, out int bottom) const
    {
        top = height;
        foreach (int y; 0 .. height)
        {
            if (rowFrame[y] >= since)
            {
                top = min(top, y);
                bottom = y + 1;
            }
        }
        if (bottom == 0)
        {
            top = 0;
        }
    }

    /// Starts a frame with no changed rows, once every renderer drew.
    void endFrame()
    {
        ++frames;
        dirtyTop = int.max;
        dirtyBottom = 0;
    }
}

/// Cache key of a shaped string.
private struct RunKey
{
    FontKind kind; /// slot
    uint size64;   /// logical size times 64
    Features features; /// OpenType features
    const(char)[] text; /// text shaped, the run's own copy once stored
}

/// Cached run and the frame it was last used in.
private struct CachedRun
{
    ShapedRun run; /// shaped text
    ulong used;    /// frame counter at last use
}

/// Atlas slot found lately, for the lookup cache of `TextSystem.glyph`.
private struct RecentGlyph
{
    GlyphKey key;    /// font, glyph and bin
    GlyphSlot* slot; /// placed glyph, null for an empty entry
}

/// Slots of the strong and italic faces of a font, 0 for none, see `TextSystem.setFaces`.
private struct Faces
{
    FontKind strong;       /// heavier
    FontKind italic;       /// slanted
    FontKind strongItalic; /// both
}

/// Fonts added past the fixed slots, shared by the text systems of an app so a slot names one font in each.
private final class AddedFonts
{
    FontFile[] files; /// font of slot `FontKind.max + 1 + i`, as given
    Faces[FontKind] faces; /// other faces of a slot's font
}

/// Bytes `from .. to` of a text in a font of their own, for `TextSystem.shapeMixed`.
struct FontSpan
{
    size_t from;   /// first byte
    size_t to;     /// one past the last byte
    FontKind font; /// slot
    float size;    /// logical size
}

/// Fonts, shaping cache and glyph atlas of one window.
final class TextSystem
{
    float ppp = 1;           /// physical pixels per logical pixel
    GlyphAtlas atlas;        /// glyph atlas shared by every run
    ulong frame;             /// frame counter for cache eviction
    size_t maxRuns = 8192;   /// cached runs past which the least recently used go, down to three quarters
    float contrast = 1.0;    /// coverage exponent, below 1 darkens thin text
    int rasterized;          /// glyphs rasterized so far

    private FT_Library lib;                 /// FreeType library
    private FontFile[FontKind.max + 1] files; /// font of each slot, its bytes loaded
    private AddedFonts added;               /// fonts of the slots past `mono`
    private FontFile[] fallbacks;           /// fallback fonts, tried in order
    private bool[] badFallback;             /// fallbacks that did not open
    private SizedFont[] sized;              /// every sized font, by id
    private SizedFont[ulong] bySize;        /// sized fonts by slot and size
    private CachedRun[RunKey] runs;         /// shaped strings
    private hb_buffer_t* buffer;            /// shaping buffer, reused
    private ubyte[256] curve;               /// coverage curve from `contrast`
    private RecentGlyph[1024] recent;       /// atlas lookups by a hash of their key, newest wins
    private uint recentGeneration;          /// atlas generation of `recent`

    /// Loads one font file per slot. `fallbacks` open when a character needs them, and bad ones are skipped.
    this(string[FontKind.max + 1] paths, string[] fallbacks = null)
    {
        FontFile[FontKind.max + 1] slots;
        foreach (size_t i, string p; paths)
        {
            slots[i] = FontFile(p);
        }
        FontFile[] more;
        foreach (string p; fallbacks)
        {
            more ~= FontFile(p);
        }
        this(slots, more);
    }

    /// Loads the font of each slot, by path or bytes. `fallbacks` open when a character needs them, and bad ones
    /// are skipped. Throws if a slot file cannot be read.
    this(FontFile[FontKind.max + 1] slots, FontFile[] fallbacks)
    {
        foreach (size_t i, FontFile f; slots)
        {
            files[i] = FontFile(f.path, f.bytes(), f.face);
        }
        this.fallbacks = fallbacks.dup;
        badFallback = new bool[fallbacks.length];
        added = new AddedFonts;
        enforce(FT_Init_FreeType(&lib) == 0, "FreeType init failed");
        buffer = hb_buffer_create();
        atlas = new GlyphAtlas;
        setContrast(contrast);
    }

    /// Frees fonts and the library.
    void dispose()
    {
        dropFonts();
        hb_buffer_destroy(buffer);
        FT_Done_FreeType(lib);
    }

    /// Sets the coverage exponent and clears the atlas.
    void setContrast(float c)
    {
        contrast = c;
        foreach (int i; 0 .. 256)
        {
            curve[i] = cast(ubyte) round(pow(i / 255.0, c) * 255);
        }
        atlas.clear();
    }

    /// Changes the scale. Every run and glyph is redone at the new size.
    void setScale(float scale)
    {
        if (scale == ppp)
        {
            return;
        }
        ppp = scale;
        dropFonts();
        runs = null;
        atlas.clear();
    }

    /// Replaces the font of slot `kind` with `f`, throwing if it cannot be read or FreeType cannot open it. Every
    /// run and glyph is redone.
    void setFont(FontKind kind, FontFile f)
    {
        FontFile loaded = FontFile(f.path, f.bytes(), f.face);
        FT_Face test;
        enforce(loaded.data.length > 0 && loaded.open(lib, test), "bad font file");
        FT_Done_Face(test);
        files[kind] = loaded;
        dropFonts();
        runs = null;
        atlas.clear();
    }

    /// Slot of font `f`, past the fixed ones, added on first use: `FontKind serif =
    /// tree.text.addFont(findFont("serif"))`. Text systems sharing fonts through `shareFonts` give the same slot.
    /// A font by path opens from its file when used, without reading it whole, and draws as `ui` if that fails
    /// later. Throws if FreeType cannot open it now.
    FontKind addFont(FontFile f)
    {
        foreach (size_t i, ref const FontFile a; added.files)
        {
            if (a.path == f.path && a.face == f.face && a.data is f.data)
            {
                return cast(FontKind)(FontKind.max + 1 + i);
            }
        }
        enforce(FontKind.max + 1 + added.files.length < slantBit, "too many fonts");
        FT_Face test;
        enforce((f.data.length > 0 || f.path.length > 0) && f.open(lib, test), "bad font file");
        FT_Done_Face(test);
        added.files ~= f;
        return cast(FontKind)(FontKind.max + added.files.length);
    }

    /// Sets the faces that strong and italic text in slot `kind` draws with, added like `addFont`:
    /// `setFaces(FontKind.ui, italic: FontFile("Inter-Italic.otf"))`. Ones left out are unset, see `faceOf`. Strong
    /// `ui` text draws as `uiStrong` without a face of its own. Throws if FreeType cannot open one, keeping the
    /// old ones.
    /// NOTE: `setFont` keeps the faces, so set them again for another family.
    void setFaces(FontKind kind, FontFile strong = FontFile.init, FontFile italic = FontFile.init,
        FontFile strongItalic = FontFile.init)
    {
        /// Slot of `f`, 0 for none.
        FontKind slot(FontFile f)
        {
            return f == FontFile.init ? FontKind.init : addFont(f);
        }

        added.faces[kind] = Faces(slot(strong), slot(italic), slot(strongItalic));
    }

    /// Slot for `kind` text when `strong` or `italic`, from `setFaces`. Without an italic face it is the upright one
    /// slanted, without a strong one the weight stays.
    FontKind faceOf(FontKind kind, bool strong, bool italic)
    {
        if (kind == FontKind.uiStrong)
        {
            kind = FontKind.ui;
            strong = true;
        }
        Faces f = added.faces.get(kind, Faces.init);
        if (kind == FontKind.ui && f.strong == FontKind.init)
        {
            f.strong = FontKind.uiStrong;
        }
        bool heavier = strong && f.strong != FontKind.init;
        FontKind upright = heavier ? f.strong : kind;
        if (italic == false)
        {
            return upright;
        }
        if (strong && f.strongItalic != FontKind.init)
        {
            return f.strongItalic;
        }
        return heavier == false && f.italic != FontKind.init ? f.italic : cast(FontKind)(upright | slantBit);
    }

    /// Shares the fonts added to `other` and those added later, dropping the ones added here.
    void shareFonts(TextSystem other)
    {
        added = other.added;
        dropFonts();
        runs = null;
        atlas.clear();
    }

    /// Frees every sized font.
    private void dropFonts()
    {
        foreach (SizedFont f; sized)
        {
            hb_font_destroy(f.hb);
            FT_Done_Face(f.face);
        }
        sized = null;
        bySize = null;
    }

    /// Font of each slot, its bytes loaded.
    FontFile[FontKind.max + 1] slotFonts() const
    {
        return files;
    }

    /// Font of `kind` at logical `size` and the current scale.
    SizedFont font(FontKind kind, float size)
    {
        return face(kind & ~slantBit, size, (kind & slantBit) != 0);
    }

    /// Fallback `i` at logical `size`, `slanted` or not, or null when its file does not open.
    private SizedFont fallback(size_t i, float size, bool slanted)
    {
        if (badFallback[i])
        {
            return null;
        }
        SizedFont f = face(fallbackBase + i, size, slanted);
        badFallback[i] = f is null;
        return f;
    }

    /// Font file `file`, a slot or a fallback from `fallbackBase`, at logical `size`, `slanted` unless it has color
    /// glyphs. Null when a fallback does not open.
    private SizedFont face(size_t file, float size, bool slanted)
    {
        uint px64 = cast(uint) round(size * ppp * 64);
        ulong key = (cast(ulong) slanted << 63) | (cast(ulong) file << 32) | px64;
        if (SizedFont* f = key in bySize)
        {
            return *f;
        }
        SizedFont f = new SizedFont;
        f.file = file;
        f.px = px64 / 64.0f;
        if (file <= FontKind.max)
        {
            enforce(files[file].open(lib, f.face), "bad font file");
        }
        else if (file < fallbackBase)
        {
            // NOTE: a file that stops opening, such as one deleted or moved, draws as `ui`.
            if (added.files[file - FontKind.max - 1].open(lib, f.face) == false)
            {
                enforce(files[FontKind.ui].open(lib, f.face), "bad font file");
            }
        }
        else if (fallbacks[file - fallbackBase].open(lib, f.face) == false)
        {
            return null;
        }
        f.id = cast(uint) sized.length;
        f.color = (f.face.face_flags & FT_FACE_FLAG_COLOR) != 0;
        f.slanted = slanted && f.color == false;
        if ((f.face.face_flags & FT_FACE_FLAG_SCALABLE) == 0 && f.face.num_fixed_sizes > 0)
        {
            // HarfBuzz reads advances from the font tables, FreeType only knows the strike size.
            int strike = nearestStrike(f.face, px64);
            FT_Select_Size(f.face, strike);
            f.strikeScale = px64 / cast(float) f.face.available_sizes[strike].y_ppem;
            hb_face_t* hf = hb_ft_face_create_referenced(f.face);
            f.hb = hb_font_create(hf);
            hb_face_destroy(hf);
            hb_font_set_scale(f.hb, px64, px64);
        }
        else
        {
            FT_Set_Char_Size(f.face, 0, px64, 72, 72);
            f.hb = hb_ft_font_create_referenced(f.face);
        }
        float scale = f.px / f.face.units_per_EM;
        f.ascent = f.face.ascender * scale;
        f.descent = -f.face.descender * scale;
        f.lineGap = max(0f, f.face.height * scale - f.ascent - f.descent);
        sized ~= f;
        bySize[key] = f;
        return f;
    }

    /// True if the font of `kind` has a glyph for every character of `text`, without fallbacks.
    bool covers(FontKind kind, string text)
    {
        SizedFont f = font(kind, 16);
        for (size_t i; i < text.length;)
        {
            if (FT_Get_Char_Index(f.face, nextChar(text, i)) == 0)
            {
                return false;
            }
        }
        return true;
    }

    /// Line height of `kind` at logical `size`, in logical pixels.
    float lineHeight(FontKind kind, float size)
    {
        SizedFont f = font(kind, size);
        return ceil(f.ascent + f.descent) / ppp;
    }

    /// Distance from the line top to the baseline, in logical pixels.
    float ascent(FontKind kind, float size)
    {
        SizedFont f = font(kind, size);
        return f.ascent / ppp;
    }

    /// `text` shaped with `kind` at logical `size` and `features`, from the cache when possible.
    ShapedRun shape(FontKind kind, float size, const(char)[] text, Features features = Features.none)
    {
        RunKey key = RunKey(kind, cast(uint) round(size * 64), features, text);
        if (CachedRun* hit = key in runs)
        {
            hit.used = frame;
            return hit.run;
        }
        ShapedRun r = new ShapedRun;
        r.text = text.idup;
        r.font = font(kind, size);
        r.space = spaceFor(kind, size, r.text);
        r.bidi = resolveBidi(r.text);
        shapeRange(r, r.font, size, 0, r.text.length, features);
        r.whole = r.place(0, r.glyphs.length, r.width);
        runs[RunKey(kind, key.size64, features, r.text)] = CachedRun(r, frame);
        return r;
    }

    /// `text` shaped as one run with `kind` at logical `size`, and with their own fonts in `spans`, which are
    /// ordered and do not overlap. Carets and wrapping work across them. Tab stops are `tab` spaces of `kind`
    /// apart. Not cached.
    ShapedRun shapeMixed(FontKind kind, float size, const(char)[] text, const(FontSpan)[] spans,
        Features features = Features.none, size_t tab = tabColumns)
    {
        ShapedRun r = new ShapedRun;
        r.text = text.idup;
        r.font = font(kind, size);
        r.space = spaceFor(kind, size, r.text);
        r.bidi = resolveBidi(r.text);
        r.tab = max(1, tab);
        /// Byte `b`, or the start of the character it is inside of.
        size_t whole(size_t b)
        {
            b = min(b, r.text.length);
            while (b > 0 && b < r.text.length && (r.text[b] & 0xC0) == 0x80)
            {
                --b;
            }
            return b;
        }

        size_t at;
        foreach (ref const FontSpan s; spans)
        {
            size_t from = max(at, whole(s.from));
            size_t to = whole(s.to);
            if (to <= from)
            {
                continue;
            }
            shapeRange(r, r.font, size, at, from, features);
            shapeRange(r, font(s.font, s.size), s.size, from, to, features);
            at = to;
        }
        shapeRange(r, r.font, size, at, r.text.length, features);
        r.whole = r.place(0, r.glyphs.length, r.width);
        return r;
    }

    /// Physical width of a space of `kind` for the tab stops of `text`, or 0 if it has no tab.
    private float spaceFor(FontKind kind, float size, string text)
    {
        return text.indexOf('\t') < 0 ? 0 : shape(kind, size, " ").width;
    }

    /// Logical width of `text`.
    float measure(FontKind kind, float size, const(char)[] text, Features features = Features.none)
    {
        return shape(kind, size, text, features).width / ppp;
    }

    /// Shapes bytes `from .. to` of `r.text` with `f`, at logical `size`, and its fallbacks, with `features`, and
    /// appends the glyphs to `r`. In a text with levels, they and scripts are shaped apart.
    private void shapeRange(ShapedRun r, SizedFont f, float size, size_t from, size_t to, Features features)
    {
        if (from >= to)
        {
            return;
        }
        SizedFont current;
        uint script = commonScript;
        size_t start = from;
        size_t i = from;
        while (i < to)
        {
            size_t at = i;
            dchar c = nextChar(r.text, i);
            size_t j = i;
            dchar next = j < r.text.length ? nextChar(r.text, j) : 0;
            SizedFont want = fontFor(c, next, f, current, size);
            bool cut = current !is null && want !is current;
            cut |= at > start && r.text[at - 1] == '\n' && isMark(c); // else its cluster is the line break's
            if (r.bidi.levels.length > 0)
            {
                uint own = hb_unicode_script(hb_unicode_funcs_get_default(), c);
                bool neutral = own == commonScript || own == inheritedScript;
                cut |= r.bidi.levels[at] != r.bidi.levels[start]
                    || (neutral == false && script != commonScript && own != script);
                script = neutral == false ? own : cut ? commonScript : script;
            }
            if (cut)
            {
                shapePart(r, current, start, at, features);
                start = at;
            }
            current = want;
        }
        shapePart(r, current, start, to, features);
    }

    /// Font for `c` followed by `next`: `current` for marks and joiners after it, a color fallback for emoji,
    /// then `f`, then the first fallback having it, then `f` for its missing glyph.
    private SizedFont fontFor(dchar c, dchar next, SizedFont f, SizedFont current, float size)
    {
        bool joins = isMark(c) || c == 0x200C || c == 0x200D || (c >= 0xFE00 && c <= 0xFE0F)
            || (c >= 0xE0020 && c <= 0xE007F) || (c >= 0xE0100 && c <= 0xE01EF);
        if (current !is null && joins)
        {
            return current;
        }
        if (isBidiControl(c))
        {
            return current !is null ? current : f; // never drawn
        }
        if (next != 0xFE0E && (next == 0xFE0F || isEmoji(c)))
        {
            foreach (size_t i; 0 .. fallbacks.length)
            {
                SizedFont g = fallback(i, size, f.slanted);
                if (g !is null && g.color && FT_Get_Char_Index(g.face, c) != 0)
                {
                    return g;
                }
            }
        }
        if (c < 0x80 || fallbacks.length == 0 || FT_Get_Char_Index(f.face, c) != 0)
        {
            return f;
        }
        foreach (size_t i; 0 .. fallbacks.length)
        {
            SizedFont g = fallback(i, size, f.slanted);
            if (g !is null && FT_Get_Char_Index(g.face, c) != 0)
            {
                return g;
            }
        }
        return f;
    }

    /// Shapes bytes `[start, end)` of `r.text`, all at one level, with `f` and appends the glyphs to `r` in text
    /// order, with the rest of the text as context and `features` unless `f` has color glyphs. Fills `r.faces` once a
    /// part uses a font other than `r.font`. A tab is a space reaching to the next tab stop.
    private void shapePart(ShapedRun r, SizedFont f, size_t start, size_t end, Features features)
    {
        hb_buffer_clear_contents(buffer);
        hb_buffer_add_utf8(buffer, r.text.ptr, cast(int) r.text.length, cast(uint) start, cast(int)(end - start));
        bool rtl = r.bidi.levels.length > 0 && r.bidi.levels[start] % 2 == 1;
        hb_buffer_set_direction(buffer, rtl ? HB_DIRECTION_RTL : HB_DIRECTION_LTR);
        hb_buffer_guess_segment_properties(buffer);
        hb_feature_t[maxFeatures] buf;
        hb_feature_t[] list = f.color ? null : hbFeatures(features, buf);
        hb_shape(f.hb, buffer, list.ptr, cast(uint) list.length);
        uint n;
        hb_glyph_info_t* infos = hb_buffer_get_glyph_infos(buffer, &n);
        hb_glyph_position_t* pos = hb_buffer_get_glyph_positions(buffer, &n);
        size_t old = r.glyphs.length;
        if (old == 0)
        {
            // One block per element type. A later part copies its arrays out when it grows them.
            uint[] ints = uninitializedArray!(uint[])(2 * n);
            float[] floats = uninitializedArray!(float[])(3 * n);
            r.glyphs = ints[0 .. n];
            r.clusters = ints[n .. $];
            r.pens = floats[0 .. n];
            r.xs = floats[n .. 2 * n];
            r.ys = floats[2 * n .. $];
        }
        else
        {
            r.glyphs.length = old + n;
            r.clusters.length = old + n;
            r.pens.length = old + n;
            r.xs.length = old + n;
            r.ys.length = old + n;
        }
        if (f !is r.font || r.faces.length > 0)
        {
            size_t had = r.faces.length;
            r.faces.length = old + n;
            r.faces[had .. old] = r.font;
            r.faces[old .. $] = f;
        }
        float pen = r.width;
        foreach (uint nth; 0 .. n)
        {
            size_t k = old + nth;
            uint i = rtl ? n - 1 - nth : nth; // HarfBuzz gives the left one first
            r.glyphs[k] = infos[i].codepoint;
            r.clusters[k] = infos[i].cluster;
            r.pens[k] = pen;
            r.xs[k] = pen + pos[i].x_offset / 64.0f;
            r.ys[k] = -pos[i].y_offset / 64.0f;
            pen += pos[i].x_advance / 64.0f;
            if (r.space == 0 || (nth > 0 && r.clusters[k] == r.clusters[k - 1]))
            {
                continue;
            }
            char c = r.text[infos[i].cluster];
            if (c == '\n')
            {
                r.lineStart = pen;
            }
            else if (c == '\t')
            {
                r.glyphs[k] = FT_Get_Char_Index(f.face, ' ');
                // A stop closer than half a space is skipped, so a tab always shows.
                float stop = r.space * r.tab;
                pen = r.lineStart + (floor((r.pens[k] - r.lineStart + r.space / 2) / stop) + 1) * stop;
            }
        }
        r.width = pen;
    }

    /// Atlas slot of glyph `glyph` of `f` at subpixel `bin`, rasterized on first use. Null when the atlas is full.
    GlyphSlot* glyph(SizedFont f, uint glyph, ubyte bin)
    {
        if (f.color)
        {
            bin = 0;
        }
        GlyphKey key = GlyphKey(f.id, glyph, bin);
        if (recentGeneration != atlas.generation)
        {
            recent[] = RecentGlyph.init;
            recentGeneration = atlas.generation;
        }
        RecentGlyph* r = &recent[((f.id * 0x9E3779B1u) ^ (glyph * subpixelBins + bin)) & (recent.length - 1)];
        if (r.slot !is null && r.key == key)
        {
            return r.slot;
        }
        GlyphSlot* s = atlas.find(key);
        if (s is null)
        {
            s = rasterize(f, key);
        }
        if (s !is null)
        {
            *r = RecentGlyph(key, s);
        }
        return s;
    }

    /// Rasterizes the glyph of `key` in `f` into the atlas. Null when the atlas is full.
    private GlyphSlot* rasterize(SizedFont f, GlyphKey key)
    {
        if (f.color)
        {
            return rasterizeColor(f, key);
        }
        uint glyph = key.glyph;
        ubyte bin = key.bin;
        FT_Vector delta = FT_Vector(bin * 64 / subpixelBins, 0);
        FT_Matrix shear = FT_Matrix(0x10000, slantShear, 0, 0x10000);
        FT_Set_Transform(f.face, f.slanted ? &shear : null, &delta);
        scope (exit)
        {
            FT_Set_Transform(f.face, null, null);
        }
        // NOTE: Windows fonts such as Calibri and MS Gothic carry 1-bit bitmaps for small sizes
        if (FT_Load_Glyph(f.face, glyph, FT_LOAD_TARGET_LIGHT | FT_LOAD_NO_BITMAP) != 0
            || FT_Render_Glyph(f.face.glyph, FT_RENDER_MODE_LIGHT) != 0)
        {
            return atlas.place(key, 0, 0, 0, null, 0, 0, curve);
        }
        FT_GlyphSlot g = f.face.glyph;
        ++rasterized;
        if (g.bitmap.pixel_mode != FT_PIXEL_MODE_GRAY)
        {
            return atlas.place(key, 0, 0, 0, null, 0, 0, curve);
        }
        return atlas.place(key, g.bitmap.width, g.bitmap.rows, g.bitmap.pitch, g.bitmap.buffer,
            g.bitmap_left, g.bitmap_top, curve);
    }

    /// Rasterizes the glyph of `key` in color font `f` at whole pixels, bitmap strikes scaled to `f.px`. Glyphs
    /// without color take the text color. Null when the atlas is full.
    private GlyphSlot* rasterizeColor(SizedFont f, GlyphKey key)
    {
        if (FT_Load_Glyph(f.face, key.glyph, FT_LOAD_COLOR) != 0
            || FT_Render_Glyph(f.face.glyph, FT_RENDER_MODE_NORMAL) != 0)
        {
            return atlas.place(key, 0, 0, 0, null, 0, 0, curve);
        }
        FT_GlyphSlot g = f.face.glyph;
        ++rasterized;
        if (g.bitmap.pixel_mode == FT_PIXEL_MODE_GRAY && f.strikeScale == 1)
        {
            return atlas.place(key, g.bitmap.width, g.bitmap.rows, g.bitmap.pitch, g.bitmap.buffer,
                g.bitmap_left, g.bitmap_top, curve);
        }
        if (g.bitmap.pixel_mode != FT_PIXEL_MODE_BGRA || g.bitmap.width == 0 || g.bitmap.rows == 0)
        {
            return atlas.place(key, 0, 0, 0, null, 0, 0, curve);
        }
        int w;
        int h;
        ubyte[] rgba = scaledRGBA(g.bitmap, f.strikeScale, w, h);
        return atlas.placeColor(key, w, h, rgba, cast(int) round(g.bitmap_left * f.strikeScale),
            cast(int) round(g.bitmap_top * f.strikeScale));
    }

    /// Ends a frame once every renderer drew: resets the changed atlas rows, clears a full atlas and drops runs
    /// unused for `keep` frames or past `maxRuns`.
    void endFrame(ulong keep = 600)
    {
        ++frame;
        atlas.endFrame();
        if (atlas.full)
        {
            atlas.clear();
        }
        if (runs.length > maxRuns)
        {
            trimRuns(runs.length - maxRuns * 3 / 4);
        }
        if (frame % 128 != 0)
        {
            return;
        }
        RunKey[] old;
        foreach (ref const RunKey k, ref CachedRun c; runs)
        {
            if (frame - c.used > keep)
            {
                old ~= k;
            }
        }
        foreach (RunKey k; old)
        {
            runs.remove(k);
        }
    }

    /// Drop the `drop` least recently used runs.
    private void trimRuns(size_t drop)
    {
        import std.algorithm.sorting : topN;

        ulong[] used = uninitializedArray!(ulong[])(runs.length);
        size_t i;
        foreach (ref const CachedRun c; runs)
        {
            used[i++] = c.used;
        }
        topN(used, drop - 1);
        ulong cutoff = used[drop - 1];
        size_t ties;   // runs last used at `cutoff` that go too
        foreach (ulong u; used[0 .. drop])
        {
            if (u == cutoff)
            {
                ++ties;
            }
        }
        RunKey[] old;
        old.reserve(drop);
        foreach (ref const RunKey k, ref CachedRun c; runs)
        {
            if (c.used < cutoff)
            {
                old ~= k;
            }
            else if (c.used == cutoff && ties > 0)
            {
                old ~= k;
                --ties;
            }
        }
        foreach (RunKey k; old)
        {
            runs.remove(k);
        }
    }

    /// Number of cached runs.
    size_t cachedRuns() const
    {
        return runs.length;
    }
}

/// Index of the smallest strike of `face` at least `px64` (26.6) tall, else the tallest.
private int nearestStrike(FT_Face face, uint px64)
{
    int best = -1;
    int tallest;
    foreach (int i; 0 .. face.num_fixed_sizes)
    {
        FT_Pos ppem = face.available_sizes[i].y_ppem;
        if (ppem >= px64 && (best < 0 || ppem < face.available_sizes[best].y_ppem))
        {
            best = i;
        }
        if (ppem > face.available_sizes[tallest].y_ppem)
        {
            tallest = i;
        }
    }
    return best < 0 ? tallest : best;
}

/// Premultiplied RGBA of BGRA bitmap `b` scaled by `s` with a box filter, `w` by `h` pixels.
private ubyte[] scaledRGBA(const ref FT_Bitmap b, float s, out int w, out int h)
{
    int sw = b.width;
    int sh = b.rows;
    w = max(1, cast(int) round(sw * s));
    h = max(1, cast(int) round(sh * s));
    ubyte[] o = new ubyte[w * h * 4];
    float fx = cast(float) sw / w;
    float fy = cast(float) sh / h;
    foreach (int y; 0 .. h)
    {
        float y0 = y * fy;
        float y1 = y0 + fy;
        foreach (int x; 0 .. w)
        {
            float x0 = x * fx;
            float x1 = x0 + fx;
            float[4] sum = 0;
            for (int sy = cast(int) y0; sy < y1 && sy < sh; ++sy)
            {
                float wy = min(y1, sy + 1) - max(y0, sy);
                const(ubyte)* row = b.buffer + sy * b.pitch;
                for (int sx = cast(int) x0; sx < x1 && sx < sw; ++sx)
                {
                    float wt = wy * (min(x1, sx + 1) - max(x0, sx));
                    const(ubyte)* p = row + sx * 4;
                    sum[0] += p[2] * wt;
                    sum[1] += p[1] * wt;
                    sum[2] += p[0] * wt;
                    sum[3] += p[3] * wt;
                }
            }
            foreach (size_t k; 0 .. 4)
            {
                o[(y * w + x) * 4 + k] = cast(ubyte) min(255f, round(sum[k] / (fx * fy)));
            }
        }
    }
    return o;
}

/// True if `c` shows as an emoji without a variation selector: Unicode's Emoji_Presentation in the BMP, and
/// the pictograph and regional indicator blocks.
private bool isEmoji(dchar c)
{
    static immutable dchar[2][] bmp = [[0x231A, 0x231B], [0x23E9, 0x23EC], [0x23F0, 0x23F0], [0x23F3, 0x23F3],
        [0x25FD, 0x25FE], [0x2614, 0x2615], [0x2648, 0x2653], [0x267F, 0x267F], [0x2693, 0x2693],
        [0x26A1, 0x26A1], [0x26AA, 0x26AB], [0x26BD, 0x26BE], [0x26C4, 0x26C5], [0x26CE, 0x26CE],
        [0x26D4, 0x26D4], [0x26EA, 0x26EA], [0x26F2, 0x26F3], [0x26F5, 0x26F5], [0x26FA, 0x26FA],
        [0x26FD, 0x26FD], [0x2705, 0x2705], [0x270A, 0x270B], [0x2728, 0x2728], [0x274C, 0x274C],
        [0x274E, 0x274E], [0x2753, 0x2755], [0x2757, 0x2757], [0x2795, 0x2797], [0x27B0, 0x27B0],
        [0x27BF, 0x27BF], [0x2B1B, 0x2B1C], [0x2B50, 0x2B50], [0x2B55, 0x2B55]];
    if (c < 0x231A)
    {
        return false;
    }
    if (c >= 0x1F000)
    {
        return c == 0x1F004 || c == 0x1F0CF || c == 0x1F18E || (c >= 0x1F191 && c <= 0x1F19A)
            || (c >= 0x1F1E6 && c <= 0x1F1FF) || (c >= 0x1F300 && c <= 0x1FAFF);
    }
    foreach (ref const dchar[2] r; bmp)
    {
        if (c >= r[0] && c <= r[1])
        {
            return true;
        }
    }
    return false;
}

/// Glyph key bin and whole pixel pen for a glyph drawn at physical `x`.
ubyte subpixel(float x, out int penX)
{
    float whole = floor(x);
    int b = cast(int) round((x - whole) * subpixelBins);
    if (b == subpixelBins)
    {
        b = 0;
        whole += 1;
    }
    penX = cast(int) whole;
    return cast(ubyte) b;
}

version (unittest)
{
    /// Text system over the fonts in `fonts/`, for tests run from the repo root.
    TextSystem testText()
    {
        return new TextSystem(["fonts/Inter-Regular.otf", "fonts/Inter-SemiBold.otf",
            "fonts/JetBrainsMono-Regular.ttf"]);
    }

    /// Text system over `fonts/` with the emoji subset as its one fallback.
    TextSystem testEmojiText()
    {
        return new TextSystem(["fonts/Inter-Regular.otf", "fonts/Inter-SemiBold.otf",
            "fonts/JetBrainsMono-Regular.ttf"], ["fonts/NotoColorEmoji-Subset.ttf"]);
    }
}

// Font files by path are mapped once and read the same as from disk, and an empty file gives no bytes.
unittest
{
    import std.file : read, remove, write;

    immutable(ubyte)[] a = FontFile("fonts/Inter-Regular.otf").bytes();
    assert(a == read("fonts/Inter-Regular.otf"));
    assert(FontFile("./fonts/Inter-Regular.otf").bytes().ptr is a.ptr, "one mapping per file");
    write("empty-font.bin", "");
    scope (exit)
    {
        remove("empty-font.bin");
    }
    assert(FontFile("empty-font.bin").bytes().length == 0);
}

// Shaping: mono advances are equal, proportional ones are not, and scale multiplies widths.
unittest
{
    TextSystem t = testText();
    scope (exit)
    {
        t.dispose();
    }
    ShapedRun mono = t.shape(FontKind.mono, 13, "0x0040_1000");
    assert(mono.glyphs.length == 11);
    float adv = mono.xs[1] - mono.xs[0];
    assert(adv > 7 && adv < 8.5, format("%s", adv));
    assert(mono.width == adv * 11);
    float ui = t.measure(FontKind.ui, 13, "illegal");
    float wide = t.measure(FontKind.ui, 13, "MMMMMMM");
    assert(wide > ui * 1.5);
    assert(t.shape(FontKind.mono, 13, "0x0040_1000") is mono, "cached");

    t.setScale(2);
    assert(t.cachedRuns == 0);
    ShapedRun big = t.shape(FontKind.mono, 13, "0x0040_1000");
    assert(big.width > mono.width * 1.99 && big.width < mono.width * 2.01);
    assert(t.measure(FontKind.mono, 13, "0x0040_1000") == big.width / 2, "logical width");
}

// Run cache: past `maxRuns` the least recently used go, and a key never points at the caller's buffer.
unittest
{
    TextSystem t = testText();
    scope (exit)
    {
        t.dispose();
    }
    t.maxRuns = 8;
    ShapedRun kept = t.shape(FontKind.mono, 13, "kept");
    ShapedRun[] numbers;
    foreach (int i; 0 .. 8)
    {
        t.endFrame();
        numbers ~= t.shape(FontKind.mono, 13, format("%d", i));
        t.shape(FontKind.mono, 13, "kept");
    }
    t.endFrame();
    assert(t.cachedRuns == 6);
    assert(t.shape(FontKind.mono, 13, "kept") is kept);
    assert(t.shape(FontKind.mono, 13, "2") !is numbers[2], "oldest three dropped");
    assert(t.shape(FontKind.mono, 13, "3") is numbers[3]);

    char[5] buf = "stack";
    ShapedRun stack = t.shape(FontKind.mono, 13, buf[]);
    buf = "other";
    assert(stack.text == "stack");
    assert(t.shape(FontKind.mono, 13, "stack") is stack);
}

// Carets map byte offsets to pen x and back.
unittest
{
    TextSystem t = testText();
    scope (exit)
    {
        t.dispose();
    }
    ShapedRun r = t.shape(FontKind.mono, 13, "abcd");
    float adv = r.width / 4;
    assert(r.caretX(0) == 0);
    assert(r.caretX(2) == adv * 2);
    assert(r.caretX(4) == r.width);
    assert(r.indexAt(adv * 1.4) == 1);
    assert(r.indexAt(adv * 1.6) == 2);
    assert(r.indexAt(1000) == 4);
}

// Right to left text: glyphs stay in text order but show from the right, carets and presses agree on where, and a range
// over a change of direction has two parts.
unittest
{
    TextSystem t = testText();
    scope (exit)
    {
        t.dispose();
    }
    // no Hebrew in the font, but its boxes are as wide as every glyph
    ShapedRun r = t.shape(FontKind.mono, 13, "ab אבג cd");
    float adv = r.width / 9;
    /// Rounded column of `x`.
    int col(float x)
    {
        return cast(int) round(x / adv);
    }

    assert(r.clusters == [0, 1, 2, 3, 5, 7, 9, 10, 11]);
    assert(r.whole.rtl == false && r.whole.levels == [0, 0, 0, 1, 1, 1, 0, 0, 0]);
    assert(col(r.whole.lefts[3]) == 5 && col(r.whole.lefts[5]) == 3 && col(r.whole.lefts[6]) == 6);
    assert(col(r.caretX(2)) == 2 && col(r.caretX(3)) == 6 && col(r.caretX(5)) == 5 && col(r.caretX(9)) == 3);
    assert(r.caretX(0) == 0 && col(r.caretX(12)) == 9);
    assert(r.indexAt(adv * 5.9f) == 3 && r.indexAt(adv * 5.1f) == 5 && r.indexAt(adv * 3.1f) == 9);
    assert(r.indexAt(-5) == 0 && r.indexAt(1000) == 12);
    float[2][] parts = r.extents(r.whole, 1, 5);
    assert(parts.length == 2 && col(parts[0][0]) == 1 && col(parts[0][1]) == 3, "b and the space");
    assert(col(parts[1][0]) == 5 && col(parts[1][1]) == 6, "the first Hebrew letter");
    assert(r.extents(r.whole, 0, 12).length == 1 && r.extents(r.whole, 5, 5).length == 0);
    CharSpan[] spans = r.charSpans(r.whole, 0, 12, 1);
    assert(spans.length == 3 && spans[1].rtl && spans[1].from == 3 && spans[1].to == 9);
    assert(col(spans[1].left) == 3 && spans[1].edges.length == 4 && col(spans[1].edges[1]) == 1);

    ShapedRun h = t.shape(FontKind.mono, 13, "אב 12");
    assert(h.whole.rtl && h.whole.levels == [1, 1, 1, 2, 2]);
    assert(col(h.caretX(0)) == 5 && h.indexAt(1000) == 0 && h.indexAt(-1) == h.text.length);
    ShapedRun tabs = t.shape(FontKind.mono, 13, "א\tב");
    assert(col(tabs.width) == 5 && col(tabs.whole.lefts[0]) == 4 && tabs.whole.lefts[2] == 0,
        "tabs count from the right");
    assert(t.shape(FontKind.mono, 13, "ab").whole.lefts.length == 0, "nothing extra for plain text");
}

// Wrapped right to left text orders each line by itself, with the space at the end of the last one past its left end.
unittest
{
    TextSystem t = testText();
    scope (exit)
    {
        t.dispose();
    }
    ShapedRun r = t.shape(FontKind.mono, 13, "אב ab גד ");
    float adv = r.width / 9;
    Line[] lines = wrap(r, adv * 5.5f, keepSpaces: true);
    assert(lines.length == 2 && lines[0].rtl && lines[1].rtl);
    assert(round(lines[0].lefts[0] / adv) == 4 && lines[0].lefts[3] == 0, "the English word goes left");
    assert(round(lines[1].width / adv) == 2 && round(lines[1].lefts[2] / adv) == -1);
    assert(round(r.endX(lines[1]) / adv) == -1 && round(r.caretX(lines[1], r.text.length) / adv) == -1);
    lines = wrap(t.shape(FontKind.mono, 13, "אב\nab"), 1000);
    assert(lines.length == 2 && lines[0].rtl && lines[1].rtl == false, "a direction per paragraph");
}

// Tabs reach to the next stop: after wide characters, in spans, from the line start, as far apart as told.
unittest
{
    TextSystem t = testText();
    scope (exit)
    {
        t.dispose();
    }
    float adv = t.shape(FontKind.mono, 13, " ").width;
    ShapedRun r = t.shape(FontKind.mono, 13, "\tab\tc\t\td");
    assert(r.caretX(1) == adv * 4 && r.caretX(4) == adv * 8 && r.caretX(5) == adv * 9);
    assert(r.caretX(6) == adv * 12 && r.caretX(7) == adv * 16);
    assert(r.glyphs[0] == t.shape(FontKind.mono, 13, " ").glyphs[0], "draws as a space");
    assert(r.indexAt(adv * 1.9) == 0 && r.indexAt(adv * 2.1) == 1, "a press goes to the nearer side");
    assert(t.shape(FontKind.mono, 13, "é\tx").caretX(3) == adv * 4, "two bytes, one column");
    assert(t.shape(FontKind.mono, 13, "abcd\tx").caretX(5) == adv * 8, "at a stop, on to the next");
    ShapedRun two = t.shape(FontKind.mono, 13, "abc\na\tx");
    assert(two.caretX(6) - two.caretX(4) == adv * 4, "stops count from the line break");
    assert(t.shapeMixed(FontKind.mono, 13, "a\tb", null, Features.none, 8).caretX(2) == adv * 8);
    FontSpan big = FontSpan(0, 1, FontKind.mono, 26);
    assert(t.shapeMixed(FontKind.mono, 13, "a\tb", [big]).caretX(2) == adv * 4, "stops of the text around spans");
}

// Wrapping breaks after spaces and drops trailing spaces from widths.
unittest
{
    TextSystem t = testText();
    scope (exit)
    {
        t.dispose();
    }
    ShapedRun r = t.shape(FontKind.mono, 13, "one two three");
    float adv = r.width / 13;
    Line[] lines = wrap(r, adv * 8);
    assert(lines.length == 2);
    assert(lines[0].first == 0 && lines[0].last == 7 && lines[0].width == adv * 7, "one two");
    assert(lines[1].first == 8 && lines[1].width == adv * 5, "three");
    assert(wrap(r, 1000).length == 1);
    assert(wrap(r, adv * 5).length == 3, "every word fits its own line");
}

// A word wider than the line breaks after a separator, else between characters, never between a letter and
// its accent, and a character wider than the line gets a line of its own.
unittest
{
    import std.algorithm.searching : endsWith;

    TextSystem t = testText();
    scope (exit)
    {
        t.dispose();
    }

    /// Text of each line of `r` wrapped at `chars` mono advances.
    string[] cut(ShapedRun r, float adv, float chars)
    {
        string[] parts;
        foreach (Line l; wrap(r, adv * chars))
        {
            size_t a = r.clusters[l.first];
            size_t b = l.last < r.clusters.length ? r.clusters[l.last] : r.text.length;
            parts ~= r.text[a .. b];
        }
        return parts;
    }

    ShapedRun one = t.shape(FontKind.mono, 13, "a");
    float adv = one.width;
    ShapedRun r = t.shape(FontKind.mono, 13, "see abcdefghij");
    assert(cut(r, adv, 4) == ["see", "abcd", "efgh", "ij"], "the long word is cut after a space break");
    Line[] ls = wrap(r, adv * 4);
    assert(ls[1].last == ls[2].first && ls[2].width == adv * 4, "a cut drops nothing");
    assert(cut(t.shape(FontKind.mono, 13, "/usr/local/share"), adv, 8) == ["/usr/", "local/", "share"]);
    assert(cut(t.shape(FontKind.mono, 13, "C:\\a\\b-c_d"), adv, 4) == ["C:\\", "a\\b-", "c_d"]);
    assert(cut(t.shape(FontKind.mono, 13, "a/b c/d"), adv, 5) == ["a/b", "c/d"], "spaces first");
    assert(cut(t.shape(FontKind.mono, 13, "abc"), adv, 0.5f) == ["a", "b", "c"]);

    // Line breaks always break, blank lines stay, spaces around a break make none.
    assert(wrap(t.shape(FontKind.mono, 13, "a\n\nb c\n"), float.infinity).length == 4);
    assert(cut(t.shape(FontKind.mono, 13, "ab cd\nef"), adv, 4) == ["ab", "cd", "ef"]);
    assert(cut(t.shape(FontKind.mono, 13, "abc  \nef"), adv, 3) == ["abc", "ef"]);
    assert(wrap(t.shape(FontKind.mono, 13, "ab  \nc"), float.infinity)[0].width == adv * 2);

    // Spaces ending the text make no line, unless kept.
    foreach (string s; ["abcd ", "abcd  ", "abcd           "])
    {
        ShapedRun spaced = t.shape(FontKind.mono, 13, s);
        ls = wrap(spaced, adv * 4);
        assert(ls.length == 1 && ls[0].last == 4 && ls[0].width == adv * 4);
        assert(wrap(spaced, adv * 4, true).length > 1);
        assert(wrap(spaced, adv * 20)[0].last == s.length, "spaces that fit stay on the line");
    }
    assert(cut(t.shape(FontKind.mono, 13, "ab cd "), adv, 2) == ["ab", "cd"]);
    assert(wrap(t.shape(FontKind.mono, 13, "ab\n     "), adv * 2).length == 2, "a blank line after a break stays");
    assert(wrap(t.shape(FontKind.mono, 13, "     "), adv * 2).length == 1);

    // The `\r` of a `\r\n` is on no line and never wraps.
    assert(cut(t.shape(FontKind.mono, 13, "ab\r\ncd"), adv, 2) == ["ab", "cd"]);
    assert(cut(t.shape(FontKind.mono, 13, "abc  \r\nef"), adv, 3) == ["abc", "ef"]);
    assert(wrap(t.shape(FontKind.mono, 13, "a\r\n\r\nb"), float.infinity).length == 3);
    assert(wrap(t.shape(FontKind.mono, 13, "ab \r\nc"), float.infinity)[0].width == adv * 2);

    // Invalid UTF-8 shortens at every width.
    foreach (string bad; ["bad\xff name.txt", "\xff\xfe\x80\xc3", "cut short \xe2\x80", "\xed\xa0\x80 \xc0\xaf half"])
    {
        foreach (int w; 1 .. 120)
        {
            string s = shorten(t, FontKind.mono, 13, bad, w);
            assert(s == bad || s.endsWith("…"));
        }
    }

    // An accent on a space or after a line break shows, so it is on a line.
    r = t.shape(FontKind.mono, 13, "ab \u0301cd");
    assert(cut(r, adv, 3) == ["ab", " \u0301cd"] && cut(r, adv, 5) == ["ab \u0301cd"]);
    assert(cut(r, adv, 2) == ["ab", " \u0301c", "d"]);
    assert(cut(t.shape(FontKind.mono, 13, "a b \u0301"), adv, 3) == ["a b", " \u0301"], "at the end of the text too");
    assert(cut(t.shape(FontKind.mono, 13, "ab  \u0301c"), adv, 3) == ["ab ", " \u0301c"]);
    r = t.shape(FontKind.mono, 13, "a\n\u0301b");
    foreach (Line l; wrap(r, float.infinity)[1 .. $])
    {
        assert(l.last == r.glyphs.length && r.byteOf(l.first) == 2, "one break, the accent after it");
    }

    ShapedRun accent = new ShapedRun();
    accent.text = "aab\u0301";
    accent.glyphs = [1, 1, 2, 3];
    accent.pens = [0, 10, 20, 30];
    accent.clusters = [0, 1, 2, 2];
    accent.width = 40;
    assert(cut(accent, 10, 3.5f) == ["aa", "b\u0301"], "the accent overflows, its letter moves with it");
}

// The atlas packs glyphs, rasterizes each key once and grows without moving glyphs.
unittest
{
    TextSystem t = testText();
    scope (exit)
    {
        t.dispose();
    }
    SizedFont f = t.font(FontKind.ui, 13);
    GlyphSlot* a = t.glyph(f, t.shape(FontKind.ui, 13, "A").glyphs[0], 0);
    assert(a.w > 4 && a.h > 6 && a.top > 6);
    GlyphSlot first = *a;
    int count = t.rasterized;
    t.glyph(f, t.shape(FontKind.ui, 13, "A").glyphs[0], 0);
    assert(t.rasterized == count, "cached");
    t.glyph(f, t.shape(FontKind.ui, 13, "A").glyphs[0], 2);
    assert(t.rasterized == count + 1, "another bin is another glyph");

    GlyphAtlas small = new GlyphAtlas(64, 64);
    ubyte[100] ink = 255;
    ubyte[256] identity;
    foreach (int i; 0 .. 256)
    {
        identity[i] = cast(ubyte) i;
    }
    GlyphSlot* s = small.place(GlyphKey(0, 1, 0), 10, 10, 10, ink.ptr, 0, 0, identity);
    GlyphSlot keep = *s;
    foreach (uint g; 2 .. 40)
    {
        small.place(GlyphKey(0, g, 0), 10, 10, 10, ink.ptr, 0, 0, identity);
    }
    assert(small.height > 64 && small.full == false);
    assert(*small.find(GlyphKey(0, 1, 0)) == keep);
    assert(small.pixels[keep.y * small.width + keep.x] == 255);
    int top;
    int bottom;
    small.endFrame();
    small.place(GlyphKey(0, 50, 0), 10, 10, 10, ink.ptr, 0, 0, identity);
    small.dirtyRows(top, bottom);
    int again;
    small.dirtyRows(again, bottom);
    assert(top > 0 && again == top && bottom == top + 10, "rows stay for every renderer of the frame");
    ulong drewAt = small.frames;
    small.endFrame();
    small.dirtyRows(top, bottom);
    assert(top == bottom);
    small.changedRows(drewAt, top, bottom);
    assert(top == again && bottom == again + 10, "a renderer that skipped a frame still sees its rows");
    small.changedRows(drewAt + 1, top, bottom);
    assert(top == bottom);
    const(ubyte)* buffer = small.pixels.ptr;
    small.clear();
    assert(small.pixels.ptr == buffer, "clear reuses the buffer");
    assert(small.pixels[keep.y * small.width + keep.x] == 0 && small.pixels[0] == 255);
    assert(small.find(GlyphKey(0, 1, 0)) is null);
    assert(small.colors is null, "no color image before a color glyph");
    small.endFrame();
    ubyte[400] red;
    for (size_t i = 0; i < red.length; i += 4)
    {
        red[i] = 255;
        red[i + 3] = 255;
    }
    GlyphSlot redSlot = *small.placeColor(GlyphKey(1, 1, 0), 10, 10, red, 0, 0);
    assert(redSlot.color && small.colors.height == GlyphAtlas.colorHeight);
    small.dirtyRows(top, bottom);
    assert(top == bottom, "color glyphs leave the coverage rows alone");
    foreach (uint g; 2 .. 40)
    {
        small.placeColor(GlyphKey(1, g, 0), 10, 10, red, 0, 0);
    }
    assert(small.colors.height > GlyphAtlas.colorHeight && small.full == false);
    size_t at = (cast(size_t) redSlot.y * small.width + redSlot.x) * 4;
    assert(small.colors.pixels[at .. at + 4] == [255, 0, 0, 255], "kept when grown");
    int pen;
    assert(subpixel(10.3, pen) == 1 && pen == 10);
    assert(subpixel(10.9, pen) == 0 && pen == 11);
    assert(first.x >= 5, "after the white block");
}

// A character the slot font lacks comes from the first fallback having it, with clusters and pens running on,
// and characters no font has keep the slot font's missing glyph.
unittest
{
    string[FontKind.max + 1] slots = ["fonts/Inter-Regular.otf", "fonts/Inter-SemiBold.otf",
        "fonts/JetBrainsMono-Regular.ttf"];
    TextSystem plain = testText();
    TextSystem t = new TextSystem(slots, ["fonts/missing.ttf", "fonts/Inter-Regular.otf"]);
    scope (exit)
    {
        plain.dispose();
        t.dispose();
    }
    string s = "aἀb";
    ShapedRun before = plain.shape(FontKind.mono, 14, s);
    assert(before.glyphs[1] == 0 && before.faces.length == 0, "JetBrains Mono has no U+1F00");
    ShapedRun r = t.shape(FontKind.mono, 14, s);
    assert(r.glyphs.length == 3 && r.glyphs[1] != 0 && r.clusters == [0, 1, 4]);
    assert(r.faces.length == 3 && r.faces[0] is r.font && r.faces[2] is r.font);
    assert(r.faces[1].file == fallbackBase + 1, "the second fallback, the first does not open");
    assert(r.pens[1] == before.pens[1] && r.pens[2] > r.pens[1] && r.width > r.pens[2]);
    assert(t.shape(FontKind.mono, 14, "ab").faces.length == 0, "one font, no faces");
    ShapedRun none = t.shape(FontKind.mono, 14, "中");
    assert(none.glyphs == [0] && none.faces.length == 0);
    ShapedRun bad = t.shape(FontKind.mono, 14, "\xffἀb");
    assert(bad.clusters == [0, 1, 4] && bad.glyphs[1] == r.glyphs[1], "an invalid byte leaves the one after it whole");
}

// Emoji come from the color fallback as one glyph per sequence, the bitmap strike scaled to the text size, in
// their own colors and at whole pixels.
unittest
{
    TextSystem t = testEmojiText();
    scope (exit)
    {
        t.dispose();
    }
    ShapedRun r = t.shape(FontKind.ui, 14, "a😀⭐");
    assert(r.glyphs.length == 3 && r.faces.length == 3 && r.faces[0] is r.font);
    SizedFont e = r.faces[1];
    assert(e.color && r.faces[2] is e && e.strikeScale > 0.12 && e.strikeScale < 0.13, "109 px strike at 14 px");
    float adv = r.pens[2] - r.pens[1];
    assert(adv > 14 * 1.2 && adv < 14 * 1.3, format("%s", adv));
    GlyphSlot* s = t.glyph(e, r.glyphs[1], 3);
    assert(s.color && s.w >= 16 && s.w <= 19 && s.h >= 15 && s.h <= 18 && s.top > 10, format("%s", *s));
    assert(t.glyph(e, r.glyphs[1], 0) is s, "one subpixel bin");
    size_t at = (cast(size_t)(s.y + s.h / 4) * t.atlas.width + s.x + s.w / 2) * 4;
    const(ubyte)[] px = t.atlas.colors.pixels[at .. at + 4];
    assert(px[3] == 255 && px[0] > 200 && px[1] > 150 && px[2] < 100, format("yellow forehead %s", px));
    assert(t.shape(FontKind.ui, 14, "👍🏽").glyphs.length == 1, "skin tone");
    assert(t.shape(FontKind.ui, 14, "🇯🇵").glyphs.length == 1, "flag");
}

// Features change the glyphs, key the cache, and skip color fonts.
unittest
{
    TextSystem t = testEmojiText();
    scope (exit)
    {
        t.dispose();
    }
    ShapedRun plain = t.shape(FontKind.ui, 13, "1111");
    ShapedRun tnum = t.shape(FontKind.ui, 13, "1111", Features.tabular);
    assert(tnum !is plain && tnum.width > plain.width, "tabular ones are wider");
    assert(t.shape(FontKind.ui, 13, "1111", Features.tabular) is tnum, "cached apart");
    assert(t.shape(FontKind.ui, 13, "1/2", Features.fractions).glyphs != t.shape(FontKind.ui, 13, "1/2").glyphs);
    assert(t.shape(FontKind.ui, 13, "(x)", Features.caseForms).glyphs != t.shape(FontKind.ui, 13, "(x)").glyphs);
    assert(t.shape(FontKind.ui, 13, "0", Features.slashedZero | Features.tabular).glyphs
        != t.shape(FontKind.ui, 13, "0", Features.tabular).glyphs, "flags combine");
    ShapedRun arrow = t.shape(FontKind.mono, 13, "a->b");
    assert(t.shape(FontKind.mono, 13, "a->b", Features.noContextual).glyphs != arrow.glyphs, "code ligature off");
    assert(t.shape(FontKind.ui, 14, "👍🏽", Features.noLigatures | Features.noContextual).glyphs.length == 1,
        "emoji keep their sequences");
}

// Each flag turns into its tags, the `no` ones turn theirs off.
unittest
{
    hb_feature_t[maxFeatures] buf;
    hb_feature_t[] l = hbFeatures(Features.tabular | Features.noLigatures | Features.ss20, buf);
    assert(l.length == 4);
    assert(l[0].tag == hbTag("tnum") && l[0].value == 1);
    assert(l[1].tag == hbTag("liga") && l[1].value == 0 && l[2].tag == hbTag("clig") && l[2].value == 0);
    assert(l[3].tag == hbTag("ss20") && l[3].value == 1 && l[3].end == uint.max);
    assert(hbFeatures(Features.none, buf).length == 0);
}

// Fonts load from bytes, fallbacks too, and swapping a slot font redoes its runs at the new font's widths.
unittest
{
    import std.exception : assertThrown;
    import std.file : read;

    immutable(ubyte)[] inter = cast(immutable(ubyte)[]) read("fonts/Inter-Regular.otf");
    immutable(ubyte)[] mono = cast(immutable(ubyte)[]) read("fonts/JetBrainsMono-Regular.ttf");
    TextSystem t = new TextSystem([FontFile(data: inter), FontFile(data: inter), FontFile(data: mono)],
        [FontFile(data: inter)]);
    scope (exit)
    {
        t.dispose();
    }
    ShapedRun greek = t.shape(FontKind.mono, 14, "aἀb");
    assert(greek.glyphs[1] != 0 && greek.faces.length == 3, "the fallback from bytes has U+1F00");
    float before = t.measure(FontKind.ui, 13, "illegal");
    t.setFont(FontKind.ui, FontFile(data: mono));
    assert(t.cachedRuns == 0);
    assert(t.measure(FontKind.ui, 13, "illegal") > before * 1.2, "mono is wider");
    assertThrown(t.setFont(FontKind.ui, FontFile(data: cast(immutable(ubyte)[]) "not a font")));
    assertThrown(t.setFont(FontKind.ui, FontFile.init));
    assertThrown(t.setFont(FontKind.ui, FontFile(data: inter, face: 1)), "Inter-Regular.otf has one face");
    assert(t.measure(FontKind.ui, 13, "illegal") > before * 1.2, "a bad font keeps the old one");
}

version (unittest)
{
    /// Font collection file holding the faces of font files `fonts`, in order.
    immutable(ubyte)[] collection(const(ubyte)[][] fonts)
    {
        import std.bitmanip : bigEndianToNative, nativeToBigEndian;

        ubyte[] ttc = cast(ubyte[]) "ttcf" ~ nativeToBigEndian(0x0001_0000u)
            ~ nativeToBigEndian(cast(uint) fonts.length);
        ttc.length += 4 * fonts.length;
        foreach (size_t i, const(ubyte)[] f; fonts)
        {
            uint at = cast(uint) ttc.length;
            ttc[12 + 4 * i .. 16 + 4 * i] = nativeToBigEndian(at);
            ttc ~= f;
            ubyte[2] count = f[4 .. 6];
            ushort tables = bigEndianToNative!ushort(count);
            foreach (size_t t; 0 .. tables)
            {
                // Table offsets count from the start of the file.
                size_t o = at + 12 + 16 * t + 8;
                ubyte[4] offset = ttc[o .. o + 4];
                ttc[o .. o + 4] = nativeToBigEndian(bigEndianToNative!uint(offset) + at);
            }
            ttc.length = (ttc.length + 3) & ~3;
        }
        return cast(immutable(ubyte)[]) ttc;
    }
}

// A face index past the first opens that face of a collection, as a slot and as a fallback.
unittest
{
    import std.file : read;

    immutable(ubyte)[] ttc = collection([cast(ubyte[]) read("fonts/Inter-Regular.otf"),
        cast(ubyte[]) read("fonts/JetBrainsMono-Regular.ttf")]);
    TextSystem t = new TextSystem([FontFile(data: ttc), FontFile(data: ttc, face: 1), FontFile(data: ttc, face: 1)],
        [FontFile(data: ttc, face: 0)]);
    scope (exit)
    {
        t.dispose();
    }
    assert(t.measure(FontKind.uiStrong, 13, "illegal") > t.measure(FontKind.ui, 13, "illegal") * 1.2);
    assert(t.shape(FontKind.mono, 14, "aἀb").faces.length == 3, "Inter, the first face, has U+1F00");
}

// Added fonts take slots past mono, the same file gives the same slot, text systems sharing fonts agree,
// coverage reports missing characters, and a bad file throws.
unittest
{
    import std.exception : assertThrown;

    TextSystem t = testText();
    TextSystem other = testText();
    scope (exit)
    {
        t.dispose();
        other.dispose();
    }
    other.setScale(2);
    other.shareFonts(t);
    FontKind mono = t.addFont(FontFile("fonts/JetBrainsMono-Regular.ttf"));
    assert(mono == FontKind.max + 1);
    assert(t.addFont(FontFile("fonts/JetBrainsMono-Regular.ttf")) == mono, "same file, same slot");
    FontKind semi = other.addFont(FontFile("fonts/Inter-SemiBold.otf"));
    assert(semi == mono + 1 && t.addFont(FontFile("fonts/Inter-SemiBold.otf")) == semi, "shared slots");
    assert(t.measure(mono, 14, "iiii") == t.measure(FontKind.mono, 14, "iiii"));
    assert(t.measure(semi, 14, "Font") == t.measure(FontKind.uiStrong, 14, "Font"));
    assert(other.measure(semi, 14, "Font") == other.measure(FontKind.uiStrong, 14, "Font"));
    assert(t.covers(mono, "ab") && t.covers(mono, "a中") == false);
    t.covers(mono, "a\xff"); // does not throw
    assertThrown(t.addFont(FontFile("fonts/missing.ttf")));
    assertThrown(t.addFont(FontFile.init));
}

// Strong and italic faces: missing italics are slanted, missing weights stay, and every system sharing the fonts
// knows the faces.
unittest
{
    import std.exception : assertThrown;

    TextSystem t = testText();
    TextSystem other = testText();
    scope (exit)
    {
        t.dispose();
        other.dispose();
    }
    other.shareFonts(t);
    assert(t.faceOf(FontKind.ui, true, false) == FontKind.uiStrong);
    assert(t.faceOf(FontKind.uiStrong, false, false) == FontKind.uiStrong);
    assert(t.faceOf(FontKind.mono, true, false) == FontKind.mono);
    FontKind slanted = t.faceOf(FontKind.ui, false, true);
    assert(t.font(slanted, 13).slanted && t.font(slanted, 13).file == FontKind.ui);
    assert(t.font(t.faceOf(FontKind.ui, true, true), 13).file == FontKind.uiStrong);

    // any other font stands in for the italic files
    FontFile a = FontFile("fonts/JetBrainsMono-Regular.ttf");
    FontFile b = FontFile("fonts/NotoColorEmoji-Subset.ttf");
    t.setFaces(FontKind.ui, italic: a);
    assert(other.faceOf(FontKind.ui, false, true) == t.addFont(a), "a face over slanting");
    assert(t.font(t.faceOf(FontKind.ui, true, true), 13).slanted, "strong slanted over a lighter italic");
    t.setFaces(FontKind.ui, italic: a, strongItalic: b);
    assert(t.faceOf(FontKind.uiStrong, false, true) == t.addFont(b));
    assertThrown(t.setFaces(FontKind.ui, strong: FontFile("fonts/missing.ttf")));
    assert(t.faceOf(FontKind.ui, true, true) == t.addFont(b), "kept");
}

// Slanted text keeps its advances and heights and leans right, in fallback fonts too, except color glyphs.
unittest
{
    TextSystem t = testEmojiText();
    scope (exit)
    {
        t.dispose();
    }
    FontKind lean = t.faceOf(FontKind.mono, false, true);
    ShapedRun up = t.shape(FontKind.mono, 40, "l|x");
    ShapedRun r = t.shape(lean, 40, "l|x");
    assert(r !is up && r.pens == up.pens && r.width == up.width);
    assert(t.lineHeight(lean, 40) == t.lineHeight(FontKind.mono, 40));
    GlyphSlot a = *t.glyph(up.font, up.glyphs[1], 0);
    GlyphSlot b = *t.glyph(r.font, r.glyphs[1], 0);
    assert(b.w > a.w + 5 && b.h == a.h && b.top == a.top, "the bar leans");
    assert(b.left + b.w > a.left + a.w && b.left < a.left, "right above the baseline, left below");
    assert(t.shape(lean, 40, "a😀").faces[1].slanted == false);
}

// Mixed runs: spans in their own font and size, pens and clusters going on across them, wrapping between them, and
// span ends moved off the middle of a character.
unittest
{
    TextSystem t = testText();
    scope (exit)
    {
        t.dispose();
    }
    FontSpan[] big = [FontSpan(3, 6, FontKind.mono, 26)];
    ShapedRun r = t.shapeMixed(FontKind.mono, 13, "ab cde fg", big);
    float adv = t.shape(FontKind.mono, 13, "a").width;
    float wide = t.shape(FontKind.mono, 26, "a").width;
    assert(r.glyphs.length == 9 && r.caretX(3) == adv * 3 && r.caretX(6) == adv * 3 + wide * 3);
    assert(r.width == adv * 6 + wide * 3);
    assert(r.faces[2] is r.font && r.faces[3] is t.font(FontKind.mono, 26) && r.faces[6] is r.font);
    Line[] ls = wrap(r, adv * 2 + wide * 3);
    assert(ls.length == 3 && ls[1].first == 3 && ls[1].width == wide * 3);

    ShapedRun plain = t.shapeMixed(FontKind.ui, 13, "To Wave", null);
    ShapedRun cached = t.shape(FontKind.ui, 13, "To Wave");
    assert(plain.pens == cached.pens && plain.glyphs == cached.glyphs);
    assert(t.shapeMixed(FontKind.ui, 13, "", big).glyphs.length == 0);
    ShapedRun cut = t.shapeMixed(FontKind.ui, 13, "aéb", [FontSpan(2, 9, FontKind.mono, 13)]);
    assert(cut.glyphs.length == 3 && cut.faces[1] is t.font(FontKind.mono, 13), "é whole");
}

// An added font whose file goes away draws as ui at sizes not opened before. Posix only, as Windows does not
// delete an open file.
version (Posix) unittest
{
    import std.file : copy, deleteme, remove;

    TextSystem t = testText();
    scope (exit)
    {
        t.dispose();
    }
    string path = deleteme ~ ".ttf";
    copy("fonts/JetBrainsMono-Regular.ttf", path);
    FontKind k = t.addFont(FontFile(path));
    assert(t.measure(k, 14, "iiii") == t.measure(FontKind.mono, 14, "iiii"));
    remove(path);
    assert(t.measure(k, 14, "iiii") == t.measure(FontKind.mono, 14, "iiii"), "the open size stays");
    assert(t.measure(k, 20, "iiii") == t.measure(FontKind.ui, 20, "iiii"));
}
