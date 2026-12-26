/// Tree view: a hierarchy shown as indented rows that expand and collapse, over a virtual list.
///
/// The tree reads its data through delegates, so nodes stay in the app's own types. Only the rows of expanded
/// nodes are listed, and only the rows in view exist as nodes. Keys must be unique across the whole tree.
module dentrite.widgets.tree;

import core.time : MonoTime, msecs;
import dentrite.containers : ScrollView, scroll;
import dentrite.access : contentText, textOnly;
import dentrite.node;
import dentrite.signals;
import dentrite.widgets.icons : Icon, paintIcon;
import dentrite.widgets.list : ListStyle, VirtualList, virtualList;
import std.algorithm.comparison : clamp, max, min;
import std.algorithm.searching : canFind;
import std.math : abs, floor, round;

/// Look of tree rows. Backgrounds and padding come from `ListStyle`.
struct TreeStyle
{
    enum section = "tree"; /// section name in theme files

    Color arrow = Color(0x99, 0x99, 0x99, 0xff);      /// expand arrow
    Color arrowHover = Color(0xee, 0xee, 0xee, 0xff); /// expand arrow under the pointer
    float indent = 16;   /// width of a level, also the arrow column
    float arrowSize = 8; /// size of the expand arrow
    Color drop = Color(0x4c, 0x8d, 0xf6, 0xff); /// line or box showing where dragged nodes land
    float dragStart = 4;    /// pointer travel that turns a press into a drag, with `TreeView.onMove`
    float dragReach = 10;   /// distance from the top and bottom of the view where a drag scrolls
    float dragExpand = 600; /// milliseconds a drag is held on a collapsed node before it expands
}

/// One listed row of a tree.
struct TreeEntry(T)
{
    T item;            /// app item shown in this row
    size_t depth;      /// nesting level, 0 for the roots
    size_t parent = size_t.max; /// row index of the parent, `size_t.max` for a root
    bool expandable;   /// has children
    bool expanded;     /// children are listed below
}

/// Row index standing for the place above the roots.
private enum size_t noRow = size_t.max;

/// Move of tree nodes: take `items` out of the data, then put them at `index` of what is left in `parent`.
struct TreeMove(T)
{
    T[] items;    /// moved nodes in row order, none inside another
    T parent;     /// new parent, unset when `atRoot`
    bool atRoot;  /// they become roots
    size_t index; /// place among the children of `parent`, or the roots, not counting `items`
}

/// Tree over app data. Build it with `treeView`.
///
/// With `onMove` set, a mouse drag moves the pressed node, or every selected one when it is selected. Touches and
/// pens hold still first, as their drags scroll. The top and bottom of a row drop beside it, the middle inside it,
/// and below the last of its siblings the pointer's x picks the level. Escape cancels. Alt+Up and Alt+Down move the
/// current node among its siblings, Alt+Right into the sibling above and Alt+Left out after its parent.
final class TreeView(K, T) : Node
{
    /// Runs to move nodes, null for a tree that stays put. The tree only reports, so update the data, whose signals
    /// `roots` and `children` must read. The new parent expands.
    void delegate(TreeMove!T) onMove;
    /// True if a move may happen, null for all. Asked for each place a drag passes over, before any mark shows.
    bool delegate(TreeMove!T) canMove;
    VirtualList!(K, TreeEntry!T) list; /// virtual list showing the listed rows
    ScrollView view;                   /// scroll view around the list

    private T[] delegate() roots;          /// top nodes
    private T[] delegate(T) childrenOf;    /// children of a node
    private bool delegate(T) hasChildren;  /// true if a node has children, without listing them, or null
    private K delegate(T) keyOf;           /// node key
    private Signal!K selection;            /// selected key
    private void delegate(T) activated;    /// Enter or a double click on a leaf, or null
    private bool[K] open;                  /// expanded keys
    private Signal!uint changes;           /// bumped when `open` changes
    private TreeEntry!T[] entries;         /// rows listed last

    /// Where a drag would land, and where to show it.
    private static struct Drop
    {
        bool valid;       /// the drag may land there
        TreeMove!T move;  /// what the release does
        size_t row;       /// row the mark goes on
        bool into;        /// box around the row, else a line at its edge
        bool below;       /// line at the bottom edge, else the top
        size_t depth;     /// level the line starts at
    }

    private bool grabbed;       /// a press that may become a drag is held
    private bool dragging;      /// the press moved, `lifted` follows the pointer
    private bool waits;         /// the held press moves nodes only once it picked them up, see `HoldDrag`
    private bool carried;       /// the nodes were picked up by a hold, so they get an outline
    private bool resting;       /// the pointer has not moved since then
    private bool chooseLate;    /// the press was on one of several selected nodes, select it alone on release
    private K grabKey;          /// key of the pressed node
    private Point grabAt;       /// window point of the press
    private Point dragAt;       /// window point of the pointer while dragging
    private size_t[] lifted;    /// rows being moved, in order, none inside another
    private bool[] isTop;       /// row is in `lifted`, for each row
    private Drop drop;          /// place under the pointer
    private bool aimed;         /// `drop` holds for `aimedAt` and the rows
    private Point aimedAt;      /// pointer `drop` was found for, y in list coordinates
    private size_t holdRow = noRow; /// collapsed row the drag is held on, or `noRow`
    private MonoTime expandAt;  /// when `holdRow` expands
    private bool scrolling;     /// a scroll step is scheduled

    /// Creates a tree. Use `treeView`, which also builds the list.
    this(T[] delegate() roots, T[] delegate(T) childrenOf, bool delegate(T) hasChildren, K delegate(T) keyOf,
        Signal!K selection, void delegate(T) activated)
    {
        this.roots = roots;
        this.childrenOf = childrenOf;
        this.hasChildren = hasChildren;
        this.keyOf = keyOf;
        this.selection = selection;
        this.activated = activated;
        changes = signal(0u);
    }

    /// True if the node of `k` is expanded.
    bool isExpanded(K k)
    {
        return (k in open) !is null;
    }

    /// Lists the children of the node of `k`.
    void expand(K k)
    {
        if ((k in open) is null)
        {
            open[k] = true;
            changes.set(changes.peek + 1);
        }
    }

