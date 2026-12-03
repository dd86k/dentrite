/// Font dialog: a modal dialog picking a family, a style and a size, with a preview. Family and style names show
/// in their own faces.
module dentrite.widgets.fontdialog;

import dentrite.containers : CrossAlign, column, expanded, panel, pad, row, scroll, sized;
import dentrite.fontfind;
import dentrite.host : Host;
import dentrite.node;
import dentrite.signals : Signal, effect, signal, untracked;
import dentrite.text : FontFile;
import dentrite.widgets.dialog : Dialog, dialog;
import dentrite.widgets.label : Label, label;
import dentrite.widgets.list : VirtualList, listItem, virtualList;
import dentrite.widgets.spinbox : spinBox;
import dentrite.widgets.textbox : textBox;
import std.uni : sicmp, toLower;

/// Preview text of a font dialog without one given.
enum string defaultSample = "The quick brown fox jumps over the lazy dog 0123456789";

/// Size of family and style names in the lists.
private enum float rowSize = 15;

/// Font picked in a font dialog.
struct FontChoice
{
    string family;   /// family name
    FontFace face;   /// face in the family, `face.file` to load it
    float size = 13; /// size in logical pixels
}

/// Font dialog. Build it once with `fontDialog(...)`, then `open` it as needed. The installed families are read on
/// the first open.
final class FontDialog
{
    Dialog dialog;                    /// dialog box, with Cancel and OK buttons
    void delegate(FontChoice) onPick; /// runs with the picked font after OK

    private Signal!string family;   /// selected family name
    private Signal!string style;    /// `faceKey` of the selected face
    private Signal!float size;      /// selected size
    private Signal!string search;   /// family filter
    private Signal!(FontFamily[]) all; /// families to pick from
    private size_t[string] index;   /// index in `all` by lowercase name
    private FontFamily[] delegate() source; /// families read on the first open, installed ones when null
    private VirtualList!(string, FontFamily) families; /// family rows
    private FamilyView familyView;  /// family list view, scrolling to the selection on open
    private ushort weight = FontWeight.regular; /// weight the style follows when the family changes
    private bool italic;            /// slant the style follows when the family changes
    private string picked;          /// style set by a family change, not by the user, so `weight` and `italic` stay

    /// Creates the dialog showing `sample` in the picked font, sizes from `minSize` to `maxSize`.
    this(string title, string sample, float minSize, float maxSize, FontFamily[] delegate() source,
        void delegate(FontChoice) onPick)
    {
        this.source = source;
        this.onPick = onPick;
        family = signal("");
        style = signal("");
        size = signal(13f);
        search = signal("");
        all = signal!(FontFamily[])(null);
        families = virtualList!(string, FontFamily)(items: &shown, key: (FontFamily f) => f.name,
            row: (FontFamily delegate() f) => familyRow(f), selected: family,
            onActivate: (FontFamily f) { dialog.close(1); }, text: (FontFamily f) => f.name);
        VirtualList!(string, FontFace) styles = virtualList!(string, FontFace)(items: () => current().faces,
            key: (FontFace f) => faceKey(f), row: (FontFace delegate() f) => faceRow(f), selected: style,
            onActivate: (FontFace f) { dialog.close(1); }, text: (FontFace f) => styleName(f));
        familyView = new FamilyView(scroll()(families), families);
        Label preview = label(sample, wrap: true);
        effect(() {
            FontFace f = face();
            float s = size.get;
            untracked(() { preview.setFont(f.file, s); });
        });
        effect(() {
            string k = style.get;
            untracked(() {
                FontFace f = face();
                if (k != picked && faceKey(f) == k)
                {
                    weight = f.weight;
                    italic = f.italic;
                }
            });
        });
        effect(() {
            FontFamily f = current();
            untracked(() {
                foreach (ref const FontFace c; f.faces)
                {
                    if (style.peek != picked && faceKey(c) == style.peek)
                    {
                        return;
                    }
                }
                picked = faceKey(f.closest(cast(FontWeight) weight, italic));
                style.set(picked);
            });
        });

        Node content = column(gap: 10)(
            textBox(search, placeholder: "Search", accessName: "Search families"),
            row(gap: 12, cross: CrossAlign.start)(
                expanded(column(gap: 4)(
                    label("Family", "heading", for_: families),
                    sized(h: 232)(panel(variant: "pane")(familyView)),
                )),
                sized(w: 170)(column(gap: 4)(
                    label("Style", "heading", for_: styles),
                    sized(h: 160)(panel(variant: "pane")(scroll()(styles))),
                    label("Size", "heading"),
                    spinBox(size, minSize, maxSize, 1f, decimals: 0, accessName: "Size"),
                )),
            ),
            label("Preview", "heading"),
            sized(h: 96)(panel(variant: "pane")(scroll()(pad(all: 8)(preview)))),
        );
        dialog = .dialog(title, buttons: ["Cancel", "OK"], primary: 1, width: 560, onClose: (int b) {
            if (b == 1 && this.onPick !is null)
            {
                this.onPick(choice());
            }
        })(content);
        effect(() { dialog.button(1).setEnabled(current().faces.length > 0); });
    }

