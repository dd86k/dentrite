/// Default context menu of text fields, selectable text and links: Cut, Copy, Paste and Select all, with Undo and Redo
/// where the field has them, and Copy link.
module dentrite.widgets.editmenu;

import dentrite.command : command;
import dentrite.node;
import dentrite.overlay : Side;
import dentrite.widgets.menu : Menu, MenuItem, menuSeparator;

/// Labels of the menu, `&` before the mnemonic letter.
struct EditWords
{
    string undo = "&Undo";            /// takes back the last edit
    string redo = "&Redo";            /// does it again
    string cut = "Cu&t";              /// moves the selection to the clipboard
    string copy = "&Copy";            /// copies the selection
    string paste = "&Paste";          /// inserts the clipboard text
    string selectAll = "Select &all"; /// selects the whole text
    string copyLink = "Copy &link";   /// copies the address of a link
}

/// Labels for every such menu, read each time a menu opens. Set it on the UI thread to translate them.
EditWords editWords;

/// Text with a selection to copy.
interface CopyTarget
{
    /// Copies the selected text to the clipboard.
    void copy();
    /// Selects the whole text.
    void selectAll();
    /// True if there is a selection that may be copied.
    bool canCopy();
}

/// Text field with a selection to cut, copy and paste.
interface EditTarget : CopyTarget
{
    /// Copies the selected text to the clipboard, then deletes it.
    void cut();
    /// Replaces the selection with the clipboard text, if it has any.
    void paste();
    /// True if there is a selection that may be cut.
    bool canCut();
    /// True if the text can be edited. Says nothing about the clipboard.
    bool canPaste();
}

/// Text field with a history.
interface UndoTarget
{
    /// Goes back one step.
    void undo();
    /// Redoes the last undone step.
    void redo();
    /// True if there is something to undo.
    bool canUndo();
    /// True if there is something to redo.
    bool canRedo();
}

/// The menu of one field, text or link, made again each time it opens.
final class EditMenu
{
    private CopyTarget target;       /// text it acts on, null for a link alone
    private void delegate() onClose; /// runs after closing
    private Menu menu;               /// the menu while open, else null

    /// Menu for `target`, null for a link alone. `onClose` runs after it closed and gave focus back, before the chosen
    /// item runs.
    this(CopyTarget target, void delegate() onClose = null)
    {
        this.target = target;
        this.onClose = onClose;
    }

    /// True while open, also while focus moves to it and back.
    bool isOpen() const
    {
        return menu !is null;
    }

    /// Opens on `t` below window rect `r`, or above without room, with the first item highlighted for `keyboard`.
    /// `url` is the address of the link there, null for none.
    void open(Tree t, Rect r, bool keyboard, string url = null)
    {
        close();
        menu = new Menu(items(t.services, url));
        menu.onClose = &closed;
        menu.openAt(t, r, Side.below, keyboard);
    }

    /// Closes the menu. Does nothing if closed.
    void close()
    {
        if (menu !is null)
        {
            menu.close();
        }
    }

    /// Closes the menu of a field leaving the tree, which does not get focus back.
    void drop()
    {
        if (menu !is null)
        {
            menu.popup.focus = false;
            menu.close();
        }
    }

    /// Items with their states as of now. Copying `url` uses the clipboard of `sv`.
    private Node[] items(Services sv, string url)
    {
        Node[] a;
        if (url.length > 0)
        {
            a ~= item(editWords.copyLink, () { sv.setClipboard(url); }, null, sv !is null);
        }
        if (target is null)
        {
            return a;
        }
        if (a.length > 0)
        {
            a ~= menuSeparator();
        }
        EditTarget field = cast(EditTarget) target;
        if (UndoTarget u = field is null ? null : cast(UndoTarget) target)
        {
            a ~= item(editWords.undo, &u.undo, "Ctrl+Z", field.canPaste && u.canUndo);
            a ~= item(editWords.redo, &u.redo, "Ctrl+Y", field.canPaste && u.canRedo);
            a ~= menuSeparator();
        }
        if (field !is null)
        {
            a ~= item(editWords.cut, &field.cut, "Ctrl+X", field.canCut);
        }
        a ~= item(editWords.copy, &target.copy, "Ctrl+C", target.canCopy);
        if (field !is null)
        {
            a ~= item(editWords.paste, &field.paste, "Ctrl+V", field.canPaste);
            a ~= menuSeparator();
        }
        a ~= item(editWords.selectAll, &target.selectAll, "Ctrl+A", true);
        return a;
    }

    /// Item running `action` if `on`.
    private MenuItem item(string label, void delegate() action, string keys, bool on)
    {
        return new MenuItem(command(label, action, keys, enabled: () => on));
    }

    /// Forgets the closed menu and tells the field.
    private void closed()
    {
        menu = null;
        if (onClose !is null)
        {
            onClose();
        }
    }
}

/// True if a context menu around `field` holds nothing else, through wrappers with one child such as `sized`. It
/// then replaces the field's own.
bool menuReplaced(Node field)
{
    for (Node n = field.parent; n !is null && n.children.length == 1; n = n.parent)
    {
        if (n.hasContextMenu)
        {
            return true;
        }
    }
    return false;
}

