/// Text mixing styles and links in one flow that wraps as a whole, such as a sentence with a link in it.
module dentrite.widgets.richtext;

import dentrite.access : AccessParts;
import dentrite.node;
import dentrite.signals : effect;
import dentrite.text;
import dentrite.widgets.label : TextAlign, TextStyle;
import dentrite.widgets.link : LinkStyle;
import std.algorithm.comparison : max, min;
import std.algorithm.searching : canFind;
import std.math : round;

/// Part of a rich text. Build it with `span` or `linkSpan`.
struct RichSpan
{
    string text;                /// text shown
    string variant;             /// TextStyle variant, null for the one of the whole text
    bool isLink;                /// takes clicks and focus
    string url;                 /// address a link opens, null for none
    void delegate() onActivate; /// runs in place of opening `url`
    string tooltip;             /// shown while the pointer rests on a link
}

/// Text in TextStyle `variant`: `span("not", "strong")`.
RichSpan span(string text, string variant = null)
{
    return RichSpan(text, variant);
}

/// Link opening `url` with the system's handler, or running `onActivate` instead. Its font comes from `variant` and
/// its colors and underline from `LinkStyle`.
RichSpan linkSpan(string text, string url = null, void delegate() onActivate = null, string tooltip = null,
    string variant = null)
{
    return RichSpan(text, variant, true, url, onActivate, tooltip);
}

/// Styled text with links. Build it with `richText`.
///
/// Every line is as tall as the tallest font used. Only the links take the pointer, a press beside them goes to what
/// is below, such as a list row. Tab stops at each link, Enter and Space open it.
final class RichText : Node, FocusScope, AccessParts
{
    /// Glyphs of a span on one line.
    private static struct Piece
    {
        size_t span;  /// index into `spans`
        size_t first; /// first glyph in `run`
        size_t last;  /// one past the last glyph
        Rect r;       /// place in the node, a line tall
    }

    string variant;           /// TextStyle variant of spans without one
    bool wrap;                /// break lines to fit
    TextAlign align_;         /// placement in a wider box
    private RichSpan[] spans; /// parts in order
    private size_t[] links;   /// indices of the links in `spans`
    private string text;      /// all of the text
    private ShapedRun run;    /// shaped content
    private Line[] lines;     /// wrapped lines
    private size_t[] starts;  /// first glyph of each span, then the end
    private float lineH = 0;  /// line height
    private float ascent = 0; /// distance from a line's top to its baseline
    private Piece[] pieces;   /// what each line shows, for `placedW`
    private float placedW;    /// width `pieces` were aligned in, NaN when stale
    private size_t current;   /// link with the node's focus, index into `links`
    private ptrdiff_t hot = -1;  /// link under the pointer, or -1
    private ptrdiff_t held = -1; /// link pressed, or -1

    /// Creates an empty text.
    this(string variant, bool wrap, TextAlign align_)
    {
        this.variant = variant;
        this.wrap = wrap;
        this.align_ = align_;
        cursor = CursorShape.pointer;
    }

    /// Replaces the content. The focus stays on the link with the same number.
    void setSpans(RichSpan[] next)
    {
        bool same = next.length == spans.length;
        for (size_t i = 0; same && i < next.length; ++i)
        {
            same = next[i].text == spans[i].text && next[i].variant == spans[i].variant
                && next[i].isLink == spans[i].isLink;
        }
        spans = next.dup;
        if (same)
        {
            return;
        }
        text = null;
        links = null;
        foreach (size_t i, ref RichSpan s; spans)
        {
            text ~= s.text;
            if (s.isLink && s.text.length > 0)
            {
                links ~= i;
            }
        }
        // nothing to hit until the next layout
        run = null;
        pieces = null;
        hot = -1;
        held = -1;
        current = links.length == 0 ? 0 : min(current, links.length - 1);
        interactive = links.length > 0;
        focusable = links.length > 0;
        if (focused && focusable == false)
        {
            tree.services.setFocus(null);
        }
        markNeedsLayout();
    }

    /// Runs link `i`.
    private void activate(size_t i)
    {
        RichSpan s = spans[links[i]];
        if (s.onActivate !is null)
        {
            s.onActivate();
        }
        else if (s.url.length > 0 && tree !is null && tree.services !is null)
        {
            tree.services.openUrl(s.url);
        }
    }

