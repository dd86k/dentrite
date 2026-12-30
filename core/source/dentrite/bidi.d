/// Directions of mixed left to right and right to left text, by the Unicode bidirectional algorithm (UAX #9).
///
/// `resolveBidi` gives every byte of a text its level: even ones run left to right, odd ones right to left.
/// `visualOrder` then puts the parts of one line in the order they show, once the line is cut.
module dentrite.bidi;

import dentrite.biditables : bracketPairs, classStarts;
import std.typecons : Yes;
import std.utf : decode;

/// Bidi class of a character, named as in Unicode.
enum BidiClass : ubyte
{
    L,   /// left to right letter
    R,   /// right to left letter
    AL,  /// Arabic letter
    EN,  /// European digit
    ES,  /// plus and minus
    ET,  /// next to a number, such as a currency sign
    AN,  /// Arabic digit
    CS,  /// between digits, such as a comma
    NSM, /// combining mark
    BN,  /// ignored control
    B,   /// paragraph break
    S,   /// tab
    WS,  /// space
    ON,  /// other neutral
    LRE, /// starts a left to right embedding
    LRO, /// starts a left to right override
    RLE, /// starts a right to left embedding
    RLO, /// starts a right to left override
    PDF, /// ends an embedding or override
    LRI, /// starts a left to right isolate
    RLI, /// starts a right to left isolate
    FSI, /// starts an isolate in the direction of its first letter
    PDI, /// ends an isolate
}

/// Part of a text up to and with a paragraph break.
struct BidiParagraph
{
    size_t from; /// first byte
    size_t to;   /// one past the last byte
    ubyte level; /// 1 when it runs right to left, else 0
}

/// Levels of a text. Empty for a text without right to left characters.
struct BidiText
{
    ubyte[] levels;             /// level of each byte
    BidiParagraph[] paragraphs; /// paragraphs in order

    /// Level of the paragraph holding byte `i`, of the last one past the end.
    ubyte paragraphLevel(size_t i) const
    {
        foreach (ref const BidiParagraph p; paragraphs)
        {
            if (i < p.to)
            {
                return p.level;
            }
        }
        return paragraphs.length > 0 ? paragraphs[$ - 1].level : 0;
    }
}

/// Part of a line with one level, see `visualOrder`.
struct LevelRun
{
    size_t first; /// index of the first item
    size_t last;  /// one past the last item
    ubyte level;  /// their level
}

/// Deepest nesting of embeddings.
private enum int maxDepth = 125;

/// Bidi class of `c`.
BidiClass bidiClass(dchar c)
{
    size_t lo;
    size_t hi = classStarts.length;
    while (hi - lo > 1)
    {
        size_t mid = (lo + hi) / 2;
        if (classStarts[mid] >> 5 <= c)
        {
            lo = mid;
        }
        else
        {
            hi = mid;
        }
    }
    return cast(BidiClass)(classStarts[lo] & 31);
}

/// True for the invisible characters that steer the algorithm, such as U+200F and the isolates.
bool isBidiControl(dchar c)
{
    return c == 0x061C || c == 0x200E || c == 0x200F || (c >= 0x202A && c <= 0x202E) || (c >= 0x2066 && c <= 0x2069);
}

/// True for classes a line leaves at the paragraph level at its end: spaces and what does not show.
bool trailsLine(BidiClass c)
{
    return c == BidiClass.WS || c == BidiClass.S || c == BidiClass.B || c == BidiClass.BN || isExplicit(c)
        || isInitiator(c) || c == BidiClass.PDI;
}

/// True if the first paragraph of `text` runs right to left, going by its first letter.
bool rightToLeft(const(char)[] text)
{
    int isolates;
    size_t i;
    while (i < text.length)
    {
        // a lead byte below this is a character before Hebrew, letters among them decide
        if (text[i] < 0x80 && ((text[i] | 0x20) < 'a' || (text[i] | 0x20) > 'z') && text[i] != '\n' && text[i] != '\r')
        {
            ++i;
            continue;
        }
        BidiClass c = bidiClass(decode!(Yes.useReplacementDchar)(text, i));
        if (c == BidiClass.B)
        {
            return false;
        }
        if (isInitiator(c))
        {
            ++isolates;
        }
        else if (c == BidiClass.PDI)
        {
            isolates -= isolates > 0 ? 1 : 0;
        }
        else if (isolates == 0 && (c == BidiClass.L || c == BidiClass.R || c == BidiClass.AL))
        {
            return c != BidiClass.L;
        }
    }
    return false;
}

