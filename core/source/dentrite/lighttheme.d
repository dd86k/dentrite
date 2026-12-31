/// Built-in light theme, put under the app's theme by `App.baseLook`.
///
/// Sets every color that is dark by default in a style struct or its `applyVariant`, and nothing else, so sizes
/// match the dark look.
module dentrite.lighttheme;

/// Theme file text of the light look: dark text on light backgrounds.
enum string lightTheme = `
[palette]
white = #ffffff
black = #000000
clear = #00000000
gray.50 = #f7f7f9
gray.100 = #f0f0f3
gray.150 = #e8e8ec
gray.200 = #dedee3
gray.250 = #d3d3d9
gray.300 = #c2c2ca
gray.400 = #8c8c96
gray.500 = #6a6a75
gray.600 = #52525c
gray.800 = #2a2a30
gray.900 = #17171a
blue.500 = #3b82f6
blue.600 = #2f6bd6
blue.700 = #2558b0
red.100 = #fbe4e5
red.200 = #f6d0d2
red.300 = #efbbbe
red.600 = #b4232a
amber.700 = #8f5a00
accent = blue.600
accent.hover = blue.500
accent.pressed = blue.700
focus = blue.500
tint.weak = fade(black, 5%)
tint = fade(black, 8%)
tint.strong = fade(black, 14%)

[window]
background = gray.100

[text]
color = gray.800
[text.muted]
color = gray.500
[text.strong]
color = gray.900
[text.monoMuted]
color = gray.500
[text.heading]
color = gray.600
[text.title]
color = gray.900
[text.accent]
color = blue.700
[text.changed]
color = amber.700
[text.error]
color = red.600
[text.warn]
color = amber.700

[button]
fill = gray.200
fillHover = gray.250
fillPressed = gray.300
fillDisabled = gray.150
text = gray.900
textDisabled = gray.400
focus = focus
[button.primary]
fill = accent
fillHover = accent.hover
fillPressed = accent.pressed
text = white
[button.danger]
fill = red.100
fillHover = red.200
fillPressed = red.300
text = red.600
[button.toolbar]
fill = clear
fillHover = tint
fillPressed = tint.strong
fillDisabled = clear

[checkbox]
box = white
boxHover = gray.100
border = gray.400
checked = accent
checkedHover = accent.hover
mark = white
boxDisabled = gray.150
text = gray.800
textDisabled = gray.400
focus = focus

[radio]
box = white
boxHover = gray.100
border = gray.400
checked = accent
checkedHover = accent.hover
dot = white
boxDisabled = gray.150
text = gray.800
textDisabled = gray.400
focus = focus

[link]
text = accent
textHover = accent.pressed
textPressed = gray.900
textDisabled = gray.400
focus = focus

[slider]
track = gray.250
fill = accent
thumb = white
thumbHover = gray.100
thumbBorder = gray.400
trackDisabled = gray.200
fillDisabled = gray.300
thumbDisabled = gray.150
focus = focus

[progress]
track = gray.250
fill = accent

[colorpicker]
border = fade(black, 25%)
knob = white
knobBorder = fade(black, 50%)
checkLight = white
checkDark = #cccccc
focus = focus

[tabs]
line = gray.250
tabHover = tint.weak
text = gray.500
textHover = gray.800
textActive = gray.900
textDisabled = gray.300
accent = accent
closeHover = tint.strong
focus = focus
track = tint.strong
progress = accent
drop = accent

[textbox]
fill = white
fillFocus = white
fillDisabled = gray.150
border = gray.300
borderFocus = focus
text = gray.900
textDisabled = gray.400
placeholder = gray.500
selection = #b3d1ff
caret = black

[textarea]
fill = white
fillFocus = white
fillDisabled = gray.150
border = gray.300
borderFocus = focus
text = gray.900
textDisabled = gray.400
placeholder = gray.500
selection = #b3d1ff
caret = black
gutter = gray.100
gutterText = gray.500
gutterCurrent = gray.800
keyword = #0000ff
type = #267f99
call = #795e26
str = #a31515
number = #09704b
comment = #007000
operator = gray.900
constant = #0068b5
directive = #af00db
attribute = #001080
error = #e51400
warning = #bf8803
info = #1a85ff
hint = gray.500

[span.code]
fill = tint
[span.codeBlock]
fill = tint.weak
[span.link]
text = accent
[span.marked]
fill = #ffd83d99

[handle]
fill = accent

[spinbox]
buttonHover = tint
buttonPressed = tint.strong

[combobox]
placeholder = gray.500

[list]
rowHover = tint.weak
rowSelected = fade(blue.500, 22%)
selectedBar = accent
focus = focus
drop = accent

[tree]
arrow = gray.500
arrowHover = gray.900
drop = accent

[table]
header = gray.100
headerHover = gray.200
headerText = gray.600
line = gray.250
arrow = gray.500
drop = accent
focus = focus

[panel.toolbar]
fill = gray.150
bottomLine = gray.250
[panel.status]
fill = gray.150
topLine = gray.250
[panel.header]
fill = gray.100
bottomLine = gray.200
[panel.pane]
fill = gray.50
[panel.popup]
fill = white
border = gray.300
shadow = fade(black, 20%)

[dialog]
fill = white
border = gray.300
title = gray.900
shadow = fade(black, 28%)

[tooltip]
fill = white
border = gray.300
text = gray.800
shadow = fade(black, 20%)

[menu]
text = gray.800
textDisabled = gray.400
keys = gray.500
highlight = accent
highlightText = white
separator = gray.200
[menu.danger]
fill = red.100
text = red.600
highlight = red.600

[menubar]
text = gray.800
hover = gray.200
open = gray.250

[scroll]
thumb = fade(black, 22%)
thumbHover = fade(black, 40%)

[separator]
color = gray.250

[divider]
line = gray.250
lineHover = accent
knob = accent
grip = white
focus = focus

[split]
scrim = fade(black, 25%)
drawer = gray.50
shadow = fade(black, 28%)

[island]
focus = focus

[dock]
background = gray.200
tabBar = gray.150
tabHover = gray.200
tabActive = gray.50
text = gray.500
textActive = gray.900
accent = accent
splitter = gray.200
splitterHover = accent
border = gray.250
window = gray.300
shadow = fade(black, 20%)
drop = fade(blue.500, 25%)
guide = fade(white, 94%)
guideBorder = gray.300
closeHover = tint.strong
track = tint.strong
progress = accent
`;

