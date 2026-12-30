/// Theme files: a color palette and one section per style struct, loaded by field name.
///
/// A style struct names its section with `enum section`. `[button]` sets every
/// variant, then `[button.danger]` overrides fields for one variant. A struct
/// with `static void applyVariant(ref T, string)` gives its variants a look of
/// their own without a theme, applied between the two. An app adds variants of
/// its own with `Variants`. Colors are `#rrggbb`, `#rrggbbaa`, a palette
/// token, `mix(a, b, N%)` toward `b` or `fade(a, N%)` of the alpha, see
/// `Color.mix` and `Color.fade`. Flags are enum members joined by `|`, other
/// values are D literals. The same code runs at compile time over a string
/// import.
module dentrite.theme;

import std.algorithm.iteration : splitter;
import std.algorithm.searching : endsWith, startsWith;
import std.conv : ConvException, to;
import std.format : format;
import std.string : indexOf, lineSplitter, strip;
import std.math.traits : isFinite;
import std.traits : FieldNameTuple, isFloatingPoint;
import std.typecons : Nullable;

public import dentrite.geom : Color;
import dentrite.geom : hexColor;

/// `key = value` line of a theme file.
struct Entry
{
    string key;   /// style field or palette token name
    string value; /// value as written, unparsed: a color, a palette token or a D literal
    size_t line;  /// line number in the theme file
}

/// `[name]` header and the entries under it.
struct Section
{
    string name;     /// section name, such as `button` or `button.danger`
    size_t line;     /// line number of the header in the theme file
    Entry[] entries; /// entries under the header, in file order
}

/// Sections of `text` in file order. Throws on a line that is not a header, an entry or a `#` comment.
Section[] parseSections(string text, string file)
{
    Section[] sections;
    size_t n;
    foreach (string raw; text.lineSplitter)
    {
        ++n;
        string line = raw.strip;
        if (line.length == 0 || line.startsWith("#"))
        {
            continue;
        }
        if (line[0] == '[' && line[$ - 1] == ']')
        {
            sections ~= Section(line[1 .. $ - 1].strip, n);
            continue;
        }
        ptrdiff_t eq = line.indexOf('=');
        if (eq < 0 || sections.length == 0)
        {
            throw new Exception(format("%s(%d): expected [section] or key = value", file, n));
        }
        sections[$ - 1].entries ~= Entry(line[0 .. eq].strip, line[eq + 1 .. $].strip, n);
    }
    return sections;
}

/// Color of entry `e`: `#rrggbb`, `#rrggbbaa`, a token of `palette`, `mix(a, b, N%)` or `fade(a, N%)`.
Color colorOf(const Entry e, const Color[string] palette, string file)
{
    return colorOf(e.value, palette, file, e.line);
}

/// Color written as `value` on line `line`, function arguments included.
private Color colorOf(string value, const Color[string] palette, string file, size_t line)
{
    if (value.startsWith("#"))
    {
        Nullable!Color c = value.length >= 7 ? hexColor(value) : Nullable!Color.init;
        if (c.isNull == false)
        {
            return c.get;
        }
        throw new Exception(format("%s(%d): bad color %s, expected #rrggbb or #rrggbbaa", file, line, value));
    }
    ptrdiff_t open = value.indexOf('(');
    if (open > 0 && value.endsWith(")"))
    {
        string name = value[0 .. open].strip;
        string[] args = splitArgs(value[open + 1 .. $ - 1]);
        switch (name)
        {
        case "mix":
            if (args.length != 3)
            {
                throw new Exception(format("%s(%d): bad color %s, expected mix(color, color, N%%)", file, line,
                    value));
            }
            return colorOf(args[0], palette, file, line).mix(colorOf(args[1], palette, file, line),
                percentOf(args[2], file, line));
        case "fade":
            if (args.length != 2)
            {
                throw new Exception(format("%s(%d): bad color %s, expected fade(color, N%%)", file, line, value));
            }
            return colorOf(args[0], palette, file, line).fade(percentOf(args[1], file, line));
        default:
            throw new Exception(format("%s(%d): no color function %s, expected mix or fade", file, line, name));
        }
    }
    if (const(Color)* c = value in palette)
    {
        return *c;
    }
    throw new Exception(format("%s(%d): no palette token %s", file, line, value));
}

