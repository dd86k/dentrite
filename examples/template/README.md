# template

Skeleton of a dentrite application to copy: one window, fonts embedded in the
binary, no console window on Windows, and a configuration with SDL3 linked in.

## Build and run

From this directory:

```sh
dub build              # SDL3, FreeType and HarfBuzz from the system
dub build -c static    # SDL3 linked in, Linux and Windows
./bin/dentrite-template
```

`-c static` takes SDL3 from `winlibs/` in dentrite's folder, built there by
`rdmd tools/winlibs.d --sdl3`. Windows also needs `--freetype --harfbuzz` for
either configuration, see the repository README.

## Copying it

- Replace `path="../.."` with the git line commented above it.
- Point `stringImportPaths` at a folder with your fonts, and their names in
  `source/app.d`.
- The dependency is `dentrite:sdl3`, not `dentrite`: dub applies
  `subConfiguration` only to direct dependencies.

NOTE: With `/SUBSYSTEM:WINDOWS`, stdout and stderr go nowhere, uncaught
exception messages included. `AttachConsole(ATTACH_PARENT_PROCESS)` gets the
console of the shell that started the program back.
