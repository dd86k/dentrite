/// Text by lines with undo, edit events, highlighting and marks, shown and edited by any number of text areas.
///
/// Undo keeps each step as the text removed and inserted at a place, so history costs what was typed. Steps made
/// in a text area also keep its selection from before the edit, which undoing puts back in the area undoing.
/// NOTE: edits drop `\r` and turn tabs into spaces, see `clean`.
module dentrite.textdoc;

import dentrite.signals : Signal, batch, signal;
import std.algorithm.comparison : max, min;
import std.array : join, replaceInPlace, split;
import std.string : indexOf, lastIndexOf;

/// Place in the text: line and byte offset in it.
struct TextPos
{
    size_t line; /// line index
    size_t col;  /// byte offset in the line

    /// Compares by line, then by byte offset.
    int opCmp(const TextPos o) const
    {
        if (line != o.line)
        {
            return line < o.line ? -1 : 1;
        }
        return col < o.col ? -1 : col > o.col ? 1 : 0;
    }
}

/// Text from `start` to `end`, in order.
struct TextRange
{
    TextPos start; /// first position
    TextPos end;   /// position after the last character

    /// Range between `a` and `b`, in either order.
    this(TextPos a, TextPos b)
    {
        start = min(a, b);
        end = max(a, b);
    }
}

/// Selection of a text area: the caret and the other end, equal for none.
struct TextSelection
{
    TextPos anchor; /// end that stays while extending
    TextPos caret;  /// end that moves

    /// Selected range, in order.
    TextRange range() const
    {
        return TextRange(anchor, caret);
    }

    /// True if nothing is selected.
    bool empty() const
    {
        return anchor == caret;
    }
}

/// One change, as listeners of `TextDocument.subscribe` get it.
struct TextEdit
{
    TextRange removed; /// replaced range, in positions from before the edit
    string inserted;   /// text put at `removed.start`, lines joined with `\n`
    TextPos end;       /// end of the inserted text, in positions from after the edit

    /// `p` after this edit: kept before it, at `end` inside it, shifted after it.
    TextPos map(TextPos p) const
    {
        if (p <= removed.start)
        {
            return p;
        }
        if (p < removed.end)
        {
            return end;
        }
        if (p.line == removed.end.line)
        {
            return TextPos(end.line, end.col + p.col - removed.end.col);
        }
        return TextPos(p.line - removed.end.line + end.line, p.col);
    }
}

/// Kind of a highlighted piece of text, colored by the text area style.
enum Token : ubyte
{
    plain,     /// default text color
    keyword,   /// language keyword
    type,      /// type name
    call,      /// function name
    str,       /// string or character literal
    number,    /// number literal
    comment,   /// comment
    operator,  /// operator or punctuation
    constant,  /// named constant, such as true or null
    directive, /// preprocessor line, pragma or shebang
    attribute, /// attribute or annotation
}

/// Bytes `from .. to` of a line in a token kind, a named style or both. One made by `wholeLine` styles the line
/// under its other spans.
struct TextSpan
{
    size_t from;  /// first byte
    size_t to;    /// one past the last byte
    Token token;  /// kind, for the color
    string style; /// `SpanStyle` variant, such as `code`, or null
    bool line;    /// `style` is for the whole line, the other fields do not count

    /// Span giving the whole line `style`, also an empty one: `TextSpan.wholeLine("heading1")`. The background
    /// fills the width of the text area. A line takes the first of these.
    static TextSpan wholeLine(string style)
    {
        return TextSpan(0, 0, Token.plain, style, true);
    }
}

/// Spans of `line`, bytes in none are plain. `state` comes in as the state the line above ended in, 0 on the
/// first line, and goes out as the state this line ends in, for block comments and other constructs across
/// lines. Same line and state in, same spans and state out, so unchanged lines below an edit are kept.
alias Highlighter = TextSpan[] delegate(string line, ref uint state);

/// How bad a mark is, which picks its underline.
enum Severity : ubyte
{
    hint,    /// dotted
    info,    /// straight
    warning, /// wavy
    error,   /// wavy
}

/// Underlined range with a message, such as a compiler error. Marks move with edits.
struct TextMark
{
    TextRange range;   /// marked text, a point marks the character after it
    Severity severity; /// underline kind
    string message;    /// tooltip text, or null
}

