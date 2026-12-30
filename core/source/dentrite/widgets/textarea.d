/// Multi-line text editor over a `TextDocument` or a string signal: word wrap or sideways scrolling, selection,
/// clipboard, undo, an optional line number gutter, and the colors and marks of the document.
///
/// Each line is shaped once, in the fonts its spans ask for, and cut into rows, one per line without wrapping, so
/// carets, selection and painting work on rows. Every line is highlighted before layout, since span fonts change
/// where it wraps. Only the rows in view are painted. Input method text is shaped
/// into the caret's line for display only, so positions after the caret on that line are off while composing.
module dentrite.widgets.textarea;

import core.time : MonoTime, msecs;
import dentrite.bidi : rightToLeft;
import dentrite.containers : Fling, ScrollStyle;
import dentrite.node;
import dentrite.signals : Signal, effect, signal;
public import dentrite.textdoc;
import dentrite.text;
import dentrite.utf : charLength, charLengthBack, wellFormed;
import dentrite.widgets.editmenu : EditMenu, EditTarget, UndoTarget, menuReplaced;
import dentrite.widgets.handles : HandleTarget, SelectionHandles;
import dentrite.widgets.label : lineLeft, TextAlign;
import dentrite.widgets.textgrab : TextGrab;
import std.algorithm.comparison : clamp, max, min;
import std.array : join, replace, replaceInPlace, replicate;
import std.ascii : isAlphaNum;
import std.conv : to;
import std.math : abs, isInfinity, isNaN, round;
import std.string : indexOf, startsWith, stripRight;

/// Look of a text area. The scroll bar is `ScrollStyle`.
struct TextAreaStyle
{
    enum section = "textarea"; /// section name in theme files

    /// Variants theme files can style as `[section.variant]`.
    enum Variants
    {
        code, /// fixed pitch, for source and logs
    }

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
    Color gutter = Color(0x22, 0x22, 0x26, 0xff);      /// line number background
    Color gutterText = Color(0x6c, 0x6c, 0x74, 0xff);  /// line number color
    Color gutterCurrent = Color(0xbb, 0xbb, 0xbb, 0xff); /// color of the caret line number
    Color keyword = Color(0x56, 0x9c, 0xd6, 0xff);   /// keyword spans
    Color type = Color(0x4e, 0xc9, 0xb0, 0xff);      /// type name spans
    Color call = Color(0xdc, 0xdc, 0xaa, 0xff);      /// function name spans
    Color str = Color(0xce, 0x91, 0x78, 0xff);       /// string spans
    Color number = Color(0xb5, 0xce, 0xa8, 0xff);    /// number spans
    Color comment = Color(0x6a, 0x99, 0x55, 0xff);   /// comment spans
    Color operator = Color(0xd4, 0xd4, 0xd4, 0xff);  /// operator spans
    Color constant = Color(0x4f, 0xc1, 0xff, 0xff);  /// constant spans
    Color directive = Color(0xc5, 0x86, 0xc0, 0xff); /// directive spans
    Color attribute = Color(0x9c, 0xdc, 0xfe, 0xff); /// attribute spans
    Color error = Color(0xf1, 0x4c, 0x4c, 0xff);     /// error underline
    Color warning = Color(0xcc, 0xa7, 0x00, 0xff);   /// warning underline
    Color info = Color(0x37, 0x94, 0xff, 0xff);      /// info underline
    Color hint = Color(0xa0, 0xa0, 0xa0, 0xff);      /// hint underline
    float radius = 4;     /// corner radius
    float padX = 6;       /// horizontal padding
    float padY = 4;       /// vertical padding
    float minWidth = 240; /// width when the parent leaves the width open
    float minLines = 3;   /// height in lines without a bounded parent and with little text
    float dragScroll = 50; /// milliseconds per step while a drag is held past the view
    float dragStart = 4;  /// pointer travel that turns a press on the selection into moving its text
    float gutterPad = 8;  /// space either side of the line numbers
    FontKind font = FontKind.ui; /// text font
    float size = 13;      /// text size
    Features features;    /// OpenType features of the text, line numbers are tabular

    /// Look of `variant` without a theme.
    static void applyVariant(ref TextAreaStyle s, string variant)
    {
        if (variant == "code")
        {
            s.font = FontKind.mono;
            s.size = 12;
        }
    }
}

/// Look of the spans and whole lines that name it in `TextSpan.style`. An app adds names with
/// `Variants!(SpanStyle, "tag")` and a `[span.tag]` section in its theme. Spans add to the style of their line: code
/// in a strong heading is strong, and `scale` multiplies.
/// NOTE: `strong` needs a font set with `Host.setFaces`, except on `ui` text. `italic` without one is slanted.
struct SpanStyle
{
    enum section = "span"; /// section name in theme files

    /// Variants theme files can style as `[section.variant]`.
    enum Variants
    {
        code,           /// code inside prose
        marked,         /// highlighter pen
        strong,         /// bold
        emphasis,       /// italic
        strongEmphasis, /// bold italic
        struck,         /// crossed out
        link,           /// link text
        heading1,       /// largest heading, for whole lines
        heading2,       /// second heading
        heading3,       /// smallest heading
        codeBlock,      /// lines of a code block, for whole lines
    }

    Color fill;       /// background, none when transparent
    Color text;       /// text color, the one of the token when transparent
    float radius = 3; /// corner radius of the background
    float scale = 1;  /// size, times that of the text around
    bool mono;        /// in the `mono` font
    bool strong;      /// in the strong face of the font
    bool italic;      /// in the italic face of the font
    bool underline;   /// line under the text
    bool strike;      /// line through the text
    float above = 0;  /// space over a block of whole lines, outside the background, none at the top of the text
    float below = 0;  /// space under it, the larger one counts between two blocks

    /// Look of `variant` without a theme.
    static void applyVariant(ref SpanStyle s, string variant)
    {
        switch (variant)
        {
        case "code":
            s.fill = Color(0xff, 0xff, 0xff, 0x1a);
            s.mono = true;
            break;
        case "codeBlock":
            s.fill = Color(0xff, 0xff, 0xff, 0x0d);
            s.mono = true;
            s.above = 4;
            s.below = 4;
            break;
        case "strong":
            s.strong = true;
            break;
        case "emphasis":
            s.italic = true;
            break;
        case "strongEmphasis":
            s.strong = true;
            s.italic = true;
            break;
        case "struck":
            s.strike = true;
            break;
        case "link":
            s.text = Color(0x4c, 0x8d, 0xf6, 0xff);
            s.underline = true;
            break;
        case "heading1":
            s.strong = true;
            s.scale = 1.6;
            s.above = 12;
            s.below = 4;
            break;
        case "heading2":
            s.strong = true;
            s.scale = 1.35;
            s.above = 10;
            s.below = 3;
            break;
        case "heading3":
            s.strong = true;
            s.scale = 1.15;
            s.above = 8;
            s.below = 2;
            break;
        case "marked":
            s.fill = Color(0xf5, 0xc5, 0x18, 0x55);
            break;
        default:
            break;
        }
    }
}

/// Color of `t` in `s`, the text color for plain.
private Color tokenColor(Token t, const ref TextAreaStyle s)
{
    final switch (t)
    {
        static foreach (string name; __traits(allMembers, Token))
        {
        case __traits(getMember, Token, name):
            static if (name == "plain")
            {
                return s.text;
            }
            else
            {
                return __traits(getMember, s, name);
            }
        }
    }
}

/// Underline color of `v` in `s`.
private Color severityColor(Severity v, const ref TextAreaStyle s)
{
    final switch (v)
    {
        static foreach (string name; __traits(allMembers, Severity))
        {
        case __traits(getMember, Severity, name):
            return __traits(getMember, s, name);
        }
    }
}

/// Word for `v` in `w`.
private string severityWord(Severity v, const ref MarkWords w)
{
    final switch (v)
    {
        static foreach (string name; __traits(allMembers, Severity))
        {
        case __traits(getMember, Severity, name):
            return __traits(getMember, w, name);
        }
    }
}

/// `ms` ordered by severity, errors first, else as they were.
private const(TextMark)[] worstFirst(const(TextMark)[] ms)
{
    const(TextMark)[] o;
    static foreach_reverse (string name; __traits(allMembers, Severity))
    {
        foreach (ref const TextMark m; ms)
        {
            if (m.severity == __traits(getMember, Severity, name))
            {
                o ~= m;
            }
        }
    }
    return o;
}

/// Span of byte `b` in tidy spans `sp`, a plain one outside them.
private const(TextSpan) spanAt(const(TextSpan)[] sp, size_t b)
{
    size_t lo;
    size_t hi = sp.length;
    while (lo < hi)
    {
        size_t mid = (lo + hi) / 2;
        if (sp[mid].from <= b)
        {
            lo = mid + 1;
        }
        else
        {
            hi = mid;
        }
    }
    return lo > 0 && b < sp[lo - 1].to ? sp[lo - 1] : TextSpan.init;
}

/// Shaped line, its rows and what they were made from.
private struct LineShape
{
    ShapedRun run;           /// glyphs, null until shaped
    const(TextSpan)[] spans; /// spans `parts` came from
    string style;            /// line style `font` and `size` came from
    FontSpan[] parts;        /// bytes as shown in a font or size of their own
    FontKind font;           /// slot of the rest
    float size = 0;          /// size of the rest
    float above = 0;         /// space the line style wants over its block
    float below = 0;         /// space it wants under it
    Row[] cut;               /// rows of `run`, their `line`, `y` and `gap` unset, null until cut
    float cutWidth = 0;      /// wrap width `cut` was made for, physical

    /// Size of the text at byte `b` as shown.
    float sizeAt(size_t b) const
    {
        foreach (ref const FontSpan p; parts)
        {
            if (b >= p.from && b < p.to)
            {
                return p.size;
            }
        }
        return size;
    }
}

/// How a stretch of glyphs draws.
private struct Ink
{
    Color color;    /// text color, also of the lines
    bool underline; /// line under it
    bool strike;    /// line through it
    float size = 0; /// text size with a line, for its place and width
}

/// Position no caret reaches.
private enum TextPos noPos = TextPos(size_t.max, 0);

/// Row of the view: glyphs of one line that fit the width.
private struct Row
{
    size_t line;  /// line index
    Line part;    /// its glyphs in the line's run
    size_t start; /// first caret byte offset on this row
    size_t end;   /// last caret byte offset on this row
    float y = 0;  /// top, logical, from the top of the text
    float h = 0;  /// height, logical
    float asc = 0; /// top to baseline, logical
    float gap = 0; /// space over the top, logical, left out of `h`

    /// Bottom, logical, from the top of the text.
    float bottom() const
    {
        return y + h;
    }
}

/// What the lines for screen readers were made from, see `TextArea.accessLines`.
private struct LinesKey
{
    Rect text;       /// text rect in window coordinates
    float scrollX;   /// sideways scroll, rounded
    float scrollY;   /// vertical scroll, rounded
    size_t placed;   /// `TextArea.rowsPlaced` they belong to
}

/// What screen readers hear of the marks at the caret, see `TextArea.markWords`. Replace it for other languages.
struct MarkWords
{
    string hint = "Hint";       /// before the message of a hint
    string info = "Info";       /// before the message of an info
    string warning = "Warning"; /// before the message of a warning
    string error = "Error";     /// before the message of an error
    string place = "%1 of %2"; /// number of the mark and how many there are, last
}

/// True if `e` is a key that types text, so shortcuts without Ctrl, Alt or Super do not fire while typing.
private bool typesText(ref const KeyEvent e)
{
    return e.key >= Key.space && e.key < 0x40000000 && (e.mods & (Mod.ctrl | Mod.alt | Mod.gui)) == 0;
}

/// Retained multi-line editor. Build it with `textArea`.
final class TextArea : Node, Composer, DragScroller, HandleTarget, WindowKeys, EditTarget, UndoTarget
{
    string placeholder;   /// placeholder text shown while empty
    string variant;       /// TextAreaStyle variant
    bool wrap;            /// break long lines to fit, else scroll sideways
    bool readOnly;        /// selectable and copyable, not editable
    int tabSpaces;        /// indent width, above 0 turns on Tab and the other code keys, at 0 Tab moves focus
    int tabWidth;         /// columns between tab stops, 0 for `tabSpaces`, or `tabColumns` without
    bool hardTabs;        /// indent with tabs where they fit, else with spaces
    bool lineNumbers;     /// gutter with line numbers
    bool enabled = true;  /// takes focus and input
    MarkWords markWords;  /// what screen readers hear of the marks at the caret

    private TextDocument doc;       /// edited text, maybe shared
    private TextPos caretAt;        /// caret position
    private TextPos anchorAt;       /// other end of the selection, equal to `caretAt` for none
    private Signal!TextSelection sel; /// `anchorAt` and `caretAt` for effects
    private LineShape[] shapes;     /// every line, shaped
    private Row[] rows;             /// rows of every line
    private size_t[] firstRow;      /// first row of each line
    private float widest = 0;       /// widest line, logical
    private float rowsWidth = -1;   /// wrap width the rows were made for, physical
    private bool rowsStale = true;  /// text changed since the rows were made
    private uint styleSeen;         /// tree style version the shapes belong to
    private float pppSeen = 0;      /// scale the shapes belong to
    private size_t tabSeen;         /// tab stop distance the shapes belong to
    private float scrollX = 0;      /// sideways scroll
    private float scrollY = 0;      /// vertical scroll
    private float goalX;            /// x that up and down aim for, NaN after other moves
    private TextPos upAt = noPos;   /// caret at a mid-word wrap that shows on the row it ends
    private bool reveal;            /// scroll the caret into view at the next paint
    private bool revealAnchor;      /// `reveal` shows the anchor instead, as its handle moves
    private bool tipDue;            /// show the messages at the caret after the next paint, which scrolls to it
    private MonoTime blinkStart;    /// caret shown from here
    private bool dragging;          /// selecting with the pointer
    private bool selectionLit;      /// the selection showed at the last paint, so a press can pick it up
    private TextGrab grab;          /// press on the selection, maybe moving its text
    private TextPos dropAt;         /// where the moving text would go
    private bool handleHeld;        /// selecting with a touch handle
    private bool caretHeld;         /// the held drag moves the caret end, else the anchor end
    private Point dragAt;           /// where the held drag aims, window coordinates
    private bool thumbHeld;         /// dragging the scroll thumb
    private float grabY = 0;        /// pointer y minus thumb top at grab
    private bool sideThumbHeld;     /// dragging the sideways scroll thumb
    private float grabX = 0;        /// pointer x minus sideways thumb left at grab
    private Fling fling;            /// content drag and fling
    private string composing;       /// input method text shown at the caret, not in the lines yet
    private size_t composeFrom;     /// start of the part being converted, bytes into `composing`
    private size_t composeTo;       /// end of that part, and the caret
    private size_t rowsPlaced;      /// times the rows were placed
    private AccessLine[] lineCache; /// rows as lines for screen readers, see `accessLines`
    private LinesKey linesKey;      /// what `lineCache` was made from
    private SelectionHandles handles; /// touch selection handles, made on first use
    private EditMenu editMenu;      /// default context menu, made on first use
    private bool handlesBack;       /// show the handles again once the menu closes

    /// Creates an editor over `doc`, which it follows while in a tree.
    this(TextDocument doc, string placeholder, string variant)
    {
        this.doc = doc;
        this.placeholder = placeholder;
        this.variant = variant;
        interactive = true;
        focusable = true;
        textInput = true;
        textKind = TextKind.multiline;
        longPress = true;
        hasContextMenu = true;
        cursor = CursorShape.text;
        shapes = new LineShape[doc.lineCount];
        sel = signal(TextSelection.init);
    }

    /// Edited text.
    TextDocument document()
    {
        return doc;
    }

    /// Caret position.
    TextPos caret()
    {
        return caretAt;
    }

    /// Other end of the selection, equal to `caret` for none.
    TextPos anchor()
    {
        return anchorAt;
    }

    /// Anchor and caret, tracked by the running effect: `effect(() { ln.set(area.selection.caret.line + 1); })`.
    /// Move them with `select`.
    TextSelection selection()
    {
        return sel.get;
    }

    /// Puts the selection end at `a` and the caret at `c`, and tells effects.
    private void place(TextPos a, TextPos c)
    {
        anchorAt = a;
        caretAt = c;
        sel.set(TextSelection(a, c));
    }

    /// Lines of the document.
    private const(string)[] lines()
    {
        return doc.lines;
    }

    /// Follows the document, which may have changed while away.
    override void onAttach()
    {
        doc.subscribe(&edited);
        doc.watchStyle(&restyled);
        tree.addWindowKeys(this);
        place(clampPos(anchor), clampPos(caret));
        linesChanged();
    }

    /// Stops following the document and drops the menu and handles.
    override void onDetach()
    {
        doc.unsubscribe(&edited);
        doc.unwatchStyle(&restyled);
        tree.removeWindowKeys(this);
        tipDue = false;
        endSelecting();
        if (editMenu !is null)
        {
            editMenu.drop();
        }
        hideHandles();
    }

    /// Paints again, and lays out again when `spans` changed, as they set fonts.
    private void restyled(bool spans)
    {
        if (spans)
        {
            rowsStale = true;
            markNeedsLayout();
        }
        markNeedsPaint();
    }