/// Arguments of a color function, split at the commas outside nested calls and stripped.
private string[] splitArgs(string s)
{
    string[] args;
    int depth;
    size_t start;
    foreach (size_t i, char ch; s)
    {
        if (ch == '(')
        {
            ++depth;
        }
        else if (ch == ')')
        {
            --depth;
        }
        else if (ch == ',' && depth == 0)
        {
            args ~= s[start .. i].strip;
            start = i + 1;
        }
    }
    args ~= s[start .. $].strip;
    return args;
}

/// `N%` as a fraction from 0 to 1. Throws on anything else.
private float percentOf(string s, string file, size_t line)
{
    if (s.endsWith("%"))
    {
        try
        {
            float f = to!float(s[0 .. $ - 1].strip);
            if (f >= 0 && f <= 100)
            {
                return f / 100;
            }
        }
        catch (ConvException)
        {
        }
    }
    throw new Exception(format("%s(%d): bad amount %s, expected 0%% to 100%%", file, line, s));
}

/// Tokens of the `[palette]` sections. A token may name one defined above it.
Color[string] paletteOf(const Section[] sections, string file)
{
    Color[string] palette;
    foreach (ref const Section s; sections)
    {
        if (s.name == "palette")
        {
            foreach (ref const Entry e; s.entries)
            {
                palette[e.key] = colorOf(e, palette, file);
            }
        }
    }
    return palette;
}

/// `s` as a `T`, enum members joined by `|` for flags, numbers finite. Throws `ConvException` on a bad value.
private T valueOf(T)(string s)
{
    static if (is(T == enum))
    {
        if (s.indexOf('|') >= 0)
        {
            T v = cast(T) 0;
            foreach (string m; s.splitter('|'))
            {
                v |= to!T(m.strip);
            }
            return v;
        }
    }
    static if (isFloatingPoint!T)
    {
        T f = to!T(s);
        if (isFinite(f) == false)
        {
            throw new ConvException("not a finite number");
        }
        return f;
    }
    else
    {
        return to!T(s);
    }
}

/// Sets the fields of `s` named by the entries of `sec`. Throws on an unknown field or a bad value.
void apply(T)(ref T s, const Section sec, const Color[string] palette, string file)
{
    foreach (ref const Entry e; sec.entries)
    {
        bool known;
        static foreach (string name; FieldNameTuple!T)
        {
            if (e.key == name)
            {
                known = true;
                alias F = typeof(__traits(getMember, s, name));
                static if (is(F == Color))
                {
                    __traits(getMember, s, name) = colorOf(e, palette, file);
                }
                else
                {
                    try
                    {
                        __traits(getMember, s, name) = valueOf!F(e.value);
                    }
                    catch (ConvException)
                    {
                        throw new Exception(format("%s(%d): %s is not a %s", file, e.line, e.value, F.stringof));
                    }
                }
            }
        }
        if (known == false)
        {
            throw new Exception(format("%s(%d): %s has no field %s", file, e.line, T.stringof, e.key));
        }
    }
}

/// Style `T` for `variant`: the struct defaults, then section `T.section`, then the variant's defaults from
/// `T.applyVariant` if any, then `T.section.variant`. Empty `sections` give the look without a theme.
T resolve(T)(const Section[] sections, const Color[string] palette, string variant, string file)
{
    return staged!T(variant, (ref T s, string name) { applyNamed(s, name, sections, palette, file); });
}

/// Style `T` for `variant`, its steps in the order `resolve` gives, `section` applying those of a given name.
private T staged(T)(string variant, scope void delegate(ref T, string) section)
{
    T s;
    section(s, T.section);
    if (variant.length > 0)
    {
        static if (__traits(hasMember, T, "applyVariant"))
        {
            T.applyVariant(s, variant);
        }
        section(s, T.section ~ "." ~ variant);
    }
    return s;
}

/// Applies the sections called `name` to `s`, in file order.
private void applyNamed(T)(ref T s, string name, const Section[] sections, const Color[string] palette,
    string file)
{
    foreach (ref const Section sec; sections)
    {
        if (sec.name == name)
        {
            apply(s, sec, palette, file);
        }
    }
}

/// Variants of style `T` an app adds, named `names`, for `check` and `checkTheme`:
/// `t.check!(LibraryStyles, Variants!(ButtonStyle, "large", "compact"))()` accepts `[button.large]`.
struct Variants(T, names...)
{
    alias Style = T;              /// style the variants belong to
    enum string[] list = [names]; /// variant names
}

/// True if `T` is a `Variants`.
private enum bool isVariants(T) = is(T == Variants!(S, N), S, N...);