/// Kinds of edits, so typing and deleting in a row undo as one step.
package(dentrite) enum EditKind
{
    other,    /// anything else, never merged
    typing,   /// inserting typed characters
    deleting, /// backspace or delete
}

/// Undo step: `inserted` sits at `at` where `removed` was.
private struct Step
{
    TextPos at;       /// start of both texts
    string removed;   /// text before the edit
    string inserted;  /// text after the edit
    TextPos anchor;   /// selection end before the edit, of the text area that made it
    TextPos caret;    /// caret before the edit
    bool selected;    /// made in a text area, so `anchor` and `caret` are set
    EditKind kind;    /// kind, for merging
    bool joined;      /// undone and redone along with the step before it
}

/// Highlighted line: its spans and the states around it.
private struct Lit
{
    TextSpan[] spans; /// spans, tidied
    string style;     /// style of the whole line, or null
    uint start;       /// state from the line above
    uint end;         /// state after this line
    bool done;        /// spans match the line text
}

/// Most undo steps kept.
private enum undoDepth = 500;

/// `s` without `\r` and with tabs as spaces to the next multiple of 4 columns.
package(dentrite) string clean(string s)
{
    if (s.indexOf('\r') < 0 && s.indexOf('\t') < 0)
    {
        return s;
    }
    char[] o;
    size_t col;
    foreach (char c; s)
    {
        if (c == '\r')
        {
            continue;
        }
        if (c == '\t')
        {
            size_t n = 4 - col % 4;
            foreach (size_t k; 0 .. n)
            {
                o ~= ' ';
            }
            col += n;
            continue;
        }
        o ~= c;
        col = c == '\n' ? 0 : col + 1;
    }
    return o.idup;
}

/// Lines of `s`, at least one.
private string[] linesOf(string s)
{
    string[] ls = clean(s).split("\n");
    return ls.length == 0 ? [""] : ls;
}

/// Position after `s` put at `at`.
private TextPos endOf(TextPos at, string s)
{
    ptrdiff_t last = s.lastIndexOf('\n');
    if (last < 0)
    {
        return TextPos(at.line, at.col + s.length);
    }
    size_t breaks;
    foreach (char c; s)
    {
        breaks += c == '\n';
    }
    return TextPos(at.line + breaks, s.length - last - 1);
}

/// True if the first line break of `s` is `\r\n`.
private bool breaksCRLF(string s)
{
    ptrdiff_t i = s.indexOf('\n');
    return i > 0 && s[i - 1] == '\r';
}

/// Text shared by text areas: lines, undo, and listeners told of every edit. Build one with `new
/// TextDocument(text)` and pass it to `textArea`.
final class TextDocument
{
    private string[] ls = [""];  /// lines without breaks
    private bool crlfBreaks;     /// joins with `\r\n`
    private string joined;       /// text as last joined, null when stale
    private Step[] undos;        /// steps to undo, latest last
    private Step[] redos;        /// undone steps, latest last
    private bool sealed = true;  /// the next edit starts a new undo step
    private Signal!ulong rev;    /// edit count
    private void delegate(ref const TextEdit)[] listeners; /// told of every edit
    private void delegate(bool)[] restyled; /// told when spans or marks change without an edit, true for spans
    private Highlighter hl;      /// spans of each line, or null
    private Lit[] lit;           /// highlighted lines, empty without a highlighter
    private size_t litTo;        /// lines before this one are highlighted
    private TextMark[] markList; /// marks by start

    /// Document holding `text`, with CRLF breaks if its first break is one.
    this(string text = null)
    {
        rev = signal(0UL);
        ls = linesOf(text);
        crlfBreaks = breaksCRLF(text);
    }

    /// Number of lines, at least one.
    size_t lineCount()
    {
        return ls.length;
    }

    /// Line `i` without its break.
    string line(size_t i)
    {
        return ls[i];
    }

    /// Whole text, joined on demand and kept until the next edit.
    string text()
    {
        if (joined is null)
        {
            joined = ls.join(crlfBreaks ? "\r\n" : "\n");
        }
        return joined;
    }

    /// True if `text` joins lines with `\r\n`.
    bool crlf()
    {
        return crlfBreaks;
    }

    /// Joins lines with `\r\n` in `text` when `on`, else `\n`.
    void crlf(bool on)
    {
        crlfBreaks = on;
        joined = null;
    }

    /// Edits so far, tracked by the running effect. Compare to a saved one for a modified flag.
    ulong revision()
    {
        return rev.get;
    }

