/// Color picker: a saturation and brightness area, hue and opacity bars, a hex field and a box per channel, bound to
/// a color signal. A color button shows its color and opens the picker in a popup.
///
/// The picker keeps hue, saturation and brightness next to the signal, as grays and black have no hue to read back.
module dentrite.widgets.colorpicker;

import dentrite.containers : column, expanded, grid, pad, panel, row;
import dentrite.immediate : Id, Press, Ui;
import dentrite.node;
import dentrite.overlay : Popup, popup;
import dentrite.draw : GradientStop;
import dentrite.signals : Scope, Signal, effect, effectScope, runWithOwner, signal, untracked;
import dentrite.widgets.button : ButtonState, ButtonStyle, PressBehavior, measureButton, paintButton;
import dentrite.widgets.icons : Icon;
import dentrite.widgets.label : label;
import dentrite.widgets.slider : NumberRange, Slider, SliderStyle;
import dentrite.widgets.spinbox : SpinBox;
import dentrite.widgets.textbox : TextBox;
import std.algorithm.comparison : clamp, max;
import std.math : round;
import std.typecons : Nullable;

/// Look of color pickers and color buttons. The bars take their knobs from `SliderStyle`, the button its frame from
/// `ButtonStyle`.
struct ColorPickerStyle
{
    enum section = "colorpicker"; /// section name in theme files

    Color border = Color(0xff, 0xff, 0xff, 0x30);     /// outline of the area, the bars and swatches
    Color knob = Color(0xff, 0xff, 0xff, 0xff);       /// ring marking the color in the area
    Color knobBorder = Color(0, 0, 0, 0x80);          /// outline of that ring
    Color checkLight = Color(0xc8, 0xc8, 0xc8, 0xff); /// light squares behind translucent colors
    Color checkDark = Color(0x90, 0x90, 0x90, 0xff);  /// dark squares behind translucent colors
    Color focus = Color(0x4c, 0x8d, 0xf6, 0xff);      /// focus ring around the knob
    float checkSize = 5;    /// side of those squares
    float radius = 3;       /// corner radius of the area, the bars and swatches
    float areaHeight = 150; /// height of the area
    float barHeight = 10;   /// thickness of the bars
    float knobSize = 14;    /// diameter of the ring
    float minWidth = 264;   /// width when the parent leaves the width open, as in a popup
    float swatchSize = 24;  /// side of the swatch beside the hex field
    float buttonWidth = 44; /// width of a color button
    float buttonPad = 4;    /// space between the edge of a color button and its swatch
}

/// What screen readers call the parts of a color picker. Replace it for other languages.
struct ColorWords
{
    string area = "Saturation and brightness"; /// the two-way area
    string saturation = "Saturation"; /// read before its percentage
    string brightness = "Brightness"; /// read before its percentage
    string hue = "Hue";               /// hue bar
    string alpha = "Opacity";         /// opacity bar and box
    string hex = "Hex";               /// hex field
    string red = "Red";               /// red box
    string green = "Green";           /// green box
    string blue = "Blue";             /// blue box
}

/// Words of every color picker.
ColorWords colorWords;

/// Share of its colors a disabled picker keeps.
private enum float disabledFade = 0.35f;

/// Paints `c` in `r`, over a checkerboard when translucent.
private void paintSwatch(ref PaintContext ctx, Rect r, const ref ColorPickerStyle s, Color c)
{
    if (c.a < 0xff)
    {
        paintChecks(ctx, r, s);
    }
    ctx.list.rect(r, c, s.radius, s.border, 1);
}

/// Paints a checkerboard in `r`. Corner squares are rounded to stay inside the outline.
private void paintChecks(ref PaintContext ctx, Rect r, const ref ColorPickerStyle s)
{
    ctx.list.rect(r, s.checkLight, s.radius);
    float side = max(1f, s.checkSize);
    int row;
    for (float y = r.y; y < r.bottom; y += side, ++row)
    {
        bool outerRow = row == 0 || y + side >= r.bottom;
        for (float x = r.x + (row % 2) * side; x < r.right; x += side * 2)
        {
            bool corner = outerRow && (x == r.x || x + side >= r.right);
            ctx.list.rect(intersect(Rect(x, y, side, side), r), s.checkDark, corner ? s.radius : 0);
        }
    }
}

/// Saturation from left to right and brightness from bottom to top, at the hue of its picker.
private final class ColorArea : Node
{
    private ColorPicker picker; /// picker holding it
    private Hsv before;         /// color at the press, put back by Escape or a cancelled press
    private bool dragging;      /// the knob follows the pointer

    /// Area of `picker`.
    this(ColorPicker picker)
    {
        this.picker = picker;
        interactive = true;
        focusable = true;
        drags = DragAxes.both;
    }

