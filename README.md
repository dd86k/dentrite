# dentriteui

Dentrite is a retained, signal-based UI library.

Research exercise iterated over checking different patterns and existing
libraries.

> [!WARNING]
> **WORK IN PROGRESS**: Under heavy development.

Why:
- ddui is immediate-mode only and less suited for a full GUI app.
- Personal curiosity, learning modern UI architectures and syntax.
- D source makes some optimizations available.

## Features

- Retained node tree driven by signals.
- Immediate-mode islands on the same layout and renderer.
- Responsive layouts: window breakpoints, a squeeze picking a child by
  the space it gets, split views and width caps.
- Raw GL islands for custom drawing.
- SDL3 window, OpenGL 3.3 or software renderer.
- FreeType and HarfBuzz text, OpenType features per style.
- AccessKit accessibility, opt-in.
- No UI library underneath.

Design: path C of `research/report.html`, section 11.

## Screenshots

![Table with sortable, resizable columns over 5,000 rows](screenshots/tables.png)
![Menu bar with a submenu open over a tree view](screenshots/menu.png)
![Debugger demo: docked panes, disassembly, registers and console](screenshots/debugger.png)

<!-- `rdmd tools/screenshots.d` writes screenshots. -->

## Status

- 0.x versions: the API can change between minor versions.
- Only Linux and Windows have been tested.

## Documentation

