/// PNG files: a minimal writer for screenshots and a reader for every standard PNG, zlib from Phobos.
///
/// The reader keeps the high byte of 16-bit samples and ignores gamma, color profiles and animation chunks.
module dentrite.png;

import dentrite.image : Image;
import std.bitmanip : nativeToBigEndian;
import std.digest.crc : crc32Of;
import std.zlib : compress;

/// PNG file bytes for `w` by `h` RGBA8 `pixels`, top row first. `level` is zlib's, from 1 for fast to 9 for small.
ubyte[] encodePNG(const(ubyte)[] pixels, int w, int h, int level = 6)
{
    ubyte[] raw;
    raw.reserve((w * 4 + 1) * h);
    foreach (int y; 0 .. h)
    {
        raw ~= 0;
        raw ~= pixels[y * w * 4 .. (y + 1) * w * 4];
    }
    ubyte[] header;
    header ~= nativeToBigEndian(cast(uint) w);
    header ~= nativeToBigEndian(cast(uint) h);
    header ~= [8, 6, 0, 0, 0];
    ubyte[] png = signature.dup;
    png ~= chunk("IHDR", header);
    png ~= chunk("IDAT", compress(raw, level));
    png ~= chunk("IEND", null);
    return png;
}

/// True if `data` starts with the PNG signature.
bool isPNG(const(ubyte)[] data)
{
    return data.length >= 8 && data[0 .. 8] == signature;
}

/// Decodes the PNG file at `path`. Throws if it cannot be read or is not a valid PNG.
Image loadPNG(string path)
{
    import std.file : read;

    const(ubyte)[] data = cast(const(ubyte)[]) read(path);
    try
    {
        return decodePNG(data);
    }
    catch (Exception e)
    {
        throw new Exception(path ~ ": " ~ e.msg);
    }
}

/// Decodes PNG file bytes, such as ones brought in with `import`. Throws if they are not a valid PNG.
Image decodePNG(const(ubyte)[] data)
{
    if (isPNG(data) == false)
    {
        throw new Exception("not a PNG file");
    }
    Header hd;
    ubyte[] palette;   // RGBA for all 256 indices, transparent black past the PLTE entries
    size_t entries;    // colors in PLTE
    ubyte[] idat;
    uint[3] key;       // transparent gray or RGB from tRNS
    bool keyed;
    bool ended;
    for (size_t at = 8; ended == false;)
    {
        if (data.length - at < 12)
        {
            throw new Exception("file ends early");
        }
        uint len = be32(data[at .. at + 4]);
        if (len > data.length - at - 12)
        {
            throw new Exception("file ends early");
        }
        const(char)[] type = cast(const(char)[]) data[at + 4 .. at + 8];
        const(ubyte)[] content = data[at + 8 .. at + 8 + len];
        ubyte[4] crc = crc32Of(data[at + 4 .. at + 8 + len]);
        if (data[at + 8 + len .. at + 12 + len] != [crc[3], crc[2], crc[1], crc[0]])
        {
            throw new Exception("bad checksum in " ~ type.idup ~ " chunk");
        }
        at += 12 + len;
        if (hd.width == 0 && type != "IHDR")
        {
            throw new Exception("IHDR chunk missing");
        }
        switch (type)
        {
        case "IHDR":
            if (hd.width != 0)
            {
                throw new Exception("second IHDR chunk");
            }
            hd = readHeader(content);
            break;
        case "PLTE":
            if (len % 3 != 0 || len == 0 || len > 3 * 256 || entries > 0 || idat.length > 0)
            {
                throw new Exception("bad PLTE chunk");
            }
            entries = len / 3;
            palette = new ubyte[256 * 4];
            foreach (size_t i; 0 .. entries)
            {
                palette[i * 4 .. i * 4 + 3] = content[i * 3 .. i * 3 + 3];
                palette[i * 4 + 3] = 255;
            }
            break;
        case "tRNS":
            if (hd.color == 3)
            {
                if (len > entries)
                {
                    throw new Exception("tRNS chunk longer than the palette");
                }
                foreach (size_t i; 0 .. len)
                {
                    palette[i * 4 + 3] = content[i];
                }
            }
            else if ((hd.color == 0 && len == 2) || (hd.color == 2 && len == 6))
            {
                foreach (size_t i; 0 .. len / 2)
                {
                    key[i] = content[i * 2] << 8 | content[i * 2 + 1];
                }
                keyed = true;
            }
            break;
        case "IDAT":
            idat ~= content;
            break;
        case "IEND":
            ended = true;
            break;
        default:
            // Bit 5 of the first letter clear marks a chunk a reader must understand.
            if ((type[0] & 0x20) == 0)
            {
                throw new Exception("unknown " ~ type.idup ~ " chunk");
            }
        }
    }
    if (hd.color == 3 && palette.length == 0)
    {
        throw new Exception("PLTE chunk missing");
    }

    size_t expected;
    foreach (Pass p; passes(hd))
    {
        expected += p.h * (1 + p.stride);
    }
    ubyte[] raw = inflateCapped(idat, expected);
    if (raw.length < expected)
    {
        throw new Exception("image data ends early");
    }

    ubyte[] rgba = new ubyte[cast(size_t) hd.width * hd.height * 4];
    size_t at;
    foreach (Pass p; passes(hd))
    {
        ubyte[] rows = raw[at .. at + p.h * (1 + p.stride)];
        at += rows.length;
        unfilter(rows, p.stride, hd.bpp);
        foreach (size_t y; 0 .. p.h)
        {
            const(ubyte)[] row = rows[y * (1 + p.stride) + 1 .. (y + 1) * (1 + p.stride)];
            foreach (size_t x; 0 .. p.w)
            {
                size_t o = ((p.y + y * p.dy) * hd.width + p.x + x * p.dx) * 4;
                pixel(rgba[o .. o + 4], hd, row, x, palette, keyed ? key[] : null);
            }
        }
    }
    return Image.fromStraight(rgba, hd.width, hd.height);
}

