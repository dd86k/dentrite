/// Split panes, two panes beside or above each other with a divider dragged between them.
///
/// The position signal holds the size the user asked for. Layout clamps it to the limits without writing it
/// back, so a pane squeezed by a smaller window grows back to that size when there is room again.
module dentrite.widgets.splitpane;

import dentrite.node;
import dentrite.signals : Signal, effect, signal;
import std.algorithm.comparison : clamp, max, min;
import std.math : isInfinity, isNaN, round;

/// Look of a divider.
struct DividerStyle
{
    enum section = "divider"; /// section name in theme files

    Color line = Color(0x3a, 0x3a, 0x40, 0xff);      /// line between the panes
    Color lineHover = Color(0x4c, 0x8d, 0xf6, 0xff); /// line under the pointer, dragged or focused
    Color knob = Color(0x4c, 0x8d, 0xf6, 0xff);      /// circle on the middle of the line under the pointer
    Color grip = Color(0xff, 0xff, 0xff, 0xff);      /// two bars inside the circle
    Color focus = Color(0x4c, 0x8d, 0xf6, 0xff);     /// focus ring around the circle
    float thickness = 1;      /// line thickness, the space it takes between the panes
    float hoverThickness = 2; /// line thickness under the pointer, drawn over the panes
    float grab = 8;           /// width of the band taking presses, centered on the line
    float knobSize = 18;      /// circle diameter
}

/// Size a split pane keeps when it is resized.
enum Keep
{
    first,  /// the first pane's size, in logical pixels
    second, /// the second pane's size, in logical pixels
    ratio,  /// the first pane's share of the space, 0 to 1
}

/// Line between two panes, dragged or moved with keys to resize them.
///
/// Its owner lays it out, fills `first`, `lo`, `hi` and `room`, and gets the new size of the first pane through
/// `move`. A double click or Enter calls `reset`.
final class Divider : Node, WindowKeys
{
    bool vertical;   /// true for a horizontal line between stacked panes
    float first = 0; /// first pane size at the last layout
    float lo = 0;    /// smallest first pane size
    float hi = 0;    /// largest first pane size
    float room = 0;  /// both panes together, the line left out
    float step = 10; /// distance of an arrow key, logical pixels
    void delegate(float) move; /// sets the first pane size, already clamped
    void delegate() reset;     /// puts back the first size
    private float before = 0;  /// first pane size at the press
    private float grabAt = 0;  /// pointer position on the axis at the press
    private bool dragging;     /// following the pointer

    /// Creates a divider between side by side panes, or stacked ones when `vertical`.
    this(bool vertical)
    {
        this.vertical = vertical;
        interactive = true;
        focusable = true;
        keepFocus = true;
        cursor = vertical ? CursorShape.nsResize : CursorShape.ewResize;
        drags = vertical ? DragAxes.vertical : DragAxes.horizontal;
    }

    /// True while following the pointer.
    bool isDragging() const
    {
        return dragging;
    }

    /// Moves the first pane to `px`, clamped to the limits and rounded.
    void set(float px)
    {
        px = round(clamp(px, lo, hi));
        if (px != first && move !is null)
        {
            first = px;
            move(px);
        }
    }

    /// Position on the axis of window point `p`.
    private float along(Point p) const
    {
        return vertical ? p.y : p.x;
    }

    /// True while the circle shows.
    private bool lit()
    {
        return hovered || dragging || focusRing;
    }

    /// Square around the circle when this divider sits at `origin`.
    private Rect knobRect(Point origin, const ref DividerStyle s) const
    {
        float d = s.knobSize;
        float cx = vertical ? origin.x + round(size.w / 2) : origin.x + size.w / 2;
        float cy = vertical ? origin.y + size.h / 2 : origin.y + round(size.h / 2);
        return Rect(round(cx - d / 2), round(cy - d / 2), d, d);
    }