    /// Slider named for both directions, with both percentages as its text.
    override void describe(ref AccessInfo a)
    {
        import std.format : format;

        Hsv c = picker.hsv.peek;
        a.role = Role.slider;
        a.label = colorWords.area;
        a.value = format("%s %.0f%%, %s %.0f%%", colorWords.saturation, c.s * 100, colorWords.brightness, c.v * 100);
        a.disabled = picker.enabled == false;
    }

    /// Picks the color under window point `p`, the nearest one outside the area.
    private void follow(Point p)
    {
        Rect r = bounds;
        if (r.empty)
        {
            return;
        }
        move(clamp((p.x - r.x) / r.w, 0f, 1f), 1 - clamp((p.y - r.y) / r.h, 0f, 1f));
    }

    /// Picks saturation `s` and brightness `v`, clamped.
    private void move(float s, float v)
    {
        picker.edit(Hsv(picker.hsv.peek.h, clamp(s, 0f, 1f), clamp(v, 0f, 1f)));
    }

    /// Stops a drag, putting back the color from before it when `undo`.
    private void drop(bool undo)
    {
        if (dragging && undo)
        {
            picker.edit(before);
        }
        dragging = false;
        markNeedsPaint();
    }

    /// A press picks the color there, moves while held follow the pointer.
    override bool onPointer(ref const PointerEvent e)
    {
        switch (e.kind)
        {
        case PointerKind.enter:
        case PointerKind.leave:
            return true;
        case PointerKind.down:
            if (e.button != 1 || picker.enabled == false)
            {
                return false;
            }
            before = picker.hsv.peek;
            dragging = true;
            follow(e.pos);
            return true;
        case PointerKind.move:
            if (dragging)
            {
                follow(e.pos);
            }
            return dragging;
        case PointerKind.up:
        case PointerKind.cancel:
            drop(e.kind == PointerKind.cancel);
            return true;
        default:
            return false;
        }
    }

    /// Arrows move by 1%, or 10% with Shift, Page Up and Page Down change brightness by 10%, Home and End go to no and
    /// full saturation. Escape while dragging puts back the color from before the press.
    override bool onKey(ref const KeyEvent e)
    {
        if (picker.enabled == false)
        {
            return false;
        }
        Hsv c = picker.hsv.peek;
        float step = (e.mods & Mod.shift) != 0 ? 0.1f : 0.01f;
        switch (e.key)
        {
        case Key.left:
            move(c.s - step, c.v);
            return true;
        case Key.right:
            move(c.s + step, c.v);
            return true;
        case Key.up:
            move(c.s, c.v + step);
            return true;
        case Key.down:
            move(c.s, c.v - step);
            return true;
        case Key.pageUp:
            move(c.s, c.v + 0.1f);
            return true;
        case Key.pageDown:
            move(c.s, c.v - 0.1f);
            return true;
        case Key.home:
            move(0, c.v);
            return true;
        case Key.end:
            move(1, c.v);
            return true;
        case Key.escape:
            if (dragging == false)
            {
                return false;
            }
            drop(true);
            return true;
        default:
            return false;
        }
    }

    /// Repaints to show or hide the focus ring.
    override void onFocus(bool gained)
    {
        markNeedsPaint();
    }

    /// As wide as allowed, at the style's height.
    protected override Size performLayout(Constraints c)
    {
        ColorPickerStyle s = tree.style!ColorPickerStyle();
        return c.constrain(Size(c.maxW, s.areaHeight));
    }

    /// White to the hue sideways, black over it from the bottom, and the knob.
    override void paint(ref PaintContext ctx, Point origin)
    {
        ColorPickerStyle s = ctx.style!ColorPickerStyle();
        Rect r = Rect(origin.x, origin.y, size.w, size.h);
        Hsv c = picker.hsv.peek;
        float k = picker.enabled ? 1 : disabledFade;
        ctx.list.gradient(r, [GradientStop(0, Color(0xff, 0xff, 0xff, 0xff).fade(k)),
            GradientStop(1, Hsv(c.h, 1, 1).color.fade(k))], s.radius);
        ctx.list.gradient(r, [GradientStop(0, Color.init), GradientStop(1, Color(0, 0, 0, 0xff).fade(k))], s.radius,
            true);
        ctx.list.rect(r, Color.init, s.radius, s.border, 1);
        if (picker.enabled == false)
        {
            return;
        }
        float d = s.knobSize;
        Rect knob = Rect(round(r.x + c.s * r.w - d / 2), round(r.y + (1 - c.v) * r.h - d / 2), d, d);
        ctx.list.rect(knob.inset(-1), Color.init, d / 2 + 1, s.knobBorder, 1);
        ctx.list.rect(knob, c.color, d / 2, s.knob, 2);
        if (focusRing)
        {
            ctx.list.rect(knob.inset(-3), Color.init, d / 2 + 3, s.focus, 2);
        }
    }
}

