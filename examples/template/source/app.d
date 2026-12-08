/// Skeleton of a dentrite application: one window, embedded fonts.
module app;

import dentrite.containers;
import dentrite.signals;
import dentrite.text : FontFile, FontKind;
import dentrite.widgets.button;
import dentrite.widgets.label;
import dentrite.window;
import std.format : format;

/// Opens the window and runs until it closes.
void main()
{
    WindowOptions o;
    o.title = "Template";
    o.width = 480;
    o.height = 320;
    o.fontFiles[FontKind.ui] = FontFile(data: cast(immutable(ubyte)[]) import("Inter-Regular.otf"));
    o.fontFiles[FontKind.uiStrong] = FontFile(data: cast(immutable(ubyte)[]) import("Inter-SemiBold.otf"));
    o.fontFiles[FontKind.mono] = FontFile(data: cast(immutable(ubyte)[]) import("JetBrainsMono-Regular.ttf"));
    scope Window w = new Window(o);

    Signal!int count = signal(0);
    scope Scope root = effectScope(() {
        w.setRoot(pad(all: 16)(column(gap: 8, cross: CrossAlign.start)(
            label(() => format("Count: %d", count.get)),
            button("Add one", onClick: () { count.set(count.peek + 1); }),
        )));
    });
    w.run();
}