    /// This divider for a point in the grab band, or on the circle while it shows.
    override Node hitTest(Point p, Point origin)
    {
        if (tree is null)
        {
            return null;
        }
        DividerStyle s = tree.style!DividerStyle();
        float g = max(s.grab, vertical ? size.h : size.w);
        Rect band = vertical ? Rect(origin.x, origin.y + (size.h - g) / 2, size.w, g)
            : Rect(origin.x + (size.w - g) / 2, origin.y, g, size.h);
        if (band.contains(p) || (lit && knobRect(origin, s).contains(p)))
        {
            return this;
        }
        return null;
    }

    /// Separator with the first pane's share as a percentage.
    override void describe(ref AccessInfo a)
    {
        a.role = Role.separator;
        if (room > 0)
        {
            a.number = first / room * 100;
            a.min = lo / room * 100;
            a.max = hi / room * 100;
            a.step = step / room * 100;
        }
        a.allow(AccessAction.increment);
        a.allow(AccessAction.decrement);
        a.allow(AccessAction.setValue);
    }

    /// Steps by an arrow key, or sets the first pane's share as a percentage.
    override bool accessAction(ref const AccessRequest r)
    {
        switch (r.action)
        {
        case AccessAction.increment:
            set(first + step);
            return true;
        case AccessAction.decrement:
            set(first - step);
            return true;
        case AccessAction.setValue:
            if (isNaN(r.number))
            {
                return false;
            }
            set(cast(float)(r.number / 100 * room));
            return true;
        default:
            return false;
        }
    }

    /// A press starts a drag keeping the grab offset, a double click resets.
    override bool onPointer(ref const PointerEvent e)
    {
        switch (e.kind)
        {
        case PointerKind.enter:
        case PointerKind.leave:
            markNeedsPaint();
            return true;
        case PointerKind.down:
            if (e.button != 1)
            {
                return false;
            }
            if (e.clicks == 2)
            {
                dragging = false;
                if (reset !is null)
                {
                    reset();
                }
                markNeedsPaint();
                return true;
            }
            before = first;
            grabAt = along(e.pos);
            dragging = true;
            markNeedsPaint();
            return true;
        case PointerKind.move:
            if (dragging)
            {
                set(before + along(e.pos) - grabAt);
            }
            return dragging;
        case PointerKind.up:
            dragging = false;
            markNeedsPaint();
            return true;
        case PointerKind.cancel:
            if (dragging)
            {
                set(before);
            }
            dragging = false;
            markNeedsPaint();
            return true;
        default:
            return false;
        }
    }

    /// Arrows along the axis step, Home and End go to the limits, Enter resets.
    override bool onKey(ref const KeyEvent e)
    {
        if (e.mods != 0)
        {
            return false;
        }
        switch (e.key)
        {
        case Key.left:
        case Key.up:
            if ((e.key == Key.up) != vertical)
            {
                return false;
            }
            set(first - step);
            return true;
        case Key.right:
        case Key.down:
            if ((e.key == Key.down) != vertical)
            {
                return false;
            }
            set(first + step);
            return true;
        case Key.home:
            set(lo);
            return true;
        case Key.end:
            set(hi);
            return true;
        case Key.enter:
            if (reset !is null)
            {
                reset();
            }
            return true;
        default:
            return false;
        }
    }

    /// Escape during a drag puts back the size from before the press, wherever focus is.
    bool windowKey(ref const KeyEvent e)
    {
        if (dragging == false || e.key != Key.escape || e.mods != 0)
        {
            return false;
        }
        dragging = false;
        set(before);
        markNeedsPaint();
        return true;
    }

    /// Hears Escape from anywhere in the window.
    override void onAttach()
    {
        tree.addWindowKeys(this);
    }

    /// Stops hearing window keys.
    override void onDetach()
    {
        tree.removeWindowKeys(this);
    }

    /// Repaints to show or hide the circle and its focus ring.
    override void onFocus(bool gained)
    {
        markNeedsPaint();
    }

    /// The line thickness across, all the length offered.
    protected override Size performLayout(Constraints c)
    {
        DividerStyle s = tree.style!DividerStyle();
        return vertical ? c.constrain(Size(isInfinity(c.maxW) ? c.minW : c.maxW, s.thickness))
            : c.constrain(Size(s.thickness, isInfinity(c.maxH) ? c.minH : c.maxH));
    }

