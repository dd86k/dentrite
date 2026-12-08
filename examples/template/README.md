# template

Skeleton of a dentrite application to copy: one window, fonts embedded in the
binary, no console window on Windows, and a configuration with SDL3, FreeType
and HarfBuzz linked in.

## Build and run

From this directory:

```sh
dub build              # SDL3, FreeType and HarfBuzz from the system
dub build -c static    # all three linked in, Linux and Windows
./bin/dentrite-template
```

`-c static` takes the libraries from `deps/` in dentrite's folder, built
there by `rdmd tools/deps.d --sdl3 --freetype --harfbuzz`. Windows needs
`--freetype --harfbuzz` for either configuration.

With dentrite from git, its folder is in dub's package cache, one per commit.
To keep the libraries in one place, build them with `--out DIR` and add the
path to the `static` configuration:

```sdl
lflags "-L$HOME/.local/lib/dentrite" platform="linux"
lflags "/LIBPATH:$PACKAGE_DIR/libs" platform="windows"
```

## Copying it

- Replace `path="../.."` with the git line commented above it.
- Point `stringImportPaths` at a folder with your fonts, and their names in
  `source/app.d`.
- The dependency is `dentrite:sdl3`, not `dentrite`: dub applies
  `subConfiguration` only to direct dependencies.

NOTE: With `/SUBSYSTEM:WINDOWS`, stdout and stderr go nowhere, uncaught
exception messages included. `AttachConsole(ATTACH_PARENT_PROCESS)` gets the
console of the shell that started the program back.
