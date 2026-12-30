/// Single-line text box bound to a string signal: caret, selection, clipboard, word movement, and input method
/// text shown in place of the selection until committed. The retained box and the island function share
/// `LineEdit` for editing and `paintTextBox` for the look.
module dentrite.widgets.textbox;

import core.time : MonoTime, msecs;
import dentrite.bidi : rightToLeft;
import dentrite.immediate;
import dentrite.node;
import dentrite.signals : Signal, effect;
import dentrite.text;
import dentrite.utf : charCount, charLength, charLengthBack, wellFormed;
import dentrite.widgets.editmenu : EditMenu, EditTarget, menuReplaced;
import dentrite.widgets.handles : HandleTarget, SelectionHandles;
import dentrite.widgets.label : lineLeft, TextAlign;
import dentrite.widgets.textgrab : TextGrab;
import std.algorithm.comparison : clamp, max, min;
import std.array : replicate;
import std.ascii : isAlphaNum;
import std.math : isInfinity, round;
import std.uni : graphemeStride;

/// Look of a text box.
struct TextBoxStyle
{
    enum section = "textbox"; /// section name in theme files

    Color fill = Color(0x1e, 0x1e, 0x21, 0xff);        /// background
    Color fillFocus = Color(0x1a, 0x1a, 0x1d, 0xff);   /// background while focused
    Color fillDisabled = Color(0x24, 0x24, 0x27, 0xff); /// background when disabled
    Color border = Color(0x48, 0x48, 0x4e, 0xff);      /// outline
    Color borderFocus = Color(0x4c, 0x8d, 0xf6, 0xff); /// outline while focused
    Color text = Color(0xdd, 0xdd, 0xdd, 0xff);        /// text color
    Color textDisabled = Color(0x80, 0x80, 0x80, 0xff); /// text color when disabled
    Color placeholder = Color(0x78, 0x78, 0x80, 0xff); /// placeholder text color
    Color selection = Color(0x2f, 0x5c, 0xa8, 0xff);   /// selection highlight
    Color caret = Color(0xff, 0xff, 0xff, 0xff);       /// caret color
    float radius = 4;     /// corner radius
    float padX = 6;       /// horizontal padding
    float padY = 4;       /// vertical padding
    float minWidth = 80;  /// width when the parent leaves the width open
    float dragScroll = 50; /// milliseconds per step while a drag is held past the view
    float dragStart = 4;  /// pointer travel that turns a press on the selection into moving its text
    FontKind font = FontKind.ui; /// text font
    float size = 13;      /// text size
    Features features;    /// OpenType features
}

/// True if `e` is a key that types text, so shortcuts without Ctrl, Alt or Super do not fire while typing.
private bool typesText(ref const KeyEvent e)
{
    return e.key >= Key.space && e.key < 0x40000000 && (e.mods & (Mod.ctrl | Mod.alt | Mod.gui)) == 0;
}

/// Content, caret, selection and input method text of a single-line box, with its editing.
struct LineEdit
{
    string text;          /// text being edited
    size_t caret;         /// byte offset of the caret
    size_t anchor;        /// byte offset of the other end of the selection, equal to `caret` for none
    string composing;     /// input method text, not in `text` yet
    size_t composeFrom;   /// byte offset into `composing` where the part being converted starts
    size_t composeTo;     /// byte offset into `composing` where that part ends, also the caret
    float scrollX = 0;    /// horizontal scroll of the text, keeping the caret visible, negative for right to left
                          /// text that does not fill the box
    float caretX = 0;     /// caret x from the text start as last painted, in logical pixels
    MonoTime blinkStart;  /// when the caret blink last restarted, shown from then
    bool showAnchor;      /// the scroll keeps the anchor visible instead, after its handle moved
    bool dragging;        /// selecting with the pointer
    bool lit;             /// the selection showed at the last paint, so a press can pick it up
    TextGrab grab;        /// press on the selection, maybe moving its text
    size_t dropAt;        /// byte offset the moving text would go to
    MonoTime stepAt = MonoTime.max; /// when an island drag held past the view steps on, max for never
    bool password;        /// shows a dot per character, keeps the text off the clipboard and hides compositions
    size_t maxLength;     /// code points editing may bring the text up to, 0 for no limit

    /// Takes `v` from outside, keeping the caret and selection inside it.
    void setText(string v)
    {
        text = v;
        caret = min(caret, text.length);
        anchor = min(anchor, text.length);
    }

    /// Editing key `e`, using the clipboard of `sv` when not null. True if handled, also for keys that type
    /// text, so shortcuts without Ctrl, Alt or Super do not fire while typing.
    bool key(ref const KeyEvent e, Services sv)
    {
        bool shift = (e.mods & Mod.shift) != 0;
        bool word = (e.mods & Mod.ctrl) != 0;
        switch (e.key)
        {
        case Key.left:
        case Key.right:
            bool on = (e.key == Key.right) != rtl;
            if (caret != anchor && shift == false)
            {
                caret = anchor = on ? max(caret, anchor) : min(caret, anchor);
            }
            else if (on)
            {
                move(word ? wordEnd(caret) : next(caret), shift);
            }
            else
            {
                move(word ? wordStart(caret) : prev(caret), shift);
            }
            return true;
        case Key.home:
            move(0, shift);
            return true;
        case Key.end:
            move(text.length, shift);
            return true;
        case Key.backspace:
            if (caret == anchor)
            {
                anchor = word ? wordStart(caret) : prev(caret);
            }
            replace("");
            return true;
        case Key.delete_:
            if (caret == anchor)
            {
                anchor = word ? wordEnd(caret) : next(caret);
            }
            replace("");
            return true;
        case Key.a:
            if (word == false)
            {
                return typesText(e);
            }
            selectAll();
            return true;
        case Key.c:
            if (word == false)
            {
                return typesText(e);
            }
            copy(sv);
            return true;
        case Key.x:
            if (word == false)
            {
                return typesText(e);
            }
            cut(sv);
            return true;
        case Key.v:
            if (word == false)
            {
                return typesText(e);
            }
            paste(sv);
            return true;
        case Key.escape:
            if (grab.moving)
            {
                grab = TextGrab.init;
                return true;
            }
            if (text.length == 0)
            {
                return false;
            }
            anchor = 0;
            caret = text.length;
            replace("");
            return true;
        default:
            return typesText(e);
        }
    }

    /// True if there is a selection that may go on the clipboard, never for a password.
    bool canCopy() const
    {
        return caret != anchor && password == false;
    }

    /// Copies the selection to the clipboard of `sv`. False if it may not or `sv` is null.
    bool copy(Services sv)
    {
        if (sv is null || canCopy == false)
        {
            return false;
        }
        sv.setClipboard(text[min(caret, anchor) .. max(caret, anchor)]);
        return true;
    }

    /// Moves the selection to the clipboard of `sv`.
    void cut(Services sv)
    {
        if (copy(sv))
        {
            replace("");
        }
    }

    /// Replaces the selection with the clipboard text of `sv`, as one line. Nothing without any.
    void paste(Services sv)
    {
        string s = sv is null ? null : sv.clipboard;
        if (s.length > 0)
        {
            replace(singleLine(s));
        }
    }

    /// Selects the whole text.
    void selectAll()
    {
        anchor = 0;
        caret = text.length;
    }

    /// Replaces the selection with typed `s`, line breaks and tabs as spaces, ending any composition.
    void type(string s)
    {
        composing = null;
        replace(singleLine(s));
    }

    /// Shows input method text `s` in place of the selection, single line, null to clear. Bytes `from .. to` of
    /// it are the part being converted, or the caret when equal. Nothing for a password.
    void compose(string s, size_t from, size_t to)
    {
        composing = password ? null : singleLine(s);
        composeFrom = min(from, composing.length);
        composeTo = min(to, composing.length);
    }

    /// Press at byte `i`: places the caret, extends the selection with Shift in `mods`, selects a word on a
    /// double click and everything on a triple. A single click starts a drag.
    void press(size_t i, ubyte clicks, ubyte mods)
    {
        caret = i;
        if ((mods & Mod.shift) == 0)
        {
            anchor = caret;
        }
        if (clicks == 2)
        {
            size_t[2] w = wordAt(caret);
            anchor = w[0];
            caret = w[1];
        }
        else if (clicks >= 3)
        {
            anchor = 0;
            caret = text.length;
        }
        dragging = clicks < 2;
        stepAt = MonoTime.max;
    }

    /// Press on the selection at window point `p`, over byte `i`. The selection stays until `release`.
    void pickUp(Point p, size_t i)
    {
        grab = TextGrab(p, true);
        dropAt = i;
        dragging = false;
        stepAt = MonoTime.max;
    }

