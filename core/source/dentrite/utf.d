/// Steps through UTF-8 that may hold invalid bytes, each taken as a character of its own as HarfBuzz does, where
/// `std.utf` throws or skips the character after.
module dentrite.utf;

import std.uni : toLower;
import std.utf : decode;

/// Bytes of the character at byte `i` of `s`, 1 for an invalid byte.
size_t charLength(const(char)[] s, size_t i)
{
    char c = s[i];
    if (c < 0xC2 || c > 0xF4)
    {
        return 1;
    }
    size_t n = c < 0xE0 ? 2 : c < 0xF0 ? 3 : 4;
    if (s.length - i < n)
    {
        return 1;
    }
    foreach (char k; s[i + 1 .. i + n])
    {
        if ((k & 0xC0) != 0x80)
        {
            return 1;
        }
    }
    char k = s[i + 1];
    bool overlong = (c == 0xE0 && k < 0xA0) || (c == 0xF0 && k < 0x90);
    bool surrogate = c == 0xED && k > 0x9F;
    bool tooHigh = c == 0xF4 && k > 0x8F;
    return overlong || surrogate || tooHigh ? 1 : n;
}

/// Bytes of the character ending before byte `i` of `s`, `i` above 0.
size_t charLengthBack(const(char)[] s, size_t i)
{
    foreach (size_t n; 2 .. 5)
    {
        if (n <= i && charLength(s[0 .. i], i - n) == n)
        {
            return n;
        }
    }
    return 1;
}

/// Characters in `s`.
size_t charCount(const(char)[] s)
{
    size_t n;
    for (size_t i = 0; i < s.length; i += charLength(s, i))
    {
        ++n;
    }
    return n;
}

/// Character at byte `i` of `s`, U+FFFD for an invalid byte, moving `i` past it.
dchar nextChar(const(char)[] s, ref size_t i)
{
    if (s[i] >= 0x80 && charLength(s, i) == 1)
    {
        ++i;
        return '\uFFFD';
    }
    return decode(s, i);
}

/// `s` with `mark` in place of each invalid byte, `s` itself without any.
string wellFormed(string s, string mark = "\uFFFD")
{
    string o;
    size_t kept; // end of what `o` holds of `s`
    size_t i;
    while (i < s.length)
    {
        size_t n = charLength(s, i);
        if (n == 1 && s[i] >= 0x80)
        {
            o ~= s[kept .. i] ~ mark;
            kept = i + 1;
        }
        i += n;
    }
    return kept == 0 ? s : o ~ s[kept .. $];
}

/// True if `s` starts with `prefix`, ignoring case.
bool startsNoCase(const(char)[] s, const(char)[] prefix)
{
    size_t i;
    size_t j;
    while (j < prefix.length)
    {
        if (i >= s.length || toLower(nextChar(s, i)) != toLower(nextChar(prefix, j)))
        {
            return false;
        }
    }
    return true;
}

/// Any case, any script.
unittest
{
    assert(startsNoCase("Élan", "éL") && startsNoCase("Élan", ""));
    assert(startsNoCase("Élan", "a") == false && startsNoCase("Él", "élan") == false);
}

// Every invalid byte is a character, the ones around it stay whole, and steps back land where steps forward do.
unittest
{
    import std.utf : validate, UTFException;

    /// Length of each character of `s`.
    size_t[] lengths(string s)
    {
        size_t[] o;
        for (size_t i = 0; i < s.length; i += o[$ - 1])
        {
            o ~= charLength(s, i);
        }
        size_t end = s.length;
        foreach_reverse (size_t n; o)
        {
            assert(charLengthBack(s, end) == n);
            end -= n;
        }
        assert(charCount(s) == o.length);
        return o;
    }

    assert(lengths("aé中😀") == [1, 2, 3, 4]);
    assert(lengths("\xff中\x80é") == [1, 3, 1, 2]);
    assert(lengths("\xe2\x80a\xf0\x9f\x98") == [1, 1, 1, 1, 1, 1], "cut short");
    assert(lengths("\xc0\xaf\xe0\x80\x80\xf0\x80\x80\x80").length == 9, "overlong");
    assert(lengths("\xed\xa0\x80\xf4\x90\x80\x80").length == 7, "a surrogate and past U+10FFFF");
    assert(lengths("\ud7ff\ue000\U0010ffff") == [3, 3, 4]);

    size_t i;
    assert(nextChar("\xff中", i) == '\uFFFD' && i == 1);
    assert(nextChar("\xff中", i) == '中' && i == 4);

    string fine = "aé";
    assert(wellFormed(fine) is fine);
    assert(wellFormed("a\xffé\xe2\x80") == "a\uFFFDé\uFFFD\uFFFD");
    assert(wellFormed("\xffé", "?") == "?é");
    assert(startsNoCase("É\xff", "é") && startsNoCase("\xffé", "é") == false);

    // agrees with Phobos on what is valid
    foreach (uint n; 0 .. 1 << 16)
    {
        char[4] b = [cast(char)(n >> 8), cast(char) n, 0x80, 0x80];
        foreach (size_t len; 1 .. 5)
        {
            bool valid = true;
            try
            {
                validate(b[0 .. len]);
            }
            catch (UTFException e)
            {
                valid = false;
            }
            assert((wellFormed(b[0 .. len].idup, "") == b[0 .. len]) == valid);
        }
    }
}