    /// Style of span `s`.
    private TextStyle styleOf(ref RichSpan s)
    {
        return tree.style!TextStyle(s.variant.length > 0 ? s.variant : variant);
    }

    /// Shapes the spans as one run, wraps if allowed, and sizes to the widest line.
    protected override Size performLayout(Constraints c)
    {
        TextSystem t = tree.text;
        TextStyle base = tree.style!TextStyle(variant);
        ascent = t.ascent(base.font, base.size);
        float below = t.lineHeight(base.font, base.size) - ascent;
        FontSpan[] fonts;
        size_t at;
        foreach (ref RichSpan s; spans)
        {
            TextStyle st = styleOf(s);
            fonts ~= FontSpan(at, at + s.text.length, st.font, st.size);
            at += s.text.length;
            float a = t.ascent(st.font, st.size);
            ascent = max(ascent, a);
            below = max(below, t.lineHeight(st.font, st.size) - a);
        }
        lineH = ascent + below;
        run = t.shapeMixed(base.font, base.size, text, fonts, base.features);

        starts = null;
        size_t g;
        foreach (ref FontSpan f; fonts)
        {
            while (g < run.glyphs.length && run.clusters[g] < f.from)
            {
                ++g;
            }
            starts ~= g;
        }
        starts ~= run.glyphs.length;

        float room = wrap ? c.maxW : float.infinity;
        bool cut = run.width / t.ppp > room || text.canFind('\n');
        lines = cut ? .wrap(run, room * t.ppp) : [Line(0, run.glyphs.length, 0, run.width)];
        float w = 0;
        foreach (ref Line l; lines)
        {
            w = max(w, l.width);
        }
        placedW = float.nan;
        return Size(w / t.ppp, lines.length * lineH);
    }

    /// Pieces of every line, aligned in the current width.
    private Piece[] placed()
    {
        if (placedW == size.w || run is null)
        {
            return pieces;
        }
        placedW = size.w;
        pieces = null;
        float ppp = tree.text.ppp;
        /// Run x before glyph `i`.
        float penOf(size_t i)
        {
            return i < run.glyphs.length ? run.pens[i] : run.width;
        }

        foreach (size_t row, ref Line l; lines)
        {
            float free = size.w - l.width / ppp;
            float x = align_ == TextAlign.start ? 0 : align_ == TextAlign.center ? round(free / 2) : free;
            foreach (size_t i; 0 .. spans.length)
            {
                size_t first = max(starts[i], l.first);
                size_t last = min(starts[i + 1], l.last);
                if (first < last)
                {
                    float left = penOf(first);
                    pieces ~= Piece(i, first, last, Rect(x + (left - l.x0) / ppp, row * lineH,
                        (penOf(last) - left) / ppp, lineH));
                }
            }
        }
        return pieces;
    }

    /// Link at `p` inside the node, or -1.
    private ptrdiff_t linkAt(Point p)
    {
        foreach (ref Piece s; placed)
        {
            if (spans[s.span].isLink && s.r.contains(p))
            {
                foreach (size_t i, size_t k; links)
                {
                    if (k == s.span)
                    {
                        return i;
                    }
                }
            }
        }
        return -1;
    }

    /// Window rect of the first line of link `i`, or the node's bounds before a layout.
    private Rect linkRect(size_t i)
    {
        foreach (ref Piece s; placed)
        {
            if (i < links.length && s.span == links[i])
            {
                return s.r.translate(bounds.pos);
            }
        }
        return bounds;
    }

    /// The links only, so the text beside them lets the pointer through.
    override Node hitTest(Point p, Point origin)
    {
        return linkAt(p - origin) >= 0 ? this : null;
    }

    /// Tooltip of the link under window point `p`, else the node's own.
    override string tooltipAt(Point p)
    {
        ptrdiff_t i = linkAt(p - bounds.pos);
        return i >= 0 && spans[links[i]].tooltip.length > 0 ? spans[links[i]].tooltip : tooltip;
    }

