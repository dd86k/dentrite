# Limitations

Known gaps, by area.

## Platform

- Windows past the main one: no dragging between windows, such as a dock
  tab torn out into a window of its own, no modal or child windows, and no
  placing a window on screen. Only the main window waits for vertical blank.
  Tried on X11 only. The SDL3 platform owns SDL, reads the events of every
  window and quits SDL when the main window closes.
- Popup windows: only tried on X11. Without a compositor the shadow room
  around them shows black. Each opens its own GL context, about 10 ms with
  llvmpipe. Dialogs and other centered popups stay inside the window.
  Screenshots hold the window only, not its popup windows.
- Popup windows on Wayland: the window's place on screen is unknown, so
  popups are placed as if it sat at its display's top left. The compositor
  slides those that do not fit, and the popup follows where it went. A
  submenu may open on the side with less room.
- File dialogs on Linux need an XDG portal or zenity, else they answer as
  cancelled.
- Wayland does not report minimizing, so a minimized window still draws the
  frames asked for, such as animations.
- Tray icons: no click on the icon itself, only menu entries. No icons in
  entries, and entries cannot be added or removed once shown, close and
  open the tray again. Linux needs an AppIndicator library and a desktop
  showing StatusNotifier items. Outside Windows the loop wakes every 50 ms
  while a tray shows, as SDL runs it only while pumping events.
- `Node.grabsKeys`: tried on X11 and sway only. Windows keeps Ctrl+Alt+Del
  and Win+L. On macOS SDL does nothing unless built with
  `SDL_MAC_NO_SANDBOX`. Wayland needs a compositor with
  `zwp_keyboard_shortcuts_inhibit_manager_v1`, which may ask the user first.
  A refusal is only logged.
- `Services.lockPointer`: tried on X11 and sway only. Motion is raw, without
  the system's pointer acceleration.
- `Node.cursorImage`: tried on X11 and sway only. X11 does not scale images, the
  closest size given is drawn as is. Animations are up to the app. Island
  controls have no cursor of their own.
- `Host.fullscreen`: tried on X11 and sway only. Borderless on the window's own
  display, no exclusive display modes. Hiding a fullscreen window can lose the
  size or place it had before, and so can starting in fullscreen on Wayland.
- `Host.icon`: on Windows SDL takes one image, so the closest to the task bar
  size is used for the title bar too. Not tried there. On X11 a set past the
  server's request limit, 16 MB, loses the images that do not fit. Wayland
  needs a compositor with `xdg_toplevel_icon_manager_v1`.
- File drops: no dropped text. A drag over the window shows whether it holds
  files only at the drop. Hovering has been tried on X11 and Wayland only.
- `Host.clipboardOffer`: tried on X11 and sway only. Wayland reports changes
  only while a window has keyboard focus, and again on every focus unless the
  copy is the app's own. With SDL 3.2.10, X11 says nothing of what the
  clipboard held at start.
- `Host.setClipboard` and `setClipboardImage` on Wayland: refused when the
  window had no key press or click since another app copied, though
  `clipboardOffer` says `own`. Until a later copy is accepted, SDL does not
  read what other apps copy.
- `Host.clipboardImage`: tried on X11 and sway only. Reads PNG and BMP, writes
  both, or BMP without transparency on Windows. On X11 SDL cannot send more
  than 16 MB, so larger images do not paste, such as a 4K photo, and longer
  text is not copied. A paste encodes on the UI thread, about half a second
  for that photo.
- `Host.colorScheme` comes from SDL, `unknown` where it cannot tell, such as
  on Linux without an XDG portal. `BaseLook.follow` stays dark there.
- Tray submenus on SDL before 3.2.16 rely on a workaround that reads SDL's
  private menu struct, see `holdSubmenu` in `sdl3.d`.

## Rendering

- No Vulkan renderer. Everything above the renderer sees only `FrameMesh`.
- A changed layer uploads its whole mesh, and batches never merge across
  layers, one VAO bind per visible layer.
- Glyph quads cost about 350 ns each, most of a changed island's cost.
- Software renderer: one thread, skips raw views. Redraws the 64 pixel tiles
  that changed, so a changed image redraws everywhere it shows, and scrolling
  the whole view.
- Software windows on Wayland: SDL marks the whole window as changed on every
  frame, so the compositor still reads all of it.