    /// Position after the last character.
    TextPos end()
    {
        return TextPos(ls.length - 1, ls[$ - 1].length);
    }

    /// `p` moved inside the text.
    TextPos clamp(TextPos p)
    {
        size_t l = min(p.line, ls.length - 1);
        return TextPos(l, min(p.col, ls[l].length));
    }

    /// Text in `r`, lines joined with `\n`.
    string slice(TextRange r)
    {
        TextPos a = clamp(r.start);
        TextPos b = clamp(r.end);
        if (a.line == b.line)
        {
            return ls[a.line][a.col .. b.col];
        }
        string[] parts = [ls[a.line][a.col .. $]];
        parts ~= ls[a.line + 1 .. b.line];
        parts ~= ls[b.line][0 .. b.col];
        return parts.join("\n");
    }

    /// Replaces `r` with `s` as one undo step, and returns the end of the inserted text.
    TextPos replace(TextRange r, string s)
    {
        return edit(r, s, EditKind.other, TextPos.init, TextPos.init, false);
    }

    /// Adds `s` at the end as one undo step, for logs.
    void append(string s)
    {
        replace(TextRange(end, end), s);
    }

    /// Replaces the whole text and clears the history, for opening a file. CRLF breaks as in the constructor.
    void load(string text)
    {
        TextRange all = TextRange(TextPos(0, 0), end);
        ls = linesOf(text);
        crlfBreaks = breaksCRLF(text);
        joined = null;
        undos = null;
        redos = null;
        sealed = true;
        tell(TextEdit(all, ls.join("\n"), end));
    }

    /// True if there is something to undo.
    bool canUndo()
    {
        return undos.length > 0;
    }

    /// True if there is something to redo.
    bool canRedo()
    {
        return redos.length > 0;
    }

    /// Goes back one step, false if there was none.
    bool undo()
    {
        TextPos a;
        TextPos c;
        return undoStep(a, c);
    }

    /// Redoes the last undone step, false if there was none.
    bool redo()
    {
        TextPos a;
        TextPos c;
        return redoStep(a, c);
    }

    /// Highlighter of the lines, or null.
    Highlighter highlighter()
    {
        return hl;
    }

    /// Colors the lines with `h`, null for plain text.
    void highlighter(Highlighter h)
    {
        hl = h;
        lit = h is null ? null : new Lit[ls.length];
        litTo = 0;
        restyle(true);
    }

    /// Highlights line `from` and those below again, for a highlighter that reads outside data that changed.
    void rehighlight(size_t from = 0)
    {
        foreach (ref Lit l; lit[min(from, lit.length) .. $])
        {
            l.done = false;
        }
        litTo = min(litTo, from);
        restyle(true);
    }

    /// Spans of line `i`, highlighting the lines above it first if needed. Null without a highlighter.
    const(TextSpan)[] spans(size_t i)
    {
        if (hl is null || i >= ls.length)
        {
            return null;
        }
        while (litTo <= i)
        {
            uint st = litTo == 0 ? 0 : lit[litTo - 1].end;
            if (lit[litTo].done && lit[litTo].start == st)
            {
                while (litTo < lit.length && lit[litTo].done)
                {
                    ++litTo;
                }
                continue;
            }
            uint end = st;
            TextSpan[] made = hl(ls[litTo], end);
            lit[litTo] = Lit(tidy(made, ls[litTo].length), lineStyleOf(made), st, end, true);
            ++litTo;
        }
        return lit[i].spans;
    }

    /// Style of the whole line `i`, from `TextSpan.wholeLine`, or null. Highlights like `spans`.
    string lineStyle(size_t i)
    {
        spans(i);
        return i < lit.length ? lit[i].style : null;
    }

    /// Marks, ordered by start.
    const(TextMark)[] marks()
    {
        return markList;
    }

    /// Replaces the marks, as when a compiler reports again. Ranges past the end are clamped.
    void setMarks(const(TextMark)[] ms)
    {
        markList = null;
        foreach (ref const TextMark m; ms)
        {
            markList ~= TextMark(TextRange(clamp(m.range.start), clamp(m.range.end)), m.severity, m.message);
        }
        sortMarks();
        restyle(false);
    }