// Right click menu of a text box: a press outside the selection moves the caret, one on it keeps it, the selection
// stays lit under the menu, and each item edits the bound value with focus back in the box.
unittest
{
    import dentrite.containers : column, sized;
    import dentrite.host : Host;
    import dentrite.signals : Signal, signal;
    import dentrite.widgets.menu : clickOn, menuHost;
    import dentrite.widgets.textbox : TextBox, textBox;

    Host h = menuHost();
    scope (exit)
    {
        h.close();
    }
    Signal!string v = signal("hello world");
    TextBox b = textBox(v);
    h.setRoot(column()(sized(w: 300)(b)));
    h.frame();

    clickOn(h, b, 3);
    assert(b.menuOpen && b.focused == false && b.caret == 11 && b.anchor == 11, "caret at the press");
    h.injectKey('v', Mod.ctrl);
    assert(b.menuOpen == false && b.focused && v.peek == "hello world", "an empty clipboard changes nothing");

    b.anchor = 0;
    b.caret = 5;
    h.frame();
    Point on = b.bounds.pos + Point(15, 10);
    h.inject(PointerKind.down, on, 1, 3);
    h.inject(PointerKind.up, on, 1, 3);
    h.frame();
    assert(b.menuOpen && b.anchor == 0 && b.caret == 5 && b.line.lit, "the selection stays and shows");
    h.injectKey('t');
    assert(v.peek == " world" && h.clipboard == "hello" && b.focused && b.menuOpen == false, "Cut");

    h.injectKey(Key.menu);
    h.injectKey('p');
    assert(v.peek == "hello world" && b.caret == 5, "Paste");
    h.injectKey(Key.f10, Mod.shift);
    h.injectKey('a');
    assert(b.anchor == 0 && b.caret == 11, "Select all");
    h.injectKey(Key.menu);
    h.injectKey('c');
    assert(h.clipboard == "hello world" && b.anchor == 0 && b.caret == 11, "Copy");
}

// A password offers no cut or copy, a read only area no edits, a disabled box no menu, and an area undoes.
unittest
{
    import dentrite.containers : column, sized;
    import dentrite.host : Host;
    import dentrite.overlay : Stage;
    import dentrite.signals : Signal, signal;
    import dentrite.widgets.menu : MenuList, clickOn, menuHost;
    import dentrite.widgets.textarea : TextArea, textArea;
    import dentrite.widgets.textbox : TextBox, textBox;

    Host h = menuHost();
    scope (exit)
    {
        h.close();
    }
    Signal!string v = signal("one");
    TextBox secret = textBox(signal("abc"), password: true);
    TextBox off = textBox(v, enabled: () => false);
    TextArea log = textArea(v, readOnly: true);
    TextArea area = textArea(v);
    h.setRoot(column()(secret, off, sized(h: 60)(log), sized(h: 60)(area)));
    h.frame();

    /// Labels of the enabled items of the open menu.
    string[] offered()
    {
        string[] a;
        MenuList l = cast(MenuList) h.focused;
        assert(l !is null, "a menu has the focus");
        foreach (Node k; l.children)
        {
            MenuItem it = cast(MenuItem) k;
            if (it !is null && it.isEnabled)
            {
                a ~= it.text;
            }
        }
        return a;
    }

    h.setFocus(secret);
    secret.selectAll();
    h.frame();
    Point dots = secret.bounds.pos + Point(9, 10);
    h.inject(PointerKind.down, dots, 1, 3);
    assert(offered == ["Paste", "Select all"] && secret.anchor == 0 && secret.caret == 3);
    h.injectKey(Key.escape);

    clickOn(h, off, 3);
    assert(off.menuOpen == false && (cast(Stage) h.tree.root).popups.length == 0);

    h.setFocus(log);
    log.selectAll();
    h.injectKey(Key.menu);
    assert(offered == ["Copy", "Select all"]);
    h.injectKey(Key.escape);

    h.setFocus(area);
    area.selectAll();
    h.injectText("two");
    h.injectKey(Key.menu);
    assert(offered == ["Undo", "Paste", "Select all"]);
    h.injectKey('u');
    assert(v.peek == "one" && area.focused);
    h.injectKey(Key.menu);
    assert(offered == ["Redo", "Cut", "Copy", "Paste", "Select all"], "the undone selection is back");
    h.injectKey('r');
    assert(v.peek == "two");
}

// A context menu around a field alone replaces the default one, through wrappers too. One around more content does
// not. A field that leaves the tree takes its open menu along.
unittest
{
    import dentrite.containers : column, sized;
    import dentrite.host : Host;
    import dentrite.overlay : Stage;
    import dentrite.signals : signal;
    import dentrite.widgets.menu : ContextMenu, clickOn, contextMenu, menuHost, menuItem;
    import dentrite.widgets.textarea : TextArea, textArea;
    import dentrite.widgets.textbox : TextBox, textBox;

    Host h = menuHost();
    scope (exit)
    {
        h.close();
    }
    TextArea own = textArea(signal("own"));
    TextBox inside = textBox(signal("inside"));
    TextBox next = textBox(signal("next"));
    ContextMenu alone = contextMenu(menuItem("&Mine", () {}))(sized(h: 60)(own));
    ContextMenu wide = contextMenu(menuItem("&Row", () {}))(column()(inside, next));
    h.setRoot(column()(alone, wide));
    h.frame();
    clickOn(h, own, 3);
    assert(alone.menu.isOpen && own.menuOpen == false);
    h.injectKey(Key.escape);
    clickOn(h, inside, 3);
    assert(wide.menu.isOpen == false && inside.menuOpen);
    h.setRoot(textBox(signal("new")));
    h.frame();
    assert(inside.menuOpen == false && h.focused is null && (cast(Stage) h.tree.root).popups.length == 0);
}