    /// Font selected in the dialog, `FontChoice.init` before any family is.
    FontChoice choice()
    {
        FontFamily f = current();
        return f.faces.length == 0 ? FontChoice.init : FontChoice(f.name, face(), size.peek);
    }

    /// True while open.
    bool isOpen()
    {
        return dialog.isOpen;
    }

    /// Opens over the window of `t` with the last choice, the first family the first time.
    void open(Tree t)
    {
        load();
        if (family.peek.length == 0 && all.peek.length > 0)
        {
            family.set(all.peek[0].name);
        }
        show(t);
    }

    /// Opens over the window of `t` with `current` selected where its family is installed.
    void open(Tree t, FontChoice current)
    {
        load();
        if (size_t* i = current.family.toLower in index)
        {
            FontFamily f = all.peek[*i];
            if (current.face.weight > 0)
            {
                weight = current.face.weight;
                italic = current.face.italic;
            }
            FontFace c = f.closest(cast(FontWeight) weight, italic);
            foreach (ref const FontFace x; f.faces)
            {
                if (x.file == current.face.file
                    || (current.face.style.length > 0 && sicmp(x.style, current.face.style) == 0))
                {
                    c = x;
                    break;
                }
            }
            weight = c.weight;
            italic = c.italic;
            picked = faceKey(c);
            style.set(picked);
            family.set(f.name);
        }
        if (current.size > 0)
        {
            size.set(current.size);
        }
        open(t);
    }

    /// Opens over the window of `h`, see `open(Tree)`.
    void open(Host h)
    {
        open(h.tree);
    }

    /// Opens over the window of `h` with `current` selected, see `open(Tree, FontChoice)`.
    void open(Host h, FontChoice current)
    {
        open(h.tree, current);
    }

    /// Closes without picking.
    void close()
    {
        dialog.close();
    }

    /// Reads the families on the first call.
    private void load()
    {
        if (all.peek !is null)
        {
            return;
        }
        FontFamily[] list = source !is null ? source() : fontFamilies();
        foreach (size_t i, ref const FontFamily f; list)
        {
            index[f.name.toLower] = i;
        }
        all.set(list);
    }

    /// Opens with the search cleared, the selected family scrolled into view.
    private void show(Tree t)
    {
        search.set("");
        familyView.pending = true;
        familyView.markNeedsLayout();
        dialog.open(t);
    }

    /// Families whose name holds the search text, ignoring case. Tracked.
    private FontFamily[] shown()
    {
        import std.algorithm.searching : canFind;
        import std.uni : asLowerCase;

        string s = search.get.toLower;
        FontFamily[] list = all.get;
        if (s.length == 0)
        {
            return list;
        }
        FontFamily[] found;
        foreach (ref FontFamily f; list)
        {
            if (f.name.asLowerCase.canFind(s))
            {
                found ~= f;
            }
        }
        return found;
    }

    /// Selected family, `FontFamily.init` when none is. Tracked.
    private FontFamily current()
    {
        string name = family.get;
        FontFamily[] list = all.get;
        size_t* i = name.toLower in index;
        return i is null || *i >= list.length ? FontFamily.init : list[*i];
    }

    /// Selected face of the selected family, its closest to the last weight and slant if none is. Tracked.
    private FontFace face()
    {
        FontFamily f = current();
        string k = style.get;
        foreach (ref const FontFace c; f.faces)
        {
            if (faceKey(c) == k)
            {
                return c;
            }
        }
        return f.closest(cast(FontWeight) weight, italic);
    }