    /// Hides the children of the node of `k`. The children leave the selection, and the current node moves to
    /// the collapsed one when it was among them.
    void collapse(K k)
    {
        if ((k in open) is null)
        {
            return;
        }
        ptrdiff_t at = indexOf(k);
        ptrdiff_t sel = list.selectedIndex();
        bool moved = at >= 0 && sel > at && isUnder(sel, at);
        Signal!(K[]) multi = list.selectedKeys;
        batch(() {
            if (moved)
            {
                selection.set(k);
            }
            if (multi !is null && at >= 0)
            {
                deselectUnder(multi, at, moved);
            }
        });
        open.remove(k);
        changes.set(changes.peek + 1);
    }

    /// Expands or collapses the node of `k`.
    void toggle(K k)
    {
        if (isExpanded(k))
        {
            collapse(k);
        }
        else
        {
            expand(k);
        }
    }

    /// Rows listed now, in order.
    const(TreeEntry!T)[] rows()
    {
        return entries;
    }

    /// Row of the node of `k`, or -1 when it is not listed.
    ptrdiff_t indexOf(K k)
    {
        foreach (size_t i, ref TreeEntry!T e; entries)
        {
            if (keyOf(e.item) == k)
            {
                return i;
            }
        }
        return -1;
    }

    /// Drops the keys of the rows under row `at` from `multi`, adding row `at` when `add` is set.
    private void deselectUnder(Signal!(K[]) multi, size_t at, bool add)
    {
        bool[K] hidden;
        for (size_t j = at + 1; j < entries.length && isUnder(j, at); ++j)
        {
            hidden[keyOf(entries[j].item)] = true;
        }
        K k = keyOf(entries[at].item);
        K[] keep;
        bool has;
        foreach (K key; multi.peek)
        {
            if ((key in hidden) is null)
            {
                keep ~= key;
                has = has || key == k;
            }
        }
        if (add && has == false)
        {
            keep ~= k;
        }
        multi.set(keep);
    }

    /// True if row `i` is inside the children of row `ancestor`.
    private bool isUnder(size_t i, size_t ancestor)
    {
        for (size_t p = entries[i].parent; p != size_t.max; p = entries[p].parent)
        {
            if (p == ancestor)
            {
                return true;
            }
        }
        return false;
    }

    /// Rows of the roots and of every expanded node below them, read by the list effect.
    private TreeEntry!T[] flatten()
    {
        changes.get;
        TreeEntry!T[] rows;
        void walk(T[] items, size_t depth, size_t parent)
        {
            foreach (T it; items)
            {
                bool can = hasChildren !is null ? hasChildren(it) : childrenOf(it).length > 0;
                bool ex = can && (keyOf(it) in open) !is null;
                rows ~= TreeEntry!T(it, depth, parent, can, ex);
                if (ex)
                {
                    walk(childrenOf(it), depth + 1, rows.length - 1);
                }
            }
        }

        walk(roots(), 0, size_t.max);
        entries = rows;
        if (grabbed)
        {
            regrab();
        }
        return rows;
    }

    /// Follows the pressed and dragged nodes to their new rows, or ends the drag when the pressed one is gone.
    private void regrab()
    {
        if (indexOf(grabKey) < 0)
        {
            endDrag();
            return;
        }
        if (dragging)
        {
            lift(grabKey);
            holdRow = noRow;
            aimed = false;
            markNeedsPaint();
        }
    }

    /// Fills `lifted` with the node of `k`, or every selected node when it is one of them.
    private void lift(K k)
    {
        Signal!(K[]) multi = list.selectedKeys;
        bool[K] keys;
        if (multi !is null && multi.peek.canFind(k))
        {
            foreach (K key; multi.peek)
            {
                keys[key] = true;
            }
        }
        keys[k] = true;
        lifted = null;
        isTop = new bool[entries.length];
        size_t end = noRow; /// depth of the last lifted row while inside it
        foreach (size_t i, ref TreeEntry!T e; entries)
        {
            if (end != noRow && e.depth > end)
            {
                continue;
            }
            end = noRow;
            if ((keyOf(e.item) in keys) !is null)
            {
                lifted ~= i;
                isTop[i] = true;
                end = e.depth;
            }
        }
    }

    /// True if row `i` is a lifted one or inside one.
    private bool isLifted(size_t i)
    {
        for (; i != noRow; i = entries[i].parent)
        {
            if (isTop[i])
            {
                return true;
            }
        }
        return false;
    }

    /// Children of row `parent`, or roots for `noRow`, listed before row `end`, without the lifted ones.
    private size_t countBefore(size_t parent, size_t end)
    {
        size_t n;
        size_t first = parent == noRow ? 0 : parent + 1;
        foreach (size_t i; first .. max(first, end))
        {
            if (parent != noRow && entries[i].depth <= entries[parent].depth)
            {
                break;
            }
            if (entries[i].parent == parent && isTop[i] == false)
            {
                ++n;
            }
        }
        return n;
    }

    /// Move of the lifted rows to place `index` in row `parent`, or the roots for `noRow`.
    private TreeMove!T moveTo(size_t parent, size_t index)
    {
        TreeMove!T m;
        foreach (size_t i; lifted)
        {
            m.items ~= entries[i].item;
        }
        m.atRoot = parent == noRow;
        if (parent != noRow)
        {
            m.parent = entries[parent].item;
        }
        m.index = index;
        return m;
    }

    /// Move of the lifted rows to the end of row `i`'s children. Lists the children of a collapsed row.
    private TreeMove!T moveInto(size_t i)
    {
        TreeEntry!T e = entries[i];
        size_t n = e.expanded ? countBefore(i, entries.length) : e.expandable ? childrenOf(e.item).length : 0;
        return moveTo(i, n);
    }

    /// True if the lifted rows are at place `index` in row `parent` already.
    private bool staysPut(size_t parent, size_t index)
    {
        foreach (size_t i; lifted)
        {
            if (entries[i].parent != parent)
            {
                return false;
            }
        }
        return countBefore(parent, lifted[0]) == index && countBefore(parent, lifted[$ - 1]) == index;
    }

    /// Runs `m` and shows the moved nodes.
    private void runMove(TreeMove!T m)
    {
        batch(() {
            onMove(m);
            if (m.atRoot == false)
            {
                expand(keyOf(m.parent));
            }
        });
    }

    /// Press on the node of `k` in `row`, which selects it and may become a drag, after `pickUp` with `waits`.
    private void grab(K k, Point at, Node row, bool waits)
    {
        this.waits = waits;
        Signal!(K[]) multi = list.selectedKeys;
        chooseLate = multi !is null && multi.peek.length > 1 && multi.peek.canFind(k);
        if (chooseLate == false)
        {
            list.press(list.indexOf(k), 0, row);
        }
        list.hold(row);
        grabbed = true;
        grabKey = k;
        grabAt = at;
    }

