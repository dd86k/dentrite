/// What the host needs from a window system and a renderer, and the events a platform delivers.
///
/// A platform owns the window, its events, the clipboard, the cursor and presenting. A renderer draws a
/// `FrameMesh` into what the platform presents. Platforms translate their input to `Event`, with positions
/// in physical pixels and key codes as in `Key`.
module dentrite.platform;

import core.atomic : atomicLoad, atomicStore;
import core.time : Duration, MonoTime;
import dentrite.access : AccessRequest;
import dentrite.draw : FrameMesh;
import dentrite.geom;
import dentrite.image : Image;
import dentrite.node : CursorImage, CursorShape, PointerKind, PointerSource, Scancode, ScrollDrag, TextKind;
import dentrite.text : FontFile, FontKind, GlyphAtlas;
import dentrite.theme : Theme;

/// Renderers a platform can set up.
enum RendererKind
{
    gl33,     /// OpenGL 3.3 core
    software, /// CPU rasterizer
}

/// Window settings, read by the platform and the host. A window opened next to the main one with `Host.openWindow`
/// reads only `title`, the sizes, `scale`, `maxFps`, `hidden`, `fullscreen`, `cachePaint`, `accessibility`,
/// `popupWindows` and `scrollDrag`, the rest is shared with the main window.
struct WindowOptions
{
    string title = "dentrite";   /// window title
    int width = 1280;            /// window width in logical pixels
    int height = 800;            /// window height in logical pixels
    int minWidth;                /// smallest width the user can resize to, in logical pixels, 0 for no limit
    int minHeight;               /// smallest height the user can resize to, in logical pixels, 0 for no limit
    float scale = 0;             /// display scale to use, 0 to take the display's own
    bool vsync = true;           /// wait for vertical blank
    double maxFps = 120;         /// frame rate cap, for when vsync does not limit it
    RendererKind renderer;       /// renderer drawing the frames, `gl33` falls back to `software` if GL fails
    string[FontKind.max + 1] fonts; /// font file for each `FontKind` slot
    /// Font of each slot by path or bytes, such as `FontFile(data: import("Inter.otf"))` or `findFont("Inter")`,
    /// used over `fonts` where set.
    FontFile[FontKind.max + 1] fontFiles;
    string[] fallbackFonts;      /// files for characters the slot fonts lack, tried in order
    FontFile[] fallbackFontData; /// fallback fonts tried before `fallbackFonts`, by path or bytes
    bool systemFallbacks = true; /// after `fallbackFonts`, try system fonts, see `systemFallbackFonts`
    string themePath;            /// theme file, reloadable with Ctrl+R
    BaseLook baseLook;           /// built-in look under the theme, see `App.baseLook`
    /// Validates every style the app reads, throws on errors. By default checks `LibraryStyles` only, so app
    /// sections fail it.
    void delegate(Theme) checkTheme;
    bool hidden;                 /// do not show, for screenshots
    bool fullscreen;             /// start in fullscreen, `width` and `height` apply once it ends
    /// Reuse unchanged layers and pixels drawn in software, false repaints everything every frame for comparisons.
    bool cachePaint = true;
    /// Exposes the UI to screen readers, see `dentrite.access`. The SDL3 platform loads AccessKit for it at run
    /// time and goes on without it if missing.
    bool accessibility;
    /// Shows a popup that would not fit in the window in an OS window of its own, when the platform can. Hidden
    /// windows keep popups inside.
    bool popupWindows = true;
    /// Pointers that scroll a view by dragging its content, for views left at `ScrollDrag.inherit`. Set `always`
    /// for a pointer that cannot tell the platform it is not a mouse, such as a VR overlay. See `Host.scrollDrag`
    /// to change it later.
    ScrollDrag scrollDrag = ScrollDrag.touch;
    TouchSizes touchSizes; /// when controls take touch sizes, see `App.touchSized`
}