    /// Ends a press on the selection at byte `i`. A click puts the caret there, a drag over the box moves the text
    /// there, or a copy with Ctrl in `mods`.
    void release(size_t i, ubyte mods)
    {
        TextGrab g = grab;
        grab = TextGrab.init;
        if (g.moving == false)
        {
            caret = anchor = i;
        }
        else if (g.lands)
        {
            carry(i, (mods & Mod.ctrl) != 0);
        }
    }

    /// Moves the selected text to byte `to`, or a copy of it when `copy`, and selects it there. Nothing for a
    /// place inside the selection. A copy is cut to fit `maxLength`.
    private void carry(size_t to, bool copy)
    {
        size_t a = min(caret, anchor);
        size_t b = max(caret, anchor);
        if (a == b || (to > a && to < b) || (copy == false && (to == a || to == b)))
        {
            return;
        }
        string s = text[a .. b];
        if (copy)
        {
            size_t[2] was = [anchor, caret];
            string before = text;
            anchor = caret = to;
            replace(s);
            anchor = to;
            if (text is before)
            {
                anchor = was[0];
                caret = was[1];
            }
            return;
        }
        if (to < a)
        {
            text = text[0 .. to] ~ s ~ text[to .. a] ~ text[b .. $];
        }
        else
        {
            text = text[0 .. a] ~ text[b .. to] ~ s ~ text[to .. $];
            to -= s.length;
        }
        anchor = to;
        caret = to + s.length;
    }

    /// Moves the caret to `to`, extending the selection when `extend`.
    private void move(size_t to, bool extend)
    {
        caret = to;
        if (extend == false)
        {
            anchor = caret;
        }
    }

    /// Replace the selection with `s`, cut at a grapheme to fit `maxLength`. Nothing when none of `s` fits.
    void replace(string s)
    {
        size_t a = min(caret, anchor);
        size_t b = max(caret, anchor);
        if (maxLength > 0 && s.length > 0)
        {
            size_t kept = charCount(text[0 .. a]) + charCount(text[b .. $]);
            s = fitted(s, maxLength > kept ? maxLength - kept : 0);
            if (s.length == 0)
            {
                return;
            }
        }
        text = text[0 .. a] ~ s ~ text[b .. $];
        caret = anchor = a + s.length;
    }

    /// Character boundary before `i`.
    private size_t prev(size_t i)
    {
        return i == 0 ? 0 : i - charLengthBack(text, i);
    }

    /// Character boundary after `i`.
    private size_t next(size_t i)
    {
        return i >= text.length ? text.length : i + charLength(text, i);
    }

    /// Start of the word at or before `i`, 0 for a password.
    private size_t wordStart(size_t i)
    {
        if (password)
        {
            return 0;
        }
        while (i > 0 && isWordByte(text[i - 1]) == false)
        {
            --i;
        }
        while (i > 0 && isWordByte(text[i - 1]))
        {
            --i;
        }
        return i;
    }

    /// Word holding the character at `i` or just before it, else the run of other characters there, everything
    /// for a password. For selecting a word under a press.
    private size_t[2] wordAt(size_t i)
    {
        if (password)
        {
            return [0, text.length];
        }
        bool word(size_t k)
        {
            return isWordByte(text[k]);
        }

        bool inWord = (i < text.length && word(i)) || (i > 0 && word(i - 1));
        size_t a = i;
        size_t b = i;
        while (a > 0 && word(a - 1) == inWord)
        {
            --a;
        }
        while (b < text.length && word(b) == inWord)
        {
            ++b;
        }
        return [a, b];
    }

    /// End of the word at or after `i`, the text end for a password.
    private size_t wordEnd(size_t i)
    {
        if (password)
        {
            return text.length;
        }
        while (i < text.length && isWordByte(text[i]) == false)
        {
            ++i;
        }
        while (i < text.length && isWordByte(text[i]))
        {
            ++i;
        }
        return i;
    }

    /// True if the text runs right to left, so it starts at the right and Left goes on in it.
    bool rtl() const
    {
        return password == false && rightToLeft(text);
    }

    /// Text as drawn: the text, or a dot per character for a password.
    string shown() const
    {
        return password ? mask.replicate(charCount(text)) : text;
    }

    /// Byte offset into `shown` of byte `i` of the text.
    size_t toShown(size_t i) const
    {
        return password ? mask.length * charCount(text[0 .. min(i, text.length)]) : i;
    }

    /// Byte offset into the text of byte `j` of `shown`.
    size_t fromShown(size_t j) const
    {
        if (password == false)
        {
            return j;
        }
        size_t i;
        foreach (size_t k; 0 .. j / mask.length)
        {
            if (i >= text.length)
            {
                break;
            }
            i += charLength(text, i);
        }
        return i;
    }

    /// Selects from `anchor` to `caret`, byte offsets into `shown`, as a screen reader asks. False when `caret`
    /// is past the end.
    bool selectShown(size_t anchor, size_t caret)
    {
        size_t n = toShown(text.length);
        if (caret > n)
        {
            return false;
        }
        this.caret = fromShown(caret);
        this.anchor = fromShown(anchor <= n ? anchor : caret);
        dragging = false;
        grab = TextGrab.init;
        return true;
    }
}

/// Whether byte `c` is part of a word: letters, digits, `_` and any non-ASCII byte.
private bool isWordByte(char c)
{
    return isAlphaNum(c) || c == '_' || c >= 0x80;
}

/// Dot drawn for each character of a password.
private enum string mask = "•";

/// Size of a text box under `c`: the bounded width or the minimum, one line tall.
Size measureTextBox(Constraints c, const ref TextBoxStyle s, TextSystem t)
{
    return Size(isInfinity(c.maxW) ? s.minWidth : c.maxW, t.lineHeight(s.font, s.size) + s.padY * 2);
}

/// Byte offset of `e` under window x `wx` in a box at `r`, with the scroll of the last paint.
size_t indexAtX(ref const LineEdit e, Rect r, const ref TextBoxStyle s, TextSystem t, float wx)
{
    float local = wx - (r.x + s.padX - round(e.scrollX));
    return e.fromShown(t.shape(s.font, s.size, e.shown, s.features).indexAt(local * t.ppp));
}

/// True if window x `wx` is over the selection as last painted in a box at `r`.
private bool onSelection(ref const LineEdit e, Rect r, const ref TextBoxStyle s, TextSystem t, float wx)
{
    if (e.lit == false || e.caret == e.anchor)
    {
        return false;
    }
    ShapedRun run = t.shape(s.font, s.size, e.shown, s.features);
    float px = (wx - (r.x + s.padX - round(e.scrollX))) * t.ppp;
    foreach (float[2] x; run.extents(run.whole, e.toShown(min(e.caret, e.anchor)), e.toShown(max(e.caret, e.anchor))))
    {
        if (px >= x[0] && px < x[1])
        {
            return true;
        }
    }
    return false;
}

/// True if a press at window x `wx` picks up the selected text, never for a password. See `onSelection`.
private bool overSelection(ref const LineEdit e, Rect r, const ref TextBoxStyle s, TextSystem t, float wx)
{
    return e.password == false && onSelection(e, r, s, t, wx);
}

/// True if a drag held at window x `wx`, with its end at byte `i`, is past the view and has text left to scroll to.
private bool scrollsOn(ref const LineEdit e, Rect r, const ref TextBoxStyle s, float trailing, float wx, size_t i)
{
    bool before = wx < r.x + s.padX;
    bool after = wx > r.right - s.padX - trailing;
    return ((e.rtl ? after : before) && i > 0) || ((e.rtl ? before : after) && i < e.text.length);
}

/// Byte offset a drag held past the view at window x `wx` steps to: the text there, at least a character on.
private size_t stepIndex(ref const LineEdit e, Rect r, const ref TextBoxStyle s, TextSystem t, float trailing,
    float wx)
{
    float left = r.x + s.padX;
    // just past the edge the nearest offset is still the one in view
    wx = wx < left ? min(wx, left - s.size) : max(wx, r.right - s.padX - trailing + s.size);
    return indexAtX(e, r, s, t, wx);
}

/// Line of `e` for screen readers in a box at window rect `r`, with the scroll of the last paint.
AccessLine[] accessLinesOf(ref const LineEdit e, Rect r, const ref TextBoxStyle s, TextSystem t)
{
    string shown = e.shown;
    ShapedRun run = t.shape(s.font, s.size, shown, s.features);
    AccessLine[] o;
    foreach (ref CharSpan p; run.charSpans(run.whole, 0, shown.length, t.ppp))
    {
        Rect box = Rect(r.x + s.padX - round(e.scrollX) + p.left, r.y + s.padY, p.edges[$ - 1],
            t.lineHeight(s.font, s.size));
        o ~= AccessLine(p.from, p.to, box, p.edges, p.rtl, o.length > 0);
    }
    return o;
}

