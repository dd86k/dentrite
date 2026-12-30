/// Clipboard of the SDL3 platform: text, images and what the last change offers.
///
/// On Wayland the app's own copies carry one more type, named after the copy. SDL 3.2.10 reports them as
/// another app's on every focus, and that type tells them apart.
module dentrite.sdlclipboard;

import dentrite.c.sdl;
import dentrite.image : Image;
import dentrite.log;
import dentrite.platform : ClipboardOffer;
import dentrite.png : decodePNG, encodePNG;
import dentrite.sdlimage : fromSurface;
import std.algorithm.searching : canFind;
import std.string : fromStringz, toStringz;

/// Clipboard, for the UI thread.
final class SdlClipboard
{
    private size_t most;    /// longest contents SDL can hand to another app, in bytes
    private bool wayland;   /// SDL runs on Wayland
    private string marker;  /// start of the type names that mark own copies, null off Wayland
    private uint copies;    /// marked copies made
    private string mark;    /// type that marks the last one, or null
    private bool ownKnown;  /// the last change reported was an own copy
    private bool told;      /// SDL reported a change, so it knows the types

    /// Clipboard for SDL's video `driver`.
    this(const(char)[] driver)
    {
        import std.format : format;
        import std.random : uniform;

        // NOTE: SDL on X11 sends contents as one request, and past the server's 16 MiB SDL 3.2.10 ends the app
        most = driver == "x11" ? (16 << 20) - 1024 : size_t.max;
        wayland = driver == "wayland";
        if (wayland)
        {
            marker = format("application/x-dentrite-copy-%016x-", uniform!ulong);
        }
    }

    /// Clipboard text, or null.
    string text()
    {
        // NOTE: SDL on Wayland can still give another app's text after a clear
        if (told && typesNow().length == 0)
        {
            return null;
        }
        char* c = SDL_GetClipboardText();
        if (c is null)
        {
            return null;
        }
        string s = fromStringz(c).idup;
        SDL_free(c);
        return s;
    }

    /// Sets the clipboard to `s`, or clears it if empty. Text too long for SDL leaves it as is.
    void setText(string s)
    {
        if (s.length > most)
        {
            logLine(Severity.warning, "clipboard not set, text too long for X11");
            return;
        }
        // NOTE: off Wayland SDL's own call, which on macOS keeps the text after the app quits
        if (wayland == false || s.length == 0)
        {
            SDL_SetClipboardText(s.toStringz);
            return;
        }
        Copy c = new Copy;
        c.text = s;
        give(c, textTypes);
    }

    /// Clipboard image, or null if there is none that decodes.
    Image image()
    {
        // NOTE: SDL 3.2.10 gives text for any type on X11, and does not know the types there at start
        string[] types = typesNow();
        foreach (string type; ["image/png", "image/bmp"])
        {
            if ((told || types.length > 0) && types.canFind(type) == false)
            {
                continue;
            }
            size_t size;
            void* data = SDL_GetClipboardData(type.toStringz, &size);
            if (data is null)
            {
                continue;
            }
            scope (exit)
            {
                SDL_free(data);
            }
            try
            {
                const(ubyte)[] bytes = (cast(const(ubyte)*) data)[0 .. size];
                return type == "image/png" ? decodePNG(bytes) : decodeBMP(bytes);
            }
            catch (Exception e)
            {
                logLine(Severity.warning, "clipboard ", type, ": ", e.msg);
            }
        }
        return null;
    }

    /// Sets the clipboard to a copy of `img`, or clears it if null or empty. False if SDL failed.
    bool setImage(Image img)
    {
        if (img is null || img.empty)
        {
            return SDL_ClearClipboardData();
        }
        Copy c = new Copy;
        c.most = most;
        c.image = Image.fromPremultiplied(img.pixels, img.width, img.height);
        // NOTE: SDL on Windows takes only the first image type, and few apps there paste PNG
        version (Windows)
            return give(c, ["image/bmp"]);
        else
            return give(c, bmpLength(img) > most ? ["image/png"] : ["image/png", "image/bmp"]);
    }

    /// Reads into `o` what the clipboard holds after SDL's change event, `owner` being the event's. False if
    /// nothing changed since the last call.
    bool changed(bool owner, out ClipboardOffer o)
    {
        told = true;
        o = offerOf(typesNow(), mark);
        bool again = o.own && owner == false && ownKnown;
        o.own = o.own || owner;
        ownKnown = o.own;
        return again == false;
    }

