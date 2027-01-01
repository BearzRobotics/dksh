# Terminal and UI

## term
- kind: group
- usage: term.NAME(...)
- summary: Talk to the terminal: write, read keys, colors and pictures.

The terminal is the window your script's text appears in. The term functions let a script write colored text, move the cursor (the blinking spot where text appears), read single key presses, take over the whole screen, and show pictures.

A script is sometimes run without a terminal, for example when its output is saved to a file or sent to another program (a pipe). term.level() tells you what is possible: "graphics", "screen" or "text". term.isTerminal() says whether a full screen can be used.

For ready-made menus, questions and boxes that work at every level, look at the ui functions (help ui).

### Example
```dksh
print("you have a ${term.level()} terminal\n")
```
```output
you have a text terminal
```

### Example: write in color when there is a terminal
```dksh
print("${term.style("done", {fg: "green"})}\n")
```
```output
done
```

## ui
- kind: group
- usage: ui.NAME(...)
- summary: Menus, questions, boxes and drawings that work on any terminal.

The ui functions give a script a user interface: ask a question, let the person pick from a list, show a progress bar, draw a box, or run a whole program with its own screen.

You write the script once. What the person sees depends on the terminal (its level):
    graphics, screen   drawn on the screen, with keys and mouse
    text               plain lines and questions, for a pipe or a very basic terminal

Common starting points:
    ui.menu       choose one thing from a list
    ui.confirm    ask yes or no
    ui.input      ask for a line of text
    ui.progress   show how far a job is
    ui.view       read a long text
    ui.run        a program that draws, reads keys and keeps time
Settings are given as a map (named values), such as {title: "Color"}. A misspelled setting stops the script with an error.

### Example
```dksh
ui.label({text: "Hello from ui"})
```
```output
Hello from ui
```

### Example: show progress of a job
```dksh
ui.progress({value: 0.25, label: "copy"})
```
```output
copy: 25%
```

## gfx
- kind: group
- usage: gfx.NAME(...)
- summary: Simple 3D and pixel pictures, shown on any terminal.

The gfx functions make pictures: you draw dots, lines, rectangles or 3D shapes, then show the result on the terminal. It works the way old DOS games did: the drawing is done by the shell itself, with no graphics card.

The words used here:
    pixel    one dot of a picture
    buffer   a picture being drawn, held in memory (gfx.buffer makes one)
    mesh     a 3D shape made of triangles, such as a cube (gfx.mesh, gfx.loadObj)
    scene    the list of shapes to draw, each with its place, turn, size and color
    camera   where you look from and what you look at

The usual steps:
    var b = gfx.buffer(160, 80)          make an empty picture
    var cube = gfx.mesh("cube")          make a shape
    gfx.render(b, [{mesh: cube, rotate: [0.5, 0.7, 0]}], {eye: [0, 1, 3]})
    gfx.show(b)                          put it on the terminal

A color is a number written 0xRRGGBB (two hex digits each of red, green and blue, so 0xff0000 is red), or a list [red, green, blue] with each from 0 to 255.

### Example
```dksh
var b = gfx.buffer(8, 4)
gfx.rect(b, 2, 0, 4, 4, 0xffffff)
print(gfx.text(b, {width: 8}))
```
```output
  @@@@  
  @@@@  
```

## gfx.buffer
- kind: function
- usage: gfx.buffer(width, height)
- summary: Make a new, black picture to draw on.

A buffer is a picture held in memory: a grid of dots (pixels). Draw on it with the other gfx functions and show it with gfx.show.

    width    pixels across, 1 to 4096
    height   pixels down, 1 to 4096 (16 million pixels at most in all)

You get a number that names the buffer. Keep it, and free it with gfx.free when done.

Pixels start black. x counts right and y down from (0, 0), the top left. Colors are 0xRRGGBB or [r, g, b]. A size out of range stops the script.

### Example
```dksh
var picture = gfx.buffer(4, 2)
var size = gfx.size(picture)
print("${size.width}x${size.height}\n")
```
```output
4x2
```

### Example: draw a 3D cube and show it
```dksh
var b = gfx.buffer(160, 80)
gfx.render(b, [{mesh: gfx.mesh("cube"), rotate: [0.5, 0.7, 0]}], {eye: [0, 1, 3]})
var level = gfx.show(b, {width: 24})
```

## gfx.free
- kind: function
- usage: gfx.free(buffer)
- summary: Give a buffer's memory back.

When you are finished with a picture, gfx.free releases the memory it uses. This matters in a script that keeps making new buffers, such as an animation.

    buffer   the number gfx.buffer gave you

Nothing comes back. After this the number no longer names your picture: using it stops the script with "no such buffer" (a later gfx.buffer may give the same number to a new picture).

### Example
```dksh
var frame = gfx.buffer(2, 2)
gfx.free(frame)
print("freed\n")
```
```output
freed
```

## gfx.size
- kind: function
- usage: gfx.size(buffer)
- summary: The buffer's width and height, in pixels.

Tells you how big a picture is, so you can place things relative to its edges.

    buffer   the number gfx.buffer gave you

What comes back is a map (a set of named values): read .width and .height from it.

### Example
```dksh
var b = gfx.buffer(8, 6)
var size = gfx.size(b)
print("${size.width} wide, ${size.height} high\n")
```
```output
8 wide, 6 high
```

### Example: find the middle of a picture
```dksh
var b = gfx.buffer(10, 4)
var size = gfx.size(b)
gfx.pixel(b, size.width / 2, size.height / 2, 0xffffff)
print("${gfx.get(b, 5, 2)}\n")
```
```output
16777215
```

## gfx.clear
- kind: function
- usage: gfx.clear(buffer, color = 0)
- summary: Fill a whole buffer with one color.

Paints every pixel the same color, to set a background or to start over before drawing the next frame.

    buffer   the number gfx.buffer gave you
    color    what to fill with (default black): 0xRRGGBB or [r, g, b]

It also forgets how far away things were drawn (the depths that gfx.render uses to hide what is behind), so the next 3D drawing starts fresh.

### Example
```dksh
var sky = gfx.buffer(2, 2)
gfx.clear(sky, 0x336699)
print("${gfx.get(sky, 1, 1)}\n")
```
```output
3368601
```

### Example: write the color as red, green and blue
```dksh
var b = gfx.buffer(2, 2)
gfx.clear(b, [51, 102, 153])
print("${gfx.get(b, 0, 0) == 0x336699}\n")
```
```output
true
```

## gfx.pixel
- kind: function
- usage: gfx.pixel(buffer, x, y, color)
- summary: Set one pixel; outside the buffer it does nothing.

Colors a single dot.

    buffer   the number gfx.buffer gave you
    x        how far from the left edge, starting at 0
    y        how far from the top edge, starting at 0
    color    0xRRGGBB or [r, g, b]

A place outside the picture is ignored without an error, so you do not need to check the edges yourself. Nothing comes back.

### Example
```dksh
var b = gfx.buffer(2, 2)
gfx.pixel(b, 1, 0, 0xff0000)
print("${gfx.get(b, 1, 0)}\n")
```
```output
16711680
```

### Example: draw a diagonal of dots
```dksh
var b = gfx.buffer(4, 4)
for (i in 0..4) {
	gfx.pixel(b, i, i, 0xffffff)
}
print(gfx.text(b, {width: 8}))
```

## gfx.get
- kind: function
- usage: gfx.get(buffer, x, y)
- summary: The color of one pixel.

Reads back the color of a dot, for example to see what a drawing did.

    buffer   the number gfx.buffer gave you
    x, y     the place, counted from 0 at the left and top

What comes back is the color as one number: 0xRRGGBB (black is 0, white is 16777215). Outside the picture it gives null, which means "no value".

### Example
```dksh
var b = gfx.buffer(2, 2)
print("${gfx.get(b, 0, 0)}\n")
```
```output
0
```

### Example: notice a place outside the picture
```dksh
var b = gfx.buffer(2, 2)
if (gfx.get(b, 9, 9) == null) {
	print("outside\n")
}
```
```output
outside
```

## gfx.line
- kind: function
- usage: gfx.line(buffer, x0, y0, x1, y1, color)
- summary: Draw a straight line.

Draws from one point to another.

    buffer   the number gfx.buffer gave you
    x0, y0   where the line starts (across, down)
    x1, y1   where it ends
    color    0xRRGGBB or [r, g, b]

The ends may lie outside the picture: the part that is inside is drawn and the rest is cut off (clipped). Nothing comes back.

### Example
```dksh
var b = gfx.buffer(4, 1)
gfx.line(b, 0, 0, 3, 0, 0xffffff)
print("${gfx.get(b, 3, 0)}\n")
```
```output
16777215
```

### Example: draw a cross
```dksh
var b = gfx.buffer(8, 8)
gfx.line(b, 0, 0, 7, 7, 0xffffff)
gfx.line(b, 7, 0, 0, 7, 0xffffff)
print(gfx.text(b, {width: 8}))
```

## gfx.rect
- kind: function
- usage: gfx.rect(buffer, x, y, width, height, color)
- summary: Fill a rectangle with a color.

Draws a solid rectangle.

    buffer   the number gfx.buffer gave you
    x, y     its top left corner
    width    how many pixels across
    height   how many pixels down
    color    0xRRGGBB or [r, g, b]

Any part outside the picture is cut off. A width or height of 0 or less draws nothing.

### Example
```dksh
var b = gfx.buffer(4, 4)
gfx.rect(b, 1, 1, 2, 2, 0xffffff)
print("${gfx.get(b, 2, 2)} ${gfx.get(b, 0, 0)}\n")
```
```output
16777215 0
```

