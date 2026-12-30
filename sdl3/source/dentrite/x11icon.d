/// Window icons in several sizes on X11, where SDL only sends the first.
module dentrite.x11icon;

import core.stdc.config : c_long, c_ulong;
import dentrite.c.sdl : SDL_GetNumberProperty, SDL_GetPointerProperty, SDL_GetWindowProperties, SDL_Window;
import dentrite.c.x11;
import dentrite.image : Image;
import dentrite.log;
import std.algorithm.comparison : max;

/// Set all of `sizes` as the icon of `win`. False when not on X11 or when none fits in a request.
bool setX11Icon(SDL_Window* win, Image[] sizes)
{
    uint props = SDL_GetWindowProperties(win);
    Display* display = cast(Display*) SDL_GetPointerProperty(props, "SDL.window.x11.display", null);
    c_ulong window = cast(c_ulong) SDL_GetNumberProperty(props, "SDL.window.x11.window", 0);
    if (display is null || window == 0 || loadX11() == false)
    {
        return false;
    }
    // NOTE: a larger request is an X error, which ends the app
    enum c_long header = 8;
    c_long most = max(XExtendedMaxRequestSize(display), XMaxRequestSize(display)) - header;
    c_ulong[] data = iconProperty(sizes, most);
    if (data.length == 0)
    {
        return false;
    }
    XChangeProperty(display, window, XInternAtom(display, "_NET_WM_ICON", 0), XA_CARDINAL, 32, PropModeReplace,
        cast(const(ubyte)*) data.ptr, cast(int) data.length);
    XFlush(display);
    return true;
}

/// `_NET_WM_ICON` contents for `sizes`: width, height, then straight 0xAARRGGBB pixels, one after the other.
/// Skips images that would take it past `most` items.
private c_ulong[] iconProperty(Image[] sizes, size_t most)
{
    c_ulong[] data;
    foreach (Image img; sizes)
    {
        size_t count = cast(size_t) img.width * img.height;
        if (data.length + 2 + count > most)
        {
            logLine(Severity.warning, "window icon too large for X11, skipped ", img.width, "x", img.height);
            continue;
        }
        data.reserve(data.length + 2 + count);
        data ~= img.width;
        data ~= img.height;
        ubyte[] px = img.straight();
        for (size_t i = 0; i < px.length; i += 4)
        {
            data ~= cast(uint) px[i + 3] << 24 | px[i] << 16 | px[i + 1] << 8 | px[i + 2];
        }
    }
    return data;
}

// Sizes follow each other with straight alpha, and one that does not fit is left out.
unittest
{
    Image dot = Image.fromStraight([255, 0, 0, 128], 1, 1);
    Image pair = Image.fromStraight([1, 2, 3, 255, 0, 0, 0, 0], 2, 1);
    assert(iconProperty([dot, pair], 7) == [1, 1, 0x80FF0000, 2, 1, 0xFF010203, 0]);
    assert(iconProperty([dot, pair], 6) == [1, 1, 0x80FF0000]);
    assert(iconProperty([pair, dot], 3) == [1, 1, 0x80FF0000]);
}