/// Style struct `T` reads into: `T` itself, or the style of a `Variants`.
private template StyleOf(T)
{
    static if (isVariants!T)
    {
        alias StyleOf = T.Style;
    }
    else
    {
        alias StyleOf = T;
    }
}

/// True if `T` reads section `name`: the style's own, or one per member of `T.Variants` if declared. A
/// `Variants` reads its listed sections alone.
private bool claims(T)(string name)
{
    static if (isVariants!T)
    {
        foreach (string v; T.list)
        {
            if (name == T.Style.section ~ "." ~ v)
            {
                return true;
            }
        }
        return false;
    }
    else
    {
        return claimsOwn!T(name);
    }
}

/// `claims` for a style struct.
private bool claimsOwn(T)(string name)
{
    if (name == T.section)
    {
        return true;
    }
    static if (is(T.Variants == enum))
    {
        static foreach (string v; __traits(allMembers, T.Variants))
        {
            if (name == T.section ~ "." ~ v)
            {
                return true;
            }
        }
    }
    return false;
}

/// Throws for a section no style of `Styles` reads, or for a bad entry in one they read.
void check(Styles...)(const Section[] sections, const Color[string] palette, string file)
{
    foreach (ref const Section sec; sections)
    {
        bool read = sec.name == "palette";
        static foreach (T; Styles)
        {
            if (claims!T(sec.name))
            {
                read = true;
                StyleOf!T probe;
                apply(probe, sec, palette, file);
            }
        }
        if (read == false)
        {
            throw new Exception(format("%s(%d): no style reads section [%s]", file, sec.line, sec.name));
        }
    }
}

/// True if `text` parses and passes `check` for `Styles`, else throws. For `static assert`.
bool checkTheme(Styles...)(string text, string file)
{
    Section[] sections = parseSections(text, file);
    check!Styles(sections, paletteOf(sections, file), file);
    return true;
}

/// Style `T` for `variant` straight from theme file text, for compile-time use.
T loadStyle(T)(string text, string file, string variant)
{
    Section[] sections = parseSections(text, file);
    return resolve!T(sections, paletteOf(sections, file), variant, file);
}

/// Parsed theme file. Styles resolve on first use and stay cached, so reloading means a new `Theme`. A theme
/// made by `over` resolves the theme under it first, then its own sections on top, variant ones last.
final class Theme
{
    string file;                   /// file name shown in error messages
    private Section[] sections;    /// in file order
    private Color[string] palette; /// tokens of `[palette]`
    private Object[string] caches; /// `Cache!T` by `T.mangleof`
    private Theme under;           /// theme resolved before these sections, or null
    private Theme base;            /// theme whose sections of a name apply before those here, or null

    /// Resolved styles of type `T` by variant.
    private static final class Cache(T)
    {
        T[string] byVariant; /// resolved styles
    }

    /// Parses `text`, read from `file`. Entries are checked on use or by `check`.
    this(string text, string file)
    {
        this.file = file;
        sections = parseSections(text, file);
        palette = paletteOf(sections, file);
    }

    /// Theme with `top` over this one: its entries win, after variants of this one too, and it may use the
    /// palette tokens of this one.
    Theme over(Theme top)
    {
        Theme t = new Theme(null, top.file);
        t.sections = top.sections;
        t.palette = palette.dup;
        foreach (string k, Color c; top.palette)
        {
            t.palette[k] = c;
        }
        t.under = this;
        return t;
    }

    /// This theme with `base` in place of the style defaults. Unlike with `over`, a variant of `base` still beats
    /// the plain section here. `base` keeps its own palette, is not made by `over` and is not checked by `check`.
    package Theme basedOn(Theme base)
    {
        Theme t = new Theme(null, file);
        t.sections = sections;
        t.palette = palette;
        if (under is null)
        {
            t.base = base;
        }
        else
        {
            t.under = under.basedOn(base);
        }
        return t;
    }

    /// Applies the sections called `name` of `base`, then those here.
    private void applyBased(T)(ref T s, string name)
    {
        if (base !is null)
        {
            base.applyBased(s, name);
        }
        applyNamed(s, name, sections, palette, file);
    }