/// Caret of `e` in a box at `r` as last painted, in window coordinates.
Rect caretRectOf(ref const LineEdit e, Rect r, const ref TextBoxStyle s, TextSystem t)
{
    return Rect(r.x + s.padX - round(e.scrollX) + e.caretX, r.y + s.padY, 1, t.lineHeight(s.font, s.size));
}

/// True if a caret blinking since `start` shows at `now`, with `next` set to when that changes.
bool caretBlink(MonoTime start, MonoTime now, out MonoTime next)
{
    long ms = (now - start).total!"msecs";
    next = now + msecs(530 - ms % 530);
    return ms % 1000 < 530;
}

/// Paints a text box of `e` in `r`: box, selection, text, input method text, and the caret when `caretOn`.
/// Scrolls `e` so the caret, or the anchor for `showAnchor`, stays in view and records where the caret went. While
/// text moves the caret shows where it would go. `trailing` is kept clear at the right.
/// Shared by the retained node and the island function.
void paintTextBox(ref PaintContext ctx, Rect r, const ref TextBoxStyle s, ref LineEdit e, string placeholder,
    float trailing, bool focused, bool enabled, bool caretOn)
{
    TextSystem t = ctx.text;
    ctx.list.rect(r, enabled == false ? s.fillDisabled : focused ? s.fillFocus : s.fill, s.radius,
        focused ? s.borderFocus : s.border, 1);
    Rect inner = r.inset(Insets(s.padX, 0, s.padX + trailing, 0));
    float top = r.y + s.padY;
    float lineH = t.lineHeight(s.font, s.size);
    float baseline = top + t.ascent(s.font, s.size);
    size_t a = e.toShown(min(e.caret, e.anchor));
    size_t b = e.toShown(max(e.caret, e.anchor));
    bool composes = e.composing.length > 0;
    string drawn = e.shown;
    string shown = composes ? drawn[0 .. a] ~ e.composing ~ drawn[b .. $] : drawn;
    ShapedRun run = t.shape(s.font, s.size, shown, s.features);
    float caretPx = run.caretX(composes ? a + e.composeTo : e.toShown(e.caret)) / t.ppp;
    e.caretX = caretPx;
    bool moving = e.grab.moving && composes == false;
    float dropPx = moving ? run.caretX(min(e.dropAt, e.text.length)) / t.ppp : 0;
    float seenPx = moving ? dropPx : e.showAnchor ? run.caretX(e.toShown(e.anchor)) / t.ppp : caretPx;
    e.lit = focused && e.caret != e.anchor && composes == false;
    float viewW = inner.w;
    if (seenPx - e.scrollX > viewW - 1)
    {
        e.scrollX = seenPx - viewW + 1;
    }
    if (seenPx - e.scrollX < 0)
    {
        e.scrollX = seenPx;
    }
    float over = run.width / t.ppp - viewW + 1;
    e.scrollX = run.whole.rtl ? clamp(e.scrollX, min(0f, over), over) : clamp(e.scrollX, 0, max(0f, over));
    float x0 = inner.x - round(e.scrollX);
    ctx.clipped(inner, {
        if (shown.length == 0 && placeholder.length > 0)
        {
            ShapedRun hint = t.shape(s.font, s.size, placeholder, s.features);
            ctx.list.text(hint, Point(inner.x + lineLeft(hint.whole, TextAlign.start, viewW, t.ppp), baseline),
                s.placeholder);
        }
        if (e.lit)
        {
            foreach (float[2] x; run.extents(run.whole, a, b))
            {
                float left = x[0] / t.ppp;
                ctx.list.rect(Rect(x0 + left, top, x[1] / t.ppp - left, lineH), s.selection);
            }
        }
        ctx.list.text(run, Point(x0, baseline), enabled ? s.text : s.textDisabled);
        if (composes)
        {
            underline(ctx, run, a, a + e.composing.length, x0, top + lineH - 1, 1, s.text);
            underline(ctx, run, a + e.composeFrom, a + e.composeTo, x0, top + lineH - 2, 2, s.text);
        }
        if (moving ? e.grab.lands : focused && caretOn)
        {
            ctx.list.rect(Rect(x0 + (moving ? dropPx : caretPx), top, 1, lineH), s.caret);
        }
    });
}

/// Line under bytes `from .. to` of `run`, `thick` pixels from `y` down, none when empty.
private void underline(ref PaintContext ctx, ShapedRun run, size_t from, size_t to, float x0, float y,
    float thick, Color c)
{
    foreach (float[2] x; run.extents(run.whole, from, to))
    {
        float left = x[0] / ctx.text.ppp;
        ctx.list.rect(Rect(x0 + left, y, x[1] / ctx.text.ppp - left, thick), c);
    }
}

/// Retained single-line text box. Open for the combo box, which takes keys before the box does.
class TextBox : Node, Composer, HandleTarget, EditTarget
{
    Signal!string value;  /// bound text
    string placeholder;   /// placeholder text shown while empty
    LineEdit line;        /// content, caret and selection
    float trailing = 0;   /// space at the right end kept clear of text, for a combo box arrow
    bool enabled = true;  /// takes focus and input
    private SelectionHandles handles; /// touch selection handles, made on first use
    private EditMenu editMenu; /// default context menu, made on first use
    private bool handlesBack;  /// show the handles again once the menu closes
    private bool handleHeld; /// selecting with a touch handle
    private bool caretHeld;  /// the held drag moves the caret end, else the anchor end
    private float dragX = 0; /// where the held drag aims, window x

    /// Creates a box over `value`. The binding effect belongs to the current owner.
    this(Signal!string value, string placeholder)
    {
        this.value = value;
        this.placeholder = placeholder;
        interactive = true;
        focusable = true;
        textInput = true;
        longPress = true;
        hasContextMenu = true;
        cursor = CursorShape.text;
        effect(() {
            string v = value.get;
            if (v != line.text)
            {
                line.setText(v);
                markNeedsPaint();
            }
        });
    }

    /// Current content.
    ref string text() return
    {
        return line.text;
    }

    /// Byte offset of the caret.
    ref size_t caret() return
    {
        return line.caret;
    }

    /// Other end of the selection.
    ref size_t anchor() return
    {
        return line.anchor;
    }

    /// Code points typing and pasting may bring the text up to, 0 for no limit.
    ref size_t maxLength() return
    {
        return line.maxLength;
    }

    /// Enables or disables. Disabling drops focus.
    void setEnabled(bool on)
    {
        if (on == enabled)
        {
            return;
        }
        enabled = on;
        if (on == false && editMenu !is null)
        {
            editMenu.close();
        }
        focusable = on;
        cursor = on ? CursorShape.text : CursorShape.arrow;
        if (on == false && focused && tree !is null && tree.services !is null)
        {
            tree.services.setFocus(null);
        }
        markNeedsPaint();
    }

    /// True if there is a selection that may be cut, never for a password.
    bool canCut()
    {
        return enabled && line.canCopy;
    }

    /// True if there is a selection that may be copied, never for a password.
    bool canCopy()
    {
        return line.canCopy;
    }

    /// True if it takes input. Says nothing about the clipboard.
    bool canPaste()
    {
        return enabled;
    }

    /// Moves the selected text to the clipboard, except for a password.
    void cut()
    {
        if (enabled)
        {
            string before = line.text;
            line.cut(services);
            settle(before);
        }
    }

    /// Copies the selected text to the clipboard, except for a password.
    void copy()
    {
        line.copy(services);
    }

    /// Replaces the selection with the clipboard text, if it has any.
    void paste()
    {
        if (enabled)
        {
            string before = line.text;
            line.paste(services);
            settle(before);
        }
    }

    /// Selects the whole text.
    void selectAll()
    {
        line.selectAll();
        touch();
    }

    /// Services of the window, or null outside of one.
    private Services services()
    {
        return tree is null ? null : tree.services;
    }

    /// Writes the value if the text is no longer `before`, and shows the caret without handles.
    private void settle(string before)
    {
        if (line.text != before)
        {
            value.set(line.text);
        }
        hideHandles();
        touch();
    }

    /// True while its default context menu is open, which holds the focus until it closes.
    bool menuOpen() const
    {
        return editMenu !is null && editMenu.isOpen;
    }