    /// Picks up the node of `k` in `row`, for a press held still at `at`.
    private void pickUp(K k, Point at, Node row)
    {
        grab(k, at, row, false);
        dragging = true;
        carried = true;
        resting = true;
        dragAt = at;
        lift(k);
        markNeedsPaint();
    }

    /// Moves a held press to window point `p`, a drag once it went far enough.
    private void dragTo(Point p)
    {
        if (waits)
        {
            return;
        }
        resting = false;
        if (dragging == false)
        {
            if (max(abs(p.x - grabAt.x), abs(p.y - grabAt.y)) < tree.style!TreeStyle().dragStart)
            {
                return;
            }
            dragging = true;
            aimed = false;
            lift(grabKey);
        }
        dragAt = p;
        aim();
        markNeedsPaint();
    }

    /// Release of a held press: a drag lands when `land`, a press on one of several selected nodes selects it.
    private void release(bool land)
    {
        if (dragging)
        {
            aim();
        }
        Drop d = drop;
        bool late = chooseLate && dragging == false;
        endDrag();
        if (land && d.valid)
        {
            runMove(d.move);
        }
        else if (land && late)
        {
            ptrdiff_t i = indexOf(grabKey);
            if (i >= 0)
            {
                list.choose(i, 0);
            }
        }
    }

    /// Forgets the pressed or dragged nodes, leaving them in place.
    private void endDrag()
    {
        grabbed = false;
        dragging = false;
        carried = false;
        resting = false;
        chooseLate = false;
        aimed = false;
        scrolling = false;
        holdRow = noRow;
        drop = Drop.init;
        lifted = null;
        list.endDrag();
        if (tree !is null)
        {
            tree.cancelCall(this);
        }
        markNeedsPaint();
    }

    /// Finds where the drag would land and asks for the next `dragStep`.
    private void aim()
    {
        if (resting)
        {
            return;
        }
        Rect v = view.bounds;
        float y = clamp(dragAt.y, v.y, max(v.y, v.bottom - 1));
        Point at = Point(dragAt.x, y - list.bounds.y);
        if (aimed == false || at != aimedAt)
        {
            aimed = true;
            aimedAt = at;
            drop = Drop.init;
            findDrop(list.rowAt(y), y);
            bool collapsed = drop.valid && drop.into && entries[drop.row].expandable
                && entries[drop.row].expanded == false;
            size_t over = collapsed ? drop.row : noRow;
            if (over != holdRow)
            {
                holdRow = over;
                expandAt = MonoTime.currTime + msecs(cast(long) tree.style!TreeStyle().dragExpand);
            }
        }
        schedule();
    }

    /// Fills `drop` for window y `y` on row `i`: the middle half goes inside it, the rest beside it, and one stands in
    /// for the other where it may not go.
    private void findDrop(size_t i, float y)
    {
        if (i >= entries.length)
        {
            size_t last = entries.length - 1;
            offer(noRow, moveTo(noRow, countBefore(noRow, entries.length)), Drop(row: last, below: true));
            return;
        }
        Rect r = list.rowRect(i);
        float part = (y - r.y) / r.h;
        if (part >= 0.25 && part < 0.75 && offer(i, moveInto(i), Drop(row: i, into: true)))
        {
            return;
        }
        if (offerBeside(i, part >= 0.5) == false)
        {
            offer(i, moveInto(i), Drop(row: i, into: true));
        }
    }

    /// Offers the place above row `i`, or `below` it. True if settled, see `offer`.
    private bool offerBeside(size_t i, bool below)
    {
        TreeEntry!T e = entries[i];
        if (below == false)
        {
            return offer(e.parent, moveTo(e.parent, countBefore(e.parent, i)), Drop(row: i, depth: e.depth));
        }
        bool last = i + 1 == entries.length;
        if (last == false && entries[i + 1].parent == i)
        {
            return offer(i, moveTo(i, 0), Drop(row: i, below: true, depth: e.depth + 1));
        }
        // the gap closes every level down to the next row's, the pointer picks one
        float level = floor((dragAt.x - list.bounds.x - tree.style!ListStyle().padX) / tree.style!TreeStyle().indent);
        size_t low = last ? 0 : entries[i + 1].depth;
        size_t depth = cast(size_t) clamp(level, cast(float) low, cast(float) e.depth);
        size_t after = i;
        while (entries[after].depth > depth)
        {
            after = entries[after].parent;
        }
        size_t parent = entries[after].parent;
        return offer(parent, moveTo(parent, countBefore(parent, after + 1)), Drop(row: i, below: true, depth: depth));
    }

    /// Takes `m` into row `parent` as the drop, marked as in `d`. True if settled, also when the nodes are there
    /// already and nothing shows. False when `m` may not happen.
    private bool offer(size_t parent, TreeMove!T m, Drop d)
    {
        if (isLifted(parent))
        {
            return false;
        }
        if (staysPut(parent, m.index))
        {
            return true;
        }
        if (canMove !is null && canMove(m) == false)
        {
            return false;
        }
        d.valid = true;
        d.move = m;
        drop = d;
        return true;
    }

    /// Way a drag near an edge of the view scrolls: -1 up, 1 down, 0 for none.
    private int dragWay()
    {
        Rect v = view.bounds;
        float reach = min(tree.style!TreeStyle().dragReach, v.h / 4);
        if (dragAt.y < v.y + reach && view.scrollY > 0)
        {
            return -1;
        }
        return dragAt.y > v.bottom - reach && view.scrollY < list.size.h - v.h ? 1 : 0;
    }

    /// Asks for `dragStep` when the drag scrolls or waits for a node to expand, drops it otherwise.
    private void schedule()
    {
        if (dragWay != 0)
        {
            // moves must not push the next step back
            if (scrolling == false)
            {
                scrolling = true;
                tree.callAt(this, MonoTime.currTime + msecs(cast(long) tree.style!ListStyle().dragScroll), &dragStep);
            }
            return;
        }
        scrolling = false;
        if (holdRow != noRow)
        {
            tree.callAt(this, expandAt, &dragStep);
        }
        else
        {
            tree.cancelCall(this);
        }
    }

    /// Scrolls a drag held at an edge a row on, or expands the node it is held on.
    private void dragStep()
    {
        if (dragging == false)
        {
            return;
        }
        scrolling = false;
        int way = dragWay;
        Rect v = view.bounds;
        if (way < 0)
        {
            size_t i = list.rowAt(v.y);
            list.reveal(i > 0 ? i - 1 : 0);
        }
        else if (way > 0)
        {
            list.reveal(min(list.rowAt(v.bottom - 1) + 1, entries.length - 1));
        }
        else if (holdRow != noRow)
        {
            expand(keyOf(entries[holdRow].item));
        }
        aim();
        markNeedsPaint();
    }

