# 4. Widgets

Each widget has a module under `dentrite.widgets` and a builder of the same
name. The gallery (`examples/gallery/`) has a page per widget with every
option in use, so this chapter covers what they share.

## Common options

- Editing widgets take the `Signal` they edit, and write it on input.
- `enabled: () => ...` greys the widget out and stops input while false.
- `tooltip: "..."` shows text after the pointer rests on it.
- `variant: "..."` picks a theme variant, such as `"primary"`, `"danger"` or
  `"toolbar"` for buttons, `"muted"` or `"mono"` for labels.
- `onClick:` on buttons, and `onClose:` or `onActivate:` where it applies,
  are plain delegates.

<!-- src="examples/source/guide/widgets.d" from="Node exportForm(" -->
```d
/// Form over `s`: each widget takes the signal it edits.
Node exportForm(ExportSettings s)
{
    return column(gap: 10, cross: CrossAlign.start)(
        row(gap: 8)(label("Name"), sized(w: 200)(textBox(s.name, placeholder: "File name", accessName: "File name")),
            comboBox(["PNG", "JPEG", "WebP"], s.format, tooltip: "File type")),
        radioGroup(s.quality, label: (Quality q) => capitalize(q.to!string), horizontal: true),
        row(gap: 8)(label("Width"), sized(w: 200)(slider(s.width, 16, 4096, 16)), spinBox(s.width, 16, 4096, 16)),
        checkbox(s.keepAspect, "Keep the aspect ratio"),
        row(gap: 8)(
            button("Export", onClick: () { s.done.set(double.nan); }, icon: Icon.play, variant: "primary",
                enabled: () => s.name.get.length > 0, tooltip: "Writes the file"),
            sized(w: 160)(progressBar(() => s.done.get)),
        ),
        label(() => format("%s.%s at %d px, %s", s.name.get, s.format.get, s.width.get, s.quality.get), "muted"),
    );
}
```

The slider and the spin box share `s.width`, so either one moves the other.
`radioGroup` and `comboBox` over an enum signal list its members, with
`label:` to name them. A progress bar shows NaN as busy.

## The widgets

| Builder | Module | Gallery page |
|---|---|---|
| `label(text, selectable:)`, `label(() => text)` | `label` | Text |
| `button(caption, onClick:)` | `button` | Buttons |
| `link(text, url)`, `link(text, onActivate:)` | `link` | Links |
| `richText()("text ", span(text, variant), linkSpan(text, url))` | `richtext` | Rich text |
| `checkbox(signal, caption)` | `checkbox` | Check boxes |
| `radio(signal, option, caption)`, `radioGroup(signal)` | `radio` | Radio buttons |
| `textBox(signal, password:, maxLength:)` | `textbox` | Text boxes |
| `textArea(signal, wrap:)`, `textArea(document)` | `textarea` | Text areas |
| `spinBox(signal, min, max, step)` | `spinbox` | Spin boxes |
| `slider(signal, min, max, step)` | `slider` | Sliders |
| `colorPicker(signal, alpha:)`, `colorButton(signal, alpha:)` | `colorpicker` | Color pickers |
| `comboBox(items, signal)`, `comboBox(enumSignal)` | `combobox` | Combo boxes |
| `progressBar(() => fraction)` | `progress` | Progress bars |
| `iconView(icon)`, `imageView(image, fit)` | `icons`, `image` | Images |
| `tabs(signal)(tab(title, page)...)`, `tabBar(titles, signal)`, `tabBar(() => tabInfos, signal)` | `tabs` | Tabs |
| `listItem(onClick:, selected:, variant:)(content)` | `list` | Lists |

A link opens its address with the system's browser through `Host.openUrl`,
which apps can call too. `onActivate:` replaces that, for a link within the
app. A right click on a link with an address offers to copy it.

For a link in a sentence, use `richText`. It wraps strings, styled spans and
links as one text. A delegate returning the spans binds it to signals:

<!-- src="examples/source/guide/widgets.d" from="Node updateNote(" -->
```d
/// Line telling how many `updates` there are, with a link to install them.
Node updateNote(Signal!int updates)
{
    return richText("muted")(() => updates.get == 0 ? [span("Up to date.")] : [
        span(format("%d updates", updates.get), "strong"),
        span(" are ready. "),
        linkSpan("Install them", onActivate: () { updates.set(0); }),
        span(" or read the "),
        linkSpan("release notes", "https://example.org/notes"),
        span("."),
    ]);
}
```

Tab stops at each link. A press beside a link goes to what is below, such as
a list row.