/// Built-in look under the app's theme, see `App.baseLook`.
enum BaseLook : ubyte
{
    dark,   /// light text on dark backgrounds
    light,  /// dark text on light backgrounds
    follow, /// the system's `ColorScheme`, dark while unknown
}

/// When controls take touch sizes, see `App.touchSized`.
enum TouchSizes : ubyte
{
    off,    /// never, unless the app sets them
    on,     /// from the start
    follow, /// after a touch press, until a mouse press, switched once the press ends
}

/// Framebuffer size and display density, from `Platform.metrics`.
struct Metrics
{
    int pixelW;      /// framebuffer width in physical pixels
    int pixelH;      /// framebuffer height in physical pixels
    float scale = 1; /// display scale, physical pixels per logical pixel
}

/// What happened, for `Event`.
enum EventKind
{
    none,        /// nothing the host needs
    close,       /// the user asked to close the window, see `Host.onCloseRequest`
    quit,        /// the system asked the app to quit, such as on a signal or logout
    resized,     /// size, scale or fullscreen changed, `Platform.metrics` has the new sizes
    exposed,     /// contents lost, draw again
    pointerLeft, /// pointer left the window
    focusLost,   /// window lost keyboard focus
    pointer,     /// pointer moved or a button changed
    wheel,       /// wheel turned
    key,         /// key pressed
    keyUp,       /// key released
    text,        /// text typed
    compose,     /// text an input method has not committed yet, empty when it ends
    wake,        /// `wakeUi` from another thread
    call,        /// run `call` on the UI thread, such as a file dialog's handler
    access,      /// an assistive technology asks for `request`
    dismissed,   /// the system closed popup window `surface`, such as on a press outside the app
    hidden,      /// window hidden or minimized, `Host.run` draws no frames until it shows
    shown,       /// window shown or restored
    fileHover,   /// a drag over the window moved, of files or of text the window ignores
    fileLeave,   /// the drag over the window left or ended without files
    fileDrop,    /// files dropped on the window, which also ends the drag
    colorScheme, /// the system switched between light and dark, see `Appearance`
    clipboard,   /// the clipboard changed and now holds `offer`
    popupMoved,  /// the system put popup window `surface` elsewhere than asked, at `pos` from the window's top left
}

/// Input or window event from a platform. A field doc starting with an event kind, such as `pointer:`, says which
/// kinds set it.
struct Event
{
    EventKind kind;      /// kind of event
    uint window;         /// top-level window the event came from, see `TopWindow.id`, 0 for the main window
    uint surface;        /// popup window of `window` the event came from, see `PopupWindow.id`, 0 for `window` itself
    PointerKind pointer; /// `pointer`: move, down or up
    Point pos;           /// `pointer`, `wheel`, `fileHover`, `fileDrop`: position in physical pixels within `surface`
    ubyte button;        /// `pointer`: 1 left, 2 middle, 3 right
    ubyte clicks;        /// `pointer`: 2 for a double click
    ubyte mods;          /// `Mod` flags, combined with `|`
    PointerSource source; /// `pointer`: device it came from
    MonoTime time;       /// `pointer`: when it happened, `MonoTime.init` for when it is handled
    Point delta;         /// `pointer`: motion of a move in mouse counts, read while the pointer is locked
    float dx = 0;        /// `wheel`: notches, positive moves content left
    float dy = 0;        /// `wheel`: notches, positive moves content up
    uint key;            /// `key`: Key value or another key code
    bool repeat;         /// `key`: auto-repeat
    Scancode scan;       /// `key` and `keyUp`: physical key, which pairs a release with its press
    bool cancelled;      /// `keyUp`: the key is still down, the window lost focus
    string text;         /// `text` and `compose`: UTF-8
    string[] paths;      /// `fileDrop`: the dropped files
    int start = -1;      /// `compose`: first code point the input method is converting, or the caret, -1 if unset
    int length = -1;     /// `compose`: code points it is converting, -1 or 0 for none
    void delegate() call; /// `call`: work for the UI thread
    AccessRequest request; /// `access`: what to do
    ClipboardOffer offer; /// `clipboard`: what it holds, `serial` unset
}