    /// Moves the current node, or the selected ones with it, the way of arrow `key`. Nothing where it may not go.
    private void moveByKey(uint key)
    {
        ptrdiff_t at = list.selectedIndex();
        if (at < 0)
        {
            return;
        }
        lift(keyOf(entries[at].item));
        size_t first = lifted[0];
        size_t end = key == Key.down ? lifted[$ - 1] : first; /// lifted row that leads
        size_t parent = entries[end].parent;
        size_t index = countBefore(parent, end);
        TreeMove!T m;
        switch (key)
        {
        case Key.up:
            if (index == 0)
            {
                return;
            }
            m = moveTo(parent, index - 1);
            break;
        case Key.down:
            if (index == countBefore(parent, entries.length))
            {
                return;
            }
            m = moveTo(parent, index + 1);
            break;
        case Key.left:
            if (parent == noRow)
            {
                return;
            }
            size_t above = entries[parent].parent;
            m = moveTo(above, countBefore(above, parent + 1));
            break;
        default:
            if (index == 0)
            {
                return;
            }
            size_t into = first - 1;
            while (entries[into].parent != parent || isTop[into])
            {
                --into;
            }
            m = moveInto(into);
        }
        if (canMove !is null && canMove(m) == false)
        {
            return;
        }
        runMove(m);
        ptrdiff_t now = list.selectedIndex();
        if (now >= 0)
        {
            list.reveal(now);
        }
    }

    /// Drops a drag when the tree leaves the window.
    override void onDetach()
    {
        endDrag();
    }

    /// Expands or collapses `e` if it has children, else runs the activation handler.
    private void activate(TreeEntry!T e)
    {
        if (e.expandable)
        {
            toggle(keyOf(e.item));
        }
        else if (activated !is null)
        {
            activated(e.item);
        }
    }

    /// Right expands, or goes to the first child of an expanded node. Left collapses, or goes to the parent. With
    /// `onMove`, Alt and an arrow move the current node. Escape cancels a drag.
    override bool onKey(ref const KeyEvent e)
    {
        if (dragging && e.key == Key.escape)
        {
            endDrag();
            return true;
        }
        if (onMove !is null && e.mods == Mod.alt
            && (e.key == Key.up || e.key == Key.down || e.key == Key.left || e.key == Key.right))
        {
            if (grabbed == false)
            {
                moveByKey(e.key);
            }
            return true;
        }
        ptrdiff_t at = list.selectedIndex();
        if (e.mods != 0 || at < 0 || (e.key != Key.left && e.key != Key.right))
        {
            return false;
        }
        TreeEntry!T en = entries[at];
        if (e.key == Key.right)
        {
            if (en.expandable && en.expanded == false)
            {
                expand(keyOf(en.item));
            }
            else if (en.expanded && at + 1 < entries.length)
            {
                list.choose(at + 1, 0);
            }
        }
        else if (en.expanded)
        {
            collapse(keyOf(en.item));
        }
        else if (en.parent != size_t.max)
        {
            list.choose(en.parent, 0);
        }
        return true;
    }

    /// Tree of the bound rows.
    override void describe(ref AccessInfo a)
    {
        a.role = Role.tree;
        a.multiselectable = list.selectedKeys !is null;
    }

    /// The scroll view's size.
    protected override Size performLayout(Constraints c)
    {
        children[0].offset = Point.init;
        return children[0].layout(c);
    }

    /// Rows, then outlines around nodes picked up by a hold and where a drag would land.
    override void paint(ref PaintContext ctx, Point origin)
    {
        paintChildren(ctx, origin);
        if (dragging == false)
        {
            return;
        }
        // the rows may have scrolled or changed under a pointer at rest
        aim();
        TreeStyle t = ctx.style!TreeStyle();
        ListStyle l = ctx.style!ListStyle();
        Rect r = list.rowRect(drop.row).translate(origin - bounds.pos);
        Rect area = Rect(origin.x, origin.y, size.w, size.h);
        ctx.clipped(area, {
            foreach (size_t i; carried ? lifted : null)
            {
                Rect from = list.rowRect(i).translate(origin - bounds.pos);
                if (from.bottom > area.y && from.y < area.bottom)
                {
                    ctx.list.rect(from, Color.init, 0, t.drop, 1);
                }
            }
            if (drop.valid == false)
            {
                return;
            }
            if (drop.into)
            {
                Color fill = t.drop;
                fill.a /= 5;
                ctx.list.rect(r, fill, 0, t.drop, 1);
                return;
            }
            float x = r.x + l.padX + drop.depth * t.indent;
            // inside the view at both ends
            float y = clamp((drop.below ? r.bottom : r.y) - 1, origin.y, max(origin.y, origin.y + size.h - 2));
            ctx.list.rect(Rect(x, y, max(0f, r.right - l.padX - x), 2), t.drop);
        });
    }
}

/// Row of a tree: indent, expand arrow and the app's content. Press selects, a press on the arrow or a double
/// click expands or collapses.
private final class TreeRow(K, T) : Node, HoldDrag
{
    private TreeView!(K, T) view; /// owning tree
    private TreeEntry!T shown;    /// entry last read
    private bool selected;        /// drawn as selected
    private bool overArrow;       /// pointer over the expand arrow

    /// Wraps `content` for the entry `entry` returns. The effect belongs to the current owner.
    this(TreeView!(K, T) view, TreeEntry!T delegate() entry, Node content)
    {
        this.view = view;
        add(content);
        interactive = true;
        effect(() {
            TreeEntry!T e = entry();
            bool sel = view.list.isSelected(view.keyOf(e.item));
            if (e.depth != shown.depth)
            {
                markNeedsLayout();
            }
            shown = e;
            selected = sel;
            markNeedsPaint();
        });
    }

    /// Tree item named by its content, with its depth and open state.
    override void describe(ref AccessInfo a)
    {
        a.role = Role.treeItem;
        a.hidden = view.list.offView(this);
        a.label = contentText(this);
        a.leaf = textOnly(this);
        a.level = cast(uint) shown.depth + 1;
        a.selected = tri(selected);
        a.allow(AccessAction.click);
        if (shown.expandable)
        {
            a.expanded = tri(shown.expanded);
            a.allow(shown.expanded ? AccessAction.collapse : AccessAction.expand);
        }
    }