    /// MIME or X11 types on the clipboard.
    private static string[] typesNow()
    {
        size_t count;
        char** types = SDL_GetClipboardMimeTypes(&count);
        if (types is null)
        {
            return null;
        }
        string[] list;
        foreach (const(char)* t; types[0 .. count])
        {
            list ~= fromStringz(t).idup;
        }
        SDL_free(types);
        return list;
    }

    /// Hands `c` to SDL as `types`, marked on Wayland. False if SDL failed.
    private bool give(Copy c, const(string)[] types)
    {
        import core.memory : GC;
        import std.conv : to;

        const(char)*[] names;
        foreach (string t; types)
        {
            names ~= t.toStringz;
        }
        if (wayland)
        {
            mark = marker ~ (++copies).to!string;
            c.mark = mark;
            names ~= mark.toStringz;
        }
        // SDL's until it calls `dropCopy`
        GC.addRoot(cast(void*) c);
        // NOTE: the cast adds the @nogc of the bindings, SDL calls it on this thread only
        bool ok = SDL_SetClipboardData(cast(SDL_ClipboardDataCallback) &readCopy, &dropCopy, cast(void*) c, names.ptr,
            names.length);
        if (ok == false)
        {
            logLine(Severity.warning, "clipboard not set, ", fromStringz(SDL_GetError()));
        }
        return ok;
    }
}

/// Types text is offered as, those SDL uses.
private immutable string[] textTypes = ["text/plain;charset=utf-8", "text/plain", "TEXT", "UTF8_STRING", "STRING"];

/// One copy made by this app, encoded when first asked for.
private final class Copy
{
    string text;  /// text, or null
    Image image;  /// image, or null
    string mark;  /// type that marks the copy, or null
    size_t most = size_t.max; /// longest PNG to give, in bytes
    ubyte[] png;  /// `image` as PNG, once asked for
    ubyte[] bmp;  /// `image` as BMP, once asked for

    /// Contents as `type`, null if it has none or a PNG is longer than `most`.
    const(ubyte)[] as(const(char)[] type)
    {
        if (mark !is null && type == mark)
        {
            return cast(const(ubyte)[]) "1";
        }
        if (image is null)
        {
            return cast(const(ubyte)[]) text;
        }
        switch (type)
        {
        case "image/png":
            if (png is null)
            {
                png = encodePNG(image.straight, image.width, image.height, 1);
            }
            if (png.length > most)
            {
                logLine(Severity.warning, "clipboard image too large to paste on X11");
                return null;
            }
            return png;
        case "image/bmp":
            if (bmp is null)
            {
                bmp = encodeBMP(image);
            }
            return bmp;
        default:
            return null;
        }
    }
}

/// Contents of the `Copy` in `userdata` as `type`, for SDL.
private extern (C) const(void)* readCopy(void* userdata, const(char)* type, size_t* size) nothrow
{
    *size = 0;
    if (userdata is null || type is null)
    {
        return null;
    }
    try
    {
        const(ubyte)[] bytes = (cast(Copy) userdata).as(fromStringz(type));
        *size = bytes.length;
        return bytes.ptr;
    }
    catch (Exception e)
    {
        return null;
    }
}

/// Lets go of the `Copy` in `userdata`, for SDL once it is replaced.
private extern (C) void dropCopy(void* userdata) nothrow @nogc
{
    import core.memory : GC;

    GC.removeRoot(userdata);
}

/// What MIME or X11 `types` offer, `own` if `mark` is one of them. The text ones are those
/// `SDL_GetClipboardText` reads.
private ClipboardOffer offerOf(const(string)[] types, string mark = null)
{
    ClipboardOffer o;
    foreach (string type; types)
    {
        switch (type)
        {
        case "text/plain;charset=utf-8":
        case "text/plain":
        case "UTF8_STRING":
        case "TEXT":
        case "STRING":
            o.text = true;
            break;
        case "image/png":
        case "image/bmp":
            o.image = true;
            break;
        default:
            o.own = o.own || (mark !is null && type == mark);
            break;
        }
    }
    return o;
}

/// Bytes per row of `img` in `encodeBMP`, padded to 4.
private size_t bmpStride(Image img)
{
    return (cast(size_t) img.width * 3 + 3) / 4 * 4;
}

