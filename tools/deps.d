#!/usr/bin/env rdmd
/// Builds static FreeType, HarfBuzz and SDL3 libraries from source, once per user, and copies them into the
/// `deps/` directory of dentrite, where dub looks for them on Windows, and on Linux with the
/// `dentrite:sdl3/static` configuration. `--out` copies them elsewhere. Run `dub run dentrite:deps` from a project
/// using dentrite, or `rdmd tools/deps.d` (or `ldc2 -run tools/deps.d`) from a checkout. `--help` lists the options.
///
/// Sources and built libraries stay in `%LOCALAPPDATA%\dentrite\deps`, or `~/.cache/dentrite/deps` elsewhere. A
/// library is built again when its version, sources, defines or compiler flags change, or with `--force`.
///
/// On Windows it compiles with cl, taken from PATH or else from the newest Visual Studio found by vswhere. The
/// static C runtime (/MT) matches LDC's default, `--md` switches to /MD for `-link-defaultlib-shared`. Elsewhere
/// it uses cc, c++ and ar. SDL3 builds with CMake, and Ninja when found. On Linux, it warns about SDL features
/// CMake left out for missing headers.
/// NOTE: FreeType gets the modules dentrite needs: TrueType and CFF outlines, the autohinter, the smooth
/// rasterizer, and zlib and libpng compiled into the same library for WOFF and PNG color emoji (CBDT). Type 1,
/// bitmap font formats, SDF and SVG are left out. With cl, FreeType reads fonts through its Windows file layer,
/// which maps each file and closes its handles. The stdio layer keeps one C runtime file open per face, 512 at
/// most by default.
module deps;

import core.thread : Thread;
import core.time : seconds;
import std.algorithm.searching : all, any, canFind, endsWith, startsWith;
import std.ascii : isDigit;
import std.array : join, replace, split;
import std.digest : LetterCase, toHexString;
import std.digest.sha : sha256Of;
import std.file : copy, exists, isDir, mkdirRecurse, read, readText, remove, rename, rmdirRecurse, write;
import std.format : format;
import std.getopt : defaultGetoptPrinter, getopt, GetoptResult;
import std.json : JSONValue, parseJSON;
import std.path : absolutePath, buildNormalizedPath, buildPath, dirName, dirSeparator, expandTilde, pathSplitter;
import std.process : Config, environment, execute, spawnProcess, wait;
import std.stdio : stderr, stdout, writefln, writeln;
import std.string : indexOf, lineSplitter, strip;
import std.typecons : Tuple;
import std.uni : toLower, toUpper;
import std.zip : ArchiveMember, ZipArchive;
version (linux) import core.sys.posix.unistd : getuid;

/// FreeType version downloaded by a bare `--freetype`.
enum freetypeDefault = "2.13.3";
/// zlib version FreeType is built with.
enum zlibVersion = "1.4";
/// libpng version FreeType is built with.
enum libpngVersion = "1.6.59";
/// HarfBuzz version downloaded by a bare `--harfbuzz`.
enum harfbuzzDefault = "15.2.0";
/// SDL3 version downloaded by a bare `--sdl3`.
enum sdl3Default = "3.4.20";
/// User agent for downloads.
enum userAgent = "dentrite-deps";
/// File marking a finished cache entry.
enum doneMark = "done";

version (Windows)
{
    /// Files FreeType installs.
    immutable string[] freetypeFiles = ["freetype.lib"];
    /// Files HarfBuzz installs.
    immutable string[] harfbuzzFiles = ["harfbuzz.lib"];
    /// Files SDL3 installs.
    immutable string[] sdlFiles = ["SDL3-static.lib", "SDL3.lib", "SDL3.dll"];
}
else
{
    /// Files FreeType installs.
    immutable string[] freetypeFiles = ["libfreetype.a"];
    /// Files HarfBuzz installs.
    immutable string[] harfbuzzFiles = ["libharfbuzz.a"];
    /// Files SDL3 installs.
    immutable string[] sdlFiles = ["libSDL3.a"];
}

/// FreeType module classes kept from the source tree's module list.
immutable string[] freetypeModules = [
    "autofit_module_class", "tt_driver_class", "cff_driver_class", "psaux_module_class", "psnames_module_class",
    "pshinter_module_class", "sfnt_module_class", "ft_smooth_renderer_class",
];

/// FreeType sources for those modules, relative to the source tree.
immutable string[] freetypeSources = [
    "src/base/ftsystem.c", "src/base/ftinit.c", "src/base/ftdebug.c", "src/base/ftbase.c", "src/base/ftbbox.c",
    "src/base/ftbitmap.c", "src/base/ftglyph.c", "src/base/ftmm.c", "src/base/ftstroke.c", "src/base/ftsynth.c",
    "src/autofit/autofit.c", "src/cff/cff.c", "src/gzip/ftgzip.c", "src/psaux/psaux.c", "src/pshinter/pshinter.c",
    "src/psnames/psnames.c", "src/sfnt/sfnt.c", "src/smooth/smooth.c", "src/truetype/truetype.c",
];

/// FreeType's Windows file layer, built with cl in place of `src/base/ftsystem.c`.
enum freetypeWindowsSystem = "builds/windows/ftsystem.c";

