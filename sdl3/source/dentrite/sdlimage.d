/// Image files decoded by SDL3_image: PNG, JPEG, WebP, BMP, GIF and the other formats its build reads.
///
/// SDL3_image is loaded at run time on first use. Without it PNG files still decode, through `dentrite.png`,
/// and other formats fail to load, also when it uses another copy of SDL. `DENTRITE_SDL_IMAGE` names its file
/// if it is not on the library path.
/// Animations give their first frame. SVGs are drawn again at the size they show, see `Image.drawWith`.
module dentrite.sdlimage;

import dentrite.c.sdl;
import dentrite.c.sdlimage;
import dentrite.image : Image;
import dentrite.png : decodePNG, isPNG;
import std.algorithm.comparison : min;
import std.algorithm.searching : canFind;
import std.file : read;
import std.process : environment;
import std.string : fromStringz, toStringz;

/// True if SDL3_image is there to decode files. PNG files load without it.
bool canLoadImages()
{
    string path = environment.get("DENTRITE_SDL_IMAGE");
    return loadSdlImage(path.length > 0 ? path.toStringz : null);
}

/// Decodes the image file at `path`. Throws if it cannot be read, or is not a PNG while SDL3_image is missing.
Image loadImage(string path)
{
    if (canLoadImages() == false)
    {
        return withoutLibrary(cast(const(ubyte)[]) read(path), path);
    }
    if (isSVG(cast(const(ubyte)[]) read(path, svgHead)))
    {
        return decode(cast(const(ubyte)[]) read(path), path);
    }
    // NOTE: by path, SDL3_image tells TGA files by their extension
    return fromSurface(IMG_Load(path.toStringz), path);
}

/// Decodes the bytes of an image file, such as one brought in with `import`. Throws as `loadImage` does.
Image decodeImage(const(ubyte)[] data)
{
    if (canLoadImages() == false)
    {
        return withoutLibrary(data, "image bytes");
    }
    return decode(data, "image bytes");
}

/// Decodes `data` with SDL3_image, or throws naming `what`.
private Image decode(const(ubyte)[] data, string what)
{
    SDL_IOStream* io = SDL_IOFromConstMem(data.ptr, data.length);
    if (io is null)
    {
        throw new Exception(what ~ ": " ~ fromStringz(SDL_GetError()).idup);
    }
    Image img = fromSurface(IMG_Load_IO(io, true), what);
    if (IMG_LoadSizedSVG_IO !is null && isSVG(data))
    {
        immutable(ubyte)[] svg = data.idup;
        img.drawWith((int w, int h) => drawSVG(svg, w, h));
    }
    return img;
}

/// Bytes at the start of a file that SDL3_image looks for an SVG in.
private enum size_t svgHead = 4096;

/// True if `data` starts like an SVG, by the same test as SDL3_image.
private bool isSVG(const(ubyte)[] data)
{
    return data[0 .. min($, svgHead)].canFind(cast(const(ubyte)[]) "<svg");
}

/// Draws `svg` as large as fits `w` by `h`, from the top left, or null if that fails.
private Image drawSVG(const(ubyte)[] svg, int w, int h)
{
    SDL_IOStream* io = SDL_IOFromConstMem(svg.ptr, svg.length);
    if (io is null)
    {
        return null;
    }
    scope (exit)
    {
        SDL_CloseIO(io);
    }
    Image img;
    try
    {
        img = fromSurface(IMG_LoadSizedSVG_IO(io, w, h), "SVG");
    }
    catch (Exception)
    {
        return null;
    }
    if (img.width == w && img.height == h)
    {
        return img;
    }
    // sides follow the aspect, rounded up
    Image fitted = new Image(w, h);
    size_t row = cast(size_t) min(w, img.width) * 4;
    foreach (size_t y; 0 .. min(h, img.height))
    {
        fitted.pixels[y * w * 4 .. y * w * 4 + row] = img.pixels[y * img.width * 4 .. y * img.width * 4 + row];
    }
    return fitted;
}