/// Levels of `text`, whose paragraphs each run the way of their first letter, left to right without one. Empty when
/// nothing in it runs right to left.
BidiText resolveBidi(const(char)[] text)
{
    BidiText t;
    if (needsBidi(text) == false)
    {
        return t;
    }
    dchar[] chars;
    size_t[] starts;
    BidiClass[] classes;
    size_t i;
    while (i < text.length)
    {
        starts ~= i;
        dchar c = decode!(Yes.useReplacementDchar)(text, i);
        chars ~= c;
        classes ~= bidiClass(c);
    }
    starts ~= text.length;
    t.levels = new ubyte[text.length];
    size_t from;
    while (from < chars.length)
    {
        size_t to = from;
        while (to < chars.length && classes[to] != BidiClass.B)
        {
            ++to;
        }
        if (to < chars.length)
        {
            to += chars[to] == '\r' && to + 1 < chars.length && chars[to + 1] == '\n' ? 2 : 1;
        }
        ubyte base = firstStrong(classes[from .. to]) == 1 ? 1 : 0;
        ubyte[] levels = paragraphLevels(chars[from .. to], classes[from .. to], base);
        foreach (size_t k, ubyte l; levels)
        {
            t.levels[starts[from + k] .. starts[from + k + 1]] = l;
        }
        t.paragraphs ~= BidiParagraph(starts[from], starts[to], base);
        from = to;
    }
    return t;
}

/// Puts `runs`, the parts of a line in text order, in the order they show from left to right.
void visualOrder(LevelRun[] runs)
{
    import std.algorithm.comparison : max, min;
    import std.algorithm.mutation : reverse;

    ubyte highest;
    ubyte lowestOdd = ubyte.max;
    foreach (ref const LevelRun r; runs)
    {
        highest = max(highest, r.level);
        if (r.level % 2 == 1)
        {
            lowestOdd = min(lowestOdd, r.level);
        }
    }
    for (int level = highest; level >= lowestOdd; --level)
    {
        size_t i;
        while (i < runs.length)
        {
            size_t from = i;
            while (i < runs.length && runs[i].level >= level)
            {
                ++i;
            }
            reverse(runs[from .. i]);
            i += i == from ? 1 : 0;
        }
    }
}

/// True if `text` has a character that can make some of it run right to left.
private bool needsBidi(const(char)[] text)
{
    size_t i;
    while (i < text.length)
    {
        // Hebrew starts at U+0590, whose first byte is 0xD6
        if (text[i] < 0xD6)
        {
            ++i;
            continue;
        }
        switch (bidiClass(decode!(Yes.useReplacementDchar)(text, i)))
        {
        case BidiClass.R:
        case BidiClass.AL:
        case BidiClass.AN:
        case BidiClass.RLE:
        case BidiClass.RLO:
        case BidiClass.RLI:
            return true;
        default:
            break;
        }
    }
    return false;
}

/// True for the starts of an isolate.
private bool isInitiator(BidiClass c)
{
    return c == BidiClass.LRI || c == BidiClass.RLI || c == BidiClass.FSI;
}

/// True for the embedding controls, which the algorithm drops once they are handled.
private bool isExplicit(BidiClass c)
{
    return c >= BidiClass.LRE && c <= BidiClass.PDF;
}

/// True for classes that take their direction from what is around them.
private bool isNeutral(BidiClass c)
{
    return c == BidiClass.B || c == BidiClass.S || c == BidiClass.WS || c == BidiClass.ON || isInitiator(c)
        || c == BidiClass.PDI;
}

/// Level of the first letter outside isolates, 0 or 1, or -1 without one. Stops at the end of an isolate opened before
/// `classes` when `inside`. Rules P2 and P3.
private int firstStrong(const(BidiClass)[] classes, bool inside = false)
{
    int depth;
    foreach (BidiClass c; classes)
    {
        if (isInitiator(c))
        {
            ++depth;
        }
        else if (c == BidiClass.PDI)
        {
            if (depth == 0 && inside)
            {
                return -1;
            }
            depth -= depth > 0 ? 1 : 0;
        }
        else if (depth == 0 && (c == BidiClass.L || c == BidiClass.R || c == BidiClass.AL))
        {
            return c == BidiClass.L ? 0 : 1;
        }
    }
    return -1;
}

