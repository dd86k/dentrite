# gallery

Every dentrite widget in its variants and states, one page each: buttons,
check boxes, radio buttons, text, right to left text, links, text boxes, text areas, spin boxes,
combo boxes, sliders, color pickers, progress bars, tabs, menus, dialogs, tooltips,
lists, a chat feed, trees, tables, layout containers, split panes, the dock and islands. Each page
is short builder code in `source/gallery/pages.d`, meant to be read next to the
running page.

## Build and run

From this directory:

```sh
dub build
./bin/dentrite-gallery                 # loads ../../fonts/ and themes/ relative to the working directory
./bin/dentrite-gallery --page dock     # opens a page by name or file name
dub test                               # builds and lays out every page headless
```

The gallery follows the system's light or dark look. View > Look or `--look light` picks one. Ctrl+R reloads
the theme file of the look in use, F12 writes a screenshot.

## Screenshots

```sh
xvfb-run -a ./bin/dentrite-gallery --shots shots/      # one PNG per page, such as shots/check-boxes.png
xvfb-run -a ./bin/dentrite-gallery --page menus --shot menu.png --script "click:237,294; wait:2"
```

`--shots` renders each page in a fresh state, so comparing a directory before
and after a change shows paint regressions: `magick compare -metric AE a.png
b.png null:`. Script steps are those of `dentrite.script`, see `--help`.
Coordinates are logical pixels, and the page content starts at x = 171.

## What's where

| Path | What |
|---|---|
| `source/app.d` | Options, window setup, `--shots` and `--shot`. |
| `source/gallery/shell.d` | Menu bar, page list and page switching, with a test building every page. |
| `source/gallery/pages.d` | The pages. |
| `themes/dark.theme` | The debugger's theme without its code view section, plus `[text.title]`. |
| `themes/light.theme` | The gallery's sizes and own variants, over the built-in light look. |