/// PNG `data` decoded by `decodePNG`, or throws naming `what`, since other formats need SDL3_image.
private Image withoutLibrary(const(ubyte)[] data, string what)
{
    if (isPNG(data) == false)
    {
        throw new Exception(what ~ ": SDL3_image not found or uses another SDL, DENTRITE_SDL_IMAGE names its file");
    }
    try
    {
        return decodePNG(data);
    }
    catch (Exception e)
    {
        throw new Exception(what ~ ": " ~ e.msg);
    }
}

/// Premultiplied copy of `s`, which is freed, or throws with SDL's error about `what` if null.
package Image fromSurface(SDL_Surface* s, string what)
{
    if (s is null)
    {
        throw new Exception(what ~ ": " ~ fromStringz(SDL_GetError()).idup);
    }
    scope (exit)
    {
        SDL_DestroySurface(s);
    }
    SDL_Surface* c = SDL_ConvertSurface(s, SDL_PIXELFORMAT_ABGR8888);
    if (c is null || SDL_LockSurface(c) == false)
    {
        string why = fromStringz(SDL_GetError()).idup;
        if (c !is null)
        {
            SDL_DestroySurface(c);
        }
        throw new Exception(what ~ ": " ~ why);
    }
    scope (exit)
    {
        SDL_UnlockSurface(c);
        SDL_DestroySurface(c);
    }
    size_t bytes = c.h > 0 ? cast(size_t) c.pitch * (c.h - 1) + cast(size_t) c.w * 4 : 0;
    return Image.fromStraight((cast(const(ubyte)*) c.pixels)[0 .. bytes], c.w, c.h, c.pitch);
}

// A PNG comes back premultiplied with or without SDL3_image. Other bytes throw, saying SDL3_image is missing
// if it is, and a missing file is named.
unittest
{
    import dentrite.png : encodePNG;
    import std.exception : collectExceptionMsg;

    ubyte[] straight = [255, 0, 0, 255, 0, 255, 0, 128, 0, 0, 255, 0, 255, 255, 255, 255];
    Image img = decodeImage(encodePNG(straight, 2, 2));
    assert(img.width == 2 && img.height == 2);
    assert(img.pixels == Image.fromStraight(straight, 2, 2).pixels);
    string bad = collectExceptionMsg(decodeImage([1, 2, 3]));
    assert(bad.length > 0 && (canLoadImages() || bad.canFind("SDL3_image not found")));
    assert(collectExceptionMsg(loadImage("no such file.png")).canFind("no such file.png"));
}

// An installed SDL3_image is used, in static builds too.
version (linux) unittest
{
    if (environment.get("DENTRITE_SDL_IMAGE").length == 0)
    {
        SDL_SharedObject* lib = SDL_LoadObject("libSDL3_image.so.0");
        assert(lib is null || canLoadImages());
    }
}

// SVGs are drawn again at any size, edges sharp, padded where rounding leaves the aspect.
unittest
{
    import dentrite.png : encodePNG;

    if (canLoadImages() == false)
    {
        return;
    }
    string svg = `<svg xmlns="http://www.w3.org/2000/svg" width="10" height="6">`
        ~ `<rect width="5" height="6" fill="#ff0000"/></svg>`;
    Image img = decodeImage(cast(const(ubyte)[]) svg);
    assert(img.width == 10 && img.height == 6);
    Image big = img.at(7);
    assert(big.width == 70 && big.height == 42);
    assert(big.pixels[34 * 4 .. 36 * 4] == [255, 0, 0, 255, 0, 0, 0, 0], "no blur at the edge");
    Image odd = img.at(1.25);
    assert(odd.width == 13 && odd.height == 8 && img.at(1.25) is odd);
    Image png = decodeImage(encodePNG(new ubyte[16], 2, 2));
    assert(png.at(3) is png);
}