    /// Hover, and a click on release over the pressed link.
    override bool onPointer(ref const PointerEvent e)
    {
        ptrdiff_t at = e.kind == PointerKind.leave ? -1 : linkAt(e.pos - bounds.pos);
        if (at != hot)
        {
            hot = at;
            markNeedsPaint();
        }
        switch (e.kind)
        {
        case PointerKind.down:
            if (e.button != 1 || at < 0)
            {
                return false;
            }
            held = at;
            current = at;
            markNeedsPaint();
            return true;
        case PointerKind.up:
            ptrdiff_t was = held;
            held = -1;
            markNeedsPaint();
            if (was >= 0 && was == at && e.button == 1)
            {
                activate(was);
            }
            return true;
        case PointerKind.cancel:
            held = -1;
            markNeedsPaint();
            return true;
        default:
            return true;
        }
    }

    /// Enter and Space open the focused link.
    override bool onKey(ref const KeyEvent e)
    {
        if (e.mods != 0 || (e.key != Key.enter && e.key != Key.space) || current >= links.length)
        {
            return false;
        }
        activate(current);
        return true;
    }

    /// Repaints to show or hide the focus ring.
    override void onFocus(bool gained)
    {
        markNeedsPaint();
    }

    /// Focuses the first link on Tab, or the last on Shift+Tab.
    void enterFocus(bool backward)
    {
        current = backward && links.length > 0 ? links.length - 1 : 0;
        markNeedsPaint();
    }

    /// Moves to the next or previous link, false at the end.
    bool stepFocus(bool backward)
    {
        if (backward ? current == 0 : current + 1 >= links.length)
        {
            return false;
        }
        current += backward ? -1 : 1;
        markNeedsPaint();
        return true;
    }

    /// Window rect of the focused link's first line.
    Rect focusRect()
    {
        return linkRect(current);
    }

    /// Static text holding its links.
    override void describe(ref AccessInfo a)
    {
        a.role = Role.label;
        a.label = text;
    }

    /// Number of links.
    size_t accessPartCount()
    {
        return links.length;
    }

    /// Link `i` named by its text, with its address, on its first line.
    void describePart(size_t i, ref AccessInfo a, ref Rect r)
    {
        RichSpan s = spans[links[i]];
        a.role = Role.link;
        a.label = s.text;
        a.url = s.url;
        a.description = s.tooltip;
        a.allow(AccessAction.click);
        a.allow(AccessAction.focus);
        r = linkRect(i);
    }

    /// Click opens link `i`, focus makes it current.
    bool accessPartAction(size_t i, ref const AccessRequest r)
    {
        if (i >= links.length || (r.action != AccessAction.click && r.action != AccessAction.focus))
        {
            return false;
        }
        current = i;
        markNeedsPaint();
        if (r.action == AccessAction.click)
        {
            activate(i);
        }
        return true;
    }

    /// The focused link.
    ptrdiff_t accessFocusPart()
    {
        return focused && current < links.length ? current : -1;
    }

    /// Text, underlines, and the focus ring around each line of the focused link.
    override void paint(ref PaintContext ctx, Point origin)
    {
        LinkStyle ls = ctx.style!LinkStyle();
        size_t focus = focusRing && current < links.length ? links[current] : size_t.max;
        size_t over = hot >= 0 ? links[hot] : size_t.max;
        size_t down = held >= 0 ? links[held] : size_t.max;
        foreach (ref Piece s; placed)
        {
            TextStyle st = styleOf(spans[s.span]);
            Rect r = s.r.translate(origin);
            float baseline = r.y + ascent;
            Color ink = st.color;
            if (spans[s.span].isLink)
            {
                bool lit = s.span == over && (held < 0 || s.span == down);
                ink = lit && s.span == down ? ls.textPressed : lit ? ls.textHover : ls.text;
                if (ls.underline > 0 && (ls.hoverUnderline == false || lit || s.span == focus))
                {
                    float y = min(round(baseline + max(1, st.size * 0.1f)), r.bottom - ls.underline);
                    ctx.list.rect(Rect(r.x, y, r.w, ls.underline), ink);
                }
            }
            ctx.list.text(run, Point(r.x, baseline), ink, s.first, s.last);
            if (s.span == focus)
            {
                ctx.list.rect(r.inset(-2), Color.init, ls.radius, ls.focus, 1);
            }
        }
    }
}

/// Rich text options, waiting for the content.
struct RichTextSpec
{
    string variant;   /// TextStyle variant of plain text
    bool wrap;        /// break lines to fit
    TextAlign align_; /// placement in a wider box

