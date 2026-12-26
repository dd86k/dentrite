/// Press on the selection of a text field: a click puts the caret there, a drag moves the selected text.
module dentrite.widgets.textgrab;

import dentrite.geom : Point, Rect;
import std.algorithm.comparison : max;
import std.math : abs;

/// State of such a press. The default is none.
struct TextGrab
{
    Point from;  /// where the press landed, window coordinates
    bool held;   /// the button is down since a press on the selection
    bool moving; /// the pointer went far enough, the text follows it
    bool lands;  /// the pointer is over the field, so a release drops the text

    /// Follows the pointer to window point `p`, moving text once it is `start` away from the press. `field` is the
    /// field's window rect. True while text moves.
    bool follow(Point p, Rect field, float start)
    {
        if (held == false)
        {
            return false;
        }
        moving = moving || max(abs(p.x - from.x), abs(p.y - from.y)) >= start;
        lands = moving && field.contains(p);
        return moving;
    }
}

// Text moves once the pointer went far enough, stays moving on the way back, and lands only over the field.
unittest
{
    Rect field = Rect(0, 0, 100, 20);
    TextGrab g;
    assert(g.follow(Point(50, 10), field, 4) == false, "nothing held");
    g = TextGrab(Point(10, 10), true);
    assert(g.follow(Point(13, 10), field, 4) == false && g.lands == false);
    assert(g.follow(Point(14, 10), field, 4) && g.lands);
    assert(g.follow(Point(14, 30), field, 4) && g.lands == false);
    assert(g.follow(Point(10, 10), field, 4) && g.lands);
}
