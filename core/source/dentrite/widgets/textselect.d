/// Selecting and copying text that is shown but not edited, for `label` and `richText`.
///
/// Such text takes focus on a press, so Ctrl+C reaches it, but is no Tab stop. A dialog opens with the focus on its
/// first Tab stop, which would then be the message in place of a button.
module dentrite.widgets.textselect;

import dentrite.node;
import dentrite.text : Line, ShapedRun;
import dentrite.widgets.editmenu : CopyTarget, EditMenu, menuReplaced;
import dentrite.widgets.handles : HandleTarget, SelectionHandles;
import dentrite.widgets.label : lineLeft, TextAlign;
import dentrite.widgets.textarea : wordAt;
import dentrite.widgets.textbox : TextBoxStyle;
import std.algorithm.comparison : clamp, max, min;
import std.math : floor, round;

/// Selection in the text of one node, which passes its events on and calls `laidOut` after each layout. The highlight
/// is `TextBoxStyle.selection`.
final class TextSelector : CopyTarget, HandleTarget
{
    private Node node;               /// shows the text
    private string text;             /// text to copy, its bytes are what offsets count
    private ShapedRun run;           /// text as shown, null before the first layout
    private const(Line)[] lines;     /// wrapped lines of `run`
    private float lineH = 0;         /// line height
    private TextAlign align_;        /// placement of the lines
    private size_t caret;            /// moving end of the selection
    private size_t anchor;           /// other end, equal to `caret` for none
    private bool dragging;           /// selecting with the pointer
    private SelectionHandles handles; /// touch selection handles, made on first use
    private EditMenu menu;           /// context menu, made on first use
    private bool handlesBack;        /// show the handles again once the menu closes

    /// Selection for `node`.
    this(Node node)
    {
        this.node = node;
    }

    /// Takes the text to copy and its layout. `run` shows `text`, or an elided label's cut version of it. A new text
    /// drops the selection.
    void laidOut(string text, ShapedRun run, const(Line)[] lines, float lineH, TextAlign align_)
    {
        if (text != this.text)
        {
            this.text = text;
            caret = anchor = 0;
            dragging = false;
        }
        this.run = run;
        this.lines = lines;
        this.lineH = lineH;
        this.align_ = align_;
    }

    /// Selected text, empty for none.
    string selected() const
    {
        return text[min(caret, anchor) .. max(caret, anchor)];
    }

    /// True if there is a selection.
    bool canCopy()
    {
        return caret != anchor;
    }

    /// Copies the selected text to the clipboard.
    void copy()
    {
        if (canCopy && node.tree !is null && node.tree.services !is null)
        {
            node.tree.services.setClipboard(selected);
        }
    }

    /// Selects the whole text.
    void selectAll()
    {
        select(0, text.length);
    }

    /// True while the pointer selects.
    bool isDragging() const
    {
        return dragging;
    }

    /// True while its context menu is open, which holds the focus until it closes.
    bool menuOpen() const
    {
        return menu !is null && menu.isOpen;
    }

    /// Byte offset of the moving end.
    size_t caretByte() const
    {
        return caret;
    }

    /// Puts the ends of the selection at bytes `a` and `c`.
    private void select(size_t a, size_t c)
    {
        anchor = a;
        caret = c;
        node.markNeedsPaint();
    }

    /// Byte of the text shown at byte `i` of the run. In an elided label line breaks show as one space, and what is
    /// past the ellipsis is the end of the text.
    private size_t toText(size_t i) const
    {
        return convert(i, false);
    }

    /// Byte of the run showing byte `i` of the text, the end of the run for one that was cut off.
    private size_t toShown(size_t i) const
    {
        return convert(i, true);
    }

