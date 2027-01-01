# Changelog

## Unreleased

### Fixed

- Crash at startup on Windows with `accessibility` on and `accesskit.dll` found.

## 0.3.1

### Added

- `danger` variant for menu items: `menuItem("&Delete", &del, variant: "danger")`. Apps can add their own, see `MenuStyle`.

### Fixed

- Dialogs: the scroll bar no longer covers the content.
- Images failed to load in static builds with SDL3_image installed, on Linux with LDC and on Windows.

## 0.3.0

### Added

- Right to left text support (Hebrew, Arabic).
- Built-in light look. Dark stays the default.
- Color picker widget.
- Selectable text: `selectable: true` on `label` and `richText`.
- Context menus: Cut, Copy, Paste and Select all in text fields, Copy link on links.
- Clipboard images, and `clipboardOffer` to follow what the clipboard holds.
- Cursors from images with `Node.cursorImage`, and `CursorShape.none` to hide the cursor.
- F8 and Shift+F8 step through the marks of a text area. Screen readers hear the mark at the caret.
- Tab close buttons are exposed to screen readers.

### Improved

- The software renderer only redraws what changed, about 10 times faster on hover and typing. (damaged-based rendering)
- SVGs are drawn again at the size they show, and images below half size no longer alias.

### Fixed

- Invalid UTF-8 in text fields, menus, lists and combo boxes.
- Accents stay with their letter when text wraps.
- Combo boxes step through items on repeated non-ASCII letters.
- Lists reveal a row selected before the first layout.
- Every window icon size is sent on X11.

### Upgrading

- `Services` has a new method, `showTip`. Classes implementing it need one.
- `CursorShape.none` and `EventKind.clipboard` are new, add them to any `final switch`.
- `Node.cursor` is a property now. Reading and setting it works as before, taking its address does not.
- `ShapedRun.charEdges` is private, use `charSpans`.
- Text fields and links now open a menu on right click. Put a `contextMenu` around a single one to replace it.
