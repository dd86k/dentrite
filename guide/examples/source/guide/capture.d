/// Chapter 10: a node that takes the whole keyboard and mouse, such as the screen of a virtual machine.
module guide.capture;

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