    /// Byte `i` of the text as a byte of the run when `shown`, or the other way around.
    private size_t convert(size_t i, bool shown) const
    {
        if (run.text == text)
        {
            return min(i, text.length);
        }
        if (i >= (shown ? text.length : run.text.length))
        {
            return shown ? run.text.length : text.length;
        }
        size_t inText;
        size_t inRun;
        while ((shown ? inText : inRun) < i)
        {
            if (inRun >= run.text.length || inText >= text.length || same(run.text[inRun], text[inText]) == false)
            {
                return shown ? run.text.length : text.length;
            }
            bool pair = text[inText] == '\r' && inText + 1 < text.length && text[inText + 1] == '\n';
            inText += pair ? 2 : 1;
            ++inRun;
        }
        return shown ? inRun : inText;
    }

    /// True if byte `shown` of an elided label stands for byte `c` of its text.
    private static bool same(char shown, char c)
    {
        return shown == c || (shown == ' ' && (c == '\r' || c == '\n'));
    }

    /// Left edge of line `k` in the node.
    private float leftOf(size_t k)
    {
        return lineLeft(lines[k], align_, node.size.w, node.tree.text.ppp);
    }

    /// X of byte `b` of the run on line `k`, in the node.
    private float xOf(size_t k, size_t b)
    {
        return leftOf(k) + run.caretX(lines[k], b) / node.tree.text.ppp;
    }

    /// Byte of the text nearest to window point `p`, on the nearest line.
    private size_t indexAt(Point p)
    {
        if (run is null || lines.length == 0 || lineH <= 0)
        {
            return 0;
        }
        Point at = p - node.bounds.pos;
        size_t k = cast(size_t) clamp(floor(at.y / lineH), 0f, cast(float) (lines.length - 1));
        bool past;
        return toText(run.indexAt(lines[k], (at.x - leftOf(k)) * node.tree.text.ppp, past));
    }

    /// Highlight on each line in the node. A selected line break shows as a little extra width.
    private Rect[] rects()
    {
        Rect[] all;
        if (run is null || caret == anchor)
        {
            return all;
        }
        size_t a = toShown(min(caret, anchor));
        size_t b = toShown(max(caret, anchor));
        foreach (size_t k, ref const Line l; lines)
        {
            size_t end = run.byteOf(l.last);
            size_t from = max(a, run.byteOf(l.first));
            size_t to = min(b, end);
            if (from > to)
            {
                continue;
            }
            float extra = b > end && (run.text[end] == '\n' || run.text[end] == '\r') ? round(lineH * 0.35f) : 0;
            size_t before = all.length;
            foreach (float[2] x; run.extents(l, from, to))
            {
                float left = round(leftOf(k) + x[0] / node.tree.text.ppp);
                float right = round(leftOf(k) + x[1] / node.tree.text.ppp);
                all ~= Rect(left, k * lineH, right - left, lineH);
            }
            if (extra > 0 && all.length > before && l.lefts.length == 0)
            {
                all[$ - 1].w += extra;
            }
            else if (extra > 0)
            {
                float x = round(leftOf(k) + run.endX(l) / node.tree.text.ppp);
                all ~= Rect(l.rtl ? x - extra : x, k * lineH, extra, lineH);
            }
        }
        return all;
    }

    /// Caret box of byte `i` of the text in window coordinates. Where a line wraps, `next` picks the start of the
    /// next one over its end.
    private Rect boxOf(size_t i, bool next)
    {
        size_t b = toShown(i);
        size_t k;
        while (k + 1 < lines.length && (next ? run.byteOf(lines[k + 1].first) <= b : run.byteOf(lines[k].last) < b))
        {
            ++k;
        }
        return Rect(round(xOf(k, b)), k * lineH, 1, lineH).translate(node.bounds.pos);
    }

    /// True if window point `p` is over the selection.
    private bool onSelection(Point p)
    {
        Point at = p - node.bounds.pos;
        foreach (Rect r; rects)
        {
            if (r.contains(at))
            {
                return true;
            }
        }
        return false;
    }

    /// Paints the highlight, before the text, for the node at window point `origin`.
    void paint(ref PaintContext ctx, Point origin)
    {
        if (run is null)
        {
            return;
        }
        Color c = ctx.style!TextBoxStyle().selection;
        foreach (Rect r; rects)
        {
            ctx.list.rect(r.translate(origin), c);
        }
        if (handles !is null && handles.shown)
        {
            bool on = canCopy;
            handles.place(boxOf(anchor, anchor < caret), on, boxOf(caret, caret < anchor), on);
        }
    }