    /// Stores the options. Needed because `opCall` hides the struct literal.
    this(string variant, bool wrap, TextAlign align_)
    {
        this.variant = variant;
        this.wrap = wrap;
        this.align_ = align_;
    }

    /// Fixed text of `parts`, each a string or a `RichSpan`.
    RichText opCall(Parts...)(Parts parts)
            if (Parts.length > 0 && is(Parts[0] : RichSpan[] delegate()) == false)
    {
        RichSpan[] all;
        foreach (part; parts)
        {
            static if (is(typeof(part) : RichSpan[]) || is(typeof(part) == RichSpan))
            {
                all ~= part;
            }
            else
            {
                all ~= span(part);
            }
        }
        RichText t = new RichText(variant, wrap, align_);
        t.setSpans(all);
        return t;
    }

    /// Text bound to `parts`, re-read when the signals it reads change. The effect belongs to the current owner.
    RichText opCall(RichSpan[] delegate() parts)
    {
        RichText t = new RichText(variant, wrap, align_);
        effect(() { t.setSpans(parts()); });
        return t;
    }
}

/// Text with styles and links in it, wrapping as one:
/// `richText()("Read the ", linkSpan("usage guide", url), " first, it is ", span("short", "strong"), ".")`.
RichTextSpec richText(string variant = null, bool wrap = true, TextAlign align_ = TextAlign.start)
{
    return RichTextSpec(variant, wrap, align_);
}

// A link in a sentence wraps with it and opens from either of its lines, and only links take the pointer.
unittest
{
    import dentrite.access : AccessNode;
    import dentrite.containers : CrossAlign, column, sized;
    import dentrite.host : Host;
    import dentrite.widgets.list : listItem;
    import dentrite.widgets.menu : menuHost;

    Host h = menuHost(400, 200);
    scope (exit)
    {
        h.close();
    }
    int opened;
    int rows;
    RichText t = richText()("Please read the ", linkSpan("usage guide of this library",
        onActivate: () { ++opened; }, tooltip: "Chapter 1"), " first.");
    RichText plain = richText()("Please read the usage guide of this library first.");
    h.setRoot(column(cross: CrossAlign.start)(sized(w: 170)(listItem(onClick: () { ++rows; })(t)), plain));
    h.frame();
    assert(plain.lines.length == 1 && plain.size.w == h.tree.text.measure(FontKind.ui, 13, plain.text));
    assert(plain.interactive == false);
    assert(t.lines.length == 2 && t.size.w <= 170);
    RichText.Piece[] link;
    foreach (ref RichText.Piece s; t.placed)
    {
        if (s.span == 1)
        {
            link ~= s;
        }
    }
    assert(link.length == 2 && link[1].r.x == 0 && link[1].r.y == t.lineH, "goes on at the start of the next line");

    /// Clicks at `p` inside the text.
    void click(Point p)
    {
        p = p + t.bounds.pos;
        h.inject(PointerKind.move, p);
        h.inject(PointerKind.down, p);
        h.inject(PointerKind.up, p);
        h.frame();
    }

    foreach (size_t i; 0 .. 2)
    {
        click(link[i].r.pos + Point(3, 5));
        assert(opened == i + 1 && t.hot == 0 && t.tooltipAt(t.bounds.pos + link[i].r.pos + Point(3, 5)) == "Chapter 1");
    }
    click(Point(3, 5));
    assert(opened == 2 && rows == 1 && t.hot == -1, "the text beside it leaves the click to the row");

    Point on = t.bounds.pos + link[0].r.pos + Point(3, 5);
    h.inject(PointerKind.move, on);
    h.inject(PointerKind.down, on);
    h.inject(PointerKind.move, t.bounds.pos + Point(3, 5));
    h.inject(PointerKind.up, t.bounds.pos + Point(3, 5));
    assert(opened == 2 && rows == 1, "let go beside it");
    h.click(Role.link, "usage guide of this library");
    assert(opened == 3);
    const(AccessNode)* a = h.find(Role.link, "usage guide of this library");
    assert(a.info.description == "Chapter 1");
}