/// Index of the end of each isolate at its start and the other way around, or `size_t.max` without one. Rule BD9.
private size_t[] isolateEnds(const(BidiClass)[] classes)
{
    size_t[] ends = new size_t[classes.length];
    ends[] = size_t.max;
    size_t[] open;
    foreach (size_t i, BidiClass c; classes)
    {
        if (isInitiator(c))
        {
            open ~= i;
        }
        else if (c == BidiClass.PDI && open.length > 0)
        {
            ends[i] = open[$ - 1];
            ends[open[$ - 1]] = i;
            open = open[0 .. $ - 1];
        }
    }
    return ends;
}

/// Levels of the characters `chars` of one paragraph at level `base`, with `classes` their bidi classes.
private ubyte[] paragraphLevels(const(dchar)[] chars, const(BidiClass)[] classes, ubyte base)
{
    ubyte[] levels = new ubyte[chars.length];
    BidiClass[] types = classes.dup;
    size_t[] ends = isolateEnds(classes);
    explicitLevels(classes, ends, base, levels, types);
    const(ubyte)[] embedded = levels.idup; // sequences look at each other as they were

    size_t[] kept; // characters left after rule X9
    foreach (size_t i, BidiClass c; classes)
    {
        if (isExplicit(c) == false && c != BidiClass.BN)
        {
            kept ~= i;
        }
    }
    size_t[] runStart; // index into `kept` where each level run starts, then the end
    size_t[] runOf = new size_t[chars.length];
    foreach (size_t k, size_t i; kept)
    {
        if (k == 0 || embedded[i] != embedded[kept[k - 1]])
        {
            runStart ~= k;
        }
        runOf[i] = runStart.length - 1;
    }
    runStart ~= kept.length;
    foreach (size_t r; 0 .. runStart.length - 1)
    {
        size_t head = kept[runStart[r]];
        if (classes[head] == BidiClass.PDI && ends[head] != size_t.max)
        {
            continue; // goes on from the run its isolate starts in
        }
        // runs joined over the isolates between them, rule BD13
        size_t[] seq;
        size_t at = r;
        while (true)
        {
            seq ~= kept[runStart[at] .. runStart[at + 1]];
            size_t tail = seq[$ - 1];
            if (isInitiator(classes[tail]) == false || ends[tail] == size_t.max)
            {
                break;
            }
            at = runOf[ends[tail]];
        }
        ubyte level = embedded[head];
        ubyte before = runStart[r] > 0 ? embedded[kept[runStart[r] - 1]] : base;
        bool open = isInitiator(classes[seq[$ - 1]]);
        ubyte after = open == false && runStart[at + 1] < kept.length ? embedded[kept[runStart[at + 1]]] : base;
        resolveSequence(chars, classes, seq, level, strongOf(before > level ? before : level),
            strongOf(after > level ? after : level), types);
        foreach (size_t i; seq)
        {
            levels[i] += implicitStep(level, types[i]);
        }
    }

    // rule L1, for all but the end of a wrapped line
    bool trailing = true;
    foreach_reverse (size_t i, BidiClass c; classes)
    {
        if (c == BidiClass.B || c == BidiClass.S)
        {
            trailing = true;
        }
        else if (trailsLine(c) == false)
        {
            trailing = false;
        }
        if (trailing)
        {
            levels[i] = base;
        }
    }
    // dropped characters stay with the one before, so they do not split a word
    foreach (size_t i, BidiClass c; classes)
    {
        if (isExplicit(c) || c == BidiClass.BN)
        {
            levels[i] = i > 0 ? levels[i - 1] : base;
        }
    }
    return levels;
}

/// Letter class running in the direction of `level`.
private BidiClass strongOf(ubyte level)
{
    return level % 2 == 1 ? BidiClass.R : BidiClass.L;
}