/// Swatch of a picker's color.
private final class Swatch : Node
{
    private ColorPicker picker; /// picker holding it

    /// Swatch in `picker`.
    this(ColorPicker picker)
    {
        this.picker = picker;
    }

    /// A square of the style's size.
    protected override Size performLayout(Constraints c)
    {
        ColorPickerStyle s = tree.style!ColorPickerStyle();
        return c.constrain(Size(s.swatchSize, s.swatchSize));
    }

    /// The color.
    override void paint(ref PaintContext ctx, Point origin)
    {
        ColorPickerStyle s = ctx.style!ColorPickerStyle();
        paintSwatch(ctx, Rect(origin.x, origin.y, size.w, size.h), s, picker.shown);
    }
}

/// Hex field of a picker. Typed text is taken on Enter and on leaving the field.
private final class HexEdit : TextBox
{
    private ColorPicker picker; /// picker holding it
    private Signal!string text_; /// text of the field

    /// Field in `picker`.
    this(ColorPicker picker)
    {
        this.picker = picker;
        text_ = signal("");
        super(text_, null);
        accessName = colorWords.hex;
        effect(() {
            picker.value.get;
            untracked(() { reset(); });
        });
    }

    /// Shows the hex digits of the picker's color.
    private void reset()
    {
        text_.set(picker.shown.hex(picker.alpha));
        caret = anchor = text.length;
    }

    /// Takes the typed color, or puts back the picker's when it is not one.
    private void commit()
    {
        import std.string : strip;

        Nullable!Color c = hexColor(text.strip);
        if (c.isNull == false)
        {
            picker.set(c.get);
        }
        reset();
    }

    /// True if the text is not the picker's color as shown.
    private bool edited()
    {
        return text != picker.shown.hex(picker.alpha);
    }

    /// Enter takes the text and Escape puts it back, when it was edited. Then editing keys.
    override bool onKey(ref const KeyEvent e)
    {
        if (enabled && e.key == Key.enter && edited)
        {
            commit();
            return true;
        }
        if (enabled && e.key == Key.escape && edited)
        {
            reset();
            return true;
        }
        return super.onKey(e);
    }

    /// Commits the text when focus leaves, not when its menu takes it.
    override void onFocus(bool gained)
    {
        super.onFocus(gained);
        if (gained == false && menuOpen == false)
        {
            commit();
        }
    }
}

/// Channel `i` of `c`: red, green, blue, alpha.
private ref ubyte channelOf(return ref Color c, int i)
{
    switch (i)
    {
    case 0:
        return c.r;
    case 1:
        return c.g;
    case 2:
        return c.b;
    default:
        return c.a;
    }
}

/// Retained color picker. Build it with `colorPicker`.
final class ColorPicker : Node
{
    Signal!Color value; /// bound color
    immutable bool alpha; /// edits the alpha too, else it stays as it is and the color shows opaque
    private Signal!Hsv hsv;  /// color as shown by the area and the hue bar
    private bool enabled_ = true; /// accepts input
    private ColorArea area;  /// saturation and brightness
    private Slider[] bars;   /// hue, then alpha if edited
    private Swatch swatch;   /// color beside the hex field
    private HexEdit hexEdit; /// hex field
    private SpinBox[] boxes; /// red, green, blue, then alpha if edited

    /// Picker over `value`. The binding effects belong to the current owner.
    this(Signal!Color value, bool alpha)
    {
        this.value = value;
        this.alpha = alpha;
        hsv = signal(Hsv.of(value.peek));
        area = new ColorArea(this);
        swatch = new Swatch(this);
        hexEdit = new HexEdit(this);
        bars ~= bar(NumberRange(0, 360, 1), () => hsv.get.h, (double v) {
            Hsv c = hsv.peek;
            edit(Hsv(v, c.s, c.v));
        }, &hueStops, colorWords.hue);
        if (alpha)
        {
            bars ~= bar(NumberRange(0, 255, 1), () => value.get.a, (double v) { setChannel(3, v); }, &alphaStops,
                colorWords.alpha);
        }
        Node[] fields;
        foreach (size_t i, string name; ["R", "G", "B", "A"][0 .. alpha ? 4 : 3])
        {
            SpinBox b = box(cast(int) i);
            boxes ~= b;
            fields ~= column(gap: 3)(label(name, "muted", for_: b), b);
        }
        Node[] rows = [area];
        foreach (Slider b; bars)
        {
            rows ~= b;
        }
        rows ~= row(gap: 8)(swatch, expanded(hexEdit));
        rows ~= grid(cols: cast(int) fields.length, gap: 6)(fields);
        add(column(gap: 10)(rows));
        effect(() {
            Color c = this.value.get;
            untracked(() {
                if (hsv.peek.color(c.a) != c)
                {
                    hsv.set(Hsv.of(c, hsv.peek));
                }
            });
        });
        effect(() {
            hsv.get;
            this.value.get;
            area.markNeedsPaint();
            swatch.markNeedsPaint();
            foreach (Slider b; bars)
            {
                b.markNeedsPaint();
            }
        });
    }

