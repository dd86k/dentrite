# Changelog

## 0.3.0

### Added

- Right to left text (Hebrew, Arabic), also mixed with left to right. The layout does not mirror.
- Built-in light look: `WindowOptions.baseLook` picks dark, light or the system's. Dark stays the default.
- Color picker: `colorPicker` and `colorButton`, plus `DrawList.gradient`, `Hsv`, `Color.hex` and `hexColor`.
- Selectable text: `selectable: true` on `label` and `richText`.
- Context menus: Cut, Copy, Paste and Select all in text fields, Copy link on links.
- Clipboard images, and `clipboardOffer` to follow what the clipboard holds.
- Cursors from images with `Node.cursorImage`, and `CursorShape.none` to hide the cursor.
- F8 and Shift+F8 step through the marks of a text area. Screen readers hear the mark at the caret.
- Tab close buttons are exposed to screen readers.

### Improved

- The software renderer only redraws what changed, about 10 times faster on hover and typing.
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