/// What the clipboard holds, without its contents, see `App.clipboardOffer`.
struct ClipboardOffer
{
    ulong serial; /// goes up on every change, 0 before the first
    bool text;    /// has text, for `Services.clipboard`
    bool image;   /// has a PNG or BMP image, for `Host.clipboardImage`
    bool own;     /// set by this app, which includes copies from its text boxes
}

/// What a file dialog asks for.
enum FileDialogKind
{
    open,     /// one existing file
    openMany, /// one or more existing files
    save,     /// a file name to write, existing or not
    folder,   /// one folder
}

/// File type offered by a file dialog: `FileFilter("Images", "png;jpg")`. `*` matches every file.
struct FileFilter
{
    string name;    /// filter name shown to the user
    string pattern; /// extensions without dots, separated by `;`
}

/// Platform with native file dialogs.
interface FileDialogs
{
    /// Shows a dialog of `kind` over the window, starting in `start` if not null. `done` gets the chosen paths
    /// later on the UI thread, through an event of kind `call`, and none if cancelled or failed.
    void fileDialog(FileDialogKind kind, const(FileFilter)[] filters, string start, void delegate(string[]) done);
}

/// Platform that opens URLs with the system's handler, such as the default browser.
interface Urls
{
    bool openUrl(string url); /// opens `url`, false if the system refused it
}

/// Platform whose window the app can change once open. Sizes are in logical pixels.
interface WindowControl
{
    void setTitle(string title);       /// sets the title bar text
    void setVisible(bool on);          /// shows, unminimizes and raises the window, or hides it
    bool visible();                    /// true unless hidden
    void setFullscreen(bool on);       /// asks for fullscreen or ends it, `EventKind.resized` follows once done
    bool fullscreen();                 /// true while in fullscreen
    void setMinimumSize(int w, int h); /// smallest size the user can resize to, 0 for no limit
    void setIcon(Image[] icons);       /// sets the icon the window system shows, one image per size
}

/// Platform window that can take the system's keys and lock the pointer. Both apply while it has keyboard focus.
interface InputGrab
{
    bool grabKeys(bool on);    /// takes keys such as Alt+Tab from the system or gives them back, false if refused
    bool lockPointer(bool on); /// hides the pointer and reports moves in `Event.delta`, false if refused
}

/// Platform window that can show images as the cursor.
interface ImageCursors
{
    bool setCursorImage(CursorImage image); /// shows `image` until the next `setCursor`, false if it failed
}

/// Platform with images on the clipboard.
interface ImageClipboard
{
    Image clipboardImage();              /// clipboard image, or null
    bool setClipboardImage(Image image); /// sets the clipboard to a copy of `image`, null to clear, false if it failed
}

/// Light or dark system appearance, from `Appearance`.
enum ColorScheme
{
    unknown, /// the system does not say
    light,   /// dark text on light backgrounds
    dark,    /// light text on dark backgrounds
}

/// Platform that knows the system's light or dark appearance and sends `EventKind.colorScheme` when it changes.
interface Appearance
{
    ColorScheme colorScheme(); /// current system appearance
}

/// Entry of a tray icon's menu.
struct TrayEntry
{
    string label;        /// plain text, no mnemonic marker, null for a separator
    bool enabled = true; /// accepts presses
    bool checkable;      /// has a check mark, fixed once shown
    bool checked;        /// check mark on
    bool submenu;        /// opens `sub`, fixed once shown
    TrayEntry[] sub;     /// submenu entries
}

/// Tray icon shown by a platform, from `Trays.openTray`. Entries are numbered depth first: an entry, its
/// submenu's entries, then the next entry.
interface TrayIcon
{
    void setIcon(Image icon);    /// replaces the icon
    void setTooltip(string tip); /// replaces the tooltip
    /// Updates the label, enabled and checked states of entry `index`. Not for separators.
    void setEntry(size_t index, ref const TrayEntry e);
    void close();                /// removes the icon, safe to call twice
}

