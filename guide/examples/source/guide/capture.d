/// Chapter 10: a node that takes the whole keyboard and mouse, such as the screen of a virtual machine.
module guide.capture;

import dentrite.image : Image;
import dentrite.node;

/// Mouse of a guest: a click captures it, Right Ctrl lets go.
final class GuestMouse : Node
{
    private void delegate(Point by, uint buttons) send; /// motion since the last call, and a bit per button held
    private uint buttons; /// buttons held in the guest

    /// Creates a node calling `send` for each motion and button change.
    this(void delegate(Point by, uint buttons) send)
    {
        this.send = send;
        interactive = true;
        focusable = true;
    }

    /// Fills the space it is offered.
    protected override Size performLayout(Constraints c)
    {
        return Size(c.maxW, c.maxH);
    }

    /// Captures on the first click, which the guest does not see, then forwards everything.
    override bool onPointer(ref const PointerEvent e)
    {
        if (pointerLocked == false)
        {
            if (e.kind == PointerKind.up && e.button == 1)
            {
                tree.services.lockPointer(this);
            }
            return true;
        }
        if (e.kind == PointerKind.down)
        {
            buttons |= 1 << e.button;
        }
        else if (e.kind == PointerKind.up)
        {
            buttons &= ~(1 << e.button);
        }
        send(e.delta, buttons);
        return true;
    }

    /// Takes the system's keys along with the mouse, and lets go of every button with it.
    override void onPointerLock(bool gained)
    {
        grabsKeys = gained;
        if (gained == false && buttons != 0)
        {
            buttons = 0;
            send(Point.init, 0);
        }
    }

    /// Lets go on Right Ctrl, and takes the other keys while captured.
    override bool onKey(ref const KeyEvent e)
    {
        if (pointerLocked == false)
        {
            return false;
        }
        if (e.scan == Scancode.rightCtrl)
        {
            tree.services.lockPointer(null);
        }
        return true;
    }
}

/// Screen of a guest that reports the cursor it wants.
final class GuestScreen : Node
{
    /// Creates a screen without a cursor until the guest sends one.
    this()
    {
        interactive = true;
        cursor = CursorShape.none;
    }

    /// Fills the space it is offered.
    protected override Size performLayout(Constraints c)
    {
        return Size(c.maxW, c.maxH);
    }

    /// Shows the guest's cursor, `w` by `h` straight alpha RGBA8 pixels pointing with `hotX, hotY`. A size of 0
    /// hides it.
    void guestCursor(const(ubyte)[] rgba, int w, int h, int hotX, int hotY)
    {
        cursorImage = new CursorImage(Image.fromStraight(rgba, w, h), hotX, hotY);
    }
}

/// The guest's cursor shows as it arrives, over a still pointer too.
unittest
{
    import dentrite.headless : HeadlessPlatform;
    import dentrite.host : Host;
    import guide.harness : testHost;

    Host h = testHost();
    scope (exit)
    {
        h.close();
    }
    HeadlessPlatform p = cast(HeadlessPlatform) h.platform;
    GuestScreen g = new GuestScreen;
    h.setRoot(g);
    h.frame();
    h.inject(PointerKind.move, Point(20, 20));
    assert(p.cursor == CursorShape.none);
    g.guestCursor(new ubyte[16 * 16 * 4], 16, 16, 3, 4);
    h.frame();
    assert(p.cursorImage.hotX == 3 && p.cursorImage.empty == false);
    g.guestCursor(null, 0, 0, 0, 0);
    h.frame();
    assert(p.cursorImage.empty);
}

/// A click captures the mouse, motion arrives as distances, and letting go releases the buttons.
unittest
{
    import dentrite.headless : HeadlessPlatform;
    import dentrite.host : Host;
    import guide.harness : testHost;

    Host h = testHost();
    scope (exit)
    {
        h.close();
    }
    HeadlessPlatform p = cast(HeadlessPlatform) h.platform;
    Point total;
    uint held;
    GuestMouse g = new GuestMouse((Point by, uint buttons) { total = total + by; held = buttons; });
    h.setRoot(g);
    h.frame();
    Point at = Point(20, 20);
    h.inject(PointerKind.move, at);
    h.inject(PointerKind.down, at);
    h.inject(PointerKind.up, at);
    h.frame();
    assert(p.pointerLocked && p.keysGrabbed && held == 0);
    h.injectMotion(Point(300, -500));
    h.inject(PointerKind.down, at);
    assert(total == Point(300, -500) && held == 1 << 1);
    h.injectKey(0, 0, Scancode.rightCtrl);
    h.frame();
    assert(p.pointerLocked == false && p.keysGrabbed == false && held == 0);
}