/// zlib sources, the gz file functions left out.
immutable string[] zlibSources = [
    "adler32.c", "compress.c", "crc32.c", "deflate.c", "inffast.c", "inflate.c", "inftrees.c", "trees.c",
    "uncompr.c", "zutil.c",
];

/// libpng sources.
immutable string[] libpngSources = [
    "png.c", "pngerror.c", "pngget.c", "pngmem.c", "pngpread.c", "pngread.c", "pngrio.c", "pngrtran.c",
    "pngrutil.c", "pngset.c", "pngtrans.c", "pngwio.c", "pngwrite.c", "pngwtran.c", "pngwutil.c",
];

/// FreeType options for PNG glyphs and the zlib above, and libpng without the SIMD sources in its CPU directories.
/// NOTE: zlib symbols get a z_ prefix, as DMD's Phobos carries its own zlib in a single object file that would
/// clash. Z_PREFIX skips z_errmsg, renamed by hand.
immutable string[] freetypeDefines = [
    "FT2_BUILD_LIBRARY", "FT_CONFIG_OPTION_USE_PNG", "FT_CONFIG_OPTION_SYSTEM_ZLIB", "Z_PREFIX",
    "z_errmsg=z_z_errmsg", "PNG_ARM_NEON_OPT=0", "PNG_INTEL_SSE_OPT=0", "PNG_MIPS_MSA_OPT=0", "PNG_MIPS_MMI_OPT=0",
    "PNG_POWERPC_VSX_OPT=0", "PNG_LOONGARCH_LSX_OPT=0", "PNG_RISCV_RVV_OPT=0",
];

/// FreeType functions HarfBuzz looks for at configure time, all present since FreeType 2.11.
immutable string[] harfbuzzFreetypeDefines = [
    "HAVE_FREETYPE", "HAVE_FT_GET_VAR_BLEND_COORDINATES", "HAVE_FT_SET_VAR_BLEND_COORDINATES",
    "HAVE_FT_DONE_MM_VAR", "HAVE_FT_GET_TRANSFORM",
];

/// Compiler and archiver commands with the environment they run in.
struct Tools
{
    bool msvc;           /// cl and lib, else cc, c++ and ar
    bool sharedCrt;      /// /MD in place of /MT
    string cc;           /// C compiler
    string cxx;          /// C++ compiler
    string ar;           /// archiver
    string path;         /// PATH the tools see
    string[string] env;  /// whole environment for the tools, null to inherit
}

/// Cache directory of one library build.
struct Entry
{
    string dir;  /// where the libraries go
    bool ready;  /// built before, nothing to do
}

/// Prints the start of stage `what`.
void stage(string what)
{
    writeln("== ", what);
    stdout.flush();
}

/// Prints step `msg` of a stage.
void step(string msg)
{
    writeln("   ", msg);
    stdout.flush();
}

/// True when `what` is a version to download, false for a source directory.
bool isVersion(string what)
{
    return what.all!(c => isDigit(c) || c == '.');
}

/// Directory shared by every project of this user for sources and built libraries.
string cacheDir()
{
    version (Windows)
    {
        string base = environment.get("LOCALAPPDATA", "");
        if (base.length == 0)
        {
            throw new Exception("LOCALAPPDATA is not set, no place for the cache");
        }
    }
    else
    {
        string base = environment.get("XDG_CACHE_HOME", "");
        if (base.length == 0)
        {
            base = expandTilde("~/.cache");
        }
    }
    return buildPath(base, "dentrite", "deps");
}

/// Compiler flags for C, or C++ with `cpp`, without defines and include directories.
string[] compileFlags(bool msvc, bool sharedCrt, bool cpp)
{
    if (msvc)
    {
        string[] flags = ["/nologo", "/c", "/O2", "/DNDEBUG", sharedCrt ? "/MD" : "/MT", "/utf-8",
            "/D_CRT_SECURE_NO_WARNINGS", "/D_CRT_NONSTDC_NO_WARNINGS"];
        return cpp ? flags ~ ["/std:c++17", "/bigobj", "/EHs-c-", "/GR-"] : flags;
    }
    string[] flags = ["-c", "-O2", "-DNDEBUG", "-fPIC"];
    return cpp ? flags ~ ["-std=c++17", "-fno-exceptions", "-fno-rtti"] : flags;
}

/// Defines HarfBuzz is built with.
string[] harfbuzzDefines(bool msvc)
{
    // Without it, std::mutex in place of pthread needs libstdc++
    return harfbuzzFreetypeDefines.dup ~ (msvc ? null : ["HAVE_PTHREAD"]);
}

/// CMake options for SDL3, without paths.
string[] sdlOptions(bool msvc, bool sharedCrt)
{
    // The lib directory is pinned so a distribution's lib64 can't move the archive. Only Windows needs the DLL,
    // Linux has a system SDL3 for the dynamic configuration.
    string[] options = ["-DCMAKE_BUILD_TYPE=Release", "-DCMAKE_INSTALL_LIBDIR=lib",
        "-DSDL_SHARED=" ~ (msvc ? "ON" : "OFF"), "-DSDL_STATIC=ON", "-DSDL_TESTS=OFF", "-DSDL_TEST_LIBRARY=OFF",
        "-DSDL_EXAMPLES=OFF"];
    if (msvc)
    {
        // NOTE: cl can't write its precompiled header on a VM shared folder
        return options ~ ["-DCMAKE_MSVC_RUNTIME_LIBRARY=" ~ (sharedCrt ? "MultiThreadedDLL" : "MultiThreaded"),
            "-DCMAKE_DISABLE_PRECOMPILE_HEADERS=ON"];
    }
    return options ~ "-DCMAKE_POSITION_INDEPENDENT_CODE=ON";
}