    /// Calls `fn` with true after the highlighter or the highlighted lines changed without an edit, with false
    /// after the marks did.
    package(dentrite) void watchStyle(void delegate(bool) fn)
    {
        restyled ~= fn;
    }

    /// Stops calling `fn`.
    package(dentrite) void unwatchStyle(void delegate(bool) fn)
    {
        void delegate(bool)[] kept;
        foreach (void delegate(bool) l; restyled)
        {
            if (l !is fn)
            {
                kept ~= l;
            }
        }
        restyled = kept;
    }

    /// Calls `fn` after every edit, before `revision` changes.
    void subscribe(void delegate(ref const TextEdit) fn)
    {
        listeners ~= fn;
    }

    /// Stops calling `fn`.
    void unsubscribe(void delegate(ref const TextEdit) fn)
    {
        void delegate(ref const TextEdit)[] kept;
        foreach (void delegate(ref const TextEdit) l; listeners)
        {
            if (l !is fn)
            {
                kept ~= l;
            }
        }
        listeners = kept;
    }

    /// Lines, valid until the next edit.
    package(dentrite) const(string)[] lines()
    {
        return ls;
    }

    /// Replaces `r` with `s` as an undo step of `kind`, merged into the last one while typing or deleting goes on
    /// where it ended. `anchor` and `caret` are the editing area's selection if `selected`. Returns the end of
    /// the inserted text.
    package(dentrite) TextPos edit(TextRange r, string s, EditKind kind, TextPos anchor, TextPos caret,
        bool selected)
    {
        r = TextRange(clamp(r.start), clamp(r.end));
        s = clean(s);
        string removed = slice(r);
        TextEdit e = change(r, s);
        record(Step(r.start, removed, s, anchor, caret, selected, kind));
        tell(e);
        return e.end;
    }

    /// Moves `r` to `to`, a place outside of it, or puts a copy there when `copy`, as one undo step. `anchor` and
    /// `caret` are the editing area's selection. Returns where the text went.
    package(dentrite) TextRange carry(TextRange r, TextPos to, bool copy, TextPos anchor, TextPos caret)
    {
        TextRange put;
        batch(() {
            string s = slice(r);
            if (copy == false)
            {
                edit(r, "", EditKind.other, anchor, caret, true);
                to = TextEdit(r, "", r.start).map(to);
            }
            put = TextRange(to, edit(TextRange(to, to), s, EditKind.other, anchor, caret, true));
            undos[$ - 1].joined = copy == false;
        });
        return put;
    }

    /// Ends the undo step being merged into, after the caret moved.
    package(dentrite) void seal()
    {
        sealed = true;
    }

    /// Undoes one step, with those joined to it, and gives the selection to show, false if there was none.
    package(dentrite) bool undoStep(out TextPos anchor, out TextPos caret)
    {
        if (undos.length == 0)
        {
            return false;
        }
        TextSelection sel;
        batch(() {
            bool more = true;
            while (more)
            {
                Step st = undos[$ - 1];
                undos = undos[0 .. $ - 1];
                redos ~= st;
                sealed = true;
                TextEdit e = change(TextRange(st.at, endOf(st.at, st.inserted)), st.removed);
                sel = st.selected ? TextSelection(st.anchor, st.caret) : TextSelection(st.at, e.end);
                more = st.joined;
                tell(e);
            }
        });
        anchor = sel.anchor;
        caret = sel.caret;
        return true;
    }

    /// Redoes one step, with those joined to it, and gives the caret after it, false if there was none.
    package(dentrite) bool redoStep(out TextPos anchor, out TextPos caret)
    {
        if (redos.length == 0)
        {
            return false;
        }
        TextPos at;
        batch(() {
            bool more = true;
            while (more)
            {
                Step st = redos[$ - 1];
                redos = redos[0 .. $ - 1];
                undos ~= st;
                sealed = true;
                TextEdit e = change(TextRange(st.at, endOf(st.at, st.removed)), st.inserted);
                at = e.end;
                more = redos.length > 0 && redos[$ - 1].joined;
                tell(e);
            }
        });
        anchor = caret = at;
        return true;
    }

    /// Puts clean `s` in place of `r` without history or listeners.
    private TextEdit change(TextRange r, string s)
    {
        string post = ls[r.end.line][r.end.col .. $];
        string[] mid = (ls[r.start.line][0 .. r.start.col] ~ s ~ post).split("\n");
        if (mid.length == 0)
        {
            mid = [""];
        }
        replaceInPlace(ls, r.start.line, r.end.line + 1, mid);
        joined = null;
        size_t l = r.start.line + mid.length - 1;
        return TextEdit(r, s, TextPos(l, ls[l].length - post.length));
    }