/// What a character of resolved class `c` adds to its embedding `level`. Rules I1 and I2.
private ubyte implicitStep(ubyte level, BidiClass c)
{
    if (level % 2 == 1)
    {
        return c == BidiClass.R ? 0 : 1;
    }
    return c == BidiClass.L ? 0 : c == BidiClass.R ? 1 : 2;
}

/// Fills `levels` and `types` from the embeddings, overrides and isolates in `classes`. Rules X1 to X8.
private void explicitLevels(const(BidiClass)[] classes, const(size_t)[] ends, ubyte base, ubyte[] levels,
    BidiClass[] types)
{
    /// Embedding, override or isolate that is open.
    static struct Status
    {
        ubyte level;        /// level of what is in it
        BidiClass forced;   /// class an override gives its characters, `ON` for none
        bool isolate;       /// started by an isolate
    }

    Status[maxDepth + 2] stack;
    size_t top;
    int overIsolates;
    int overEmbeddings;
    int validIsolates;
    stack[0] = Status(base, BidiClass.ON, false);

    /// Next level above `l` running right to left if `rtl`, else left to right.
    static int above(ubyte l, bool rtl)
    {
        return rtl ? (l + 1) | 1 : (l + 2) & ~1;
    }

    /// Takes the level and override of what is open.
    void apply(size_t i)
    {
        levels[i] = stack[top].level;
        if (stack[top].forced != BidiClass.ON)
        {
            types[i] = stack[top].forced;
        }
    }

    foreach (size_t i, BidiClass c; classes)
    {
        switch (c)
        {
        case BidiClass.RLE:
        case BidiClass.LRE:
        case BidiClass.RLO:
        case BidiClass.LRO:
            levels[i] = stack[top].level;
            int next = above(stack[top].level, c == BidiClass.RLE || c == BidiClass.RLO);
            if (next <= maxDepth && overIsolates == 0 && overEmbeddings == 0)
            {
                BidiClass forced = c == BidiClass.RLO ? BidiClass.R : c == BidiClass.LRO ? BidiClass.L : BidiClass.ON;
                stack[++top] = Status(cast(ubyte) next, forced, false);
            }
            else if (overIsolates == 0)
            {
                ++overEmbeddings;
            }
            break;
        case BidiClass.RLI:
        case BidiClass.LRI:
        case BidiClass.FSI:
            apply(i);
            size_t end = ends[i] == size_t.max ? classes.length : ends[i];
            bool rtl = c == BidiClass.RLI
                || (c == BidiClass.FSI && firstStrong(classes[i + 1 .. end], true) == 1);
            int next = above(stack[top].level, rtl);
            if (next <= maxDepth && overIsolates == 0 && overEmbeddings == 0)
            {
                ++validIsolates;
                stack[++top] = Status(cast(ubyte) next, BidiClass.ON, true);
            }
            else
            {
                ++overIsolates;
            }
            break;
        case BidiClass.PDI:
            if (overIsolates > 0)
            {
                --overIsolates;
            }
            else if (validIsolates > 0)
            {
                overEmbeddings = 0;
                while (stack[top].isolate == false)
                {
                    --top;
                }
                --top;
                --validIsolates;
            }
            apply(i);
            break;
        case BidiClass.PDF:
            levels[i] = stack[top].level;
            if (overIsolates > 0)
            {
                break;
            }
            if (overEmbeddings > 0)
            {
                --overEmbeddings;
            }
            else if (stack[top].isolate == false && top > 0)
            {
                --top;
            }
            break;
        case BidiClass.B:
            levels[i] = base;
            break;
        case BidiClass.BN:
            levels[i] = stack[top].level;
            break;
        default:
            apply(i);
            break;
        }
    }
}