    /// Opens the default menu, with the caret put under a press outside the selection. A context menu around the box
    /// alone replaces it, see `menuReplaced`.
    override bool onContextMenu(Point p, bool keyboard)
    {
        if (enabled == false || tree is null || menuReplaced(this))
        {
            return false;
        }
        if (tree.services !is null)
        {
            tree.services.setFocus(this);
        }
        TextBoxStyle s = tree.style!TextBoxStyle();
        // a long press just selected a word, not painted yet
        if (keyboard == false && handlesShown == false && onSelection(line, bounds, s, tree.text, p.x) == false)
        {
            line.caret = line.anchor = indexAtX(line, bounds, s, tree.text, p.x);
            touch();
        }
        if (editMenu is null)
        {
            editMenu = new EditMenu(this, &menuClosed);
        }
        handlesBack = handlesShown;
        // clear of the word a long press selected
        Rect at = handlesBack && keyboard == false ? Rect(p.x, bounds.y, 0, bounds.h) : Rect(p.x, p.y, 0, 0);
        editMenu.open(tree, at, keyboard);
        return true;
    }

    /// Shows the handles again, or acts on the focus that left for good.
    private void menuClosed()
    {
        if (focused == false)
        {
            onFocus(false);
        }
        else if (handlesBack && line.caret != line.anchor)
        {
            showHandles();
        }
        markNeedsPaint();
    }

    /// Text field with its text and hint. Name it with `accessName` or a label.
    override void describe(ref AccessInfo a)
    {
        a.role = line.password ? Role.passwordInput : Role.textInput;
        a.value = line.shown;
        a.placeholder = placeholder;
        a.disabled = enabled == false;
        a.caret = line.toShown(line.caret);
        a.anchor = line.toShown(line.anchor);
        a.allow(AccessAction.setValue);
        a.allow(AccessAction.setSelection);
        if (tree !is null)
        {
            TextBoxStyle s = tree.style!TextBoxStyle();
            a.lines = accessLinesOf(line, bounds, s, tree.text);
        }
    }

    /// Replaces the text, or moves the caret and selection.
    override bool accessAction(ref const AccessRequest r)
    {
        if (enabled && r.action == AccessAction.setSelection && line.selectShown(r.anchor, r.caret))
        {
            touch();
            return true;
        }
        if (r.action != AccessAction.setValue || enabled == false || r.text is null)
        {
            return false;
        }
        line.composing = null;
        line.anchor = 0;
        line.caret = line.text.length;
        line.replace(singleLine(r.text));
        value.set(line.text);
        markNeedsPaint();
        return true;
    }

    /// Bounded width or the minimum, one line tall.
    protected override Size performLayout(Constraints c)
    {
        TextBoxStyle s = tree.style!TextBoxStyle();
        return measureTextBox(c, s, tree.text);
    }

    /// Box, selection, text, caret.
    override void paint(ref PaintContext ctx, Point origin)
    {
        TextBoxStyle s = ctx.style!TextBoxStyle();
        bool caretOn;
        if (focused && tree.services !is null)
        {
            MonoTime next;
            caretOn = caretBlink(line.blinkStart, tree.services.now, next);
            markNeedsPaintAt(next);
        }
        paintTextBox(ctx, Rect(origin.x, origin.y, size.w, size.h), s, line, placeholder, trailing,
            focused || menuOpen, enabled, caretOn);
        if (handles !is null && handles.shown)
        {
            ShapedRun run = ctx.text.shape(s.font, s.size, line.shown, s.features);
            float x0 = bounds.x + s.padX - round(line.scrollX);
            float left = bounds.x + s.padX;
            float right = bounds.right - s.padX - trailing;
            Rect at(size_t i)
            {
                return Rect(x0 + run.caretX(line.toShown(i)) / ctx.text.ppp, bounds.y + s.padY, 1,
                    ctx.text.lineHeight(s.font, s.size));
            }

            Rect a = at(line.anchor);
            Rect c = at(line.caret);
            handles.place(a, focused && a.x >= left && a.x <= right, c, focused && c.x >= left && c.x <= right);
        }
    }

    /// Selects the word under `p` with handles to change it. The context menu still opens.
    override bool onLongPress(Point p)
    {
        if (enabled == false || tree is null)
        {
            return false;
        }
        if (tree.services !is null)
        {
            tree.services.setFocus(this);
        }
        TextBoxStyle s = tree.style!TextBoxStyle();
        line.press(indexAtX(line, bounds, s, tree.text, p.x), 2, 0);
        showHandles();
        touch();
        return false;
    }

    /// Moves an end of the selection to the text under `p`, from a handle.
    void dragHandle(bool caretEnd, Point p)
    {
        handleHeld = true;
        caretHeld = caretEnd;
        dragTo(p.x);
    }

    /// Stops scrolling for a handle let go.
    void dropHandle()
    {
        endSelecting();
    }

    /// Moves the held end of the selection to the text under window x `x`, and on from there while past the view.
    private void dragTo(float x)
    {
        dragX = x;
        TextBoxStyle s = tree.style!TextBoxStyle();
        selectTo(indexAtX(line, bounds, s, tree.text, x), s);
    }

    /// Moves the held end of the selection, or the place moving text would go, to byte `i`, and asks for
    /// `dragScroll` while there is text to scroll to.
    private void selectTo(size_t i, const ref TextBoxStyle s)
    {
        if (line.grab.moving)
        {
            line.dropAt = i;
        }
        else if (caretHeld)
        {
            line.caret = i;
        }
        else
        {
            line.anchor = i;
        }
        touch();
        line.showAnchor = caretHeld == false;
        if (scrollsOn(line, bounds, s, trailing, dragX, i) == false)
        {
            tree.cancelCall(this);
        }
        // moves must not push the next step back
        else if (tree.hasCall(this) == false)
        {
            tree.callAt(this, MonoTime.currTime + msecs(cast(long) s.dragScroll), &dragScroll);
        }
    }

    /// Steps a drag held past the view on, further the farther out it is, until the text ends.
    private void dragScroll()
    {
        if (enabled == false || (line.dragging == false && handleHeld == false && line.grab.moving == false))
        {
            return;
        }
        TextBoxStyle s = tree.style!TextBoxStyle();
        selectTo(stepIndex(line, bounds, s, tree.text, trailing, dragX), s);
    }

    /// Lets go of a drag selection or of moving text, which stays where it was.
    private void endSelecting()
    {
        if (tree !is null)
        {
            tree.cancelCall(this);
        }
        line.dragging = false;
        line.grab = TextGrab.init;
        handleHeld = false;
    }

    /// True while touch selection handles show.
    bool handlesShown()
    {
        return handles !is null && handles.shown;
    }

