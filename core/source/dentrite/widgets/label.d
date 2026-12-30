/// Text label: themed font and color, optional wrapping, bindable text.
module dentrite.widgets.label;

import dentrite.immediate : Id, Ui;
import dentrite.node;
import dentrite.signals : effect;
import dentrite.text;
import dentrite.widgets.textselect : TextSelector;
import std.algorithm.comparison : max;
import std.algorithm.searching : canFind;
import std.array : replace;
import std.math : isInfinity, isNaN, round;

/// Look of text.
struct TextStyle
{
    enum section = "text"; /// section name in theme files

    /// Variants theme files can style as `[section.variant]`.
    enum Variants
    {
        muted,   /// secondary text
        strong,  /// emphasized
        mono,    /// fixed pitch
        monoMuted, /// fixed pitch, secondary
        heading, /// panel titles
        title,   /// page and dialog titles
        accent,  /// highlighted value
        changed, /// value changed by the last update
        error,   /// failures
        warn,    /// warnings
    }

    FontKind font = FontKind.ui;                 /// which loaded font to use
    float size = 13;                             /// text size in logical pixels
    Color color = Color(0xdd, 0xdd, 0xdd, 0xff); /// text color
    Features features;                           /// OpenType features, `Features.tabular` for counters

    /// Look of `variant` without a theme.
    static void applyVariant(ref TextStyle s, string variant)
    {
        enum Color muted = Color(0x7d, 0x7d, 0x88, 0xff);
        enum Color bright = Color(0xec, 0xec, 0xf0, 0xff);
        enum Color amber = Color(0xf2, 0xb9, 0x50, 0xff);
        switch (variant)
        {
        case "muted":
            s.color = muted;
            break;
        case "strong":
            s.font = FontKind.uiStrong;
            s.color = bright;
            break;
        case "mono":
            s.font = FontKind.mono;
            s.size = 12;
            break;
        case "monoMuted":
            s.font = FontKind.mono;
            s.size = 12;
            s.color = muted;
            break;
        case "heading":
            s.font = FontKind.uiStrong;
            s.size = 11;
            s.color = Color(0xa3, 0xa3, 0xad, 0xff);
            break;
        case "title":
            s.font = FontKind.uiStrong;
            s.size = 18;
            s.color = bright;
            break;
        case "accent":
            s.color = Color(0x6a, 0xa5, 0xff, 0xff);
            break;
        case "changed":
            s.font = FontKind.mono;
            s.size = 12;
            s.color = amber;
            break;
        case "error":
            s.color = Color(0xf4, 0x7a, 0x7a, 0xff);
            break;
        case "warn":
            s.color = amber;
            break;
        default:
            break;
        }
    }
}

/// Horizontal placement of text inside a wider box. A line of a right to left paragraph starts at the right.
enum TextAlign
{
    start,  /// left, or right for right to left text
    center, /// centered
    end,    /// right, or left for right to left text
}

/// Left end of `line` in a box `width` wide, in logical pixels at `ppp` physical pixels per logical one.
float lineLeft(ref const Line line, TextAlign align_, float width, float ppp)
{
    float free = width - line.width / ppp;
    final switch (align_)
    {
    case TextAlign.start:
        return line.rtl ? free : 0;
    case TextAlign.center:
        return round(free / 2);
    case TextAlign.end:
        return line.rtl ? 0 : free;
    }
}

/// Paints wrapped `lines` of `run` from the top left `origin`, aligned in `width`.
void paintLines(ref PaintContext ctx, ShapedRun run, const Line[] lines, Point origin, float width,
    TextAlign align_, const ref TextStyle s)
{
    TextSystem t = ctx.text;
    float lineH = t.lineHeight(s.font, s.size);
    float ascent = t.ascent(s.font, s.size);
    foreach (size_t i, ref const Line l; lines)
    {
        float x = lineLeft(l, align_, width, t.ppp);
        ctx.list.text(run, l, Point(origin.x + x, origin.y + i * lineH + ascent), s.color);
    }
}