    /// Style `T` for `variant`, resolved on first use.
    T style(T)(string variant)
    {
        Cache!T c;
        if (Object* o = T.mangleof in caches)
        {
            c = cast(Cache!T) *o;
        }
        else
        {
            c = new Cache!T;
            caches[T.mangleof] = c;
        }
        if (T* hit = variant in c.byVariant)
        {
            return *hit;
        }
        T s;
        if (under is null)
        {
            s = staged!T(variant, &applyBased!T);
        }
        else
        {
            s = under.style!T(variant);
            applyNamed(s, T.section, sections, palette, file);
            if (variant.length > 0)
            {
                applyNamed(s, T.section ~ "." ~ variant, sections, palette, file);
            }
        }
        c.byVariant[variant] = s;
        return s;
    }

    /// Throws for a section no style of `Styles` reads, or for a bad entry in one they read.
    /// Run it on a reloaded theme before swapping it in.
    void check(Styles...)()
    {
        .check!Styles(sections, palette, file);
        if (under !is null)
        {
            under.check!Styles();
        }
    }
}

version (unittest)
{
    /// Sizes of `Probe`.
    private enum Loudness
    {
        quiet, /// default
        loud,  /// bigger and bold
    }

    /// Lines drawn by `Probe`, a flag set.
    private enum Lines
    {
        none = 0,   /// no lines
        under = 1,  /// underline
        strike = 2, /// strike through
    }

    /// Style struct for the tests.
    private struct Probe
    {
        enum section = "probe";    /// theme file section
        alias Variants = Loudness; /// variant sections

        Color ink;       /// text color
        float size = 12; /// text size
        bool bold;       /// heavy weight
        Lines lines;     /// decoration
    }

    /// Theme text for the tests.
    private enum string sample = `
# comment
[palette]
gray.900 = #1d1d20
ink = gray.900
shadow = #00000080

[probe]
ink = ink

[probe.loud]
size = 16
bold = true
`;

    /// Message of the exception `dg` throws, or null.
    private string thrown(scope void delegate() dg)
    {
        try
        {
            dg();
        }
        catch (Exception e)
        {
            return e.msg;
        }
        return null;
    }
}

// A variant starts from the base section, which starts from the struct defaults.
unittest
{
    Theme t = new Theme(sample, "t.theme");
    t.check!Probe();
    Probe quiet = t.style!Probe("quiet");
    Probe loud = t.style!Probe("loud");
    assert(quiet.ink == Color(0x1d, 0x1d, 0x20, 0xff), "token naming a token");
    assert(quiet.size == 12 && quiet.bold == false, "struct defaults");
    assert(loud.ink == quiet.ink && loud.size == 16 && loud.bold);
    assert(t.palette["shadow"] == Color(0, 0, 0, 0x80));
}

// Mistakes name the file and line, as compiler errors do.
unittest
{
    /// Error of checking `sample` with `extra` appended.
    string error(string extra)
    {
        return thrown({ new Theme(sample ~ extra, "t.theme").check!Probe(); });
    }

    assert(error("[probe]\nsiz = 14\n") == "t.theme(15): Probe has no field siz");
    assert(error("[probe]\nsize = big\n") == "t.theme(15): big is not a float");
    assert(error("[probe]\nsize = nan\n") == "t.theme(15): nan is not a float");
    assert(error("[probe]\nsize = -inf\n") == "t.theme(15): -inf is not a float");
    assert(error("[probe]\nink = grey.900\n") == "t.theme(15): no palette token grey.900");
    assert(error("[probe]\nink = #1d1d2\n") == "t.theme(15): bad color #1d1d2, expected #rrggbb or #rrggbbaa");
    assert(error("[prob]\n") == "t.theme(14): no style reads section [prob]");
    assert(error("[probe.lound]\n") == "t.theme(14): no style reads section [probe.lound]");
    assert(error("size 14\n") == "t.theme(14): expected [section] or key = value");
}

// An app adds variants by naming them for the check, which still rejects others.
unittest
{
    enum string text = sample ~ "[probe.huge]\nsize = 30\n";
    Theme t = new Theme(text, "t.theme");
    assert(thrown({ t.check!Probe(); }) == "t.theme(14): no style reads section [probe.huge]");
    t.check!(Probe, Variants!(Probe, "huge", "tiny"))();
    assert(t.style!Probe("huge").size == 30 && t.style!Probe("huge").ink == t.style!Probe(null).ink);
    static assert(checkTheme!(Probe, Variants!(Probe, "huge"))(text, "t.theme"));
}

// The same loader runs at compile time, where a mistake fails the build.
unittest
{
    enum Probe loud = loadStyle!Probe(sample, "t.theme", "loud");
    static assert(loud.size == 16 && loud.ink == Color(0x1d, 0x1d, 0x20, 0xff));
    static assert(__traits(compiles, { enum Probe p = loadStyle!Probe(sample ~ "[probe]\nsiz = 1", "t", null); })
        == false);
}