    /// Adds `st` to the history, or merges it into the last step when it goes on typing or deleting there.
    private void record(Step st)
    {
        redos = null;
        bool open = sealed == false && st.kind != EditKind.other && undos.length > 0
            && undos[$ - 1].kind == st.kind;
        sealed = st.kind == EditKind.other;
        if (open)
        {
            Step* last = &undos[$ - 1];
            if (st.kind == EditKind.typing && st.removed.length == 0 && st.at == endOf(last.at, last.inserted))
            {
                last.inserted ~= st.inserted;
                return;
            }
            if (st.kind == EditKind.deleting && st.inserted.length == 0 && last.inserted.length == 0)
            {
                if (endOf(st.at, st.removed) == last.at)
                {
                    last.at = st.at;
                    last.removed = st.removed ~ last.removed;
                    return;
                }
                if (st.at == last.at)
                {
                    last.removed ~= st.removed;
                    return;
                }
            }
        }
        undos ~= st;
        if (undos.length > undoDepth)
        {
            undos = undos[$ - undoDepth .. $];
            // half a move would undo to a text that never was
            while (undos.length > 0 && undos[0].joined)
            {
                undos = undos[1 .. $];
            }
        }
    }

    /// Moves the marks and drops the spans of the lines `e` touched.
    private void follow(ref const TextEdit e)
    {
        bool inserting = e.removed.start == e.removed.end;
        foreach (ref TextMark m; markList)
        {
            bool point = m.range.start == m.range.end;
            TextPos a = inserting && point == false && m.range.start == e.removed.start ? e.end : e.map(m.range.start);
            m.range = TextRange(a, e.map(m.range.end));
        }
        if (hl is null)
        {
            return;
        }
        size_t n = e.end.line - e.removed.start.line + 1;
        replaceInPlace(lit, e.removed.start.line, e.removed.end.line + 1, new Lit[n]);
        litTo = min(litTo, e.removed.start.line);
    }

    /// Orders the marks by start, then by severity.
    private void sortMarks()
    {
        import std.algorithm.sorting : sort;

        markList.sort!((a, b) => a.range.start < b.range.start
            || (a.range.start == b.range.start && a.severity < b.severity));
    }

    /// Tells the style watchers that the spans changed, or the marks.
    private void restyle(bool spans)
    {
        void delegate(bool)[] fns = restyled;
        foreach (void delegate(bool) fn; fns)
        {
            fn(spans);
        }
    }

    /// Tells the listeners of `e`, then bumps the revision.
    private void tell(TextEdit e)
    {
        follow(e);
        void delegate(ref const TextEdit)[] fns = listeners;
        foreach (void delegate(ref const TextEdit) fn; fns)
        {
            fn(e);
        }
        rev.set(rev.peek + 1);
    }
}

/// Style of the first whole line span in `spans`, or null.
private string lineStyleOf(const(TextSpan)[] spans)
{
    foreach (ref const TextSpan s; spans)
    {
        if (s.line)
        {
            return s.style;
        }
    }
    return null;
}

/// `spans` cut to a line `length` bytes long, empty and whole line ones dropped, ordered by start with overlaps
/// cut off.
private TextSpan[] tidy(TextSpan[] spans, size_t length)
{
    import std.algorithm.sorting : sort;

    TextSpan[] o;
    foreach (TextSpan s; spans)
    {
        s.to = min(s.to, length);
        if (s.from < s.to && s.line == false)
        {
            o ~= s;
        }
    }
    o.sort!((a, b) => a.from < b.from);
    size_t kept;
    foreach (TextSpan s; o)
    {
        if (kept > 0 && s.from < o[kept - 1].to)
        {
            s.from = o[kept - 1].to;
            if (s.from >= s.to)
            {
                continue;
            }
        }
        o[kept++] = s;
    }
    return o[0 .. kept];
}

/// Programmatic edits undo, and listeners get ranges.
unittest
{
    TextDocument d = new TextDocument("one\ntwo");
    TextEdit seen;
    d.subscribe((ref const TextEdit e) { seen = e; });
    d.replace(TextRange(TextPos(1, 0), TextPos(1, 3)), "2\nthree");
    assert(d.text == "one\n2\nthree" && d.revision == 1);
    assert(seen.removed.start == TextPos(1, 0) && seen.end == TextPos(2, 5));
    d.undo();
    assert(d.text == "one\ntwo" && d.canRedo);
}