/// Everything besides its version that decides how FreeType comes out, for its cache key.
/// NOTE: a build change made outside of the lists and functions named in these recipes needs a new entry here.
string[] freetypeRecipe(bool msvc, bool sharedCrt)
{
    return [zlibVersion, libpngVersion, msvc ? freetypeWindowsSystem : ""] ~ freetypeModules ~ freetypeSources
        ~ zlibSources ~ libpngSources ~ freetypeDefines ~ compileFlags(msvc, sharedCrt, false);
}

/// Same for HarfBuzz.
string[] harfbuzzRecipe(bool msvc, bool sharedCrt)
{
    return harfbuzzDefines(msvc) ~ compileFlags(msvc, sharedCrt, true);
}

/// Cache entry of `name` built from `versions` with `recipe`, emptied unless it is ready. An entry with a source
/// directory in `versions` is never ready, as its files may have changed.
Entry openEntry(string cache, string name, string[] versions, string[] recipe, bool sharedCrt, bool force)
{
    bool pinned = versions.all!(v => isVersion(v));
    string[] key = [name] ~ (pinned ? versions : ["local"]);
    version (Windows)
    {
        key ~= sharedCrt ? "md" : "mt";
    }
    key ~= toHexString!(LetterCase.lower)(sha256Of(recipe.join("\n")))[0 .. 8].idup;
    Entry e;
    e.dir = buildPath(cache, key.join("-"));
    e.ready = pinned && force == false && exists(buildPath(e.dir, doneMark));
    if (e.ready)
    {
        stage(name ~ ": built before, " ~ e.dir);
        return e;
    }
    if (exists(e.dir))
    {
        rmdirRecurse(e.dir);
    }
    mkdirRecurse(e.dir);
    return e;
}

/// Delete the object files of a finished build, and mark it ready for the next run unless `keep` is false.
void closeEntry(Entry e, bool keep = true)
{
    rmdirRecurse(buildPath(e.dir, "obj"));
    if (keep)
    {
        write(buildPath(e.dir, doneMark), "");
    }
}

/// Folder of the dentrite that the dub project in the current directory uses, or `own`, the one with this tool,
/// outside of a project.
/// NOTE: `dub run dentrite:deps` runs the newest dentrite installed, the project may have selected another.
string dentriteDir(string own)
{
    string cwd = buildNormalizedPath(absolutePath("."));
    if (cwd == own || ["dub.sdl", "dub.json", "package.json"].any!(f => exists(f)) == false)
    {
        return own;
    }
    stage("Project: " ~ cwd);
    Tuple!(int, "status", string, "output") r = execute(["dub", "describe"], null, Config.stderrPassThrough);
    if (r.status != 0)
    {
        throw new Exception("dub describe failed, --out DIR skips it");
    }
    JSONValue j = parseJSON(r.output);
    foreach (ref JSONValue p; j["packages"].array)
    {
        string name = p["name"].str;
        if (name == "dentrite" || name.startsWith("dentrite:"))
        {
            string dir = buildNormalizedPath(p["path"].str);
            step(format("dentrite %s in %s", p["version"].str, dir));
            return dir;
        }
    }
    throw new Exception("the project in " ~ cwd ~ " does not use dentrite, pass --out DIR");
}

/// Copy `files` of cache entry `e` into `outDir`.
void install(Entry e, const(string)[] files, string outDir)
{
    foreach (string f; files)
    {
        step(f);
        copy(buildPath(e.dir, f), buildPath(outDir, f));
    }
}

/// Download `link` to `path` with curl. A file saved there by hand is used in its place on the next run.
void download(string link, string path)
{
    // --retry leaves out dropped and refused connections, --retry-all-errors is missing from older Windows curl
    enum int attempts = 4;
    int status;
    foreach (int n; 1 .. attempts + 1)
    {
        status = wait(spawnProcess(["curl", "-fL", "--retry", "2", "-A", userAgent, "-o", path ~ ".part", link]));
        if (status == 0)
        {
            rename(path ~ ".part", path);
            return;
        }
        // 22 is an HTTP error such as 404
        if (status == 22 || n == attempts)
        {
            break;
        }
        step(format("curl failed with code %s, attempt %s of %s", status, n + 1, attempts));
        Thread.sleep(seconds(2 * n));
    }
    throw new Exception(format("curl failed with code %s, save %s as %s and run this again", status, link, path));
}