    /// Click selects, expand and collapse open and close the children.
    override bool accessAction(ref const AccessRequest r)
    {
        K k = view.keyOf(shown.item);
        switch (r.action)
        {
        case AccessAction.click:
            view.list.press(view.list.indexOf(k), 0, this);
            view.list.endDrag();
            return true;
        case AccessAction.expand:
            view.expand(k);
            return true;
        case AccessAction.collapse:
            view.collapse(k);
            return true;
        default:
            return false;
        }
    }

    /// Left edge of the arrow column, from the row's left edge.
    private float arrowX(const ref TreeStyle t, const ref ListStyle l)
    {
        return l.padX + shown.depth * t.indent;
    }

    /// True if window point `p` is over the expand arrow.
    private bool onArrow(Point p)
    {
        TreeStyle t = tree.style!TreeStyle();
        ListStyle l = tree.style!ListStyle();
        float x = p.x - bounds.x - arrowX(t, l);
        return shown.expandable && x >= 0 && x < t.indent;
    }

    /// Content after the indent and arrow column, inside the list padding.
    protected override Size performLayout(Constraints c)
    {
        TreeStyle t = tree.style!TreeStyle();
        ListStyle l = tree.style!ListStyle();
        float x = arrowX(t, l) + t.indent;
        float w = max(0f, c.maxW - x - l.padX);
        Size cs = children[0].layout(Constraints(0, w, 0, float.infinity));
        children[0].offset = Point(x, l.padY);
        return c.constrain(Size(x + cs.w + l.padX, max(cs.h, t.arrowSize) + l.padY * 2));
    }

    /// Background for the state, the arrow and the content.
    override void paint(ref PaintContext ctx, Point origin)
    {
        TreeStyle t = ctx.style!TreeStyle();
        ListStyle l = ctx.style!ListStyle();
        Rect r = Rect(origin.x, origin.y, size.w, size.h);
        if (selected)
        {
            ctx.list.rect(r, l.rowSelected);
            ctx.list.rect(Rect(r.x, r.y, 2, r.h), l.selectedBar);
        }
        else if (hoverInside)
        {
            ctx.list.rect(r, l.rowHover);
        }
        if (shown.expandable)
        {
            float s = t.arrowSize;
            Rect box = Rect(origin.x + arrowX(t, l) + round((t.indent - s) / 2), origin.y + round((size.h - s) / 2),
                s, s);
            paintIcon(*ctx.list, shown.expanded ? Icon.chevronDown : Icon.chevronRight, box,
                overArrow && hovered ? t.arrowHover : t.arrow);
        }
        paintChildren(ctx, origin);
    }

    /// Repaints the drop mark of a drag, as the rows scroll below it. Leaves the wheel to the scroll view.
    override bool onWheel(ref const WheelEvent e)
    {
        if (view.dragging)
        {
            view.markNeedsPaint();
        }
        return false;
    }

    /// True in a tree whose nodes move, off the arrow.
    bool holdsAt(Point p)
    {
        return view.onMove !is null && onArrow(p) == false;
    }

    /// Picks up the node, with the other selected ones when it is selected.
    bool pickUp(Point p)
    {
        view.pickUp(view.keyOf(shown.item), p, this);
        return true;
    }

    /// Hover, then a press selecting the row or toggling it, and a drag selecting a range or moving nodes.
    override bool onPointer(ref const PointerEvent e)
    {
        switch (e.kind)
        {
        case PointerKind.enter:
        case PointerKind.leave:
        case PointerKind.move:
            if (e.kind == PointerKind.move && pressed)
            {
                if (view.grabbed)
                {
                    view.dragTo(e.pos);
                }
                else
                {
                    view.list.dragTo(e.pos.y);
                }
            }
            bool over = e.kind != PointerKind.leave && onArrow(e.pos);
            if (over != overArrow || e.kind != PointerKind.move)
            {
                overArrow = over;
                markNeedsPaint();
            }
            return true;
        case PointerKind.down:
            if (e.button != 1)
            {
                return view.dragging;
            }
            K k = view.keyOf(shown.item);
            if (onArrow(e.pos))
            {
                view.toggle(k);
                return true;
            }
            if (view.onMove !is null && e.mods == 0)
            {
                view.grab(k, e.pos, this, e.source != PointerSource.mouse);
            }
            else
            {
                view.list.press(view.list.indexOf(k), e.mods, this);
            }
            if (e.clicks == 2 && e.mods == 0)
            {
                view.activate(shown);
            }
            return true;
        case PointerKind.up:
        case PointerKind.cancel:
            if (view.grabbed)
            {
                view.release(e.kind == PointerKind.up && e.button == 1);
            }
            view.list.endDrag();
            return true;
        default:
            return false;
        }
    }
}

/// Tree over `roots` and `children`, one Tab stop moving `selected` with the arrow keys:
/// `treeView!(string, Dir)(() => [root], (Dir d) => d.subdirs, (Dir d) => d.path, (Dir delegate() d) =>
/// label(() => d().name), selected)`. `row` builds the content of a row around a getter of its node and must
/// read it inside effects, as rows are reused. Enter or a double click expands or collapses a node with
/// children, and runs `onActivate` on a leaf. `hasChildren` saves listing children just to know if a node has
/// any. With `text` typing selects the next shown node whose text starts with the typed letters. With `multi`
/// more than one node may be selected, see `VirtualList.setMultiple`. `onMove` lets nodes be dragged to another
/// place and `canMove` says where, see `TreeView.onMove`. The scopes belong to the current owner.
TreeView!(K, T) treeView(K, T, R : Node)(T[] delegate() roots, T[] delegate(T) children, K delegate(T) key,
    R delegate(T delegate()) row, Signal!K selected, void delegate(T) onActivate = null,
    bool delegate(T) hasChildren = null, string delegate(T) text = null, Signal!(K[]) multi = null,
    void delegate(TreeMove!T) onMove = null, bool delegate(TreeMove!T) canMove = null)
{
    TreeView!(K, T) t = new TreeView!(K, T)(roots, children, hasChildren, key, selected, onActivate);
    t.onMove = onMove;
    t.canMove = canMove;
    /// Row around the content for the entry `e` returns.
    Node makeRow(TreeEntry!T delegate() e)
    {
        return new TreeRow!(K, T)(t, e, row(() => e().item));
    }

    string delegate(TreeEntry!T) entryText;
    if (text !is null)
    {
        entryText = (TreeEntry!T e) => text(e.item);
    }
    t.list = virtualList!(K, TreeEntry!T)(&t.flatten, (TreeEntry!T e) => key(e.item), &makeRow, selected,
        &t.activate, entryText, multi);
    t.list.accessRole = Role.none;
    t.view = scroll()(t.list);
    t.add(t.view);
    return t;
}