- Software windows on Wayland: only tried on sway.

## Images

- SDL3_image is only loaded at run time, no configuration links it. Without it only PNG loads.
  The same goes for static builds on Windows, where it uses `SDL3.dll` instead of
  the SDL linked in.
- PNG: 16-bit samples keep their high byte, gamma, color profiles and APNG frames are ignored.
- One texture per image, no atlas, so many images split batches.
- SVGs are drawn again at the size they show up to 4096 pixels a side, larger
  ones stretch. Window and tray icons and cursors use the natural size, pass
  `Image.at(scale)` for others. Drawing runs on the UI thread, and SDL3_image
  leaves out text, filters and other parts of the format.
- Images stretched out of their aspect blur along the side that shrinks less,
  below half size.
- No rounded corners.
- Animations show their first frame.
- A scaled sub-image blends in pixels just outside it, more of them the
  smaller it is drawn.

## Text

- Fallback glyphs take the slot font's line height and regular weight.
- Color glyphs: CBDT bitmap (Noto) and COLRv0 (Segoe, Twemoji) fonts. COLRv1
  and SVG fonts draw nothing, sbix (Apple) is untested and not in the system
  list. Color glyphs snap to whole pixels, bitmaps scale up without smoothing.
- Right to left text: only the text, the layout does not mirror. Rows, menus,
  icons, sliders and scroll bars stay left to right. A paragraph runs the way
  of its first letter, start it with U+200E or U+200F for the other one.
- Left and Right follow the paragraph, so inside a word of the other direction
  the caret moves against the arrow. Where directions meet it shows at one of
  the two places, beside the more deeply nested text.
- Text areas without `wrap` start scrolled to the left, also for right to left
  lines wider than the view.
- Arabic broken inside a word keeps its joined forms at the break.
- Emoji presentation comes from a built-in table, not Unicode data.
- OpenType features apply to a whole label, text box or text area, not a
  range. Other widgets shape with the font defaults. Variable font axes stay at
  their defaults.
- Highlighting: spans of a line do not overlap, so nested styles need a
  style of their own. Span styles pick `mono` or the area's font, not a slot
  from `addFont`. Lines of one style that touch are one block, so
  two such headings in a row get no space between them. Text boxes have no
  highlighting or marks.
- Italics without a font from `Host.setFaces` are slanted upright glyphs, not
  true italics. Weights are not faked, so strong `mono` text needs a font.
  `setFont` does not change the faces of the font it replaces.
- Without fontconfig (Windows, macOS, Linux without it), fallbacks come
  from a fixed path list, and `findFont` reads the font folders and maps
  generic names to a fixed family list. It skips named instances of
  variable fonts and fontconfig's substitutes for a missing family, such as
  Liberation Sans for Arial.
- Input methods: the platform draws the candidate list. A press in a text
  area waits for the commit. Lists show no composition.
- X11 without an input method: dead key accents do not show.
- Password boxes ask SDL for password text input. Whether the input method
  turns off is up to SDL and the platform. Where it stays on, the composition
  is hidden and only its commit lands. The text stays in memory as a plain
  string.
- `Host.setFont` swaps slot fonts only, fallback fonts are fixed once the
  window opens.
- Slots from `addFont` stay until the app closes. A font added by path is
  opened again for each size, and each open size keeps the file mapped,
  so on Windows it cannot be deleted while the app runs. A FreeType that
  reads files with stdio holds a file handle per size instead, and past the
  C library's limit, sizes opened later draw as `ui`.
- Font dialog: outline TrueType and OpenType fonts only, variable fonts as
  their named instances. A name its own font cannot draw shows in the UI
  font, the preview shows missing glyphs as boxes. Families are read once
  per dialog, fonts installed later need a new one.
- fcitx5 on Wayland repeats a held key as releases and presses, so while text
  input is on `Node.onKeyUp` runs for each repeat.
- With `Host.onText` set and focus outside text fields, an input method's
  composition shows nowhere, only its commit reaches the handler.
- `ui.withStyle` edits do not reach island labels, which resolve their style
  at layout.

## Accessibility

- A label names a control only when linked by `label(..., for_: control)`,
  or in an island by `forNext: true` on a label declared right before it.
  Over AT-SPI the control gets the name but no labelled-by relation, which
  accesskit-c 0.23 does not map.