/// Source tree of library `label` for `what`: version `what` downloaded and unpacked into `srcDir` once, or else
/// directory `what`. `url` takes the version with dots replaced by `sep`. `marker` is a file every tree has.
/// `keep` lists the directories unpacked, all of them when null.
string sources(string label, string what, string srcDir, string url, string sep, string marker, string[] keep)
{
    string tree;
    if (isVersion(what) == false)
    {
        if (exists(what) == false || isDir(what) == false)
        {
            throw new Exception(what ~ " is neither a version nor a directory");
        }
        tree = absolutePath(what);
        stage(label ~ ": sources in " ~ tree);
    }
    else
    {
        stage(label ~ " " ~ what ~ ": sources");
        string zip = buildPath(srcDir, label.toLower ~ "-" ~ what ~ ".zip");
        if (exists(zip))
        {
            step("downloaded before: " ~ zip);
        }
        else
        {
            string link = format(url, what.replace(".", sep));
            step("download " ~ link);
            download(link, zip);
        }
        tree = unzip(zip, srcDir, keep);
    }
    if (exists(buildPath(tree, marker)) == false)
    {
        throw new Exception(format("%s has no %s, not a source tree", tree, marker));
    }
    return tree;
}

/// Unpacks the parts of `zip` under the `keep` directories of its top directory, or all of it when `keep` is
/// null, into `dir`, unless done before with the same `keep`. Returns the unpacked top directory.
string unzip(string zip, string dir, string[] keep)
{
    ZipArchive archive = new ZipArchive(read(zip));
    string top;
    foreach (string name, ArchiveMember m; archive.directory)
    {
        top = name[0 .. name.indexOf('/') + 1];
        break;
    }
    if (top.length == 0)
    {
        throw new Exception(zip ~ " has no top directory");
    }
    string tree = buildPath(dir, top[0 .. $ - 1]);
    string done = tree ~ ".unpacked";
    string kept = keep is null ? "*" : keep.join("\n");
    if (exists(done) && readText(done) == kept)
    {
        step("unpacked before: " ~ tree);
        return tree;
    }
    step("unpack to " ~ tree);
    string base = buildNormalizedPath(absolutePath(dir)) ~ dirSeparator;
    size_t count;
    foreach (string name, ArchiveMember m; archive.directory)
    {
        string inner = name.startsWith(top) ? name[top.length .. $] : null;
        if (name.endsWith("/") || inner.length == 0
            || (keep !is null && keep.any!(k => inner.startsWith(k)) == false))
        {
            continue;
        }
        string path = buildNormalizedPath(absolutePath(dir), name);
        if (path.startsWith(base) == false)
        {
            throw new Exception("archive entry outside the directory: " ~ name);
        }
        mkdirRecurse(dirName(path));
        write(path, archive.expand(m));
        ++count;
    }
    write(done, kept);
    step(format("%s files", count));
    return tree;
}

/// Compiles FreeType from `src`, with zlib from `zlibSrc` and libpng from `pngSrc`, into a static library in
/// `outDir`.
void buildFreetype(Tools tools, string src, string zlibSrc, string pngSrc, string outDir)
{
    stage("FreeType: module list");
    string inc = buildPath(outDir, "include");
    string list = readText(buildPath(src, "include/freetype/config/ftmodule.h"));
    string[] kept;
    foreach (string want; freetypeModules)
    {
        string found;
        foreach (string line; list.lineSplitter)
        {
            if (line.canFind("FT_USE_MODULE") && line.canFind(" " ~ want ~ " "))
            {
                found = line;
            }
        }
        if (found.length == 0)
        {
            throw new Exception("FreeType's module list has no " ~ want ~ ", update freetypeModules");
        }
        kept ~= found;
    }
    // Found before the source tree's own list, so ftinit.c registers only these modules
    string modules = buildPath(inc, "freetype/config/ftmodule.h");
    mkdirRecurse(dirName(modules));
    write(modules, "/* Modules dentrite needs, written by tools/deps.d */\n" ~ kept.join("\n") ~ "\n");
    step(format("%s modules: %-(%s, %)", kept.length, freetypeModules));
    copy(buildPath(pngSrc, "scripts/pnglibconf.h.prebuilt"), buildPath(inc, "pnglibconf.h"));
    string[] files;
    foreach (string f; freetypeSources)
    {
        files ~= buildPath(src, tools.msvc && f == "src/base/ftsystem.c" ? freetypeWindowsSystem : f);
    }
    foreach (string f; zlibSources)
    {
        files ~= buildPath(zlibSrc, f);
    }
    foreach (string f; libpngSources)
    {
        files ~= buildPath(pngSrc, f);
    }
    build(tools, "FreeType", "freetype", files, [inc, buildPath(src, "include"), zlibSrc, pngSrc],
        freetypeDefines.dup, false, outDir);
}

/// Compiles HarfBuzz from `src`, with FreeType functions from the headers in `ftSrc`, into a static library in
/// `outDir`.
void buildHarfbuzz(Tools tools, string src, string ftSrc, string outDir)
{
    build(tools, "HarfBuzz", "harfbuzz", [buildPath(src, "src/harfbuzz.cc")], [buildPath(ftSrc, "include")],
        harfbuzzDefines(tools.msvc), true, outDir);
}