/// Text leaf. Breaks at `\n`, and to fit a bounded width when `wrap` is set, see `dentrite.text.wrap`. With
/// `elide` it is one line instead, cut with an ellipsis when too wide. With `selectable` its text can be copied, see
/// `selector`.
final class Label : Node
{
    string text;        /// text shown
    string variant;     /// TextStyle variant
    bool wrap;          /// break lines to fit
    bool elide;         /// one line, cut to fit
    TextAlign align_;   /// placement in a wider box
    Node target;        /// control it names, focused by a click unless selectable, see `labels`
    TextSelector selector; /// selection of a selectable label, else null
    private ShapedRun run;  /// shaped content
    private Line[] lines;   /// wrapped lines
    private FontFile font;  /// font from `setFont`, none when it has no path or data
    private float fontSize; /// size from `setFont`, NaN for the style's
    private FontKind slot;  /// slot of `font` once added
    private bool slotSet;   /// `slot` is valid

    /// Creates a label.
    this(string text, string variant = null, bool wrap = false, TextAlign align_ = TextAlign.start,
        bool elide = false, bool selectable = false)
    {
        this.text = text;
        this.variant = variant;
        this.wrap = wrap;
        this.align_ = align_;
        this.elide = elide;
        if (selectable)
        {
            selector = new TextSelector(this);
            interactive = true;
            focusable = true;
            longPress = true;
            hasContextMenu = true;
            cursor = CursorShape.text;
        }
    }

    /// Draws with font `f`, such as from `findFont`, at `size`, over the style's font and size. NaN keeps the
    /// style's size and `FontFile.init` its font. A font that does not open keeps the style's.
    void setFont(FontFile f, float size = float.nan)
    {
        font = f;
        fontSize = size;
        slotSet = false;
        markNeedsLayout();
    }

    /// Style `s` with the font and size of `setFont`, adding the font to the text system on first use.
    private TextStyle withFont(TextStyle s)
    {
        if (slotSet == false && (font.path.length > 0 || font.data.length > 0) && tree !is null)
        {
            try
            {
                slot = tree.text.addFont(font);
                slotSet = true;
            }
            catch (Exception)
            {
                font = FontFile.init;
            }
        }
        if (slotSet)
        {
            s.font = slot;
        }
        if (isNaN(fontSize) == false)
        {
            s.size = fontSize;
        }
        return s;
    }

    /// Names `n` for screen readers and focuses it on a click, or stops for null.
    void labels(Node n)
    {
        if (target !is null && target.labelledBy is this)
        {
            target.labelledBy = null;
        }
        target = n;
        interactive = n !is null || selector !is null;
        if (n !is null)
        {
            n.labelledBy = this;
        }
    }

    /// Selects text, else a left click focuses the first Tab stop in `target`.
    override bool onPointer(ref const PointerEvent e)
    {
        if (selector !is null)
        {
            return selector.pointer(e);
        }
        if (target is null || e.button != 1)
        {
            return false;
        }
        if (e.kind == PointerKind.up && hovered && tree !is null && tree.services !is null)
        {
            if (Node f = firstStop(target))
            {
                tree.services.setFocus(f);
            }
        }
        return e.kind == PointerKind.down || e.kind == PointerKind.up;
    }

    /// Never a Tab stop, see `dentrite.widgets.textselect`.
    override bool tabStop()
    {
        return false;
    }

    /// Keys of selected text.
    override bool onKey(ref const KeyEvent e)
    {
        return selector !is null && selector.key(e);
    }

    /// Drops the selection with the focus.
    override void onFocus(bool gained)
    {
        if (selector !is null)
        {
            selector.focus(gained);
        }
    }

    /// Selects the word under `p`. The context menu still opens.
    override bool onLongPress(Point p)
    {
        if (selector !is null)
        {
            selector.longPress(p);
        }
        return false;
    }

    /// Opens the menu to copy a selectable label.
    override bool onContextMenu(Point p, bool keyboard)
    {
        return selector !is null && selector.openMenu(p, keyboard);
    }

    /// Drops the menu and handles with the label.
    override void onDetach()
    {
        if (selector !is null)
        {
            selector.detach();
        }
    }

    /// Static text.
    override void describe(ref AccessInfo a)
    {
        a.role = Role.label;
        a.label = text;
    }

    /// Replaces the text. Same width on one line only repaints.
    void setText(string s)
    {
        if (s == text)
        {
            return;
        }
        text = s;
        if (tree !is null && run !is null && wrap == false && elide == false && lines.length == 1
            && s.canFind('\n') == false)
        {
            TextStyle st = withFont(tree.style!TextStyle(variant));
            ShapedRun next = tree.text.shape(st.font, st.size, s, st.features);
            if (next.width == run.width)
            {
                run = next;
                lines = [run.whole];
                laidOut(st);
                markNeedsPaint();
                return;
            }
        }
        markNeedsLayout();
    }