    /// Bar over `range` on a rail colored by `stops`.
    private Slider bar(NumberRange range, double delegate() read, void delegate(double) write,
        GradientStop[] delegate() stops, string name)
    {
        Slider b = new Slider(range, read, write);
        b.accessName = name;
        b.rail = (ref PaintContext ctx, Rect r) { paintBar(ctx, r, stops()); };
        return b;
    }

    /// Box for channel `i`.
    private SpinBox box(int i)
    {
        SpinBox b = new SpinBox(NumberRange(0, 255, 1), 0, () {
            Color c = value.get;
            return cast(double) channelOf(c, i);
        }, (double v) { setChannel(i, v); });
        b.accessName = [colorWords.red, colorWords.green, colorWords.blue, colorWords.alpha][i];
        return b;
    }

    /// Color as shown, opaque unless the alpha is edited.
    private Color shown()
    {
        Color c = value.peek;
        return alpha ? c : Color(c.r, c.g, c.b, 0xff);
    }

    /// Writes `c`, keeping the alpha unless it is edited.
    private void set(Color c)
    {
        value.set(alpha ? c : Color(c.r, c.g, c.b, value.peek.a));
    }

    /// Writes channel `i`.
    private void setChannel(int i, double v)
    {
        Color c = value.peek;
        channelOf(c, i) = cast(ubyte) v;
        value.set(c);
    }

    /// Shows `c` and writes its color. NOTE: `hsv` goes first, so the binding finds it in line with the color and
    /// leaves the hue of a gray alone.
    private void edit(Hsv c)
    {
        hsv.set(c);
        value.set(c.color(value.peek.a));
    }

    /// True while it takes input.
    bool enabled() const
    {
        return enabled_;
    }

    /// Enables or disables.
    void setEnabled(bool on)
    {
        if (on == enabled_)
        {
            return;
        }
        enabled_ = on;
        area.dragging = false;
        area.focusable = on;
        area.markNeedsPaint();
        hexEdit.setEnabled(on);
        foreach (Slider b; bars)
        {
            b.setEnabled(on);
        }
        foreach (SpinBox b; boxes)
        {
            b.setEnabled(on);
        }
    }

    /// Every hue, from red to red.
    private GradientStop[] hueStops()
    {
        GradientStop[] stops;
        foreach (int i; 0 .. 7)
        {
            stops ~= GradientStop(i / 6f, Hsv(i * 60, 1, 1).color);
        }
        return stops;
    }

    /// The color from transparent to opaque.
    private GradientStop[] alphaStops()
    {
        Color c = value.peek;
        return [GradientStop(0, Color(c.r, c.g, c.b, 0)), GradientStop(1, Color(c.r, c.g, c.b, 0xff))];
    }

    /// Paints the rail of a bar in `r`, with `stops` over the way of the knob's center.
    private void paintBar(ref PaintContext ctx, Rect r, GradientStop[] stops)
    {
        ColorPickerStyle s = ctx.style!ColorPickerStyle();
        float end = ctx.style!SliderStyle().thumbSize / 2;
        Rect rail = Rect(r.x, r.y + round((r.h - s.barHeight) / 2), r.w, s.barHeight);
        if (rail.w <= end * 2)
        {
            return;
        }
        foreach (ref GradientStop g; stops)
        {
            g.at = (end + g.at * (rail.w - end * 2)) / rail.w;
            g.color = enabled_ ? g.color : g.color.fade(disabledFade);
        }
        if (stops[0].color.a == 0)
        {
            paintChecks(ctx, rail, s);
        }
        ctx.list.gradient(rail, stops, s.radius);
        ctx.list.rect(rail, Color.init, s.radius, s.border, 1);
    }

    /// Group of the controls.
    override void describe(ref AccessInfo a)
    {
        a.role = Role.group;
        a.disabled = enabled_ == false;
    }

    /// A width from the parent, else the style's.
    protected override Size performLayout(Constraints c)
    {
        ColorPickerStyle s = tree.style!ColorPickerStyle();
        float w = c.minW == c.maxW ? c.minW : clamp(s.minWidth, c.minW, c.maxW);
        children[0].offset = Point.init;
        return c.constrain(children[0].layout(Constraints(w, w, 0, float.infinity)));
    }
}