/// Length of what `encodeBMP` returns for `img`.
private size_t bmpLength(Image img)
{
    return 54 + bmpStride(img) * img.height;
}

/// `img` as a 24-bit BMP file over white, the kind every reader takes.
private ubyte[] encodeBMP(Image img)
{
    import std.bitmanip : nativeToLittleEndian;

    size_t stride = bmpStride(img);
    size_t bytes = stride * img.height;
    ubyte[] b;
    b.reserve(bmpLength(img));
    b ~= ['B', 'M'];
    b ~= nativeToLittleEndian(cast(uint) bmpLength(img));
    b ~= nativeToLittleEndian(0u);
    b ~= nativeToLittleEndian(54u);         // where the pixels start
    b ~= nativeToLittleEndian(40u);         // size of the rest of the header
    b ~= nativeToLittleEndian(img.width);
    b ~= nativeToLittleEndian(img.height);  // positive for bottom row first
    b ~= nativeToLittleEndian(cast(ushort) 1);
    b ~= nativeToLittleEndian(cast(ushort) 24);
    b ~= nativeToLittleEndian(0u);          // not compressed
    b ~= nativeToLittleEndian(cast(uint) bytes);
    b ~= nativeToLittleEndian(2835);        // 72 DPI, in pixels per meter
    b ~= nativeToLittleEndian(2835);
    b ~= nativeToLittleEndian(0u);
    b ~= nativeToLittleEndian(0u);
    b.length = bmpLength(img);
    foreach (size_t y; 0 .. img.height)
    {
        const(ubyte)[] src = img.pixels[y * img.width * 4 .. (y + 1) * img.width * 4];
        ubyte[] dst = b[54 + (img.height - 1 - y) * stride .. $][0 .. stride];
        foreach (size_t x; 0 .. img.width)
        {
            uint white = 255 - src[x * 4 + 3];
            dst[x * 3] = cast(ubyte)(src[x * 4 + 2] + white);
            dst[x * 3 + 1] = cast(ubyte)(src[x * 4 + 1] + white);
            dst[x * 3 + 2] = cast(ubyte)(src[x * 4] + white);
        }
    }
    return b;
}

/// Decodes BMP file bytes with SDL. Throws if they are not a valid BMP.
private Image decodeBMP(const(ubyte)[] data)
{
    SDL_IOStream* io = SDL_IOFromConstMem(data.ptr, data.length);
    return fromSurface(io is null ? null : SDL_LoadBMP_IO(io, true), "BMP");
}

// Text and images are found among other types, rich text alone is neither, and only the mark given is own
unittest
{
    assert(offerOf(null) == ClipboardOffer.init);
    assert(offerOf(["TARGETS", "UTF8_STRING"]) == ClipboardOffer(0, true));
    assert(offerOf(["text/html", "image/png"]) == ClipboardOffer(0, false, true));
    assert(offerOf(["text/html", "image/jpeg"]) == ClipboardOffer.init);
    assert(offerOf(["text/plain", "copy-1"], "copy-1") == ClipboardOffer(0, true, false, true));
    assert(offerOf(["text/plain", "copy-1"], "copy-2") == ClipboardOffer(0, true));
}

// A copied image reads back from both formats, over white in BMP
unittest
{
    ubyte[] straight = [255, 0, 0, 255, 0, 255, 0, 255, 0, 0, 255, 255, 9, 9, 9, 0, 1, 2, 3, 255, 0, 0, 0, 0];
    Copy c = new Copy;
    c.image = Image.fromStraight(straight, 3, 2);
    c.mark = "copy-1";
    assert(decodePNG(c.as("image/png")).pixels == c.image.pixels);
    Image b = decodeBMP(c.as("image/bmp"));
    assert(b.width == 3 && b.height == 2);
    assert(b.pixels == [255, 0, 0, 255, 0, 255, 0, 255, 0, 0, 255, 255, 255, 255, 255, 255, 1, 2, 3, 255, 255, 255,
        255, 255]);
    assert(c.as("text/plain") is null && c.as("copy-1").length > 0);
    assert(c.as("image/bmp").length == bmpLength(c.image));
    c.most = c.png.length - 1;
    assert(c.as("image/png") is null, "too long to send");
}