/// Compiles `files` as C or C++ with `includes` and `defines`, then archives them as library `name` in `outDir`.
/// `label` names the stages.
void build(Tools tools, string label, string name, string[] files, string[] includes, string[] defines, bool cpp,
    string outDir)
{
    stage(format("%s: compile %s file%s", label, files.length, files.length == 1 ? " (a big one, takes a while)"
        : "s"));
    string objDir = buildPath(outDir, "obj", name);
    mkdirRecurse(objDir);
    string[] objs;
    foreach (size_t n, string f; files)
    {
        string base = pathSplitter(f).back;
        string obj = buildPath(objDir, base[0 .. base.indexOf('.')] ~ (tools.msvc ? ".obj" : ".o"));
        string[] cmd = (cpp ? tools.cxx : tools.cc) ~ compileFlags(tools.msvc, tools.sharedCrt, cpp);
        cmd ~= tools.msvc ? ["/Fo" ~ obj] : ["-o", obj];
        foreach (string d; defines)
        {
            cmd ~= (tools.msvc ? "/D" : "-D") ~ d;
        }
        foreach (string i; includes)
        {
            cmd ~= (tools.msvc ? "/I" : "-I") ~ i;
        }
        step(format("[%s/%s] %s", n + 1, files.length, base));
        // cl names each file it compiles, which the step line already did
        run(tools, cmd ~ f, false, tools.msvc);
        objs ~= obj;
    }
    string lib = buildPath(outDir, tools.msvc ? name ~ ".lib" : "lib" ~ name ~ ".a");
    stage(label ~ ": archive " ~ lib);
    if (exists(lib))
    {
        remove(lib);
    }
    run(tools, tools.msvc ? [tools.ar, "/nologo", "/OUT:" ~ lib] ~ objs : [tools.ar, "rcs", lib] ~ objs);
}

/// Builds SDL3 from `src` with CMake as a static library, on Windows also as SDL3.dll with its import library,
/// and copies them with sdl3.pc into `outDir`. False when missing headers left features out.
bool buildSdl(Tools tools, string src, string outDir)
{
    stage("SDL: configure");
    string cmake = toolPath(tools, "cmake");
    if (cmake.length == 0)
    {
        throw new Exception(tools.msvc ? "no cmake, install Visual Studio's C++ CMake tools" : "no cmake on PATH");
    }
    step("cmake: " ~ cmake);
    string ninja = toolPath(tools, "ninja");
    step("ninja: " ~ (ninja.length > 0 ? ninja : "none, using CMake's default generator"));
    string dir = buildPath(outDir, "obj", "sdl3");
    string prefix = buildPath(dir, "install");
    string[] cmd = [cmake, "-S", src, "-B", dir];
    if (ninja.length > 0)
    {
        cmd ~= ["-G", "Ninja", "-DCMAKE_MAKE_PROGRAM=" ~ ninja];
    }
    cmd ~= "-DCMAKE_INSTALL_PREFIX=" ~ prefix;
    cmd ~= sdlOptions(tools.msvc, tools.sharedCrt);
    if (tools.msvc)
    {
        cmd ~= ["-DCMAKE_C_COMPILER=" ~ tools.cc, "-DCMAKE_CXX_COMPILER=" ~ tools.cxx];
    }
    run(tools, cmd);
    stage("SDL: compile");
    run(tools, [cmake, "--build", dir, "--config", "Release"]);
    run(tools, [cmake, "--install", dir, "--config", "Release"], true);
    string[] files = tools.msvc ? ["lib/SDL3-static.lib", "lib/SDL3.lib", "bin/SDL3.dll"] : ["lib/libSDL3.a"];
    files ~= "lib/pkgconfig/sdl3.pc";
    stage("SDL: copy into " ~ outDir);
    foreach (string f; files)
    {
        step(f);
        copy(buildPath(prefix, f), buildPath(outDir, pathSplitter(f).back));
    }
    version (linux)
    {
        return checkSdlFeatures(readText(buildPath(dir, "include-config-release", "build_config",
            "SDL_build_config.h")));
    }
    else
    {
        return true;
    }
}