/// Picker choosing `value`: `colorPicker(accent)`. `alpha` adds an opacity bar and box and hex digits for it, without
/// it the alpha of the color stays as it is. `enabled` greys it out and stops input when false.
ColorPicker colorPicker(Signal!Color value, bool alpha = false, bool delegate() enabled = null,
    string accessName = null)
{
    ColorPicker p = new ColorPicker(value, alpha);
    p.accessName = accessName;
    if (enabled !is null)
    {
        effect(() { p.setEnabled(enabled()); });
    }
    return p;
}

/// Body of a color popup. Escape puts back the color from before it opened.
private final class PickerBody : Node
{
    private Signal!Color value; /// bound color
    private Color before;       /// color when it opened
    private Popup popup;        /// popup holding it

    /// Body with a picker over `value`.
    this(Signal!Color value, bool alpha)
    {
        this.value = value;
        add(panel(variant: "popup")(pad(all: 8)(colorPicker(value, alpha))));
    }

    /// Remembers the color as the popup opens.
    override void onAttach()
    {
        before = value.peek;
    }

    /// Escape cancels and Enter closes, when the focused node did not take them.
    override bool onKey(ref const KeyEvent e)
    {
        if (e.mods != 0 || (e.key != Key.escape && e.key != Key.enter))
        {
            return false;
        }
        if (e.key == Key.escape)
        {
            value.set(before);
        }
        popup.close();
        return true;
    }

    /// Size of the panel.
    protected override Size performLayout(Constraints c)
    {
        children[0].offset = Point.init;
        return children[0].layout(c);
    }
}

/// Closed popup with a picker over `value`, next to `anchor` if any.
private Popup colorPopup(Signal!Color value, bool alpha, Node anchor, void delegate() onClose)
{
    PickerBody b = new PickerBody(value, alpha);
    b.popup = popup(anchor: anchor, gap: 4, source: anchor, onClose: onClose)(b);
    return b.popup;
}

/// Size of a color button, as tall as other buttons.
private Size measureColorButton(Tree t, Constraints c, const ref ButtonStyle bs, const ref ColorPickerStyle s)
{
    return c.constrain(Size(s.buttonWidth, measureButton(t.text, bs, null, Icon.none).h));
}

/// Paints a color button showing `c` in `r`. Shared by the retained node and the island function.
private void paintColorButton(ref PaintContext ctx, Rect r, const ref ButtonStyle bs, const ref ColorPickerStyle s,
    Color c, ButtonState st)
{
    if (st.enabled == false)
    {
        // mixed instead of faded, so an opaque color does not look translucent
        Color f = bs.fillDisabled;
        c = c.mix(Color(f.r, f.g, f.b, c.a), 1 - disabledFade);
    }
    paintButton(ctx, r, bs, null, Icon.none, st);
    paintSwatch(ctx, r.inset(s.buttonPad), s, c);
}

/// Fills in a button showing `c`, `open` while its picker is.
private void describeColorButton(ref AccessInfo a, Color c, bool alpha, bool open, bool enabled)
{
    a.role = Role.button;
    a.value = c.hex(alpha);
    a.expanded = tri(open);
    a.disabled = enabled == false;
    a.allow(AccessAction.click);
}

/// Button showing a color. Build it with `colorButton`.
final class ColorButton : Node
{
    Signal!Color value;   /// bound color
    immutable bool alpha; /// the picker edits the alpha too, else the color shows opaque
    bool enabled = true;  /// accepts clicks
    private Popup popup;  /// popup with the picker, made on first use
    private Scope home;   /// owns the picker's effects

    mixin PressBehavior;

    /// Button over `value`. The effects belong to the current owner.
    this(Signal!Color value, bool alpha)
    {
        this.value = value;
        this.alpha = alpha;
        interactive = true;
        focusable = true;
        cursor = CursorShape.pointer;
        home = effectScope(() {});
        effect(() {
            this.value.get;
            markNeedsPaint();
        });
    }

    /// True while the picker is open.
    bool isOpen()
    {
        return popup !is null && popup.isOpen;
    }

    /// Opens the picker, or closes it if open.
    void activate()
    {
        if (popup is null)
        {
            runWithOwner(home, { popup = colorPopup(value, alpha, this, () { markNeedsPaint(); }); });
        }
        popup.toggle();
        markNeedsPaint();
    }

    /// Enables or disables. A disabled button closes its picker.
    void setEnabled(bool on)
    {
        if (on == enabled)
        {
            return;
        }
        enabled = on;
        if (on == false && popup !is null)
        {
            popup.close();
        }
        markNeedsPaint();
    }

    /// Color as shown, opaque unless the alpha is edited.
    private Color shown()
    {
        Color c = value.peek;
        return alpha ? c : Color(c.r, c.g, c.b, 0xff);
    }

    /// Button with the hex color as its value.
    override void describe(ref AccessInfo a)
    {
        describeColorButton(a, shown, alpha, isOpen, enabled);
    }

