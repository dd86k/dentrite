/// Chapter 10: a node that needs key releases and physical keys, such as the screen of a virtual machine.
module guide.keys;

import dentrite.node;

/// Sends every key to a guest while focused, except Right Ctrl, which lets go of the keyboard.
final class GuestKeys : Node
{
    private void delegate(Scancode scan, bool down) send; /// key change for the guest

    /// Creates a node calling `send` for each key that goes down or up.
    this(void delegate(Scancode scan, bool down) send)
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

    /// Takes the key, so Tab and shortcuts go to the guest too. The guest makes its own repeats.
    override bool onKey(ref const KeyEvent e)
    {
        if (e.scan == Scancode.none)
        {
            return false;
        }
        if (e.scan == Scancode.rightCtrl)
        {
            tree.services.setFocus(null);
            return true;
        }
        if (e.repeat == false)
        {
            send(e.scan, true);
        }
        return true;
    }

    /// Releases the key in the guest, also when the window lost focus.
    override void onKeyUp(ref const KeyEvent e)
    {
        if (e.scan != Scancode.rightCtrl)
        {
            send(e.scan, false);
        }
    }
}

/// The guest gets the release even after focus moved on.
unittest
{
    import dentrite.host : Host;
    import guide.harness : testHost;

    Host h = testHost();
    scope (exit)
    {
        h.close();
    }
    bool[Scancode] down;
    GuestKeys g = new GuestKeys((Scancode scan, bool on) { down[scan] = on; });
    h.setRoot(g);
    h.frame();
    h.setFocus(g);
    h.injectKey(Key.tab, 0, Scancode.tab);
    assert(down[Scancode.tab] && h.focused is g);
    h.injectKey(0, 0, Scancode.rightCtrl);
    assert(h.focused is null && down[Scancode.tab]);
    h.injectKeyUp(Scancode.tab);
    assert(down[Scancode.tab] == false);
}