/// Inflate zlib stream `z`, stopping at `limit` bytes, the buffer growing only as output arrives.
private ubyte[] inflateCapped(const(ubyte)[] z, size_t limit)
{
    import etc.c.zlib : inflate, inflateEnd, inflateInit, Z_BUF_ERROR, Z_NO_FLUSH, Z_OK, Z_STREAM_END, z_stream;
    import std.algorithm.comparison : max, min;
    import std.string : fromStringz;

    if (z.length > uint.max)
    {
        throw new Exception("image too large");
    }
    z_stream s;
    if (inflateInit(&s) != Z_OK)
    {
        throw new Exception("zlib failed to start");
    }
    scope (exit)
    {
        inflateEnd(&s);
    }
    s.next_in = z.ptr;
    s.avail_in = cast(uint) z.length;
    ubyte[] buf = new ubyte[min(limit, max(z.length * 4, 1 << 16))];
    size_t got;
    while (got < limit)
    {
        if (got == buf.length)
        {
            buf.length = min(limit, buf.length * 2);
        }
        s.next_out = buf.ptr + got;
        s.avail_out = cast(uint) min(buf.length - got, uint.max);
        int r = inflate(&s, Z_NO_FLUSH);
        got = s.next_out - buf.ptr;
        if (r == Z_STREAM_END || (r == Z_BUF_ERROR && s.avail_in == 0))
        {
            break;
        }
        if (r != Z_OK)
        {
            throw new Exception("corrupt image data, " ~ (s.msg !is null ? s.msg.fromStringz.idup : "zlib error"));
        }
    }
    return buf[0 .. got];
}

/// The 8 bytes every PNG file starts with.
private immutable ubyte[8] signature = [0x89, 'P', 'N', 'G', '\r', '\n', 0x1a, '\n'];

/// Image header from the IHDR chunk.
private struct Header
{
    uint width;      /// pixels across, 0 until read
    uint height;     /// pixels down
    uint depth;      /// bits per sample
    uint color;      /// 0 gray, 2 RGB, 3 palette, 4 gray and alpha, 6 RGBA
    uint channels;   /// samples per pixel
    size_t bpp;      /// whole bytes per pixel, at least 1, for filters
    bool interlaced; /// Adam7
}