    /// The line, thicker and lit with the circle under the pointer, while dragged or focused.
    override void paint(ref PaintContext ctx, Point origin)
    {
        DividerStyle s = ctx.style!DividerStyle();
        bool on = lit;
        float t = on ? max(s.thickness, s.hoverThickness) : s.thickness;
        Color c = on ? s.lineHover : s.line;
        if (vertical)
        {
            ctx.list.rect(Rect(origin.x, round(origin.y + (size.h - t) / 2), size.w, t), c);
        }
        else
        {
            ctx.list.rect(Rect(round(origin.x + (size.w - t) / 2), origin.y, t, size.h), c);
        }
        if (on == false)
        {
            return;
        }
        Rect k = knobRect(origin, s);
        float d = s.knobSize;
        ctx.list.rect(k, s.knob, d / 2);
        float bar = round(d * 0.4f);
        float cx = k.x + d / 2;
        float cy = k.y + d / 2;
        static immutable float[2] bars = [-2, 1];
        foreach (float o; bars)
        {
            Rect b = vertical ? Rect(round(cx - bar / 2), cy + o, bar, 1) : Rect(cx + o, round(cy - bar / 2), 1, bar);
            ctx.list.rect(b, s.grip);
        }
        if (focusRing)
        {
            ctx.list.rect(k.inset(-2), Color.init, d / 2 + 2, s.focus, 1);
        }
    }
}

/// Two panes with a divider between them. Build it with `splitPane`.
final class SplitPane : Node
{
    Node a;            /// first pane, left or top
    Node b;            /// second pane, right or bottom
    Divider divider;   /// line between them
    bool vertical;     /// panes stacked
    Keep keep;         /// what `pos` measures
    Signal!float pos;  /// size asked for, as `keep` says, NaN for half each
    float minFirst;    /// smallest first pane size
    float minSecond;   /// smallest second pane size
    private float start; /// `pos` at creation, put back by a reset

    /// Splits `a` and `b`. A null `pos` starts with half each.
    this(Node a, Node b, bool vertical, Keep keep, Signal!float pos, float minFirst, float minSecond)
    {
        assert(a.parent is null && b.parent is null, "node already has a parent");
        this.a = a;
        this.b = b;
        this.vertical = vertical;
        this.keep = keep;
        this.pos = pos is null ? signal(float.nan) : pos;
        this.minFirst = minFirst;
        this.minSecond = minSecond;
        start = this.pos.peek;
        divider = new Divider(vertical);
        divider.move = &moved;
        divider.reset = () { this.pos.set(start); };
        setChildren([a, divider, b]);
        effect(() {
            this.pos.get;
            markNeedsLayout();
        });
    }

    /// First pane size asked for by `pos` over `room`, before the limits.
    private float wanted(float room)
    {
        float v = pos.peek;
        if (isNaN(v))
        {
            return room / 2;
        }
        final switch (keep)
        {
        case Keep.first:
            return v;
        case Keep.second:
            return room - v;
        case Keep.ratio:
            return v * room;
        }
    }

    /// Writes first pane size `px` to `pos`, as `keep` measures it.
    private void moved(float px)
    {
        float room = divider.room;
        final switch (keep)
        {
        case Keep.first:
            pos.set(px);
            break;
        case Keep.second:
            pos.set(room - px);
            break;
        case Keep.ratio:
            pos.set(room > 0 ? px / room : 0.5f);
            break;
        }
    }

    /// Splits the space offered. Takes the full size offered, give it bounds.
    protected override Size performLayout(Constraints c)
    {
        float w = isInfinity(c.maxW) ? c.minW : c.maxW;
        float h = isInfinity(c.maxH) ? c.minH : c.maxH;
        Size ds = divider.layout(vertical ? Constraints(w, w, 0, h) : Constraints(0, w, h, h));
        float t = vertical ? ds.h : ds.w;
        float room = max(0f, (vertical ? h : w) - t);
        float lo = min(minFirst, room);
        float hi = max(lo, room - minSecond);
        float first = round(clamp(wanted(room), lo, hi));
        float second = room - first;
        divider.first = first;
        divider.lo = lo;
        divider.hi = hi;
        divider.room = room;
        if (vertical)
        {
            a.layout(Constraints.tight(Size(w, first)));
            b.layout(Constraints.tight(Size(w, second)));
            a.offset = Point.init;
            divider.offset = Point(0, first);
            b.offset = Point(0, first + t);
        }
        else
        {
            a.layout(Constraints.tight(Size(first, h)));
            b.layout(Constraints.tight(Size(second, h)));
            a.offset = Point.init;
            divider.offset = Point(first, 0);
            b.offset = Point(first + t, 0);
        }
        return Size(w, h);
    }