// Lines, cleaning, CRLF kept, order of ranges.
unittest
{
    assert(linesOf("a\r\n\tb\n") == ["a", "    b", ""]);
    assert(linesOf("") == [""]);
    assert(clean("ab\tc") == "ab  c");
    assert(TextPos(1, 0) > TextPos(0, 9) && TextPos(2, 3) < TextPos(2, 4));
    assert(TextRange(TextPos(2, 0), TextPos(1, 4)).start == TextPos(1, 4));
    TextDocument d = new TextDocument("a\r\nb");
    assert(d.crlf && d.text == "a\r\nb" && d.lineCount == 2);
    d.append("\nc");
    assert(d.text == "a\r\nb\r\nc" && d.slice(TextRange(TextPos(0, 0), d.end)) == "a\nb\nc");
    d.load("x\ny");
    assert(d.crlf == false && d.canUndo == false && d.text == "x\ny");
}

// Positions after an edit move with the text after it.
unittest
{
    TextEdit e = TextEdit(TextRange(TextPos(1, 2), TextPos(2, 1)), "xy", TextPos(1, 4));
    assert(e.map(TextPos(1, 2)) == TextPos(1, 2), "kept at the start");
    assert(e.map(TextPos(1, 5)) == TextPos(1, 4), "inside goes to the end");
    assert(e.map(TextPos(2, 3)) == TextPos(1, 6), "same line as the end shifts sideways");
    assert(e.map(TextPos(4, 3)) == TextPos(3, 3), "later lines shift up");
}

// Typing and deleting merge only where the last step ended and until sealed.
unittest
{
    TextDocument d = new TextDocument("");
    TextPos p = d.edit(TextRange(TextPos(0, 0), TextPos(0, 0)), "ab", EditKind.typing, TextPos(0, 0),
        TextPos(0, 0), true);
    p = d.edit(TextRange(p, p), "c", EditKind.typing, p, p, true);
    d.seal();
    d.edit(TextRange(p, p), "d", EditKind.typing, p, p, true);
    d.edit(TextRange(TextPos(0, 3), TextPos(0, 4)), "", EditKind.deleting, TextPos(0, 4), TextPos(0, 4), true);
    d.edit(TextRange(TextPos(0, 2), TextPos(0, 3)), "", EditKind.deleting, TextPos(0, 3), TextPos(0, 3), true);
    assert(d.text == "ab");
    TextPos a;
    TextPos c;
    assert(d.undoStep(a, c) && d.text == "abcd" && c == TextPos(0, 4), "backspaces as one step");
    d.undo();
    assert(d.text == "abc", "sealed apart");
    d.undo();
    assert(d.text == "" && d.canUndo == false, "typing as one step");
}

// Moving text undoes and redoes as one step, both ways across lines, and effects never see it half done.
unittest
{
    import dentrite.signals : Scope, effect, effectScope;

    TextDocument d = new TextDocument("one two\nthree");
    int runs;
    Scope sc = effectScope(() {
        effect(() {
            d.revision;
            ++runs;
            assert(d.text.length == 13, "never without the text that moves");
        });
    });
    TextPos a = TextPos(0, 0);
    TextPos c = TextPos(0, 4);
    TextRange r = d.carry(TextRange(a, c), TextPos(1, 5), false, a, c);
    assert(d.text == "two\nthreeone " && r == TextRange(TextPos(1, 5), TextPos(1, 9)));
    TextPos ua;
    TextPos uc;
    assert(d.undoStep(ua, uc) && d.text == "one two\nthree" && ua == a && uc == c && d.canUndo == false);
    assert(d.redoStep(ua, uc) && d.text == "two\nthreeone " && uc == r.end && d.canRedo == false);
    assert(runs == 4, "once for each");
    sc.dispose();
    d.undo();
    r = d.carry(TextRange(TextPos(0, 4), TextPos(1, 0)), TextPos(0, 0), false, a, c);
    assert(d.text == "two\none three" && r == TextRange(TextPos(0, 0), TextPos(1, 0)), "up, with its line break");
    d.undo();
    r = d.carry(TextRange(TextPos(0, 0), TextPos(0, 3)), TextPos(0, 7), true, a, c);
    assert(d.text == "one twoone\nthree" && r == TextRange(TextPos(0, 7), TextPos(0, 10)), "a copy");
    d.undo();
    assert(d.text == "one two\nthree");
}