    /// Moves the selection and drops the shaped lines an edit of the document touched.
    private void edited(ref const TextEdit e)
    {
        size_t n = e.end.line - e.removed.start.line + 1;
        replaceInPlace(shapes, e.removed.start.line, e.removed.end.line + 1, new LineShape[n]);
        place(e.map(anchor), e.map(caret));
        dropAt = e.map(dropAt);
        rowsStale = true;
        markNeedsLayout();
        markNeedsPaint();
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

    /// Switches the style variant and shapes the text again.
    void setVariant(string v)
    {
        if (v == variant)
        {
            return;
        }
        variant = v;
        linesChanged();
    }

    /// Breaks long lines at spaces when `on`, else scrolls sideways.
    void setWrap(bool on)
    {
        if (on == wrap)
        {
            return;
        }
        wrap = on;
        scrollX = 0;
        markNeedsLayout();
    }

    /// Shows or hides the line number gutter.
    void setLineNumbers(bool on)
    {
        if (on == lineNumbers)
        {
            return;
        }
        lineNumbers = on;
        markNeedsLayout();
    }

    /// Shows tabs up to stops `columns` apart, 0 for the default, see `tabWidth`.
    void setTabWidth(int columns)
    {
        if (columns == tabWidth)
        {
            return;
        }
        tabWidth = columns;
        markNeedsLayout();
    }

    /// Stops or allows editing. Selection and copying work either way.
    void setReadOnly(bool on)
    {
        if (on == readOnly)
        {
            return;
        }
        readOnly = on;
        markNeedsPaint();
    }

    /// Selected text, empty without a selection.
    string selectedText()
    {
        return textBetween(min(caret, anchor), max(caret, anchor));
    }

    /// True if there is a selection that may be cut.
    bool canCut()
    {
        return canPaste && canCopy;
    }

    /// True if there is a selection.
    bool canCopy()
    {
        return caret != anchor;
    }

    /// True if the text can be edited. Says nothing about the clipboard.
    bool canPaste()
    {
        return enabled && readOnly == false;
    }

    /// Moves the selected text to the clipboard, or copies it when read only.
    void cut()
    {
        if (canCopy && tree !is null && tree.services !is null)
        {
            copy();
            replaceSelection("", EditKind.other);
            hideHandles();
        }
    }

    /// Copies the selected text to the clipboard.
    void copy()
    {
        if (canCopy && tree !is null && tree.services !is null)
        {
            tree.services.setClipboard(selectedText());
        }
    }

    /// Replaces the selection with the clipboard text, if it has any.
    void paste()
    {
        string s = canPaste && tree !is null && tree.services !is null ? tree.services.clipboard : null;
        if (s.length > 0)
        {
            replaceSelection(clean(s), EditKind.other);
            hideHandles();
        }
    }

    /// Selects the whole text without scrolling.
    void selectAll()
    {
        place(TextPos(0, 0), doc.end);
        touch();
    }

    /// Selects from `from` to `to`, with the caret at `to`, and scrolls it into view.
    void select(TextPos from, TextPos to)
    {
        place(clampPos(from), clampPos(to));
        upAt = noPos;
        goalX = float.nan;
        reveal = true;
        touch();
    }

    /// Moves the caret to the start of the next mark, or the one before when `backward`, going around at the ends,
    /// and shows its message there. False without marks. F8 and Shift+F8 do this unless a shortcut of the app takes
    /// them.
    bool nextMark(bool backward = false)
    {
        const(TextMark)[] ms = doc.marks;
        if (enabled == false || ms.length == 0)
        {
            return false;
        }
        TextPos to = backward ? ms[$ - 1].range.start : ms[0].range.start;
        foreach (ref const TextMark m; ms)
        {
            if (backward && m.range.start < caret)
            {
                to = m.range.start;
            }
            else if (backward == false && m.range.start > caret)
            {
                to = m.range.start;
                break;
            }
        }
        move(to, false);
        hideHandles();
        tipDue = true;
        touch();
        return true;
    }

    /// F8 and Shift+F8 while focused.
    bool windowKey(ref const KeyEvent e)
    {
        if (focused == false || e.key != Key.f8 || (e.mods | Mod.shift) != Mod.shift)
        {
            return false;
        }
        return nextMark((e.mods & Mod.shift) != 0);
    }

    /// True if there is something to undo.
    bool canUndo()
    {
        return doc.canUndo;
    }

    /// True if there is something to redo.
    bool canRedo()
    {
        return doc.canRedo;
    }

    /// Goes back one step of the document, with the selection from before it.
    void undo()
    {
        TextPos a;
        TextPos c;
        if (readOnly == false && doc.undoStep(a, c))
        {
            select(a, c);
        }
    }

    /// Redoes the last undone step of the document.
    void redo()
    {
        TextPos a;
        TextPos c;
        if (readOnly == false && doc.redoStep(a, c))
        {
            select(a, c);
        }
    }

    /// `p` moved inside the text.
    private TextPos clampPos(TextPos p)
    {
        return doc.clamp(p);
    }

    /// Text from `a` to `b`, lines joined with `\n`.
    private string textBetween(TextPos a, TextPos b)
    {
        return doc.slice(TextRange(a, b));
    }

    /// Multi-line field with its text and hint, described by the marks at the caret. Name it with `accessName` or a
    /// label.
    override void describe(ref AccessInfo a)
    {
        a.role = Role.multilineTextInput;
        a.value = doc.crlf ? lines.join("\n") : doc.text;
        a.caret = offsetOf(caret);
        a.anchor = offsetOf(anchor);
        a.placeholder = placeholder;
        a.readOnly = readOnly;
        a.disabled = enabled == false;
        a.description = markDescription();
        a.lines = accessLines();
        a.allow(AccessAction.setSelection);
        if (readOnly == false)
        {
            a.allow(AccessAction.setValue);
        }
    }

    /// Marks at the caret with their severity, worst first, then which mark it is, or null without any.
    private string markDescription()
    {
        size_t number;
        const(TextMark)[] ms = marksAt(caret, number);
        if (ms.length == 0)
        {
            return null;
        }
        string[] said;
        foreach (ref const TextMark m; ms)
        {
            string word = severityWord(m.severity, markWords);
            said ~= m.message.length > 0 ? word ~ ": " ~ m.message : word;
        }
        said ~= markWords.place.replace("%1", number.to!string).replace("%2", doc.marks.length.to!string);
        return said.join("\n");
    }

    /// Rows as lines for screen readers, kept until the rows, their place or the scroll change. None while
    /// composing, as that text is not in the value.
    private AccessLine[] accessLines()
    {
        if (tree is null || rowsStale || composing.length > 0 || rows.length == 0)
        {
            return null;
        }
        TextAreaStyle s = style();
        LinesKey k = LinesKey(textRect(bounds.pos, s), round(scrollX), round(scrollY), rowsPlaced);
        if (k == linesKey && lineCache !is null)
        {
            return lineCache;
        }
        float ppp = tree.text.ppp;
        AccessLine[] made;
        size_t lineStart;
        foreach (size_t r, ref const Row row; rows)
        {
            if (r > 0 && rows[r - 1].line != row.line)
            {
                lineStart += lines[rows[r - 1].line].length + 1;
            }
            float left = k.text.x - k.scrollX + leftOf(row);
            CharSpan[] parts = shapes[row.line].run.charSpans(row.part, row.start, row.end, ppp);
            foreach (size_t i, ref CharSpan p; parts)
            {
                Rect box = Rect(left + p.left, k.text.y + row.y - k.scrollY, p.edges[$ - 1], row.h);
                made ~= AccessLine(lineStart + p.from, lineStart + p.to, box, p.edges, p.rtl, i > 0);
            }
            if ((r + 1 == rows.length || rows[r + 1].line != row.line) && row.line + 1 < lines.length)
            {
                made[$ - 1].edges ~= made[$ - 1].edges[$ - 1];
                ++made[$ - 1].to;
            }
        }
        linesKey = k;
        lineCache = made;
        return made;
    }

    /// Position of byte offset `b` in the joined text, the end when past it.
    private TextPos posOf(size_t b)
    {
        foreach (size_t i, string l; lines)
        {
            if (b <= l.length)
            {
                return TextPos(i, b);
            }
            b -= l.length + 1;
        }
        return TextPos(lines.length - 1, lines[$ - 1].length);
    }

    /// Byte offset of `p` in the joined text.
    private size_t offsetOf(TextPos p)
    {
        size_t n;
        foreach (string l; lines[0 .. min(p.line, lines.length)])
        {
            n += l.length + 1;
        }
        return n + p.col;
    }

    /// Replaces the text, or moves the caret and selection.
    override bool accessAction(ref const AccessRequest r)
    {
        if (r.action == AccessAction.setSelection && enabled && r.caret != size_t.max)
        {
            select(posOf(r.anchor == size_t.max ? r.caret : r.anchor), posOf(r.caret));
            return true;
        }
        if (r.action != AccessAction.setValue || readOnly || enabled == false || r.text is null)
        {
            return false;
        }
        replaceRange(TextPos(0, 0), doc.end, r.text, EditKind.other);
        return true;
    }

    /// Marks the shaped lines and rows stale after the lines changed.
    private void linesChanged()
    {
        shapes = new LineShape[lines.length];
        rowsStale = true;
        markNeedsLayout();
        markNeedsPaint();
    }

    /// Replaces the text from `a` to `b` with `s` in the document and puts the caret after it.
    private void replaceRange(TextPos a, TextPos b, string s, EditKind kind)
    {
        if (readOnly || enabled == false)
        {
            return;
        }
        if (a == b && s.length == 0)
        {
            return;
        }
        TextPos end = doc.edit(TextRange(a, b), s, kind, anchor, caret, true);
        place(end, end);
        goalX = float.nan;
        reveal = true;
        touch();
    }

    /// Replaces the selection with `s`.
    private void replaceSelection(string s, EditKind kind)
    {
        replaceRange(min(caret, anchor), max(caret, anchor), s, kind);
    }

    /// Moves the selected text to `to`, or a copy of it when `copy`, and selects it there. Nothing for a place
    /// inside the selection.
    private void carry(TextPos to, bool copy)
    {
        TextRange r = TextRange(anchor, caret);
        if (readOnly || r.start == r.end || (to > r.start && to < r.end)
            || (copy == false && (to == r.start || to == r.end)))
        {
            return;
        }
        r = doc.carry(r, to, copy, anchor, caret);
        select(r.start, r.end);
    }

    /// Style for the variant.
    private TextAreaStyle style()
    {
        return tree.style!TextAreaStyle(variant);
    }

    /// Gutter width, 0 without line numbers.
    private float gutterWidth(const ref TextAreaStyle s)
    {
        if (lineNumbers == false)
        {
            return 0;
        }
        size_t digits = max(2, lines.length.to!string.length);
        char[] zeros = new char[digits];
        zeros[] = '0';
        return round(tree.text.measure(s.font, s.size, zeros.idup, Features.tabular) + s.gutterPad * 2);
    }

    /// Text area inside the gutter and padding, for a box at `origin`.
    private Rect textRect(Point origin, const ref TextAreaStyle s)
    {
        float g = gutterWidth(s);
        return Rect(origin.x + g + s.padX, origin.y + s.padY, max(0f, size.w - g - s.padX * 2),
            max(0f, size.h - s.padY * 2));
    }

    /// Look of span style `name`, a plain one for null.
    private SpanStyle look(string name)
    {
        return name.length == 0 ? SpanStyle.init : tree.style!SpanStyle(name);
    }

    /// Shapes line `i` in the fonts of its spans, unless they are as before.
    private void shapeLine(size_t i, const ref TextAreaStyle s)
    {
        LineShape* l = &shapes[i];
        const(TextSpan)[] sp = doc.spans(i);
        string name = doc.lineStyle(i);
        if (l.run !is null && l.spans is sp && l.style == name)
        {
            return;
        }
        l.spans = sp;
        l.style = name;
        TextSystem t = tree.text;
        SpanStyle whole = look(name);
        l.above = whole.above;
        l.below = whole.below;
        /// Slot of spans that look like `p` on this line.
        FontKind slotOf(ref const SpanStyle p)
        {
            return t.faceOf(whole.mono || p.mono ? FontKind.mono : s.font, whole.strong || p.strong,
                whole.italic || p.italic);
        }

        FontKind font = slotOf(whole);
        float size = max(1f, s.size * whole.scale);
        FontSpan[] parts;
        foreach (ref const TextSpan p; sp)
        {
            if (p.style.length == 0)
            {
                continue;
            }
            SpanStyle own = look(p.style);
            FontSpan f = FontSpan(shownPos(TextPos(i, p.from)).col, shownPos(TextPos(i, p.to - 1)).col + 1,
                slotOf(own), max(1f, size * own.scale));
            if (f.font == font && f.size == size)
            {
                continue;
            }
            if (parts.length > 0 && parts[$ - 1].to == f.from && parts[$ - 1].font == f.font
                && parts[$ - 1].size == f.size)
            {
                parts[$ - 1].to = f.to;
                continue;
            }
            parts ~= f;
        }
        if (l.run !is null && l.font == font && l.size == size && l.parts == parts)
        {
            return;
        }
        l.font = font;
        l.size = size;
        l.parts = parts;
        l.cut = null;
        string text = shownLine(i);
        l.run = parts.length == 0 && text.indexOf('\t') < 0 ? t.shape(font, size, text, s.features)
            : t.shapeMixed(font, size, text, parts, s.features, tabSeen);
    }

    /// Cuts shaped line `l` into rows up to `wrapW` physical pixels wide, unless they are as before. A row is as
    /// tall as its largest text, in the metrics of the line's font.
    private void cutLine(ref LineShape l, float wrapW)
    {
        if (l.cut !is null && l.cutWidth == wrapW)
        {
            return;
        }
        ShapedRun r = l.run;
        Line[] ls = wrap ? .wrap(r, wrapW, keepSpaces: true) : [r.whole];
        l.cut = new Row[ls.length];
        l.cutWidth = wrapW;
        foreach (size_t k, ref Row row; l.cut)
        {
            row.part = ls[k];
            row.start = k == 0 ? 0 : r.byteOf(row.part.first);
            row.end = k + 1 < ls.length ? r.byteOf(row.part.last) : r.text.length;
            float size = l.size;
            foreach (ref const FontSpan p; l.parts)
            {
                if (p.from < row.end && p.to > row.start)
                {
                    size = max(size, p.size);
                }
            }
            row.h = tree.text.lineHeight(l.font, size);
            row.asc = tree.text.ascent(l.font, size);
        }
    }

    /// Columns between tab stops.
    private size_t tabStops()
    {
        return tabWidth > 0 ? tabWidth : tabSpaces > 0 ? tabSpaces : tabColumns;
    }

    /// Blanks from column `from` to column `to`, with tabs where they fit if `hardTabs`.
    private string blanks(size_t from, size_t to)
    {
        string s;
        size_t stop = (from / tabStops + 1) * tabStops;
        while (hardTabs && stop <= to)
        {
            s ~= '\t';
            from = stop;
            stop += tabStops;
        }
        return s ~ " ".replicate(to - from);
    }

    /// Shapes and cuts stale lines, and lists the rows for text `w` logical pixels wide.
    private void makeRows(float w)
    {
        TextSystem t = tree.text;
        TextAreaStyle s = style();
        if (styleSeen != tree.styleVersion || pppSeen != t.ppp || tabSeen != tabStops)
        {
            styleSeen = tree.styleVersion;
            pppSeen = t.ppp;
            tabSeen = tabStops;
            shapes = new LineShape[lines.length];
            rowsStale = true;
        }
        float wrapW = wrap ? max(1f, w * t.ppp) : float.infinity;
        if (rowsStale == false && wrapW == rowsWidth)
        {
            return;
        }
        rowsStale = false;
        rowsWidth = wrapW;
        firstRow.length = lines.length;
        size_t count;
        float wide = 0;
        foreach (size_t i, ref LineShape l; shapes)
        {
            shapeLine(i, s);
            cutLine(l, wrapW);
            firstRow[i] = count;
            count += l.cut.length;
            wide = max(wide, l.run.width);
        }
        rows.length = count;
        rows.assumeSafeAppend();
        foreach (size_t i, ref LineShape l; shapes)
        {
            Row[] own = rows[firstRow[i] .. firstRow[i] + l.cut.length];
            own[] = l.cut[];
            foreach (ref Row row; own)
            {
                row.line = i;
            }
            if (i > 0 && l.style != shapes[i - 1].style)
            {
                own[0].gap = round(max(0f, shapes[i - 1].below, l.above) * t.ppp) / t.ppp;
            }
        }
        widest = wide / t.ppp;
        placeRows();
    }

    /// Makes the rows an edit left stale, for input that comes before the next layout.
    private void freshRows()
    {
        if (rowsStale)
        {
            makeRows(textWidth);
        }
    }

    /// Stacks the rows by their heights and gaps.
    private void placeRows()
    {
        double y = 0; // float sums drift over thousands of rows
        foreach (ref Row row; rows)
        {
            y += row.gap;
            row.y = y;
            y += row.h;
        }
        ++rowsPlaced;
    }

    /// Height of all rows, logical.
    private float rowsHeight()
    {
        return rows.length > 0 ? rows[$ - 1].bottom : 0;
    }

    /// Row at logical `y` from the top of the text, the one above in a gap, the first or last one outside the text.
    private size_t rowAt(float y)
    {
        size_t lo;
        size_t hi = rows.length;
        while (lo < hi)
        {
            size_t mid = (lo + hi) / 2;
            if (rows[mid].y <= y)
            {
                lo = mid + 1;
            }
            else
            {
                hi = mid;
            }
        }
        return lo > 0 ? lo - 1 : 0;
    }

    /// Line `i` as shown, with the input method text at the caret.
    private string shownLine(size_t i)
    {
        if (composing.length == 0 || i != caret.line)
        {
            return lines[i];
        }
        return lines[i][0 .. caret.col] ~ composing ~ lines[i][caret.col .. $];
    }

    /// Caret as shown, inside the input method text while composing.
    private TextPos shownCaret()
    {
        return TextPos(caret.line, caret.col + composeTo);
    }

    /// Bounded width or the minimum. Bounded height, or tall enough for the rows and at least the minimum lines.
    protected override Size performLayout(Constraints c)
    {
        TextAreaStyle s = style();
        float w = isInfinity(c.maxW) ? max(c.minW, s.minWidth) : c.maxW;
        size.w = w;
        makeRows(max(0f, w - gutterWidth(s) - s.padX * 2));
        float h = isInfinity(c.maxH) ? max(rowsHeight, s.minLines * lineHeight) + s.padY * 2 : c.maxH;
        return c.constrain(Size(w, h));
    }

    /// Row holding `p`. A position at a space wrap belongs to the row it ends. One at a mid-word wrap belongs to
    /// the row it starts, unless it is `upAt`, as after End or a click past the end of the row.
    private size_t rowOf(TextPos p)
    {
        freshRows();
        size_t r = firstRow[p.line];
        while (r + 1 < rows.length && rows[r + 1].line == p.line
            && (p.col > rows[r].end || (p.col == rows[r + 1].start && p != upAt)))
        {
            ++r;
        }
        return r;
    }

    /// Left end of `row`, logical, from the left of the text. Right to left rows sit at the right.
    private float leftOf(ref const Row row)
    {
        if (row.part.rtl == false)
        {
            return 0;
        }
        // a pixel less, for the caret at the start
        float room = wrap ? textWidth - 1 : max(widest, textWidth - 1);
        return max(0f, room - row.part.width / tree.text.ppp);
    }

    /// Logical x of `p` on row `r`, from the left of the text.
    private float xOf(TextPos p, size_t r)
    {
        return leftOf(rows[r]) + shapes[p.line].run.caretX(rows[r].part, p.col) / tree.text.ppp;
    }

    /// Left and right ends of what bytes `from .. to` of its line cover on row `r`, logical, from the left of the text.
    private float[2][] extentsOn(size_t r, size_t from, size_t to)
    {
        float left = leftOf(rows[r]);
        float[2][] all = shapes[rows[r].line].run.extents(rows[r].part, from, to);
        foreach (ref float[2] x; all)
        {
            x[0] = left + x[0] / tree.text.ppp;
            x[1] = left + x[1] / tree.text.ppp;
        }
        return all;
    }

    /// Position on row `r` nearest to logical x `x` from the left of the text. `past` is set when `x` is past the
    /// last glyph.
    private TextPos posAt(size_t r, float x, out bool past)
    {
        Row row = rows[r];
        size_t at = shapes[row.line].run.indexAt(row.part, (x - leftOf(row)) * tree.text.ppp, past);
        return TextPos(row.line, past ? row.end : clamp(at, row.start, row.end));
    }

    /// Height of a plain row for the style.
    private float lineHeight()
    {
        TextAreaStyle s = style();
        return tree.text.lineHeight(s.font, s.size);
    }

    /// Position under window point `p`, `past` the end of its row or not.
    private TextPos posUnder(Point p, out bool past)
    {
        freshRows();
        TextAreaStyle s = style();
        Rect tr = textRect(bounds.pos, s);
        return posAt(rowAt(p.y - tr.y + round(scrollY)), p.x - tr.x + round(scrollX), past);
    }

    /// Largest vertical scroll for a text area `viewH` tall. With a sideways bar the last row can scroll above
    /// it.
    private float maxScrollY(float viewH)
    {
        float content = rowsHeight;
        if (content > viewH && scrollsSideways)
        {
            content += tree.style!ScrollStyle().width + 2;
        }
        return max(0f, content - viewH);
    }

    /// Width of the text inside the gutter and padding.
    private float textWidth()
    {
        TextAreaStyle s = style();
        return max(0f, size.w - gutterWidth(s) - s.padX * 2);
    }

    /// Largest sideways scroll, 0 when wrapping or when every line fits.
    private float maxScrollX()
    {
        return wrap ? 0 : max(0f, widest - textWidth + 1);
    }

    /// True if some line is wider than the text.
    private bool scrollsSideways()
    {
        return maxScrollX > 0;
    }

    /// Length of the vertical thumb's track, shorter when the sideways bar shows.
    private float track(const ref ScrollStyle ss)
    {
        return size.h - 4 - (scrollsSideways ? ss.width + 2 : 0);
    }

    /// Scroll thumb in window coordinates for a box at `origin`, empty when everything fits.
    private Rect thumb(Point origin, const ref ScrollStyle ss, const ref TextAreaStyle s)
    {
        float viewH = size.h - s.padY * 2;
        float contentH = rowsHeight;
        if (contentH <= viewH || viewH <= 0)
        {
            return Rect.init;
        }
        float tl = track(ss);
        float h = max(ss.minThumb, tl * viewH / contentH);
        float y = (tl - h) * scrollY / maxScrollY(viewH);
        return Rect(origin.x + size.w - ss.width - 2, origin.y + 2 + y, ss.width, h);
    }

    /// Left end and length of the sideways thumb's track for a box at `origin`, right of the gutter and short of
    /// the vertical bar.
    private float[2] sideTrack(Point origin, const ref ScrollStyle ss, const ref TextAreaStyle s)
    {
        bool vertical = rowsHeight > size.h - s.padY * 2;
        float x0 = origin.x + gutterWidth(s) + 2;
        return [x0, max(0f, origin.x + size.w - 2 - (vertical ? ss.width + 2 : 0) - x0)];
    }

    /// Sideways scroll thumb in window coordinates for a box at `origin`, empty when every line fits.
    private Rect sideThumb(Point origin, const ref ScrollStyle ss, const ref TextAreaStyle s)
    {
        float most = maxScrollX;
        if (most <= 0)
        {
            return Rect.init;
        }
        float[2] t = sideTrack(origin, ss, s);
        float w = min(t[1], max(ss.minThumb, t[1] * textWidth / (widest + 1)));
        return Rect(t[0] + (t[1] - w) * scrollX / most, origin.y + size.h - ss.width - 2, w, ss.width);
    }

    /// Scrolls so the top of the thumb is at window y `top`, as near as the track allows.
    private void thumbTo(float top, const ref ScrollStyle ss, const ref TextAreaStyle s)
    {
        Rect b = bounds;
        float room = track(ss) - thumb(b.pos, ss, s).h;
        float most = maxScrollY(size.h - s.padY * 2);
        scrollY = room > 0 ? clamp((top - b.y - 2) / room * most, 0, most) : 0;
        markNeedsPaint();
    }

    /// Scrolls so the left end of the sideways thumb is at window x `left`, as near as the track allows.
    private void sideThumbTo(float left, const ref ScrollStyle ss, const ref TextAreaStyle s)
    {
        Point o = bounds.pos;
        float[2] st = sideTrack(o, ss, s);
        float room = st[1] - sideThumb(o, ss, s).w;
        scrollX = room > 0 ? clamp((left - st[0]) / room * maxScrollX, 0, maxScrollX) : 0;
        markNeedsPaint();
    }

    /// Box, gutter, selection, rows in view, caret and scroll thumb.
    override void paint(ref PaintContext ctx, Point origin)
    {
        TextAreaStyle s = ctx.style!TextAreaStyle(variant);
        TextSystem t = ctx.text;
        Rect r = Rect(origin.x, origin.y, size.w, size.h);
        bool active = focused || menuOpen;
        ctx.list.rect(r, enabled == false ? s.fillDisabled : active ? s.fillFocus : s.fill, s.radius,
            active ? s.borderFocus : s.border, 1);
        float g = gutterWidth(s);
        if (g > 0)
        {
            ctx.list.rect(Rect(r.x + 1, r.y + 1, g - 1, r.h - 2), s.gutter);
        }
        Rect tr = textRect(origin, s);
        if (reveal && rows.length > 0)
        {
            reveal = false;
            TextPos sc = grab.moving ? dropAt : revealAnchor ? anchor : shownCaret();
            revealAnchor = false;
            size_t cr = rowOf(sc);
            float bar = scrollsSideways ? ctx.style!ScrollStyle().width + 2 : 0;
            // a row taller than the view shows its top
            scrollY = clamp(scrollY, min(rows[cr].y, rows[cr].bottom - (tr.h - bar)), rows[cr].y);
            if (wrap == false)
            {
                float cx = xOf(sc, cr);
                if (cx < scrollX)
                {
                    scrollX = dragging || handleHeld || grab.moving ? cx : max(0f, cx - tr.w / 4);
                }
                else if (cx > scrollX + tr.w - 1)
                {
                    scrollX = cx - tr.w + 1;
                }
            }
        }
        scrollY = clamp(scrollY, 0, maxScrollY(tr.h));
        scrollX = clamp(scrollX, 0, maxScrollX);
        float sy = round(scrollY);
        float x0 = tr.x - round(scrollX);
        size_t firstVis = rowAt(sy);
        size_t lastVis = min(rows.length, rowAt(sy + tr.h) + 2);
        TextPos a = min(caret, anchor);
        TextPos b = max(caret, anchor);
        selectionLit = active && a != b;
        TextPos sc = shownCaret();
        size_t caretRow = rows.length > 0 ? rowOf(sc) : 0;
        TextPos ca = TextPos(caret.line, caret.col + composeFrom);
        TextPos end = TextPos(caret.line, caret.col + composing.length);
        Rect clip = Rect(tr.x, r.y + 1, tr.w, r.h - 2);
        const(TextMark)[] shown = firstVis < lastVis ? marksOn(rows[firstVis].line, rows[lastVis - 1].line) : null;
        if (enabled)
        {
            ctx.clipped(Rect(r.x + g, r.y + 1, max(0f, r.w - g - 1), r.h - 2), {
                paintLineFills(ctx, firstVis, lastVis, Rect(tr.x, tr.y - sy, tr.w, tr.h), s);
            });
        }
        ctx.clipped(clip, {
            if (lines.length == 1 && lines[0].length == 0 && placeholder.length > 0)
            {
                ShapedRun hint = t.shape(s.font, s.size, placeholder, s.features);
                ctx.list.text(hint, Point(tr.x + lineLeft(hint.whole, TextAlign.start, tr.w, t.ppp),
                    tr.y + t.ascent(s.font, s.size)), s.placeholder);
            }
            foreach (size_t k; firstVis .. lastVis)
            {
                Row row = rows[k];
                float y = tr.y + row.y - sy;
                if (enabled)
                {
                    paintFills(ctx, k, Point(x0, y));
                }
                if (selectionLit)
                {
                    paintSelection(ctx, k, a, b, Point(x0, y), s);
                }
                paintText(ctx, k, Point(x0, y + row.asc), s);
                paintMarks(ctx, k, shown, Point(x0, y), s);
                if (composing.length > 0 && row.line == caret.line)
                {
                    underline(ctx, k, caret, end, x0, y + row.h - 1, 1, s.text);
                    underline(ctx, k, ca, sc, x0, y + row.h - 2, 2, s.text);
                }
            }
            if (grab.moving)
            {
                if (grab.lands)
                {
                    size_t k = rowOf(dropAt);
                    ctx.list.rect(Rect(x0 + round(xOf(dropAt, k)), tr.y + rows[k].y - sy, 1, rows[k].h), s.caret);
                }
            }
            else if (focused && tree.services !is null && rows.length > 0)
            {
                MonoTime now = tree.services.now;
                long ms = (now - blinkStart).total!"msecs";
                if (ms % 1000 < 530)
                {
                    Row row = rows[caretRow];
                    ctx.list.rect(Rect(x0 + round(xOf(sc, caretRow)), tr.y + row.y - sy, 1, row.h), s.caret);
                }
                markNeedsPaintAt(now + msecs(530 - ms % 530));
            }
        });
        if (g > 0)
        {
            ctx.clipped(Rect(r.x, r.y + 1, g, r.h - 2), {
                foreach (size_t k; firstVis .. lastVis)
                {
                    Row row = rows[k];
                    if (firstRow[row.line] != k)
                    {
                        continue;
                    }
                    ShapedRun n = t.shape(s.font, s.size, (row.line + 1).to!string, Features.tabular);
                    float y = tr.y + row.y - sy + row.asc;
                    ctx.list.text(n, Point(r.x + g - s.gutterPad - n.width / t.ppp, y),
                        row.line == caret.line && active ? s.gutterCurrent : s.gutterText);
                }
            });
        }
        ScrollStyle ss = ctx.style!ScrollStyle();
        Rect th = thumb(origin, ss, s);
        if (th.empty == false)
        {
            ctx.list.rect(th, thumbHeld || hovered ? ss.thumbHover : ss.thumb, ss.width / 2);
        }
        Rect sth = sideThumb(origin, ss, s);
        if (sth.empty == false)
        {
            ctx.list.rect(sth, sideThumbHeld || hovered ? ss.thumbHover : ss.thumb, ss.width / 2);
        }
        if (handles !is null && handles.shown)
        {
            Rect view = textRect(bounds.pos, s);
            Rect ab = boxOf(anchor);
            Rect cb = boxOf(caret);
            handles.place(ab, focused && seen(ab, view), cb, focused && seen(cb, view));
        }
        if (tipDue && rows.length > 0 && tree.services !is null)
        {
            tipDue = false;
            TextPos at = caret;
            tree.services.showTip(this, boxOf(at), () => caret == at ? messagesAt(at) : null);
        }
    }

    /// True if caret box `r` is inside `view`, give or take a pixel.
    private static bool seen(Rect r, Rect view)
    {
        return r.x >= view.x - 1 && r.x <= view.right + 1 && r.y >= view.y - 1 && r.bottom <= view.bottom + 1;
    }

    /// Caret box of `p` in window coordinates, as last laid out and scrolled.
    private Rect boxOf(TextPos p)
    {
        TextAreaStyle s = style();
        Rect tr = textRect(bounds.pos, s);
        size_t r = rowOf(p);
        return Rect(tr.x - round(scrollX) + round(xOf(p, r)), tr.y + rows[r].y - round(scrollY), 1, rows[r].h);
    }

    /// Selects the word under `p` with handles to change it. The context menu still opens.
    override bool onLongPress(Point p)
    {
        if (enabled == false || tree is null || rows.length == 0 || composing.length > 0)
        {
            return false;
        }
        if (tree.services !is null)
        {
            tree.services.setFocus(this);
        }
        bool past;
        TextPos at = posUnder(p, past);
        size_t[2] w = wordAt(lines[at.line], at.col);
        select(TextPos(at.line, w[0]), TextPos(at.line, w[1]));
        dragging = false;
        showHandles();
        return false;
    }

    /// True while its default context menu is open, which holds the focus until it closes.
    bool menuOpen() const
    {
        return editMenu !is null && editMenu.isOpen;
    }

    /// Opens the default menu, with the caret put under a press outside the selection. A context menu around the area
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
        TextAreaStyle s = style();
        ScrollStyle ss = tree.style!ScrollStyle();
        // a long press just selected a word, not painted yet
        if (keyboard == false && handlesShown == false && rows.length > 0 && composing.length == 0
            && overBar(p, ss, s) == false && onSelection(p) == false)
        {
            bool past;
            TextPos at = posUnder(p, past);
            upAt = past ? at : noPos;
            place(at, at);
            goalX = float.nan;
            reveal = true;
            touch();
        }
        if (editMenu is null)
        {
            editMenu = new EditMenu(this, &menuClosed);
        }
        handlesBack = handlesShown;
        Rect at = Rect(p.x, p.y, 0, 0);
        if (handlesBack && keyboard == false)
        {
            // clear of the word a long press selected
            Rect word = boxOf(caret);
            at = Rect(p.x, word.y, 0, word.h);
        }
        editMenu.open(tree, at, keyboard);
        return true;
    }