`selectable: true` on a `label` or `richText` lets its text be selected and
copied, for an error message, a path or an address:
`label(() => error.get, wrap: true, selectable: true)`. A double click selects
a word, a triple click a line, and Ctrl+A, Ctrl+C and the context menu work
as in a text field. Copying past the ellipsis of an `elide:` label brings the
hidden rest along. Leave it off in buttons and list rows, as it takes their
presses. It is no Tab stop, so a dialog still opens with the focus on its
button.

A `colorButton` shows the `Color` in its signal and opens a picker for it. The
signal follows the picker at once, for a live preview, and Escape puts back
the color from before. `Color.hex` and `hexColor` write and read colors as
text, for a settings file.

Lists, trees and tables are in [chapter 5](05-collections.md); menus,
dialogs and tooltips in [chapter 6](06-commands.md).

`onMove:` on a `tabBar` lets a drag or Ctrl+Shift+PgUp and PgDn move a tab. A
finger holds the tab still first, as a swipe scrolls a strip wider than its
space.
Like `onClose:`, it only reports: reorder your list so tab `from` ends up at
`to`, and set the index signal to `to`.

## Setters

Builders return the node, and each node has setters for what changes after
it is built: `setText` and `setVariant` on labels, `setCaption`, `setIcon`
and `setEnabled` on buttons, `setTooltip` on every node. Drive them from an
effect when a binding option does not cover it:

<!-- src="examples/source/guide/widgets.d" from="Node runButton(" -->
```d
/// Tool bar button whose caption, icon and tooltip follow `running`.
Node runButton(Signal!bool running)
{
    Button b = button("Run", onClick: () { running.set(running.peek == false); }, variant: "toolbar");
    effect(() {
        bool on = running.get;
        b.setCaption(on ? "Pause" : "Run");
        b.setIcon(on ? Icon.pause : Icon.play);
        b.setTooltip(on ? "Pause the target" : "Run the target");
    });
    return b;
}
```

Some options are fixed when built. A text box's `password:`, for instance,
has no setter, while a text area has `setWrap`, `setReadOnly` and
`setLineNumbers`.

`maxLength:` caps the characters, counted as code points, that typing and
pasting bring into a text box. Text set through the signal may be longer.
A counter reads the signal, as any view does:
`progressBar(() => bio.get.count / 280.0)`, with `std.utf.count`.

Dragging selected text with the mouse moves it within its field, or copies
it when Ctrl is held at the release. Escape or a release outside the field
puts it back. Password boxes and read-only text areas do not take part.

A text area over a string signal joins its whole text into it on every
edit. For files, pass a `TextDocument` instead. Text areas showing the same
document share its undo history, `revision` counts edits for a modified
flag, and each area's `selection` follows its caret in effects.

Tabs stay in the text and reach to stops `tabWidth:` columns apart, by default
as many as `tabSpaces:`, the indent width. `tabSpaces:` above 0 also makes the
Tab key indent, with spaces unless `hardTabs:` is true. An app opening files can
set the area's `hardTabs` field to what each file uses, and `setTabWidth`
changes the stops.

A document colors its lines through a highlighter the app writes: a function
from a line to spans of `Token` kinds, whose colors come from the theme's
`textarea` section. A state passed from line to line carries block comments
and other constructs over line breaks. After an edit, the lines below are
highlighted again only until the state matches the one from before.
`setMarks` underlines ranges with a severity and shows their message as a
tooltip. F8 and Shift+F8 move the caret through the marks and show the message
there. A shortcut of the app on F8 comes first, and `area.nextMark()` does the
same from a command of yours. Marks move with edits until set again, here from
an effect on `revision`:

<!-- src="examples/source/guide/widgets.d" from="TextSpan[] lexIni(" -->
```d
/// Spans of a line of an INI file: comments, sections, then keys and values.
TextSpan[] lexIni(string line, ref uint state)
{
    if (line.startsWith("#"))
    {
        return [TextSpan(0, line.length, Token.comment)];
    }
    if (line.startsWith("["))
    {
        return [TextSpan(0, line.length, Token.keyword)];
    }
    ptrdiff_t eq = line.indexOf('=');
    return eq < 0 ? null : [TextSpan(0, eq, Token.attribute), TextSpan(eq + 1, line.length, Token.str)];
}
```