// Tab goes through the links, then on, Enter and Space open the focused one, and addresses go to the window.
unittest
{
    import dentrite.containers : column;
    import dentrite.headless : HeadlessPlatform;
    import dentrite.host : Host;
    import dentrite.widgets.button : Button, button;
    import dentrite.widgets.menu : menuHost;

    Host h = menuHost(400, 200);
    scope (exit)
    {
        h.close();
    }
    HeadlessPlatform p = cast(HeadlessPlatform) h.platform;
    Button before = button("Before");
    Button after = button("After");
    RichText t = richText()(linkSpan("One", "https://example.org/1"), " and ",
        linkSpan("two", "https://example.org/2"));
    h.setRoot(column()(before, t, after));
    h.frame();
    h.setFocus(before);
    h.injectKey(Key.tab);
    assert(h.focused is t && t.accessFocusPart == 0);
    h.injectKey(Key.enter);
    h.injectKey(Key.tab);
    assert(h.focused is t && t.accessFocusPart == 1 && t.focusRect.x > t.bounds.x);
    h.injectKey(Key.space);
    assert(p.urls == ["https://example.org/1", "https://example.org/2"]);
    h.injectKey(Key.tab);
    assert(h.focused is after);
    h.injectKey(Key.tab, Mod.shift);
    assert(h.focused is t && t.accessFocusPart == 1, "Shift+Tab enters at the last");
    h.injectKey(Key.tab, Mod.shift);
    h.injectKey(Key.tab, Mod.shift);
    assert(h.focused is before);
}

// Spans take their variant's font on a shared baseline, bound text follows its signals, and new addresses alone need
// no layout. Losing the links gives up the focus.
unittest
{
    import dentrite.containers : CrossAlign, column;
    import dentrite.host : Host;
    import dentrite.signals : Signal, signal;
    import dentrite.widgets.menu : menuHost;

    Host h = menuHost(400, 200);
    scope (exit)
    {
        h.close();
    }
    TextSystem ts = h.tree.text;
    RichText big = richText()("a ", span("Title", "title"), " b");
    Signal!int n = signal(1);
    Signal!string url = signal("https://example.org/1");
    string opened;
    RichText t = richText("muted")(() => n.get == 0 ? [span("None")] : [span("Issue "),
        linkSpan("#1", onActivate: () { opened = url.peek; }), linkSpan("", url.get)]);
    RichText none = richText()(() => cast(RichSpan[]) null);
    h.setRoot(column(cross: CrossAlign.start)(big, t, none));
    h.frame();
    assert(big.size.h == ts.lineHeight(FontKind.uiStrong, 18) && big.placed.length == 3);
    assert(big.placed[1].r.w == ts.measure(FontKind.uiStrong, 18, "Title"));
    assert(t.links == [1], "an empty link is none");
    h.setFocus(t);
    url.set("https://example.org/2");
    assert(h.tree.needsLayout == false);
    h.injectKey(Key.enter);
    assert(opened == "https://example.org/2");
    Point on = t.linkRect(0).pos + Point(2, 5);
    n.set(0);
    assert(h.tree.needsLayout && t.hitTest(on, t.bounds.pos) is null, "changed, not laid out yet");
    h.frame();
    assert(t.text == "None" && h.focused is null && t.focusable == false);
}

// Centered and right aligned lines place their links where they are drawn.
unittest
{
    import dentrite.containers : column;
    import dentrite.host : Host;
    import dentrite.widgets.menu : menuHost;

    Host h = menuHost(300, 200);
    scope (exit)
    {
        h.close();
    }
    RichText end = richText(align_: TextAlign.end)("See ", linkSpan("log", "https://example.org"));
    RichText mid = richText(align_: TextAlign.center)(linkSpan("log", "https://example.org"));
    h.setRoot(column()(end, mid));
    h.frame();
    assert(end.size.w == 300 && end.linkRect(0).right == 300);
    float w = mid.linkRect(0).w;
    assert(mid.linkRect(0).x == round((300 - w) / 2));
}

// Line breaks show without `wrap`, within a span and between two.
unittest
{
    import dentrite.containers : column;

    TextSystem ts = testText();
    scope (exit)
    {
        ts.dispose();
    }
    RichText one = richText()(span("one"));
    RichText three = richText()(span("one\ntwo "), linkSpan("link\n", "https://x.org"), span("end", "strong"));
    Tree t = new Tree(ts, null, null);
    t.viewport = Size(400, 200);
    t.setRoot(column()(one, three));
    t.flush();
    assert(three.lines.length == 3 && three.size.h == three.lineH * 3 && one.lines.length == 1);
}
