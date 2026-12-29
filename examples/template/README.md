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

`-c static` takes the libraries from `deps/` in dentrite's folder. Windows
needs them for either configuration. Put them there with:

```sh
rdmd ../../tools/deps.d    # here, with dentrite taken by path
dub run dentrite:deps      # in a copy using a dentrite release
```

Run it again after upgrading dentrite, as a release has one folder per version
in dub's package cache. Libraries built before are only copied.

To take them from a folder of your own, use `--out DIR` and add the path to
the `static` configuration:

```sdl
lflags "-L$HOME/.local/lib/dentrite" platform="linux"
lflags "/LIBPATH:$PACKAGE_DIR/libs" platform="windows"
```

## Copying it

- Replace `path="../.."` with the `version` line commented above it.
- Point `stringImportPaths` at a folder with your fonts, and their names in
  `source/app.d`.
- The dependency is `dentrite:sdl3`, not `dentrite`: dub applies
  `subConfiguration` only to direct dependencies.

NOTE: With `/SUBSYSTEM:WINDOWS`, stdout and stderr go nowhere, uncaught
exception messages included. `AttachConsole(ATTACH_PARENT_PROCESS)` gets the
console of the shell that started the program back.
