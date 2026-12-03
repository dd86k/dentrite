/// Fontconfig subset for matching fonts, loaded at run time so the library stays optional. Checked against the
/// fontconfig.h of fontconfig 2.15.
module dentrite.c.fontconfig;

import std.traits : SetFunctionAttributes, functionAttributes;

/// Opaque font pattern.
struct FcPattern;
/// Opaque configuration, null for the current one.
struct FcConfig;
/// Opaque character set.
struct FcCharSet;
/// Opaque list of pattern objects to read.
struct FcObjectSet;

/// List of fonts.
struct FcFontSet
{
    int nfont;          /// fonts in `fonts`
    int sfont;          /// room in `fonts`
    FcPattern** fonts;  /// font patterns
}

alias FcBool = int;   /// 0 or 1
alias FcResult = int; /// `FcResultMatch` and others

enum FcResult FcResultMatch = 0;   /// value found
enum int FcMatchPattern = 0;       /// substitutions for a query pattern
enum int FC_SLANT_ROMAN = 0;       /// upright
enum int FC_SLANT_ITALIC = 100;    /// italic
enum FC_FAMILY = "family";             /// family name, string
enum FC_FILE = "file";                 /// font file path, string
enum FC_INDEX = "index";               /// face in the file, integer
enum FC_WEIGHT = "weight";             /// weight on the fontconfig scale, integer
enum FC_SLANT = "slant";               /// `FC_SLANT_*`, integer
enum FC_SCALABLE = "scalable";         /// outline font, bool
enum FC_COLOR = "color";               /// has color glyphs, bool
enum FC_STYLE = "style";               /// style name, such as `Bold Italic`, string
enum FC_FONTFORMAT = "fontformat";     /// `TrueType`, `CFF`, `Type 1` and others, string
enum FC_VARIABLE = "variable";         /// whole variable font, its named instances listed apart, bool

/// Function pointer type `F` with C linkage.
private alias C(F) = SetFunctionAttributes!(F, "C", functionAttributes!F);

__gshared
{
    C!(FcBool function() nothrow @nogc) FcInit; /// loads the default configuration
    C!(FcPattern* function() nothrow @nogc) FcPatternCreate; /// empty pattern
    C!(void function(FcPattern*) nothrow @nogc) FcPatternDestroy; /// frees a pattern
    /// Adds string `s` to `object`.
    C!(FcBool function(FcPattern*, const(char)* object, const(char)* s) nothrow @nogc) FcPatternAddString;
    /// Adds integer `i` to `object`.
    C!(FcBool function(FcPattern*, const(char)* object, int i) nothrow @nogc) FcPatternAddInteger;
    /// Adds bool `b` to `object`.
    C!(FcBool function(FcPattern*, const(char)* object, FcBool b) nothrow @nogc) FcPatternAddBool;
    /// Value `n` of string `object`, owned by the pattern.
    C!(FcResult function(const(FcPattern)*, const(char)* object, int n, char** s) nothrow @nogc)
        FcPatternGetString;
    /// Value `n` of integer `object`.
    C!(FcResult function(const(FcPattern)*, const(char)* object, int n, int* i) nothrow @nogc) FcPatternGetInteger;
    /// Value `n` of bool `object`.
    C!(FcResult function(const(FcPattern)*, const(char)* object, int n, FcBool* b) nothrow @nogc) FcPatternGetBool;
    /// Applies the configuration's substitutions of `kind`, such as aliases.
    C!(FcBool function(FcConfig*, FcPattern*, int kind) nothrow @nogc) FcConfigSubstitute;
    /// Fills in defaults for unset values.
    C!(void function(FcPattern*) nothrow @nogc) FcDefaultSubstitute;
    /// Installed font closest to the pattern, freed by the caller.
    C!(FcPattern* function(FcConfig*, FcPattern*, FcResult*) nothrow @nogc) FcFontMatch;
    /// Installed fonts by closeness to the pattern, `trim` dropping those adding no characters.
    C!(FcFontSet* function(FcConfig*, FcPattern*, FcBool trim, FcCharSet** csp, FcResult*) nothrow @nogc)
        FcFontSort;
    C!(void function(FcFontSet*) nothrow @nogc) FcFontSetDestroy; /// frees a font set and its patterns
    C!(int function(int) nothrow @nogc) FcWeightFromOpenType; /// fontconfig weight of an OpenType weight
    C!(int function(int) nothrow @nogc) FcWeightToOpenType; /// OpenType weight of a fontconfig weight
    C!(FcObjectSet* function() nothrow @nogc) FcObjectSetCreate; /// empty object list
    /// Adds object `object`, such as `FC_FAMILY`.
    C!(FcBool function(FcObjectSet*, const(char)* object) nothrow @nogc) FcObjectSetAdd;
    C!(void function(FcObjectSet*) nothrow @nogc) FcObjectSetDestroy; /// frees an object list
    /// Installed fonts matching the pattern with the objects of the list, freed by the caller.
    C!(FcFontSet* function(FcConfig*, FcPattern*, FcObjectSet*) nothrow @nogc) FcFontList;
}

/// Names of the functions to load.
private enum string[] names = ["FcInit", "FcPatternCreate", "FcPatternDestroy", "FcPatternAddString",
    "FcPatternAddInteger", "FcPatternAddBool", "FcPatternGetString", "FcPatternGetInteger", "FcPatternGetBool",
    "FcConfigSubstitute", "FcDefaultSubstitute", "FcFontMatch", "FcFontSort", "FcFontSetDestroy",
    "FcWeightFromOpenType", "FcWeightToOpenType", "FcObjectSetCreate", "FcObjectSetAdd", "FcObjectSetDestroy",
    "FcFontList"];

/// Loads the library and its configuration once. False if it, a function or the configuration is missing, and
/// always on Windows and macOS.
bool loadFontconfig()
{
    __gshared bool tried;
    __gshared bool loaded;
    synchronized
    {
        if (tried)
        {
            return loaded;
        }
        tried = true;
        version (OSX)
        {
            return false;
        }
        else version (Posix)
        {
            import core.sys.posix.dlfcn : RTLD_LAZY, dlopen, dlsym;

            void* lib = dlopen("libfontconfig.so.1", RTLD_LAZY);
            if (lib is null)
            {
                return false;
            }
            static foreach (string name; names)
            {
                mixin(name) = cast(typeof(mixin(name))) dlsym(lib, name.ptr);
                if (mixin(name) is null)
                {
                    return false;
                }
            }
            loaded = FcInit() != 0;
            return loaded;
        }
        else
        {
            return false;
        }
    }
}