    /// Press, drag and release: Shift extends, a double click selects a word and a triple one the text between line
    /// breaks.
    bool pointer(ref const PointerEvent e)
    {
        switch (e.kind)
        {
        case PointerKind.down:
            if (e.button != 1)
            {
                return false;
            }
            size_t at = indexAt(e.pos);
            if (e.clicks == 2)
            {
                selectWord(at);
            }
            else if (e.clicks > 2)
            {
                size_t from = at;
                while (from > 0 && text[from - 1] != '\n')
                {
                    --from;
                }
                while (at < text.length && text[at] != '\n' && text[at] != '\r')
                {
                    ++at;
                }
                select(from, at);
            }
            else
            {
                select((e.mods & Mod.shift) != 0 ? anchor : at, at);
            }
            dragging = e.clicks < 2;
            if (e.clicks == 2 && e.source != PointerSource.mouse)
            {
                showHandles();
            }
            else
            {
                hideHandles();
            }
            return true;
        case PointerKind.move:
            if (dragging)
            {
                select(anchor, indexAt(e.pos));
            }
            return dragging;
        case PointerKind.up:
        case PointerKind.cancel:
            dragging = false;
            return true;
        default:
            return false;
        }
    }

    /// Ctrl+A and Ctrl+C. The latter goes on to the parents with nothing selected.
    bool key(ref const KeyEvent e)
    {
        if (e.mods != Mod.ctrl)
        {
            return false;
        }
        switch (e.key)
        {
        case Key.a:
            hideHandles();
            selectAll();
            return true;
        case Key.c:
            copy();
            return canCopy;
        default:
            return false;
        }
    }

    /// Focus change of the node. The selection goes with the focus, unless it went to the menu.
    void focus(bool gained)
    {
        dragging = false;
        if (gained)
        {
            return;
        }
        hideHandles();
        if (menuOpen == false)
        {
            select(0, 0);
        }
    }

    /// Selects the word under window point `p` with handles to change it, for a long press.
    void longPress(Point p)
    {
        takeFocus();
        selectWord(indexAt(p));
        showHandles();
    }

    /// Opens the context menu at window point `p`, with "Copy link" on top for `url`. A press outside the selection
    /// drops it. False if a context menu around the node alone replaces it.
    bool openMenu(Point p, bool keyboard, string url = null)
    {
        if (node.tree is null || run is null || menuReplaced(node))
        {
            return false;
        }
        takeFocus();
        handlesBack = handles !is null && handles.shown && canCopy;
        if (keyboard == false && handlesBack == false && onSelection(p) == false)
        {
            size_t at = indexAt(p);
            select(at, at);
        }
        Rect r = Rect(p.x, p.y, 0, 0);
        if (handlesBack && keyboard == false)
        {
            // clear of the word a long press selected
            Rect word = boxOf(caret, false);
            r = Rect(p.x, word.y, 0, word.h);
        }
        if (menu is null)
        {
            menu = new EditMenu(this, &menuClosed);
        }
        menu.open(node.tree, r, keyboard, url);
        return true;
    }

    /// Shows the handles again, or acts on the focus that left for good.
    private void menuClosed()
    {
        if (node.focused == false)
        {
            focus(false);
        }
        else if (handlesBack && canCopy)
        {
            showHandles();
        }
    }

    /// Drops the menu and handles with the node.
    void detach()
    {
        dragging = false;
        if (menu !is null)
        {
            menu.drop();
        }
        hideHandles();
    }

    /// Moves an end of the selection to the text under `p`, from a handle.
    void dragHandle(bool caretEnd, Point p)
    {
        size_t at = indexAt(p);
        select(caretEnd ? anchor : at, caretEnd ? at : caret);
    }

    /// Nothing to end, a handle drag does not scroll.
    void dropHandle()
    {
    }

    /// Selects the word at byte `at`.
    private void selectWord(size_t at)
    {
        size_t[2] w = wordAt(text, at);
        select(w[0], w[1]);
    }