    /// Shows the handles again if focus came back.
    private void menuClosed()
    {
        if (focused && handlesBack && caret != anchor)
        {
            showHandles();
        }
        markNeedsPaint();
    }

    /// Moves an end of the selection to the text under `p`, from a handle.
    void dragHandle(bool caretEnd, Point p)
    {
        if (rows.length == 0)
        {
            return;
        }
        fling.stop();
        handleHeld = true;
        caretHeld = caretEnd;
        selectTo(p);
        scheduleDragScroll();
    }

    /// Stops scrolling for a handle let go.
    void dropHandle()
    {
        endSelecting();
    }

    /// Moves the held end of the selection, or the place moving text would go, to the text under `p` and shows it.
    /// False if it was there already.
    private bool selectTo(Point p)
    {
        dragAt = p;
        bool past;
        TextPos at = posUnder(p, past);
        bool moved = at != (grab.moving ? dropAt : caretHeld ? caret : anchor);
        if (grab.moving)
        {
            dropAt = at;
            upAt = past ? at : noPos;
        }
        else if (caretHeld)
        {
            place(anchor, at);
            upAt = past ? at : noPos;
        }
        else
        {
            place(at, caret);
        }
        revealAnchor = caretHeld == false && grab.moving == false;
        reveal = true;
        goalX = float.nan;
        touch();
        return moved;
    }

    /// Asks for `dragScroll` while a drag is held past the view, drops it otherwise.
    private void scheduleDragScroll()
    {
        if (tree is null)
        {
            return;
        }
        TextAreaStyle s = style();
        Rect view = textRect(bounds.pos, s);
        if (scrollsSideways)
        {
            view.h -= tree.style!ScrollStyle().width + 2;
        }
        bool past = dragAt.y < view.y || dragAt.y > view.bottom
            || (wrap == false && (dragAt.x < view.x || dragAt.x > view.right));
        if (past == false || (dragging == false && handleHeld == false && grab.moving == false))
        {
            tree.cancelCall(this);
            return;
        }
        // moves must not push the next step back
        if (tree.hasCall(this) == false)
        {
            tree.callAt(this, MonoTime.currTime + msecs(cast(long) s.dragScroll), &dragScroll);
        }
    }

    /// Steps a drag held past the view on, further the farther out it is, until the text ends.
    private void dragScroll()
    {
        if (enabled == false || rows.length == 0
            || (dragging == false && handleHeld == false && grab.moving == false))
        {
            return;
        }
        // wait for the layout or paint that catches up with the last change
        if (rowsStale || reveal)
        {
            scheduleDragScroll();
            return;
        }
        Point held = dragAt;
        Point aim = held;
        if (wrap == false)
        {
            TextAreaStyle s = style();
            Rect view = textRect(bounds.pos, s);
            // just past a side the nearest position is still the one in view
            if (held.x < view.x)
            {
                aim.x = min(held.x, view.x - s.size);
            }
            else if (held.x > view.right)
            {
                aim.x = max(held.x, view.right + s.size);
            }
        }
        bool moved = selectTo(aim);
        dragAt = held;
        if (moved)
        {
            scheduleDragScroll();
        }
    }