    /// Row of family `f`, its name in its own regular face.
    private Node familyRow(FontFamily delegate() f)
    {
        FaceName name = new FaceName(label(() => f().name));
        effect(() {
            FontFile file = f().closest().file;
            untracked(() { name.setFont(file); });
        });
        return listItem(onClick: () { family.set(f().name); }, selected: () => family.get == f().name)(name);
    }

    /// Row of face `f`, its style name in that face.
    private Node faceRow(FontFace delegate() f)
    {
        FaceName name = new FaceName(label(() => styleName(f())));
        effect(() {
            FontFile file = f().file;
            untracked(() { name.setFont(file); });
        });
        return listItem(onClick: () { style.set(faceKey(f())); }, selected: () => style.get == faceKey(f()))(
            name);
    }
}

/// Key of face `f` in its family: its style name, else its file.
private string faceKey(const FontFace f)
{
    return f.style.length > 0 ? f.style : f.file.path;
}

/// Name shown for face `f`: its style name, else `Regular` or `Italic`.
private string styleName(const FontFace f)
{
    return f.style.length > 0 ? f.style : f.italic ? "Italic" : "Regular";
}

/// Family or style name in its own font, or in the label's style font when that font lacks its characters or
/// does not open, such as a CJK font without Latin letters.
private final class FaceName : Node
{
    private Label name;   /// label showing the name
    private FontFile file; /// font to show it in
    private bool checked; /// `file` was tried on the current name

    /// Wraps `name`.
    this(Label name)
    {
        this.name = name;
        add(name);
    }

    /// Shows the name in font `f` if it can.
    void setFont(FontFile f)
    {
        file = f;
        checked = false;
        markNeedsLayout();
    }

    /// Picks the font once per `setFont`, then the label at the size of `c`.
    protected override Size performLayout(Constraints c)
    {
        if (checked == false)
        {
            checked = true;
            FontFile use;
            try
            {
                if (tree.text.covers(tree.text.addFont(file), name.text))
                {
                    use = file;
                }
            }
            catch (Exception)
            {
            }
            name.setFont(use, rowSize);
        }
        return children[0].layout(c);
    }
}

/// View around the family list that scrolls the selected family into view in the layout after an open.
private final class FamilyView : Node
{
    bool pending; /// scroll at the next layout
    private VirtualList!(string, FontFamily) list; /// family list in the view

    /// Wraps `view`, the scroll view holding `list`.
    this(Node view, VirtualList!(string, FontFamily) list)
    {
        this.list = list;
        add(view);
    }

    /// The view at the size of `c`, then the selection revealed if pending.
    protected override Size performLayout(Constraints c)
    {
        Size s = children[0].layout(c);
        if (pending)
        {
            pending = false;
            ptrdiff_t i = list.selectedIndex;
            if (i >= 0)
            {
                list.reveal(i);
            }
        }
        return s;
    }
}

/// Closed font dialog: `fontDialog(onPick: (FontChoice c) { h.setFont(FontKind.ui, c.face.file); })`, then
/// `open(h)`, or `open(h, current)` to start from a font. `families` replaces the installed families, such as
/// `() => fontFamiliesIn(["fonts"])` for the fonts an app ships with.
FontDialog fontDialog(string title = "Font", void delegate(FontChoice) onPick = null, string sample = defaultSample,
    float minSize = 6, float maxSize = 96, FontFamily[] delegate() families = null)
{
    return new FontDialog(title, sample, minSize, maxSize, families, onPick);
}