    /// The style's width, as tall as other buttons.
    protected override Size performLayout(Constraints c)
    {
        ButtonStyle bs = tree.style!ButtonStyle();
        ColorPickerStyle s = tree.style!ColorPickerStyle();
        return measureColorButton(tree, c, bs, s);
    }

    /// Button frame around the color.
    override void paint(ref PaintContext ctx, Point origin)
    {
        ButtonStyle bs = ctx.style!ButtonStyle();
        ColorPickerStyle s = ctx.style!ColorPickerStyle();
        paintColorButton(ctx, Rect(origin.x, origin.y, size.w, size.h), bs, s, shown,
            ButtonState(hovered || isOpen, pressed && hovered, enabled, focusRing));
    }
}

/// Button showing `value` and opening a picker for it: `colorButton(accent, accessName: "Accent color")`. The color
/// follows the picker while it is open, Escape puts back the one from before. `alpha` as for `colorPicker`.
ColorButton colorButton(Signal!Color value, bool alpha = false, bool delegate() enabled = null,
    string tooltip = null, string accessName = null)
{
    ColorButton b = new ColorButton(value, alpha);
    b.setTooltip(tooltip);
    b.accessName = accessName;
    if (enabled !is null)
    {
        effect(() { b.setEnabled(enabled()); });
    }
    return b;
}

/// Paint-only color button declared by an island pass.
private final class ColorButtonBox : Node
{
    Color color;        /// color shown
    bool alpha;         /// the alpha is edited
    bool open;          /// the picker is open
    ButtonStyle bs;     /// resolved look of the frame
    ColorPickerStyle s; /// resolved look of the swatch
    ButtonState state;  /// interaction state from last pass's rects

    /// Same as the retained button.
    override void describe(ref AccessInfo a)
    {
        describeColorButton(a, color, alpha, open, state.enabled);
    }

    /// Same size as the retained button.
    protected override Size performLayout(Constraints c)
    {
        return measureColorButton(tree, c, bs, s);
    }

    /// Same look as the retained button.
    override void paint(ref PaintContext ctx, Point origin)
    {
        paintColorButton(ctx, Rect(origin.x, origin.y, size.w, size.h), bs, s, color, state);
    }
}

/// Retained part of an island color button, in the island's memory.
private struct IslandColor
{
    Popup popup;        /// popup with the picker, made on first use
    Scope owner;        /// owns the picker's effects
    Signal!Color value; /// color in the picker
    Color last;         /// color the last pass left with the app

    /// Closes the picker and drops its effects once a pass skips the button.
    void dropped()
    {
        if (popup !is null)
        {
            popup.close();
            owner.dispose();
        }
    }
}

/// Makes the picker of `st`, owned by nothing outside it. An edit or a close asks `ui` for a pass.
private void startPicker(IslandColor* st, Ui ui, Color c, bool alpha)
{
    /// Asks for a pass.
    void wake()
    {
        if (ui.wake !is null)
        {
            ui.wake();
        }
    }

    st.last = c;
    runWithOwner(null, {
        st.owner = effectScope({
            st.value = signal(c);
            st.popup = colorPopup(st.value, alpha, null, &wake);
            effect(() {
                if (st.value.get != st.last)
                {
                    wake();
                }
            });
        });
    });
}

/// Island button showing `value`. A click, Enter or Space opens a picker for it below. True on the passes the picker
/// changed `value`. NOTE: `alpha` is fixed once the picker first opened.
bool colorButton(Ui ui, ref Color value, bool alpha = false, bool enabled = true, string accessName = null,
    string file = __FILE__, size_t line = __LINE__)
{
    Id i = ui.id(file, line);
    IslandColor* st = ui.memoryFor(i, IslandColor.init);
    Press p = ui.clickable(i, enabled);
    bool keys = ui.focusStop(i, enabled) && (ui.takeKey(Key.enter) || ui.takeKey(Key.space));
    bool changed;
    if (st.popup !is null)
    {
        Color picked = st.value.peek;
        changed = enabled && picked != st.last;
        if (changed)
        {
            value = picked;
        }
        st.last = value;
        Color now = value;
        runWithOwner(null, {
            st.value.set(now);
            if (enabled == false)
            {
                st.popup.close();
            }
        });
    }
    if ((p.clicked || keys) && ui.window !is null)
    {
        if (st.popup is null)
        {
            startPicker(st, ui, value, alpha);
        }
        ui.openPopup(i, st.popup);
    }
    ColorButtonBox n = new ColorButtonBox;
    n.color = alpha ? value : Color(value.r, value.g, value.b, 0xff);
    n.alpha = alpha;
    n.open = st.popup !is null && st.popup.isOpen;
    n.bs = ui.style!ButtonStyle();
    n.s = ui.style!ColorPickerStyle();
    n.state = ButtonState(p.hovered || n.open, p.held && p.hovered, enabled, ui.focusRing(i));
    n.accessName = accessName;
    ui.put(n);
    ui.track(n, i);
    return changed;
}