// Flags join enum members with `|`.
unittest
{
    Theme t = new Theme(sample ~ "[probe.quiet]\nlines = under | strike\n", "t.theme");
    assert(t.style!Probe("quiet").lines == (Lines.under | Lines.strike));
    assert(t.style!Probe("loud").lines == Lines.none);
    assert(thrown({ new Theme(sample ~ "[probe]\nlines = under | dots\n", "t.theme").check!Probe(); })
        == "t.theme(15): under | dots is not a Lines");
}

// Colors can mix two colors and fade the alpha, nested and over palette tokens, at run time and compile time.
unittest
{
    enum string text = sample ~ "[palette]\nwhite = #ffffff\nhover = mix(gray.900, white, 50%)\n"
        ~ "drop = fade(mix(#000000, white, 100%), 25%)\n[probe.quiet]\nink = fade(shadow, 50%)\n";
    Theme t = new Theme(text, "t.theme");
    assert(t.palette["hover"] == Color(0x8e, 0x8e, 0x90, 0xff));
    assert(t.palette["drop"] == Color(0xff, 0xff, 0xff, 0x40));
    assert(t.style!Probe("quiet").ink == Color(0, 0, 0, 0x40), "fade scales an alpha already below full");
    static assert(loadStyle!Probe(text, "t.theme", "quiet").ink == Color(0, 0, 0, 0x40));

    /// Error of loading `sample` with `extra` appended.
    string error(string extra)
    {
        return thrown({ new Theme(sample ~ extra, "t.theme").check!Probe(); });
    }

    assert(error("[probe]\nink = mix(ink, ink)\n") == "t.theme(15): bad color mix(ink, ink), expected mix(color, "
        ~ "color, N%)");
    assert(error("[probe]\nink = fade(ink)\n") == "t.theme(15): bad color fade(ink), expected fade(color, N%)");
    assert(error("[probe]\nink = fade(ink, 0.5)\n") == "t.theme(15): bad amount 0.5, expected 0% to 100%");
    assert(error("[probe]\nink = fade(ink, 120%)\n") == "t.theme(15): bad amount 120%, expected 0% to 100%");
    assert(error("[probe]\nink = mix(ink, inc, 5%)\n") == "t.theme(15): no palette token inc");
    assert(error("[probe]\nink = lighten(ink, 5%)\n") == "t.theme(15): no color function lighten, expected mix "
        ~ "or fade");
}

// A theme over another wins over its variants too, keeps what it leaves out, reads its palette, and checks both.
unittest
{
    Theme base = new Theme(sample, "base.theme");
    Theme t = base.over(new Theme("[probe]\nsize = 20\nink = shadow\n[probe.loud]\nlines = under\n", "top.theme"));
    Probe loud = t.style!Probe("loud");
    assert(loud.size == 20 && loud.bold && loud.lines == Lines.under && loud.ink == Color(0, 0, 0, 0x80));
    assert(t.style!Probe(null).size == 20 && t.style!Probe(null).lines == Lines.none);
    assert(base.style!Probe("loud").size == 16, "the base is unchanged");
    t.check!Probe();
    Theme bad = new Theme(sample ~ "[probe]\nsize = big\n", "base.theme").over(new Theme("", "top.theme"));
    assert(thrown({ bad.check!Probe(); }) == "base.theme(15): big is not a float");
}

// A base stands in for the defaults: its variants beat the plain section above it, palettes stay apart, and it
// goes below both themes of an `over`.
unittest
{
    Theme base = new Theme(sample, "base.theme");
    Theme mine = new Theme("[palette]\ngray.900 = #ffffff\n[probe]\nsize = 20\nlines = under\n", "mine.theme");
    Theme t = mine.basedOn(base);
    assert(t.style!Probe(null).size == 20 && t.style!Probe(null).ink == Color(0x1d, 0x1d, 0x20, 0xff));
    Probe loud = t.style!Probe("loud");
    assert(loud.size == 16 && loud.bold && loud.lines == Lines.under);
    Theme both = mine.over(new Theme("[probe]\nlines = strike\n", "top.theme")).basedOn(base);
    loud = both.style!Probe("loud");
    assert(loud.size == 16 && loud.bold && loud.lines == Lines.strike);
    assert(mine.style!Probe("loud").size == 20, "the theme itself is unchanged");
}