/// Header from IHDR chunk `b`, or throws if it is not one this reader handles.
private Header readHeader(const(ubyte)[] b)
{
    if (b.length != 13)
    {
        throw new Exception("bad IHDR chunk");
    }
    Header hd;
    hd.width = be32(b[0 .. 4]);
    hd.height = be32(b[4 .. 8]);
    hd.depth = b[8];
    hd.color = b[9];
    if (hd.width == 0 || hd.height == 0 || hd.width > int.max || hd.height > int.max)
    {
        throw new Exception("bad image size");
    }
    // 256 MiB of pixels.
    if (cast(ulong) hd.width * hd.height > 1 << 26)
    {
        throw new Exception("image too large");
    }
    uint depths;   // bit n set if depth n is allowed
    switch (hd.color)
    {
    case 0:
        hd.channels = 1;
        depths = 1 << 1 | 1 << 2 | 1 << 4 | 1 << 8 | 1 << 16;
        break;
    case 2:
        hd.channels = 3;
        depths = 1 << 8 | 1 << 16;
        break;
    case 3:
        hd.channels = 1;
        depths = 1 << 1 | 1 << 2 | 1 << 4 | 1 << 8;
        break;
    case 4:
        hd.channels = 2;
        depths = 1 << 8 | 1 << 16;
        break;
    case 6:
        hd.channels = 4;
        depths = 1 << 8 | 1 << 16;
        break;
    default:
        throw new Exception("bad color type");
    }
    if (hd.depth > 16 || (depths & 1 << hd.depth) == 0)
    {
        throw new Exception("bad bit depth for its color type");
    }
    if (b[10] != 0 || b[11] != 0 || b[12] > 1)
    {
        throw new Exception("unknown compression, filter or interlace method");
    }
    hd.interlaced = b[12] == 1;
    hd.bpp = hd.depth * hd.channels < 8 ? 1 : hd.depth * hd.channels / 8;
    return hd;
}

/// Pixels of one interlace pass: where it starts, its steps and its size.
private struct Pass
{
    size_t x, y;     /// first pixel
    size_t dx, dy;   /// step between pixels
    size_t w, h;     /// pixels across and down, either may be 0
    size_t stride;   /// bytes per row, without the filter byte
}

/// One pass covering the image, or the 7 Adam7 passes in file order.
private Pass[] passes(Header hd)
{
    static immutable size_t[4][7] adam7 = [
        [0, 0, 8, 8], [4, 0, 8, 8], [0, 4, 4, 8], [2, 0, 4, 4], [0, 2, 2, 4], [1, 0, 2, 2], [0, 1, 1, 2],
    ];
    Pass[] list;
    static immutable size_t[4][1] whole = [[0, 0, 1, 1]];
    foreach (const(size_t[4]) a; hd.interlaced ? adam7[] : whole[])
    {
        Pass p = Pass(a[0], a[1], a[2], a[3]);
        p.w = hd.width > p.x ? (hd.width - p.x + p.dx - 1) / p.dx : 0;
        p.h = hd.height > p.y ? (hd.height - p.y + p.dy - 1) / p.dy : 0;
        p.stride = (p.w * hd.channels * hd.depth + 7) / 8;
        if (p.w == 0)
        {
            p.h = 0;   // empty passes have no rows, not even filter bytes
        }
        list ~= p;
    }
    return list;
}

/// Undoes the row filters of `rows` in place, each a filter byte then `stride` bytes, `bpp` bytes per pixel.
private void unfilter(ubyte[] rows, size_t stride, size_t bpp)
{
    ubyte[] prior;
    for (size_t at = 0; at < rows.length; at += 1 + stride)
    {
        ubyte[] cur = rows[at + 1 .. at + 1 + stride];
        switch (rows[at])
        {
        case 0:
            break;
        case 1:
            foreach (size_t i; bpp .. stride)
            {
                cur[i] += cur[i - bpp];
            }
            break;
        case 2:
            if (prior.length > 0)
            {
                cur[] += prior[];
            }
            break;
        case 3:
            foreach (size_t i; 0 .. stride)
            {
                uint a = i >= bpp ? cur[i - bpp] : 0;
                uint b = prior.length > 0 ? prior[i] : 0;
                cur[i] += cast(ubyte)((a + b) / 2);
            }
            break;
        case 4:
            foreach (size_t i; 0 .. stride)
            {
                int a = i >= bpp ? cur[i - bpp] : 0;
                int b = prior.length > 0 ? prior[i] : 0;
                int c = i >= bpp && prior.length > 0 ? prior[i - bpp] : 0;
                cur[i] += cast(ubyte) paeth(a, b, c);
            }
            break;
        default:
            throw new Exception("bad row filter");
        }
        prior = cur;
    }
}