- [Usage guide](https://dd86k.github.io/dentrite/), a chapter per topic.
- [API reference](https://dd86k.github.io/dentrite/api/), every module.

## Layout

| Path | What |
|---|---|
| `core/` | `dentrite:core`: no SDL or GL. Host, headless platform, software renderer. |
| `gl33/` | `dentrite:gl33`: GL 3.3 renderer. GL loads through the platform. |
| `sdl3/` | `dentrite:sdl3`: SDL3 platform and `Window`. |
| `examples/debugger/` | Debugger-shaped demo. Its README has timings. |
| `examples/gallery/` | One page per widget, with screenshots. |
| `examples/template/` | Skeleton application to copy: embedded fonts, static configuration. |
| `guide/` | Usage guide, a chapter per topic, see `guide/README.md`. |
| `fonts/` | Inter, JetBrains Mono and a few Noto Color Emoji, for tests and examples. |
| `research/` | Architecture study, see `research/README.md`. |

## Build

Needs SDL3 3.2+, FreeType, HarfBuzz and dub.
Tested with ldc2 1.40 and dmd 2.110 on Debian 13.

```sh
apt install libsdl3-dev libfreetype-dev libharfbuzz-dev # required deps
apt install libsdl3-image-dev      # optional, image files other than PNG, loaded at run time
dub test                           # test every subpackage, from the repo root
dub test :core                     # test core library, no SDL needed
rdmd tools/apidoc.d                # builds API reference into bin/apidoc/
cd examples/debugger && dub        # build and run debugger example
```

As a dependency:

```sdl
dependency "dentrite" version="~>0.3.1"        # everything
dependency "dentrite:core" version="~>0.3.1"   # custom platform or headless
```

Bindings are hand-written `extern(C)` in `*/source/dentrite/c/`, no ImportC (finicky
on Windows).

### Static libraries

On Linux and Windows, SDL3, FreeType and HarfBuzz can be linked in from
`deps/` (SDL needs CMake, uses Ninja when found). From a project using
dentrite, once and after each dentrite upgrade:

```sh
dub run dentrite:deps
dub build --override-config=dentrite:sdl3/static
```

It builds the libraries from source, then copies them into `deps/` of the
dentrite release the project selected. Builds are kept per user, in
`%LOCALAPPDATA%\dentrite\deps` or `~/.cache/dentrite/deps`, so the next project
or upgrade is only a copy unless the library versions or build options changed.
That folder can be deleted at any time.

dub doesn't find `dentrite:deps` when the project takes dentrite by `path=`.
Run `rdmd path/to/dentrite/tools/deps.d` from the project instead. From this
repository:

```sh
dub run :deps                      # or rdmd tools/deps.d
dub test -c unittest-static        # test every subpackage against it
```

Options go after `--`. `--sdl3`, `--freetype` and `--harfbuzz` build only those
named, and each takes `=VERSION` or `=path/to/source`. `--force` builds again.

An application can pick the static configuration in its own `dub.sdl`, see
`examples/template/`. With `--out DIR`, the libraries go elsewhere, for projects
without dentrite too, and the application adds `-LDIR` (Linux) or
`/LIBPATH:DIR` (Windows) to its `lflags`. On Windows, it then copies `SDL3.dll`
itself for the dynamic configuration.

The tool warns when SDL lists a system library the `static` configuration in
`dub.sdl` lacks. On Linux, it warns when SDL was built without X11, Wayland,
D-Bus, IBus or audio, which SDL's CMake drops when their headers are missing,
and prints the command installing them on Debian or Fedora. On Windows, it also
builds `SDL3.lib` and `SDL3.dll` for the dynamic configuration.

### Windows

- dub links `SDL3.lib`, `freetype.lib`, `harfbuzz.lib`, also from `deps/`.
- `dub run dentrite:deps` builds all of them, see above. It needs Visual
  Studio's C++ tools, with CMake for SDL. FreeType gets zlib and libpng
  compiled in, for color emoji.
- `SDL3.lib` and `SDL3.dll` can also come from SDL's VC release. DLLs in
  `deps/`, such as `SDL3.dll` and the optional `SDL3_image.dll`, are copied
  next to the program.

## Modules

`core/source/dentrite/`:

| Module | What |
|---|---|
| `geom.d` | Point, Size, Rect, Insets, Color, Hsv, hex colors. |
| `signals.d` | Signals and effects. |
| `node.d` | Retained tree: layout, cached layers, input, focus, owner scopes. |
| `containers.d` | Row, column, grid, stack, padding, panel, sized box, separator, scroll view. |
| `widgets/` | Widgets, one module each. See the gallery. |
| `immediate.d` | Island core: builds retained nodes, opens popups. |
| `island.d` | Island node and raw view. |
| `overlay.d` | Popups: anchoring, flip and clamp, light dismiss, modal. |
| `command.d` | Commands and shortcuts. |
| `tray.d` | System tray icon with a menu of menu items. |
| `dock.d` | Docking: tabs, splitters, floating panes, layout save and restore. |
| `access.d` | Accessibility tree, diffed per frame. |
| `text.d` | Fonts with fallback, shaping cache, wrapping, glyph atlas. |
| `bidi.d`, `biditables.d` | Order of mixed left to right and right to left text (UAX #9). |
| `utf.d` | Steps through text that may hold invalid UTF-8. |
| `image.d`, `png.d` | Premultiplied RGBA8 images, PNG reading and writing. |
| `tiles.d` | Which parts of an image or a software frame changed when. |
| `draw.d` | Draw commands, tessellator, batches, layer compositor. |
| `host.d` | Window contents: input routing, focus, keys, frames, screenshots. |
| `platform.d` | `Platform` and `Renderer` interfaces, events, window options. |
| `loop.d` | Frame scheduling: requests, timers, frame cap. |
| `headless.d` | Platform without a window. |
| `script.d` | Scripted input for headless runs. |
| `backend/software.d` | CPU renderer, redraws what changed. |
| `theme.d`, `lighttheme.d` | Theme files, the built-in light look. |
| `mailbox.d`, `virtual.d` | UI thread mailbox, list virtualization. |
| `c/` | FreeType and HarfBuzz bindings. |

`gl33/source/dentrite/`:

| Module | What |
|---|---|
| `backend/gl33.d`, `c/gl.d` | GL 3.3 renderer and bindings. |

`sdl3/source/dentrite/`:

| Module | What |
|---|---|
| `window.d` | `Window`, a host on the SDL3 platform. |
| `sdl3.d`, `c/sdl.d` | SDL3 platform: window, events, cursors, file dialogs, tray icons. |
| `sdlclipboard.d` | Clipboard text and images, and what a change offers. |
| `deadkeys.d`, `c/wayland.d` | Dead keys on Wayland without an input method. |
| `wlshm.d` | Software frames on Wayland without loading GL. |
| `accesskit.d`, `c/accesskit.d` | AccessKit adapter. |
| `sdlimage.d`, `c/sdlimage.d` | Image files through SDL3_image, PNG without it. |

### Environment variables

| Variable | Effect |
|---|---|
| `DENTRITE_LOG_INPUT=1` | Print key, text and composition events. |
| `DENTRITE_ACCESSKIT` | Path to libaccesskit, if not on the library path. |
| `DENTRITE_SDL_IMAGE` | Path to SDL3_image, if not on the library path. |

libaccesskit, SDL3_image, libwayland-client and libxkbcommon load at run time.

## License

MIT-0, see `LICENSE`.

Fonts in `fonts/` are all licensed under SIL Open Font License 1.1 (OFL-1.1).