- Text areas: screen readers get neither tokens nor span styles, and a mark
  only once the caret is in it, not while they read past it. AccessKit's Linux
  adapter does not pass on error flags of a text range.
- Character bounds follow code points, not grapheme clusters. A text area
  reports none while an input method composes.
- Table cells carry their row and column, but accesskit-c 0.23 has no AT-SPI
  table interface, so Orca reads them as plain cells.
- Island text boxes take no `setValue` or `setSelection`.
- Screen readers have only been tried on Linux (AT-SPI). The Windows adapter
  has been run under Wine, the macOS one not at all.

## Touch

- One pointer, from the mouse events SDL makes of touches and pens. No pinch
  zoom or other multi-touch gestures.
- A touch press reaches a control it missed by `ScrollStyle.touchReach`, but
  not the controls of an island, which hits as one node.
- Touch sizes leave dock tab bars, scroll bars and text sizes as they are.
  Check boxes and radios get a bigger box but no taller row.
- Touch selection handles are for retained text boxes, text areas and
  selectable text, not island text boxes. They follow the text one frame
  late. There is no floating cut, copy or paste bar, the context menu opens
  first and the handles show once it closes.
- Selected text moves by dragging it with a mouse only, a touch or pen drag
  selects or scrolls.
- Drag scrolling covers scroll views, tables, text areas and tab bars. Dock tab
  strips and island scroll areas take the wheel only.
- Several rows or nodes move by touch only if selected before, such as from the
  keyboard, as a tap selects one alone.
- No overscroll bounce. A drag goes to the innermost view that can scroll
  its way and does not pass to the outer one when that view reaches its end.
- A touch press inside a view that scrolls by dragging shows no press until
  it lifts, moves a way the view does not scroll, or `pressDelay` passes.

## Widgets

- The default Cut, Copy and Paste menu is for retained text fields, not island
  text boxes. Paste is offered without looking at the clipboard. Screen
  readers are not offered the menu on spin boxes and editable combo boxes.
- Lists, trees, tables: type-ahead matches the text start only.
- Text fields: selected text moves by drag within its own field only, not to
  another field or program.
- Lists, tables, trees: items move within one view only, not to another one.
  Rows of a `keyedColumn` do not move.
- Tables need a bounded height.
- Virtual list: a width or theme change measures rows again, from the one at
  the top of the view.
- Labels and rich text: tab stops are fixed at 4 spaces. Text boxes turn
  tabs into spaces.
- Text areas: `hardTabs` is not guessed from the text. Tab stops count from the
  line start, also on its wrapped rows. Bound to a string signal, every edit
  joins the whole text into it, a `TextDocument` does not. An edit shapes and
  wraps only the lines it touched, but places every row again, fine for tens of
  thousands of lines, not huge files. The first layout highlights and shapes every line.
- Sliders: horizontal only, no tick marks.
- Color pickers: no picking from the screen, no saved or preset colors, sRGB
  only. Channels are RGB boxes, HSV has the area and the hue bar but no boxes.
  Islands have the button, not the picker in place.
- Split panes: two panes each, nest them for more. Touch reaches the divider
  from `ScrollStyle.touchReach` past its grab band.
- Tab bars: no dragging between bars, use a dock for that. With `onMove` a pen
  drag moves a tab, so a pen does not swipe the strip.
- Spin boxes: plain decimals only, no units, separators or hex.
- Tooltips: text only.
- Links: no visited state. Links in wrapped text take `richText`, which islands
  do not have, put labels and links in a row there.
- Rich text: spans pick a text variant, not a font or color of their own.
- Selectable labels and rich text: a selection stays within one of them, and
  dragging past the edge of a scroll view does not scroll it. No Shift+arrows,
  and Tab does not stop there, so without a pointer only a screen reader
  reaches the text. Its caret and selection are not exposed. Not in islands.
- Links in islands have no menu to copy their address.
- Popups: a plain column stretches to the window width, give it a width.
  Menus size to their items.
- Menus: mnemonics show only after a menu opened from the keyboard (Alt alone
  is not seen without key releases). A press on an island menu button cannot
  be dragged onto an item.
- Combo boxes: natural width measures the first 1000 labels, give longer lists
  a width. Filtering is substring in item order, no ranking. Island combo
  boxes are not editable, and a press on them cannot be dragged onto an item.

## Dock

- Floating windows stay inside the main window.
