/// libX11 subset for setting window properties, loaded at run time so it stays optional. Checked against
/// libX11 1.8 headers.
module dentrite.c.x11;

import core.stdc.config : c_long, c_ulong;
import dentrite.c.sdl : SDL_LoadFunction, SDL_LoadObject, SDL_SharedObject;

extern (C) nothrow @nogc:

/// Opaque connection to the X server.
struct Display;

enum c_ulong XA_CARDINAL = 6;   /// predefined atom, property type for unsigned numbers
enum int PropModeReplace = 0;   /// drop what the property held

alias InternAtomFn = c_ulong function(Display*, const(char)* name, int onlyIfExists); /// type of the function below
alias ChangePropertyFn = int function(Display*, c_ulong window, c_ulong property, c_ulong type, int format,
    int mode, const(ubyte)* data, int count); /// ditto
alias RequestSizeFn = c_long function(Display*); /// ditto
alias FlushFn = int function(Display*); /// ditto

// NOTE: D linkage on purpose, see `dentrite.c.wayland`.
extern (D):

__gshared
{
    InternAtomFn XInternAtom;               /// atom for a name
    ChangePropertyFn XChangeProperty;       /// sets a window property, format 32 takes an array of C longs
    RequestSizeFn XMaxRequestSize;          /// largest plain request, in 4 byte units
    RequestSizeFn XExtendedMaxRequestSize;  /// largest request with BIG-REQUESTS in 4 byte units, 0 without it
    FlushFn XFlush;                         /// sends queued requests
}

/// Loads libX11 once. False if it or a symbol is missing.
bool loadX11()
{
    static bool tried;
    static bool loaded;
    if (tried)
    {
        return loaded;
    }
    tried = true;
    SDL_SharedObject* x = SDL_LoadObject("libX11.so.6");
    if (x is null)
    {
        return false;
    }
    loaded = bind(x, XInternAtom, "XInternAtom")
        && bind(x, XChangeProperty, "XChangeProperty")
        && bind(x, XMaxRequestSize, "XMaxRequestSize")
        && bind(x, XExtendedMaxRequestSize, "XExtendedMaxRequestSize")
        && bind(x, XFlush, "XFlush");
    return loaded;
}

/// Sets `p` to symbol `name` of `lib`, false if missing.
private bool bind(T)(SDL_SharedObject* lib, ref T p, const(char)* name)
{
    p = cast(T) SDL_LoadFunction(lib, name);
    return p !is null;
}