<!-- src="examples/source/guide/widgets.d" from="Node iniEditor(" -->
```d
/// Editor of INI file `doc`, colored, with an error under each line that is not a comment, a section or a key.
Node iniEditor(TextDocument doc)
{
    effect(() {
        doc.revision;
        TextMark[] bad;
        foreach (size_t i; 0 .. doc.lineCount)
        {
            string l = doc.line(i);
            uint state;
            if (l.length > 0 && lexIni(l, state) is null)
            {
                bad ~= TextMark(TextRange(TextPos(i, 0), TextPos(i, l.length)), Severity.error, "expected key = value");
            }
        }
        doc.setMarks(bad);
    });
    return textArea(doc, variant: "code", lineNumbers: true, highlighter: toDelegate(&lexIni));
}
```

A span can also name a style, `TextSpan(0, 4, Token.plain, "code")`, from the
theme's `[span.code]` section. A style sets a background, a text color, an
underline or a strike, and the font: `scale`, `mono`, `strong` and `italic`.
`TextSpan.wholeLine(name)` styles the line under its other spans, so emphasis in
a heading is as large as the heading. Its background fills the width of the text
area, on empty lines too, and `above` and `below` keep space around it. Lines of
one style that touch are one block:

<!-- src="examples/source/guide/widgets.d" from="TextSpan[] lexNote(" -->
```d
/// Spans of a line of a note: `#` headings, code blocks between lines of backticks, and *emphasis*.
TextSpan[] lexNote(string line, ref uint inCode)
{
    if (line.startsWith("```"))
    {
        inCode = 1 - inCode;
        return [TextSpan.wholeLine("codeBlock")];
    }
    if (inCode == 1)
    {
        return [TextSpan.wholeLine("codeBlock")];
    }
    TextSpan[] spans;
    if (line.startsWith("# "))
    {
        spans ~= TextSpan.wholeLine("heading1");
    }
    ptrdiff_t a = line.indexOf('*');
    ptrdiff_t b = line.indexOf('*', a + 1);
    if (a >= 0 && b > a)
    {
        spans ~= TextSpan(a, b + 1, Token.plain, "emphasis");
    }
    return spans;
}
```

Spans of a line do not overlap. Text that is both strong and emphasized takes a
style of its own, `strongEmphasis`. The built-in names are in
`SpanStyle.Variants`, others are variants the app adds, see
[chapter 8](08-themes.md).

Without an italic font, italic text is the upright font slanted. Weights are
never made up: strong `ui` text uses `uiStrong`, and strong `mono` text looks
regular until it has a font. `setFaces` gives a slot the real faces:

```d
w.setFaces(FontKind.ui, italic: FontFile("Inter-Italic.otf"), strongItalic: FontFile("Inter-SemiBoldItalic.otf"));
w.setFaces(FontKind.mono, strong: findFont("JetBrains Mono", FontWeight.bold));
```

## Accessibility

Widgets describe themselves to screen readers (enable with
`WindowOptions.accessibility`). A widget is named by its caption. One
without a caption, such as a text box, an icon button or a slider, needs an
`accessName:`, as `exportForm` gives the name box. Every builder takes it.
A label names the control it is for, and a click on it focuses that
control: `label("Name", for_: box)`. In an island, `ui.label("Name",
forNext: true)` does the same for the control declared next.
`label(() => status.get, live: Live.polite)` makes screen readers announce
its changes, for a status line. `Live.assertive` interrupts them, for
urgent alerts. A dock view exposes each stack as a tab list followed by a
pane named by the chosen tab, and choosing a tab from a screen reader
switches it. During a keyboard move it names where Enter would dock the
pane, in words from `moveWords`, which can be translated. Close buttons of
tabs, there and in a `tabBar`, are named by `closeWords`, "Close %s" unless
changed.
Text fields report where each character is, and screen readers can move
their caret and selection. A text area is described by the marks at its caret,
such as "Error: expected key = value, 1 of 2", in words from `markWords`. Table
rows expose a cell per column, with its row and column.

## Text fields

Text boxes and text areas have a context menu with Cut, Copy, Paste and
Select all, and Undo and Redo in text areas. The same actions are methods,
such as `box.copy()` and `area.paste()`, for a toolbar or a menu of your own.
`editWords` in `dentrite.widgets.editmenu` holds the labels, to translate
them, also for links and selectable text. A `contextMenu` around a single field
replaces its menu, and one around more content, such as a list row, leaves it.

On a touch screen, a double tap in a field selects a word and shows a handle
under each end, which a drag moves. A long press also opens the context menu,
and the handles show once it closes.

Focus on a field asks for an on-screen keyboard that fits it: digits for a
spin box, several lines for a text area, and `textBox(signal, kind:
TextKind.email)` for an address. `TextKind` lists the others.
