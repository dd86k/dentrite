/// Chapter 4: the common widgets bound to signals, and setters driven by effects.
module guide.widgets;

import dentrite.containers;
import dentrite.node;
import dentrite.signals;
import dentrite.widgets.button;
import dentrite.widgets.checkbox;
import dentrite.widgets.combobox;
import dentrite.widgets.icons;
import dentrite.widgets.label;
import dentrite.widgets.progress;
import dentrite.widgets.radio;
import dentrite.widgets.richtext;
import dentrite.widgets.slider;
import dentrite.widgets.spinbox;
import dentrite.widgets.textarea;
import dentrite.widgets.textbox;
import std.conv : to;
import std.format : format;
import std.functional : toDelegate;
import std.string : capitalize, indexOf, startsWith;

/// Export quality.
enum Quality
{
    draft,  /// fast
    normal, /// default
    best,   /// slow
}

/// Export settings: what the export dialog of an app would read.
final class ExportSettings
{
    Signal!string name;       /// output file
    Signal!Quality quality;   /// how hard to try
    Signal!int width;         /// pixels
    Signal!bool keepAspect;   /// height follows the width
    Signal!string format;     /// file type
    Signal!double done;       /// progress of the running export, NaN while starting

    /// Defaults.
    this()
    {
        name = signal("render");
        quality = signal(Quality.normal);
        width = signal(1920);
        keepAspect = signal(true);
        format = signal("PNG");
        done = signal(0.0);
    }
}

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

/// The link runs its action, and the text follows.
unittest
{
    import dentrite.host : Host;
    import guide.harness;

    Host h = testHost(300, 100);
    scope (exit)
    {
        h.close();
    }
    Signal!int updates = signal(3);
    scope Scope root = effectScope(() { h.setRoot(column()(updateNote(updates))); });
    h.frame();
    assert(shows(h, Role.label, "3 updates are ready. Install them or read the release notes."));
    h.click(Role.link, "Install them");
    h.frame();
    assert(updates.peek == 0 && shows(h, Role.label, "Up to date."));
}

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

/// Editor of note `doc`.
Node noteEditor(TextDocument doc)
{
    return textArea(doc, wrap: true, highlighter: toDelegate(&lexNote));
}

// Whole line spans follow the state from line to line.
unittest
{
    TextDocument d = new TextDocument("# A *b*\n```\n\n```\nc");
    noteEditor(d);
    assert(d.lineStyle(0) == "heading1" && d.spans(0) == [TextSpan(4, 7, Token.plain, "emphasis")]);
    assert(d.lineStyle(2) == "codeBlock" && d.lineStyle(3) == "codeBlock" && d.lineStyle(4) is null);
}

/// Widgets write their signals, and bindings read them.
unittest
{
    import dentrite.host : Host;
    import guide.harness;

    Host h = testHost(700, 300);
    scope (exit)
    {
        h.close();
    }
    ExportSettings s = new ExportSettings;
    Signal!bool running = signal(false);
    scope Scope root = effectScope(() { h.setRoot(column()(exportForm(s), runButton(running))); });
    h.frame();
    h.click(Role.radioButton, "Best");
    assert(s.quality.peek == Quality.best);
    h.click(Role.checkBox, "Keep the aspect ratio");
    assert(s.keepAspect.peek == false);
    s.width.set(640);
    h.frame();
    assert(shows(h, Role.label, "render.PNG at 640 px, best"));
    s.name.set("");
    h.frame();
    h.click(Role.button, "Export");
    assert(s.done.peek == 0, "disabled while the name is empty");
    h.click(Role.button, "Run");
    assert(running.peek && shows(h, Role.button, "Pause"));
}

// The INI editor colors lines and marks the bad ones again after each edit.
unittest
{
    import dentrite.host : Host;
    import guide.harness;

    Host h = testHost(400, 300);
    scope (exit)
    {
        h.close();
    }
    TextDocument doc = new TextDocument("# window\n[size]\nwidth = 640");
    scope Scope root = effectScope(() { h.setRoot(column()(iniEditor(doc))); });
    h.frame();
    assert(doc.spans(0)[0].token == Token.comment && doc.spans(2)[1].token == Token.str);
    assert(doc.marks.length == 0);
    doc.append("\nheight");
    assert(doc.marks.length == 1 && doc.marks[0].range.start.line == 3);
}