// Every color of the dark look has a light one, those a variant sets in code included, and no size changes.
unittest
{
    import dentrite.geom : Color;
    import dentrite.host : LibraryStyles;
    import dentrite.theme : Entry, Section, parseSections, resolve;
    import std.traits : FieldNameTuple;

    bool[string] set; // "button.danger/fill"
    foreach (ref const Section sec; parseSections(lightTheme, "lightTheme"))
    {
        foreach (ref const Entry e; sec.entries)
        {
            set[sec.name ~ "/" ~ e.key] = true;
        }
    }
    string[] missing;
    static foreach (T; LibraryStyles)
    {{
        T base = resolve!T(null, null, null, null);
        string[] variants;
        static if (is(T.Variants == enum))
        {
            variants = [__traits(allMembers, T.Variants)];
        }
        static foreach (string f; FieldNameTuple!T)
        {
            static if (is(typeof(__traits(getMember, base, f)) == Color))
            {
                if (__traits(getMember, base, f).a > 0 && (T.section ~ "/" ~ f in set) is null)
                {
                    missing ~= T.section ~ "/" ~ f;
                }
                foreach (string v; variants)
                {
                    T s = resolve!T(null, null, v, null);
                    string key = T.section ~ "." ~ v ~ "/" ~ f;
                    if (__traits(getMember, s, f) != __traits(getMember, base, f) && (key in set) is null)
                    {
                        missing ~= key;
                    }
                }
            }
            else
            {
                foreach (string v; [""] ~ variants)
                {
                    string key = T.section ~ (v.length > 0 ? "." ~ v : "") ~ "/" ~ f;
                    assert((key in set) is null, key ~ " is not a color");
                }
            }
        }
    }}
    assert(missing.length == 0, "no light color for " ~ missing[0]);
}