    /// Focuses the node.
    private void takeFocus()
    {
        if (node.tree !is null && node.tree.services !is null)
        {
            node.tree.services.setFocus(node);
        }
    }

    /// Shows the touch selection handles.
    private void showHandles()
    {
        if (handles is null)
        {
            handles = new SelectionHandles(node, this);
        }
        handles.show();
    }

    /// Hides the touch selection handles.
    private void hideHandles()
    {
        if (handles !is null)
        {
            handles.hide();
        }
    }
}

// Drags, double and triple clicks select text of a label over its lines, Ctrl+C and Ctrl+A act on it, the selection
// goes with the focus and with a new text, and Tab passes the label by.
unittest
{
    import dentrite.containers : CrossAlign, column;
    import dentrite.host : Host;
    import dentrite.signals : Signal, signal;
    import dentrite.widgets.button : Button, button;
    import dentrite.widgets.label : Label, label;
    import dentrite.widgets.menu : menuHost;

    Host h = menuHost();
    scope (exit)
    {
        h.close();
    }
    Signal!string v = signal("cannot open\r\n/etc/shadow: denied\n\nend");
    Label l = label(() => v.get, "mono", selectable: true);
    Button b = button("OK");
    h.setRoot(column(cross: CrossAlign.start)(l, b));
    h.frame();
    float adv = l.size.w / "/etc/shadow: denied".length;
    float lh = l.size.h / 4;
    /// Point just right of the left edge of column `col` on line `row`.
    Point at(size_t row, size_t col)
    {
        return l.bounds.pos + Point(col * adv + 1, row * lh + lh / 2);
    }
    /// Presses `clicks` times at `p` and releases at `q`.
    void drag(Point p, Point q, ubyte clicks = 1, ubyte mods = 0)
    {
        h.inject(PointerKind.move, p);
        h.inject(PointerKind.down, p, clicks, 1, mods);
        h.inject(PointerKind.move, q);
        h.inject(PointerKind.up, q, clicks, 1, mods);
        h.frame();
    }

    drag(at(0, 7), at(1, 4));
    assert(h.focused is l && l.selector.selected == "open\r\n/etc");
    assert(l.selector.rects.length == 2 && l.selector.rects[1].w == round(4 * adv));
    h.injectKey(Key.c, Mod.ctrl);
    assert(h.clipboard == "open\r\n/etc");
    drag(at(0, 0), at(0, 0), 1, Mod.shift);
    assert(l.selector.selected == "cannot ", "Shift keeps the first end");
    drag(at(1, 7), at(1, 7), 2);
    assert(l.selector.selected == "shadow");
    drag(at(1, 7), at(1, 7), 3);
    assert(l.selector.selected == "/etc/shadow: denied");
    h.injectKey(Key.a, Mod.ctrl);
    assert(l.selector.selected == v.peek && l.selector.rects.length == 4, "the empty line shows too");
    drag(at(3, 1), at(3, 1));
    h.injectKey(Key.c, Mod.ctrl);
    assert(l.selector.canCopy == false && h.clipboard == "open\r\n/etc", "a click drops it, nothing to copy");
    drag(at(0, 0), Point(l.bounds.x + 900, l.bounds.y - 50));
    assert(l.selector.selected == "cannot open", "far out picks the nearest line");

    h.injectKey(Key.tab);
    assert(h.focused is b && l.selector.canCopy == false);
    h.injectKey(Key.tab);
    assert(h.focused is b, "not a Tab stop");
    h.setFocus(l);
    l.selector.selectAll();
    v.set("fine");
    h.frame();
    assert(l.selector.selected.length == 0);
}