version (linux)
{
    /// SDL feature CMake leaves out without its headers, where it doesn't stop with an error.
    struct SdlFeature
    {
        string name; /// What the feature gives.
        string[] defines; /// SDL_build_config.h defines, any one shows it built.
        string[] apt; /// Debian and Ubuntu packages with its headers.
        string[] dnf; /// Fedora and EL packages with its headers.
    }

    /// Features checked after the SDL build.
    immutable SdlFeature[] sdlFeatures = [
        // With libX11 found, SDL fails on a missing extension, so they come with it
        SdlFeature("X11", ["SDL_VIDEO_DRIVER_X11"],
            ["libx11-dev", "libxext-dev", "libxcursor-dev", "libxi-dev", "libxfixes-dev", "libxrandr-dev", "libxss-dev",
                "libxtst-dev"],
            ["libX11-devel", "libXext-devel", "libXcursor-devel", "libXi-devel", "libXfixes-devel", "libXrandr-devel",
                "libXScrnSaver-devel", "libXtst-devel"]),
        SdlFeature("Wayland", ["SDL_VIDEO_DRIVER_WAYLAND"], ["libwayland-dev", "libxkbcommon-dev", "libegl-dev"],
            ["wayland-devel", "libxkbcommon-devel", "mesa-libEGL-devel"]),
        SdlFeature("Wayland window decorations (libdecor)", ["HAVE_LIBDECOR_H"], ["libdecor-0-dev"],
            ["libdecor-devel"]),
        SdlFeature("D-Bus (portal file dialogs, Fcitx, screensaver inhibit)", ["HAVE_DBUS_DBUS_H"],
            ["libdbus-1-dev"], ["dbus-devel"]),
        SdlFeature("IBus input method", ["HAVE_IBUS_IBUS_H"], ["libibus-1.0-dev"], ["ibus-devel"]),
        SdlFeature("audio", ["SDL_AUDIO_DRIVER_PIPEWIRE", "SDL_AUDIO_DRIVER_PULSEAUDIO", "SDL_AUDIO_DRIVER_ALSA"],
            ["libpipewire-0.3-dev", "libpulse-dev", "libasound2-dev"],
            ["pipewire-devel", "pulseaudio-libs-devel", "alsa-lib-devel"]),
    ];

    /// Warns about features CMake left out of SDL, read from `config`, the generated SDL_build_config.h, and
    /// prints the command installing their headers. True when nothing was left out.
    bool checkSdlFeatures(string config)
    {
        stage("SDL: features");
        string[] defined;
        foreach (string line; config.lineSplitter)
        {
            string[] words = line.split;
            if (words.length >= 2 && words[0] == "#define")
            {
                defined ~= words[1];
            }
        }
        string[] apt;
        string[] dnf;
        foreach (ref immutable SdlFeature f; sdlFeatures)
        {
            if (f.defines.any!(d => defined.canFind(d)))
            {
                continue;
            }
            writefln("warning: SDL built without %s, its headers are missing", f.name);
            apt ~= f.apt;
            dnf ~= f.dnf;
        }
        if (apt.length == 0)
        {
            step("X11, Wayland, D-Bus, input methods and audio all built");
            return true;
        }
        string[] ids = distroIds();
        string sudo = getuid() == 0 ? "" : "sudo ";
        if (ids.canFind("debian") || ids.canFind("ubuntu"))
        {
            writefln("Install them with: %sapt install %-(%s %)", sudo, apt);
        }
        else if (ids.canFind("fedora") || ids.canFind("rhel"))
        {
            if (ids.canFind("rhel") && ids[0] != "fedora")
            {
                writefln("Some come from CRB: %sdnf config-manager --set-enabled crb", sudo);
            }
            writefln("Install them with: %sdnf install %-(%s %)", sudo, dnf);
        }
        else
        {
            writefln("Debian names them: %-(%s %)", apt);
        }
        writeln("Then run this again.");
        return false;
    }

    /// ID then ID_LIKE entries of /etc/os-release, or none without it.
    string[] distroIds()
    {
        if (exists("/etc/os-release") == false)
        {
            return null;
        }
        string id;
        string like;
        foreach (string line; readText("/etc/os-release").lineSplitter)
        {
            if (line.startsWith("ID="))
            {
                id = line[3 .. $].strip(`"'`);
            }
            else if (line.startsWith("ID_LIKE="))
            {
                like = line[8 .. $].strip(`"'`);
            }
        }
        return (id ~ " " ~ like).split;
    }
}

/// Warns about libraries `pc`, the text of sdl3.pc, links that `dubFile` doesn't name, so a new SDL dependency
/// shows up here and not as a link error.
void checkDubLibs(string pc, string dubFile)
{
    stage("SDL: libraries against " ~ dubFile);
    version (Windows)
    {
        immutable string[] implicit;
    }
    else
    {
        immutable string[] implicit = ["c", "m", "dl", "pthread", "rt"]; // druntime links these
    }
    string dub = readText(dubFile);
    string[] seen;
    string[] missing;
    foreach (string line; pc.lineSplitter)
    {
        if (line.startsWith("Libs:", "Libs.private:") == 0)
        {
            continue;
        }
        foreach (string token; line.split)
        {
            string lib = token.startsWith("-l") ? token[2 .. $]
                : token.toLower.endsWith(".lib") ? token[0 .. $ - 4] : null;
            if (lib.length == 0 || lib.startsWith("SDL3") || implicit.canFind(lib) || seen.canFind(lib))
            {
                continue;
            }
            seen ~= lib;
            if (dub.canFind(`"` ~ lib ~ `"`) == false)
            {
                missing ~= lib;
            }
        }
    }
    if (missing.length > 0)
    {
        writefln("warning: the static configuration in %s lacks %-(%s %)", dubFile, missing);
    }
    else
    {
        step(seen.length == 0 ? "sdl3.pc lists nothing beyond what druntime links"
            : "names all the libraries sdl3.pc lists");
    }
}

/// Full path of program `name` on the PATH `tools` run with, or null.
string toolPath(Tools tools, string name)
{
    version (Windows)
    {
        name ~= ".exe";
    }
    return which(name, tools.path);
}