### Example: see the shape as text
```dksh
var b = gfx.buffer(8, 4)
gfx.rect(b, 0, 0, 4, 4, 0xffffff)
print(gfx.text(b, {width: 8}))
```
```output
@@@@    
@@@@    
```

## gfx.mesh
- kind: function
- usage: gfx.mesh(kind, {segments: 24})
- summary: Make a ready-made 3D shape: cube, sphere, cone, cylinder, torus or plane.

A mesh is a 3D shape built from triangles. You make it once and put it in a scene for gfx.render.

    kind       which shape, as text: "cube", "sphere", "cone", "cylinder", "torus" (a ring like a doughnut) or "plane" (a flat floor)
    segments   optional, written {segments: 12}: how finely a round shape is cut, 3 to 256 (default 24). More is smoother and slower.

Every shape is about one unit across and sits centered on the origin, [0, 0, 0]. Move, turn and size it in the scene.

What comes back is a number that names the mesh. Many objects in a scene may share one. Free it with gfx.freeMesh.

A kind that is not in the list stops the script with an error.

### Example
```dksh
var ball = gfx.mesh("sphere")
var picture = gfx.buffer(16, 16)
gfx.render(picture, [{mesh: ball}], {eye: [0, 0, 2]})
print("${gfx.get(picture, 8, 8) != 0}\n")
```
```output
true
```

## gfx.loadObj
- kind: function
- usage: gfx.loadObj(path)
- summary: Load a 3D shape from a Wavefront OBJ file.

Reads a 3D model from a Wavefront OBJ file, which many 3D programs can save, and returns a number naming the mesh, to draw with gfx.render.

### Arguments
    path   the OBJ file to read

Textures and materials are ignored. The shape keeps its size: use scale in the scene if it is too big or small. A file that cannot be read, or has no usable face, stops the script.
More: man dksh-language.

### Example
```dksh
file.write("triangle.obj", "v 0 0 0\nv 1 0 0\nv 0 1 0\nf 1 2 3\n")
var shape = gfx.loadObj("triangle.obj")
print("loaded\n")
```
```output
loaded
```

### Example: say what went wrong with a bad file
```dksh
file.write("empty.obj", "just some text\n")
try {
	gfx.loadObj("empty.obj")
} catch (e) {
	print("could not load the model\n")
}
```
```output
could not load the model
```

## gfx.freeMesh
- kind: function
- usage: gfx.freeMesh(mesh)
- summary: Give a mesh's memory back.

Releases a 3D shape you no longer draw.

    mesh   the number gfx.mesh or gfx.loadObj gave you

Nothing comes back. Using that number afterwards stops the script with "no such mesh" (until a new shape takes the number).

### Example
```dksh
var cone = gfx.mesh("cone")
gfx.freeMesh(cone)
print("freed\n")
```
```output
freed
```

## gfx.render
- kind: function
- usage: gfx.render(buffer, scene, camera, options = {})
- summary: Draw 3D shapes into a buffer, as a camera sees them.

Draws 3D shapes as a flat picture in a buffer; gfx.show puts it on the terminal.

### Arguments
    buffer    where to draw, from gfx.buffer
    scene     a list of objects:  mesh (required), at [x, y, z],
              rotate (radians), scale, color 0xRRGGBB
    camera    eye [x, y, z] (required), target, fov (degrees), up
    options   mode "wire", "flat" or "gouraud" (default); light; cull; clear

x goes right, y up; a camera at [0, 0, 3] looks at the middle.

More: man dksh-language.

### Example
```dksh
var picture = gfx.buffer(16, 16)
var cube = gfx.mesh("cube")
gfx.render(picture, [{mesh: cube, color: 0xff0000}], {eye: [0, 0, 3]}, {mode: "flat"})
print("${gfx.get(picture, 8, 8) != 0} ${gfx.get(picture, 0, 0)}\n")
```
```output
true 0
```

## gfx.checksum
- kind: function
- usage: gfx.checksum(buffer)
- summary: A number that stands for the exact pixels of a buffer.

Two buffers with the same pixels give the same number. Use it to test a drawing: compare with a number you got from a picture you know is right, instead of checking every dot.

    buffer   the number gfx.buffer gave you

What comes back is one large whole number. A different number means at least one pixel differs. A new buffer and one cleared to black are counted as different, because a pixel never drawn on is also see-through.

### Example
```dksh
var a = gfx.buffer(4, 4)
var b = gfx.buffer(4, 4)
print("${gfx.checksum(a) == gfx.checksum(b)}\n")
```
```output
true
```

### Example: spot a single changed pixel
```dksh
var a = gfx.buffer(4, 4)
var b = gfx.buffer(4, 4)
gfx.pixel(b, 1, 1, 0xffffff)
print("${gfx.checksum(a) == gfx.checksum(b)}\n")
```
```output
false
```

## gfx.bytes
- kind: function
- usage: gfx.bytes(buffer)
- summary: The raw pixel data of a buffer.

Gives the picture as bytes, to send to the terminal with term.image or to keep in a file.

    buffer   the number gfx.buffer gave you

Four bytes per pixel: red, green, blue, alpha (how solid), row by row from the top (called RGBA). A 2 by 2 picture is 16 bytes. A pixel never drawn on has alpha 0 (see-through).

### Example
```dksh
var b = gfx.buffer(2, 2)
print("${len(gfx.bytes(b))}\n")
```
```output
16
```

### Example: send the pixels to a terminal that can show pictures
```dksh
var b = gfx.buffer(32, 32)
gfx.clear(b, 0x336699)
if (term.hasGraphics()) {
	term.image(gfx.bytes(b), {format: "rgba", width: 32, height: 32})
} else {
	print("this terminal cannot show pictures\n")
}
```
```output
this terminal cannot show pictures
```

## gfx.text
- kind: function
- usage: gfx.text(buffer, {width: 72})
- summary: Turn a buffer into text characters, dark to light.

Draws the picture with ordinary characters: a space for black, then . : - = + * # % and @ for the brightest. It works anywhere, including in a file or a pipe (output sent to another program).

    buffer   the number gfx.buffer gave you
    width    optional, written {width: 40}: how many characters wide, 1 to 500 (default 72)

A character is about twice as tall as it is wide, so fewer rows than columns are used and the picture keeps its shape.
What comes back is a string with one line per row, each ending in a newline. Nothing is written until you print it.

### Example
```dksh
var b = gfx.buffer(8, 4)
gfx.clear(b, 0xffffff)
print(gfx.text(b, {width: 4}))
```
```output
@@@@
```

### Example: show shades from dark to light
```dksh
var b = gfx.buffer(8, 2)
for (i in 0..8) {
	gfx.rect(b, i, 0, 1, 2, [i * 36, i * 36, i * 36])
}
print(gfx.text(b, {width: 8}))
```

## gfx.blocks
- kind: function
- usage: gfx.blocks(buffer, {width})
- summary: Turn a buffer into colored half-block characters.