/// Whichever of left `a`, up `b` and up left `c` is closest to `a + b - c`, in that order on ties.
private int paeth(int a, int b, int c)
{
    import std.math.algebraic : abs;

    int p = a + b - c;
    int pa = abs(p - a);
    int pb = abs(p - b);
    int pc = abs(p - c);
    if (pa <= pb && pa <= pc)
    {
        return a;
    }
    return pb <= pc ? b : c;
}

/// Writes straight RGBA8 to `dst` for pixel `x` of unfiltered `row`, `key` being the tRNS color or null.
private void pixel(ubyte[] dst, const ref Header hd, const(ubyte)[] row, size_t x, const(ubyte)[] palette,
    const(uint)[] key)
{
    uint[4] s;
    foreach (size_t c; 0 .. hd.channels)
    {
        s[c] = sample(row, x * hd.channels + c, hd.depth);
    }
    /// Sample `v` scaled to 8 bits.
    ubyte to8(uint v)
    {
        if (hd.depth == 16)
        {
            return cast(ubyte)(v >> 8);
        }
        return cast(ubyte)(v * 255 / ((1 << hd.depth) - 1));
    }
    switch (hd.color)
    {
    case 0:
        dst[0] = dst[1] = dst[2] = to8(s[0]);
        dst[3] = key.length > 0 && s[0] == key[0] ? 0 : 255;
        break;
    case 2:
        dst[0] = to8(s[0]);
        dst[1] = to8(s[1]);
        dst[2] = to8(s[2]);
        dst[3] = key.length > 0 && s[0 .. 3] == key[0 .. 3] ? 0 : 255;
        break;
    case 3:
        dst[] = palette[s[0] * 4 .. s[0] * 4 + 4];
        break;
    case 4:
        dst[0] = dst[1] = dst[2] = to8(s[0]);
        dst[3] = to8(s[1]);
        break;
    default:
        foreach (size_t c; 0 .. 4)
        {
            dst[c] = to8(s[c]);
        }
    }
}

/// Sample `i` of `row` at `depth` bits, packed high bits first below 8.
private uint sample(const(ubyte)[] row, size_t i, uint depth)
{
    switch (depth)
    {
    case 8:
        return row[i];
    case 16:
        return row[i * 2] << 8 | row[i * 2 + 1];
    default:
        size_t bit = i * depth;
        return row[bit / 8] >> (8 - depth - bit % 8) & ((1 << depth) - 1);
    }
}

/// Big endian 32-bit value of `b`.
private uint be32(const(ubyte)[] b)
{
    return b[0] << 24 | b[1] << 16 | b[2] << 8 | b[3];
}

/// Length, type, data and CRC of one chunk.
private ubyte[] chunk(string type, const(ubyte)[] data)
{
    ubyte[] typed = cast(ubyte[]) type.dup ~ data;
    ubyte[4] crc = crc32Of(typed);
    ubyte[] c;
    c ~= nativeToBigEndian(cast(uint) data.length);
    c ~= typed;
    c ~= [crc[3], crc[2], crc[1], crc[0]];
    return c;
}

// Signature, header size and the CRC of an empty IEND chunk.
unittest
{
    ubyte[] p = encodePNG([255, 0, 0, 255], 1, 1);
    assert(p[0 .. 8] == [0x89, 'P', 'N', 'G', '\r', '\n', 0x1a, '\n']);
    assert(p[8 .. 16] == [0, 0, 0, 13, 'I', 'H', 'D', 'R']);
    assert(p[$ - 4 .. $] == [0xAE, 0x42, 0x60, 0x82]);
}

/// PNG of `w` by `h` with `depth` and `color` from already filtered `raw` rows, `extra` chunks before IDAT.
version (unittest) private ubyte[] testPNG(int w, int h, ubyte depth, ubyte color, bool interlaced,
    const(ubyte)[] raw, const(ubyte)[] extra = null)
{
    ubyte[] header;
    header ~= nativeToBigEndian(cast(uint) w);
    header ~= nativeToBigEndian(cast(uint) h);
    header ~= [depth, color, 0, 0, interlaced ? 1 : 0];
    return signature.dup ~ chunk("IHDR", header) ~ extra ~ chunk("IDAT", compress(raw)) ~ chunk("IEND", null);
}

// Decoding gives back what encodePNG wrote, premultiplied.
unittest
{
    ubyte[] straight = [255, 0, 0, 255, 0, 255, 0, 128, 0, 0, 255, 0, 255, 255, 255, 255];
    Image img = decodePNG(encodePNG(straight, 2, 2));
    assert(img.width == 2 && img.height == 2);
    assert(img.pixels == Image.fromStraight(straight, 2, 2).pixels);
}