/// Compiler setup: cl from PATH or from Visual Studio's vcvars64.bat on Windows, gcc tools elsewhere.
/// `scratch` holds the batch file that reads the Visual Studio environment.
Tools findTools(bool sharedCrt, string scratch)
{
    stage("Compiler");
    Tools t;
    t.sharedCrt = sharedCrt;
    version (Windows)
    {
        t.msvc = true;
        t.cc = which("cl.exe", environment.get("PATH", ""));
        t.ar = which("lib.exe", environment.get("PATH", ""));
        if (t.cc.length > 0 && t.ar.length > 0)
        {
            t.path = environment.get("PATH", "");
            t.cxx = t.cc;
            step("on PATH: " ~ t.cc);
            return t;
        }
        string vswhere = buildPath(environment.get("ProgramFiles(x86)", `C:\Program Files (x86)`),
            `Microsoft Visual Studio\Installer\vswhere.exe`);
        if (exists(vswhere) == false)
        {
            throw new Exception("no cl on PATH and no vswhere, run from a Visual Studio x64 command prompt");
        }
        string vs = run(Tools.init, [vswhere, "-latest", "-products", "*", "-requires",
            "Microsoft.VisualStudio.Component.VC.Tools.x86.x64", "-property", "installationPath"], true).strip;
        string vcvars = buildPath(vs, `VC\Auxiliary\Build\vcvars64.bat`);
        if (vs.length == 0 || exists(vcvars) == false)
        {
            throw new Exception("Visual Studio has no x64 C++ tools, install the C++ desktop workload");
        }
        step("Visual Studio: " ~ vs);
        step("load " ~ vcvars);
        mkdirRecurse(scratch);
        string bat = buildPath(scratch, "vcvars.bat");
        write(bat, "@call \"" ~ vcvars ~ "\" >nul\r\n@set\r\n");
        string path;
        foreach (string line; run(Tools.init, ["cmd", "/d", "/c", bat], true).lineSplitter)
        {
            ptrdiff_t eq = line.indexOf('=');
            if (eq > 0)
            {
                t.env[line[0 .. eq]] = line[eq + 1 .. $];
                if (line[0 .. eq].toUpper == "PATH")
                {
                    path = line[eq + 1 .. $];
                }
            }
        }
        t.path = path;
        // Windows finds a bare program name on this process's PATH, not the one given to the child
        t.cc = which("cl.exe", path);
        t.ar = which("lib.exe", path);
        if (t.cc.length == 0 || t.ar.length == 0)
        {
            throw new Exception("vcvars64.bat put no cl.exe or lib.exe on PATH");
        }
        t.cxx = t.cc;
        step("cl: " ~ t.cc);
    }
    else
    {
        t.cc = "cc";
        t.cxx = "c++";
        t.ar = "ar";
        t.path = environment.get("PATH", "");
        step("cc, c++ and ar");
    }
    return t;
}

/// Full path of `exe` in the directories of `path`, a PATH value, or null.
string which(string exe, string path)
{
    version (Windows)
    {
        enum char sep = ';';
    }
    else
    {
        enum char sep = ':';
    }
    foreach (string dir; path.split(sep))
    {
        if (dir.length > 0 && exists(buildPath(dir, exe)))
        {
            return buildPath(dir, exe);
        }
    }
    return null;
}

/// Runs `cmd` in `tools`' environment and throws on failure. With `capture` the output is returned, otherwise
/// it goes to the console, without its first line when `skipFirst`.
string run(Tools tools, string[] cmd, bool capture = false, bool skipFirst = false)
{
    Config cfg = tools.env is null ? Config.none : Config.newEnv;
    if (capture || skipFirst)
    {
        Tuple!(int, "status", string, "output") r = execute(cmd, tools.env, cfg);
        if (r.status != 0)
        {
            throw new Exception(format("%s failed:\n%s", cmd[0], r.output));
        }
        if (capture)
        {
            return r.output;
        }
        ptrdiff_t nl = r.output.indexOf('\n');
        string rest = nl < 0 ? null : r.output[nl + 1 .. $].strip;
        if (rest.length > 0)
        {
            writeln(rest);
        }
        return null;
    }
    if (wait(spawnProcess(cmd, tools.env, cfg)) != 0)
    {
        throw new Exception(cmd[0] ~ " failed");
    }
    return null;
}