/// Resolves the `types` of the characters `seq` to L, R, EN or AN. They follow each other at one `level`, between text
/// in the directions `sos` and `eos`. Rules W1 to N2.
private void resolveSequence(const(dchar)[] chars, const(BidiClass)[] classes, const(size_t)[] seq, ubyte level,
    BidiClass sos, BidiClass eos, BidiClass[] types)
{
    BidiClass[] t = new BidiClass[seq.length];
    bool[] marks = new bool[seq.length];
    foreach (size_t k, size_t i; seq)
    {
        t[k] = types[i];
        marks[k] = classes[i] == BidiClass.NSM;
    }

    BidiClass before = sos; // W1
    foreach (ref BidiClass c; t)
    {
        if (c == BidiClass.NSM)
        {
            c = before;
        }
        before = isInitiator(c) || c == BidiClass.PDI ? BidiClass.ON : c;
    }

    BidiClass strong = sos; // W2 and W3
    foreach (ref BidiClass c; t)
    {
        if (c == BidiClass.L || c == BidiClass.R || c == BidiClass.AL)
        {
            strong = c;
            c = c == BidiClass.AL ? BidiClass.R : c;
        }
        else if (c == BidiClass.EN && strong == BidiClass.AL)
        {
            c = BidiClass.AN;
        }
    }

    for (size_t k = 1; k + 1 < t.length; ++k) // W4
    {
        bool between = t[k - 1] == t[k + 1];
        if (between && ((t[k] == BidiClass.ES && t[k - 1] == BidiClass.EN)
            || (t[k] == BidiClass.CS && (t[k - 1] == BidiClass.EN || t[k - 1] == BidiClass.AN))))
        {
            t[k] = t[k - 1];
        }
    }

    size_t at; // W5 and W6
    while (at < t.length)
    {
        size_t from = at;
        while (at < t.length && t[at] == BidiClass.ET)
        {
            ++at;
        }
        if (at == from)
        {
            if (t[at] == BidiClass.ES || t[at] == BidiClass.CS)
            {
                t[at] = BidiClass.ON;
            }
            ++at;
            continue;
        }
        bool number = (from > 0 && t[from - 1] == BidiClass.EN) || (at < t.length && t[at] == BidiClass.EN);
        t[from .. at] = number ? BidiClass.EN : BidiClass.ON;
    }

    strong = sos; // W7
    foreach (ref BidiClass c; t)
    {
        if (c == BidiClass.L || c == BidiClass.R)
        {
            strong = c;
        }
        else if (c == BidiClass.EN && strong == BidiClass.L)
        {
            c = BidiClass.L;
        }
    }

    BidiClass own = strongOf(level);
    resolveBrackets(chars, seq, own, sos, marks, t);

    at = 0; // N1 and N2
    while (at < t.length)
    {
        size_t from = at;
        while (at < t.length && isNeutral(t[at]))
        {
            ++at;
        }
        if (at == from)
        {
            ++at;
            continue;
        }
        BidiClass left = from > 0 ? directionOf(t[from - 1]) : sos;
        BidiClass right = at < t.length ? directionOf(t[at]) : eos;
        t[from .. at] = left == right ? left : own;
    }

    foreach (size_t k, size_t i; seq)
    {
        types[i] = t[k];
    }
}

/// Direction neutrals see in class `c`, where numbers count as right to left, or `ON` for none.
private BidiClass directionOf(BidiClass c)
{
    return c == BidiClass.EN || c == BidiClass.AN || c == BidiClass.R ? BidiClass.R
        : c == BidiClass.L ? BidiClass.L : BidiClass.ON;
}

/// Gives both brackets of a pair one direction in `t`, the classes of the characters `seq`. `own` is the direction of
/// the text around, `marks` tells combining marks. Rule N0.
private void resolveBrackets(const(dchar)[] chars, const(size_t)[] seq, BidiClass own, BidiClass sos,
    const(bool)[] marks, BidiClass[] t)
{
    import std.algorithm.sorting : sort;

    /// Opening bracket waiting for its other half.
    static struct Open
    {
        dchar closer; /// bracket that ends it
        size_t at;    /// index into `t`
    }

    Open[63] stack;
    size_t depth;
    size_t[2][] pairs;
    scan: foreach (size_t k, size_t i; seq)
    {
        if (t[k] != BidiClass.ON)
        {
            continue;
        }
        bool opens;
        dchar closer = bracketOf(chars[i], opens);
        if (closer == dchar.init)
        {
            continue;
        }
        if (opens)
        {
            if (depth == stack.length)
            {
                break scan;
            }
            stack[depth++] = Open(closer, k);
            continue;
        }
        foreach_reverse (size_t d; 0 .. depth)
        {
            if (stack[d].closer == closer)
            {
                pairs ~= [stack[d].at, k];
                depth = d;
                break;
            }
        }
    }
    sort!((ref const size_t[2] a, ref const size_t[2] b) => a[0] < b[0])(pairs);

    foreach (ref const size_t[2] p; pairs)
    {
        bool same;
        bool other;
        foreach (BidiClass c; t[p[0] + 1 .. p[1]])
        {
            BidiClass d = directionOf(c);
            same |= d == own;
            other |= d != own && d != BidiClass.ON;
        }
        if (same == false && other == false)
        {
            continue;
        }
        BidiClass to = own;
        if (same == false)
        {
            BidiClass context = sos;
            foreach_reverse (BidiClass c; t[0 .. p[0]])
            {
                if (directionOf(c) != BidiClass.ON)
                {
                    context = directionOf(c);
                    break;
                }
            }
            to = context != own ? context : own;
        }
        foreach (size_t end; p)
        {
            t[end] = to;
            for (size_t k = end + 1; k < t.length && marks[k]; ++k)
            {
                t[k] = to;
            }
        }
    }
}