version (unittest)
{
    /// Node of the test trees.
    private final class Dir
    {
        string name; /// unique name
        Dir[] kids;  /// children

        /// Creates a node.
        this(string name, Dir[] kids...)
        {
            this.name = name;
            this.kids = kids.dup;
        }
    }
}

// Rows follow expansion, arrows walk the tree, collapsing moves the selection up, and the arrow and double
// clicks toggle.
unittest
{
    import dentrite.containers : sized;
    import dentrite.host : Host;
    import dentrite.widgets.label : label;
    import dentrite.widgets.menu : menuHost;

    Host h = menuHost(300, 300);
    scope (exit)
    {
        h.close();
    }
    Dir root = new Dir("root", new Dir("a", new Dir("a1"), new Dir("a2")), new Dir("b"));
    Signal!string sel = signal("");
    string opened;
    TreeView!(string, Dir) t = treeView!(string, Dir)(() => [root], (Dir d) => d.kids, (Dir d) => d.name,
        (Dir delegate() d) => label(() => d().name), sel, (Dir d) { opened = d.name; }, null,
        (Dir d) => d.name);
    h.setRoot(sized(h: 200)(t));
    h.frame();
    assert(t.rows.length == 1 && t.rows[0].expandable && t.rows[0].expanded == false);

    /// Window point of the middle of row `i`'s content, or of its arrow.
    Point at(size_t i, bool arrow = false)
    {
        Rect b = t.list.children[i].bounds;
        TreeStyle s;
        ListStyle l;
        float x = arrow ? b.x + l.padX + t.rows[i].depth * s.indent + s.indent / 2 : b.right - 10;
        return Point(x, b.y + b.h / 2);
    }

    /// Press and release at `p`, as a double click when `clicks` is 2.
    void click(Point p, ubyte clicks = 1)
    {
        h.inject(PointerKind.move, p);
        h.inject(PointerKind.down, p, clicks);
        h.inject(PointerKind.up, p, clicks);
        h.frame();
    }

    click(at(0));
    assert(sel.peek == "root" && h.focused is t.list, "a press selects and focuses the list");
    h.injectKey(Key.right, 0);
    h.frame();
    assert(t.rows.length == 3 && t.rows[1].item.name == "a" && t.rows[1].depth == 1);
    h.injectKey(Key.right, 0);
    assert(sel.peek == "a", "right on an expanded node goes to its first child");
    h.injectKey(Key.right, 0);
    h.injectKey(Key.down, 0);
    h.frame();
    assert(t.rows.length == 5 && sel.peek == "a1" && t.rows[2].parent == 1);
    h.injectKey(Key.left, 0);
    assert(sel.peek == "a", "left on a leaf goes to the parent");
    h.injectKey(Key.down, 0);
    t.collapse("a");
    h.frame();
    assert(sel.peek == "a" && t.rows.length == 3, "collapsing moves the selection out of the children");

    click(at(1, true));
    assert(t.isExpanded("a") && t.rows.length == 5 && sel.peek == "a", "the arrow toggles without selecting");
    click(at(4), 2);
    assert(sel.peek == "b" && opened == "b", "a double click activates a leaf");
    click(at(1), 2);
    assert(t.isExpanded("a") == false && t.rows.length == 3, "a double click toggles a node with children");
    h.injectKey(Key.enter, 0);
    h.frame();
    assert(t.rows.length == 5, "so does Enter");
    h.injectText("a2");
    assert(sel.peek == "a2", "typing selects a shown node");
}

// With `multi` Ctrl clicks pick several nodes, and collapsing drops the hidden ones, adding the collapsed node
// when the current node was among them.
unittest
{
    import dentrite.containers : sized;
    import dentrite.host : Host;
    import dentrite.widgets.label : label;
    import dentrite.widgets.menu : clickOn, menuHost;

    Host h = menuHost(300, 300);
    scope (exit)
    {
        h.close();
    }
    Dir root = new Dir("root", new Dir("a", new Dir("a1"), new Dir("a2")), new Dir("b"));
    Signal!string sel = signal("");
    Signal!(string[]) picked = signal(cast(string[]) null);
    TreeView!(string, Dir) t = treeView!(string, Dir)(() => [root], (Dir d) => d.kids, (Dir d) => d.name,
        (Dir delegate() d) => label(() => d().name), sel, multi: picked);
    h.setRoot(sized(h: 200)(t));
    t.expand("root");
    t.expand("a");
    h.frame();
    clickOn(h, t.list["a1"]);
    clickOn(h, t.list["b"], 1, Mod.ctrl);
    assert(picked.peek == ["a1", "b"] && sel.peek == "b");
    t.collapse("a");
    h.frame();
    assert(picked.peek == ["b"] && sel.peek == "b", "a1 is hidden, the current node stays");
    t.expand("a");
    h.frame();
    clickOn(h, t.list["a2"], 1, Mod.shift);
    assert(picked.peek == ["a2", "b"] && sel.peek == "a2", "Shift picks from the anchor, the last Ctrl click");
    t.collapse("a");
    h.frame();
    assert(picked.peek == ["b", "a"] && sel.peek == "a");
}