// Opening selects the given font, searching filters families, a family change keeps the closest style, and OK
// picks while Cancel does not.
unittest
{
    import dentrite.containers : column;
    import dentrite.widgets.button : button;
    import dentrite.widgets.menu : clickOn, menuHost;
    import std.path : buildPath;

    Host h = menuHost(800, 600);
    scope (exit)
    {
        h.close();
    }
    h.setRoot(column()(button("Font")));
    h.frame();
    FontChoice[] picks;
    FontDialog d = fontDialog(onPick: (FontChoice c) { picks ~= c; }, families: () => fontFamiliesIn(["fonts"]));
    string semi = buildPath("fonts", "Inter-SemiBold.otf");
    d.open(h, FontChoice("inter", FontFace(FontFile(semi)), 20));
    h.frame();
    assert(d.isOpen);
    FontChoice c = d.choice();
    assert(c.family == "Inter" && c.face.file.path == semi && c.size == 20, "starts from the given font");

    d.search.set("mono");
    h.frame();
    assert(d.shown().length == 1 && d.shown()[0].name == "JetBrains Mono");
    Node row = d.families["JetBrains Mono"];
    assert(row !is null);
    clickOn(h, row);
    h.frame();
    c = d.choice();
    assert(c.family == "JetBrains Mono" && c.face.weight == 400, "the only face");
    d.family.set("Inter");
    h.frame();
    assert(d.choice().face.file.path == semi, "back to the style picked before");

    d.dialog.close(0);
    assert(picks.length == 0, "Cancel picks nothing");
    d.open(h);
    h.frame();
    assert(d.search.peek == "" && d.shown().length == 3, "the search clears");
    d.dialog.close(1);
    assert(picks.length == 1 && picks[0].family == "Inter" && picks[0].face.file.path == semi
        && picks[0].size == 20);
}

// Family rows show names in their own faces, and a family that does not open or lacks the letters of its name
// keeps the UI font.
unittest
{
    import dentrite.containers : column;
    import dentrite.text : FontKind, TextSystem;
    import dentrite.widgets.menu : menuHost;
    import std.path : buildPath;

    Host h = menuHost(800, 600);
    scope (exit)
    {
        h.close();
    }
    h.setRoot(column()());
    h.frame();
    FontFamily[] list = fontFamiliesIn(["fonts"]);
    list ~= FontFamily("Broken", [FontFace(FontFile("fonts/missing.ttf"), "Regular", 400)]);
    FontDialog d = fontDialog(families: () => list);
    d.open(h);
    h.frame();
    /// Height of the name in the row of family `name`.
    float height(string name)
    {
        return d.families[name].children[0].children[0].size.h;
    }

    TextSystem t = h.tree.text;
    float ui = t.lineHeight(FontKind.ui, 15);
    FontKind emoji = t.addFont(FontFile(buildPath("fonts", "NotoColorEmoji-Subset.ttf")));
    assert(t.lineHeight(FontKind.mono, 15) != ui && t.lineHeight(emoji, 15) != ui);
    assert(t.covers(emoji, "Noto Color Emoji") == false);
    assert(height("JetBrains Mono") == t.lineHeight(FontKind.mono, 15));
    assert(height("Noto Color Emoji") == ui);
    assert(height("Broken") == ui);
}

// Enter on either list presses OK.
unittest
{
    import dentrite.containers : column;
    import dentrite.widgets.menu : clickOn, menuHost;

    Host h = menuHost(800, 600);
    scope (exit)
    {
        h.close();
    }
    h.setRoot(column()());
    h.frame();
    FontChoice[] picks;
    FontDialog d = fontDialog(onPick: (FontChoice c) { picks ~= c; }, families: () => fontFamiliesIn(["fonts"]));
    d.open(h);
    h.frame();
    clickOn(h, d.families["JetBrains Mono"]);
    h.injectKey(Key.enter, 0);
    assert(d.isOpen == false && picks.length == 1 && picks[0].family == "JetBrains Mono");
    d.open(h);
    h.frame();
    h.injectKey(Key.tab, 0);
    h.injectKey(Key.tab, 0);
    assert(cast(VirtualList!(string, FontFace)) h.focused !is null);
    h.injectKey(Key.down, 0);
    h.injectKey(Key.enter, 0);
    assert(d.isOpen == false && picks.length == 2, "from the style list");
}

// OK runs an `onPick` set after the dialog is built.
unittest
{
    import dentrite.containers : column;
    import dentrite.widgets.menu : menuHost;

    Host h = menuHost(800, 600);
    scope (exit)
    {
        h.close();
    }
    h.setRoot(column()());
    h.frame();
    FontChoice[] picks;
    FontDialog d = fontDialog(families: () => fontFamiliesIn(["fonts"]));
    d.onPick = (FontChoice c) { picks ~= c; };
    d.open(h);
    h.frame();
    d.dialog.close(1);
    assert(picks.length == 1 && picks[0].family.length > 0);
}