/// Platform with system tray icons.
interface Trays
{
    /// Shows a tray icon with `menu`, or null when the system has no tray. A press on entry `i` comes back from
    /// `wait` as a `call` event running `pressed(i)`. `icon` may be null.
    TrayIcon openTray(Image icon, string tooltip, const(TrayEntry)[] menu, void delegate(size_t) pressed);
}

/// OS window showing one popup, from `PopupWindows.openPopup`. Rectangles are in physical pixels from the top
/// left of the window it belongs to.
interface PopupWindow
{
    uint id();                                   /// `Event.surface` of the events from this window, not 0
    void move(Rect r);                           /// moves and resizes the window to `r`
    void draw(FrameMesh mesh, GlyphAtlas atlas); /// clears to transparent, draws `mesh` and presents
    void close();                                /// destroys the window, safe to call twice
}

/// Window that can show popups in OS windows of their own, so they reach past it.
interface PopupWindows
{
    /// Room popups may take, such as the display's work area, in physical pixels from the window's top left.
    /// Empty for none.
    Rect popupArea();
    /// Opens a window at `r` above `parent`, or above the window if null. `input` false lets the pointer
    /// through and leaves keyboard focus alone, as for a tooltip. Null if it failed.
    PopupWindow openPopup(PopupWindow parent, Rect r, bool input);
}

/// One top-level window of a platform: size, presenting, cursor and text input. A `Platform` is the main one. The
/// optional interfaces about a window, such as `WindowControl`, `PopupWindows`, `FileDialogs` and
/// `dentrite.access.AccessAdapter`, apply to the window that implements them.
interface PlatformWindow
{
    Metrics metrics();                 /// framebuffer size and display scale
    void present();                    /// shows what the renderer drew
    void setCursor(CursorShape shape); /// pointer shape over the window, or hides it for `CursorShape.none`
    /// Starts or stops text events, which drops any composition. `kind` picks the on-screen keyboard, and turns
    /// input methods off for a password.
    void textInput(bool on, TextKind kind);
    void textInputArea(Rect caret);    /// caret in physical pixels, where an input method shows candidates
    /// Closes the window. For a `Platform`, also every other window and what the platform holds.
    void close();
}

/// Window system side of a host: the main window, events for every window, clipboard.
interface Platform : PlatformWindow
{
    bool wait(ref Event e, Duration timeout); /// next event within `timeout`, no limit for `Duration.max`
    string clipboard();                       /// clipboard text, or null
    void setClipboard(string s);              /// sets the clipboard
}

/// Top-level window past the main one, from `Windows.openWindow`. Rectangles of its popups are from its own top
/// left.
interface TopWindow : PlatformWindow
{
    uint id();           /// `Event.window` of the events from this window, not 0
    Renderer renderer(); /// draws its frames, made with it and disposed by the host before `close`
}

/// Platform that can open top-level windows past the main one, see `Host.openWindow`.
interface Windows
{
    /// Opens a window with the title, sizes, `scale`, `hidden`, `fullscreen`, `accessibility` and `popupWindows` of
    /// `o`, or null if it failed.
    TopWindow openWindow(ref const WindowOptions o);
}

/// Draws frames for a platform.
interface Renderer
{
    void render(FrameMesh mesh, GlyphAtlas atlas, Color clear); /// clears to premultiplied `clear`, draws `mesh`
    ubyte[] readPixels();  /// last frame as RGBA8 rows, top row first
    string description();  /// renderer and driver, for logs
    void dispose();        /// frees what the renderer holds, before the platform closes
}

/// Wakes the UI loop from any thread. Does nothing while no platform is open.
void wakeUi() nothrow
{
    void function() nothrow w = atomicLoad(waker);
    if (w !is null)
    {
        w();
    }
}

/// Sets what `wakeUi` calls, null when the platform closes.
void setWaker(void function() nothrow w) nothrow
{
    atomicStore(waker, w);
}

/// Platform wake function, called by `wakeUi` from any thread.
private shared void function() nothrow waker;