version (unittest)
{
    /// Window with a movable tree of `Dir`s, everything expanded, for drag tests.
    private final class MoveRig
    {
        import dentrite.host : Host;

        Host host;                /// window
        Dir top;                  /// holds the roots
        Signal!uint version_;     /// bumped as nodes move
        Signal!string sel;        /// current node
        Signal!(string[]) picked; /// selected nodes
        TreeView!(string, Dir) view; /// tree under test
        int moves;                /// moves reported
        string barred;            /// node taking no children

        /// Shows `kids` in a view `h` pixels tall.
        this(float h, Dir[] kids...)
        {
            import dentrite.containers : CrossAlign, column, sized;
            import dentrite.widgets.label : label;
            import dentrite.widgets.menu : menuHost;

            host = menuHost(300, 400);
            top = new Dir("", kids);
            version_ = signal(0u);
            sel = signal("");
            picked = signal(cast(string[]) null);
            view = treeView!(string, Dir)(() { version_.get; return top.kids; }, (Dir d) => d.kids, (Dir d) => d.name,
                (Dir delegate() d) => label(() => d().name), sel, multi: picked, onMove: &move,
                canMove: (TreeMove!Dir m) => m.atRoot || m.parent.name != barred);
            host.setRoot(column(cross: CrossAlign.start)(sized(w: 200, h: h)(view)));
            openAll(top);
            host.frame();
        }

        /// Expands everything under `d`.
        void openAll(Dir d)
        {
            foreach (Dir k; d.kids)
            {
                view.expand(k.name);
                openAll(k);
            }
        }

        /// Applies a move the way an app does.
        void move(TreeMove!Dir m)
        {
            ++moves;
            void prune(Dir d)
            {
                Dir[] kept;
                foreach (Dir k; d.kids)
                {
                    if (m.items.canFind!((Dir a) => a is k) == false)
                    {
                        kept ~= k;
                        prune(k);
                    }
                }
                d.kids = kept;
            }

            prune(top);
            Dir to = m.atRoot ? top : m.parent;
            to.kids = to.kids[0 .. m.index] ~ m.items ~ to.kids[m.index .. $];
            version_.set(version_.peek + 1);
        }

        /// Tree as text: `a(b c) d`.
        string shape()
        {
            string of(Dir d)
            {
                string s;
                foreach (Dir k; d.kids)
                {
                    s ~= (s.length > 0 ? " " : "") ~ k.name ~ (k.kids.length > 0 ? "(" ~ of(k) ~ ")" : "");
                }
                return s;
            }

            return of(top);
        }

        /// Window point on the row of `name`, `part` of the way down, at the arrow of level `level`.
        Point on(string name, float part, float level = 8)
        {
            Rect r = view.list.rowRect(view.indexOf(name));
            return Point(r.x + ListStyle.init.padX + (level + 0.5) * TreeStyle.init.indent, r.y + r.h * part);
        }

        /// Presses the row of `name` and moves to `to` without a release.
        void drag(string name, Point to)
        {
            Point p = on(name, 0.5);
            host.inject(PointerKind.move, p);
            host.inject(PointerKind.down, p);
            host.inject(PointerKind.move, to);
            host.frame();
        }

        /// Drags the row of `name` to `to` and lets go there. The tree after it.
        string dropped(string name, Point to)
        {
            drag(name, to);
            host.inject(PointerKind.up, to);
            host.frame();
            assert(view.grabbed == false && host.tree.hasCall(view) == false);
            return shape;
        }

        /// Presses `key` with `mods` in the tree. The tree after it.
        string key(uint key, ubyte mods = Mod.alt)
        {
            host.setFocus(view.list);
            host.injectKey(key, mods);
            host.frame();
            return shape;
        }
    }
}

// A drag drops beside a row, inside it, at the level under the pointer below the last sibling, and at the root in the
// space below. Drops in place, in the node itself or where `canMove` says no do nothing.
unittest
{
    MoveRig r = new MoveRig(300, new Dir("a", new Dir("a1"), new Dir("a2")), new Dir("b", new Dir("b1")), new Dir("c"));
    scope (exit)
    {
        r.host.close();
    }
    assert(r.shape == "a(a1 a2) b(b1) c");
    r.drag("c", r.on("a1", 0.1));
    assert(r.moves == 0 && r.view.drop.valid && r.view.drop.depth == 1, "nothing moves before the release");
    r.host.inject(PointerKind.up, r.on("a1", 0.1));
    r.host.frame();
    assert(r.shape == "a(c a1 a2) b(b1)" && r.sel.peek == "c", "above a row");
    assert(r.dropped("c", r.on("a2", 0.9)) == "a(a1 a2 c) b(b1)", "below, counted without the node");
    assert(r.dropped("c", r.on("c", 0.9, 0)) == "a(a1 a2) c b(b1)", "out a level, by the pointer's x");
    assert(r.dropped("c", r.on("a", 0.9)) == "a(c a1 a2) b(b1)", "below an expanded node is its first child");
    assert(r.dropped("c", r.on("b", 0.5)) == "a(a1 a2) b(b1 c)", "into a node, at the end");
    assert(r.dropped("a1", Point(100, 250)) == "a(a2) b(b1 c) a1", "below all rows");
    assert(r.dropped("a1", r.on("c", 0.5)) == "a(a2) b(b1 c(a1))" && r.view.indexOf("a1") >= 0,
        "a leaf takes children and expands");

    r.moves = 0;
    string before = r.shape;
    r.dropped("b", r.on("c", 0.5));
    r.dropped("b", r.on("a1", 0.1));
    r.dropped("b", r.on("b", 0.1));
    r.dropped("b", r.on("a2", 0.9, 0));
    r.dropped("a", r.on("b", 0.1));
    r.dropped("a", r.on("a", 0.5) + Point(3, 0));
    assert(r.moves == 0 && r.shape == before, "inside itself, in place, and a small move");
    r.barred = "a";
    r.drag("a1", r.on("a", 0.6));
    assert(r.view.drop.valid == false, "neither in it nor below it, which is its first place");
    r.host.inject(PointerKind.up, r.on("a", 0.6));
    assert(r.dropped("a1", r.on("a", 0.4)) == "a1 a(a2) b(b1 c)", "beside it where it takes none");
    r.moves = 0;
    Point end = r.on("b", 0.5);
    r.drag("a1", end);
    r.host.injectKey(Key.escape);
    assert(r.view.dragging == false && r.host.tree.hasCall(r.view) == false);
    r.host.inject(PointerKind.up, end);
    r.drag("a1", end);
    r.host.inject(PointerKind.cancel, end);
    r.drag("a1", end);
    r.top.kids = r.top.kids[1 .. $];
    r.version_.set(100);
    r.host.frame();
    r.host.inject(PointerKind.up, end);
    assert(r.moves == 0 && r.shape == "a(a2) b(b1 c)", "Escape, a cancel and the node going away drop nothing");
}

// A press on one of several selected nodes keeps them for a drag, which moves them together without the ones inside
// others. Released in place it selects that node alone.
unittest
{
    import dentrite.widgets.menu : clickOn;

    MoveRig r = new MoveRig(300, new Dir("a", new Dir("a1"), new Dir("a2")), new Dir("b"), new Dir("c"), new Dir("d"));
    scope (exit)
    {
        r.host.close();
    }
    clickOn(r.host, r.view.list["c"]);
    clickOn(r.host, r.view.list["a1"], 1, Mod.ctrl);
    clickOn(r.host, r.view.list["a"], 1, Mod.ctrl);
    assert(r.dropped("c", r.on("d", 0.9)) == "b d a(a1 a2) c" && r.moves == 1);
    assert(r.picked.peek.length == 3);
    assert(r.dropped("c", r.on("a", 0.1)) == "b d a(a1 a2) c" && r.moves == 1, "they are there already");
    clickOn(r.host, r.view.list["c"]);
    assert(r.picked.peek == ["c"] && r.sel.peek == "c");
}