// Each row filter, worked out by hand on 8-bit gray.
unittest
{
    ubyte[] raw = [
        1, 10, 5, 7,      // Sub: 10 15 22
        2, 1, 1, 1,       // Up: 11 16 23
        3, 4, 4, 4,       // Average: 9 16 23
        4, 3, 1, 250,     // Paeth: 12 17 17
    ];
    Image img = decodePNG(testPNG(3, 4, 8, 0, false, raw));
    ubyte[] gray;
    for (size_t i = 0; i < img.pixels.length; i += 4)
    {
        gray ~= img.pixels[i];
    }
    assert(gray == [10, 15, 22, 11, 16, 23, 9, 16, 23, 12, 17, 17]);
}

// Packed gray scales to 8 bits, a palette takes alpha from tRNS and 16-bit RGB keeps its high bytes.
unittest
{
    Image g = decodePNG(testPNG(3, 1, 2, 0, false, [0, 0b00_10_11_00]));
    assert(g.pixels == [0, 0, 0, 255, 170, 170, 170, 255, 255, 255, 255, 255]);

    ubyte[] pal = chunk("PLTE", [255, 0, 0, 0, 0, 255]) ~ chunk("tRNS", [0]);
    Image p = decodePNG(testPNG(2, 1, 1, 3, false, [0, 0b01_000000], pal));
    assert(p.pixels == [0, 0, 0, 0, 0, 0, 255, 255]);

    ubyte[] key = chunk("tRNS", [0x12, 0x34, 0, 0, 0xff, 0xff]);
    ubyte[] rgb = [0, 0x12, 0x34, 0, 0, 0xff, 0xff, 0x80, 0, 0x40, 0, 0x20, 0];
    Image k = decodePNG(testPNG(2, 1, 16, 2, false, rgb, key));
    assert(k.pixels == [0, 0, 0, 0, 0x80, 0x40, 0x20, 255]);
}

// An Adam7 image of 3 by 2 places each pass where it belongs, passes without pixels have no rows.
unittest
{
    // Passes 1, 4 and 6 hold (0,0), (2,0) and (1,0), pass 7 the bottom row.
    ubyte[] raw = [0, 1, 0, 3, 0, 2, 0, 4, 5, 6];
    Image img = decodePNG(testPNG(3, 2, 8, 0, true, raw));
    ubyte[] gray;
    for (size_t i = 0; i < img.pixels.length; i += 4)
    {
        gray ~= img.pixels[i];
    }
    assert(gray == [1, 2, 3, 4, 5, 6]);
}

// Broken files throw and say why.
unittest
{
    import std.algorithm.searching : canFind;
    import std.exception : collectExceptionMsg;

    ubyte[] good = encodePNG([1, 2, 3, 4], 1, 1);
    assert(collectExceptionMsg(decodePNG([1, 2, 3])).canFind("not a PNG"));
    assert(collectExceptionMsg(decodePNG(good[0 .. 40])).canFind("ends early"));
    ubyte[] flipped = good.dup;
    flipped[20] ^= 1;
    assert(collectExceptionMsg(decodePNG(flipped)).canFind("checksum"));
    assert(collectExceptionMsg(decodePNG(testPNG(1, 1, 8, 3, false, [0, 0]))).canFind("PLTE chunk missing"));
    assert(collectExceptionMsg(decodePNG(testPNG(1, 1, 4, 2, false, [0, 0]))).canFind("bit depth"));
    assert(collectExceptionMsg(decodePNG(testPNG(1, 1, 8, 0, false, [5, 0]))).canFind("row filter"));
    assert(collectExceptionMsg(decodePNG(testPNG(2, 1, 8, 0, false, [0, 0]))).canFind("ends early"));
}

// Inflating stops at the size the header asks for, however much the stream holds.
unittest
{
    import core.memory : GC;

    ubyte[] bomb = compress(new ubyte[1 << 24]);
    assert(inflateCapped(bomb, 10).length == 10);
    // A large limit alone allocates nothing big.
    assert(GC.sizeOf(inflateCapped(compress(new ubyte[100]), 1 << 28).ptr) < 1 << 20);
    Image img = decodePNG(testPNG(1, 1, 8, 0, false, new ubyte[1 << 24]));
    assert(img.width == 1 && img.pixels == [0, 0, 0, 255]);
}