// Wrapped, centered and elided labels select what is under the pointer. Past the ellipsis is the rest of the text,
// and a wider label keeps the selection.
unittest
{
    import dentrite.containers : CrossAlign, Sized, column, sized;
    import dentrite.host : Host;
    import dentrite.text : FontKind;
    import dentrite.widgets.label : Label, TextStyle, label;
    import dentrite.widgets.menu : menuHost;
    import std.algorithm.searching : endsWith;

    Host h = menuHost();
    scope (exit)
    {
        h.close();
    }
    float adv = h.tree.text.measure(FontKind.mono, h.tree.style!TextStyle("mono").size, "0");
    Label wrapped = label("one two three", "mono", wrap: true, align_: TextAlign.center, selectable: true);
    Label path = label("/home/user\r\nnotes/a long file name.txt", "mono", elide: true, selectable: true);
    Sized box = new Sized(adv * 9, float.nan, path);
    h.setRoot(column(cross: CrossAlign.start)(sized(w: adv * 9)(wrapped), box));
    h.frame();
    /// Selects from `p` to `q`, both from the top left of `l`.
    string pick(Label l, Point p, Point q)
    {
        p = p + l.bounds.pos;
        q = q + l.bounds.pos;
        h.inject(PointerKind.down, p);
        h.inject(PointerKind.move, q);
        h.inject(PointerKind.up, q);
        h.frame();
        return l.selector.selected;
    }

    assert(wrapped.selector.lines.length == 2);
    float lh = wrapped.selector.lineH;
    float second = wrapped.selector.leftOf(1);
    assert(second > adv);
    assert(pick(wrapped, Point(second + 1, lh * 1.5f), Point(second + adv * 3 + 1, lh * 1.5f)) == "thr");
    assert(pick(wrapped, Point(1, lh / 2), Point(second + adv + 1, lh * 1.5f)) == "one two t");

    assert(path.selector.run.text.endsWith("…"));
    assert(pick(path, Point(1, 5), Point(adv * 5 + 1, 5)) == "/home");
    assert(pick(path, Point(adv * 6 + 1, 5), Point(adv * 9, 5)) == "user\r\nnotes/a long file name.txt");
    box.w = 390;
    box.markNeedsLayout();
    h.frame();
    assert(path.selector.run.text == "/home/user notes/a long file name.txt");
    assert(path.selector.selected.endsWith("name.txt"));
    assert(pick(path, Point(adv * 6 + 1, 5), Point(adv * 16 + 1, 5)) == "user\r\nnotes");
    assert(path.selector.rects[0].w == round(adv * 16) - round(adv * 6));
}

// The context menu copies from a label with the focus back in it, an outer menu around the label alone replaces it,
// and a long press selects a word whose handles show once the menu closes.
unittest
{
    import core.time : MonoTime, msecs;
    import dentrite.containers : CrossAlign, column;
    import dentrite.host : Host;
    import dentrite.overlay : Stage;
    import dentrite.widgets.label : Label, label;
    import dentrite.widgets.menu : ContextMenu, clickOn, contextMenu, menuHost, menuItem;

    Host h = menuHost();
    scope (exit)
    {
        h.close();
    }
    Label l = label("permission denied", selectable: true);
    Label mine = label("mine", selectable: true);
    ContextMenu outer = contextMenu(menuItem("&Mine", () {}))(mine);
    h.setRoot(column(cross: CrossAlign.start)(l, outer));
    h.frame();
    Stage stage = cast(Stage) h.tree.root;

    h.setFocus(l);
    l.selector.selectAll();
    h.frame();
    clickOn(h, l, 3);
    assert(l.selector.menuOpen && l.focused == false && l.selector.selected == "permission denied");
    h.injectKey('c');
    assert(h.clipboard == "permission denied" && l.focused && l.selector.canCopy);
    h.injectKey(Key.menu);
    assert(l.selector.menuOpen);
    h.injectKey(Key.escape);
    clickOn(h, mine, 3);
    assert(outer.menu.isOpen && mine.selector.menuOpen == false && l.selector.canCopy == false);
    h.injectKey(Key.escape);

    Point p = l.bounds.pos + Point(8, 8);
    MonoTime t = MonoTime.currTime - 2000.msecs;
    h.inject(PointerKind.down, p, 1, 1, 0, PointerSource.touch, t);
    h.frame();
    assert(l.selector.menuOpen && l.selector.selected == "permission");
    h.inject(PointerKind.up, p, 1, 1, 0, PointerSource.touch, t + 1500.msecs);
    h.injectKey(Key.escape);
    h.frame();
    h.frame();
    assert(l.focused && l.selector.handles.shown && stage.popups.length == 2);
    l.selector.dragHandle(true, l.bounds.pos + Point(l.size.w, 8));
    assert(l.selector.selected == "permission denied");
    h.setRoot(label("gone"));
    h.frame();
    assert((cast(Stage) h.tree.root).popups.length == 0);
}