// A drag held on a collapsed node expands it, and one held at an edge scrolls, keeping the pressed row though it is
// far out of view.
unittest
{
    import dentrite.theme : Theme;
    import std.format : format;

    Dir[] kids;
    foreach (int i; 0 .. 60)
    {
        kids ~= new Dir(format("n%d", i));
    }
    MoveRig r = new MoveRig(120, new Dir("f", new Dir("f1")) ~ kids);
    scope (exit)
    {
        r.host.close();
    }
    r.host.tree.theme = new Theme("[list]\ndragScroll = 0\n[tree]\ndragExpand = 0\n", "test");
    r.view.collapse("f");
    r.host.frame();
    Point rest = Point(100, r.view.bounds.y + 60);
    r.drag("n1", rest);
    size_t row = r.view.drop.row;
    r.host.injectWheel(rest, 200);
    r.host.frame();
    assert(r.view.view.scrollY > 0 && r.view.drop.row > row, "the wheel scrolls under the drag");
    r.host.injectWheel(rest, -1000);
    r.host.frame();
    r.host.inject(PointerKind.up, r.on("n1", 0.5));
    assert(r.moves == 0);
    r.drag("n1", r.on("f", 0.6));
    assert(r.view.drop.into && r.view.drop.move.index == 1, "a collapsed node's children count");
    r.host.frame();
    r.host.frame();
    assert(r.view.isExpanded("f") && r.view.dragging && r.view.indexOf("n1") == 3);

    Point low = Point(100, r.view.bounds.bottom + 20);
    r.host.inject(PointerKind.move, low);
    foreach (int i; 0 .. 100)
    {
        r.host.frame();
    }
    assert(r.view.view.scrollY > 500 && r.host.tree.hasCall(r.view) == false, "at the end it stops");
    assert(r.view.drop.valid && r.view.drop.move.index == 60 && r.view.drop.move.atRoot);
    r.host.inject(PointerKind.up, low);
    r.host.frame();
    assert(r.moves == 1 && r.top.kids[$ - 1].name == "n1" && r.top.kids.length == 61);

    r.drag("n1", Point(100, r.view.bounds.y - 20));
    foreach (int i; 0 .. 100)
    {
        r.host.frame();
    }
    r.host.inject(PointerKind.up, Point(100, r.view.bounds.y - 20));
    r.host.frame();
    assert(r.top.kids[0].name == "n1" && r.view.view.scrollY == 0, "and back up");
}

// Alt and the arrows move the current node: among its siblings, into the one above and out after its parent.
unittest
{
    MoveRig r = new MoveRig(300, new Dir("a", new Dir("a1")), new Dir("b"), new Dir("c"));
    scope (exit)
    {
        r.host.close();
    }
    r.view.list.choose(r.view.indexOf("c"), 0);
    assert(r.key(Key.up) == "a(a1) c b" && r.sel.peek == "c");
    assert(r.key(Key.right) == "a(a1 c) b");
    assert(r.key(Key.up) == "a(c a1) b");
    assert(r.key(Key.up) == "a(c a1) b" && r.key(Key.right) == "a(c a1) b", "first already");
    assert(r.key(Key.down) == "a(a1 c) b" && r.key(Key.down) == "a(a1 c) b", "last already");
    assert(r.key(Key.left) == "a(a1) c b" && r.key(Key.left) == "a(a1) c b", "a root already");
    r.barred = "a";
    int moves = r.moves;
    assert(r.key(Key.right) == "a(a1) c b" && r.moves == moves);
    r.view.onMove = null;
    assert(r.key(Key.down) == "a(a1) c b");
}

// On a touch screen a hold picks up the node and a drag then moves it. One let go in place, a hold on the arrow, a
// cancel and a drag without a hold move nothing.
unittest
{
    MoveRig r = new MoveRig(300, new Dir("a", new Dir("a1")), new Dir("b"), new Dir("c"));
    scope (exit)
    {
        r.host.close();
    }
    MonoTime t = MonoTime.currTime - 60_000.msecs;
    void touch(PointerKind k, Point p, int ms)
    {
        r.host.inject(k, p, 1, 1, 0, PointerSource.touch, t + ms.msecs);
    }

    touch(PointerKind.down, r.on("c", 0.9, 0), 0);
    r.host.frame();
    assert(r.view.carried && r.view.drop.valid == false && r.sel.peek == "c");
    touch(PointerKind.move, r.on("a1", 0.1), 700);
    r.host.frame();
    assert(r.view.drop.valid);
    touch(PointerKind.up, r.on("a1", 0.1), 800);
    r.host.frame();
    assert(r.shape == "a(c a1) b" && r.moves == 1 && r.view.grabbed == false);

    touch(PointerKind.down, r.on("b", 0.5), 1000);
    r.host.frame();
    touch(PointerKind.up, r.on("b", 0.5), 1600);
    touch(PointerKind.down, r.on("b", 0.5), 2000);
    r.host.frame();
    touch(PointerKind.move, r.on("c", 0.1), 2700);
    r.host.injectKey(Key.escape);
    touch(PointerKind.up, r.on("c", 0.1), 2800);
    Rect a = r.view.list.rowRect(0);
    Point arrow = Point(a.x + ListStyle.init.padX + TreeStyle.init.indent / 2, a.y + a.h / 2);
    touch(PointerKind.down, arrow, 3000);
    assert(r.view.isExpanded("a") == false);
    r.host.frame();
    assert(r.view.carried == false);
    touch(PointerKind.up, arrow, 3700);
    r.view.expand("a");
    r.host.frame();
    touch(PointerKind.down, r.on("a1", 0.9, 0), 4000);
    r.host.frame();
    assert(r.view.carried && r.view.drop.valid == false, "no level is picked before it moves");
    touch(PointerKind.up, r.on("a1", 0.9, 0), 4700);

    t = MonoTime.currTime;
    touch(PointerKind.down, r.on("b", 0.5), 0);
    touch(PointerKind.move, r.on("a", 0.1), 10);
    r.host.frame();
    assert(r.view.dragging == false);
    touch(PointerKind.up, r.on("a", 0.1), 20);
    assert(r.moves == 1 && r.shape == "a(c a1) b");
}