    /// Switches the style variant.
    void setVariant(string v)
    {
        if (v == variant)
        {
            return;
        }
        TextStyle before = tree is null ? TextStyle.init : withFont(tree.style!TextStyle(variant));
        variant = v;
        TextStyle after = tree is null ? TextStyle.init : withFont(tree.style!TextStyle(variant));
        if (before.font == after.font && before.size == after.size && before.features == after.features)
        {
            markNeedsPaint();
            return;
        }
        markNeedsLayout();
    }

    /// Tells the selection about new `lines`, in style `s`.
    private void laidOut(const ref TextStyle s)
    {
        if (selector !is null)
        {
            selector.laidOut(text, run, lines, tree.text.lineHeight(s.font, s.size), align_);
        }
    }

    /// Shapes, wraps if allowed, and sizes to the widest line.
    protected override Size performLayout(Constraints c)
    {
        TextStyle s = withFont(tree.style!TextStyle(variant));
        TextSystem t = tree.text;
        if (elide)
        {
            string one = text.replace("\r\n", " ").replace("\n", " ");
            if (isInfinity(c.maxW) == false)
            {
                one = c.maxW > 0 ? shorten(t, s.font, s.size, one, c.maxW, s.features) : null;
            }
            run = t.shape(s.font, s.size, one, s.features);
            lines = [run.whole];
            laidOut(s);
            return Size(run.width / t.ppp, t.lineHeight(s.font, s.size));
        }
        run = t.shape(s.font, s.size, text, s.features);
        float room = wrap ? c.maxW : float.infinity;
        if (run.width / t.ppp > room || text.canFind('\n'))
        {
            lines = .wrap(run, room * t.ppp);
        }
        else
        {
            lines = [run.whole];
        }
        laidOut(s);
        float w = 0;
        foreach (ref Line l; lines)
        {
            w = max(w, l.width);
        }
        return Size(w / t.ppp, lines.length * t.lineHeight(s.font, s.size));
    }

    /// The highlight and the lines.
    override void paint(ref PaintContext ctx, Point origin)
    {
        TextStyle s = withFont(ctx.style!TextStyle(variant));
        if (selector !is null)
        {
            selector.paint(ctx, origin);
        }
        paintLines(ctx, run, lines, origin, size.w, align_, s);
    }
}

/// Fixed text. It names `for_` for screen readers, and `live` sets how they announce changes. `elide` keeps it
/// to one line, cut with an ellipsis. `selectable` lets its text be selected and copied, for an error or an address.
/// It then takes presses meant for what is below, such as a list row, and no longer focuses `for_` on a click.
Label label(string text, string variant = null, bool wrap = false, TextAlign align_ = TextAlign.start,
    string tooltip = null, Node for_ = null, Live live = Live.off, bool elide = false, bool selectable = false)
{
    Label l = new Label(text, variant, wrap, align_, elide, selectable);
    l.setTooltip(tooltip);
    l.accessLive = live;
    l.labels(for_);
    return l;
}

/// Text bound to `text`, re-read when the signals it reads change. The effect belongs to the current owner.
/// `for_`, `live` and `selectable` as for fixed text, such as `label(() => status.get, live: Live.polite)` for a
/// status line. A new text drops the selection.
Label label(string delegate() text, string variant = null, bool wrap = false,
    TextAlign align_ = TextAlign.start, string tooltip = null, Node for_ = null, Live live = Live.off,
    bool elide = false, bool selectable = false)
{
    Label l = new Label(null, variant, wrap, align_, elide, selectable);
    l.setTooltip(tooltip);
    l.accessLive = live;
    l.labels(for_);
    effect(() { l.setText(text()); });
    return l;
}

/// Island label: the retained label node, declared fresh each pass. `forNext` names the next control for screen
/// readers and lets a click focus it, `live` as for retained labels.
void label(Ui ui, string text, string variant = null, bool wrap = false, TextAlign align_ = TextAlign.start,
    bool forNext = false, Live live = Live.off, bool elide = false, string file = __FILE__, size_t line = __LINE__)
{
    Label l = new Label(text, variant, wrap, align_, elide);
    l.accessLive = live;
    ui.put(l);
    if (forNext)
    {
        Id i = ui.id(file, line);
        bool clicked = ui.clickable(i).clicked;
        ui.labelNext(null, false);
        ui.track(l, i);
        ui.labelNext(l, clicked);
    }
}