// Selectable rich text selects across its links, which still open. After a press on the text Enter opens none and Tab
// goes to the link after it. A right click on a link offers its address, with and without `selectable`.
unittest
{
    import dentrite.containers : CrossAlign, column;
    import dentrite.headless : HeadlessPlatform;
    import dentrite.host : Host;
    import dentrite.overlay : Stage;
    import dentrite.widgets.link : Link, link;
    import dentrite.widgets.menu : clickOn, menuHost;
    import dentrite.widgets.richtext : RichText, linkSpan, richText;

    Host h = menuHost();
    scope (exit)
    {
        h.close();
    }
    enum string site = "https://example.org/";
    string[] opened;
    RichText t = richText("mono", selectable: true)("see ", linkSpan("one", onActivate: () { opened ~= "one"; },
        variant: "mono"), " and ", linkSpan("two", site, () { opened ~= "two"; }, variant: "mono"), ".");
    RichText plain = richText("mono")("at ", linkSpan("site", site ~ "plain", variant: "mono"));
    Link alone = link("Site", site ~ "alone");
    Link action = link("Run", onActivate: () {});
    h.setRoot(column(cross: CrossAlign.start)(t, plain, alone, action));
    h.frame();
    float adv = t.size.w / "see one and two.".length;
    /// Point just right of the left edge of column `col` of `n`.
    Point at(Node n, size_t col)
    {
        return n.bounds.pos + Point(col * adv + 1, 8);
    }
    /// Presses `button` at `p` and releases at `q`.
    void drag(Point p, Point q, ubyte button = 1)
    {
        h.inject(PointerKind.move, p);
        h.inject(PointerKind.down, p, 1, button);
        h.inject(PointerKind.move, q);
        h.inject(PointerKind.up, q, 1, button);
        h.frame();
    }

    drag(at(t, 1), at(t, 13));
    assert(t.selector.selected == "ee one and t" && opened.length == 0);
    h.injectKey(Key.c, Mod.ctrl);
    assert(h.clipboard == "ee one and t");
    drag(at(t, 8), at(t, 8));
    h.injectKey(Key.enter);
    assert(opened.length == 0, "no link has the focus");
    h.injectKey(Key.tab);
    assert(h.focused is t && t.accessFocusPart == 1);
    h.injectKey(Key.enter);
    drag(at(t, 5), at(t, 5));
    assert(opened == ["two", "one"]);

    drag(at(t, 13), at(t, 13), 3);
    assert(t.selector.menuOpen);
    h.injectKey('l');
    assert(h.clipboard == site && t.focused && t.selector.menuOpen == false);
    drag(at(t, 5), at(t, 5), 3);
    h.injectKey('l');
    assert(t.selector.menuOpen && h.clipboard == site, "an action has no address");
    h.injectKey(Key.escape);

    Stage stage = cast(Stage) h.tree.root;
    drag(at(plain, 4), at(plain, 4), 3);
    h.injectKey('l');
    assert(h.clipboard == site ~ "plain" && h.focused is plain);
    drag(at(plain, 1), at(plain, 1), 3);
    assert(stage.popups.length == 0, "beside the link");
    clickOn(h, alone, 3);
    h.injectKey('l');
    assert(h.clipboard == site ~ "alone" && h.focused is alone);
    clickOn(h, action, 3);
    assert(stage.popups.length == 0);
    h.setFocus(alone);
    h.injectKey(Key.menu);
    assert(stage.popups.length == 1);
    h.setRoot(link("New", site));
    h.frame();
    assert((cast(Stage) h.tree.root).popups.length == 0);
}
