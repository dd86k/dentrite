/// System fonts: finding one by family name, listing the installed families, and the fallbacks for characters
/// the app fonts lack.
///
/// Fontconfig answers each where it loads at run time. Elsewhere the font folders are read once per thread with
/// FreeType, and generic names such as `sans-serif` map to a fixed list of families per system.
module dentrite.fontfind;

import core.stdc.config : c_long;
import dentrite.c.fontconfig;
import dentrite.c.freetype;
import dentrite.text : FontFile;
import std.string : fromStringz, toStringz;
import std.algorithm.comparison : clamp;
import std.uni : sicmp;

/// Font weights, as OpenType numbers them.
enum FontWeight : ushort
{
    thin = 100,       /// thinnest
    extraLight = 200, /// extra light
    light = 300,      /// light
    regular = 400,    /// body text
    medium = 500,     /// medium
    semiBold = 600,   /// semibold
    bold = 700,       /// bold
    extraBold = 800,  /// extra bold
    black = 900,      /// heaviest
}

/// Installed font of `family` closest to `weight` and `italic`, or `FontFile.init` when none has that family.
/// Generic names `sans-serif`, `serif`, `monospace` and `emoji` give the system's choice. Family names compare
/// without case. Such as `h.setFont(FontKind.ui, findFont("DejaVu Sans"))`.
FontFile findFont(string family, FontWeight weight = FontWeight.regular, bool italic = false)
{
    if (loadFontconfig())
    {
        return fcMatch(family, weight, italic);
    }
    const(string)[] names = genericFamilies(family);
    foreach (string name; names.length > 0 ? names : [family])
    {
        FontFile f = closest(installedFonts(), name, weight, italic);
        if (f.path.length > 0)
        {
            return f;
        }
    }
    return FontFile.init;
}