    /// Shows the touch selection handles.
    private void showHandles()
    {
        if (handles is null)
        {
            handles = new SelectionHandles(this, this);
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

    /// Drops the menu and handles with the box.
    override void onDetach()
    {
        endSelecting();
        if (editMenu !is null)
        {
            editMenu.drop();
        }
        hideHandles();
    }

    /// Shows input method text in place of the selection, single line, until committed or cleared.
    void compose(string s, size_t from, size_t to)
    {
        line.compose(enabled ? s : null, from, to);
        touch();
    }

    /// Caret in window coordinates as last painted.
    Rect caretRect()
    {
        TextBoxStyle s = tree.style!TextBoxStyle();
        return caretRectOf(line, bounds, s, tree.text);
    }

    /// Restarts the blink and scrolls to the caret, so it shows right after a change.
    private void touch()
    {
        line.showAnchor = false;
        if (tree !is null && tree.services !is null)
        {
            line.blinkStart = tree.services.now;
        }
        markNeedsPaint();
    }

    /// Caret placement, word or full selection on double click, drag selection, moving selected text by mouse.
    override bool onPointer(ref const PointerEvent e)
    {
        if (enabled == false)
        {
            return false;
        }
        TextBoxStyle s = tree.style!TextBoxStyle();
        switch (e.kind)
        {
        case PointerKind.down:
            if (e.button != 1)
            {
                return false;
            }
            size_t at = indexAtX(line, bounds, s, tree.text, e.pos.x);
            caretHeld = true;
            if (e.source == PointerSource.mouse && e.clicks == 1 && (e.mods & Mod.shift) == 0
                && overSelection(line, bounds, s, tree.text, e.pos.x))
            {
                line.pickUp(e.pos, at);
                hideHandles();
                return true;
            }
            line.press(at, e.clicks, e.mods);
            if (e.source != PointerSource.mouse && e.clicks == 2)
            {
                showHandles();
            }
            else
            {
                hideHandles();
            }
            touch();
            return true;
        case PointerKind.enter:
            pointAt(e.pos, s);
            return false;
        case PointerKind.move:
            if (line.dragging || line.grab.follow(e.pos, bounds, s.dragStart))
            {
                dragTo(e.pos.x);
                return true;
            }
            if (line.grab.held == false)
            {
                pointAt(e.pos, s);
            }
            return line.grab.held;
        case PointerKind.up:
            if (line.grab.held && e.button == 1)
            {
                string before = line.text;
                line.grab.follow(e.pos, bounds, s.dragStart);
                line.release(indexAtX(line, bounds, s, tree.text, e.pos.x), e.mods);
                if (line.text != before)
                {
                    value.set(line.text);
                }
                touch();
            }
            endSelecting();
            return true;
        case PointerKind.cancel:
            endSelecting();
            touch();
            return true;
        default:
            return false;
        }
    }

    /// Picks the cursor for the pointer at window point `p`: an arrow over text a press would pick up.
    private void pointAt(Point p, const ref TextBoxStyle s)
    {
        cursor = overSelection(line, bounds, s, tree.text, p.x) ? CursorShape.arrow : CursorShape.text;
    }

    /// Escape puts moving text back, before a box around this one takes the key.
    override bool onKeyPreview(ref const KeyEvent e)
    {
        if (line.grab.moving == false || e.key != Key.escape)
        {
            return false;
        }
        endSelecting();
        touch();
        return true;
    }

    /// Editing keys.
    override bool onKey(ref const KeyEvent e)
    {
        if (enabled == false)
        {
            return false;
        }
        string before = line.text;
        if (line.key(e, services) == false)
        {
            return false;
        }
        settle(before);
        return true;
    }

    /// Inserts typed text.
    override bool onText(string s)
    {
        line.composing = null;
        if (enabled == false)
        {
            return false;
        }
        hideHandles();
        line.type(s);
        value.set(line.text);
        touch();
        return true;
    }

    /// Restarts the blink and repaints, and drops the handles when focus leaves.
    override void onFocus(bool gained)
    {
        endSelecting();
        line.composing = null;
        if (gained == false)
        {
            hideHandles();
        }
        touch();
    }
}

/// `s` with line breaks and tabs turned into spaces.
private string singleLine(string s)
{
    char[] o = s.dup;
    foreach (ref char c; o)
    {
        if (c == '\n' || c == '\r' || c == '\t')
        {
            c = ' ';
        }
    }
    return o.idup;
}

/// Longest start of `s` holding at most `room` code points and ending on a grapheme boundary.
private string fitted(string s, size_t room)
{
    string plain = wellFormed(s, "?"); // same offsets, graphemeStride throws on invalid UTF-8
    size_t end;
    while (end < s.length)
    {
        size_t g = graphemeStride(plain, end);
        size_t n = charCount(s[end .. end + g]);
        if (n > room)
        {
            break;
        }
        room -= n;
        end += g;
    }
    return s[0 .. end];
}

/// Retained text box: `textBox(query, placeholder: "Filter")`. `enabled` greys it out and stops input when false.
/// `password` draws a dot per character, keeps the text off the clipboard and asks for input methods off. `kind`
/// picks the on-screen keyboard of other fields, such as `TextKind.email`. `maxLength` caps the code points typing
/// and pasting bring in, 0 for no limit.
TextBox textBox(Signal!string value, string placeholder = null, bool delegate() enabled = null,
    string tooltip = null, string accessName = null, bool password = false, TextKind kind = TextKind.plain,
    size_t maxLength = 0)
{
    TextBox b = new TextBox(value, placeholder);
    b.line.password = password;
    b.line.maxLength = maxLength;
    b.textKind = password ? TextKind.password : kind;
    b.setTooltip(tooltip);
    b.accessName = accessName;
    if (enabled !is null)
    {
        effect(() { b.setEnabled(enabled()); });
    }
    return b;
}

/// Paint-only text box declared by an island pass, over editing state kept in the island's memory.
final class TextBoxBox : Node
{
    TextBoxStyle style; /// style in use, resolved from the theme
    LineEdit* line;     /// editing state, scrolled by paint
    string placeholder; /// placeholder text shown while empty
    bool hasFocus;      /// focused inside the island
    bool enabled;       /// takes input
    bool caretOn;       /// caret shown at this blink phase
    Ui ui;              /// island context told where the caret is for the input method, null when not focused

    /// Creates a box.
    this(TextBoxStyle style, LineEdit* line, string placeholder, bool hasFocus, bool enabled, bool caretOn)
    {
        this.style = style;
        this.line = line;
        this.placeholder = placeholder;
        this.hasFocus = hasFocus;
        this.enabled = enabled;
        this.caretOn = caretOn;
    }

    /// Text field with its text and hint.
    override void describe(ref AccessInfo a)
    {
        a.role = line.password ? Role.passwordInput : Role.textInput;
        a.value = line.shown;
        a.placeholder = placeholder;
        a.disabled = enabled == false;
        a.caret = line.toShown(line.caret);
        a.anchor = line.toShown(line.anchor);
        if (tree !is null)
        {
            a.lines = accessLinesOf(*line, bounds, style, tree.text);
        }
    }

    /// Same size as the retained box.
    protected override Size performLayout(Constraints c)
    {
        return measureTextBox(c, style, tree.text);
    }

    /// Same look as the retained box.
    override void paint(ref PaintContext ctx, Point origin)
    {
        Rect r = Rect(origin.x, origin.y, size.w, size.h);
        paintTextBox(ctx, r, style, *line, placeholder, 0, hasFocus, enabled, caretOn);
        if (ui !is null)
        {
            ui.caret = caretRectOf(*line, r, style, ctx.text);
        }
    }
}

/// Island text box over `value`. A press places the caret, a drag selects or moves the selected text, and double and
/// triple clicks select a word and everything. With focus it takes typed text, editing keys, the clipboard and input
/// method text, and leaves other keys, such as Enter, to the pass. True on the passes it changes `value`. `password`
/// draws a dot per character, keeps the text off the clipboard and asks for input methods off, `kind` picks the
/// on-screen keyboard of other fields, `maxLength` caps the code points typing and pasting bring in.
bool textBox(Ui ui, ref string value, string placeholder = null, bool enabled = true, string accessName = null,
    bool password = false, TextKind kind = TextKind.plain, size_t maxLength = 0, string file = __FILE__,
    size_t line = __LINE__)
{
    Id i = ui.id(file, line);
    Press p = ui.clickable(i, enabled);
    TextBoxStyle s = ui.style!TextBoxStyle();
    LineEdit* ed = ui.memoryFor(i, LineEdit.init);
    ed.password = password;
    ed.maxLength = maxLength;
    if (ed.text != value)
    {
        ed.setText(value);
    }
    bool has = ui.focusStop(i, enabled);
    Rect r = ui.lastRect(i);
    TextSystem t = ui.tree.text;
    bool touched;
    if (p.pressedNow)
    {
        size_t at = indexAtX(*ed, r, s, t, ui.mouse.x);
        if (ui.source == PointerSource.mouse && ui.clicks == 1 && (ui.mods & Mod.shift) == 0
            && overSelection(*ed, r, s, t, ui.mouse.x))
        {
            ed.pickUp(ui.mouse, at);
        }
        else
        {
            ed.press(at, ui.clicks, ui.mods);
        }
        touched = true;
    }
    bool moving = (p.held || ui.released) && ed.grab.follow(ui.mouse, r, s.dragStart);
    if (p.pressedNow == false && p.held && (ed.dragging || moving))
    {
        size_t at = indexAtX(*ed, r, s, t, ui.mouse.x);
        if (scrollsOn(*ed, r, s, 0, ui.mouse.x, at) == false)
        {
            ed.stepAt = MonoTime.max;
        }
        else
        {
            bool due = ui.now >= ed.stepAt;
            if (due)
            {
                at = stepIndex(*ed, r, s, t, 0, ui.mouse.x);
            }
            if (due || ed.stepAt == MonoTime.max)
            {
                ed.stepAt = ui.now + msecs(cast(long) s.dragScroll);
            }
            ui.requestFrameAt(ed.stepAt);
        }
        size_t* end = moving ? &ed.dropAt : &ed.caret;
        touched = at != *end;
        *end = at;
    }
    if (p.held == false)
    {
        if (ui.released && has && ed.grab.held)
        {
            ed.release(indexAtX(*ed, r, s, t, ui.mouse.x), ui.releaseMods);
            touched = true;
        }
        ed.grab = TextGrab.init;
        ed.dragging = false;
    }
    ed.composing = null;
    if (has)
    {
        ui.textKind = password ? TextKind.password : kind;
        if (ui.typed.length > 0)
        {
            ed.type(ui.typed);
            ui.typed = null;
            touched = true;
        }
        KeyEvent[] left;
        foreach (KeyEvent k; ui.keys)
        {
            if (ed.key(k, ui.services))
            {
                touched = true;
            }
            else
            {
                left ~= k;
            }
        }
        ui.keys = left;
        if (ui.composing.length > 0)
        {
            ed.compose(ui.composing, ui.composeFrom, ui.composeTo);
        }
    }
    if (touched)
    {
        ed.blinkStart = ui.now;
    }
    bool changed = ed.text != value;
    value = ed.text;
    ui.again = ui.again || changed;
    bool caretOn;
    if (has)
    {
        MonoTime next;
        caretOn = caretBlink(ed.blinkStart, ui.now, next);
        ui.requestFrameAt(next);
    }
    TextBoxBox n = new TextBoxBox(s, ed, placeholder, has, enabled, caretOn);
    n.ui = has ? ui : null;
    n.accessName = accessName;
    ui.put(n);
    ui.track(n, i);
    return changed;
}

// Typing, selection and word deletion write the signal, and outside writes show up.
unittest
{
    import dentrite.signals : signal;

    Signal!string q = signal("");
    TextBox b = textBox(q);
    b.onText("main.d");
    assert(q.peek == "main.d" && b.caret == 6);
    KeyEvent k = KeyEvent(Key.left, Mod.shift);
    b.onKey(k);
    b.onKey(k);
    b.onText("x");
    assert(q.peek == "mainx" && b.caret == 5);
    KeyEvent wordBack = KeyEvent(Key.backspace, Mod.ctrl);
    b.onKey(wordBack);
    assert(q.peek == "" && b.caret == 0);
    q.set("parser.d");
    assert(b.text == "parser.d" && b.caret == 0);
    KeyEvent end = KeyEvent(Key.end, 0);
    b.onKey(end);
    KeyEvent left = KeyEvent(Key.left, Mod.ctrl);
    b.onKey(left);
    assert(b.caret == 7, "start of the word d");
    b.onText("é");
    KeyEvent bs = KeyEvent(Key.backspace, 0);
    b.onKey(bs);
    assert(q.peek == "parser.d", "a two-byte character removed whole");
    b.setEnabled(false);
    assert(b.onText("x") == false && b.onKey(bs) == false && q.peek == "parser.d" && b.focusable == false);
}

// A password shows a dot per character, moves by character only, keeps the clipboard and input methods out, and
// maps carets between the text and its dots.
unittest
{
    import dentrite.signals : signal;

    Signal!string q = signal("");
    TextBox b = textBox(q, password: true);
    b.onText("hé!");
    assert(q.peek == "hé!" && b.line.shown == "•••");
    assert(b.line.toShown(3) == 6 && b.line.fromShown(6) == 3 && b.line.fromShown(9) == 4);
    AccessInfo a;
    b.describe(a);
    assert(a.role == Role.passwordInput && a.value == "•••" && a.caret == 9);
    KeyEvent left = KeyEvent(Key.left, Mod.ctrl);
    b.onKey(left);
    assert(b.caret == 0, "the whole password is one word");
    KeyEvent all = KeyEvent(Key.a, Mod.ctrl);
    b.onKey(all);
    KeyEvent cut = KeyEvent(Key.x, Mod.ctrl);
    b.onKey(cut);
    assert(q.peek == "hé!", "cutting does nothing");
    b.compose("か", 0, 3);
    assert(b.line.composing.length == 0);
}

// `maxLength` counts code points, cuts typing and pasting at a grapheme, leaves the app's own text alone and
// holds for screen readers too.
unittest
{
    import dentrite.signals : signal;

    Signal!string q = signal("");
    TextBox b = textBox(q, maxLength: 4);
    b.onText("añ");
    b.onText("cdef");
    assert(q.peek == "añcd" && b.caret == 5, "ñ is one code point of two bytes");
    b.onText("x");
    assert(q.peek == "añcd" && b.caret == 5, "full");
    KeyEvent bs = KeyEvent(Key.backspace, 0);
    b.onKey(bs);
    b.onText("e\u0301");
    assert(q.peek == "añc", "an accent and its letter go in together or not at all");
    b.anchor = 0;
    b.caret = 3;
    b.onText("e\u0301z");
    assert(q.peek == "e\u0301zc", "the selection frees its room");
    q.set("longer than four");
    assert(b.text == "longer than four");
    b.onText("x");
    assert(q.peek == "longer than four", "over the limit, typing adds nothing");
    AccessRequest r = AccessRequest(0, AccessAction.setValue, "a\nbcdef");
    assert(b.accessAction(r) && q.peek == "a bc");

    LineEdit e;
    e.maxLength = 3;
    e.type("👍🏽👍🏽");
    assert(e.text == "👍🏽", "an emoji with its skin tone is two code points");
}

// Focus on a field, retained or in an island, asks the platform for text input of its kind: hidden for a password,
// a number for a spin box, several lines for a text area, plain again for a plain box.
unittest
{
    import dentrite.containers : column, expanded;
    import dentrite.headless : HeadlessPlatform;
    import dentrite.host : Host;
    import dentrite.island : Island, island;
    import dentrite.signals : signal;
    import dentrite.widgets.menu : menuHost;
    import dentrite.widgets.spinbox : SpinBox, spinBox;
    import dentrite.widgets.textarea : TextArea, textArea;

    Host h = menuHost(300, 300);
    scope (exit)
    {
        h.close();
    }
    HeadlessPlatform p = cast(HeadlessPlatform) h.platform;
    TextBox plain = textBox(signal(""));
    TextBox secret = textBox(signal(""), password: true);
    TextBox mail = textBox(signal(""), kind: TextKind.email);
    SpinBox spin = spinBox(signal(1), 0, 10);
    TextArea area = textArea(signal(""));
    string name, pass, user;
    Island isl = island((Ui ui) {
        ui.textBox(name);
        ui.textBox(pass, password: true);
        ui.textBox(user, kind: TextKind.username);
    });
    h.setRoot(column()(plain, secret, mail, spin, area, expanded(isl)));
    h.frame();
    h.setFocus(secret);
    assert(p.textOn && p.textKind == TextKind.password);
    h.setFocus(plain);
    assert(p.textOn && p.textKind == TextKind.plain);
    h.setFocus(mail);
    assert(p.textKind == TextKind.email);
    h.setFocus(spin.field);
    assert(p.textKind == TextKind.number);
    h.setFocus(area);
    assert(p.textKind == TextKind.multiline);
    h.setFocus(isl);
    isl.enterFocus(false);
    h.frame();
    assert(p.textOn && p.textKind == TextKind.plain, "the island's first box is plain");
    h.injectKey(Key.tab);
    h.frame();
    assert(p.textOn && p.textKind == TextKind.password, "its second is a password");
    h.injectKey(Key.tab);
    h.frame();
    assert(p.textKind == TextKind.username, "its third a user name");
}

// A drag selection held past the view keeps scrolling without moves, even right at the edge, retained and in an
// island, and stops at either end of the text, back inside the view and on release.
unittest
{
    import dentrite.containers : column, sized;
    import dentrite.host : Host;
    import dentrite.island : Island, island;
    import dentrite.signals : signal;
    import dentrite.theme : Theme;
    import dentrite.widgets.menu : menuHost;

    Host h = menuHost(400, 300);
    scope (exit)
    {
        h.close();
    }
    h.tree.theme = new Theme("[textbox]\ndragScroll = 0\n", "test");
    string words = "word ".replicate(40);
    TextBox b = textBox(signal(words));
    string text = words;
    Island isl = island((Ui ui) { ui.textBox(text); });
    b.trailing = 20;
    h.setRoot(column()(sized(w: 200)(b), sized(w: 200, h: 60)(isl)));
    h.frame();
    /// Draws `n` frames.
    void frames(int n)
    {
        foreach (int i; 0 .. n)
        {
            h.frame();
        }
    }
    /// Drags `line` from its middle, shown between `left` and `right`.
    void check(ref LineEdit line, float left, float right, float y)
    {
        Point inside = Point((left + right) / 2, y);
        h.inject(PointerKind.move, inside);
        h.inject(PointerKind.down, inside);
        h.frame();
        size_t from = line.anchor;
        assert(from > 0 && line.dragging);
        h.inject(PointerKind.move, Point(right + 1, y));
        h.frame();
        size_t first = line.caret;
        frames(5);
        assert(line.caret > first && line.scrollX > 0 && line.anchor == from, "held a pixel past, it goes on");
        h.inject(PointerKind.move, inside);
        frames(2);
        size_t rest = line.caret;
        frames(5);
        assert(line.caret == rest, "back inside it stops");
        h.inject(PointerKind.move, Point(right + 60, y));
        frames(100);
        assert(line.caret == words.length && line.anchor == from, "to the end");
        h.inject(PointerKind.move, Point(left - 1, y));
        frames(300);
        assert(line.caret == 0 && line.scrollX == 0 && line.anchor == from, "and back to the start");
        h.inject(PointerKind.move, Point(right + 1, y));
        frames(5);
        h.inject(PointerKind.up, Point(right + 1, y));
        h.frame();
        rest = line.caret;
        frames(5);
        assert(line.caret == rest && line.dragging == false, "the release stops it");
    }

    float pad = h.tree.style!TextBoxStyle().padX;
    check(b.line, b.bounds.x + pad, b.bounds.right - pad - 20, b.bounds.y + 10);
    assert(h.tree.hasCall(b) == false);
    h.setFocus(isl);
    isl.enterFocus(false);
    h.frame();
    Rect r = isl.focusRect;
    check(*(cast(TextBoxBox) isl.accessFocus).line, r.x + pad, r.right - pad, r.y + 10);
}

// A touch handle held past the view scrolls to the end it moves and stays held, and the view stays with the end
// moved last until the next change.
unittest
{
    import dentrite.containers : column, sized;
    import dentrite.host : Host;
    import dentrite.overlay : Stage;
    import dentrite.signals : signal;
    import dentrite.theme : Theme;
    import dentrite.widgets.menu : menuHost;

    Host h = menuHost(400, 300);
    scope (exit)
    {
        h.close();
    }
    h.tree.theme = new Theme("[textbox]\ndragScroll = 0\n", "test");
    TextBox b = textBox(signal("word ".replicate(40)));
    h.setRoot(column()(sized(w: 200)(b)));
    h.frame();
    Stage stage = cast(Stage) h.tree.root;
    MonoTime t = MonoTime.currTime;
    int ms;
    /// Sends touch event `k` at `p`, 200 ms after the last.
    void touch(PointerKind k, Point p, ubyte clicks = 1)
    {
        ms += 200;
        h.inject(k, p, clicks, 1, 0, PointerSource.touch, t + ms.msecs);
    }
    /// Drags handle `i` to window x `x` and draws frames there.
    void hold(size_t i, float x)
    {
        Rect k = stage.popups[i].bounds;
        Point grab = Point(k.x + k.w / 2, k.y + k.h / 2);
        touch(PointerKind.down, grab);
        touch(PointerKind.move, Point(x, grab.y));
        foreach (int n; 0 .. 100)
        {
            h.frame();
        }
    }

    Point word = Point(b.bounds.x + 60, b.bounds.y + 10);
    touch(PointerKind.down, word, 2);
    touch(PointerKind.up, word, 2);
    h.frame();
    h.frame();
    assert(b.handlesShown && stage.popups.length == 2);
    size_t from = b.anchor;
    hold(1, b.bounds.right + 40);
    assert(b.caret == b.text.length && b.anchor == from && b.handleHeld && b.line.scrollX > 0, "caret end");
    assert(h.tree.hasCall(b) == false);
    touch(PointerKind.up, Point(b.bounds.right + 40, word.y));
    assert(b.handleHeld == false);

    b.anchor = b.text.length - 5;
    b.touch();
    h.frame();
    h.frame();
    assert(stage.popups.length == 2);
    size_t knob = stage.popups[0].bounds.x < stage.popups[1].bounds.x ? 0 : 1;
    hold(knob, b.bounds.x - 40);
    assert(b.anchor == 0 && b.caret == b.text.length && b.handleHeld && b.line.scrollX == 0, "anchor end");
    touch(PointerKind.up, Point(b.bounds.x - 40, word.y));
    h.frame();
    h.frame();
    assert(b.line.scrollX == 0 && stage.popups.length == 1, "the view stays at the anchor");
    h.injectKey(Key.right, Mod.shift);
    h.frame();
    assert(b.line.scrollX > 0, "a key shows the caret again");
}

// Input method text shows in place of the selection without editing, keys wait until it is committed, the
// caret reaches the platform, and moving focus drops the composition.
unittest
{
    import dentrite.containers : column;
    import dentrite.headless : HeadlessPlatform;
    import dentrite.host : Host;
    import dentrite.signals : signal;
    import dentrite.widgets.menu : menuHost;

    Host h = menuHost(400, 300);
    scope (exit)
    {
        h.close();
    }
    HeadlessPlatform p = cast(HeadlessPlatform) h.platform;
    Signal!string q = signal("fort");
    Signal!string other = signal("");
    TextBox b = textBox(q);
    TextBox c = textBox(other);
    h.setRoot(column()(b, c));
    h.frame();
    h.setFocus(b);
    b.anchor = b.caret = 1;
    h.frame();
    float before = b.caretRect.x;
    b.caret = 3;
    h.injectCompose("^");
    h.frame();
    assert(q.peek == "fort" && b.line.composing == "^" && b.line.composeTo == 1);
    assert(b.caretRect.x > before && p.inputArea == b.caretRect, "the caret follows the accent");
    h.injectKey(Key.backspace);
    assert(q.peek == "fort", "keys go to the input method");
    h.injectCompose("");
    assert(b.line.composing is null);
    h.injectCompose("ê");
    h.injectText("ê");
    assert(q.peek == "fêt" && b.caret == 3 && b.line.composing is null, "the commit replaces the selection");
    h.injectKey(Key.backspace);
    assert(q.peek == "ft", "keys work again");

    h.injectCompose("´");
    h.setFocus(c);
    assert(b.line.composing is null && p.textOn, "focus moves on and text input restarts");
    h.injectText("x");
    assert(other.peek == "x" && q.peek == "ft");

    h.injectCompose("\xffé\xe2", 1, 1);
    assert(c.line.composeFrom == 1 && c.line.composeTo == 3, "past invalid UTF-8");
}

// An island text box takes the press, typing, editing keys, the clipboard and input method text, leaves Enter to
// the pass, and blinks by timer without a pass every frame.
unittest
{
    import dentrite.containers : column, expanded;
    import dentrite.headless : HeadlessPlatform;
    import dentrite.host : Host;
    import dentrite.island : Island, island;
    import dentrite.widgets.menu : menuHost;

    Host h = menuHost(300, 200);
    scope (exit)
    {
        h.close();
    }
    HeadlessPlatform p = cast(HeadlessPlatform) h.platform;
    string name = "fort";
    string other;
    int changes;
    int entered;
    Island isl = island((Ui ui) {
        if (ui.textBox(name, "Name"))
        {
            ++changes;
        }
        if (ui.takeKey(Key.enter))
        {
            ++entered;
        }
        ui.textBox(other, maxLength: 2);
    });
    h.setRoot(column()(expanded(isl)));
    h.frame();
    h.setFocus(isl);
    isl.enterFocus(false);
    h.frame();
    Rect box = isl.focusRect;
    Point end = Point(box.x + box.w - 4, box.y + box.h / 2);
    h.inject(PointerKind.move, end);
    h.inject(PointerKind.down, end);
    h.inject(PointerKind.up, end);
    h.frame();
    /// Sends key `k` with `mods` and runs a frame.
    void key(uint k, ubyte mods = 0)
    {
        h.injectKey(k, mods);
        h.frame();
    }

    h.injectText("s");
    h.frame();
    assert(name == "forts" && changes == 1, "the press put the caret at the end");
    key(Key.home);
    key(Key.end, Mod.shift);
    key(Key.c, Mod.ctrl);
    assert(p.clip == "forts");
    key(Key.end);
    key(Key.v, Mod.ctrl);
    key(Key.backspace);
    assert(name == "fortsfort" && changes == 3);
    key(Key.enter);
    assert(entered == 1 && name == "fortsfort", "Enter is left to the pass");

    float before = isl.caretRect.x;
    h.injectCompose("^");
    h.frame();
    assert(name == "fortsfort" && isl.caretRect.x > before && p.inputArea == isl.caretRect,
        "the accent shows at the caret, which reaches the platform");
    h.injectCompose("");
    h.injectCompose("ê");
    h.injectText("ê");
    h.frame();
    assert(name == "fortsfortê" && isl.caretRect.x > before);

    assert(isl.ui.wakeAt != MonoTime.max, "the caret blink asks for a pass later");
    int passes = isl.passes;
    h.frame();
    h.frame();
    assert(isl.passes == passes, "and not every frame");
    key(Key.tab);
    h.injectText("x");
    h.frame();
    assert(other == "x" && name == "fortsfortê");
    h.injectText("yz");
    h.frame();
    assert(other == "xy", "the second box takes two code points");
}

// Keys and text in one frame reach an island text box in the order they came, more of them than a frame's
// passes included.
unittest
{
    import dentrite.containers : column, expanded;
    import dentrite.host : Host;
    import dentrite.island : Island, island;
    import dentrite.widgets.menu : menuHost;

    Host h = menuHost(300, 200);
    scope (exit)
    {
        h.close();
    }
    string name;
    Island isl = island((Ui ui) { ui.textBox(name); });
    h.setRoot(column()(expanded(isl)));
    h.frame();
    h.setFocus(isl);
    isl.enterFocus(false);
    h.frame();
    h.injectText("a");
    h.injectKey(Key.backspace, 0);
    h.injectText("b");
    h.frame();
    assert(name == "b", "Backspace took the a before the b came");

    h.injectText("xy");
    h.injectKey(Key.left, 0);
    h.injectText("1");
    h.injectKey(Key.left, 0);
    h.injectText("2");
    h.injectKey(Key.end, 0);
    h.injectText("3");
    h.injectKey(Key.home, 0);
    h.injectText("4");
    h.injectKey(Key.end, 0);
    h.injectText("5");
    h.frame();
    assert(name.length < 11, "more than a frame's passes hold");
    h.frame();
    h.frame();
    assert(name == "4bx21y35");
}

// A double click selects the word holding the character under it, even at the word's first character, and
// between words the run of other characters.
unittest
{
    LineEdit e;
    e.setText("std.algorithm : filter");
    e.press(16, 2, 0);
    assert(e.anchor == 16 && e.caret == 22, "filter");
    e.press(22, 2, 0);
    assert(e.anchor == 16 && e.caret == 22, "just after it");
    e.press(14, 2, 0);
    assert(e.anchor == 13 && e.caret == 16, "the spaces and colon");
}

// Selected text moves by dragging it, retained and in an island: a click puts the caret there instead, Ctrl copies,
// and Escape, a release outside, a drop inside the selection and a selection that did not show change nothing.
unittest
{
    import dentrite.containers : column, sized;
    import dentrite.host : Host;
    import dentrite.island : Island, island;
    import dentrite.signals : signal;
    import dentrite.widgets.menu : menuHost;

    Host h = menuHost(400, 300);
    scope (exit)
    {
        h.close();
    }
    Signal!string q = signal("one two three");
    TextBox b = textBox(q, maxLength: 16);
    TextBox other = textBox(signal(""));
    string text = "one two three";
    Island isl = island((Ui ui) { ui.textBox(text, maxLength: 16); });
    h.setRoot(column()(sized(w: 200)(b), sized(w: 200)(other), sized(w: 200, h: 60)(isl)));
    h.frame();
    /// Runs the checks on `line`, shown in a box at `r` and bound to `value`.
    void check(ref LineEdit line, Rect r, string delegate() value)
    {
        TextBoxStyle s = h.tree.style!TextBoxStyle();
        /// Window point of byte `i`, `dx` to the right.
        Point at(size_t i, float dx = 0)
        {
            ShapedRun run = h.tree.text.shape(s.font, s.size, line.text, s.features);
            return Point(r.x + s.padX + run.caretX(i) / h.tree.text.ppp + dx, r.y + r.h / 2);
        }
        /// Presses at `from` and moves to `to`, a frame after each.
        void hold(Point from, Point to)
        {
            h.inject(PointerKind.move, from);
            h.inject(PointerKind.down, from);
            h.frame();
            h.inject(PointerKind.move, to);
            h.frame();
        }
        /// Releases at `p` with `mods` held.
        void drop(Point p, ubyte mods = 0)
        {
            h.inject(PointerKind.up, p, 1, 1, mods);
            h.frame();
        }
        /// Selects bytes `a .. b` and shows it.
        void select(size_t a, size_t b)
        {
            line.anchor = a;
            line.caret = b;
            h.requestFrame();
            h.frame();
        }

        hold(at(0), at(4));
        drop(at(4));
        assert(line.anchor == 0 && line.caret == 4 && line.lit, "one and its space");
        hold(at(1), at(8));
        assert(line.grab.moving && line.dropAt == 8 && line.anchor == 0 && line.caret == 4 && value() == line.text);
        drop(at(8));
        assert(value() == "two one three" && line.anchor == 4 && line.caret == 8, "moved right, still selected");
        hold(at(5), at(0));
        drop(at(0));
        assert(value() == "one two three" && line.anchor == 0 && line.caret == 4, "moved left");

        hold(at(1), at(8));
        h.injectKey(Key.escape);
        h.frame();
        h.inject(PointerKind.move, at(9));
        drop(at(9));
        assert(value() == "one two three" && line.anchor == 0 && line.caret == 4, "Escape puts it back");
        Point below = Point(at(8).x, r.bottom + 4);
        hold(at(1), below);
        assert(line.grab.moving && line.grab.lands == false);
        drop(below);
        assert(value() == "one two three" && line.caret == 4, "outside the box");
        hold(at(0, 1), at(3));
        drop(at(3));
        assert(value() == "one two three" && line.caret == 4, "inside the selection");

        select(0, 3);
        hold(at(1), at(13));
        drop(at(13), Mod.ctrl);
        assert(value() == "one two threeone" && line.anchor == 13 && line.caret == 16, "a copy");
        hold(at(14), at(0));
        drop(at(0), Mod.ctrl);
        assert(value() == "one two threeone" && line.anchor == 13 && line.caret == 16, "no room for another");
        hold(at(14), at(14, 2));
        assert(line.grab.held && line.grab.moving == false && line.caret == 16);
        drop(at(14, 2));
        assert(line.anchor == 14 && line.caret == 14, "a click puts the caret there");
        select(13, 16);
        h.injectKey(Key.backspace);
        h.frame();

        select(0, 3);
        h.setFocus(other);
        h.frame();
        hold(at(1), at(8));
        drop(at(8));
        assert(value() == "one two three" && line.anchor == 1 && line.caret == 8, "not shown, so it selects");
        line.password = true;
        select(0, 3);
        assert(overSelection(line, r, s, h.tree.text, at(1).x) == false, "nor a password");
        line.password = false;
    }

    check(b.line, b.bounds, () => q.peek);
    h.setFocus(isl);
    isl.enterFocus(false);
    h.frame();
    check(*(cast(TextBoxBox) isl.accessFocus).line, isl.focusRect, () => text);
}

// The cursor is an arrow over selected text, and moving text held past the view scrolls to the end and drops there.
unittest
{
    import dentrite.containers : column, sized;
    import dentrite.host : Host;
    import dentrite.signals : signal;
    import dentrite.theme : Theme;
    import dentrite.widgets.menu : menuHost;

    Host h = menuHost(400, 300);
    scope (exit)
    {
        h.close();
    }
    h.tree.theme = new Theme("[textbox]\ndragScroll = 0\n", "test");
    Signal!string q = signal("first " ~ "word ".replicate(40));
    TextBox b = textBox(q);
    h.setRoot(column()(sized(w: 200)(b)));
    h.frame();
    h.setFocus(b);
    b.caret = 6;
    h.frame();
    float y = b.bounds.y + 10;
    Point on = Point(b.bounds.x + 12, y);
    h.inject(PointerKind.move, Point(b.bounds.x + 100, y));
    assert(b.cursor == CursorShape.text);
    h.inject(PointerKind.move, on);
    assert(b.cursor == CursorShape.arrow);
    h.inject(PointerKind.down, on);
    // inside the padding, so past the view but still over the box
    Point edge = Point(b.bounds.right - 2, y);
    h.inject(PointerKind.move, edge);
    foreach (int i; 0 .. 300)
    {
        h.frame();
    }
    assert(b.line.dropAt == b.text.length && b.line.scrollX > 0 && h.tree.hasCall(b) == false);
    h.inject(PointerKind.up, edge);
    h.frame();
    assert(q.peek == "word ".replicate(40) ~ "first " && b.anchor == 200 && b.caret == 206);
}

// Right to left text sits at the right, Left goes on in it, and screen readers get a line part per direction.
unittest
{
    import dentrite.containers : column;
    import dentrite.host : Host;
    import dentrite.signals : signal;
    import dentrite.widgets.menu : menuHost;
    import std.math : abs;

    Host h = menuHost();
    scope (exit)
    {
        h.close();
    }
    TextBox b = textBox(signal("אבג ab"));
    h.setRoot(column()(b));
    h.setFocus(b);
    h.frame();
    TextBoxStyle s;
    float right = b.bounds.right - s.padX;
    h.injectKey(Key.home);
    h.frame();
    assert(abs(b.caretRect.x + 1 - right) <= 1, "the start is at the right");
    h.injectKey(Key.left);
    assert(b.line.caret == 2);
    h.injectKey(Key.right);
    assert(b.line.caret == 0);
    h.injectKey(Key.left, Mod.shift);
    h.injectKey(Key.left);
    assert(b.line.caret == 2 && b.line.anchor == 2, "a selection drops to the side of the key");
    h.inject(PointerKind.down, Point(b.bounds.x + s.padX + 1, b.bounds.y + 8));
    h.inject(PointerKind.up, Point(b.bounds.x + s.padX + 1, b.bounds.y + 8));
    assert(b.line.caret == b.line.text.length, "the free room is past the end");
    AccessInfo a;
    b.describe(a);
    assert(a.lines.length == 2 && a.lines[0].rtl && a.lines[1].rtl == false && a.lines[1].joins);
    assert(a.lines[0].to == 7 && a.lines[1].to == 9 && a.lines[1].rect.right <= a.lines[0].rect.x + 1);
}