// Labels measure with real fonts, wrap to the width, and skip relayout when the width stays.
unittest
{
    import dentrite.containers : column;
    import dentrite.signals : signal, Signal;
    import dentrite.theme : Theme;

    TextSystem ts = testText();
    scope (exit)
    {
        ts.dispose();
    }
    Signal!uint hits = signal(10u);
    Label count = label(() => format("%d", hits.get), "mono");
    Label para = label("the quick brown fox jumps over the lazy dog", wrap: true);
    Tree t = new Tree(ts, new Theme("[text.mono]\nfont = mono\n", "test"), null);
    t.viewport = Size(120, 200);
    t.setRoot(column()(count, para));
    t.flush();
    assert(count.text == "10");
    assert(para.size.h > ts.lineHeight(FontKind.ui, 13) * 2, "wrapped onto three or more lines");
    assert(para.size.w <= 120);
    int runs = count.layoutRuns;
    hits.set(11);
    assert(count.text == "11" && t.needsLayout == false, "same width, paint only");
    hits.set(100);
    assert(t.needsLayout);
    t.flush();
    assert(count.layoutRuns == runs + 1);
}

version (unittest) import std.format : format;

// Line breaks show without `wrap` and after `setText`. An elided label leaves room for what is beside it, grows
// back, and keeps its whole text for screen readers.
unittest
{
    import dentrite.containers : column, expanded, row;
    import std.algorithm.searching : endsWith;

    TextSystem ts = testText();
    scope (exit)
    {
        ts.dispose();
    }
    float lh = ts.lineHeight(FontKind.ui, 13);
    Label two = label("one\ntwo");
    Label later = label("one");
    Label name = label("Projects/Greenhouse.md\nand more", elide: true);
    Label side = label("2 tomorrow");
    Tree t = new Tree(ts, null, null);
    t.viewport = Size(150, 200);
    t.setRoot(column()(two, later, row()(expanded(name), side)));
    t.flush();
    assert(two.size.h == lh * 2 && later.size.h == lh);
    assert(name.size.h == lh && name.run.text.canFind("…") && name.run.width / ts.ppp <= name.size.w);
    assert(name.offset.x + name.size.w <= side.offset.x);
    AccessInfo a;
    name.describe(a);
    assert(a.label == name.text);
    later.setText("one\ntwo");
    name.setText("a.md");
    t.flush();
    assert(later.size.h == lh * 2 && name.run.text == "a.md");
    name.setText("Projects/Greenhouse.md");
    t.viewport = Size(600, 200);
    t.flush();
    assert(name.run.text == "Projects/Greenhouse.md");
    name.setText("a\r\nb");
    t.flush();
    assert(name.run.text == "a b");
    name.setText("bad\xff name that is long.txt");
    t.viewport = Size(150, 200);
    t.flush();
    assert(name.run.text.endsWith("…"));
}

// A label set to a font file draws with it at the given size, a file that does not open keeps the style's font,
// and FontFile.init goes back to it.
unittest
{
    import dentrite.containers : CrossAlign, column;

    TextSystem ts = testText();
    scope (exit)
    {
        ts.dispose();
    }
    Label l = label("iiii");
    Tree t = new Tree(ts, null, null);
    t.viewport = Size(400, 200);
    t.setRoot(column(cross: CrossAlign.start)(l));
    t.flush();
    assert(l.size.w == ts.measure(FontKind.ui, 13, "iiii"));
    l.setFont(FontFile("fonts/JetBrainsMono-Regular.ttf"), 20);
    t.flush();
    assert(l.size.w == ts.measure(FontKind.mono, 20, "iiii"));
    l.setFont(FontFile("fonts/missing.ttf"));
    t.flush();
    assert(l.size.w == ts.measure(FontKind.ui, 13, "iiii"));
    l.setFont(FontFile("fonts/JetBrainsMono-Regular.ttf"));
    t.flush();
    l.setFont(FontFile.init);
    t.flush();
    assert(l.size.w == ts.measure(FontKind.ui, 13, "iiii"));
}