    /// Both panes clipped to their size, then the divider over them.
    override void paint(ref PaintContext ctx, Point origin)
    {
        foreach (Node n; children)
        {
            if (n is divider)
            {
                continue;
            }
            Point o = origin + n.offset;
            ctx.clipped(Rect(o.x, o.y, n.size.w, n.size.h), () { paintChild(ctx, origin, n); });
        }
        paintChild(ctx, origin, divider);
    }

    /// The divider first, as its grab band reaches over the panes.
    override Node hitTest(Point p, Point origin)
    {
        if (Rect(origin.x, origin.y, size.w, size.h).contains(p) == false)
        {
            return null;
        }
        if (Node hit = divider.hitTest(p, origin + divider.offset))
        {
            return hit;
        }
        return super.hitTest(p, origin);
    }
}

/// Split pane options, waiting for the panes.
struct SplitPaneSpec
{
    Signal!float pos; /// size asked for, as `keep` says, NaN for half each
    bool vertical;    /// panes stacked
    Keep keep;        /// what `pos` measures
    float minFirst;   /// smallest first pane size
    float minSecond;  /// smallest second pane size
    string accessName; /// divider name for screen readers

    /// Stores the options. Needed because `opCall` hides the struct literal.
    this(Signal!float pos, bool vertical, Keep keep, float minFirst, float minSecond, string accessName)
    {
        this.pos = pos;
        this.vertical = vertical;
        this.keep = keep;
        this.minFirst = minFirst;
        this.minSecond = minSecond;
        this.accessName = accessName;
    }

    /// The split pane over `a` and `b`.
    SplitPane opCall(Node a, Node b)
    {
        SplitPane n = new SplitPane(a, b, vertical, keep, pos, minFirst, minSecond);
        n.divider.accessName = accessName;
        return n;
    }
}

/// Two panes with a draggable divider: `splitPane(width, keep: Keep.first, minFirst: 120)(files, editor)`.
/// `pos` holds the size the user asked for, as `keep` measures it, and is written by drags. A double click or
/// Enter on the divider puts back its value from creation.
SplitPaneSpec splitPane(Signal!float pos = null, bool vertical = false, Keep keep = Keep.ratio, float minFirst = 40,
    float minSecond = 40, string accessName = null)
{
    return SplitPaneSpec(pos, vertical, keep, minFirst, minSecond, accessName);
}

/// Side by side, the left pane 200 px wide and kept so when the window resizes.
unittest
{
    Signal!float width = signal(200f);
    SplitPane p = splitPane(width, keep: Keep.first)(new Fixed(Size(10, 10)), new Fixed(Size(10, 10)));
}