// A press in the area picks saturation and brightness, the hue bar turns the color, grays and black keep the hue, a
// cancelled drag puts the color back, and a color set outside moves everything.
unittest
{
    import dentrite.host : Host;
    import dentrite.widgets.menu : menuHost;

    Host h = menuHost(400, 400);
    scope (exit)
    {
        h.close();
    }
    Signal!Color c = signal(Color(0xff, 0, 0, 0x80));
    ColorPicker p = colorPicker(c);
    h.setRoot(row()(p));
    h.frame();
    ColorPickerStyle s;
    assert(p.size.w == s.minWidth && p.bars.length == 1 && p.boxes.length == 3);
    assert(p.hexEdit.text == "#ff0000", "no alpha digits");

    Rect r = p.area.bounds;
    Point mid = Point(r.x + r.w / 2, r.y + r.h / 2);
    h.inject(PointerKind.move, mid);
    h.inject(PointerKind.down, mid);
    assert(c.peek == Color(0x80, 0x40, 0x40, 0x80), "the alpha stays");
    h.inject(PointerKind.move, Point(r.right + 50, r.y - 50));
    assert(c.peek == Color(0xff, 0, 0, 0x80), "outside picks the nearest color");
    h.inject(PointerKind.move, mid);
    h.injectKey(Key.escape, 0);
    assert(c.peek == Color(0xff, 0, 0, 0x80), "Escape puts the color back");
    h.inject(PointerKind.up, mid);

    h.setFocus(p.bars[0]);
    h.injectKey(Key.pageUp, 0);
    assert(p.hsv.peek.h == 36 && c.peek == Color(0xff, 0x99, 0, 0x80));
    h.setFocus(p.area);
    h.injectKey(Key.home, 0);
    assert(c.peek == Color(0xff, 0xff, 0xff, 0x80) && p.hsv.peek.h == 36, "white keeps the hue");
    h.injectKey(Key.end, 0);
    assert(c.peek == Color(0xff, 0x99, 0, 0x80), "and turns back");
    foreach (int i; 0 .. 11)
    {
        h.injectKey(Key.down, Mod.shift);
    }
    assert(c.peek == Color(0, 0, 0, 0x80) && p.hsv.peek.h == 36 && p.hsv.peek.s == 1, "so does black");

    c.set(Color(0, 0, 0xff, 0xff));
    assert(p.hsv.peek == Hsv(240, 1, 1) && p.bars[0].value == 240);
    assert(p.hexEdit.text == "#0000ff" && p.boxes[2].value == 255);
}

// The hex field takes colors on Enter and on leaving, puts back anything else, and the channel boxes and the opacity
// bar write their channel alone. A disabled picker ignores input.
unittest
{
    import dentrite.host : Host;
    import dentrite.widgets.menu : menuHost;

    Host h = menuHost(400, 400);
    scope (exit)
    {
        h.close();
    }
    Signal!Color c = signal(Color(0x10, 0x20, 0x30, 0xff));
    Signal!bool on = signal(true);
    ColorPicker p = colorPicker(c, alpha: true, enabled: () => on.get);
    h.setRoot(row()(p));
    h.frame();
    assert(p.hexEdit.text == "#102030ff" && p.boxes.length == 4);

    /// Replaces the hex text with `s`.
    void type(string s)
    {
        h.setFocus(p.hexEdit);
        p.hexEdit.selectAll();
        h.injectText(s);
    }

    type("f80");
    assert(c.peek == Color(0x10, 0x20, 0x30, 0xff), "not while typing");
    h.injectKey(Key.enter, 0);
    assert(c.peek == Color(0xff, 0x88, 0, 0xff) && p.hexEdit.text == "#ff8800ff");
    type("#11223344");
    h.setFocus(p.area);
    assert(c.peek == Color(0x11, 0x22, 0x33, 0x44), "leaving takes it");
    type("red");
    h.injectKey(Key.enter, 0);
    assert(c.peek == Color(0x11, 0x22, 0x33, 0x44) && p.hexEdit.text == "#11223344");
    type("#fff");
    h.injectKey(Key.escape, 0);
    assert(p.hexEdit.text == "#11223344");

    h.setFocus(p.boxes[1].field);
    h.injectKey(Key.up, 0);
    assert(c.peek == Color(0x11, 0x23, 0x33, 0x44));
    h.setFocus(p.bars[1]);
    h.injectKey(Key.home, 0);
    assert(c.peek == Color(0x11, 0x23, 0x33, 0) && p.hexEdit.text == "#11233300");

    on.set(false);
    h.frame();
    Rect r = p.area.bounds;
    h.inject(PointerKind.move, r.pos + Point(5, 5));
    h.inject(PointerKind.down, r.pos + Point(5, 5));
    h.inject(PointerKind.up, r.pos + Point(5, 5));
    assert(c.peek == Color(0x11, 0x23, 0x33, 0) && p.area.tabStop == false);
}