/// System fonts for characters the app fonts lack, in the order to try them. From fontconfig where it loads, else
/// well-known files that exist here: wide coverage first, then CJK, then symbols and emoji.
FontFile[] systemFallbackFonts()
{
    import std.file : exists;
    import std.process : environment;

    if (loadFontconfig())
    {
        FontFile[] list = fcFallbacks();
        if (list.length > 0)
        {
            return list;
        }
    }
    string[] candidates;
    version (Windows)
    {
        string dir = environment.get("WINDIR", `C:\Windows`) ~ `\Fonts\`;
        foreach (string f; ["segoeui.ttf", "arial.ttf", "msyh.ttc", "YuGothR.ttc", "malgun.ttf", "Nirmala.ttf",
            "seguisym.ttf", "seguiemj.ttf"])
        {
            candidates ~= dir ~ f;
        }
    }
    else version (OSX)
    {
        candidates = ["/System/Library/Fonts/Helvetica.ttc", "/System/Library/Fonts/Supplemental/Arial Unicode.ttf",
            "/System/Library/Fonts/Hiragino Sans GB.ttc", "/System/Library/Fonts/AppleSDGothicNeo.ttc",
            "/System/Library/Fonts/Apple Symbols.ttf"];
    }
    else
    {
        foreach (string f; ["noto/NotoSans-Regular.ttf", "dejavu/DejaVuSans.ttf", "TTF/DejaVuSans.ttf",
            "dejavu-sans-fonts/DejaVuSans.ttf", "noto-cjk/NotoSansCJK-Regular.ttc",
            "google-noto-cjk/NotoSansCJK-Regular.ttc", "noto/NotoSansCJK-Regular.ttc",
            "droid/DroidSansFallbackFull.ttf", "wqy/wqy-microhei.ttc", "noto/NotoSansSymbols-Regular.ttf",
            "noto/NotoSansSymbols2-Regular.ttf", "noto/NotoColorEmoji.ttf"])
        {
            foreach (string dir; ["/usr/share/fonts/truetype/", "/usr/share/fonts/opentype/", "/usr/share/fonts/"])
            {
                candidates ~= dir ~ f;
            }
        }
    }
    FontFile[] found;
    foreach (string p; candidates)
    {
        if (exists(p))
        {
            found ~= FontFile(p);
        }
    }
    return found;
}

/// Face of a font family.
struct FontFace
{
    FontFile file; /// file and face in it
    string style;  /// style name the font gives, such as `Bold Italic`
    ushort weight; /// OpenType weight, 100 to 900
    bool italic;   /// italic or oblique
}

/// Font family and its faces.
struct FontFamily
{
    string name;      /// family name
    FontFace[] faces; /// upright faces first, each lightest first

    /// Face closest to `weight` and `italic`, or `FontFace.init` without faces.
    FontFace closest(FontWeight weight = FontWeight.regular, bool italic = false) const
    {
        const(FontFace)* best;
        foreach (ref const FontFace f; faces)
        {
            if (best is null || closer(f, *best, weight, italic))
            {
                best = &f;
            }
        }
        return best is null ? FontFace.init : *best;
    }
}

/// Installed font families, sorted by name without case. Fontconfig lists its outline fonts where it loads, else
/// the font folders are read once per thread.
FontFamily[] fontFamilies()
{
    return families(loadFontconfig() ? fcFaces() : installedFonts());
}

/// Families of the OpenType and TrueType files under `dirs`, sorted as `fontFamilies` sorts them, such as the
/// fonts an app ships with.
FontFamily[] fontFamiliesIn(const(string)[] dirs)
{
    return families(scanFonts(dirs));
}

/// `fonts` grouped by family name without case and sorted by it, upright faces first and lightest first. A family
/// takes the name of its first face. A face with the style name of one found before it is skipped, as a copy.
private FontFamily[] families(const(FontInfo)[] fonts)
{
    import std.algorithm.mutation : SwapStrategy;
    import std.algorithm.sorting : sort;
    import std.uni : icmp;

    FontInfo[] all = fonts.dup;
    all.sort!((a, b) {
        int c = icmp(a.family, b.family);
        if (c != 0)
        {
            return c < 0;
        }
        return a.italic != b.italic ? b.italic : a.weight < b.weight;
    }, SwapStrategy.stable);
    FontFamily[] list;
    bool[string] styles;
    foreach (ref const FontInfo f; all)
    {
        if (list.length == 0 || sicmp(list[$ - 1].name, f.family) != 0)
        {
            list ~= FontFamily(f.family);
            styles = null;
        }
        string key = f.style.length > 0 ? f.style : f.path;
        if (key in styles)
        {
            continue;
        }
        styles[key] = true;
        list[$ - 1].faces ~= FontFace(FontFile(f.path, null, f.face), f.style, f.weight, f.italic);
    }
    return list;
}

/// Installed font face, as read from its file.
private struct FontInfo
{
    string path;   /// font file
    int face;      /// face in the file
    string family; /// family name, the typographic one where the font has it
    ushort weight; /// OpenType weight, 100 to 900
    bool italic;   /// italic or oblique
    string style;  /// style name, such as `Bold Italic`
}

/// Families to try for generic name `family` without fontconfig, or null when it is not generic.
private const(string)[] genericFamilies(string family)
{
    import std.uni : toLower;

    switch (family.toLower)
    {
    case "sans-serif", "sans", "system-ui":
        version (Windows)
            return ["Segoe UI", "Arial"];
        else version (OSX)
            return ["Helvetica Neue", "Helvetica", "Arial"];
        else
            return ["Noto Sans", "DejaVu Sans", "Liberation Sans", "Cantarell"];
    case "serif":
        version (Windows)
            return ["Times New Roman", "Georgia"];
        else version (OSX)
            return ["Times", "Times New Roman"];
        else
            return ["Noto Serif", "DejaVu Serif", "Liberation Serif"];
    case "monospace", "mono":
        version (Windows)
            return ["Consolas", "Cascadia Mono", "Courier New"];
        else version (OSX)
            return ["Menlo", "Monaco", "Courier New"];
        else
            return ["Noto Sans Mono", "DejaVu Sans Mono", "Liberation Mono"];
    case "emoji":
        version (Windows)
            return ["Segoe UI Emoji"];
        else version (OSX)
            return ["Apple Color Emoji"];
        else
            return ["Noto Color Emoji", "Twemoji"];
    default:
        return null;
    }
}

/// Fontconfig's font for `family`, `weight` and `italic`, or `FontFile.init` when a family that is not generic
/// is missing.
private FontFile fcMatch(string family, FontWeight weight, bool italic)
{
    FcPattern* p = FcPatternCreate();
    scope (exit)
    {
        FcPatternDestroy(p);
    }
    FcPatternAddString(p, FC_FAMILY, family.toStringz);
    FcPatternAddInteger(p, FC_WEIGHT, FcWeightFromOpenType(weight));
    FcPatternAddInteger(p, FC_SLANT, italic ? FC_SLANT_ITALIC : FC_SLANT_ROMAN);
    FcConfigSubstitute(null, p, FcMatchPattern);
    FcDefaultSubstitute(p);
    FcResult r;
    FcPattern* m = FcFontMatch(null, p, &r);
    if (m is null)
    {
        return FontFile.init;
    }
    scope (exit)
    {
        FcPatternDestroy(m);
    }
    if (genericFamilies(family) is null && fcHasFamily(m, family) == false)
    {
        return FontFile.init;
    }
    return fcFile(m);
}

/// Whether font pattern `m` names `family` among its families.
private bool fcHasFamily(const(FcPattern)* m, string family)
{
    char* s;
    for (int n = 0; FcPatternGetString(m, FC_FAMILY, n, &s) == FcResultMatch; n++)
    {
        if (sicmp(s.fromStringz, family) == 0)
        {
            return true;
        }
    }
    return false;
}

/// File and face of font pattern `m`, `FontFile.init` without a file.
private FontFile fcFile(const(FcPattern)* m)
{
    char* path;
    int face;
    if (FcPatternGetString(m, FC_FILE, 0, &path) != FcResultMatch)
    {
        return FontFile.init;
    }
    FcPatternGetInteger(m, FC_INDEX, 0, &face);
    return FontFile(path.fromStringz.idup, null, face);
}

/// Fontconfig's fonts covering what `sans-serif` lacks, upright OpenType and TrueType faces of regular to medium
/// weight, then its color emoji font if the list has none.
private FontFile[] fcFallbacks()
{
    import std.algorithm.searching : canFind;

    FcPattern* p = FcPatternCreate();
    scope (exit)
    {
        FcPatternDestroy(p);
    }
    FcPatternAddString(p, FC_FAMILY, "sans-serif");
    FcConfigSubstitute(null, p, FcMatchPattern);
    FcDefaultSubstitute(p);
    FcResult r;
    FcFontSet* set = FcFontSort(null, p, 1, null, &r);
    FontFile[] list;
    bool color;
    if (set !is null)
    {
        foreach (FcPattern* f; set.fonts[0 .. set.nfont])
        {
            char* format;
            FcBool c;
            if (FcPatternGetString(f, FC_FONTFORMAT, 0, &format) != FcResultMatch)
            {
                continue;
            }
            string fmt = cast(string) format.fromStringz;
            int w = FcWeightFromOpenType(FontWeight.regular);
            int slant;
            FcPatternGetInteger(f, FC_WEIGHT, 0, &w);
            FcPatternGetInteger(f, FC_SLANT, 0, &slant);
            bool plain = slant == FC_SLANT_ROMAN && w >= FcWeightFromOpenType(350)
                && w <= FcWeightFromOpenType(FontWeight.medium);
            if ((fmt != "TrueType" && fmt != "CFF") || plain == false)
            {
                continue;
            }
            FontFile file = fcFile(f);
            if (file.path.length > 0)
            {
                list ~= file;
                color |= FcPatternGetBool(f, FC_COLOR, 0, &c) == FcResultMatch && c != 0;
            }
        }
        FcFontSetDestroy(set);
    }
    if (color == false)
    {
        FontFile e = fcMatch("emoji", FontWeight.regular, false);
        if (e.path.length > 0 && list.canFind(e) == false)
        {
            list ~= e;
        }
    }
    return list;
}

/// Faces fontconfig lists: outline OpenType and TrueType ones, variable fonts as their named instances.
private FontInfo[] fcFaces()
{
    FcPattern* p = FcPatternCreate();
    FcObjectSet* os = FcObjectSetCreate();
    scope (exit)
    {
        FcObjectSetDestroy(os);
        FcPatternDestroy(p);
    }
    FcPatternAddBool(p, FC_SCALABLE, 1);
    foreach (const(char)* o; [FC_FAMILY, FC_STYLE, FC_FILE, FC_INDEX, FC_WEIGHT, FC_SLANT, FC_VARIABLE,
        FC_FONTFORMAT])
    {
        FcObjectSetAdd(os, o);
    }
    FcFontSet* set = FcFontList(null, p, os);
    if (set is null)
    {
        return null;
    }
    scope (exit)
    {
        FcFontSetDestroy(set);
    }
    FontInfo[] found;
    foreach (FcPattern* f; set.fonts[0 .. set.nfont])
    {
        char* family;
        char* style;
        char* format;
        FcBool variable;
        int weight = FcWeightFromOpenType(FontWeight.regular);
        int slant;
        if (FcPatternGetString(f, FC_FAMILY, 0, &family) != FcResultMatch
            || FcPatternGetString(f, FC_FONTFORMAT, 0, &format) != FcResultMatch)
        {
            continue;
        }
        string fmt = cast(string) format.fromStringz;
        bool whole = FcPatternGetBool(f, FC_VARIABLE, 0, &variable) == FcResultMatch && variable != 0;
        FontFile file = fcFile(f);
        if ((fmt != "TrueType" && fmt != "CFF") || whole || file.path.length == 0)
        {
            continue;
        }
        FcPatternGetString(f, FC_STYLE, 0, &style);
        FcPatternGetInteger(f, FC_WEIGHT, 0, &weight);
        FcPatternGetInteger(f, FC_SLANT, 0, &slant);
        ushort w = cast(ushort) clamp(FcWeightToOpenType(weight), 1, 1000);
        found ~= FontInfo(file.path, file.face, family.fromStringz.idup, w, slant != FC_SLANT_ROMAN,
            style is null ? null : style.fromStringz.idup);
    }
    return found;
}

/// Installed font faces, read from the font folders on the first call of each thread.
private const(FontInfo)[] installedFonts()
{
    static FontInfo[] fonts;
    static bool scanned;
    if (scanned == false)
    {
        fonts = scanFonts(fontDirs());
        scanned = true;
    }
    return fonts;
}

/// Font folders of this system, existing or not, the user's first.
private string[] fontDirs()
{
    import std.path : buildPath, expandTilde;
    import std.process : environment;

    version (Windows)
    {
        string[] dirs;
        string local = environment.get("LOCALAPPDATA");
        if (local.length > 0)
        {
            dirs ~= buildPath(local, "Microsoft", "Windows", "Fonts");
        }
        return dirs ~ buildPath(environment.get("WINDIR", `C:\Windows`), "Fonts");
    }
    else version (OSX)
    {
        return [expandTilde("~/Library/Fonts"), "/Library/Fonts", "/System/Library/Fonts"];
    }
    else
    {
        string data = environment.get("XDG_DATA_HOME", expandTilde("~/.local/share"));
        return [buildPath(data, "fonts"), expandTilde("~/.fonts"), "/usr/local/share/fonts", "/usr/share/fonts"];
    }
}

/// Every face of the OpenType and TrueType files under `dirs`. Folders that are missing or cannot be read are
/// skipped.
private FontInfo[] scanFonts(const(string)[] dirs)
{
    import std.file : DirEntry, FileException, SpanMode, dirEntries, exists, isDir;
    import std.path : extension;
    import std.uni : toLower;

    FT_Library lib;
    if (FT_Init_FreeType(&lib) != 0)
    {
        return null;
    }
    scope (exit)
    {
        FT_Done_FreeType(lib);
    }
    FontInfo[] found;
    foreach (string dir; dirs)
    {
        try
        {
            if (exists(dir) == false || isDir(dir) == false)
            {
                continue;
            }
            foreach (DirEntry e; dirEntries(dir, SpanMode.breadth))
            {
                string ext = e.name.extension.toLower;
                if (ext == ".ttf" || ext == ".otf" || ext == ".ttc" || ext == ".otc")
                {
                    readFaces(lib, e.name, found);
                }
            }
        }
        catch (FileException)
        {
        }
    }
    return found;
}

/// Appends every face of font file `path` that has a family name to `found`.
private void readFaces(FT_Library lib, string path, ref FontInfo[] found)
{
    const(char)* cpath = path.toStringz;
    c_long count = 1;
    for (c_long i = 0; i < count; i++)
    {
        FT_Face f;
        if (FT_New_Face(lib, cpath, i, &f) != 0)
        {
            return;
        }
        count = f.num_faces;
        if (f.family_name !is null)
        {
            TT_OS2_Head* os2 = cast(TT_OS2_Head*) FT_Get_Sfnt_Table(f, FT_SFNT_OS2);
            ushort w = (f.style_flags & FT_STYLE_FLAG_BOLD) != 0 ? 700 : 400;
            if (os2 !is null && os2.version_ != 0xFFFF && os2.usWeightClass > 0)
            {
                // Some old fonts number weights 1 to 9.
                w = os2.usWeightClass < 10 ? cast(ushort)(os2.usWeightClass * 100) : os2.usWeightClass;
            }
            found ~= FontInfo(path, cast(int) i, f.family_name.fromStringz.idup, w,
                (f.style_flags & FT_STYLE_FLAG_ITALIC) != 0,
                f.style_name is null ? null : f.style_name.fromStringz.idup);
        }
        FT_Done_Face(f);
    }
}

/// Font of `fonts` in `family` closest to `weight` and `italic`, or `FontFile.init` when none is in it.
private FontFile closest(const(FontInfo)[] fonts, string family, FontWeight weight, bool italic)
{
    const(FontInfo)* best;
    foreach (ref const FontInfo f; fonts)
    {
        if (sicmp(f.family, family) == 0 && (best is null || closer(f, *best, weight, italic)))
        {
            best = &f;
        }
    }
    return best is null ? FontFile.init : FontFile(best.path, null, best.face);
}

/// Whether `a` is closer than `b` to `weight` and `italic`: the slant first, then the weight, ties going heavier
/// above regular and lighter otherwise.
private bool closer(F)(ref const F a, ref const F b, int weight, bool italic)
{
    import std.math : abs;

    if (a.italic != b.italic)
    {
        return a.italic == italic;
    }
    int da = abs(a.weight - weight);
    int db = abs(b.weight - weight);
    if (da != db)
    {
        return da < db;
    }
    return weight > FontWeight.regular ? a.weight > b.weight : a.weight < b.weight;
}

// Reading `fonts/` gives each file's family, weight, slant and style name.
unittest
{
    import std.algorithm.searching : canFind;
    import std.path : buildPath;

    const string regular = buildPath("fonts", "Inter-Regular.otf");
    const string semiBold = buildPath("fonts", "Inter-SemiBold.otf");
    FontInfo[] fonts = scanFonts(["fonts", "fonts/missing"]);
    assert(fonts.length == 4);
    assert(fonts.canFind(FontInfo(regular, 0, "Inter", 400, false, "Regular")));
    assert(fonts.canFind(FontInfo(semiBold, 0, "Inter", 600, false, "SemiBold")), "typographic family");
    assert(fonts.canFind!(f => f.family == "JetBrains Mono" && f.weight == 400));
    assert(fonts.canFind!(f => f.family == "Noto Color Emoji"));
}

// The closest face takes the nearest weight, keeps upright for a missing italic, and ignores case.
unittest
{
    import std.path : buildPath;

    const string regular = buildPath("fonts", "Inter-Regular.otf");
    const string semiBold = buildPath("fonts", "Inter-SemiBold.otf");
    FontInfo[] fonts = scanFonts(["fonts"]);
    assert(closest(fonts, "Inter", FontWeight.regular, false).path == regular);
    assert(closest(fonts, "inter", FontWeight.bold, false).path == semiBold);
    assert(closest(fonts, "Inter", FontWeight.medium, false).path == semiBold, "ties go heavier");
    assert(closest(fonts, "Inter", FontWeight.light, true).path == regular);
    assert(closest(fonts, "Inter Display", FontWeight.regular, false) == FontFile.init);
}

// Generic names map to families, other names do not.
unittest
{
    assert(genericFamilies("Monospace").length > 0);
    assert(genericFamilies("sans-serif") == genericFamilies("sans"));
    assert(genericFamilies("Inter") is null);
}

// A family no system has finds nothing, a generic one finds a file wherever fonts are installed.
unittest
{
    import std.file : exists;

    assert(findFont("No Such Family 0451") == FontFile.init);
    FontFile sans = findFont("sans-serif");
    assert(sans.path.length == 0 || exists(sans.path));
    foreach (FontFile f; systemFallbackFonts())
    {
        assert(exists(f.path));
    }
}

// Families group faces by name without case, sorted by name, upright first and lightest first, and drop a copy
// of a style found before.
unittest
{
    import std.path : buildPath;

    FontInfo[] fonts = [FontInfo("b.otf", 0, "Beta", 700, false, "Bold"), FontInfo("a.otf", 0, "alpha", 400),
        FontInfo("bi.otf", 0, "beta", 400, true, "Italic"), FontInfo("b2.otf", 0, "Beta", 400, false, "Regular"),
        FontInfo("copy.otf", 0, "Beta", 700, false, "Bold")];
    FontFamily[] list = families(fonts);
    assert(list.length == 2 && list[0].name == "alpha" && list[1].name == "Beta");
    assert(list[0].faces == [FontFace(FontFile("a.otf"), null, 400, false)]);
    FontFace[] beta = list[1].faces;
    assert(beta.length == 3 && beta[0].style == "Regular" && beta[1].style == "Bold" && beta[2].style == "Italic");
    assert(beta[1].file.path == "b.otf", "the first copy stays");
    assert(list[1].closest(FontWeight.semiBold).style == "Bold");
    assert(list[1].closest(FontWeight.bold, true).style == "Italic");
    assert(FontFamily("None").closest() == FontFace.init);

    FontFamily[] shipped = fontFamiliesIn(["fonts"]);
    assert(shipped.length == 3 && shipped[0].name == "Inter" && shipped[1].name == "JetBrains Mono");
    assert(shipped[0].faces.length == 2 && shipped[0].faces[0].file.path == buildPath("fonts", "Inter-Regular.otf"));
}

// Installed families have faces whose files exist.
unittest
{
    import std.file : exists;

    foreach (ref const FontFamily f; fontFamilies())
    {
        assert(f.name.length > 0 && f.faces.length > 0);
        foreach (ref const FontFace face; f.faces)
        {
            assert(exists(face.file.path));
        }
    }
}