// A move cut in two by the history limit is dropped whole.
unittest
{
    TextDocument d = new TextDocument("ab");
    d.carry(TextRange(TextPos(0, 0), TextPos(0, 1)), TextPos(0, 2), false, TextPos.init, TextPos.init);
    foreach (size_t i; 0 .. undoDepth - 1)
    {
        d.append("x");
    }
    while (d.undo())
    {
    }
    assert(d.text == "ba");
}

// Spans come from the state the line above ended in, and an edit highlights again only until the states agree.
unittest
{
    size_t calls;
    // Words are keywords, and text between /* and */ across lines is a comment.
    TextSpan[] lex(string l, ref uint inComment)
    {
        ++calls;
        if (inComment == 1 || l.indexOf("/*") >= 0)
        {
            inComment = l.indexOf("*/") < 0;
            return [TextSpan(0, l.length, Token.comment)];
        }
        return [TextSpan(0, l.length, Token.keyword), TextSpan(1, 0, Token.str)];
    }

    TextDocument d = new TextDocument("a\nb\nc\nd");
    d.highlighter = &lex;
    assert(d.spans(1) == [TextSpan(0, 1, Token.keyword)] && calls == 2,
        "lines up to the one asked, empty spans dropped");
    assert(d.spans(3)[0].token == Token.keyword && calls == 4);
    d.replace(TextRange(TextPos(1, 0), TextPos(1, 1)), "x");
    assert(d.spans(3)[0].token == Token.keyword && calls == 5, "lines below the edit kept");
    d.replace(TextRange(TextPos(1, 0), TextPos(1, 1)), "/*");
    assert(d.spans(3)[0].token == Token.comment && calls == 8, "a comment opened above runs down");
    d.rehighlight(3);
    assert(d.spans(3)[0].token == Token.comment && calls == 9);
    d.highlighter = null;
    assert(d.spans(0) is null);
}

// A whole line span styles the line, empty lines too, and stays out of its spans.
unittest
{
    TextDocument d = new TextDocument("# a\n\nb");
    assert(d.lineStyle(0) is null);
    d.highlighter = (string l, ref uint state) => l == "b" ? null
        : [TextSpan(0, 1, Token.operator), TextSpan.wholeLine("first"), TextSpan.wholeLine("second")];
    assert(d.lineStyle(0) == "first" && d.lineStyle(1) == "first" && d.lineStyle(2) is null && d.lineStyle(9) is null);
    assert(d.spans(0) == [TextSpan(0, 1, Token.operator)] && d.spans(1).length == 0);
}

// Overlapping spans are cut, and marks move with edits.
unittest
{
    assert(tidy([TextSpan(4, 9, Token.str), TextSpan(0, 6, Token.keyword), TextSpan(5, 7, Token.type)], 8)
        == [TextSpan(0, 6, Token.keyword), TextSpan(6, 8, Token.str)]);
    TextDocument d = new TextDocument("let x = y;\nz");
    size_t told;
    d.watchStyle((bool spans) { told += spans == false; });
    d.setMarks([TextMark(TextRange(TextPos(1, 0), TextPos(1, 1)), Severity.error, "z"),
        TextMark(TextRange(TextPos(0, 4), TextPos(0, 5)), Severity.warning, "x"),
        TextMark(TextRange(TextPos(9, 5), TextPos(9, 9)), Severity.hint)]);
    assert(told == 1 && d.marks[0].message == "x" && d.marks[2].range.start == TextPos(1, 1), "ordered and clamped");
    d.replace(TextRange(TextPos(0, 4), TextPos(0, 4)), "my");
    assert(d.marks[0].range == TextRange(TextPos(0, 6), TextPos(0, 7)), "typing at the start moves it");
    d.replace(TextRange(TextPos(0, 7), TextPos(0, 7)), "s");
    assert(d.marks[0].range.end == TextPos(0, 7), "typing at the end leaves it");
    d.replace(TextRange(TextPos(0, 10), TextPos(0, 10)), "\n");
    assert(d.marks[1].range.start == TextPos(2, 0), "lines below shift");
}