// A color button opens its picker below with focus inside, Enter keeps the color, Escape puts it back, a click on the
// button closes, and focus returns to it.
unittest
{
    import dentrite.host : Host;
    import dentrite.widgets.menu : clickOn, menuHost;

    Host h = menuHost(400, 400);
    scope (exit)
    {
        h.close();
    }
    Color red = Color(0xff, 0, 0, 0xff);
    Signal!Color c = signal(red);
    Signal!bool on = signal(true);
    ColorButton b = colorButton(c, enabled: () => on.get);
    h.setRoot(column()(row()(b)));
    h.frame();
    assert(b.popup is null, "made on first use");
    clickOn(h, b);
    ColorPicker p = cast(ColorPicker) b.popup.children[0].children[0].children[0].children[0];
    assert(b.isOpen && p !is null && h.focused is p.area);
    assert(b.popup.bounds.y == b.bounds.bottom + 4 && p.size.w == ColorPickerStyle.init.minWidth);
    h.injectKey(Key.home, 0);
    assert(c.peek == Color(0xff, 0xff, 0xff, 0xff), "live");
    h.injectKey(Key.escape, 0);
    assert(b.isOpen == false && c.peek == red && h.focused is b);

    h.injectKey(Key.enter, 0);
    h.frame();
    h.injectKey(Key.home, 0);
    h.injectKey(Key.enter, 0);
    assert(b.isOpen == false && c.peek == Color(0xff, 0xff, 0xff, 0xff));
    clickOn(h, b);
    assert(b.isOpen);
    clickOn(h, b);
    assert(b.isOpen == false);
    clickOn(h, b);
    on.set(false);
    assert(b.isOpen == false);
    clickOn(h, b);
    assert(b.isOpen == false, "disabled");
}

// The island button opens a picker, takes its color on the next pass, shows a color the app sets, and closes the
// picker when a pass skips it.
unittest
{
    import dentrite.host : Host;
    import dentrite.island : Island, island;
    import dentrite.overlay : Stage;
    import dentrite.widgets.menu : clickOn, menuHost;

    Host h = menuHost(400, 400);
    scope (exit)
    {
        h.close();
    }
    Color c = Color(0xff, 0, 0, 0xff);
    int changes;
    bool shown = true;
    Island isl = island((Ui ui) {
        if (shown && ui.colorButton(c))
        {
            ++changes;
        }
    });
    h.setRoot(isl);
    h.frame();

    /// Button as last laid out.
    ColorButtonBox button()
    {
        return cast(ColorButtonBox) isl.ui.content.children[0];
    }

    /// Popups open now.
    size_t popups()
    {
        return (cast(Stage) h.tree.root).popups.length;
    }

    clickOn(h, button);
    assert(popups == 1 && button.open && changes == 0);
    h.injectKey(Key.home, 0);
    h.frame();
    assert(c == Color(0xff, 0xff, 0xff, 0xff) && changes == 1 && button.color == c);
    c = Color(0, 0xff, 0, 0xff);
    isl.invalidate();
    h.requestFrame();
    h.frame();
    assert(changes == 1 && c == Color(0, 0xff, 0, 0xff), "the app's color goes to the picker");
    h.injectKey(Key.home, 0);
    h.injectKey(Key.escape, 0);
    h.frame();
    assert(popups == 0 && button.open == false && c == Color(0xff, 0, 0, 0xff), "as when it opened");
    clickOn(h, button);
    assert(popups == 1);
    shown = false;
    isl.invalidate();
    h.requestFrame();
    h.frame();
    assert(popups == 0);
}

// Screen readers get a group of named controls, the area with both percentages, and the color of a button.
unittest
{
    import dentrite.host : Host;
    import dentrite.widgets.menu : menuHost;

    Host h = menuHost(400, 400);
    scope (exit)
    {
        h.close();
    }
    Signal!Color c = signal(Color(0x80, 0x40, 0x40, 0x80));
    ColorPicker p = colorPicker(c, alpha: true);
    ColorButton b = colorButton(c, accessName: "Accent");
    h.setRoot(row()(p, b));
    h.frame();
    AccessInfo a;
    p.area.describe(a);
    assert(a.role == Role.slider && a.value == "Saturation 50%, Brightness 50%");
    AccessInfo ab;
    b.describe(ab);
    assert(ab.value == "#804040" && ab.expanded == Tri.no && ab.allows(AccessAction.click));
    assert(p.bars[0].accessName == "Hue" && p.bars[1].accessName == "Opacity" && p.boxes[0].accessName == "Red");
}