    /// Lets go of a drag selection or of moving text, which stays where it was.
    private void endSelecting()
    {
        if (tree !is null && (dragging || handleHeld || grab.moving))
        {
            tree.cancelCall(this);
        }
        dragging = false;
        grab = TextGrab.init;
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

    /// Selection highlight from `a` to `b` on row `k`, whose top left is `at`.
    private void paintSelection(ref PaintContext ctx, size_t k, TextPos a, TextPos b, Point at,
        const ref TextAreaStyle s)
    {
        foreach (Rect r; selectionOn(k, a, b))
        {
            ctx.list.rect(Rect(at.x + r.x, at.y + r.y, r.w, r.h), s.selection);
        }
    }

    /// Parts of row `k` between `a` and `b`, from the top left of the row. A row whose line break is selected gets a
    /// little extra at its end, and one selected from above covers its gap.
    private Rect[] selectionOn(size_t k, TextPos a, TextPos b)
    {
        Row row = rows[k];
        TextPos rs = TextPos(row.line, row.start);
        TextPos re = TextPos(row.line, row.end);
        if (b < rs || a > re)
        {
            return null;
        }
        bool lastOfLine = k + 1 >= rows.length || rows[k + 1].line != row.line;
        float extra = b > re && lastOfLine ? round(row.h * 0.35f) : 0;
        float gap = a < rs ? row.gap : 0;
        Rect[] all;
        foreach (float[2] x; extentsOn(k, max(a, rs).col, min(b, re).col))
        {
            all ~= Rect(round(x[0]), -gap, round(x[1] - x[0]), row.h + gap);
        }
        if (extra > 0 && all.length > 0 && row.part.lefts.length == 0)
        {
            all[0].w += extra;
        }
        else if (extra > 0)
        {
            float end = round(leftOf(row) + shapes[row.line].run.endX(row.part) / tree.text.ppp);
            all ~= Rect(row.part.rtl ? end - extra : end, -gap, extra, row.h + gap);
        }
        return all;
    }

    /// True if a press at window point `p` picks up the selected text. See `onSelection`.
    private bool overSelection(Point p)
    {
        return readOnly == false && onSelection(p);
    }

    /// True if window point `p` is over the selection as last painted.
    private bool onSelection(Point p)
    {
        if (selectionLit == false || rowsStale || composing.length > 0 || caret == anchor)
        {
            return false;
        }
        TextAreaStyle s = style();
        Rect tr = textRect(bounds.pos, s);
        if (p.x < tr.x || p.x >= tr.right)
        {
            return false;
        }
        float y = p.y - tr.y + round(scrollY);
        size_t k = rowAt(y);
        Point at = Point(p.x - tr.x + round(scrollX), y - rows[k].y);
        foreach (Rect r; selectionOn(k, min(caret, anchor), max(caret, anchor)))
        {
            if (r.contains(at))
            {
                return true;
            }
        }
        return false;
    }

    /// Cursor for window point `p`: an arrow over the scroll bars and over text a press would pick up.
    private CursorShape cursorAt(Point p, const ref ScrollStyle ss, const ref TextAreaStyle s)
    {
        return overBar(p, ss, s) || overSelection(p) ? CursorShape.arrow : CursorShape.text;
    }

    /// Line under `a .. b` on row `k`, `thick` pixels from `y` down, for a row starting at `x0`. None when the
    /// part on the row is empty.
    private void underline(ref PaintContext ctx, size_t k, TextPos a, TextPos b, float x0, float y, float thick,
        Color c)
    {
        Row row = rows[k];
        TextPos sa = max(a, TextPos(row.line, row.start));
        TextPos sb = min(b, TextPos(row.line, row.end));
        if (sb > sa)
        {
            foreach (float[2] x; extentsOn(k, sa.col, sb.col))
            {
                ctx.list.rect(Rect(x0 + round(x[0]), y, round(x[1]) - round(x[0]), thick), c);
            }
        }
    }

    /// Byte of line `line` at byte `b` of it as shown, `size_t.max` inside the input method text.
    private size_t sourceByte(size_t line, size_t b)
    {
        if (composing.length == 0 || line != caret.line || b < caret.col)
        {
            return b;
        }
        return b >= caret.col + composing.length ? b - composing.length : size_t.max;
    }

    /// `p` in the lines as shown, after the input method text from the caret on.
    private TextPos shownPos(TextPos p)
    {
        if (composing.length == 0 || p.line != caret.line || p.col < caret.col)
        {
            return p;
        }
        return TextPos(p.line, p.col + composing.length);
    }

    /// Backgrounds of the line styles of rows `first .. last`, one for touching lines of a style, a little wider than
    /// the text. `text` is where the text area shows it, moved up by the scroll.
    private void paintLineFills(ref PaintContext ctx, size_t first, size_t last, Rect text, const ref TextAreaStyle s)
    {
        size_t k = first;
        while (k < last)
        {
            size_t from = k;
            string name = doc.lineStyle(rows[from].line);
            while (k < last && doc.lineStyle(rows[k].line) == name)
            {
                ++k;
            }
            SpanStyle own = look(name);
            if (own.fill.a == 0)
            {
                continue;
            }
            float top = rows[from].y;
            float bottom = rows[k - 1].bottom;
            // corners of a block that goes on out of view stay out of view
            if (from > 0 && doc.lineStyle(rows[from - 1].line) == name)
            {
                top -= s.padY + own.radius;
            }
            if (k < rows.length && doc.lineStyle(rows[k].line) == name)
            {
                bottom += s.padY + own.radius;
            }
            float side = round(s.padX / 2);
            ctx.list.rect(Rect(text.x - side, text.y + top, text.w + side * 2, bottom - top), own.fill, own.radius);
        }
    }

    /// Backgrounds of the spans on row `k`, whose top left is `at`, as tall as their text. Touching spans of one
    /// style share theirs.
    private void paintFills(ref PaintContext ctx, size_t k, Point at)
    {
        Row row = rows[k];
        const(TextSpan)[] sp = doc.spans(row.line);
        size_t i;
        while (i < sp.length)
        {
            string name = sp[i].style;
            size_t from = sp[i].from;
            size_t to = sp[i].to;
            for (++i; i < sp.length && sp[i].style == name && sp[i].from == to; ++i)
            {
                to = sp[i].to;
            }
            if (name.length == 0)
            {
                continue;
            }
            SpanStyle own = look(name);
            // by the last byte, so input method text right after the span stays out of it
            size_t a = max(shownPos(TextPos(row.line, from)).col, row.start);
            size_t b = min(shownPos(TextPos(row.line, to - 1)).col + 1, row.end);
            if (own.fill.a > 0 && a < b)
            {
                const(LineShape)* l = &shapes[row.line];
                float size = l.sizeAt(a);
                float y = round(at.y + row.asc - ctx.text.ascent(l.font, size));
                float h = ctx.text.lineHeight(l.font, size);
                foreach (float[2] x; extentsOn(k, a, b))
                {
                    ctx.list.rect(Rect(at.x + round(x[0]), y, round(x[1]) - round(x[0]), h), own.fill, own.radius);
                }
            }
        }
    }

    /// Glyphs of row `k` in the colors of its spans, with their underlines and strikes, for a text whose left is
    /// at `at` on the baseline. While disabled every color is the disabled one.
    private void paintText(ref PaintContext ctx, size_t k, Point at, const ref TextAreaStyle s)
    {
        Row row = rows[k];
        if (row.part.first >= row.part.last)
        {
            return;
        }
        at.x += leftOf(row);
        const(TextSpan)[] sp = doc.spans(row.line);
        ShapedRun run = shapes[row.line].run;
        float ppp = ctx.text.ppp;
        SpanStyle whole = look(doc.lineStyle(row.line));
        string ownName; // style `own` is of
        SpanStyle own;
        /// How glyph `g` draws.
        Ink inkOf(size_t g)
        {
            const(TextSpan) span = spanAt(sp, sourceByte(row.line, run.clusters[g]));
            if (span.style != ownName)
            {
                ownName = span.style;
                own = look(ownName);
            }
            Ink ink = Ink(s.text, whole.underline || own.underline, whole.strike || own.strike);
            if (ink.underline || ink.strike)
            {
                ink.size = shapes[row.line].sizeAt(run.clusters[g]);
            }
            if (enabled == false)
            {
                ink.color = s.textDisabled;
            }
            else if (own.text.a > 0)
            {
                ink.color = own.text;
            }
            else if (span.token != Token.plain)
            {
                ink.color = tokenColor(span.token, s);
            }
            else if (whole.text.a > 0)
            {
                ink.color = whole.text;
            }
            return ink;
        }

        /// Draws glyphs `from .. to` with `ink`.
        void draw(size_t from, size_t to, Ink ink)
        {
            ctx.list.text(run, row.part, at, ink.color, from, to);
            if (ink.underline == false && ink.strike == false)
            {
                return;
            }
            foreach (ref const GlyphSpan p; run.pieces(row.part, from, to))
            {
                float x = round(at.x + p.left / ppp);
                Rect line = Rect(x, 0, round(at.x + p.right / ppp) - x, max(1f, round(ink.size / 14)));
                if (ink.underline)
                {
                    line.y = round(at.y + ink.size * 0.12f);
                    ctx.list.rect(line, ink.color);
                }
                if (ink.strike)
                {
                    line.y = round(at.y - ink.size * 0.3f);
                    ctx.list.rect(line, ink.color);
                }
            }
        }

        size_t from = row.part.first;
        Ink ink = inkOf(from);
        // without spans every glyph draws like the first
        foreach (size_t g; from + 1 .. sp.length == 0 ? from + 1 : row.part.last)
        {
            Ink next = inkOf(g);
            if (next != ink)
            {
                draw(from, g, ink);
                from = g;
                ink = next;
            }
        }
        draw(from, row.part.last, ink);
    }

    /// Marks touching lines `a` to `b`.
    private const(TextMark)[] marksOn(size_t a, size_t b)
    {
        const(TextMark)[] o;
        foreach (ref const TextMark m; doc.marks)
        {
            if (m.range.start.line > b)
            {
                break;
            }
            if (m.range.end.line >= a)
            {
                o ~= m;
            }
        }
        return o;
    }

    /// Marks on the character after `p`, worst first, with `number` set to the place of the first in the document's
    /// marks, from 1.
    private const(TextMark)[] marksAt(TextPos p, out size_t number)
    {
        const(TextMark)[] o;
        foreach (size_t i, ref const TextMark m; doc.marks)
        {
            if (m.range.start > p)
            {
                break;
            }
            if (p < m.range.end || p == m.range.start)
            {
                number = o.length == 0 ? i + 1 : number;
                o ~= m;
            }
        }
        return worstFirst(o);
    }

    /// Messages of the marks at `p`, worst first, or null.
    private string messagesAt(TextPos p)
    {
        size_t number;
        return messagesOf(marksAt(p, number));
    }

    /// Messages of `ms`, a line each, or null.
    private static string messagesOf(const(TextMark)[] ms)
    {
        string[] said;
        foreach (ref const TextMark m; ms)
        {
            if (m.message.length > 0)
            {
                said ~= m.message;
            }
        }
        return said.length > 0 ? said.join("\n") : null;
    }

    /// Left and right ends of mark `m` on row `k`, logical, from the left of the text, none if it is not on the row. A
    /// point mark covers the character after it, or half the row height at a line end.
    private float[2][] markExtents(ref const TextMark m, size_t k)
    {
        Row row = rows[k];
        TextPos rs = TextPos(row.line, row.start);
        TextPos re = TextPos(row.line, row.end);
        TextPos a = shownPos(m.range.start);
        TextPos b = shownPos(m.range.end);
        if (a == b)
        {
            if (a.line != row.line || rowOf(a) != k)
            {
                return null;
            }
            if (a.col < re.col)
            {
                return extentsOn(k, a.col, a.col + charLength(shownLine(a.line), a.col));
            }
            float x = leftOf(row) + shapes[row.line].run.endX(row.part) / tree.text.ppp;
            float half = round(row.h / 2);
            float[2] beside = row.part.rtl ? [x - half, x] : [x, x + half];
            return [beside];
        }
        a = max(a, rs);
        b = min(b, re);
        return b > a ? extentsOn(k, a.col, b.col) : null;
    }

    /// Underlines of marks `ms` on row `k`, whose top left is `at`, errors on top.
    private void paintMarks(ref PaintContext ctx, size_t k, const(TextMark)[] ms, Point at,
        const ref TextAreaStyle s)
    {
        float y = at.y + rows[k].h - 2;
        static foreach (string name; __traits(allMembers, Severity))
        {
            foreach (ref const TextMark m; ms)
            {
                if (m.severity != __traits(getMember, Severity, name))
                {
                    continue;
                }
                foreach (float[2] xs; markExtents(m, k))
                {
                    squiggle(ctx, at.x + round(xs[0]), at.x + round(xs[1]), y, m.severity,
                        severityColor(m.severity, s));
                }
            }
        }
    }

    /// Underline from `xa` to `xb` around `y` for `v`: dots for hints, a line for info, else a wave.
    private static void squiggle(ref PaintContext ctx, float xa, float xb, float y, Severity v, Color c)
    {
        final switch (v)
        {
        case Severity.hint:
            for (float x = xa; x < xb; x += 4)
            {
                ctx.list.rect(Rect(x, y, min(2f, xb - x), 1), c);
            }
            break;
        case Severity.info:
            ctx.list.rect(Rect(xa, y, xb - xa, 1), c);
            break;
        case Severity.warning:
        case Severity.error:
            enum float step = 2;
            Point[] pts;
            bool up = true;
            for (float x = xa; x < xb; x += step)
            {
                pts ~= Point(x, y + (up ? -1 : 1));
                up = up == false;
            }
            pts ~= Point(xb, y + (up ? -1 : 1));
            ctx.list.polyline(pts, 1, c);
            break;
        }
    }

    /// Messages of the marks under window point `p`, worst first, else the tooltip.
    override string tooltipAt(Point p)
    {
        if (tree is null || rowsStale || rows.length == 0 || doc.marks.length == 0)
        {
            return tooltip;
        }
        TextAreaStyle s = style();
        Rect tr = textRect(bounds.pos, s);
        if (tr.contains(p) == false)
        {
            return tooltip;
        }
        float y = p.y - tr.y + round(scrollY);
        size_t r = rowAt(y);
        if (y >= rows[r].bottom)
        {
            return tooltip;
        }
        float x = p.x - tr.x + round(scrollX);
        const(TextMark)[] under;
        foreach (ref const TextMark m; marksOn(rows[r].line, rows[r].line))
        {
            foreach (float[2] xs; markExtents(m, r))
            {
                if (x >= xs[0] && x < xs[1])
                {
                    under ~= m;
                }
            }
        }
        string said = messagesOf(worstFirst(under));
        return said !is null ? said : tooltip;
    }

    /// Shows input method text at the caret until committed or cleared. A selection is deleted when it starts.
    void compose(string s, size_t from, size_t to)
    {
        if (readOnly || enabled == false || (s.length == 0 && composing.length == 0))
        {
            return;
        }
        char[] c = s.dup;
        foreach (ref char ch; c)
        {
            if (ch == '\n' || ch == '\r' || ch == '\t')
            {
                ch = ' ';
            }
        }
        if (c.length > 0 && composing.length == 0 && caret != anchor)
        {
            replaceSelection("", EditKind.other);
        }
        composing = c.length == 0 ? null : c.idup;
        composeFrom = min(from, composing.length);
        composeTo = min(to, composing.length);
        if (caret.line < shapes.length)
        {
            shapes[caret.line].run = null;
        }
        rowsStale = true;
        reveal = true;
        markNeedsLayout();
        touch();
    }

    /// Caret in window coordinates as last laid out and scrolled.
    Rect caretRect()
    {
        if (rows.length == 0)
        {
            return bounds;
        }
        TextAreaStyle s = style();
        Rect tr = textRect(bounds.pos, s);
        TextPos p = shownCaret();
        size_t r = rowOf(p);
        return Rect(tr.x - round(scrollX) + round(xOf(p, r)), tr.y + rows[r].y - round(scrollY), 1, rows[r].h);
    }

    /// Restarts the blink so the caret shows right after a change.
    private void touch()
    {
        if (tree !is null && tree.services !is null)
        {
            blinkStart = tree.services.now;
        }
        markNeedsPaint();
    }

    /// Caret placement, word or line selection on double and triple clicks, drag selection, moving selected text by
    /// mouse, the scroll thumbs, content drags.
    override bool onPointer(ref const PointerEvent e)
    {
        if (enabled == false || rows.length == 0)
        {
            return false;
        }
        if (fling.held)
        {
            switch (e.kind)
            {
            case PointerKind.move:
                panBy(fling.drag(e.pos, e.time));
                return true;
            case PointerKind.up:
                ScrollStyle fs = tree.style!ScrollStyle();
                if (fling.release(e.pos, e.time, fs.flingMin))
                {
                    fling.next(this, &coast);
                }
                return true;
            case PointerKind.cancel:
                fling.held = false;
                return true;
            default:
                break;
            }
        }
        TextAreaStyle s = style();
        ScrollStyle ss = tree.style!ScrollStyle();
        switch (e.kind)
        {
        case PointerKind.down:
            if (e.button != 1)
            {
                return false;
            }
            if (composing.length > 0)
            {
                return true; // positions on the caret line are off until the input method commits
            }
            Rect sth = sideThumb(bounds.pos, ss, s);
            float[2] st = sideTrack(bounds.pos, ss, s);
            if (sth.empty == false && e.pos.y >= bounds.bottom - ss.width - 4 && e.pos.x >= st[0]
                && e.pos.x < st[0] + st[1])
            {
                if (e.pos.x < sth.x || e.pos.x >= sth.right)
                {
                    sideThumbTo(e.pos.x - sth.w / 2, ss, s);
                    sth = sideThumb(bounds.pos, ss, s);
                }
                sideThumbHeld = true;
                grabX = e.pos.x - sth.x;
                markNeedsPaint();
                return true;
            }
            Rect th = thumb(bounds.pos, ss, s);
            if (th.empty == false && e.pos.x >= bounds.right - ss.width - 4)
            {
                if (e.pos.y < th.y || e.pos.y >= th.bottom)
                {
                    thumbTo(e.pos.y - th.h / 2, ss, s);
                    th = thumb(bounds.pos, ss, s);
                }
                thumbHeld = true;
                grabY = e.pos.y - th.y;
                markNeedsPaint();
                return true;
            }
            bool past;
            TextPos at = posUnder(e.pos, past);
            if (e.source == PointerSource.mouse && e.clicks == 1 && (e.mods & Mod.shift) == 0 && overSelection(e.pos))
            {
                grab = TextGrab(e.pos, true);
                dropAt = at;
                hideHandles();
                return true;
            }
            upAt = past ? at : noPos;
            TextPos from = (e.mods & Mod.shift) == 0 ? at : anchor;
            if (e.clicks == 2)
            {
                size_t[2] w = wordAt(lines[at.line], at.col);
                from = TextPos(at.line, w[0]);
                at = TextPos(at.line, w[1]);
            }
            else if (e.clicks >= 3)
            {
                from = TextPos(at.line, 0);
                at = at.line + 1 < lines.length ? TextPos(at.line + 1, 0) : TextPos(at.line, lines[at.line].length);
            }
            place(from, at);
            dragging = e.clicks < 2;
            caretHeld = true;
            goalX = float.nan;
            reveal = true;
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
        case PointerKind.move:
            if (thumbHeld == false && sideThumbHeld == false && dragging == false && grab.held == false)
            {
                cursor = cursorAt(e.pos, ss, s);
            }
            if (thumbHeld)
            {
                thumbTo(e.pos.y - grabY, ss, s);
                return true;
            }
            if (sideThumbHeld)
            {
                sideThumbTo(e.pos.x - grabX, ss, s);
                return true;
            }
            if (dragging || grab.follow(e.pos, bounds, s.dragStart))
            {
                selectTo(e.pos);
                scheduleDragScroll();
                return true;
            }
            return grab.held;
        case PointerKind.cancel:
        case PointerKind.up:
            if (e.kind == PointerKind.up && e.button == 1 && grab.held)
            {
                letGo(e, s);
            }
            endSelecting();
            thumbHeld = false;
            sideThumbHeld = false;
            markNeedsPaint();
            return true;
        case PointerKind.enter:
            cursor = cursorAt(e.pos, ss, s);
            markNeedsPaint();
            return true;
        case PointerKind.leave:
            markNeedsPaint();
            return true;
        default:
            return false;
        }
    }

    /// Ends a press on the selection with release `e`. A click puts the caret there, a drag over the area moves the
    /// text there, or a copy with Ctrl.
    private void letGo(ref const PointerEvent e, const ref TextAreaStyle s)
    {
        bool moving = grab.follow(e.pos, bounds, s.dragStart);
        // an edit since the last frame moved the text under the pointer, `dropAt` followed it
        if (rowsStale == false)
        {
            bool past;
            dropAt = posUnder(e.pos, past);
            upAt = past ? dropAt : noPos;
        }
        TextGrab g = grab;
        endSelecting();
        if (moving == false)
        {
            place(dropAt, dropAt);
            goalX = float.nan;
            reveal = true;
            touch();
        }
        else if (g.lands)
        {
            carry(dropAt, (e.mods & Mod.ctrl) != 0);
        }
    }

    /// True if `source` drags it per the window, away from the bars, while the text does not fit.
    bool scrollsDrag(PointerSource source, Point at, out bool onBar)
    {
        TextAreaStyle s = style();
        ScrollStyle ss = tree.style!ScrollStyle();
        bool overflows = maxScrollY(size.h - s.padY * 2) > 0 || maxScrollX > 0;
        onBar = enabled && overBar(at, ss, s);
        return enabled && overflows && tree.scrollDrag.scrollsWith(source) && onBar == false;
    }

    /// Takes a drag along the axis it mostly moved on, if the text scrolls that way, with room left unless `edge`
    /// is set. The drag then scrolls both ways.
    bool takeDrag(Point at, Point moved, bool edge, MonoTime time)
    {
        bool across = abs(moved.x) > abs(moved.y);
        float most = across ? maxScrollX : maxScrollY(size.h - style().padY * 2);
        float now = across ? scrollX : scrollY;
        float toward = across ? moved.x : moved.y;
        if (most <= 0 || (edge == false && (toward > 0 ? now <= 0 : now >= most)))
        {
            return false;
        }
        dragging = false;
        fling.grab(at, time);
        return true;
    }

    /// Stops a fling and holds the text at `at`.
    bool catchFling(Point at, MonoTime time)
    {
        return fling.catchAt(at, time);
    }

    /// Scrolls by `d`, clamped. False if that went past an end.
    private bool panBy(Point d)
    {
        Point want = Point(scrollX + d.x, scrollY + d.y);
        scrollX = clamp(want.x, 0, maxScrollX);
        scrollY = clamp(want.y, 0, maxScrollY(size.h - style().padY * 2));
        markNeedsPaint();
        return scrollX == want.x && scrollY == want.y;
    }

    /// Moves the fling on to the frame time, until it stops or reaches an end.
    private void coast()
    {
        if (fling.coasting == false)
        {
            return;
        }
        ScrollStyle ss = tree.style!ScrollStyle();
        if (panBy(fling.coast(tree.services.now, ss.flingDecay, ss.flingMin)) == false)
        {
            fling.stop();
        }
        fling.next(this, &coast);
    }

    /// True if window point `p` is over a scroll bar's strip, where presses scroll.
    private bool overBar(Point p, const ref ScrollStyle ss, const ref TextAreaStyle s)
    {
        Rect b = bounds;
        if (thumb(b.pos, ss, s).empty == false && p.x >= b.right - ss.width - 4)
        {
            return true;
        }
        float[2] st = sideTrack(b.pos, ss, s);
        return sideThumb(b.pos, ss, s).empty == false && p.y >= b.bottom - ss.width - 4 && p.x >= st[0]
            && p.x < st[0] + st[1];
    }

    /// The wheel scrolls, sideways too without wrapping.
    override bool onWheel(ref const WheelEvent e)
    {
        TextAreaStyle s = style();
        fling.stop();
        float viewH = size.h - s.padY * 2;
        bool sideways = e.dx != 0 || (e.mods & Mod.shift) != 0;
        if (sideways)
        {
            if (wrap)
            {
                return false;
            }
            float before = scrollX;
            scrollX = clamp(scrollX + (e.dx != 0 ? e.dx : e.dy), 0, maxScrollX);
            markNeedsPaint();
            return scrollX != before;
        }
        if (maxScrollY(viewH) <= 0)
        {
            return false;
        }
        scrollY = clamp(scrollY + e.dy, 0, maxScrollY(viewH));
        markNeedsPaint();
        return true;
    }

    /// Position before `p`, across line breaks.
    private TextPos prevPos(TextPos p)
    {
        if (p.col > 0)
        {
            return TextPos(p.line, p.col - charLengthBack(lines[p.line], p.col));
        }
        return p.line > 0 ? TextPos(p.line - 1, lines[p.line - 1].length) : p;
    }

    /// Position after `p`, across line breaks.
    private TextPos nextPos(TextPos p)
    {
        if (p.col < lines[p.line].length)
        {
            return TextPos(p.line, p.col + charLength(lines[p.line], p.col));
        }
        return p.line + 1 < lines.length ? TextPos(p.line + 1, 0) : p;
    }

    /// Start of the word before `p`, or the end of the line above at a line start.
    private TextPos wordLeft(TextPos p)
    {
        if (p.col == 0)
        {
            return prevPos(p);
        }
        return TextPos(p.line, wordStart(lines[p.line], p.col));
    }

    /// End of the word after `p`, or the start of the line below at a line end.
    private TextPos wordRight(TextPos p)
    {
        if (p.col == lines[p.line].length)
        {
            return nextPos(p);
        }
        return TextPos(p.line, wordEnd(lines[p.line], p.col));
    }

    /// Position `n` rows above or below `p`, nearest to the goal x, `past` the end of its row or not.
    private TextPos rowsAway(TextPos p, ptrdiff_t n, out bool past)
    {
        size_t r = rowOf(p);
        if (isNaN(goalX))
        {
            goalX = xOf(p, r);
        }
        ptrdiff_t to = cast(ptrdiff_t) r + n;
        if (to < 0)
        {
            return TextPos(0, 0);
        }
        if (to >= rows.length)
        {
            return TextPos(lines.length - 1, lines[$ - 1].length);
        }
        return posAt(to, goalX, past);
    }

    /// Rows from row `r` to the furthest one that fits in the view with it, at least one, negative for up.
    /// `dist` is how far that scrolls. Past the ends it counts plain rows.
    private ptrdiff_t pageRows(size_t r, bool down, out float dist)
    {
        TextAreaStyle s = style();
        float viewH = size.h - s.padY * 2;
        float lh = lineHeight();
        /// Top of row `k`.
        float topOf(ptrdiff_t k)
        {
            ptrdiff_t past = k - cast(ptrdiff_t) rows.length;
            return k < 0 ? k * lh : past >= 0 ? rowsHeight + past * lh : rows[k].y;
        }

        ptrdiff_t at = r;
        ptrdiff_t n = 1;
        while ((down ? topOf(at + n + 2) - topOf(at) : topOf(at + 1) - topOf(at - n - 1)) <= viewH)
        {
            ++n;
        }
        n = down ? n : -n;
        dist = topOf(at + n) - topOf(at);
        return n;
    }

    /// Break the line at `lo .. hi` and keep its indent. With `tabSpaces` set, a line ending in an opening bracket
    /// gets one more level, and a closing one right after the caret moves to a line of its own below.
    private void newLine(TextPos lo, TextPos hi)
    {
        string l = lines[lo.line];
        string ind = l[0 .. min(leadingBlanks(l), lo.col)];
        size_t last = wellFormed(l[0 .. lo.col], "?").stripRight.length; // stripRight throws on invalid UTF-8
        char open = tabSpaces > 0 && last > 0 && notCode(doc.spans(lo.line), last - 1) == false
            ? (closerOf(l[last - 1]) != 0 ? l[last - 1] : 0) : 0;
        if (open == 0)
        {
            replaceRange(lo, hi, "\n" ~ ind, EditKind.other);
            return;
        }
        string rest = lines[hi.line][hi.col .. $];
        size_t gap = leadingBlanks(rest);
        bool closes = gap < rest.length && rest[gap] == closerOf(open);
        string inner = blanks(0, columnsOf(ind, tabStops) + tabSpaces);
        replaceRange(TextPos(lo.line, last), closes ? TextPos(hi.line, hi.col + gap) : hi,
            "\n" ~ inner ~ (closes ? "\n" ~ ind : ""), EditKind.other);
        if (closes)
        {
            TextPos at = TextPos(lo.line + 1, inner.length);
            place(at, at);
        }
    }

    /// Line with the unmatched `open` before `p`, or -1. Brackets in strings and comments do not count when the
    /// highlighter marks them.
    private ptrdiff_t openerLine(TextPos p, char open, char close)
    {
        size_t depth;
        for (size_t i = p.line + 1; i-- > 0;)
        {
            string l = lines[i];
            const(TextSpan)[] sp = doc.spans(i);
            for (size_t b = i == p.line ? p.col : l.length; b-- > 0;)
            {
                if ((l[b] != open && l[b] != close) || notCode(sp, b))
                {
                    continue;
                }
                if (l[b] == close)
                {
                    ++depth;
                }
                else if (depth == 0)
                {
                    return i;
                }
                else
                {
                    --depth;
                }
            }
        }
        return -1;
    }

    /// Line start for Home: the first non-space of the line from elsewhere on its first row, else the row start.
    private TextPos homeOf(TextPos p)
    {
        size_t r = rowOf(p);
        size_t ind = leadingBlanks(lines[p.line]);
        if (r == firstRow[p.line] && ind <= rows[r].end && p.col != ind)
        {
            return TextPos(p.line, ind);
        }
        return TextPos(p.line, rows[r].start);
    }

    /// Indent the lines of the selection by `tabSpaces`, or outdent them to the tab stop before when `outdent`,
    /// as one undo step. Changed indents are made of tabs or spaces as `hardTabs` says. Empty lines and a line the
    /// selection only reaches the start of stay as they are.
    private void reindent(bool outdent)
    {
        TextPos a = anchor;
        TextPos c = caret;
        TextPos lo = min(a, c);
        size_t last = lastLine();
        ptrdiff_t[] by = new ptrdiff_t[last - lo.line + 1];
        string[] made = new string[by.length];
        bool changed;
        foreach (size_t k, ref string m; made)
        {
            string l = lines[lo.line + k];
            size_t ind = leadingBlanks(l);
            m = l;
            if (outdent ? ind > 0 : l.length > 0)
            {
                size_t cols = columnsOf(l[0 .. ind], tabStops);
                m = blanks(0, outdent ? stopBefore(cols) : cols + tabSpaces) ~ l[ind .. $];
            }
            by[k] = cast(ptrdiff_t) m.length - cast(ptrdiff_t) l.length;
            changed = changed || m != l;
        }
        if (changed == false)
        {
            return;
        }
        doc.edit(TextRange(TextPos(lo.line, 0), TextPos(last, lines[last].length)), made.join("\n"),
            EditKind.other, a, c, true);
        /// `p` after its line moved by `by`, kept at a line start when indenting.
        TextPos shifted(TextPos p)
        {
            if (p.line < lo.line || p.line > last || p.col == 0)
            {
                return p;
            }
            ptrdiff_t d = by[p.line - lo.line];
            return TextPos(p.line, cast(size_t) max(0, cast(ptrdiff_t) p.col + d));
        }
        place(shifted(a), shifted(c));
        goalX = float.nan;
        reveal = true;
    }

    /// Last multiple of `tabSpaces` before column `col`, which is above 0.
    private size_t stopBefore(size_t col)
    {
        return (col - 1) / tabSpaces * tabSpaces;
    }

    /// Delete the blanks before the caret back to the tab stop before, leaving spaces for a tab cut in two.
    private void unindent()
    {
        string own = lines[caret.line][0 .. caret.col];
        size_t to = stopBefore(columnsOf(own, tabStops));
        size_t keep = own.length;
        while (columnsOf(own[0 .. keep], tabStops) > to)
        {
            --keep;
        }
        replaceRange(TextPos(caret.line, keep), caret,
            " ".replicate(to - columnsOf(own[0 .. keep], tabStops)), EditKind.deleting);
    }

    /// Replace `lo .. hi` with blanks to the next multiple of `tabSpaces` columns. With `hardTabs`, spaces of the
    /// indent right before join the tab.
    private void insertTab(TextPos lo, TextPos hi)
    {
        string l = lines[lo.line];
        size_t from = lo.col;
        while (hardTabs && leadingBlanks(l) >= lo.col && from > 0 && l[from - 1] == ' ')
        {
            --from;
        }
        size_t col = columnsOf(l[0 .. lo.col], tabStops);
        replaceRange(TextPos(lo.line, from), hi,
            blanks(columnsOf(l[0 .. from], tabStops), (col / tabSpaces + 1) * tabSpaces), EditKind.typing);
    }

    /// Last line of the selection, leaving out a later line it only reaches the start of.
    private size_t lastLine()
    {
        TextPos lo = min(anchor, caret);
        TextPos hi = max(anchor, caret);
        return hi.line > lo.line && hi.col == 0 ? hi.line - 1 : hi.line;
    }

    /// Swap the selected lines with the line above, or below when `down`, as one undo step.
    private void moveLines(bool down)
    {
        TextPos a = anchor;
        TextPos c = caret;
        size_t first = min(a, c).line;
        size_t last = lastLine();
        if (down ? last + 1 >= lines.length : first == 0)
        {
            return;
        }
        string block = lines[first .. last + 1].join("\n");
        if (down)
        {
            doc.edit(TextRange(TextPos(first, 0), TextPos(last + 1, lines[last + 1].length)),
                lines[last + 1] ~ "\n" ~ block, EditKind.other, a, c, true);
        }
        else
        {
            doc.edit(TextRange(TextPos(first - 1, 0), TextPos(last, lines[last].length)),
                block ~ "\n" ~ lines[first - 1], EditKind.other, a, c, true);
        }
        /// `p` one line further, the document end when that runs past it.
        TextPos shifted(TextPos p)
        {
            size_t l = down ? p.line + 1 : p.line - 1;
            return l < lines.length ? TextPos(l, p.col) : doc.end;
        }
        place(shifted(a), shifted(c));
        reveal = true;
    }

    /// Delete the selected lines as one undo step, the caret keeping its column on the line after them.
    private void deleteLines()
    {
        size_t first = min(anchor, caret).line;
        size_t last = lastLine();
        size_t col = caret.col;
        TextPos to = TextPos(last, lines[last].length);
        TextRange r = last + 1 < lines.length ? TextRange(TextPos(first, 0), TextPos(last + 1, 0))
            : first > 0 ? TextRange(TextPos(first - 1, lines[first - 1].length), to)
            : TextRange(TextPos(0, 0), to);
        if (r.start == r.end)
        {
            return;
        }
        doc.edit(r, "", EditKind.other, anchor, caret, true);
        size_t l = min(first, lines.length - 1);
        TextPos p = TextPos(l, min(col, lines[l].length));
        place(p, p);
        goalX = float.nan;
        reveal = true;
    }

    /// Copy the selected lines below them as one undo step and move the selection onto the copy.
    private void duplicateLines()
    {
        TextPos a = anchor;
        TextPos c = caret;
        size_t first = min(a, c).line;
        size_t last = lastLine();
        size_t n = last - first + 1;
        TextPos end = TextPos(last, lines[last].length);
        doc.edit(TextRange(end, end), "\n" ~ lines[first .. last + 1].join("\n"), EditKind.other, a, c, true);
        place(TextPos(a.line + n, a.col), TextPos(c.line + n, c.col));
        reveal = true;
    }

    /// Moves the caret to `to`, extending the selection when `extend`. Keeps the goal x when `vertical`. `up`
    /// shows it on the row it ends at a mid-word wrap.
    private void move(TextPos to, bool extend, bool vertical = false, bool up = false)
    {
        place(extend ? anchor : to, to);
        upAt = up ? to : noPos;
        if (vertical == false)
        {
            goalX = float.nan;
        }
        doc.seal();
        reveal = true;
    }

    /// Movement, editing, clipboard and undo keys.
    override bool onKey(ref const KeyEvent e)
    {
        if (enabled == false || rows.length == 0)
        {
            return false;
        }
        bool shift = (e.mods & Mod.shift) != 0;
        bool ctrl = (e.mods & Mod.ctrl) != 0;
        bool code = tabSpaces > 0 && readOnly == false;
        TextPos lo = min(caret, anchor);
        TextPos hi = max(caret, anchor);
        bool past;
        if (grab.moving && e.key == Key.escape)
        {
            endSelecting();
            touch();
            return true;
        }
        switch (e.key)
        {
        case Key.left:
        case Key.right:
            bool on = (e.key == Key.right) != rightToLeft(lines[caret.line]);
            if (caret != anchor && shift == false && ctrl == false)
            {
                move(on ? hi : lo, shift);
                break;
            }
            move(on ? (ctrl ? wordRight(caret) : nextPos(caret)) : (ctrl ? wordLeft(caret) : prevPos(caret)), shift);
            break;
        case Key.up:
        case Key.down:
            if (code && e.mods == Mod.alt)
            {
                moveLines(e.key == Key.down);
                break;
            }
            move(rowsAway(caret, e.key == Key.down ? 1 : -1, past), shift, true, past);
            break;
        case Key.pageUp:
        case Key.pageDown:
            float dist;
            ptrdiff_t n = pageRows(rowOf(caret), e.key == Key.pageDown, dist);
            scrollY += dist;
            move(rowsAway(caret, n, past), shift, true, past);
            break;
        case Key.home:
            move(ctrl ? TextPos(0, 0) : homeOf(caret), shift);
            break;
        case Key.end:
            move(ctrl ? TextPos(lines.length - 1, lines[$ - 1].length)
                : TextPos(caret.line, rows[rowOf(caret)].end), shift, up: true);
            break;
        case Key.backspace:
            if (readOnly)
            {
                return true;
            }
            if (caret == anchor && ctrl == false && tabSpaces > 0 && caret.col > 0
                && leadingBlanks(lines[caret.line]) >= caret.col)
            {
                unindent();
                break;
            }
            replaceRange(caret != anchor ? lo : ctrl ? wordLeft(caret) : prevPos(caret), hi, "", EditKind.deleting);
            break;
        case Key.delete_:
            if (readOnly)
            {
                return true;
            }
            replaceRange(lo, caret != anchor ? hi : ctrl ? wordRight(caret) : nextPos(caret), "", EditKind.deleting);
            break;
        case Key.enter:
            if (readOnly || (e.mods & (Mod.ctrl | Mod.alt)) != 0)
            {
                return false;
            }
            newLine(lo, hi);
            break;
        case Key.tab:
            if (tabSpaces <= 0 || readOnly || (e.mods | Mod.shift) != Mod.shift)
            {
                return false;
            }
            if (shift || lo.line != hi.line)
            {
                reindent(shift);
                break;
            }
            insertTab(lo, hi);
            break;
        case Key.a:
            if (ctrl == false)
            {
                return typesText(e);
            }
            selectAll();
            break;
        case Key.c:
            if (ctrl == false)
            {
                return typesText(e);
            }
            copy();
            break;
        case Key.x:
            if (ctrl == false)
            {
                return typesText(e);
            }
            cut();
            break;
        case Key.v:
            if (ctrl == false)
            {
                return typesText(e);
            }
            paste();
            break;
        case 'z':
            if (ctrl == false)
            {
                return typesText(e);
            }
            if (shift)
            {
                redo();
            }
            else
            {
                undo();
            }
            break;
        case 'y':
            if (ctrl == false)
            {
                return typesText(e);
            }
            redo();
            break;
        case 'd':
            if (ctrl == false)
            {
                return typesText(e);
            }
            if (code == false || e.mods != Mod.ctrl)
            {
                return false;
            }
            duplicateLines();
            break;
        case Key.f8:
            // NOTE: window keys wait while focus is in a dialog
            return tree.root.holdsKeys(this) && windowKey(e);
        case 'k':
            if (ctrl == false)
            {
                return typesText(e);
            }
            if (code == false || e.mods != (Mod.ctrl | Mod.shift))
            {
                return false;
            }
            deleteLines();
            break;
        default:
            return typesText(e);
        }
        hideHandles();
        touch();
        return true;
    }

    /// Inserts typed text.
    override bool onText(string s)
    {
        compose(null, 0, 0);
        if (enabled == false || readOnly)
        {
            return false;
        }
        hideHandles();
        string c = clean(s);
        bool plain = true;
        foreach (char ch; c)
        {
            plain = plain && ch != '\n';
        }
        TextPos from = min(caret, anchor);
        char open = c.length == 1 ? openerOf(c[0]) : 0;
        if (tabSpaces > 0 && open != 0 && caret == anchor && caret.col > 0
            && leadingBlanks(lines[caret.line]) >= caret.col)
        {
            ptrdiff_t at = openerLine(caret, open, c[0]);
            string ind = at < 0 ? null : lines[at][0 .. leadingBlanks(lines[at])];
            string own = lines[caret.line][0 .. caret.col];
            if (at >= 0 && columnsOf(ind, tabStops) < columnsOf(own, tabStops))
            {
                bool same = own.startsWith(ind);
                from = TextPos(caret.line, same ? ind.length : 0);
                c = same ? c : ind ~ c;
            }
        }
        replaceRange(from, max(caret, anchor), c, plain ? EditKind.typing : EditKind.other);
        return true;
    }

    /// Restarts the blink and repaints, and drops the handles when focus leaves.
    override void onFocus(bool gained)
    {
        compose(null, 0, 0);
        endSelecting();
        thumbHeld = false;
        sideThumbHeld = false;
        if (gained == false)
        {
            hideHandles();
        }
        touch();
    }
}

/// Closing bracket for opening bracket `c`, or 0.
private char closerOf(char c)
{
    switch (c)
    {
    case '{':
        return '}';
    case '(':
        return ')';
    case '[':
        return ']';
    default:
        return 0;
    }
}

/// Opening bracket for closing bracket `c`, or 0.
private char openerOf(char c)
{
    switch (c)
    {
    case '}':
        return '{';
    case ')':
        return '(';
    case ']':
        return '[';
    default:
        return 0;
    }
}

/// True if byte `b` is in a string or comment of spans `sp`.
private bool notCode(const(TextSpan)[] sp, size_t b)
{
    Token t = spanAt(sp, b).token;
    return t == Token.str || t == Token.comment;
}

/// Number of spaces and tabs at the start of `l`.
private size_t leadingBlanks(string l)
{
    size_t n;
    while (n < l.length && (l[n] == ' ' || l[n] == '\t'))
    {
        ++n;
    }
    return n;
}

/// Columns `s` takes from a line start, one per code point, with tab stops every `tab` columns.
private size_t columnsOf(string s, size_t tab)
{
    size_t n;
    foreach (char c; s)
    {
        n += c == '\t' ? tab - n % tab : (c & 0xC0) != 0x80;
    }
    return n;
}

/// Whether byte `c` is part of a word: letters, digits, `_` and any non-ASCII byte.
private bool isWordByte(char c)
{
    return isAlphaNum(c) || c == '_' || c >= 0x80;
}

/// Start of the word at or before byte `i` of `l`.
private size_t wordStart(string l, size_t i)
{
    while (i > 0 && isWordByte(l[i - 1]) == false)
    {
        --i;
    }
    while (i > 0 && isWordByte(l[i - 1]))
    {
        --i;
    }
    return i;
}

/// Word holding the character at byte `i` of `l` or just before it, else the run of other characters there, for
/// selecting a word under a press.
package size_t[2] wordAt(string l, size_t i)
{
    bool word(size_t k)
    {
        return isWordByte(l[k]);
    }

    bool inWord = (i < l.length && word(i)) || (i > 0 && word(i - 1));
    size_t a = i;
    size_t b = i;
    while (a > 0 && word(a - 1) == inWord)
    {
        --a;
    }
    while (b < l.length && word(b) == inWord)
    {
        ++b;
    }
    return [a, b];
}

/// End of the word at or after byte `i` of `l`.
private size_t wordEnd(string l, size_t i)
{
    while (i < l.length && isWordByte(l[i]) == false)
    {
        ++i;
    }
    while (i < l.length && isWordByte(l[i]))
    {
        ++i;
    }
    return i;
}

/// Retained multi-line editor over `doc`, which other text areas may share: one undo history, each area with its
/// own selection. `textArea(doc, variant: "code", lineNumbers: true, tabSpaces: 4)` for code. `highlighter` colors
/// the lines of `doc`, see `TextDocument.highlighter`, and `TextDocument.setMarks` underlines errors, see
/// `TextArea.nextMark` for the keys to them. Without a bounded height it grows with its text. `readOnly` keeps
/// selection and copying. `enabled` greys it out and stops input when false. Tabs in the text reach to stops
/// `tabWidth` columns apart, by default `tabSpaces`, and `hardTabs` indents with them.
TextArea textArea(TextDocument doc, string placeholder = null, bool wrap = false, bool readOnly = false,
    int tabSpaces = 0, bool lineNumbers = false, string variant = null, Highlighter highlighter = null,
    bool delegate() enabled = null, string tooltip = null, string accessName = null, int tabWidth = 0,
    bool hardTabs = false)
{
    TextArea a = new TextArea(doc, placeholder, variant);
    a.wrap = wrap;
    a.readOnly = readOnly;
    a.tabSpaces = tabSpaces;
    a.tabWidth = tabWidth;
    a.hardTabs = hardTabs;
    a.lineNumbers = lineNumbers;
    a.setTooltip(tooltip);
    a.accessName = accessName;
    if (highlighter !is null)
    {
        doc.highlighter = highlighter;
    }
    if (enabled !is null)
    {
        effect(() { a.setEnabled(enabled()); });
    }
    return a;
}

/// Retained multi-line editor over a document of its own, kept equal to `value`: `textArea(notes, wrap: true)`.
/// Every edit joins the whole text into `value`, and writing `value` clears the history. The binding effect
/// belongs to the current owner.
TextArea textArea(Signal!string value, string placeholder = null, bool wrap = false, bool readOnly = false,
    int tabSpaces = 0, bool lineNumbers = false, string variant = null, Highlighter highlighter = null,
    bool delegate() enabled = null, string tooltip = null, string accessName = null, int tabWidth = 0,
    bool hardTabs = false)
{
    TextDocument doc = new TextDocument(value.peek);
    bool loading;
    doc.subscribe((ref const TextEdit e) {
        if (loading == false)
        {
            value.set(doc.text);
        }
    });
    effect(() {
        string v = value.get;
        string t = doc.text;
        if (v !is t && v != t)
        {
            loading = true;
            doc.load(v);
            loading = false;
        }
    });
    return textArea(doc, placeholder, wrap, readOnly, tabSpaces, lineNumbers, variant, highlighter, enabled,
        tooltip, accessName, tabWidth, hardTabs);
}

// Typing across lines, auto indent, the goal column, word and line deletion, undo merging, the clipboard,
// outside writes, read only and disabled.
unittest
{
    import dentrite.containers : column;
    import dentrite.host : Host;
    import std.math : abs;
    import dentrite.signals : signal;
    import dentrite.widgets.menu : menuHost;

    Host h = menuHost(400, 300);
    scope (exit)
    {
        h.close();
    }
    Signal!string v = signal("");
    TextArea a = textArea(v, tabSpaces: 4);
    h.setRoot(column()(a));
    h.frame();
    h.setFocus(a);
    TextAreaStyle s;
    float lh = h.tree.text.lineHeight(s.font, s.size);
    assert(a.size.h == s.minLines * lh + s.padY * 2, "empty, as tall as the minimum lines");

    h.injectText("if (x)");
    h.injectKey(Key.enter);
    h.injectKey(Key.tab);
    h.injectText("go();");
    h.injectKey(Key.enter);
    h.injectText("done");
    assert(v.peek == "if (x)\n    go();\n    done", "Tab inserts spaces and Enter keeps the indent");
    assert(a.caret == TextPos(2, 8));
    h.frame();

    float x = a.xOf(a.caret, a.rowOf(a.caret));
    h.injectKey(Key.up);
    assert(a.caret.line == 1 && abs(a.xOf(a.caret, a.rowOf(a.caret)) - x) < 5, "nearest x one line up");
    h.injectKey(Key.up);
    assert(a.caret.line == 0);
    h.injectKey(Key.down);
    h.injectKey(Key.down);
    assert(a.caret == TextPos(2, 8), "the goal x comes back on longer lines");
    h.injectKey(Key.home, Mod.ctrl);
    h.injectKey(Key.end, Mod.shift);
    assert(a.selectedText == "if (x)");
    h.injectKey(Key.right, Mod.shift);
    assert(a.selectedText == "if (x)\n", "the selection crosses the line break");

    h.injectKey(Key.c, Mod.ctrl);
    h.injectKey(Key.end, Mod.ctrl);
    h.injectKey(Key.v, Mod.ctrl);
    assert(v.peek == "if (x)\n    go();\n    doneif (x)\n" && a.caret == TextPos(3, 0));
    h.injectKey('z', Mod.ctrl);
    assert(v.peek == "if (x)\n    go();\n    done" && a.caret == TextPos(2, 8), "paste undone");
    h.injectKey(Key.backspace, Mod.ctrl);
    assert(v.peek == "if (x)\n    go();\n    ");
    h.injectKey(Key.backspace);
    h.injectKey(Key.backspace);
    h.injectKey('z', Mod.ctrl);
    assert(v.peek == "if (x)\n    go();\n    done", "deleting in a row undoes as one step");
    h.injectKey('z', Mod.ctrl);
    assert(v.peek == "if (x)\n    go();\n    ", "before typing done");
    h.injectKey('y', Mod.ctrl);
    h.injectKey('y', Mod.ctrl);
    assert(v.peek == "if (x)\n    go();" && a.canUndo, "both steps redone, the indent at once");

    v.set("one\ntwo");
    assert(a.document.text == "one\ntwo" && a.canUndo == false, "outside writes replace the text and the history");
    h.frame();
    assert(a.size.h == s.minLines * lh + s.padY * 2);
    v.set("1\n2\n3\n4\n5");
    h.frame();
    assert(a.size.h == 5 * lh + s.padY * 2, "grows with its lines");

    a.readOnly = true;
    h.injectKey(Key.a, Mod.ctrl);
    h.injectText("x");
    h.injectKey(Key.backspace);
    assert(v.peek == "1\n2\n3\n4\n5" && a.selectedText == "1\n2\n3\n4\n5", "read only selects but keeps the text");
    a.readOnly = false;
    a.setEnabled(false);
    assert(h.focused is null && a.onText("x") == false && v.peek == "1\n2\n3\n4\n5");
}

// Code keys: Home goes to the first non-space then the line start, Tab and Shift+Tab indent and outdent the
// selected lines as one undo step, and Backspace in the indent goes back to the tab stop before.
unittest
{
    import dentrite.containers : column;
    import dentrite.host : Host;
    import dentrite.signals : signal;
    import dentrite.widgets.menu : menuHost;

    Host h = menuHost(400, 300);
    scope (exit)
    {
        h.close();
    }
    Signal!string v = signal("    a = 1;\n\n  b();\nc");
    TextArea a = textArea(v, tabSpaces: 4);
    h.setRoot(column()(a));
    h.frame();
    h.setFocus(a);

    a.select(TextPos(0, 8), TextPos(0, 8));
    h.injectKey(Key.home);
    assert(a.caret == TextPos(0, 4), "Home goes to the first non-space");
    h.injectKey(Key.home);
    assert(a.caret == TextPos(0, 0), "then to the line start");
    h.injectKey(Key.home, Mod.shift);
    assert(a.selectedText == "    ", "and back, extending with Shift");

    a.select(TextPos(0, 6), TextPos(3, 0));
    h.injectKey(Key.tab);
    assert(v.peek == "        a = 1;\n\n      b();\nc", "lines indented, empty and unreached ones kept");
    assert(a.anchor == TextPos(0, 10) && a.caret == TextPos(3, 0));
    h.injectKey(Key.tab, Mod.shift);
    assert(v.peek == "    a = 1;\n\n    b();\nc", "outdent to the tab stop before");
    assert(a.anchor == TextPos(0, 6));
    h.injectKey('z', Mod.ctrl);
    assert(v.peek == "        a = 1;\n\n      b();\nc", "one undo step per key");

    a.select(TextPos(3, 1), TextPos(3, 1));
    h.injectKey(Key.tab, Mod.shift);
    assert(v.peek == "        a = 1;\n\n      b();\nc", "nothing to outdent");
    assert(a.focused, "Shift+Tab stays");

    a.select(TextPos(0, 0), TextPos(0, 0));
    h.injectKey(Key.right);
    h.injectKey(Key.right);
    h.injectKey(Key.right);
    h.injectKey(Key.backspace);
    assert(v.peek == "     a = 1;\n\n      b();\nc", "the tab stop before is the line start");
    a.select(TextPos(0, 5), TextPos(0, 5));
    h.injectKey(Key.backspace);
    assert(v.peek == "    a = 1;\n\n      b();\nc" && a.caret == TextPos(0, 4));
    h.injectKey(Key.backspace);
    assert(v.peek == "a = 1;\n\n      b();\nc", "a whole indent at once");
    a.select(TextPos(0, 3), TextPos(0, 3));
    h.injectKey(Key.backspace);
    assert(v.peek == "a  1;\n\n      b();\nc", "one character after text");
}

// Hard tabs: kept in the text, shown to the tab stops, and made by Tab, Enter and indenting with `hardTabs`.
unittest
{
    import dentrite.containers : column;
    import dentrite.host : Host;
    import dentrite.widgets.menu : menuHost;

    Host h = menuHost(400, 300);
    scope (exit)
    {
        h.close();
    }
    TextDocument d = new TextDocument("all:\n\tcc x.c\n");
    TextArea a = textArea(d, variant: "code", tabSpaces: 4, hardTabs: true);
    h.setRoot(column()(a));
    h.frame();
    h.setFocus(a);
    float four = a.shapes[1].run.caretX(1);
    assert(d.text == "all:\n\tcc x.c\n" && four > 0);

    a.select(TextPos(1, 7), TextPos(1, 7));
    h.injectKey(Key.enter);
    h.injectKey(Key.tab);
    h.injectText("if {");
    h.injectKey(Key.enter);
    assert(d.line(2) == "\t\tif {" && d.line(3) == "\t\t\t", "Enter keeps tabs and adds one after an opener");
    h.injectText("}");
    assert(d.line(3) == "\t\t}", "the closer meets its opener");
    h.injectKey(Key.tab, Mod.shift);
    assert(d.line(3) == "\t}" && a.caret == TextPos(3, 2), "outdent drops a tab");
    h.injectKey(Key.home);
    assert(a.caret == TextPos(3, 1), "Home goes past the tab");
    h.injectKey(Key.backspace);
    assert(d.line(3) == "}" && a.caret == TextPos(3, 0));

    d.load("ab\n    x\n\ty");
    a.select(TextPos(0, 2), TextPos(0, 2));
    h.injectKey(Key.tab);
    assert(d.line(0) == "ab\t", "one tab to the stop");
    a.select(TextPos(1, 4), TextPos(2, 1));
    h.injectKey(Key.tab);
    assert(d.line(1) == "\t\tx" && d.line(2) == "\t\ty", "a changed indent turns into tabs");
    assert(a.anchor == TextPos(1, 2) && a.caret == TextPos(2, 2), "the selection stays on its characters");
    h.injectKey('z', Mod.ctrl);
    assert(d.text == "ab\t\n    x\n\ty", "one undo step");

    a.hardTabs = false;
    a.select(TextPos(2, 1), TextPos(2, 1));
    h.injectKey(Key.tab);
    assert(d.line(2) == "\t    y", "Tab inserts spaces from the tab stop");
    h.injectKey(Key.tab, Mod.shift);
    assert(d.line(2) == "    y", "and a changed indent into spaces");

    // Indents half a tab wide.
    a.hardTabs = true;
    d.load("\tz\n");
    h.frame();
    a.setTabWidth(8);
    h.frame();
    assert(a.shapes[0].run.caretX(1) == four * 2, "shown wider");
    a.select(TextPos(0, 1), TextPos(0, 1));
    h.injectKey(Key.backspace);
    assert(d.line(0) == "    z" && a.caret == TextPos(0, 4), "half a tab left as spaces");
    h.injectKey(Key.tab);
    assert(d.line(0) == "\tz" && a.caret == TextPos(0, 1), "and joined again");
    h.injectKey(Key.tab);
    assert(d.line(0) == "\t    z");
}

// Brackets with tabSpaces: Enter after an opener indents a level and puts a closer after the caret on its own
// line, and a closer typed after only spaces takes the indent of its opener, skipping strings and comments.
unittest
{
    import dentrite.containers : column;
    import dentrite.host : Host;
    import dentrite.widgets.menu : menuHost;

    Host h = menuHost(400, 300);
    scope (exit)
    {
        h.close();
    }
    /// Mark text in quotes as a string.
    TextSpan[] lex(string l, ref uint state)
    {
        TextSpan[] sp;
        for (size_t i = 0; i < l.length; ++i)
        {
            if (l[i] == '"')
            {
                size_t j = i + 1;
                while (j < l.length && l[j] != '"')
                {
                    ++j;
                }
                sp ~= TextSpan(i, j + 1 < l.length ? j + 1 : l.length, Token.str);
                i = j;
            }
        }
        return sp;
    }
    TextDocument d = new TextDocument("void f() { }");
    TextArea a = textArea(d, tabSpaces: 4, highlighter: &lex);
    h.setRoot(column()(a));
    h.frame();
    h.setFocus(a);

    a.select(TextPos(0, 10), TextPos(0, 10));
    h.injectKey(Key.enter);
    assert(d.text == "void f() {\n    \n}" && a.caret == TextPos(1, 4), "the closer goes below the caret");
    h.injectText("if (x) {");
    h.injectKey(Key.enter);
    assert(d.text == "void f() {\n    if (x) {\n        \n}" && a.caret == TextPos(2, 8), "a level more");
    h.injectText("g(\"{\");");
    h.injectKey(Key.enter);
    h.injectText("}");
    assert(d.text == "void f() {\n    if (x) {\n        g(\"{\");\n    }\n}", "the closer meets its opener");
    h.injectKey('z', Mod.ctrl);
    assert(d.text == "void f() {\n    if (x) {\n        g(\"{\");\n        \n}", "and undoes as one");

    h.injectKey(Key.tab, Mod.shift);
    h.injectText("}");
    assert(d.line(3) == "    }", "already at the opener's indent");
    a.select(TextPos(2, 12), TextPos(2, 12));
    h.injectKey(Key.enter);
    assert(d.line(3) == "        \");", "an opener in a string is text");
    a.select(TextPos(0, 4), TextPos(0, 4));
    h.injectKey(Key.enter);
    assert(d.line(1) == " f() {", "plain Enter keeps the indent");
}

// Line keys with tabSpaces: Alt+Up and Alt+Down move the selected lines, Ctrl+D duplicates them, Ctrl+Shift+K
// deletes them, each one undo step.
unittest
{
    import dentrite.containers : column;
    import dentrite.host : Host;
    import dentrite.widgets.menu : menuHost;

    Host h = menuHost(400, 300);
    scope (exit)
    {
        h.close();
    }
    TextDocument d = new TextDocument("a\nbb\nccc");
    TextArea a = textArea(d, tabSpaces: 4);
    h.setRoot(column()(a));
    h.frame();
    h.setFocus(a);

    a.select(TextPos(0, 1), TextPos(0, 1));
    h.injectKey(Key.down, Mod.alt);
    assert(d.text == "bb\na\nccc" && a.caret == TextPos(1, 1), "down one, the caret with it");
    h.injectKey(Key.down, Mod.alt);
    h.injectKey(Key.down, Mod.alt);
    assert(d.text == "bb\nccc\na" && a.caret == TextPos(2, 1), "stops at the end");
    h.injectKey('z', Mod.ctrl);
    assert(d.text == "bb\na\nccc", "one step undone");

    a.select(TextPos(1, 0), TextPos(2, 0));
    h.injectKey(Key.up, Mod.alt);
    assert(d.text == "a\nbb\nccc" && a.anchor == TextPos(0, 0) && a.caret == TextPos(1, 0),
        "a line the selection only reaches the start of stays");
    h.injectKey(Key.down, Mod.alt);
    h.injectKey(Key.down, Mod.alt);
    assert(d.text == "bb\nccc\na" && a.anchor == TextPos(2, 0) && a.caret == TextPos(2, 1), "the end clamped");
    h.injectKey('z', Mod.ctrl);

    a.select(TextPos(1, 1), TextPos(1, 1));
    h.injectKey('d', Mod.ctrl);
    assert(d.text == "bb\na\na\nccc" && a.caret == TextPos(2, 1), "a copy below, the caret on it");
    h.injectKey('k', Mod.ctrl | Mod.shift);
    assert(d.text == "bb\na\nccc" && a.caret == TextPos(2, 1), "deleted, the column kept on the next line");
    a.select(TextPos(1, 0), TextPos(2, 2));
    h.injectKey('k', Mod.ctrl | Mod.shift);
    assert(d.text == "bb" && a.caret == TextPos(0, 2), "the last lines go with the break before them");
    h.injectKey('z', Mod.ctrl);
    assert(d.text == "bb\na\nccc", "undone at once");
    a.select(TextPos(0, 0), TextPos(2, 3));
    h.injectKey('k', Mod.ctrl | Mod.shift);
    assert(d.text == "" && a.caret == TextPos(0, 0), "everything");

    TextArea p = textArea(new TextDocument("x\ny"));
    h.setRoot(column()(p));
    h.frame();
    h.setFocus(p);
    p.select(TextPos(0, 0), TextPos(0, 0));
    h.injectKey(Key.down, Mod.alt);
    h.injectKey('d', Mod.ctrl);
    assert(p.document.text == "x\ny" && p.caret == TextPos(1, 0), "plain areas only move the caret");
}

// Two areas on one document: an edit in one moves the other's caret, programmatic edits undo, and undo is shared.
unittest
{
    import dentrite.containers : column;
    import dentrite.host : Host;
    import dentrite.signals : effect;
    import dentrite.widgets.menu : menuHost;

    Host h = menuHost(400, 300);
    scope (exit)
    {
        h.close();
    }
    TextDocument d = new TextDocument("one\ntwo");
    TextArea a = textArea(d);
    TextArea b = textArea(d);
    h.setRoot(column()(a, b));
    h.frame();
    size_t line;
    effect(() { line = b.selection.caret.line; });
    b.select(TextPos(1, 3), TextPos(1, 1));
    assert(line == 1, "effects follow the selection");
    h.setFocus(a);
    h.injectText("x\n");
    assert(d.text == "x\none\ntwo" && b.anchor == TextPos(2, 3) && b.caret == TextPos(2, 1), "b follows its line");
    assert(line == 2, "and edits from the other area");
    h.frame();
    assert(b.rows.length == 3 && b.selectedText == "wo");
    d.replace(TextRange(TextPos(0, 0), TextPos(0, 1)), "y");
    assert(d.text == "y\none\ntwo" && a.canUndo && d.revision == 2);
    b.undo();
    assert(d.text == "x\none\ntwo", "the replace undone");
    b.undo();
    assert(d.text == "one\ntwo" && a.caret == TextPos(0, 0), "a's typing undone from b");
    assert(b.caret == TextPos(0, 0), "b shows the selection from before the edit");
    b.redo();
    assert(d.text == "x\none\ntwo" && b.caret == TextPos(1, 0));
}

// Wrapped rows: carets at a wrap, up and down by rows, clicks and drags, and scrolling to the caret.
unittest
{
    import dentrite.containers : CrossAlign, column, sized;
    import dentrite.host : Host;
    import dentrite.signals : signal;
    import dentrite.widgets.menu : menuHost;

    Host h = menuHost(400, 300);
    scope (exit)
    {
        h.close();
    }
    Signal!string v = signal("alpha beta gamma delta epsilon zeta eta theta iota kappa lambda mu nu xi omicron pi"
        ~ "\nshort");
    TextArea a = textArea(v, wrap: true, lineNumbers: true);
    h.setRoot(column(cross: CrossAlign.start)(sized(w: 200, h: 60)(a)));
    h.frame();
    assert(a.rows.length > 3 && a.rows[0].line == 0 && a.rows[$ - 1].line == 1);
    Row r0 = a.rows[0];
    Row r1 = a.rows[1];
    assert(r0.start == 0 && r1.start == r0.end + 1 && v.peek[r0.end] == ' ', "rows break at a space");
    assert(a.rowOf(TextPos(0, r0.end)) == 0 && a.rowOf(TextPos(0, r1.start)) == 1);

    h.setFocus(a);
    h.injectKey(Key.end);
    assert(a.caret == TextPos(0, r0.end), "end of the row, not the line");
    h.injectKey(Key.down);
    assert(a.caret.line == 0 && a.rowOf(a.caret) == 1);
    h.injectKey(Key.end, Mod.ctrl);
    h.frame();
    assert(a.caret == TextPos(1, 5) && a.scrollY > 0, "scrolled to show the caret");
    h.injectKey(Key.home, Mod.ctrl);
    h.frame();
    assert(a.scrollY == 0);

    TextAreaStyle s;
    float lh = h.tree.text.lineHeight(s.font, s.size);
    Rect tr = a.textRect(a.bounds.pos, s);
    Point p0 = Point(tr.x + 1, tr.y + lh / 2);
    Point p1 = Point(tr.x + 1, tr.y + lh * 1.5f);
    h.inject(PointerKind.move, p0);
    h.inject(PointerKind.down, p0);
    h.inject(PointerKind.move, p1);
    h.inject(PointerKind.up, p1);
    assert(a.anchor == TextPos(0, 0) && a.caret == TextPos(0, r1.start), "drag from the first row to the second");
    h.inject(PointerKind.down, p0, 2);
    h.inject(PointerKind.up, p0, 2);
    assert(a.selectedText == "alpha", "a double click selects a word");
    h.injectWheel(p0, 5);
    assert(a.scrollY == 5);
    h.injectWheel(p0, 5, 30);
    assert(a.scrollY == 10, "a diagonal scroll keeps its vertical part");
}

// A last space that does not fit starts an empty row holding the caret, and typing goes on there.
unittest
{
    import dentrite.containers : CrossAlign, column, sized;
    import dentrite.host : Host;
    import dentrite.signals : signal;
    import dentrite.widgets.menu : menuHost;

    Host h = menuHost(400, 300);
    scope (exit)
    {
        h.close();
    }
    TextArea a = textArea(signal(""), wrap: true, variant: "code");
    h.setRoot(column(cross: CrossAlign.start)(sized(w: 120, h: 160)(a)));
    h.setFocus(a);
    h.frame();
    size_t n;
    while (a.rows.length == 1)
    {
        h.injectText("a");
        h.frame();
        ++n;
    }
    h.injectKey(Key.backspace);
    h.frame();
    --n;
    assert(a.rows.length == 1, "a full row");
    h.injectText(" ");
    h.frame();
    assert(a.rows.length == 2 && a.rows[0].end == n);
    assert(a.rows[1].start == n + 1 && a.rows[1].end == n + 1);
    assert(a.rowOf(a.caret) == 1 && a.xOf(a.caret, 1) == 0);
    h.injectKey(Key.up);
    assert(a.caret == TextPos(0, 0));
    h.injectKey(Key.down);
    assert(a.caret == TextPos(0, n + 1));
    h.injectText("b");
    h.frame();
    assert(a.rows.length == 2 && a.rows[1].start == n + 1 && a.rows[1].end == n + 2);
}

// A word wider than the area is cut into rows that share the position at each cut. The caret there shows at the
// start of the next row, at the end of the row above after End, Up or Down past the row end, or a click past it.
unittest
{
    import dentrite.containers : CrossAlign, column, sized;
    import dentrite.host : Host;
    import dentrite.signals : signal;
    import dentrite.widgets.menu : menuHost;

    Host h = menuHost(400, 300);
    scope (exit)
    {
        h.close();
    }
    string word = "abcdefghijklmnopqrstuvwxyzabcdefghijklmnopqrstuvwxyz";
    TextArea a = textArea(signal(word ~ "\nab"), wrap: true, variant: "code");
    h.setRoot(column(cross: CrossAlign.start)(sized(w: 120, h: 160)(a)));
    h.frame();
    assert(a.rows.length > 3 && a.rows[0].line == 0);
    Row r0 = a.rows[0];
    Row r1 = a.rows[1];
    size_t cut = r0.end;
    assert(r0.start == 0 && r1.start == cut && cut > 0, "nothing between the rows");
    assert(a.rowOf(TextPos(0, cut)) == 1, "the start of the next row");

    h.setFocus(a);
    h.injectKey(Key.end);
    assert(a.caret == TextPos(0, cut) && a.rowOf(a.caret) == 0, "End stays on its row");
    h.injectKey(Key.end);
    assert(a.caret == TextPos(0, cut), "again End stays");
    h.injectKey(Key.right);
    h.injectKey(Key.left);
    assert(a.caret == TextPos(0, cut) && a.rowOf(a.caret) == 1, "arrows reach the next row's start");
    h.injectKey(Key.home);
    assert(a.caret == TextPos(0, cut) && a.rowOf(a.caret) == 1, "Home stays on its row");
    h.injectKey(Key.end);
    h.injectKey(Key.up);
    assert(a.caret == TextPos(0, cut) && a.rowOf(a.caret) == 0, "up to the row end, past its last glyph");

    TextAreaStyle s;
    float lh = h.tree.text.lineHeight(FontKind.mono, 12);
    Rect tr = a.textRect(a.bounds.pos, s);
    h.inject(PointerKind.down, Point(tr.x + 1, tr.y + lh * 1.5f));
    h.inject(PointerKind.up, Point(tr.x + 1, tr.y + lh * 1.5f));
    assert(a.caret == TextPos(0, cut) && a.rowOf(a.caret) == 1, "a click at the row start");
    Point past = Point(tr.x + a.xOf(TextPos(0, cut), 0) + 3, tr.y + lh / 2);
    h.inject(PointerKind.down, past);
    h.inject(PointerKind.up, past);
    assert(a.caret == TextPos(0, cut) && a.rowOf(a.caret) == 0, "a click past the row end");
    a.select(TextPos(0, 1), TextPos(0, cut));
    assert(a.rowOf(a.caret) == 1, "a caret set elsewhere goes to the next row");
}

// Without wrapping a long line gets a sideways bar: Shift and the wheel, a horizontal wheel, the thumb and the
// track scroll it, and a wrapped area has none.
unittest
{
    import dentrite.containers : CrossAlign, column, sized;
    import dentrite.host : Host;
    import dentrite.signals : signal;
    import dentrite.widgets.menu : menuHost;

    Host h = menuHost(400, 300);
    scope (exit)
    {
        h.close();
    }
    string longLine = "a long line that is clearly much wider than the text area it is shown in, by a lot";
    TextArea a = textArea(signal("short\n" ~ longLine ~ "\n3\n4\n5\n6\n7"), lineNumbers: true);
    TextArea w = textArea(signal(longLine), wrap: true);
    h.setRoot(column(cross: CrossAlign.start, gap: 10)(sized(w: 200, h: 80)(a), sized(w: 200, h: 80)(w)));
    h.frame();
    TextAreaStyle s;
    ScrollStyle ss;
    Rect th = a.sideThumb(a.bounds.pos, ss, s);
    assert(th.empty == false && th.bottom == a.bounds.bottom - 2 && a.scrollX == 0);
    assert(w.sideThumb(w.bounds.pos, ss, s).empty, "wrapped areas do not scroll sideways");

    Point mid = a.bounds.pos + Point(100, 20);
    h.injectWheel(mid, 30, 0, Mod.shift);
    assert(a.scrollX == 30, "Shift and the wheel");
    h.injectWheel(mid, 0, -10);
    assert(a.scrollX == 20, "a horizontal wheel");

    th = a.sideThumb(a.bounds.pos, ss, s);
    Point grab = Point(th.x + 2, th.y + th.h / 2);
    h.inject(PointerKind.move, mid);
    assert(a.cursor == CursorShape.text);
    h.inject(PointerKind.move, grab);
    assert(a.cursor == CursorShape.arrow, "an arrow over the bar");
    h.inject(PointerKind.down, grab);
    h.inject(PointerKind.move, grab + Point(1000, 0));
    h.inject(PointerKind.up, grab + Point(1000, 0));
    assert(a.scrollX == a.maxScrollX && a.caret == TextPos.init, "dragging the thumb scrolls, not selects");
    th = a.sideThumb(a.bounds.pos, ss, s);
    Point track = Point(a.sideTrack(a.bounds.pos, ss, s)[0] + 1, th.y + 1);
    h.inject(PointerKind.down, track);
    h.inject(PointerKind.up, track);
    h.frame();
    assert(a.scrollX == 0, "a press on the start of the track goes there");
    float[2] st = a.sideTrack(a.bounds.pos, ss, s);
    track.x = st[0] + st[1] / 2;
    h.inject(PointerKind.down, track);
    assert(abs(a.scrollX - a.maxScrollX / 2) < 1, "a press halfway goes halfway");
    h.inject(PointerKind.move, track + Point(1000, 0));
    h.inject(PointerKind.up, track + Point(1000, 0));
    assert(a.scrollX == a.maxScrollX, "and drags on from there");

    Rect vt = a.thumb(a.bounds.pos, ss, s);
    Point low = Point(a.bounds.right - 3, a.bounds.y + 2 + a.track(ss) - 1);
    assert(vt.empty == false && vt.contains(low) == false);
    h.inject(PointerKind.down, low);
    h.inject(PointerKind.up, low);
    h.frame();
    assert(a.scrollY == a.maxScrollY(a.size.h - s.padY * 2), "the vertical track too");
    h.inject(PointerKind.move, Point(a.bounds.right - 3, a.bounds.y + 10));
    assert(a.cursor == CursorShape.arrow, "and over the vertical bar");
    h.inject(PointerKind.move, mid);
    assert(a.cursor == CursorShape.text);

    size_t rows = w.rows.length;
    w.setWrap(false);
    h.frame();
    assert(w.rows.length == 1 && w.maxScrollX > 0, "unwrapped by the setter");
    w.setWrap(true);
    h.frame();
    assert(w.rows.length == rows && w.maxScrollX == 0, "and wrapped again");
    float textW = a.textRect(a.bounds.pos, s).w;
    a.setLineNumbers(false);
    h.frame();
    assert(a.textRect(a.bounds.pos, s).w > textW, "no gutter");
}

// Input method text is shaped into the caret line without editing, and a selection is deleted when it starts.
unittest
{
    import dentrite.containers : column;
    import dentrite.host : Host;
    import dentrite.signals : signal;
    import dentrite.widgets.menu : menuHost;

    Host h = menuHost(400, 300);
    scope (exit)
    {
        h.close();
    }
    Signal!string v = signal("ab\ncd");
    TextArea a = textArea(v);
    h.setRoot(column()(a));
    h.frame();
    h.setFocus(a);
    a.select(TextPos(0, 1), TextPos(1, 1));
    h.frame();
    float before = a.caretRect.x;
    h.injectCompose("ka", 0, 2);
    h.frame();
    assert(v.peek == "ad" && a.caret == TextPos(0, 1), "the selection goes");
    assert(a.shownLine(0) == "akad" && a.lines[0] == "ad" && a.caretRect.x > before);
    Point inText = a.bounds.pos + Point(20, 10);
    h.inject(PointerKind.down, inText);
    h.inject(PointerKind.up, inText);
    assert(a.caret == TextPos(0, 1), "presses wait for the commit");
    h.injectText("か");
    assert(v.peek == "aかd" && a.caret == TextPos(0, 4) && a.composing is null);
    h.frame();
    assert(a.shownLine(0) == "aかd");
}

// A touch swipe scrolls a text area without moving the caret or focusing it, a tap places the caret.
unittest
{
    import core.time : MonoTime, msecs;
    import dentrite.containers : CrossAlign, column, sized;
    import dentrite.host : Host;
    import dentrite.signals : signal;
    import dentrite.widgets.menu : menuHost;

    Host h = menuHost(400, 300);
    scope (exit)
    {
        h.close();
    }
    Signal!string v = signal("1\n2\n3\n4\n5\n6\n7\n8\n9\n10\n11\n12");
    TextArea a = textArea(v);
    h.setRoot(column(cross: CrossAlign.start)(sized(w: 200, h: 60)(a)));
    h.frame();
    MonoTime t = MonoTime.currTime;
    int ms;
    void touch(PointerKind k, float y)
    {
        ms += 200;
        h.inject(k, Point(a.bounds.x + 50, a.bounds.y + y), 1, 1, 0, PointerSource.touch, t + ms.msecs);
    }

    touch(PointerKind.down, 50);
    touch(PointerKind.move, 40);
    touch(PointerKind.move, 20);
    touch(PointerKind.up, 20);
    assert(a.scrollY == 22 && a.caret == TextPos.init && h.focused is null);
    touch(PointerKind.down, 10);
    touch(PointerKind.up, 10);
    assert(h.focused is a && a.caret.line > 0, "a tap places the caret on a scrolled line");
}

// A drag selection held past the view keeps scrolling without moves, up, down and sideways, and stops at the end of
// the text, back inside the view and on release.
unittest
{
    import dentrite.containers : CrossAlign, column, sized;
    import dentrite.host : Host;
    import dentrite.signals : signal;
    import dentrite.theme : Theme;
    import dentrite.widgets.menu : menuHost;
    import std.array : replicate;

    Host h = menuHost(400, 300);
    scope (exit)
    {
        h.close();
    }
    h.tree.theme = new Theme("[textarea]\ndragScroll = 0\n", "test");
    TextArea a = textArea(signal("line\n".replicate(39) ~ "x".replicate(200)));
    h.setRoot(column(cross: CrossAlign.start)(sized(w: 200, h: 100)(a)));
    h.frame();
    /// Draws `n` frames.
    void frames(int n)
    {
        foreach (int i; 0 .. n)
        {
            h.frame();
        }
    }

    Point inside = a.bounds.pos + Point(20, 40);
    h.inject(PointerKind.move, inside);
    h.inject(PointerKind.down, inside);
    TextPos from = a.anchor;
    h.inject(PointerKind.move, Point(inside.x, a.bounds.bottom + 5));
    size_t first = a.caret.line;
    frames(3);
    assert(a.caret.line > first && a.scrollY > 0 && a.anchor == from, "held still it goes on");
    h.inject(PointerKind.move, inside);
    h.frame();
    TextPos rest = a.caret;
    frames(3);
    assert(a.caret == rest && h.tree.hasCall(a) == false, "back inside it stops");

    h.inject(PointerKind.move, Point(a.bounds.right + 20, a.bounds.bottom + 5));
    frames(200);
    assert(a.caret == TextPos(39, 200) && a.scrollX > 0 && h.tree.hasCall(a) == false, "down and right to the end");
    h.inject(PointerKind.move, a.bounds.pos - Point(20, 20));
    frames(200);
    assert(a.caret == TextPos.init && a.scrollX == 0 && a.scrollY == 0 && h.tree.hasCall(a) == false,
        "and back to the start");

    a.select(TextPos(39, 20), TextPos(39, 20));
    h.frame();
    TextAreaStyle s = a.style();
    Rect view = a.textRect(a.bounds.pos, s);
    h.inject(PointerKind.move, Point(view.right + 1, view.bottom - 15));
    frames(200);
    assert(a.caret == TextPos(39, 200) && a.scrollX > 0, "a pixel past the side is enough");
    h.inject(PointerKind.move, a.bounds.pos - Point(20, 20));
    frames(200);

    h.inject(PointerKind.move, Point(inside.x, a.bounds.bottom + 5));
    assert(h.tree.hasCall(a));
    h.inject(PointerKind.up, Point(inside.x, a.bounds.bottom + 5));
    assert(h.tree.hasCall(a) == false);
    rest = a.caret;
    frames(3);
    assert(a.caret == rest, "the release stops it");
}

// A touch handle held past the view scrolls to the end it moves, and stays held as the text goes by.
unittest
{
    import dentrite.containers : CrossAlign, column, sized;
    import dentrite.host : Host;
    import dentrite.overlay : Stage;
    import dentrite.signals : signal;
    import dentrite.theme : Theme;
    import dentrite.widgets.menu : menuHost;
    import std.array : replicate;

    Host h = menuHost(400, 300);
    scope (exit)
    {
        h.close();
    }
    h.tree.theme = new Theme("[textarea]\ndragScroll = 0\n", "test");
    TextArea a = textArea(signal("line\n".replicate(39) ~ "line"));
    h.setRoot(column(cross: CrossAlign.start)(sized(w: 200, h: 100)(a)));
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
    /// Drags handle `i` to window y `y` and draws frames there.
    void hold(size_t i, float y)
    {
        Rect k = stage.popups[i].bounds;
        Point grab = Point(k.x + k.w / 2, k.y + k.h / 2);
        touch(PointerKind.down, grab);
        touch(PointerKind.move, Point(grab.x, y));
        foreach (int n; 0 .. 100)
        {
            h.frame();
        }
    }

    Point word = a.bounds.pos + Point(15, 40);
    touch(PointerKind.down, word, 2);
    touch(PointerKind.up, word, 2);
    h.frame();
    h.frame();
    assert(a.handlesShown && stage.popups.length == 2);
    TextPos from = a.anchor;

    hold(1, a.bounds.bottom + 60);
    assert(a.caret.line == 39 && a.anchor == from && h.tree.hasCall(a) == false, "caret end to the last line");
    touch(PointerKind.up, Point(20, a.bounds.bottom + 60));
    h.frame();
    assert(a.handlesShown && stage.popups.length == 1, "the anchor end is out of view");

    a.select(TextPos(39, 0), TextPos(39, 4));
    a.showHandles();
    h.frame();
    h.frame();
    assert(stage.popups.length == 2 && stage.popups[1].bounds.x < stage.popups[0].bounds.x, "the anchor knob is last");
    hold(1, a.bounds.y - 30);
    assert(a.anchor.line == 0 && a.caret == TextPos(39, 4) && a.scrollY == 0, "anchor end to the first line");
    assert(a.handleHeld && stage.popups.length == 2, "still held, the other popup only hides");
    touch(PointerKind.move, Point(20, a.bounds.bottom + 60));
    assert(h.tree.hasCall(a));
    touch(PointerKind.up, Point(20, a.bounds.bottom + 60));
    assert(h.tree.hasCall(a) == false, "the release stops it");
    h.frame();
    h.frame();
    assert(a.handlesShown && stage.popups.length == 1, "and closes the popup of the end out of view");
}

// Word selection takes the word holding the character at a byte, or ending there, else the run of other
// characters.
unittest
{
    assert(wordAt("std.algorithm : filter", 16) == [16, 22]);
    assert(wordAt("std.algorithm : filter", 13) == [4, 13]);
    assert(wordAt("std.algorithm : filter", 14) == [13, 16]);
    assert(wordAt("", 0) == [0, 0]);
    assert(wordAt("int my_var_2;", 6) == [4, 12]);
    assert(wordStart("_foo_bar", 8) == 0 && wordEnd("_foo_bar", 0) == 8);
}

// Switching the variant shapes the lines again in the new font.
unittest
{
    import dentrite.containers : column;
    import dentrite.host : Host;
    import dentrite.signals : signal;
    import dentrite.widgets.menu : menuHost;

    Host h = menuHost(400, 300);
    scope (exit)
    {
        h.close();
    }
    TextArea a = textArea(signal("iiii"));
    h.setRoot(column()(a));
    h.frame();
    float ui = a.shapes[0].run.width;
    a.setVariant("code");
    h.frame();
    assert(a.variant == "code" && a.shapes[0].run.width > ui, "mono i is wider");
}

// Spans split a row into text commands by color, marks follow edits and underline by severity, and their messages
// show as the tooltip over them.
unittest
{
    import dentrite.containers : column;
    import dentrite.draw : DrawCmd, DrawList, Op;
    import dentrite.host : Host;
    import dentrite.widgets.menu : menuHost;

    Host h = menuHost(400, 300);
    scope (exit)
    {
        h.close();
    }
    // `let` is a keyword, digits are numbers.
    TextSpan[] lex(string l, ref uint state)
    {
        TextSpan[] o;
        if (l.length >= 3 && l[0 .. 3] == "let")
        {
            o ~= TextSpan(0, 3, Token.keyword);
        }
        foreach (size_t i, char c; l)
        {
            if (c >= '0' && c <= '9')
            {
                o ~= TextSpan(i, i + 1, Token.number);
            }
        }
        return o;
    }

    TextDocument d = new TextDocument("let a = 12;\nb");
    TextArea a = textArea(d, highlighter: &lex);
    h.setRoot(column()(a));
    h.frame();
    TextAreaStyle s;
    DrawList list;
    PaintContext ctx = PaintContext(&list, Rect(0, 0, 400, 300), h.tree);
    a.paint(ctx, a.bounds.pos);
    DrawCmd[] texts;
    foreach (ref DrawCmd c; list.cmds)
    {
        if (c.op == Op.text)
        {
            texts ~= c;
        }
    }
    assert(texts.length == 5, "let, a =, 12, ; and the second line");
    assert(texts[0].fill == s.keyword && texts[1].fill == s.text && texts[2].fill == s.number);
    assert(texts[2].first == 8 && texts[2].last == 10);
    assert(texts[2].shift == 0 && texts[2].origin == texts[0].origin, "each piece where it was on the row");

    d.setMarks([TextMark(TextRange(TextPos(0, 4), TextPos(0, 5)), Severity.error, "undefined a"),
        TextMark(TextRange(TextPos(0, 4), TextPos(0, 11)), Severity.hint, "unused"),
        TextMark(TextRange(TextPos(1, 1), TextPos(1, 1)), Severity.warning, "missing ;")]);
    h.frame();
    d.replace(TextRange(TextPos(0, 0), TextPos(0, 0)), "  ");
    h.frame();
    list.clear();
    a.paint(ctx, a.bounds.pos);
    size_t waves;
    foreach (ref DrawCmd c; list.cmds)
    {
        waves += c.op == Op.polyline;
    }
    assert(waves == 2, "the error and the point warning at the line end");
    float lh = a.lineHeight();
    Rect tr = a.textRect(a.bounds.pos, s);
    Point onA = Point(tr.x + (a.xOf(TextPos(0, 6), 0) + a.xOf(TextPos(0, 7), 0)) / 2, tr.y + lh / 2);
    assert(a.tooltipAt(onA) == "undefined a\nunused", "worst first, after the edit moved them");
    assert(a.tooltipAt(Point(tr.x + a.xOf(TextPos(0, 10), 0) + 1, onA.y)) == "unused");
    assert(a.tooltipAt(Point(tr.x + a.xOf(TextPos(1, 1), 1) + 2, tr.y + lh * 1.5f)) == "missing ;");
    assert(a.tooltipAt(Point(tr.x + 1, onA.y)) is null);
}

// F8 and Shift+F8 step through the marks, around at the ends, and show the messages under the caret once it scrolled
// into view, whatever is under a resting pointer. The tooltip goes away with the next key or with the mark.
unittest
{
    import dentrite.containers : column, sized;
    import dentrite.host : Host;
    import dentrite.widgets.menu : menuHost;

    Host h = menuHost(400, 300);
    scope (exit)
    {
        h.close();
    }
    TextDocument d = new TextDocument("one two\n" ~ "x\n".replicate(60) ~ "last");
    TextArea a = textArea(d);
    h.setRoot(column()(sized(h: 100)(a)));
    h.frame();

    /// Presses `key` and runs the frame that scrolls and the one that shows the tooltip.
    void press(uint key, ubyte mods = 0)
    {
        h.injectKey(key, mods);
        h.frame();
        h.frame();
    }

    h.setFocus(a);
    press(Key.f8);
    assert(a.caret == TextPos(0, 0) && h.tooltips.shown == false, "no marks");
    TextMark two = TextMark(TextRange(TextPos(0, 4), TextPos(0, 7)), Severity.hint, "unused");
    TextMark worse = TextMark(two.range, Severity.error, "undefined two");
    TextMark last = TextMark(TextRange(TextPos(61, 4), TextPos(61, 4)), Severity.warning, "missing ;");
    TextMark[] others;
    foreach (size_t i; 1 .. 61)
    {
        others ~= TextMark(TextRange(TextPos(i, 0), TextPos(i, 1)), Severity.info, "resting");
    }
    d.setMarks([two, worse, last]);
    press(Key.f8);
    assert(a.caret == TextPos(0, 4) && a.anchor == a.caret);
    assert(h.tooltips.text == "undefined two\nunused", "worst first, both at once");
    Rect c = a.caretRect;
    assert(abs(h.tooltips.bounds.y - c.bottom) < 1 && abs(h.tooltips.bounds.x - c.x) < 1, "under the caret");
    press(Key.f8);
    assert(a.caret == TextPos(61, 4) && h.tooltips.text == "missing ;", "a point mark at the text end");
    c = a.caretRect;
    assert(c.bottom <= a.bounds.bottom, "scrolled into view");
    assert(abs(h.tooltips.bounds.y - c.bottom) < 1 || abs(h.tooltips.bounds.bottom - c.y) < 1, "beside it there");
    press(Key.f8);
    assert(a.caret == TextPos(0, 4), "around the end");
    press(Key.f8, Mod.shift);
    assert(a.caret == TextPos(61, 4), "around the start");
    press(Key.left);
    assert(h.tooltips.shown == false, "a key hides it");
    press(Key.f8, Mod.shift);
    assert(a.caret == TextPos(0, 4) && h.tooltips.shown);
    d.setMarks([last]);
    h.frame();
    assert(h.tooltips.shown == false, "gone with the mark, with the pointer outside too");

    TextAreaStyle s;
    Rect tr = a.textRect(a.bounds.pos, s);
    Point rest = Point(tr.x + 2, tr.y + tr.h / 2);
    h.inject(PointerKind.move, rest);
    d.setMarks([two] ~ others ~ last);
    a.select(TextPos(0, 4), TextPos(0, 4));
    h.frame();
    assert(a.nextMark(true) && a.caret == TextPos(61, 4));
    foreach (int i; 0 .. 4)
    {
        h.frame();
    }
    assert(a.tooltipAt(rest) == "resting", "the pointer is over another mark now");
    assert(h.tooltips.text == "missing ;", "the caret's tooltip stays");
    a.setEnabled(false);
    assert(a.nextMark() == false);
}

// The app's own F8 wins, on the focus path or in the window, and a text area in a dialog still gets the key.
unittest
{
    import dentrite.command : command, shortcuts;
    import dentrite.containers : column;
    import dentrite.host : Host;
    import dentrite.widgets.dialog : Dialog, dialog;
    import dentrite.widgets.menu : menu, menuBar, menuHost, menuItem;

    Host h = menuHost(400, 300);
    scope (exit)
    {
        h.close();
    }
    TextDocument d = new TextDocument("one two");
    d.setMarks([TextMark(TextRange(TextPos(0, 4), TextPos(0, 7)), Severity.error, "undefined two")]);
    int steps;
    TextArea a = textArea(d);
    h.setRoot(shortcuts([command("Step out", () { ++steps; }, keys: "F8")])(a));
    h.frame();
    h.setFocus(a);
    h.injectKey(Key.f8);
    assert(steps == 1 && a.caret == TextPos(0, 0), "around the text area");
    TextArea b = textArea(d);
    h.setRoot(column()(menuBar(menu("&Debug")(menuItem("Step out", () { ++steps; }, keys: "F8"))), b));
    h.frame();
    h.setFocus(b);
    h.injectKey(Key.f8);
    assert(steps == 2 && b.caret == TextPos(0, 0), "in the menu bar");
    TextArea inside = textArea(d);
    Dialog box = dialog("Settings")(inside);
    box.open(h);
    h.frame();
    h.setFocus(inside);
    h.injectKey(Key.f8);
    assert(steps == 2 && inside.caret == TextPos(0, 4) && b.caret == TextPos(0, 0));
}

// Screen readers get the marks at the caret as the description, with their severity and place, in words an app can
// change. Away from marks it is the tooltip again.
unittest
{
    import dentrite.host : Host;
    import dentrite.widgets.menu : menuHost;

    Host h = menuHost(400, 300);
    scope (exit)
    {
        h.close();
    }
    TextDocument d = new TextDocument("one two\nend");
    TextArea a = textArea(d, tooltip: "Script to run", accessName: "Script");
    h.setRoot(a);
    h.setFocus(a);

    /// Description of the text area after a frame.
    string said()
    {
        h.frame();
        return h.find(Role.multilineTextInput, "Script").info.description;
    }

    d.setMarks([TextMark(TextRange(TextPos(0, 4), TextPos(0, 7)), Severity.hint, "unused"),
        TextMark(TextRange(TextPos(0, 4), TextPos(0, 5)), Severity.error, "undefined two"),
        TextMark(TextRange(TextPos(1, 0), TextPos(1, 3)), Severity.warning)]);
    assert(said == "Script to run");
    h.injectKey(Key.f8);
    assert(said == "Error: undefined two\nHint: unused\n1 of 3");
    h.injectKey(Key.right);
    assert(said == "Hint: unused\n1 of 3", "past the error, by any move");
    a.markWords.warning = "Attention";
    a.markWords.place = "%1 sur %2";
    h.injectKey(Key.f8);
    assert(said == "Attention\n3 sur 3", "no message");
    h.injectKey(Key.end);
    assert(said == "Script to run", "after the mark");
}

// Rows of different heights: painting, clicks, the caret box, scrolling to the caret, paging and the total height.
unittest
{
    import dentrite.containers : CrossAlign, column, sized;
    import dentrite.draw : DrawCmd, DrawList, Op;
    import dentrite.host : Host;
    import dentrite.signals : signal;
    import dentrite.widgets.menu : menuHost;

    Host h = menuHost(400, 300);
    scope (exit)
    {
        h.close();
    }
    TextArea a = textArea(signal("0\n1\n2\n3\n4\n5\n6\n7\n8\n9"));
    TextAreaStyle s;
    h.setRoot(column(cross: CrossAlign.start)(sized(w: 200, h: 100 + s.padY * 2)(a)));
    h.frame();
    foreach (size_t i, ref Row row; a.rows)
    {
        row.h = i == 1 ? 50 : i == 7 ? 150 : 20;
        row.asc = row.h - 5;
    }
    a.placeRows();
    assert(a.rows[1].y == 20 && a.rows[2].y == 70 && a.rowsHeight == 360 && a.maxScrollY(100) == 260);
    assert(a.rowAt(-5) == 0 && a.rowAt(19) == 0 && a.rowAt(20) == 1 && a.rowAt(69) == 1 && a.rowAt(70) == 2);
    assert(a.rowAt(1000) == 9);

    h.setFocus(a);
    Rect tr = a.textRect(a.bounds.pos, s);
    Point low = Point(tr.x + 1, tr.y + 65);
    h.inject(PointerKind.down, low);
    h.inject(PointerKind.up, low);
    assert(a.caret == TextPos(1, 0), "a click low on the tall row");
    Rect cr = a.caretRect;
    assert(cr.y == tr.y + 20 && cr.h == 50, "the caret is as tall as its row");

    DrawList list;
    PaintContext ctx = PaintContext(&list, Rect(0, 0, 400, 300), h.tree);
    a.paint(ctx, a.bounds.pos);
    float[] baselines;
    foreach (ref DrawCmd c; list.cmds)
    {
        if (c.op == Op.text)
        {
            baselines ~= c.origin.y - tr.y;
        }
    }
    assert(baselines[0 .. 3] == [15, 65, 85], "each row on its own baseline");

    h.injectKey(Key.pageDown);
    h.frame();
    assert(a.caret.line == 3 && a.scrollY == 70, "a page is the rows that fit, less one");
    h.injectKey(Key.pageUp);
    h.frame();
    assert(a.caret.line == 1 && a.scrollY == 0, "and back");
    a.select(TextPos(6, 0), TextPos(6, 0));
    h.frame();
    assert(a.scrollY == 70, "scrolled until the row's bottom shows");
    h.injectKey(Key.down);
    h.frame();
    assert(a.scrollY == a.rows[7].y, "a row taller than the view shows its top");
    h.injectKey(Key.pageDown);
    assert(a.caret.line == 8, "paging moves past it");
}

// Named span styles: backgrounds under the selection and the text, one for touching spans, one per wrapped row,
// colors from the theme over the token's, and none while disabled.
unittest
{
    import dentrite.containers : CrossAlign, column, sized;
    import dentrite.draw : DrawCmd, DrawList, Op;
    import dentrite.host : Host;
    import dentrite.theme : Theme, Variants;
    import dentrite.widgets.menu : menuHost;

    Host h = menuHost(400, 300);
    scope (exit)
    {
        h.close();
    }
    Theme theme = new Theme("[span.code]\nfill = #010203\n[span.tag]\ntext = #040506\n", "t.theme");
    theme.check!(SpanStyle, Variants!(SpanStyle, "tag"))();
    h.tree.theme = theme;
    h.tree.restyle();

    /// `ab` as touching code spans, `cd` as a tag, all of a line starting with x as code.
    TextSpan[] lex(string l, ref uint state)
    {
        if (l[0] == 'x')
        {
            return [TextSpan(0, l.length, Token.plain, "code")];
        }
        return [TextSpan(0, 1, Token.keyword, "code"), TextSpan(1, 2, Token.str, "code"),
            TextSpan(3, 5, Token.keyword, "tag")];
    }

    TextArea a = textArea(new TextDocument("ab cd ef\nxxxx xxxx xxxx xxxx xxxx xxxx"), wrap: true, highlighter: &lex);
    h.setRoot(column(cross: CrossAlign.start)(sized(w: 100, h: 200)(a)));
    h.frame();
    h.setFocus(a);
    a.select(TextPos(0, 0), TextPos(0, 8));
    h.frame();

    TextAreaStyle s;
    Color code = Color(1, 2, 3, 0xff);
    DrawList list;
    PaintContext ctx = PaintContext(&list, Rect(0, 0, 400, 300), h.tree);
    /// Commands of a fresh paint.
    DrawCmd[] painted()
    {
        list.clear();
        a.paint(ctx, a.bounds.pos);
        return list.cmds;
    }

    size_t[] fills;
    size_t selected;
    DrawCmd[] texts;
    DrawCmd[] cmds = painted();
    foreach (size_t i, ref DrawCmd c; cmds)
    {
        if (c.op == Op.text)
        {
            texts ~= c;
        }
        else if (c.op == Op.rect && c.fill == code)
        {
            fills ~= i;
        }
        else if (c.op == Op.rect && c.fill == s.selection)
        {
            selected = i;
        }
    }
    assert(a.rows.length > 2 && fills.length == a.rows.length, "one for the touching spans, one per wrapped row");
    assert(selected > fills[0], "the selection covers the background");
    assert(cmds[fills[0]].r.w == round(a.xOf(TextPos(0, 2), 0)) && cmds[fills[0]].r.h == a.rows[0].h);
    assert(texts[0].fill == s.keyword && texts[1].fill == s.str, "no text color keeps the token's");
    assert(texts[3].fill == Color(4, 5, 6, 0xff), "the style's color over the token's");

    float fillW = cmds[fills[0]].r.w;
    a.select(TextPos(0, 2), TextPos(0, 2));
    a.compose("zz", 0, 2);
    h.frame();
    foreach (ref DrawCmd c; painted())
    {
        if (c.op == Op.rect && c.fill == code)
        {
            assert(c.r.w == fillW, "input method text after the span stays out");
            break;
        }
    }
    a.compose(null, 0, 0);
    a.setEnabled(false);
    h.frame();
    foreach (ref DrawCmd c; painted())
    {
        assert(c.op != Op.rect || c.fill != code, "none while disabled");
    }
}

// Fonts from line and span styles: rows as tall as their text, one baseline, wrapping by the real widths, carets
// and clicks across sizes, line backgrounds and lines through text. New spans shape only the lines they change.
unittest
{
    import dentrite.containers : CrossAlign, column, sized;
    import dentrite.draw : DrawCmd, DrawList, Op;
    import dentrite.host : Host;
    import dentrite.theme : Theme, Variants;
    import dentrite.widgets.menu : menuHost;

    Host h = menuHost(400, 300);
    scope (exit)
    {
        h.close();
    }
    Theme theme = new Theme("[span.heading1]\nscale = 2\n[span.codeBlock]\nfill = #010203\n[span.small]\nscale = 0.5\n"
        ~ "underline = true\n", "t.theme");
    theme.check!(SpanStyle, Variants!(SpanStyle, "small"))();
    h.tree.theme = theme;
    h.tree.restyle();

    bool headings = true;
    /// Lines starting with # as headings, with |, or empty, as code, and `s` as small, `i` as italic.
    TextSpan[] lex(string l, ref uint state)
    {
        TextSpan[] o;
        if (l.length == 0 || l[0] == '|')
        {
            o ~= TextSpan.wholeLine("codeBlock");
        }
        else if (l[0] == '#' && headings)
        {
            o ~= TextSpan.wholeLine("heading1");
        }
        foreach (size_t i, char c; l)
        {
            if (c == 's' || c == 'i')
            {
                o ~= TextSpan(i, i + 1, Token.plain, c == 's' ? "small" : "emphasis");
            }
        }
        return o;
    }

    TextArea a = textArea(new TextDocument("#as\nab ii ab\n|c\n\nend"), highlighter: &lex);
    h.setRoot(column(cross: CrossAlign.start)(sized(w: 200, h: 200)(a)));
    h.frame();
    TextAreaStyle s;
    TextSystem t = h.tree.text;
    assert(a.rows[0].h == t.lineHeight(FontKind.uiStrong, s.size * 2) && a.rows[1].y == a.rows[0].h + 4);
    assert(a.rows[0].asc == t.ascent(FontKind.uiStrong, s.size * 2));
    assert(a.rows[1].h == t.lineHeight(s.font, s.size), "an italic word does not change the height");
    assert(a.rows[3].h == t.lineHeight(FontKind.mono, s.size), "an empty line takes its style");
    SizedFont[] faces = a.shapes[0].run.faces;
    assert(a.shapes[0].run.font is t.font(FontKind.uiStrong, s.size * 2));
    assert(faces[2] is t.font(FontKind.uiStrong, s.size), "strong from the line, half its size");
    assert(a.shapes[1].run.faces[3] is t.font(t.faceOf(FontKind.ui, false, true), s.size));

    h.setFocus(a);
    Rect tr = a.textRect(a.bounds.pos, s);
    Point onS = Point(tr.x + a.xOf(TextPos(0, 3), 0) - 1, tr.y + 5);
    h.inject(PointerKind.down, onS);
    h.inject(PointerKind.up, onS);
    assert(a.caret == TextPos(0, 3), "a click by the real widths");
    assert(a.caretRect.h == a.rows[0].h);

    DrawList list;
    PaintContext ctx = PaintContext(&list, Rect(0, 0, 400, 300), h.tree);
    /// Commands of a fresh paint.
    DrawCmd[] painted()
    {
        list.clear();
        a.paint(ctx, a.bounds.pos);
        return list.cmds;
    }

    DrawCmd[] blocks;
    DrawCmd[] lines;
    DrawCmd[] texts;
    foreach (ref DrawCmd c; painted())
    {
        if (c.op == Op.text)
        {
            texts ~= c;
        }
        else if (c.op == Op.rect && c.fill == Color(1, 2, 3, 0xff))
        {
            blocks ~= c;
        }
        else if (c.op == Op.rect && c.fill == s.text)
        {
            lines ~= c;
        }
    }
    assert(blocks.length == 1 && blocks[0].r.w > tr.w, "one background for the block, past the text on both sides");
    assert(blocks[0].r.y == tr.y + a.rows[2].y && blocks[0].r.h == a.rows[2].h + a.rows[3].h);
    assert(texts[0].origin.y == texts[1].origin.y, "sizes share the baseline");
    assert(lines.length == 1 && lines[0].r.y > texts[1].origin.y, "underlined");
    assert(lines[0].r.x == round(tr.x + a.xOf(TextPos(0, 2), 0)));

    ShapedRun kept = a.shapes[1].run;
    ShapedRun big = a.shapes[0].run;
    headings = false;
    a.document.rehighlight();
    h.frame();
    assert(a.rows[0].h == t.lineHeight(s.font, s.size), "laid out again");
    assert(a.shapes[1].run is kept && a.shapes[0].run !is big);

    a.setWrap(true);
    a.document.load("ab ab ab ab ab ab ab ab ab ab ab ab ab ab ab ab");
    h.frame();
    size_t plainRows = a.rows.length;
    headings = true;
    a.document.replace(TextRange(TextPos(0, 0), TextPos(0, 0)), "#");
    h.frame();
    assert(a.rows.length > plainRows, "a heading wraps sooner");
    a.select(TextPos(0, 1), TextPos(0, 1));
    a.compose("zz", 0, 2);
    h.frame();
    assert(a.shapes[0].run.text[0 .. 5] == "#zzab" && a.shapes[0].run.font.px == s.size * 2);
}

// Space around blocks of whole lines: none over the first or inside a block, the larger one between two, covered by
// a selection running through it, and clicks in it reach the row above.
unittest
{
    import dentrite.containers : CrossAlign, column, sized;
    import dentrite.draw : DrawCmd, DrawList, Op;
    import dentrite.host : Host;
    import dentrite.theme : Theme;
    import dentrite.widgets.menu : menuHost;

    Host h = menuHost(400, 400);
    scope (exit)
    {
        h.close();
    }
    h.tree.theme = new Theme("[span.heading1]\nabove = 20\nbelow = 6\n[span.codeBlock]\nabove = 9\nbelow = 5\n"
        ~ "fill = #010203\n", "t.theme");
    h.tree.restyle();
    /// Lines starting with # as headings, with | as code.
    TextSpan[] lex(string l, ref uint state)
    {
        return l[0] == '#' ? [TextSpan.wholeLine("heading1")] : l[0] == '|' ? [TextSpan.wholeLine("codeBlock")] : null;
    }

    TextArea a = textArea(new TextDocument("#a\n|b\n|c\nd\n#e e e e e e e e e e e e e e\nf"), wrap: true,
        highlighter: &lex);
    h.setRoot(column(cross: CrossAlign.start)(sized(w: 120, h: 300)(a)));
    h.frame();
    size_t e = a.firstRow[4];
    size_t f = a.firstRow[5];
    assert(a.rows[0].y == 0 && a.rows[1].gap == 9, "the larger of 6 and 9");
    assert(a.rows[1].y == a.rows[0].bottom + 9 && a.rows[2].y == a.rows[1].bottom, "none inside a block");
    assert(a.rows[3].gap == 5 && a.rows[e].gap == 20 && a.rows[f].gap == 6);
    assert(f > e + 1 && a.rows[e + 1].gap == 0, "none between the rows of a line");
    assert(a.rowsHeight == a.rows[f].bottom && a.rowAt(a.rows[e].y - 1) == e - 1);

    h.setFocus(a);
    a.select(TextPos(0, 0), TextPos(3, 1));
    h.frame();
    TextAreaStyle s;
    Rect tr = a.textRect(a.bounds.pos, s);
    DrawList list;
    PaintContext ctx = PaintContext(&list, Rect(0, 0, 400, 400), h.tree);
    a.paint(ctx, a.bounds.pos);
    float y = tr.y;
    size_t blocks;
    foreach (ref DrawCmd c; list.cmds)
    {
        if (c.op == Op.rect && c.fill == s.selection)
        {
            assert(c.r.y == y, "no stripes");
            y = c.r.bottom;
        }
        else if (c.op == Op.rect && c.fill == Color(1, 2, 3, 0xff))
        {
            ++blocks;
            assert(c.r.y == tr.y + a.rows[1].y && c.r.bottom == tr.y + a.rows[2].bottom, "the space stays outside");
        }
    }
    assert(blocks == 1 && y == tr.y + a.rows[3].bottom);

    h.injectKey(Key.end);
    h.injectKey(Key.down);
    assert(a.caret.line == 4, "over the gap in one step");
}

// An edit cuts only the lines it touched, and the rows come out as if all were made again.
unittest
{
    import dentrite.containers : CrossAlign, column, sized;
    import dentrite.host : Host;
    import dentrite.widgets.menu : menuHost;

    Host h = menuHost(400, 400);
    scope (exit)
    {
        h.close();
    }
    /// Lines starting with # as headings, with ` as code down to the next one, x as strong.
    TextSpan[] lex(string l, ref uint code)
    {
        bool fence = l.length > 0 && l[0] == '`';
        bool inside = fence || code == 1;
        code = fence ? 1 - code : code;
        if (inside)
        {
            return [TextSpan.wholeLine("codeBlock")];
        }
        TextSpan[] o;
        if (l.length > 0 && l[0] == '#')
        {
            o ~= TextSpan.wholeLine("heading1");
        }
        foreach (size_t i, char c; l)
        {
            if (c == 'x')
            {
                o ~= TextSpan(i, i + 1, Token.plain, "strong");
            }
        }
        return o;
    }

    TextArea a = textArea(new TextDocument("# a b c d e f g h i j k l m n\nx y z x y z x y z x y z x y z x y z\n\n"
        ~ "some words that wrap around a few times\nlast"), wrap: true, highlighter: &lex);
    h.setRoot(column(cross: CrossAlign.start)(sized(w: 120, h: 300)(a)));
    h.frame();
    /// Lays out, and compares the rows with ones made from nothing.
    void check(string what)
    {
        h.frame();
        Row[] kept = a.rows.dup;
        size_t[] firsts = a.firstRow.dup;
        float wide = a.widest;
        a.linesChanged();
        h.frame();
        assert(kept == a.rows && firsts == a.firstRow && wide == a.widest, what);
    }

    Row[] cut = a.shapes[3].cut;
    assert(cut.length > 1);
    a.document.replace(TextRange(TextPos(1, 0), TextPos(1, 0)), "new\nlines ");
    h.frame();
    assert(a.shapes[4].cut is cut && a.rows[a.firstRow[4]].line == 4, "kept, on its new line");
    check("lines added");
    a.document.replace(TextRange(TextPos(0, 0), TextPos(0, 2)), "");
    check("no heading above");
    a.document.replace(TextRange(TextPos(1, 0), TextPos(1, 0)), "`");
    check("code down to the end");
    a.document.undo();
    check("and back");
    a.document.replace(TextRange(TextPos(0, 3), TextPos(3, 0)), "");
    check("lines joined");
    a.select(TextPos(0, 2), TextPos(0, 2));
    a.compose("composed text", 0, 2);
    check("input method text");
    a.compose(null, 0, 0);
    check("and without");
    a.setWrap(false);
    check("unwrapped");
    a.setWrap(true);
    check("wrapped");
}

// Selected text moves by dragging it across lines and undoes as one step. Ctrl copies, a click puts the caret there,
// Escape and a release outside change nothing, an edit meanwhile shifts the drop, and a read-only area selects.
unittest
{
    import dentrite.containers : column, sized;
    import dentrite.host : Host;
    import dentrite.signals : signal;
    import dentrite.widgets.menu : menuHost;

    Host h = menuHost(400, 300);
    scope (exit)
    {
        h.close();
    }
    Signal!string v = signal("alpha\nbeta\ngamma");
    TextArea a = textArea(v, lineNumbers: true);
    h.setRoot(column()(sized(w: 300, h: 120)(a)));
    h.frame();
    h.setFocus(a);
    /// Window point of byte `col` of line `line`, `dx` to the right.
    Point at(size_t line, size_t col, float dx = 0)
    {
        Rect r = a.boxOf(TextPos(line, col));
        return Point(r.x + dx, r.y + r.h / 2);
    }
    /// Selects from `from` to `to`, presses at `press` and moves to `aim`, a frame after each.
    void hold(TextPos from, TextPos to, Point press, Point aim)
    {
        a.select(from, to);
        h.frame();
        h.inject(PointerKind.move, press);
        h.inject(PointerKind.down, press);
        h.frame();
        h.inject(PointerKind.move, aim);
        h.frame();
    }
    /// Releases at `p` with `mods` held.
    void drop(Point p, ubyte mods = 0)
    {
        h.inject(PointerKind.up, p, 1, 1, mods);
        h.frame();
    }

    hold(TextPos(0, 0), TextPos(1, 0), at(0, 2), at(2, 0));
    assert(a.cursor == CursorShape.arrow && a.grab.lands && a.dropAt == TextPos(2, 0) && a.selectedText == "alpha\n");
    drop(at(2, 0));
    assert(v.peek == "beta\nalpha\ngamma" && a.selectedText == "alpha\n" && a.caret == TextPos(2, 0));
    h.injectKey('z', Mod.ctrl);
    h.frame();
    assert(v.peek == "alpha\nbeta\ngamma" && a.selectedText == "alpha\n" && a.canUndo == false, "one step");
    h.injectKey('y', Mod.ctrl);
    assert(v.peek == "beta\nalpha\ngamma" && a.document.canRedo == false);
    h.injectKey('z', Mod.ctrl);
    h.frame();

    hold(TextPos(2, 0), TextPos(2, 3), at(2, 1), at(0, 5));
    drop(at(0, 5), Mod.ctrl);
    assert(v.peek == "alphagam\nbeta\ngamma" && a.anchor == TextPos(0, 5) && a.caret == TextPos(0, 8), "a copy");
    h.injectKey('z', Mod.ctrl);
    h.frame();

    hold(TextPos(0, 0), TextPos(0, 5), at(0, 2), at(1, 2));
    h.injectKey(Key.escape);
    drop(at(1, 2));
    assert(v.peek == "alpha\nbeta\ngamma" && a.selectedText == "alpha", "Escape puts it back");
    Point outside = Point(a.bounds.x + 60, a.bounds.bottom + 20);
    hold(TextPos(0, 0), TextPos(0, 5), at(0, 2), outside);
    drop(outside);
    assert(v.peek == "alpha\nbeta\ngamma" && a.selectedText == "alpha" && h.tree.hasCall(a) == false, "outside");
    hold(TextPos(0, 0), TextPos(0, 5), at(0, 2), at(0, 2, 1));
    drop(at(0, 2, 1));
    assert(a.caret == TextPos(0, 2) && a.anchor == a.caret, "a click");

    hold(TextPos(0, 0), TextPos(0, 5), at(0, 2), at(2, 5));
    Point end = at(2, 5);
    a.document.replace(TextRange(TextPos(1, 0), TextPos(1, 0)), "new\n");
    drop(end);
    assert(v.peek == "\nnew\nbeta\ngammaalpha", "the drop moved down with its line before the next frame");
    h.injectKey('z', Mod.ctrl);
    h.injectKey('z', Mod.ctrl);
    h.frame();

    a.setReadOnly(true);
    hold(TextPos(0, 0), TextPos(0, 5), at(0, 2), at(1, 2));
    drop(at(1, 2));
    assert(v.peek == "alpha\nbeta\ngamma" && a.selectedText == "pha\nbe", "read only selects");
}

// Keys, presses and drags right after an edit, before the next frame, see the edited text.
unittest
{
    import dentrite.containers : column, sized;
    import dentrite.host : Host;
    import dentrite.widgets.menu : menuHost;

    Host h = menuHost(400, 300);
    scope (exit)
    {
        h.close();
    }
    TextDocument doc = new TextDocument("alpha\nbeta");
    TextArea a = textArea(doc);
    h.setRoot(column()(sized(w: 300, h: 120)(a)));
    h.frame();
    h.setFocus(a);
    h.injectText("x\ny");
    h.injectKey(Key.down);
    h.injectKey(Key.end);
    assert(doc.text == "x\nyalpha\nbeta" && a.caret == TextPos(2, 4));
    Rect r = a.boxOf(TextPos(1, 0));
    h.injectText("z");
    Point p = Point(r.x, r.y + 4);
    h.inject(PointerKind.move, p);
    h.inject(PointerKind.down, p);
    assert(a.caret == TextPos(1, 0));
    doc.replace(TextRange(TextPos(1, 0), TextPos(1, 1)), "why");
    h.inject(PointerKind.move, Point(r.x + 200, p.y));
    assert(a.selectedText == "whyalpha");
    h.inject(PointerKind.up, p);
}

// Moving text held at the bottom edge scrolls on to the last line.
unittest
{
    import dentrite.containers : column, sized;
    import dentrite.host : Host;
    import dentrite.theme : Theme;
    import dentrite.widgets.menu : menuHost;

    Host h = menuHost(400, 300);
    scope (exit)
    {
        h.close();
    }
    h.tree.theme = new Theme("[textarea]\ndragScroll = 0\n", "test");
    TextDocument doc = new TextDocument("top\n" ~ "row\n".replicate(40));
    TextArea a = textArea(doc);
    h.setRoot(column()(sized(w: 300, h: 100)(a)));
    h.frame();
    h.setFocus(a);
    a.select(TextPos(0, 0), TextPos(1, 0));
    h.frame();
    Rect r = a.boxOf(TextPos(0, 1));
    Point from = Point(r.x, r.y + 4);
    h.inject(PointerKind.move, from);
    h.inject(PointerKind.down, from);
    Point edge = Point(from.x, a.bounds.bottom - 1);
    h.inject(PointerKind.move, edge);
    foreach (int i; 0 .. 200)
    {
        h.frame();
    }
    assert(a.dropAt.line == 41 && a.scrollY > 0);
    h.inject(PointerKind.up, edge);
    h.frame();
    assert(doc.text == "row\n".replicate(40) ~ "top\n" && a.selectedText == "top\n");
}

// Each line runs its own way: a right to left one sits at the right, takes presses there, and its selected line break
// shows at its left.
unittest
{
    import dentrite.containers : column;
    import dentrite.host : Host;
    import dentrite.widgets.menu : menuHost;

    foreach (bool wrap; [true, false])
    {
        Host h = menuHost(400, 300);
        scope (exit)
        {
            h.close();
        }
        TextArea a = textArea(new TextDocument("אבג\nabc"), wrap: wrap);
        h.setRoot(column()(a));
        h.setFocus(a);
        h.frame();
        TextAreaStyle s;
        Rect tr = a.textRect(a.bounds.pos, s);
        assert(abs(a.caretRect.x + 1 - tr.right) <= 1);
        h.injectKey(Key.left);
        assert(a.caret == TextPos(0, 2));
        h.injectKey(Key.end);
        h.injectKey(Key.left);
        assert(a.caret == TextPos(1, 0), "on to the next line");
        h.injectKey(Key.right);
        assert(a.caret == TextPos(1, 1), "the next line runs left to right");
        a.selectAll();
        Rect[] r = a.selectionOn(0, a.anchor, a.caret);
        assert(r.length == 2 && r[1].right <= r[0].x + 1);
        bool past;
        float lh = a.lineHeight();
        assert(a.posUnder(Point(tr.x + 5, tr.y + lh / 2), past) == TextPos(0, 6) && past);
        assert(a.posUnder(Point(tr.right - 2, tr.y + lh / 2), past) == TextPos(0, 0) && past == false);
        assert(a.posUnder(Point(tr.x + 1, tr.y + lh * 1.5f), past) == TextPos(1, 0));
    }
}