/// Parse options, build what the cache lacks, then copy the libraries into the output directory.
int main(string[] args)
{
    string freetype;
    string harfbuzz;
    string sdl3;
    string outDir;
    bool md;
    bool force;
    // getopt would take the next argument as the value of a bare flag
    foreach (ref string a; args[1 .. $])
    {
        switch (a)
        {
        case "--freetype":
            a ~= "=" ~ freetypeDefault;
            break;
        case "--harfbuzz":
            a ~= "=" ~ harfbuzzDefault;
            break;
        case "--sdl3":
            a ~= "=" ~ sdl3Default;
            break;
        default:
            break;
        }
    }
    GetoptResult opts;
    try
    {
        opts = getopt(args,
            "freetype", "Build FreeType: a version to download (" ~ freetypeDefault ~ " when bare) or a source "
                ~ "directory.", &freetype,
            "harfbuzz", "Build HarfBuzz: a version to download (" ~ harfbuzzDefault ~ " when bare) or a source "
                ~ "directory. Takes FreeType's headers from the FreeType sources.", &harfbuzz,
            "sdl3", "Build SDL3 with CMake: a version to download (" ~ sdl3Default ~ " when bare) or a source "
                ~ "directory.", &sdl3,
            "out", "Output directory. By default, deps/ of the dentrite used by the project in the current "
                ~ "directory, or of the one with this tool outside of a project.", &outDir,
            "md", "Link the C runtime as a DLL (/MD), for LDC's -link-defaultlib-shared.", &md,
            "force", "Build again what was built before.", &force);
    }
    catch (Exception e)
    {
        stderr.writeln(e.msg);
        return 1;
    }
    if (opts.helpWanted || args.length > 1)
    {
        defaultGetoptPrinter("Builds static FreeType, HarfBuzz and SDL3 for dentrite, all three when none is named.\n"
            ~ "Usage: dub run dentrite:deps -- [--freetype[=VERSION|DIR]] [--harfbuzz[=VERSION|DIR]] "
            ~ "[--sdl3[=VERSION|DIR]] [--out=DIR] [--md] [--force]", opts.options);
        return opts.helpWanted ? 0 : 1;
    }
    if (freetype.length == 0 && harfbuzz.length == 0 && sdl3.length == 0)
    {
        freetype = freetypeDefault;
        harfbuzz = harfbuzzDefault;
        sdl3 = sdl3Default;
    }
    try
    {
        string root = buildNormalizedPath(dirName(dirName(absolutePath(__FILE_FULL_PATH__))));
        string home = outDir.length > 0 ? root : dentriteDir(root);
        outDir = outDir.length > 0 ? absolutePath(outDir) : buildPath(home, "deps");
        string cache = cacheDir();
        string srcDir = buildPath(cache, "src");
        mkdirRecurse(srcDir);
        mkdirRecurse(outDir);
        string ftVersion = freetype.length > 0 ? freetype : freetypeDefault;
        version (Windows)
        {
            enum bool msvc = true;
        }
        else
        {
            enum bool msvc = false;
        }
        Entry ft;
        Entry hb;
        Entry sdl;
        if (freetype.length > 0)
        {
            ft = openEntry(cache, "freetype", [ftVersion], freetypeRecipe(msvc, md), md, force);
        }
        if (harfbuzz.length > 0)
        {
            hb = openEntry(cache, "harfbuzz", [harfbuzz, ftVersion], harfbuzzRecipe(msvc, md), md, force);
        }
        if (sdl3.length > 0)
        {
            sdl = openEntry(cache, "sdl3", [sdl3], sdlOptions(msvc, md), md, force);
        }
        bool needFt = freetype.length > 0 && ft.ready == false;
        bool needHb = harfbuzz.length > 0 && hb.ready == false;
        bool needSdl = sdl3.length > 0 && sdl.ready == false;
        // A machine with everything in the cache needs no compiler
        Tools tools;
        if (needFt || needHb || needSdl)
        {
            tools = findTools(md, cache);
        }
        if (needFt || needHb)
        {
            string ftSource = sources("FreeType", ftVersion, srcDir,
                "https://github.com/freetype/freetype/archive/refs/tags/VER-%s.zip", "-", "src/base/ftinit.c",
                ["include/", "src/", freetypeWindowsSystem]);
            if (needFt)
            {
                string zlibSource = sources("zlib", zlibVersion, srcDir,
                    "https://github.com/madler/zlib/archive/refs/tags/v%s.zip", ".", "inflate.c", null);
                string pngSource = sources("libpng", libpngVersion, srcDir,
                    "https://github.com/pnggroup/libpng/archive/refs/tags/v%s.zip", ".",
                    "scripts/pnglibconf.h.prebuilt", null);
                buildFreetype(tools, ftSource, zlibSource, pngSource, ft.dir);
                closeEntry(ft);
            }
            if (needHb)
            {
                string hbSource = sources("HarfBuzz", harfbuzz, srcDir,
                    "https://github.com/harfbuzz/harfbuzz/archive/refs/tags/%s.zip", ".", "src/harfbuzz.cc",
                    ["include/", "src/"]);
                buildHarfbuzz(tools, hbSource, ftSource, hb.dir);
                closeEntry(hb);
            }
        }
        if (needSdl)
        {
            string sdlSource = sources("SDL", sdl3, srcDir,
                "https://github.com/libsdl-org/SDL/releases/download/release-%1$s/SDL3-%1$s.zip", ".",
                "include/SDL3/SDL.h", null);
            bool complete = buildSdl(tools, sdlSource, sdl.dir);
            closeEntry(sdl, complete);
        }
        stage("Copy into " ~ outDir);
        if (freetype.length > 0)
        {
            install(ft, freetypeFiles, outDir);
        }
        if (harfbuzz.length > 0)
        {
            install(hb, harfbuzzFiles, outDir);
        }
        if (sdl3.length > 0)
        {
            install(sdl, sdlFiles, outDir);
            // dub turns the dub.sdl of packages it downloads into dub.json
            string sdlRecipe = buildPath(home, "dub.sdl");
            string recipe = exists(sdlRecipe) ? sdlRecipe : buildPath(home, "dub.json");
            checkDubLibs(readText(buildPath(sdl.dir, "sdl3.pc")), recipe);
        }
    }
    catch (Exception e)
    {
        stderr.writeln("deps: ", e.msg);
        return 1;
    }
    stage("Done, libraries in " ~ outDir);
    return 0;
}