/// Closing bracket of the pair `c` is part of, with `opens` set if `c` is the opening one, or `dchar.init` for other
/// characters.
private dchar bracketOf(dchar c, out bool opens)
{
    // the angle brackets U+2329 and U+232A are the same as U+3008 and U+3009
    c = c == 0x2329 ? 0x3008 : c == 0x232A ? 0x3009 : c;
    for (size_t i = 0; i < bracketPairs.length; i += 2)
    {
        if (c == bracketPairs[i] || c == bracketPairs[i + 1])
        {
            opens = c == bracketPairs[i];
            return bracketPairs[i + 1];
        }
    }
    return dchar.init;
}

version (unittest)
{
    /// `s` in the order it shows on one line, without mirroring.
    private string shown(string s)
    {
        import std.algorithm.mutation : reverse;
        import std.conv : to;

        BidiText t = resolveBidi(s);
        if (t.levels.length == 0)
        {
            return s;
        }
        LevelRun[] runs;
        foreach (size_t i, ubyte l; t.levels)
        {
            if (runs.length == 0 || runs[$ - 1].level != l)
            {
                runs ~= LevelRun(i, i, l);
            }
            ++runs[$ - 1].last;
        }
        visualOrder(runs);
        dstring o;
        foreach (ref const LevelRun r; runs)
        {
            dchar[] part = s[r.first .. r.last].to!(dchar[]);
            if (r.level % 2 == 1)
            {
                reverse(part);
            }
            o ~= part;
        }
        return o.to!string;
    }
}

// Words, numbers, brackets and isolates show in the right order, and plain text has no levels.
unittest
{
    assert(resolveBidi("plain, 12 é").levels.length == 0 && resolveBidi("").levels.length == 0);
    assert(shown("abc אבג def") == "abc גבא def");
    assert(shown("אבג abc דהו") == "והד abc גבא");
    assert(shown("אבג 123 דהו") == "והד 123 גבא", "numbers stay left to right");
    assert(shown("abc (אבג) def") == "abc (גבא) def");
    assert(shown("אבג (abc) דהו") == "והד )abc( גבא");
    assert(shown("a \u2067אב, c\u2069 d") == "a \u2067c ,בא\u2069 d");
    assert(resolveBidi("bad\xff אב").levels == [0, 0, 0, 0, 0, 1, 1, 1, 1], "invalid UTF-8");
}

// Each paragraph runs the way of its own first letter, and spaces before a tab or at the end stay on its side.
unittest
{
    BidiText t = resolveBidi("abc\nאב 1\n");
    assert(t.paragraphs == [BidiParagraph(0, 4, 0), BidiParagraph(4, 11, 1)]);
    assert(t.paragraphLevel(0) == 0 && t.paragraphLevel(6) == 1 && t.paragraphLevel(99) == 1);
    assert(t.levels == [0, 0, 0, 0, 1, 1, 1, 1, 1, 2, 1]);
    assert(resolveBidi("a אב \tב ").levels == [0, 0, 1, 1, 1, 1, 0, 0, 1, 1, 0]);
    assert(rightToLeft("12, אב") && rightToLeft("abc אב") == false && rightToLeft("12") == false);
    assert(rightToLeft("\u2066abc\u2069 אב") && rightToLeft("\nאב") == false);
}