// Halves by default, drags keep the grab offset and stop at the limits, Escape and a cancel put the size back, a
// double click resets, and the grab band reaches past the one pixel line.
unittest
{
    import dentrite.host : Host;
    import dentrite.signals : Scope, effectScope;
    import dentrite.widgets.menu : menuHost;

    Host h = menuHost(401, 200);
    scope (exit)
    {
        h.close();
    }
    Node left = new Fixed(Size(10, 10));
    Node right = new Fixed(Size(10, 10));
    Signal!float r = signal(float.nan);
    SplitPane p;
    scope Scope s = effectScope(() { p = splitPane(r, minFirst: 50, minSecond: 100)(left, right); });
    h.setRoot(p);
    h.frame();
    assert(left.bounds == Rect(0, 0, 200, 200) && right.bounds == Rect(201, 0, 200, 200));
    assert(p.divider.bounds == Rect(200, 0, 1, 200));

    h.inject(PointerKind.move, Point(197, 100));
    assert(p.divider.hovered, "the band reaches past the line");
    h.inject(PointerKind.down, Point(197, 100));
    h.inject(PointerKind.move, Point(247, 100));
    h.frame();
    assert(left.size.w == 250 && r.peek == 0.625f);
    h.inject(PointerKind.move, Point(1000, 100));
    h.frame();
    assert(left.size.w == 300, "stops where the second pane keeps 100 px");
    h.injectKey(Key.escape);
    h.frame();
    assert(left.size.w == 200 && p.divider.isDragging == false);
    h.inject(PointerKind.up, Point(1000, 100));

    h.inject(PointerKind.move, Point(200, 100));
    h.inject(PointerKind.down, Point(200, 100));
    h.inject(PointerKind.move, Point(0, 100));
    h.inject(PointerKind.up, Point(0, 100));
    h.frame();
    assert(left.size.w == 50, "stops at the first pane's minimum");
    h.inject(PointerKind.move, Point(50, 100));
    h.inject(PointerKind.down, Point(50, 100), 2);
    h.inject(PointerKind.up, Point(50, 100), 2);
    h.frame();
    assert(isNaN(r.peek) && left.size.w == 200, "a double click resets");
}

// Keys move the divider of stacked panes along its axis, Home and End go to the limits, Enter resets, and the
// accessibility value is the first pane's share.
unittest
{
    import dentrite.host : Host;
    import dentrite.signals : Scope, effectScope;
    import std.math : isClose;
    import dentrite.widgets.menu : menuHost;

    Host h = menuHost(300, 301);
    scope (exit)
    {
        h.close();
    }
    Node top = new Fixed(Size(10, 10));
    Node bottom = new Fixed(Size(10, 10));
    Signal!float r = signal(100f);
    SplitPane p;
    scope Scope s = effectScope(() {
        p = splitPane(r, vertical: true, keep: Keep.first, minFirst: 50, minSecond: 50)(top, bottom);
    });
    h.setRoot(p);
    h.frame();
    assert(top.size == Size(300, 100) && bottom.bounds == Rect(0, 101, 300, 200));
    h.setFocus(p.divider);
    h.injectKey(Key.left);
    h.injectKey(Key.down);
    h.frame();
    assert(r.peek == 110, "only the arrows along the axis move it");
    h.injectKey(Key.end);
    h.frame();
    assert(top.size.h == 250);
    AccessInfo a;
    p.divider.describe(a);
    assert(a.role == Role.separator && isClose(a.number, 250.0 / 3, 1e-6) && a.max == a.number);
    h.injectKey(Key.home);
    h.injectKey(Key.up);
    h.frame();
    assert(top.size.h == 50);
    h.injectKey(Key.enter);
    h.frame();
    assert(r.peek == 100 && top.size.h == 100);
}

// Keep.second holds the second pane's size while the window grows, and the clamp from a smaller window does not
// write the size asked for.
unittest
{
    import dentrite.host : Host;
    import dentrite.platform : Event, EventKind, Metrics;
    import dentrite.headless : HeadlessPlatform;
    import dentrite.signals : Scope, effectScope;
    import dentrite.widgets.menu : menuHost;

    Host h = menuHost(401, 200);
    scope (exit)
    {
        h.close();
    }
    void resize(int w)
    {
        (cast(HeadlessPlatform) h.platform).size = Metrics(w, 200, 1);
        Event e = Event(EventKind.resized);
        h.handle(e);
        h.frame();
    }

    Node main = new Fixed(Size(10, 10));
    Node side = new Fixed(Size(10, 10));
    Signal!float r = signal(150f);
    SplitPane p;
    scope Scope s = effectScope(() { p = splitPane(r, keep: Keep.second, minFirst: 100)(main, side); });
    h.setRoot(p);
    h.frame();
    assert(main.size.w == 250 && side.size.w == 150);
    resize(601);
    assert(main.size.w == 450 && side.size.w == 150);
    resize(201);
    assert(main.size.w == 100 && side.size.w == 100 && r.peek == 150);
    resize(401);
    assert(side.size.w == 150);
}