Draws the picture in full color using a character that is half filled, so each character cell shows two pixels, one above the other.

    buffer   the number gfx.buffer gave you
    width    optional, written {width: 40}: how many cells wide, 1 to 500 (default the buffer's width, at most 200)

What comes back is a string. It contains escape sequences (special codes that tell a terminal which color to use), so it is meant for a terminal that shows true color, not for a file. Most scripts use gfx.show, which picks this for you when it fits.

### Example
```dksh
var b = gfx.buffer(2, 2)
gfx.clear(b, 0xff0000)
var colored = gfx.blocks(b, {width: 2})
if (term.isTerminal()) {
	print(colored)
} else {
	print("not a terminal, nothing colored to show\n")
}
```
```output
not a terminal, nothing colored to show
```

## gfx.show
- kind: function
- usage: gfx.show(buffer, {width})
- summary: Put the picture on the terminal in the best way it can, and say which way.

Shows a drawing in the best way the terminal can, and returns which it used:
    "graphics"   real pixels (Kitty graphics)
    "screen"     colored half blocks
    "text"       characters (also in a pipe or file)

    gfx.show(buffer, {width: 40})

### Arguments
    buffer   the drawing, from gfx.buffer

The width (1 to 500 character cells) is optional.
More: man dksh-language.

### Example
```dksh
var b = gfx.buffer(8, 4)
gfx.clear(b, 0xffffff)
var level = gfx.show(b, {width: 4})
print("${level}\n")
```
```output
@@@@
text
```

## term.readPassword
- kind: function
- usage: term.readPassword(prompt = "")
- summary: Ask for a line and do not show what is typed.

Use it for passwords and other secrets: the characters typed do not appear on the screen.

    prompt   optional text written before the person types, such as "Password: " (default none). The prompt goes to standard error, the channel for messages, so it is not mixed into the script's output.

What comes back is the text typed, without the Enter. When there is nothing to read (the input has ended) it gives null, which means "no value".

### Example
```dksh
var secret = term.readPassword("Password: ")
if (secret == null) {
	print("no password given\n")
}
```
```output
no password given
```

### Example: use a default when nothing was typed
```dksh
var key = term.readPassword("API key: ") orelse "none"
print("key length: ${len(key)}\n")
```
```output
key length: 4
```

## term.expandPrompt
- kind: function
- usage: term.expandPrompt(template)
- summary: What the shell prompt would show for a template.

Turns a prompt template, written with short codes as in PS1, into the text it stands for. Handy in a prompt() function of your own.

    template   the text with codes. Write it in single quotes so the codes are not read as string escapes.

Some codes:
    \u   your user name
    \h   the computer's name
    \w   the current folder (your home folder is written ~)
    \W   just the last part of the current folder
    \$   # for the administrator (root), otherwise $
    \n   a new line
    \t   the time
Nothing is printed until you print the result.

The same backslash codes as PS1 work: see the PROMPT section of man dksh.

### Example
```dksh
env.USER = "ann"
print("${term.expandPrompt('hello \u')}\n")
```
```output
hello ann
```

## term.isTerminal
- kind: function
- usage: term.isTerminal()
- summary: Whether a full screen can be used here.

Check this before doing anything that needs a person at a keyboard, such as term.screen or a full-screen menu.

It takes no arguments and gives true or false. It is true when the script reads its input from a terminal and writes its output to one (standard input and standard output), and the script is not running in the background.

### Example
```dksh
print("${term.isTerminal()}\n")
```
```output
false
```

### Example: do something else when no one is there
```dksh
if (term.isTerminal()) {
	term.write("press any key\n")
	term.readKey()
} else {
	print("no terminal: carrying on\n")
}
```
```output
no terminal: carrying on
```

## term.size
- kind: function
- usage: term.size()
- summary: How big the terminal window is.

How big the terminal window is, to fit text to it. It returns a map:
    columns, rows     characters across and lines
    width, height     size in pixels, 0 when unknown

Without a terminal it uses COLUMNS and LINES, or 80 by 24.
More: man dksh-language.

### Example
```dksh
var size = term.size()
print("${size.columns > 0}\n")
```
```output
true
```

### Example: draw a line across the whole window
```dksh
env.COLUMNS = "20"
var line = ""
for (i in 0..term.size().columns) {
	line += "-"
}
print("${line}\n")
```
```output
--------------------
```

## term.write
- kind: function
- usage: term.write(text, style = {})
- summary: Write text that cannot mess up the terminal.

Like print, but safe for text you did not write yourself: control characters that could change the terminal are shown as �. Only colors and styles pass through. No newline is added.

    text    what to write
    style   optional map: fg, bg (red, green, ... or 0 to 255),
            bold, dim, underline, reverse

Styles are only used on a terminal; NO_COLOR drops all of them, bold and the rest too.

More: man dksh-terminal.

The text may be a number: term.write(5) writes 5.

### Example
```dksh
term.write("Saved.\n", {fg: "green", bold: true})
```
```output
Saved.
```

### Example: show a file name safely
```dksh
var name = "notes\e[2J.txt"
term.write("${name}\n")
```
```output
notes�[2J.txt
```

## color
- kind: topic
- summary: Coloring text: names, codes and reset.
- aliases: colors, colour, ansi

Two ways to color what a script prints: term.style, which names the color, and escape sequences, which you write yourself.

1. term.style
    var red = {fg: "red", bold: true}
    print(term.style("failed", red), "\n")

    It resets the color for you, stops on a misspelled name, and adds no codes when output is not a terminal, TERM is dumb or NO_COLOR is set. See `help term.style`.

2. Escape sequences
    print("\e[31mred\e[0m normal\n")

    \e[     starts the sequence
    31      the code; several are joined by ; as in 1;31
    m       ends it
    \e[0m   resets. Without it the color stays on, at your prompt too.

    \e, \033 and \x1b are the same character. Use double quotes: in single quotes they stay as written.

NO_COLOR
    A user sets NO_COLOR (to anything but empty) to ask for no color. term.style does that for you. With escape sequences it is your job: dksh sends what you write, into files too. Check it yourself:

    var red = ""
    var reset = ""
    if ((env.NO_COLOR orelse "") == "") {
        red = "\e[31m"
        reset = "\e[0m"
    }
    print("${red}failed${reset}\n")

Colors
              text   bright text   background   bright background
    black      30        90            40              100
    red        31        91            41              101
    green      32        92            42              102
    yellow     33        93            43              103
    blue       34        94            44              104
    magenta    35        95            45              105
    cyan       36        96            46              106
    white      37        97            47              107

Styles
              on    off
    bold       1     22
    dim        2     22
    underline  4     24
    reverse    7     27

Reset
    0     everything
    39    text color only
    49    background only

More colors (if the terminal has them)
    38;5;N        text color N, 0 to 255
    48;5;N        background N
    38;2;R;G;B    text in red, green, blue, each 0 to 255
    48;2;R;G;B    background in red, green, blue

In the prompt
    Wrap each sequence in \[ and \] so that the line editor does not count it as text:
    env.PS1 = '\[\e[32m\]\u\[\e[0m\] \$ '

The colors dksh itself uses
    DKSH_COLORS takes the codes without \e[ and m:
    env.DKSH_COLORS = "+keyword=94:string=33"

The names for DKSH_COLORS, with the usual code
    command     32     a word that names something to run
    stage       35     a stage after |>
    missing     31     a command word that names nothing
    keyword     94     if, for, fn and so on
    string      33     quoted text
    variable    36     $variables
    comment     90     comments
    suggestion  90     the history suggestion after the cursor
    error       1;31   "error" in messages
    warning     1;33   "warning" in messages
    location    1;34   the place a message points to
    heading     1;32   table headings and row numbers
    directory   1;34   folder names
    link        36     link names
    size        36     sizes in tables
    date        33     times in tables
    border      90     the lines of a table's box

The /etc/issue names such as \e{red} are not understood.

### Example
```dksh
var bad = {fg: "bright-red", bold: true}
var word = term.style("failed", bad)
print("copy ${word}\n")
```
```output
copy failed
```

## term.style
- kind: function
- usage: term.style(text, style)
- summary: Wrap text in colors and styles.

Gives you the text back with color codes around it. Print it, or put it inside a string.

### Arguments
    text    the words to color
    style   a map of the settings you want; leave out the rest

Settings
    fg          color of the text
    bg          color behind the text
    bold        true for heavier letters
    dim         true for fainter letters
    underline   true to draw a line under
    reverse     true to swap the text and background colors

Colors
    black   red       green   yellow
    blue    magenta   cyan    white

    Put bright- in front for the lighter one: "bright-blue".
    Or give a number from 0 to 255: {fg: 208} is orange.

NO_COLOR
    term.style respects it. When NO_COLOR is set to anything but empty, you get plain text: no color, bold or underline.

Other times you get plain text
    When output is not a terminal, or TERM is dumb. A file you redirect into stays clean.

A misspelled setting or color stops the script.

### Example
```dksh
var warn = {fg: "bright-yellow", bold: true}
var word = term.style("careful", warn)
print("be ${word} here\n")
```
```output
be careful here
```

## term.moveTo
- kind: function
- usage: term.moveTo(column, row)
- summary: Put the cursor somewhere on the screen.

The cursor is the spot where the next text appears. Moving it lets you write over a place or lay out a screen.

    column   how far from the left edge, starting at 0
    row      how far from the top, starting at 0

So (0, 0) is the top left corner. Both must be whole numbers. It does nothing unless standard output is a terminal. Nothing comes back.

### Example
```dksh
term.moveTo(0, 0)
print("top left\n")
```
```output
top left
```

## term.bind
- kind: function
- usage: term.bind(key, as)
- summary: Make a key of the line editor do what another key does.

    key   the key to change, such as "ctrl-o" or "alt-j"
    as    the key whose work it does now, such as "ctrl-k", or "none" for no work

A key is written ctrl-LETTER, alt-KEY (alt-enter, alt-f), up, down, left, right, home, end, delete, backspace, tab, shift-tab, ctrl-left or ctrl-right. The work of `as` is the one it has without any binding, so there is no table of actions to learn: the list of keys is under "Editing keys" in `man dksh`. Enter, Ctrl-C, Ctrl-D, Ctrl-Z and Ctrl-J cannot be changed.

Put it in dkshrc.dksh to keep it; term.unbind undoes it, term.bindings lists them. The same can be written in config.toml, under [keys]: "ctrl-o" = "ctrl-k". Nothing comes back.

Letters after ctrl- may be either case. escape and the function keys (f5) cannot be bound.

### Example
```dksh
term.bind("ctrl-o", "ctrl-k")
print(term.bindings(), "\n")
```
```output
{ctrl-o: "ctrl-k"} 
```

## term.unbind
- kind: function
- usage: term.unbind(key)
- summary: Give a key of the line editor its own work back.

    key   a key as term.bind writes it

True when the key had been bound, false when it had not.

### Example
```dksh
term.bind("alt-j", "ctrl-u")
print(term.unbind("alt-j"), term.unbind("alt-j"), "\n")
```
```output
true false 
```

## term.bindings
- kind: function
- usage: term.bindings()
- summary: The keys of the line editor that have been changed.

A map of each key to the key whose work it does, such as {ctrl-o: "ctrl-k"}. Empty when nothing was changed.

### Example
```dksh
print(term.bindings(), "\n")
```
```output
{} 
```

## term.clear
- kind: function
- usage: term.clear()
- summary: Empty the screen.

Wipes what is on the terminal. It takes no arguments and gives nothing back. It does nothing unless standard output is a terminal, so a log file is not spoiled.

### Example
```dksh
term.clear()
print("fresh start\n")
```
```output
fresh start
```

## term.cursor
- kind: function
- usage: term.cursor(visible)
- summary: Show or hide the blinking cursor.

    visible   true shows the cursor, false hides it

A full screen (term.screen) starts with the cursor hidden. Show it when the person is typing, for example. You can only hide it inside term.screen, so that it always comes back when the screen closes; outside, false does nothing. Nothing comes back.

### Example
```dksh
term.cursor(true)
print("ready\n")
```
```output
ready
```

## term.screen
- kind: function
- usage: term.screen(fn)
- summary: Run a function with the whole terminal, then put the terminal back.

For programs that draw their own screen, such as a menu or game. fn (no arguments) runs on an empty second screen, with the cursor hidden and keys read one at a time, not shown. What fn returns comes back.

### Arguments
    fn   the function that draws; it takes no arguments

It needs a terminal, else it stops the script, so check term.isTerminal().

The terminal is put back when fn returns or fails, on exit, Ctrl-C, SIGTERM or SIGHUP. After Ctrl-Z it is set up again, and term.readKey gives "resize". A forced kill (SIGKILL) cannot be caught: type reset to repair the terminal.

More: man dksh-terminal.

### Example
```dksh
if (term.isTerminal()) {
	term.screen(fn() {
		term.write("press a key")
		term.readKey()
	})
}
print("back\n")
```
```output
back
```

## term.readKey
- kind: function
- usage: term.readKey(seconds = null, settings = {})
- summary: Wait for one key press and give its name.

Reads one key without waiting for Enter.

    term.readKey(seconds, {ctrlC: true})

### Arguments
    seconds    how long to wait (default for ever)
    settings   optional map: {ctrlC: true} gives Ctrl-C as a key

Both are optional; without seconds it waits forever. It returns a character, or a name such as enter, escape, up or ctrl-a; also "resize", "eof", a map for a mouse report, or null (time ran out, or no terminal).

Ctrl-C ends the script unless ctrlC is true; then it is the key "ctrl-c".
More: man dksh-terminal.

### Example
```dksh
var key = term.readKey(0)
print("${key orelse "no key"}\n")
```
```output
no key
```

## term.readBytes
- kind: function
- usage: term.readBytes(seconds = null, settings = {})
- summary: Wait for typing and give exactly what the terminal sent.

For programs that pass keys on to another program, such as a terminal inside your own screen (see pty). Most scripts want term.readKey, which gives key names.

    seconds    optional: how long to wait. Without it, wait for as long as it takes.
    settings   optional map:
                 ctrlC   true gives Ctrl-C as the byte 3 instead of ending the script

What comes back is one string of bytes: a letter is its own bytes, an arrow key is its escape sequence (a short code starting with the Esc byte), and whatever arrived at the same moment (up to 4096 bytes) comes together. It gives null when the time runs out, when there is no terminal, and when the input has ended.

### Example
```dksh
var bytes = term.readBytes(0)
print("${bytes == null}\n")
```
```output
true
```

## term.writeRaw
- kind: function
- usage: term.writeRaw(bytes)
- summary: Write bytes to the terminal exactly as given. Unsafe for untrusted text.

Nothing is removed, replaced or added: escape sequences (codes that move the cursor, change colors, clear the screen) take effect. Give it only text you trust or have filtered. term.write is the safe choice.

### Arguments
    bytes   the string to send to the terminal, unchanged

It writes at once, so the order of your print and term calls is the order on the screen.

It does not check for a terminal: ask term.isTerminal() when that matters.

### Example
```dksh
term.writeRaw("abc\n")
```
```output
abc
```

### Example: make text bold with your own code, only on a terminal
```dksh
var note = "careful"
if (term.isTerminal()) {
	term.writeRaw("\e[1m${note}\e[0m\n")
} else {
	print("${note}\n")
}
```
```output
careful
```

## term.level
- kind: function
- usage: term.level()
- summary: What the terminal can do: "graphics", "screen" or "text".

Says what the terminal can do:
    "graphics"   pictures and full screens
    "screen"     full screens (term.screen, ui functions)
    "text"       plain lines: no terminal, TERM=dumb, or DKSH_TERM_LEVEL=text

Setting DKSH_TERM_LEVEL to screen or text lowers the level.
More: man dksh-terminal.

### Example
```dksh
if (term.level() == "text") {
	print("plain lines\n")
} else {
	term.screen(fn() {
		ui.view("a full screen")
	})
}
```
```output
plain lines
```

## term.info
- kind: function
- usage: term.info()
- summary: What dksh knows about your terminal, and where it found it.

Use it when a terminal is drawn wrongly, to check that the right description is being used.

It takes no arguments. What comes back is a map:
    name     the value of TERM, the terminal type
    source   the file the description was read from, or "built-in" when there is none for TERM and the usual codes are used
    colors   how many colors the description gives (0 when unknown)
    caps     the codes dksh draws with, listed by their terminfo names (clear, cup, smcup, setaf, kcuu1, ...), as the description holds them, with the % parameters not yet filled in

### Example
```dksh
env.TERM = "no-such-terminal"
var info = term.info()
print("${info.name}: ${info.source}\n")
```
```output
no-such-terminal: built-in
```

## term.hasGraphics
- kind: function
- usage: term.hasGraphics()
- summary: Whether the terminal can show pictures.

Check it before using term.image and friends: without picture support they stop the script.

True means the terminal speaks Kitty graphics. Without a terminal it is false. Inside tmux it needs the setting
    set -g allow-passthrough on
GNU screen is not supported.

More: man dksh-terminal.

### Example
```dksh
if (!term.hasGraphics()) {
	print("text only\n")
}
```
```output
text only
```

### Example: show a picture or a word instead
```dksh
if (term.hasGraphics()) {
	term.image(file.read("logo.png"), {rows: 8})
} else {
	print("MyProgram\n")
}
```
```output
MyProgram
```

## term.image
- kind: function
- usage: term.image(data, settings = {})
- summary: Send a picture to the terminal, show it, and give its number.

Show a picture on a terminal that supports Kitty graphics. Test with term.hasGraphics() first; without support this stops the script.

    data       the bytes of a PNG file, such as file.read("logo.png")
    settings   optional map

Common settings:
    columns, rows     size on screen in character cells
    format            "rgb" or "rgba" for raw pixels, with width and height in pixels
    show              false only sends it, to place later
You get the picture's id, a number for term.placeImage and term.deleteImage. Pictures sent inside term.screen are removed when it ends.

More settings (id, number, medium, crop, z and others): man dksh-terminal.

### Example
```dksh
if (term.hasGraphics()) {
	term.image(file.read("logo.png"), {columns: 20})
}
print("done\n")
```
```output
done
```

## term.placeImage
- kind: function
- usage: term.placeImage(image, settings = {})
- summary: Show a picture that was already sent.

Shows again a picture that was sent with term.image, without sending it again.

    image      the id term.image gave, or {number: n}
    settings   optional:
        columns, rows   size in character cells
        crop            {x, y, width, height} in pixels
        z               layer; negative is behind the text
        cellX, cellY    pixel offset into the first cell
        keepCursor      true: leave the cursor where it was
        placement       a number; using it again moves the picture
        virtual         true: shown by term.placeholder instead
        relative        put it next to another placement
        check           as for term.image

It needs a terminal with picture support (term.hasGraphics()). Ghostty ignores relative.
More: man dksh-terminal.

### Example
```dksh
if (term.hasGraphics()) {
	var logo = term.image(file.read("logo.png"), {show: false})
	term.placeImage(logo, {columns: 10})
}
print("done\n")
```
```output
done
```

## term.deleteImage
- kind: function
- usage: term.deleteImage(image)
- summary: Remove one picture.

Takes a picture off the screen and frees it in the terminal.

    image   the id term.image gave, or {number: n}

Nothing comes back. It needs a terminal with picture support (term.hasGraphics()). To remove several, or only some showings, use term.deleteImages.

### Example
```dksh
if (term.hasGraphics()) {
	var logo = term.image(file.read("logo.png"))
	term.deleteImage(logo)
}
print("done\n")
```
```output
done
```

## term.deleteImages
- kind: function
- usage: term.deleteImages(what = null)
- summary: Remove pictures: all the ones this shell sent, or the ones you name.

With no argument, removes the pictures this shell sent. It is safe anywhere.

### Arguments
    what   a map naming which pictures (default the ones this shell sent)

With a map naming ONE thing, it may also remove other programs' pictures:
    {all: true}      everything on screen
    {image: id}      one picture
    {row: n}         a row
Others: cursor, cell, column, z, idRange, frames. Add keep: true to keep the picture for term.placeImage.

Naming one needs picture support. Ghostty may remove more than named for cursor, cell and idRange.
More: man dksh-terminal.

### Example
```dksh
term.deleteImages()
print("done\n")
```
```output
done
```

## term.placeholder
- kind: function
- usage: term.placeholder(id, {columns, rows, placement, x, y})
- summary: Print the text cells that display a picture placed this way.

Instead of drawing a picture at a spot, this writes special characters that the terminal replaces with the picture. Because they are ordinary text, the picture scrolls and moves with them, and it works under tmux.

First send the picture with virtual: true and the columns and rows it should fill, then call this with the same columns and rows.

    id        the id term.image gave
    settings  a map:
        columns, rows   how many cells wide and tall (required)
        placement       the placement number, if you gave one
        x, y            where to draw, counted from 0 (give both or neither)

With x and y the cells are drawn there, otherwise at the cursor, one line per row. Nothing comes back. It needs a terminal with picture support.

### Example
```dksh
if (term.hasGraphics()) {
	var logo = term.image(file.read("logo.png"), {virtual: true, columns: 4, rows: 2})
	term.placeholder(logo, {columns: 4, rows: 2})
}
print("done\n")
```
```output
done
```

## term.addFrame
- kind: function
- usage: term.addFrame(image, data, settings = {})
- summary: Add a frame to a picture so it can be animated.

The picture you sent with term.image is frame 1; this adds more. Start it with term.animate.

    image      the id term.image gave
    data       the new frame's picture data
    settings   as for term.image, plus:
        x, y, base, edit    where it goes, which frame it uses
        gap                 milliseconds shown; negative skips it
        replace, background, check

Ghostty has no animation and ignores this without an error.

More: man dksh-terminal.

### Example
```dksh
if (term.hasGraphics()) {
	var logo = term.image(file.read("logo.png"))
	term.addFrame(logo, file.read("logo2.png"), {gap: 200})
}
print("done\n")
```
```output
done
```

## term.animate
- kind: function
- usage: term.animate(image, {state, current, frame, gap, loops, check})
- summary: Start, stop or step through an animation.

Control a picture that has frames (see term.addFrame).

    image      the id term.image gave, or {number: n}
    settings   a map:
        state     "run", "stop" or "loading" (run, awaiting more frames)
        current   show this frame number
        frame     with gap, sets that frame's time
        gap       frame time in milliseconds
        loops     1 is for ever; n means play n - 1 times

It needs picture support. The Ghostty terminal has no animation and ignores this without an error. For animation everywhere, use ui.animation.

### Example
```dksh
if (term.hasGraphics()) {
	var logo = term.image(file.read("logo.png"))
	term.addFrame(logo, file.read("logo2.png"), {gap: 200})
	term.animate(logo, {state: "run", loops: 1})
}
print("done\n")
```
```output
done
```

## term.composeFrames
- kind: function
- usage: term.composeFrames(image, from, to, settings = {})
- summary: Copy part of one animation frame onto another.

Lets you build a frame from pieces of earlier ones, without sending the data again.

    image      the id term.image gave, or {number: n}
    from       the frame number to copy from (the first frame is 1)
    to         the frame number to copy onto
    settings   optional map:
        width, height     the size of the area to copy
        sourceX, sourceY  where to copy from
        x, y              where to put it
        replace           true: no blending
        check             as for term.image

Nothing comes back. It needs a terminal with picture support. Ghostty has no animation and ignores this without an error.

### Example
```dksh
if (term.hasGraphics()) {
	var logo = term.image(file.read("logo.png"))
	term.addFrame(logo, file.read("logo2.png"))
	term.composeFrames(logo, 2, 1, {width: 8, height: 8})
}
print("done\n")
```
```output
done
```

## ui.box
- kind: function
- usage: ui.box(settings)
- summary: Draw a frame with an optional title.

Draws a rectangle of line characters, to group things. The inside is emptied.

### Arguments
    settings   a map, see below

    settings:
        x, y            top left corner, counted from 0 (default 0, 0)
        width, height   in cells (default: to the screen edges)
        title           written in the top edge
        fg, bg          a color name such as red or bright-blue, or 0-255
        bold, dim, underline, reverse    true turns the style on

A box under 2 cells wide or high is not drawn. Without a screen only the title is written, as -- title --.

On a terminal, outside term.screen and ui.run, it draws at the x and y you give, over what is there, not at the cursor.

### Example
```dksh
ui.box({width: 20, height: 3, title: "Files"})
```
```output
-- Files --
```

## ui.label
- kind: function
- usage: ui.label(settings)
- summary: Draw one line of text.

    settings   a map:
        text            what to write; if too long it is cut and ends with an ellipsis (...)
        align           "left" (default), "center" or "right" within the width
        x, y            the top left corner, in character cells counted from 0 (default 0, 0)
        width, height   the size in cells (default: width to the right edge, height 1)
        fg, bg          text and background color: black, red, green, yellow, blue, magenta, cyan, white, the same with bright- in front, or 0 to 255
        bold, dim, underline, reverse    true turns the style on

At the text level the text is written as a line. Nothing comes back.

On a terminal, outside term.screen and ui.run, it draws at the x and y you give (the top left by default), over what is there, not at the cursor. Without a terminal it writes the text whole, never cut.

### Example
```dksh
ui.label({text: "Hello"})
```
```output
Hello
```

### Example: center a heading
```dksh
ui.label({width: 20, text: "Report", align: "center", bold: true})
```
```output
Report
```

## ui.text
- kind: function
- usage: ui.text(settings)
- summary: Draw a long piece of text that wraps and can scroll.

Shows long text that wraps and can scroll, in an area of the screen.

    ui.text({text: "...", width: 40, height: 4})

### Arguments
    settings   a map, see below

Other settings: scroll (first line), wrap, styled (keep colors), find (highlight matches), line, select, x, y, fg, bg, bold, dim, underline, reverse.

select is {x1, y1, x2, y2}, two screen cells (such as the x and y of mouse events): the text between them is shown in reverse video and comes back as selection, as you wrote it (without the breaks that wrapping adds).

It returns a map: scroll (pass it back next time), lines, rows, line, hits, matches and, with select, selection. At the text level the whole text is written.
More: man dksh-terminal.

### Example
```dksh
var shown = ui.text({text: "milk\nbread", width: 20, height: 2})
print("${shown.lines} lines\n")
```
```output
milk
bread
2 lines
```

## ui.list
- kind: function
- usage: ui.list(settings)
- summary: Draw a list with one item marked.

Draws a list with one item marked. Your program reads the keys and changes the selection; for a ready-made chooser use ui.menu.

### Arguments
    settings   a map, see below

    items, selected (0 is first), scroll, focused
    x, y, width, height    place and size in cells
    fg, bg, bold, dim, underline, reverse

It returns {selected, scroll}, scrolled so the selection shows; pass scroll to the next call.

More: man dksh-terminal.

### Example
```dksh
var shown = ui.list({items: ["apple", "pear", "plum"], selected: 1})
```
```output
  apple
> pear
  plum
```

## ui.status
- kind: function
- usage: ui.status(text, settings = {})
- summary: Draw a bar across the bottom line.

A status bar, often used to show which keys do what.

    text       what to write
    settings   optional map:
        y               another row instead of the bottom one (counted from 0)
        fg, bg          text and background color: black, red, green, yellow, blue, magenta, cyan, white, the same with bright- in front, or 0 to 255
        bold, dim, underline, reverse    true turns the style on

The bar is shown in reverse video (colors swapped) unless you give a style. At the text level the text is written as a line. Nothing comes back.

### Example
```dksh
ui.status("q quit   r reload")
```
```output
q quit   r reload
```

## ui.progress
- kind: function
- usage: ui.progress(settings)
- summary: Show how far a job has come.

Draw a bar that fills up. Call it again and again as the work goes on.

    settings   a map:
        value           0 is nothing done, 1 is finished
        label           written before the bar
        x, y            top left corner in cells (default 0, 0)
        width, height   size in cells
        fg, bg          text and background color
        bold, dim, underline, reverse    true turns it on
Outside a full screen (without x or y) it is one line that updates in place. At the plain text level a line like job: 40% is written about every tenth of the way.

More: man dksh-terminal.

### Example
```dksh
ui.progress({value: 0.5, label: "copy", width: 40})
```
```output
copy: 50%
```

## term.mouse
- kind: function
- usage: term.mouse(mode)
- summary: Ask the terminal to report mouse clicks and movement.

After this, term.readKey also reports the mouse. Use it only inside term.screen or ui.run; elsewhere it is an error.

    mode   true or "drag": presses, releases, drags
           "motion": every movement too
           false: stop
It gives back false for a terminal that cannot report the mouse, so keep a way to use your program with the keyboard.

A report is a map {type: "mouse", action, button, x, y, mods}:
    action   press, release, drag, move, or wheel-up/down/left/right
    button   left, middle, right or none
    x, y     the cell, counted from 0
    mods     keys held: shift, alt, ctrl
Keys are still strings: test type(key) == "map".

More: man dksh-terminal.

### Example
```dksh
try {
	term.mouse(true)
} catch (e) {
	print("${e.message}\n")
}
```
```output
term.mouse needs a screen: call it inside term.screen or ui.run
```

## ui.hit
- kind: function
- usage: ui.hit(rect, x, y)
- summary: Is this cell inside this area?

Use it with a mouse report to find what was clicked.

    rect   an area {x, y, width, height} in cells; null is the whole screen
    x, y   the cell, such as the x and y of a mouse event

What comes back is true or false.

### Example
```dksh
var button = {x: 2, y: 1, width: 4, height: 1}
print("${ui.hit(button, 3, 1)}\n")
```
```output
true
```

### Example: compare two places
```dksh
var box = {x: 2, y: 1, width: 4, height: 3}
print("${ui.hit(box, 3, 2)} ${ui.hit(box, 6, 2)}\n")
```
```output
true false
```

## ui.rowAt
- kind: function
- usage: ui.rowAt(rect, scroll, x, y)
- summary: Which item of a list is under a cell.

For turning a mouse click on a list into the item clicked.

    rect     the area where the list is drawn
    scroll   the first item shown (ui.list gives it back as scroll)
    x, y     the cell clicked

What comes back is the item's position counted from 0, or null when the cell is outside the area. Check that the item exists: clicking below the last item still gives a number.

### Example
```dksh
var items = ["apple", "pear", "plum"]
var area = {x: 0, y: 2, width: 10, height: 5}
var row = ui.rowAt(area, 0, 4, 3)
print("${items[row]}\n")
```
```output
pear
```

### Example: a scrolled list, and a click outside
```dksh
var area = {x: 0, y: 2, width: 10, height: 5}
print("${ui.rowAt(area, 10, 4, 4)} ${ui.rowAt(area, 10, 4, 9)}\n")
```
```output
12 null
```

## ui.clicks
- kind: function
- usage: ui.clicks(settings = {})
- summary: Count clicks in a row, to notice a double click.

    settings   optional map:
        interval   how many seconds may pass between clicks of one series (default 0.4)

What comes back is a map holding a function feed. Give it every mouse event. For a press of the left button it answers 1, 2 (a double click), 3 and so on when the same cell is pressed again within the interval; for any other event it answers null.

### Example
```dksh
var clicks = ui.clicks()
var press = {type: "mouse", action: "press", button: "left", x: 3, y: 1, mods: []}
print("${clicks.feed(press)} ${clicks.feed(press)}\n")
```
```output
1 2
```

### Example: other events are ignored
```dksh
var clicks = ui.clicks({interval: 1})
var wheel = {type: "mouse", action: "wheel-up", button: "none", x: 0, y: 0, mods: []}
print("${clicks.feed(wheel) orelse "not a click"}\n")
```
```output
not a click
```

## ui.drag
- kind: function
- usage: ui.drag()
- summary: Follow the mouse while the left button is held down.

It takes no arguments. What comes back is a map holding a function feed. Give it every mouse event. It answers null for anything that is not part of a drag, and otherwise a map:
    state          "start" (button pressed), "move" (each drag report) or "end" (released)
    x, y           where the pointer is now
    fromX, fromY   where the button went down
    dx, dy         the distance moved from there

To get drag reports, ask for the mouse with term.mouse(true).

### Example
```dksh
var drag = ui.drag()
var at = fn(action, x) {
	return {type: "mouse", action: action, button: "left", x: x, y: 1, mods: []}
}
print("${drag.feed(at("press", 2)).state}\n")
print("${drag.feed(at("drag", 5)).dx}\n")
print("${drag.feed(at("release", 6)).state}\n")
```
```output
start
3
end
```

## ui.animation
- kind: function
- usage: ui.animation(frames, settings = {})
- summary: A list of frames that changes with time.

Keeps track of which frame of an animation to show now.

    ui.animation(frames, {fps: 8, loop: true})

### Arguments
    frames     a list of sprite names or text
    settings   optional map: fps (default 8), loop (default true)

Move time on with ui.advance and read the frame with ui.frameOf; ui.run does this for its animations list.
More: man dksh-terminal.

### Example
```dksh
var spin = ui.animation(["|", "/", "-"], {fps: 2})
print("${ui.frameOf(spin)}\n")
ui.advance(spin, 0.5)
print("${ui.frameOf(spin)}\n")
```
```output
|
/
```

## ui.advance
- kind: function
- usage: ui.advance(animation, seconds)
- summary: Let some time pass for an animation.

    animation   from ui.animation
    seconds     how much time went by, such as 0.1

The animation is changed and also given back. A looping one starts over after the last frame; one with loop: false stops at its last frame and has done set to true. ui.run does this for you.

### Example
```dksh
var door = ui.animation(["closed", "half", "open"], {fps: 1, loop: false})
ui.advance(door, 5)
print("${ui.frameOf(door)} ${door.done}\n")
```
```output
open true
```

### Example: a looping one starts again
```dksh
var a = ui.animation(["a", "b"], {fps: 1})
ui.advance(a, 2)
print("${ui.frameOf(a)}\n")
```
```output
a
```

## ui.frameOf
- kind: function
- usage: ui.frameOf(animation)
- summary: The frame of an animation to show now.

    animation   from ui.animation

What comes back is one item of the frames list: the one that should show at this moment. Draw it with ui.put or ui.putSprite (see ui.animation).

### Example
```dksh
var a = ui.animation(["tick", "tock"], {fps: 1})
print("${ui.frameOf(a)}\n")
ui.advance(a, 1)
print("${ui.frameOf(a)}\n")
```
```output
tick
tock
```

## ui.spinner
- kind: function
- usage: ui.spinner(text, settings = {})
- summary: Show that work is going on, when you cannot tell how long it takes.

A turning sign next to a message, for work of unknown length. Call it inside the working loop.

    text       the message, such as "Loading"
    settings   {done: true} ends with a check mark;
               {done: "3 files"} ends with that message

Without a screen it just writes text..., then text: done. In a full screen use ui.animation.

### Example
```dksh
ui.spinner("Loading")
ui.spinner("Loading")
ui.spinner("Loading", {done: true})
```
```output
Loading...
Loading: done
```

### Example: end with a result
```dksh
ui.spinner("Searching")
ui.spinner("Searching", {done: "3 found"})
```
```output
Searching...
Searching: 3 found
```

## ui.menu
- kind: function
- usage: ui.menu(items, settings = {})
- summary: Let the person choose one item from a list.

Let the person choose one item from a list.

    items      a list of choices, such as ["start", "stop"]
    settings   optional map:
        title      written above the choices
        selected   which choice to start on (0 is the first)

You get the position of the choice, counted from 0, or null (no value) when the person cancels with Escape or q. An empty list gives null.

On a screen: arrows (or j, k), Enter, or the mouse. In plain text it writes a numbered list: answer with a number or the start of a name, or press Enter for the default. With no input to read it gives null and says so.

### Example
```dksh
var i = ui.menu(["start", "stop"], {title: "Service"})
print("\nchoice: ${i orelse "nothing"}\n")
```
```output
Service
1) start
2) stop
Choose [1]: 
choice: nothing
```

## ui.confirm
- kind: function
- usage: ui.confirm(question)
- summary: Ask a yes or no question.

### Arguments
    question   the yes-or-no question to ask

It gives back true for yes, false for no. No is selected to start with and Escape means no, so nothing happens by accident. The keys y and n answer at once, and buttons can be clicked.
Without a screen it asks question [y/N] and reads a line; just Enter means no. With no input, the answer is no.

### Example
```dksh
if (term.isTerminal() && ui.confirm("Delete old.txt?")) {
	print("deleting\n")
}
print("done\n")
```
```output
done
```

### Example: no input counts as no
```dksh
if (ui.confirm("Delete old.txt?")) {
	print("\ndeleted\n")
} else {
	print("\nkept\n")
}
```
```output
Delete old.txt? [y/N] 
kept
```

## ui.input
- kind: function
- usage: ui.input(prompt, settings = {})
- summary: Ask the person to type a line of text.

Asks the person to type a line.

    ui.input(prompt, {value, secret, ctrlC})

### Arguments
    prompt     the question shown
    settings   optional map: value, secret, ctrlC

value is text to start with; secret shows dots (for passwords); ctrlC makes Ctrl-C cancel instead of ending the script.

It returns the text, or null when cancelled (Escape or Ctrl-G) or when there is no input. At the text level, Enter alone keeps value, except when secret.
More: man dksh-terminal.

### Example
```dksh
if (term.isTerminal()) {
	var name = ui.input("Name", {value: env.USER})
	if (name != null) {
		print("hello ${name}\n")
	}
}
print("done\n")
```
```output
done
```

## ui.view
- kind: function
- usage: ui.view(text, settings = {})
- summary: Show a long text full screen for reading.

    text       what to show
    settings   optional map:
        title   written above the text

The person scrolls with the arrow keys, PgUp, PgDn, Home, End or the mouse wheel, and leaves with q or Escape. Nothing comes back.

At the text level the text is simply written. If it is longer than the terminal is tall, and the program less is installed, it goes through less -R, a viewer that shows one screenful at a time.

### Example
```dksh
ui.view("Line one\nLine two")
```
```output
Line one
Line two
```

### Example: read a file with a title
```dksh
file.write("notes.txt", "buy milk\ncall Ann\n")
ui.view(file.read("notes.txt"), {title: "Notes"})
```
```output
Notes

buy milk
call Ann
```

## ui.drawBox
- kind: function
- usage: ui.drawBox(settings)
- summary: The screen half of ui.box; draws nothing without a screen.

This is the part of ui.box that draws on the screen. The ui functions are built from it, and it takes the same settings map (see help ui.box). Nothing comes back.

### Arguments
    settings   the same map ui.box takes

At the text level (no screen) it writes nothing at all. Most scripts should use ui.box, which also prints plain lines when there is no screen.

### Example
```dksh
ui.drawBox({width: 20, height: 3, title: "Files"})
print("no screen, so no box\n")
```
```output
no screen, so no box
```

## ui.drawLabel
- kind: function
- usage: ui.drawLabel(settings)
- summary: The screen half of ui.label; draws nothing without a screen.

This is the part of ui.label that draws on the screen. The ui functions are built from it, and it takes the same settings map (see help ui.label). Nothing comes back.

### Arguments
    settings   the same map ui.label takes

At the text level (no screen) it writes nothing at all. Most scripts should use ui.label, which also prints plain lines when there is no screen.

### Example
```dksh
ui.drawLabel({width: 20, text: "Hello"})
print("nothing was drawn\n")
```
```output
nothing was drawn
```

## ui.drawText
- kind: function
- usage: ui.drawText(settings)
- summary: The screen half of ui.text; draws nothing without a screen.

This is the part of ui.text that draws on the screen. The ui functions are built from it, and it takes the same settings map (see help ui.text). It returns the same map as ui.text.

### Arguments
    settings   the same map ui.text takes

At the text level (no screen) it writes nothing at all. Most scripts should use ui.text, which also prints plain lines when there is no screen.

### Example
```dksh
var shown = ui.drawText({text: "milk\nbread", width: 20, height: 2})
print("${shown.lines}\n")
```
```output
2
```

## ui.drawList
- kind: function
- usage: ui.drawList(settings)
- summary: The screen half of ui.list; draws nothing without a screen.

This is the part of ui.list that draws on the screen. The ui functions are built from it, and it takes the same settings map (see help ui.list). It returns the same map as ui.list.

### Arguments
    settings   the same map ui.list takes

At the text level (no screen) it writes nothing at all. Most scripts should use ui.list, which also prints plain lines when there is no screen.

### Example
```dksh
var shown = ui.drawList({items: ["a", "b", "c"], selected: 2, height: 2})
print("${shown.selected} ${shown.scroll}\n")
```
```output
2 1
```

## ui.drawStatus
- kind: function
- usage: ui.drawStatus(text, settings = {})
- summary: The screen half of ui.status; draws nothing without a screen.

This is the part of ui.status that draws on the screen. The ui functions are built from it, and it takes the same text and settings (see help ui.status). Nothing comes back.

### Arguments
    text       the same text ui.status takes
    settings   optional map, as for ui.status

At the text level (no screen) it writes nothing at all. Most scripts should use ui.status, which also prints plain lines when there is no screen.

### Example
```dksh
ui.drawStatus("q quit")
print("nothing was drawn\n")
```
```output
nothing was drawn
```

## ui.drawProgress
- kind: function
- usage: ui.drawProgress(settings)
- summary: The screen half of ui.progress; draws nothing without a screen.

This is the part of ui.progress that draws on the screen. The ui functions are built from it, and it takes the same settings map (see help ui.progress). Nothing comes back.

### Arguments
    settings   the same map ui.progress takes

At the text level (no screen) it writes nothing at all. Most scripts should use ui.progress, which also prints plain lines when there is no screen.

### Example
```dksh
ui.drawProgress({value: 0.5, width: 40})
print("nothing was drawn\n")
```
```output
nothing was drawn
```

## ui.plain
- kind: function
- usage: ui.plain(text, newlines = true)
- summary: Text with colors and control characters removed.

Cleans text so it can be written to any terminal. Use it on text you did not write yourself before putting it somewhere raw.

    text       the text to clean
    newlines   false also replaces line breaks, so the result is one line (default true)

What comes back is the cleaned text: color codes are removed, and other control characters (which could move the cursor or clear the screen) become a � mark.

### Example
```dksh
var message = "a\x1b[31m red word"
print("${ui.plain(message)}\n")
```
```output
a red word
```

### Example: keep the text on one line
```dksh
print("${ui.plain("first\nsecond", false)}\n")
```
```output
first�second
```

## ui.wrap
- kind: function
- usage: ui.wrap(text, width)
- summary: Split text into lines no wider than you say.

    text    what to split
    width   the most columns (character positions) a line may take

What comes back is a list of lines. Lines break at spaces where possible; a word longer than the width is cut. Wide characters, such as most Chinese characters, count as two columns.

Wrap plain text: colour codes are not understood, and one can be split across lines. A width below 1 is treated as 1.

### Example
```dksh
var lines = ui.wrap("one two three", 7)
print("${lines}\n")
```
```output
["one two", "three"]
```

### Example: print a long sentence in a narrow column
```dksh
for (line in ui.wrap("The backup finished and all files were copied.", 20)) {
	print("| ${line}\n")
}
```

## ui.textLevel
- kind: function
- usage: ui.textLevel()
- summary: Is there no screen to draw on?

It takes no arguments and gives true when you are at the text level: there is no terminal, or it cannot move the cursor. Then you should write plain lines.

Unlike term.level(), it never asks the terminal whether it shows pictures, so it is quick and writes nothing.

### Example
```dksh
print("${ui.textLevel()}\n")
```
```output
true
```

### Example: choose what to show
```dksh
if (ui.textLevel()) {
	print("3 files copied\n")
} else {
	ui.box({width: 20, height: 3, title: "Done"})
}
```
```output
3 files copied
```

## ui.active
- kind: function
- usage: ui.active()
- summary: Is a full screen open right now?

It takes no arguments. It gives true inside term.screen and ui.run, where drawing functions put things at fixed places, and false outside.

### Example
```dksh
print("${ui.active()}\n")
```
```output
false
```

## ui.caps
- kind: function
- usage: ui.caps()
- summary: What this terminal can do, in one map.

A program that changes how it looks depending on the terminal reads this. A program that only draws can use ui.canvas, which already adapts.

It takes no arguments. What comes back is a map:
    level      "graphics", "screen" or "text"
    colors     "none", "16", "256" or "truecolor"; none for NO_COLOR, TERM=dumb and the text level
    unicode    "unicode" or "ascii", from your language settings (the locale)
    pictures   true when the terminal shows pictures
    mouse      true when the terminal reports the mouse when asked (not for TERM=dumb or linux, and the terminal's description must have a mouse key); always false at the text level
    size       as term.size() gives

### Example
```dksh
var caps = ui.caps()
print("${caps.level} ${caps.colors}\n")
```
```output
text none
```

### Example: use simple characters when needed
```dksh
var mark = ui.caps().unicode == "unicode" ? "✓" : "ok"
print("${mark}\n")
```
```output
✓
```

## ui.level
- kind: function
- usage: ui.level(option = "")
- summary: The level to draw at: the terminal's, or a lower one you ask for.

Programs often accept a --level option so a person can ask for simpler output (for example to test it). Pass its value here.

    option   optional: "graphics", "screen" or "text". Empty (or null) means whatever the terminal can do.

What comes back is the level to use: never higher than the terminal can do. An unknown name stops the script with an error.

### Example
```dksh
print("${ui.level("screen")}\n")
```
```output
text
```

### Example: read the level from the command line
```dksh
var opts = cli.parse({
	level: {default: "", help: "graphics, screen or text"},
}, {args: ["--level", "text"]})

print("${ui.level(opts.level)}\n")
```
```output
text
```

## ui.canvas
- kind: function
- usage: ui.canvas(settings = {})
- summary: Make a drawing surface for your own screen.

A canvas is a grid of character cells made of layers, for games and dashboards.

    settings   width, height (default the screen), level

It returns a map with id, width, height and level. Make a layer with ui.layer, draw with ui.put, ui.fill or ui.frame, then ui.flush. Without a screen, ui.lines gives the drawing as text.

More: man dksh-terminal.

width and height are held between 1 and 1000. A width of 0 gives 1.

### Example
```dksh
var canvas = ui.canvas({width: 8, height: 2})
ui.layer(canvas, "main")
ui.put(canvas, "main", 0, 0, "hi")
print("${ui.lines(canvas)}\n")
```
```output
["hi", ""]
```

## ui.layer
- kind: function
- usage: ui.layer(canvas, name, settings = {})
- summary: Make a layer on a canvas, or move or resize one.

A layer is one sheet of a canvas. Where nothing is drawn on it, what is underneath shows, so you can move a player over a map.

    canvas     from ui.canvas
    name       the layer's name; an existing name changes that layer
    settings   optional map:
        x, y            where it sits (default 0, 0)
        width, height   size (default: the canvas)
        z               higher is on top; without it, later layers are on top

### Example
```dksh
var canvas = ui.canvas({width: 8, height: 2})
ui.layer(canvas, "floor")
ui.fill(canvas, "floor", ".")
print("${ui.lines(canvas)}\n")
```
```output
["........", "........"]
```

## ui.dropLayer
- kind: function
- usage: ui.dropLayer(canvas, name)
- summary: Remove a layer from a canvas.

    canvas   from ui.canvas
    name     the layer's name

The layer and everything on it are gone. A name that does not exist stops the script with an error. To keep the layer but empty it, use ui.clearLayer. Nothing comes back.

### Example
```dksh
var canvas = ui.canvas({width: 8, height: 2})
ui.layer(canvas, "popup")
ui.put(canvas, "popup", 0, 0, "hi")
ui.dropLayer(canvas, "popup")
print("${ui.lines(canvas)}\n")
```
```output
["", ""]
```

## ui.clearLayer
- kind: function
- usage: ui.clearLayer(canvas, name)
- summary: Erase everything on a layer, so it is see-through again.

    canvas   from ui.canvas
    name     the layer's name

The layer stays, with its place and size, but is empty. Use it before drawing the next frame of something that moves. A name that does not exist stops the script with an error. Nothing comes back.

### Example
```dksh
var canvas = ui.canvas({width: 8, height: 2})
ui.layer(canvas, "ball")
ui.put(canvas, "ball", 0, 0, "o")
ui.clearLayer(canvas, "ball")
ui.put(canvas, "ball", 3, 0, "o")
print("${ui.lines(canvas)}\n")
```
```output
["   o", ""]
```

## ui.put
- kind: function
- usage: ui.put(canvas, layer, x, y, text, style = {})
- summary: Write text on a layer.

    canvas   from ui.canvas
    layer    the layer's name
    x, y     where the text starts: the column and row, counted from 0
    text     what to write. A line break in it starts a new row below.
    style    optional map:
        fg, bg   colors: 0 to 255, or names such as red and bright-blue; lowered to what the terminal has
        bold, dim, underline, reverse   true turns the style on

Text outside the layer is not drawn. Control characters show as a � mark. Nothing comes back, and nothing appears on the screen until ui.flush.

### Example
```dksh
var canvas = ui.canvas({width: 8, height: 2})
ui.layer(canvas, "main")
ui.put(canvas, "main", 1, 0, "Score", {bold: true})
print("${ui.lines(canvas)}\n")
```
```output
[" Score", ""]
```

## ui.fill
- kind: function
- usage: ui.fill(canvas, layer, text, style = {}, rect = {})
- summary: Cover an area of a layer by repeating some text.

Covers an area of a canvas layer by repeating some text.

    ui.fill(canvas, layer, text, style, rect)

### Arguments
    canvas   the canvas, from ui.canvas
    layer    the name of the layer
    text     the text to repeat; "" is see-through
    style    optional map, as for ui.put
    rect     optional {x, y, width, height} (default the whole layer)

Empty text ("") makes the area see-through. style (as for ui.put) and rect {x, y, width, height} are optional; rect defaults to the whole layer.
More: man dksh-terminal.

### Example
```dksh
var canvas = ui.canvas({width: 8, height: 2})
ui.layer(canvas, "main")
ui.fill(canvas, "main", "-")
print("${ui.lines(canvas)}\n")
```
```output
["--------", "--------"]
```

### Example: fill only part of the layer
```dksh
var c = ui.canvas({width: 8, height: 2})
ui.layer(c, "a")
ui.fill(c, "a", "-", {}, {x: 2, width: 3, height: 1})
print("${ui.lines(c)}\n")
```
```output
["  ---", ""]
```

## ui.sprite
- kind: function
- usage: ui.sprite(canvas, name, settings)
- summary: Define a small picture that you can draw many times.

A named little picture, such as a game character. Draw it with ui.putSprite.

### Arguments
    canvas     the canvas, from ui.canvas
    name       a name for the sprite
    settings   a map, see below

    The settings:
        glyph           the text shown without pictures
        columns, rows   size in cells (default 1 by 1)
        fg, bg, bold    style of the glyph (also dim and more)
        pixels, width, height, format    a real picture, if wanted

More: man dksh-terminal.

### Example
```dksh
var canvas = ui.canvas({width: 8, height: 2})
ui.layer(canvas, "main")
ui.sprite(canvas, "ball", {glyph: "()", columns: 2})
ui.putSprite(canvas, "main", 1, 0, "ball")
print("${ui.lines(canvas)}\n")
```
```output
[" ()", ""]
```

## ui.putSprite
- kind: function
- usage: ui.putSprite(canvas, layer, x, y, name)
- summary: Draw a sprite on a layer.

    canvas   from ui.canvas
    layer    the layer's name
    x, y     where its top left corner goes, in cells counted from 0; fractions such as 2.5 are allowed
    name     the sprite, made with ui.sprite

With pictures (graphics level) a fraction places the sprite that far into the cell, when the terminal says how big its cells are. Otherwise it is drawn in the nearest whole cell.

A picture is not shown where a higher layer has drawn over its cells. A sprite name that was never made stops the script with an error. Nothing comes back.

### Example
```dksh
var canvas = ui.canvas({width: 8, height: 2})
ui.layer(canvas, "main")
ui.sprite(canvas, "dot", {glyph: "()", columns: 2})
ui.putSprite(canvas, "main", 2.6, 1, "dot")
print("${ui.lines(canvas)}\n")
```
```output
["", "   ()"]
```

## ui.flush
- kind: function
- usage: ui.flush(canvas)
- summary: Show what changed on the canvas.

Nothing you draw appears until you call this. It stacks the layers and writes only the cells that differ from last time, all in one go, so the screen does not flicker.

    canvas   from ui.canvas

What comes back is how many bytes were written. At the text level it is 0, since nothing is written there (use ui.lines). ui.run calls this for you after each draw.

### Example
```dksh
var canvas = ui.canvas({width: 8, height: 2})
ui.layer(canvas, "main")
ui.put(canvas, "main", 0, 0, "hi")
print("${ui.flush(canvas)}\n")
```
```output
0
```

## ui.redraw
- kind: function
- usage: ui.redraw(canvas)
- summary: Clear the screen and draw every cell again.

Use it when something else has written on the screen and ui.flush, which only writes changes, would leave the mess. It clears the screen, and the next ui.flush writes every cell. Pictures are sent again. ui.run does this after the window changes size.

    canvas   from ui.canvas

Nothing comes back.

### Example
```dksh
var canvas = ui.canvas({width: 8, height: 2})
ui.layer(canvas, "main")
ui.redraw(canvas)
print("done\n")
```
```output
done
```

## ui.fit
- kind: function
- usage: ui.fit(canvas)
- summary: Make the canvas the size of the terminal window.

    canvas   from ui.canvas

What comes back is true when the size changed, false when it already matched. ui.run does this when the window changes size. The layers are not resized: a program that wants them to follow does that itself, in its resize function.

### Example
```dksh
var canvas = ui.canvas({width: 8, height: 2})
print("${ui.fit(canvas)}\n")
print("${ui.fit(canvas)}\n")
```
```output
true
false
```

## ui.lines
- kind: function
- usage: ui.lines(canvas)
- summary: The canvas as lines of plain text.

    canvas   from ui.canvas

What comes back is a list with one string per row, the layers stacked as they would be on screen. Spaces at the end of a row are left out. This is what the text level shows of a drawing, and it is handy for testing.

### Example
```dksh
var canvas = ui.canvas({width: 8, height: 2})
ui.layer(canvas, "main")
ui.put(canvas, "main", 1, 1, "x")
for (line in ui.lines(canvas)) {
	print("[${line}]\n")
}
```
```output
[]
[ x]
```

## ui.stats
- kind: function
- usage: ui.stats(canvas)
- summary: How much the canvas has written to the terminal.

Useful to check that your program is not redrawing more than it needs.

    canvas   from ui.canvas

What comes back is a map:
    flushes     how many times ui.flush was called
    bytes       all bytes written together
    lastBytes   bytes written by the last flush
    lastCells   cells written by the last flush

### Example
```dksh
var canvas = ui.canvas({width: 8, height: 2})
ui.layer(canvas, "main")
ui.flush(canvas)
ui.flush(canvas)
print("${ui.stats(canvas).flushes}\n")
```
```output
2
```

## ui.frame
- kind: function
- usage: ui.frame(canvas, layer, rect, title = "", style = {})
- summary: Draw a box of line characters on a layer.

Like ui.box, but on a canvas layer.

    canvas   from ui.canvas
    layer    the layer's name
    rect     where: {x, y, width, height} in cells; all four are needed
    title    optional text set into the top edge
    style    optional map of colors and styles, as for ui.put

The inside is left as it is. A box narrower or shorter than 2 cells is not drawn. Nothing comes back.

A rect needs all four of x, y, width and height; with fewer the error is "cannot compare null and int".

### Example
```dksh
var canvas = ui.canvas({width: 8, height: 3})
ui.layer(canvas, "main")
ui.frame(canvas, "main", {x: 0, y: 0, width: 6, height: 3}, "T")
for (line in ui.lines(canvas)) {
	print("${line}\n")
}
```
```output
┌─ T ┐
│    │
└────┘
```

## ui.split
- kind: function
- usage: ui.split(rect, direction, sizes)
- summary: Cut an area into rows or columns.

Cut a rect, an area of the screen written {x, y, width, height} in cells, into several.

    rect        the area; null means the whole screen
    direction   "rows" (top to bottom) or "columns" (side by side)
    sizes       one entry per part:
                  whole number   that many cells
                  fraction       such as 0.25, a quarter
                  "fill"         a share of what is left

You get a list of rects, one per size, to give to drawing functions.

### Example
```dksh
var screen = {x: 0, y: 0, width: 20, height: 4}
var parts = ui.split(screen, "columns", [5, "fill"])
print("${parts[0].width} ${parts[1].width}\n")
```
```output
5 15
```

## ui.center
- kind: function
- usage: ui.center(rect, width, height)
- summary: An area of a given size in the middle of another.

Use it to place a box or message in the middle of the screen.

    rect     the area to center in, {x, y, width, height}; null is the whole screen
    width    how wide the new area should be, in cells
    height   how tall

What comes back is a rect. It is made smaller if it would not fit.

### Example
```dksh
var screen = {x: 0, y: 0, width: 20, height: 10}
print("${ui.center(screen, 6, 4)}\n")
```
```output
{x: 7, y: 3, width: 6, height: 4}
```

### Example: center a box on the whole screen
```dksh
var spot = ui.center(null, 30, 5)
ui.box({x: spot.x, y: spot.y, width: spot.width, height: spot.height, title: "Hello"})
```
```output
-- Hello --
```

## ui.margin
- kind: function
- usage: ui.margin(rect, around)
- summary: An area shrunk to leave room around it.

    rect     the area, {x, y, width, height}; null is the whole screen
    around   how much room to leave: one number for all sides, or a list [top, right, bottom, left]

What comes back is the smaller rect inside.

### Example
```dksh
var screen = {x: 0, y: 0, width: 20, height: 10}
print("${ui.margin(screen, 2)}\n")
```
```output
{x: 2, y: 2, width: 16, height: 6}
```

### Example: different room on each side
```dksh
var screen = {x: 0, y: 0, width: 20, height: 10}
print("${ui.margin(screen, [1, 0, 0, 4])}\n")
```
```output
{x: 4, y: 1, width: 16, height: 9}
```

## ui.run
- kind: function
- usage: ui.run(app)
- summary: Run a whole program: draw, react to keys, keep time.

The easiest way to write a game or dashboard. It opens the screen, calls your functions at the right moments, and puts the terminal back however the program ends.

    app   a map of the parts you have (all optional):
        canvas       from ui.canvas; shown after each draw
        start()      once, when the screen opens
        draw(full)   draws; full is true when all must be drawn
        key(name)    return "quit" or {quit: value} to end
        fps, tick()  call tick fps times a second
        resize(size) the window changed size
        mouse(event) the mouse did something
        hover        true: mouse also hears plain movement
        animations   ui.animation(...) values, moved each tick
        text()       the program when there is no screen
It gives back the quit value, or null. A misspelled part is an error.
More: man dksh-terminal.

### Example
```dksh
ui.run({
	text: fn() {
		print("by lines\n")
	},
})
```
```output
by lines
```
