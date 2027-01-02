# Text and strings

## regex
- kind: function
- usage: regex(expression, flags = "")
- summary: Compile a regular expression.

regex makes an object that searches text for a pattern. Write the pattern in single quotes, so that backslashes are left alone.

Keep the result in a variable, then call its methods:
    var pattern = regex('cat')      # 'cat' is the expression
    pattern.test("bobcat")          # pattern is the object made from it

### Arguments
    expression   what to search for, in single quotes
    flags        optional letters in one string, such as "im" (default none): i ignore capitals, m ^ and $ at every line, s . matches a new line too, x spaces and # comments ignored, u Unicode mode

### Returns
    A regex object (the pattern), ready to search with. Nothing is searched yet. An expression that cannot be read, or an unknown flag, is an error.

Build a pattern in steps, and try each one with test.

1. Plain characters stand for themselves
    cat          matches cat, also inside bobcat

2. One character out of several
    .            any character
    gr[ae]y      gray or grey
    [0-9]        any digit; a - between two characters is a range
    [^0-9]       anything that is not a digit
    \d           digit              \D  not a digit
    \w           letter, digit, _   \W  not one
    \s           white space        \S  not white space

3. How many of the thing before
    ab*c         * none or more:   ac  abc  abbc
    ab+c         + one or more:        abc  abbc
    colou?r      ? none or one:    color  colour
    \d{4}        exactly 4       \d{2,3}  2 or 3      \d{2,}  2 or more

4. Groups treat several characters as one thing
    (very )?good     good or very good
                     the space is inside the group, so it goes when the word does:
                     (very)? good would still ask for a space before good
    (cat|dog)s       cats or dogs; | means or
    (\d+)x(\d+)      match gives each group by number: m[1] and m[2]

5. Where it matches
    ^cat         only at the start
    cat$         only at the end
    ^cat$        the whole text is cat
    \bcat\b      cat as a word of its own

Characters with a meaning
    . * + ? ( ) [ ] { } ^ $ | \
    Put \ before one to mean the character itself: \. is a real dot.
    text.regexEscape does this for you.

Mind the brackets
    [ab]  one character, a or b
    (ab)  the two characters ab, as a group
    {3}   how many

Its methods are test, match, matchAll, replace and split (see `help regex.match`). Lookahead, lookbehind and back-references such as \1 are not supported, so that every pattern runs in linear time. Without the u flag, \d \w \s and the i flag work on ASCII letters only.

Other languages
    Literal text works as it is: regex('день').

    [A-Z] is a range of numbers (see `help unicode`), so other alphabets have their own. Japanese has no capitals; it has two syllabaries and the kanji:

    [ぁ-ゖ]      hiragana            \p{Hiragana} with the u flag
    [ァ-ヺー]    katakana, with ー, the long vowel mark
    \p{Han}      kanji (and Chinese characters), u flag
    [Ａ-Ｚ]      full-width capitals   [０-９]  full-width digits

    [А-ЯЁ]      Russian capitals    [а-яё]  small letters
    [Α-Ω]       Greek capitals
    [가-힣]      Korean syllables

    With the u flag: \p{L} a letter of any language, \p{Lu} a capital, \w \d \s and i work beyond ASCII. Other names include Arabic, Cherokee, Cyrillic, Devanagari, Greek and Hangul.

    \p{Katakana} alone does not match ー, which Unicode counts as shared between scripts.

More: man dksh-language.

### Example
```dksh
var size = regex('(\d+)x(\d+)')
var m = size.match("screen 80x24")
print("${m[0]} is ${m[1]} by ${m[2]}\n")
```
```output
80x24 is 80 by 24
```

### Example: Japanese
```dksh
var line = "ラーメン ひらがな 漢字"
var kata = regex('[ァ-ヺー]+')
var kanji = regex('\p{Han}+', "u")
print("${kata.match(line)[0]} ${kanji.match(line)[0]}\n")
```
```output
ラーメン 漢字
```

## text.split
- kind: function
- usage: text.split(s, sep = white space, limit = all)
- summary: Cut s at each sep.

### Arguments
    s       the string to cut
    sep     the text to cut at; it is not part of the pieces. Leave it out, or give null, to cut at white space
    limit   the most pieces, 1 or more (default no limit); the last one holds the rest

### Returns
    A new list of strings, the pieces in order; s is not changed.
    With sep, "a,,b" gives an empty string in the middle, and empty text gives [""]. An empty sep gives one piece for each character, and [] for empty text.
    Without sep, runs of white space count as one cut and no piece is empty; empty or blank text gives [].

### Example
```dksh
var fruits = text.split("apple,pear,fig", ",")
print("${fruits}\n")
```
```output
["apple", "pear", "fig"]
```

### Example: stopping after two pieces
```dksh
var parts = text.split("Ann: said: hello", ": ", 2)
print("${parts}\n")
```
```output
["Ann", "said: hello"]
```

## text.join
- kind: function
- usage: text.join(array, sep)
- summary: Join items with sep.

Put the items of a list together into one string, with something between them. It is the opposite of text.split.

### Arguments
    array   the list whose items to join; numbers, null and other values are turned into text
    sep     the text to put between items, such as ", " or "" for none

### Returns
    A new string; the list is not changed. An empty list gives "".

The first argument must be a list: passing a string is an error.

### Example
```dksh
var fruits = ["apple", "pear"]
print("${text.join(fruits, ", ")}\n")
```
```output
apple, pear
```

### Example: building a path from parts
```dksh
var parts = ["photos", "2026", "cat.jpg"]
print("${text.join(parts, "/")}\n")
```
```output
photos/2026/cat.jpg
```

## text.trim
- kind: function
- usage: text.trim(s, chars = white space)
- summary: Remove white space, or the characters in chars, at both ends.

Clean up both ends of a string, for example spaces around what someone typed.

### Arguments
    s       the string to trim
    chars   the characters to remove instead of white space (optional)

### Returns
    A new string without those characters at either end; s is not changed. It is "" when nothing else was there.

chars is a set, not a word: with "ab", every a and b at an end is removed. To remove an exact beginning or ending, use text.trimPrefix or text.trimSuffix.

text.trimStart and text.trimEnd clean only one end.

White space means space, tab, new line and carriage return. A no-break space is not removed. An empty chars removes nothing.

### Example
```dksh
var typed = "   Ann  "
print("[${text.trim(typed)}]\n")
```
```output
[Ann]
```

## text.trimStart
- kind: function
- usage: text.trimStart(s, chars = white space)
- summary: Remove white space, or the characters in chars, at the start.

Clean up only the beginning of a string.

### Arguments
    s       the string to trim
    chars   the characters to remove, each on its own, instead of white space (optional)

### Returns
    A new string without those characters at the start; s is not changed. It is "" when nothing else was there.

White space means space, tab, new line and carriage return. See text.trim for both ends and text.trimPrefix to remove an exact beginning.

### Example
```dksh
var line = "    indented"
print("[${text.trimStart(line)}]\n")
```
```output
[indented]
```

### Example: removing leading zeros
```dksh
print("${text.trimStart("007", "0")}\n")
```
```output
7
```

## text.trimEnd
- kind: function
- usage: text.trimEnd(s, chars = white space)
- summary: Remove white space, or the characters in chars, at the end.

Clean up only the end of a string.

### Arguments
    s       the string to trim
    chars   the characters to remove, each on its own, instead of white space (optional)

### Returns
    A new string without those characters at the end; s is not changed. It is "" when nothing else was there.

White space means space, tab, new line and carriage return. See text.trim for both ends and text.trimSuffix to remove an exact ending.

### Example
```dksh
var line = "hello   "
print("[${text.trimEnd(line)}]\n")
```
```output
[hello]
```

### Example: removing zeros after a number
```dksh
print("${text.trimEnd("1.500", "0")}\n")
```
```output
1.5
```

## text.trimPrefix
- kind: function
- usage: text.trimPrefix(s, prefix)
- summary: Remove prefix from the start when it is there.

A prefix is the beginning of a string. This removes that exact beginning, once.

### Arguments
    s        the string
    prefix   the exact text to remove from the front

### Returns
    A new string without that beginning. If s does not start with prefix, s as it was. s itself is not changed.

### Example
```dksh
print("${text.trimPrefix("v1.2", "v")}\n")
```
```output
1.2
```

### Example: it only removes what is really there
```dksh
var names = ["draft-plan", "notes"]
for (n in names) {
    print("${text.trimPrefix(n, "draft-")}\n")
}
```
```output
plan
notes
```

## text.trimSuffix
- kind: function
- usage: text.trimSuffix(s, suffix)
- summary: Remove suffix from the end when it is there.

A suffix is the ending of a string. This removes that exact ending, once.

### Arguments
    s        the string
    suffix   the exact text to remove from the end

### Returns
    A new string without that ending. If s does not end with suffix, s as it was. s itself is not changed.

### Example
```dksh
print("${text.trimSuffix("ssh.service", ".service")}\n")
```
```output
ssh
```

### Example: swapping a file ending
```dksh
var photo = "photo.jpeg"
var base = text.trimSuffix(photo, ".jpeg")
print("${base}.jpg\n")
```
```output
photo.jpg
```

## text.cut
- kind: function
- usage: text.cut(s, sep)
- summary: Cut s at the first sep: [before, after], or null.

Split a string in two at the first place where sep appears. It is handy for "name=value" lines: any later = stays in the value.

### Arguments
    s       the string to split
    sep     the text to split at; it must not be empty

### Returns
    A list of two strings, [before, after], without sep; either may be "". null ("no value") when sep is not in s, so check before using the result. s is not changed.

### Example
```dksh
var parts = text.cut("color=blue", "=")
print("${parts[0]} is ${parts[1]}\n")
```
```output
color is blue
```

### Example: when the separator is missing
```dksh
var parts = text.cut("no equals here", "=")
if (parts == null) {
    print("not a setting\n")
} else {
    print("${parts}\n")
}
```
```output
not a setting
```

## text.contains
- kind: function
- usage: text.contains(s, part)
- summary: Is part somewhere in s?

Ask whether one string appears inside another.

### Arguments
    s       the string to look in
    part    the string to look for

### Returns
    true or false. The empty string is in every string.

It is the same as writing `part in s`. Capital and small letters count as different. For a list use list.contains.

### Example
```dksh
var line = "disk error on sda"
if (text.contains(line, "error")) {
    print("problem found\n")
}
```
```output
problem found
```

### Example: ignoring capitals
```dksh
var answer = "YES please"
print("${text.contains(text.lower(answer), "yes")}\n")
```
```output
true
```

## text.indexOf
- kind: function
- usage: text.indexOf(s, part)
- summary: The character position of the first part in s, or null.

Find where one string first appears inside another.

### Arguments
    s       the string to search
    part    the string to look for

### Returns
    A whole number: the position of the first match, counting characters from 0. An empty part gives 0.
    null ("no value") when part is not there.

It is the same as list.indexOf(s, part), which also takes a list.

### Example
```dksh
print("${text.indexOf("hello", "l")}\n")
```
```output
2
```

### Example: cutting at the position found
```dksh
var mail = "ann@example.com"
var at = text.indexOf(mail, "@")
if (at != null) {
    print("${mail[..at]}\n")
}
```
```output
ann
```

## text.count
- kind: function
- usage: text.count(s, part)
- summary: How many times part is in s.

Count how often a piece of text appears in a string.

### Arguments
    s       the string to search
    part    the string to count; it must not be empty

### Returns
    A whole number, 0 when part is not there. Matches do not overlap: "aa" is in "aaaa" twice, not three times.

This is not the pipeline stage `count`, which counts the items of a list. To count the characters of a string, write len(s).

### Example
```dksh
print("${text.count("banana", "an")}\n")
```
```output
2
```

### Example: counting lines in a text
```dksh
var report = "ok\nerror\nok\nerror\n"
print("${text.count(report, "error")} errors\n")
```
```output
2 errors
```

## text.padLeft
- kind: function
- usage: text.padLeft(s, width, fill = " ")
- summary: s with fill in front, up to width terminal columns.

Adds characters in front of a string, so that columns line up on the right.

### Arguments
    s       the string to pad (use str(n) for a number)
    width   the width wanted, 0 to 100000 terminal columns (wide characters count 2)
    fill    the padding character, one column wide (default a space)

### Returns
    A new string with fill in front, width columns wide.
    If s is already that wide or wider, s as it is: nothing is cut (text.fit cuts). s is not changed.

More: man dksh-language.

### Example
```dksh
for (n in [7, 42, 365]) {
    print("[${text.padLeft(str(n), 5)}]\n")
}
```
```output
[    7]
[   42]
[  365]
```

### Example: another fill character
```dksh
print("${text.padLeft("7", 3, "0")}\n")
print("${text.padLeft("total", 10, ".")}\n")
```
```output
007
.....total
```

## text.padRight
- kind: function
- usage: text.padRight(s, width, fill = " ")
- summary: s with fill after it, up to width terminal columns.

Adds characters after a string, so that columns line up on the left.

### Arguments
    s       the string to pad (use str(n) for a number)
    width   the width wanted, 0 to 100000 terminal columns (wide characters count 2)
    fill    the padding character, one column wide (default a space)

### Returns
    A new string with fill after it, width columns wide.
    If s is already that wide or wider, s as it is: nothing is cut (text.fit cuts). s is not changed.

More: man dksh-language.

### Example
```dksh
for (row in [{name: "apples", n: 3}, {name: "figs", n: 12}]) {
    print("${text.padRight(row.name, 8)}${row.n}\n")
}
```
```output
apples  3
figs    12
```

### Example: another fill character
```dksh
print("${text.padRight("total", 10, ".")}|\n")
```
```output
total.....|
```

## text.center
- kind: function
- usage: text.center(s, width, fill = " ")
- summary: s with fill on both sides, up to width terminal columns.

Puts a string in the middle of a width, for titles and banners.

### Arguments
    s       the string to center
    width   the width wanted, 0 to 100000 terminal columns (wide characters count 2)
    fill    the padding character, one column wide (default a space)

### Returns
    A new string with fill on both sides, width columns wide. When the space left is odd the extra one goes after the text.
    If s is already that wide or wider, s as it is: nothing is cut (text.fit cuts). s is not changed.

More: man dksh-language.

### Example
```dksh
print("[${text.center("hi", 6, "-")}]\n")
print("[${text.center("hi", 5)}]\n")
```
```output
[--hi--]
[ hi  ]
```

## text.title
- kind: function
- usage: text.title(s)
- summary: The first letter of each word in upper case, the rest lower.

Capitalize like a title: every word starts with a capital, the other letters become small.

### Arguments
    s   the string to capitalize

### Returns
    A new string; s is not changed.

A word starts at the start of the text and after white space only, so "o'neil" becomes "O'neil" and "jean-luc" becomes "Jean-luc". Letters with accents work too.

### Example
```dksh
print("${text.title("hELLO wORLD")}\n")
```
```output
Hello World
```

### Example: tidying names
```dksh
var names = ["ann SMITH", "bob jones"]
for (n in names) {
    print("${text.title(n)}\n")
}
```
```output
Ann Smith
Bob Jones
```

## text.reverse
- kind: function
- usage: text.reverse(s)
- summary: The characters of s, last first.

Write a string backwards.

### Arguments
    s   the string to write backwards

### Returns
    A new string with the characters of s, last first; s is not changed.

A character here is one Unicode code point (one numbered entry in the standard list of characters), as text.chars gives it, so an accent stored as a separate mark ends up in front of its letter. A byte that is not valid UTF-8 counts as a character of its own. For a list use list.reverse.

### Example
```dksh
print("${text.reverse("stressed")}\n")
```
```output
desserts
```

### Example: checking for a palindrome (reads the same both ways)
```dksh
var word = "level"
if (word == text.reverse(word)) {
    print("${word} is a palindrome\n")
}
```
```output
level is a palindrome
```

## text.lines
- kind: function
- usage: text.lines(s)
- summary: s split into its lines.

### Arguments
    s   the string to split into lines; a list or sequence of strings is also taken

### Returns
    A list of strings, one for each line, without the line endings (LF or CR LF). s is not changed.
    A final new line does not make an extra empty line; empty lines in the middle are kept. "" gives [].
    A list gives one list of all their lines. A sequence (items handed out one at a time) gives a sequence.

It is the same as `s |> lines`.

### Example
```dksh
var poem = "roses\nviolets\n"
print("${text.lines(poem)}\n")
```
```output
["roses", "violets"]
```

### Example: numbering the lines of a file
```dksh
echo alpha > list.txt
echo beta >> list.txt
var n = 0
for (line in text.lines(file.read("list.txt"))) {
    n = n + 1
    print("${n}: ${line}\n")
}
```
```output
1: alpha
2: beta
```

## text.fit
- kind: function
- usage: text.fit(s, columns, {align: "left", ellipsis: "", fill: " "})
- summary: s made exactly columns terminal columns wide.

Cut or pad a string to an exact width on screen, useful for tables.

### Arguments
    s         the string to cut or pad
    columns   the width, 0 to 100000 terminal columns (character cells)

### Settings
    align      where a shorter string sits: "left", "right" or "center" (default "left")
    ellipsis   text put at the end of a cut string, such as "…"; left out if wider than columns (default "")
    fill       the padding character, one column wide (default " ")

### Returns
    A new string exactly columns wide; s is not changed.

A wide character is never split in two: where one does not fit, fill takes its place.

### Example
```dksh
print("[${text.fit("hi", 6)}]\n")
print("[${text.fit("hello world", 8)}]\n")
```
```output
[hi    ]
[hello wo]
```

### Example: marking what was cut
```dksh
print("[${text.fit("hello world", 8, {ellipsis: "…"})}]\n")
```
```output
[hello w…]
```

## text.encode
- kind: function
- usage: text.encode(s, encoding)
- summary: The bytes of s in another encoding.

Text is stored as bytes (numbers from 0 to 255), and an encoding is the rule for turning characters into bytes. dksh text is UTF-8. Use this when a file or program needs another encoding.

### Arguments
    s          the string
    encoding   "utf-8", "utf-16le", "utf-16be" or "latin1" (also called ISO 8859-1); write the name exactly so

### Returns
    A string holding the raw bytes, without a byte order mark; s is not changed. "" gives "".
    A character that latin1 has no code for, or s not being valid UTF-8, is an error.

Save the result with file.write; printing it may show odd characters. text.decode goes the other way.

### Example
```dksh
var data = text.encode("é", "latin1")
print("${bytes.toInts(data)}\n")
```
```output
[233]
```

### Example: two bytes for each character
```dksh
var data = text.encode("Hi", "utf-16le")
print("${bytes.len(data)} bytes: ${bytes.toInts(data)}\n")
```
```output
4 bytes: [72, 0, 105, 0]
```

## text.decode
- kind: function
- usage: text.decode(bytes, encoding)
- summary: Text from bytes in another encoding.

Turns bytes written in another encoding (a rule for storing characters as bytes) into ordinary dksh text.

### Arguments
    bytes      the raw bytes, as a string
    encoding   "utf-8", "utf-16le", "utf-16be" or "latin1"

### Returns
    A new string of UTF-8 text. Bytes that are not valid become U+FFFD, the "unknown character" sign. A byte order mark at the start is kept.

More: man dksh-language.

### Example
```dksh
var data = bytes.fromInts([233, 0, 65, 0])
print("${text.decode(data, "utf-16le")}\n")
```
```output
éA
```

### Example: converting a latin1 file
```dksh
file.write("old.txt", bytes.fromInts([99, 97, 102, 233]))
var content = text.decode(file.read("old.txt"), "latin1")
file.write("new.txt", content)
cat new.txt
print("\n")
```
```output
café
```

## text.regexEscape
- kind: function
- usage: text.regexEscape(s)
- summary: s with the characters a regular expression reads as syntax escaped.

A regular expression is a pattern for searching text, and in it characters such as . * + ? ( ) have special meanings. This puts a backslash before them, so that they mean only themselves.

### Arguments
    s   the text to be matched as written

### Returns
    A new string with a backslash before each of \ . + * ? ( ) | [ ] { } ^ $ # and the space; a tab, a line break, a vertical tab and a form feed are written \t, \n, \r, \v and \f. Everything else is as it was; s is not changed.

Use it whenever text from a person or a file goes into a pattern. The result means the same with the x flag, which skips unescaped spaces and #.

### Example
```dksh
print("${text.regexEscape("a.b*")}\n")
```
```output
a\.b\*
```

### Example: searching for exactly what was typed
```dksh
var wanted = "1.5"
var pattern = regex(text.regexEscape(wanted))
print("${pattern.test("version 1.5")}\n")
print("${pattern.test("version 145")}\n")
```
```output
true
false
```

## text.slice
- kind: function
- usage: text.slice(s_or_list, start, length = the rest)
- summary: Part of a string (counted in characters) or of a list.

Take a piece out of a string or a list.

### Arguments
    s_or_list   the string or list to take from
    start       position of the first item, counting from 0; a negative number counts from the end
    length      how many to take (default the rest)

### Returns
    A new string or a new list, matching what was given; the original is not changed.
    Parts that lie outside are left out, without an error, so the result may be shorter than length, or "" or [].

A negative length is an error. s[1..3] is shorter and also works (see `help slices`), but there a position outside the value is an error.

### Example
```dksh
print("${text.slice("hello", 1, 3)}\n")
```
```output
ell
```

### Example: counting from the end
```dksh
print("${text.slice("report.txt", -3)}\n")
print("${text.slice([1, 2, 3, 4], -2)}\n")
```
```output
txt
[3, 4]
```

## text.repeat
- kind: function
- usage: text.repeat(s, n)
- summary: The string n times.

Make a string by writing another several times in a row.

### Arguments
    s   the string to repeat
    n   how many times: a whole number, 0 or more

### Returns
    A new string; s is not changed. 0 gives "".

A negative n, or a result over 1 GiB, is an error.

### Example
```dksh
print("${text.repeat("ab", 3)}\n")
```
```output
ababab
```

### Example: underlining a title
```dksh
var title = "Report"
print("${title}\n")
print("${text.repeat("=", len(title))}\n")
```
```output
Report
======
```

## text.dos2unix
- kind: function
- usage: text.dos2unix(s)
- summary: Line ends CR LF become LF, as dos2unix does.

Windows ends each line with two invisible characters, carriage return and line feed (CR LF, written \r\n). Linux and macOS use only line feed (\n). Scripts often trip over the extra \r. This removes it.

### Arguments
    s   the text with Windows line endings

### Returns
    A new string with every CR LF turned into LF; s is not changed, and no file is touched. A CR that is not followed by LF stays.

To convert a file:

    file.write(path, text.dos2unix(file.read(path)))

### Example
```dksh
var windows = "a\r\nb\r\n"
var unix = text.dos2unix(windows)
print("${len(windows)} ${len(unix)}\n")
```
```output
6 4
```

### Example: converting a file
```dksh
file.write("notes.txt", "one\r\ntwo\r\n")
file.write("notes.txt", text.dos2unix(file.read("notes.txt")))
print("${bytes.len(file.read("notes.txt"))} bytes\n")
```
```output
8 bytes
```

## text.unix2dos
- kind: function
- usage: text.unix2dos(s)
- summary: Line ends LF become CR LF, as unix2dos does.

Turn Linux and macOS line endings (line feed, \n) into Windows ones (carriage return and line feed, \r\n). Use it for a file that will be read by a Windows program.

### Arguments
    s   the text with Unix line endings

### Returns
    A new string with CR LF at the line ends; s is not changed, and no file is touched.

A line that already ends in \r\n is left alone, so converting twice changes nothing more.

### Example
```dksh
var unix = "a\nb\n"
var windows = text.unix2dos(unix)
print("${len(unix)} ${len(windows)}\n")
```
```output
4 6
```

### Example: converting a file
```dksh
file.write("notes.txt", "one\ntwo\n")
file.write("notes.txt", text.unix2dos(file.read("notes.txt")))
print("${bytes.len(file.read("notes.txt"))} bytes\n")
```
```output
10 bytes
```

## text.ord
- kind: function
- usage: text.ord(s)
- summary: The code point of a one-character string.

Every character has a number in the Unicode standard, called its code point: A is 65.

### Arguments
    s   a string of exactly one character; anything else is an error

### Returns
    A whole number, the code point of the character.

text.chr does the reverse.

### Example
```dksh
print("${text.ord("A")}\n")
```
```output
65
```

### Example: shifting a letter along the alphabet
```dksh
var next = text.chr(text.ord("a") + 1)
print("${next}\n")
```
```output
b
```

## text.chr
- kind: function
- usage: text.chr(n)
- summary: The character with that code point.

The reverse of text.ord: give a number from the Unicode standard (a code point) and get the character.

### Arguments
    n   the code point of the character wanted

### Returns
    A string holding that one character.

A number that is not a character (negative, above 1114111, or in the range 55296 to 57343 reserved for surrogates) is an error.

### Example
```dksh
print("${text.chr(65)}\n")
```
```output
A
```

### Example: writing several letters
```dksh
for (n in 65..70) {
    print("${text.chr(n)}")
}
print("\n")
```
```output
ABCDE
```

## text.startsWith
- kind: function
- usage: text.startsWith(s, prefix)
- summary: Does s start with prefix?

Ask whether a string begins with another.

### Arguments
    s        the string to check
    prefix   the beginning you are looking for

### Returns
    true or false. An empty prefix gives true.

Capital and small letters count as different.

### Example
```dksh
if (text.startsWith("https://example.com", "https://")) {
    print("secure address\n")
}
```
```output
secure address
```

### Example: skipping comment lines
```dksh
var lines = ["# note", "port=80"]
for (line in lines) {
    if (!text.startsWith(line, "#")) {
        print("${line}\n")
    }
}
```
```output
port=80
```

## text.endsWith
- kind: function
- usage: text.endsWith(s, suffix)
- summary: Does s end with suffix?

Ask whether a string ends with another.

### Arguments
    s        the string to check
    suffix   the ending you are looking for

### Returns
    true or false. An empty suffix gives true.

Capital and small letters count as different, so "A.LOG" does not end with ".log".

### Example
```dksh
print("${text.endsWith("server.log", ".log")}\n")
```
```output
true
```

### Example: choosing files by their ending
```dksh
var files = ["a.log", "b.txt", "c.LOG"]
for (f in files) {
    if (text.endsWith(text.lower(f), ".log")) {
        print("${f}\n")
    }
}
```
```output
a.log
c.LOG
```

## text.replace
- kind: function
- usage: text.replace(s, old, new, count = all)
- summary: Replace every occurrence of old.

Swap one piece of text for another.

### Arguments
    s       the string to work on
    old     the exact text to find, not empty
    new     the text to put in its place; "" deletes
    count   how many to replace, from the start, 0 or more (default all)

### Returns
    A new string; s is not changed. If old is not there, or count is 0, it reads the same as s.

The text is exact, not a pattern: for patterns see help regex.replace.
More: man dksh-language.

### Example
```dksh
print("${text.replace("a.b.c", ".", "/")}\n")
```
```output
a/b/c
```

### Example: only the first one
```dksh
print("${text.replace("a.b.c", ".", "/", 1)}\n")
```
```output
a/b.c
```

## text.upper
- kind: function
- usage: text.upper(s, {lang: null})
- summary: Upper case.

Make all letters capitals.

### Arguments
    s   the string to convert

### Settings
    lang   a language tag (default none). "tr" or "az" (Turkish, Azeri): i becomes İ and ı becomes I. Other tags, such as "en-US", use the general rules. "lt" and text that is not a tag are errors.

### Returns
    A new string; s is not changed.

It converts one character at a time by the standard Unicode rules, so accented, Greek and Cyrillic letters work, and the result is the same on every computer, whatever its language settings (the locale). ß stays ß (it does not become SS). Bytes that are not valid UTF-8 are left as they are.

### Example
```dksh
print("${text.upper("hello")}\n")
```
```output
HELLO
```

### Example: accented letters and Turkish
```dksh
print("${text.upper("é")}\n")
print("${text.upper("i", {lang: "tr"})}\n")
```
```output
É
İ
```

## text.lower
- kind: function
- usage: text.lower(s, {lang: null})
- summary: Lower case.

Make all letters small. A common use is comparing what someone typed without caring about capitals.

### Arguments
    s   the string to convert

### Settings
    lang   a language tag (default none). "tr" or "az" (Turkish, Azeri): I becomes ı and İ becomes i. Other tags, such as "en-US", use the general rules. "lt" and text that is not a tag are errors.

### Returns
    A new string; s is not changed.

It converts one character at a time by the standard Unicode rules, the same on every computer whatever its language settings (the locale). A capital Greek sigma always becomes σ, never the end-of-word form ς. Bytes that are not valid UTF-8 are left as they are.

### Example
```dksh
print("${text.lower("HELLO")}\n")
```
```output
hello
```

### Example: comparing without capitals
```dksh
var answer = "Yes"
if (text.lower(answer) == "yes") {
    print("going ahead\n")
}
```
```output
going ahead
```

## text.shellQuote
- kind: function
- usage: text.shellQuote(s)
- summary: s as one word a shell reads back unchanged.

A shell (the program that reads command lines) treats spaces, $, * and other characters specially. This writes a string so that a shell reads it as one word, exactly as written.

### Arguments
    s   the string to quote

### Returns
    A new string, usually s inside single quotes. s comes back without quotes when it is only English letters, digits and _ @ % + = : , . / -
    An empty s gives two single quotes. s is not changed.

Use it when you build a command line as text, for example one to run on another computer with ssh, or to save in a file. Inside dksh itself you do not need it: a variable used in a command stays one word.

### Example
```dksh
print("${text.shellQuote("my file.txt")}\n")
```
```output
'my file.txt'
```

### Example: writing a safe command into a file
```dksh
var name = "Ann's notes.txt"
var line = "cat " + text.shellQuote(name)
file.write(name, "hello\n")
file.write("show.sh", line + "\n")
sh show.sh
```
```output
hello
```

## text.chars
- kind: function
- usage: text.chars(s)
- summary: The characters of s.

Cut a string into single characters. Use it to go through a text letter by letter.

### Arguments
    s   the string to cut into characters

### Returns
    A new list of strings, one character each, in order; s is not changed. "" gives [].

A character is one Unicode code point (one numbered entry in the standard list of characters).

### Example
```dksh
print("${text.chars("cat")}\n")
```
```output
["c", "a", "t"]
```

### Example: counting one kind of letter
```dksh
var vowels = 0
for (c in text.chars("banana")) {
    if (c in "aeiou") {
        vowels = vowels + 1
    }
}
print("${vowels}\n")
```
```output
3
```

## text.width
- kind: function
- usage: text.width(s)
- summary: How many terminal columns s takes.

Find how much room a string takes on screen. Use it to line up output.

### Arguments
    s   the string to measure

### Returns
    A whole number of terminal columns (character cells), 0 for "".

Most characters take one column. Wide characters (such as Chinese or Japanese ones) and emoji take two, and combining marks (accents added to the letter before) take none. len() is different: it counts characters.

A tab and a new line take no columns.

### Example
```dksh
var word = "日本"
print("${text.width(word)} columns, ${len(word)} characters\n")
```
```output
4 columns, 2 characters
```

### Example: drawing a line under a title
```dksh
var title = "Menu 日本"
print("${title}\n")
print("${text.repeat("-", text.width(title))}\n")
```
```output
Menu 日本
---------
```

## text.toAscii
- kind: function
- usage: text.toAscii(s, {mode, replacement})
- summary: s as plain ASCII.

Turn any text into ASCII: English letters, digits and common punctuation.

### Arguments
    s   the text to convert

### Settings
    mode          what happens to other characters: "translit", "escape", "drop" or "strict", see below (default "translit")
    replacement   what "translit" writes for a character with no readable form; it must be ASCII (default "?")

The modes:
    "translit"   something readable: é becomes e, ß ss, € EUR
    "escape"     lose nothing: é becomes \u{e9}, and a backslash is doubled; text.fromAscii reads it back
    "drop"       remove them
    "strict"     stop with an error naming the character and line

### Returns
    A string of ASCII only; s is not changed. Text that is ASCII already comes back as it is (except that "escape" doubles backslashes).

To convert a file (this overwrites it, and "translit" and "drop" lose characters):

    file.write(path, text.toAscii(file.read(path)))

More: man dksh-language.

### Example
```dksh
print("${text.toAscii("Café — naïve €5 ½")}\n")
```
```output
Cafe -- naive EUR5 1/2
```

## text.fromAscii
- kind: function
- usage: text.fromAscii(s, {form, unknown})
- summary: The characters that toAscii escaped, back.

An escape is a code of ordinary characters standing for another, such as \u{e9} for é. This turns escapes back into characters.

### Arguments
    s   the text holding the escapes

### Settings
    form      which escapes to read: "escape", "html" or "both", see below (default "escape")
    unknown   what to do with one that means nothing: "error" stops, "keep" leaves the text as it is (default "error")

The forms:
    "escape"   backslash ones: \u{e9} \uXXXX \UXXXXXXXX \xHH (a byte) and \\ (a backslash)
    "html"     web page ones: &#233; &#xE9; &eacute;
    "both"     both kinds

### Returns
    A new string with the escapes turned into characters; s is not changed. Text without any comes back as it is.

Write the escaped text in single quotes, so dksh does not read the backslashes first. See also text.toAscii.

\xHH gives one raw byte, so a value above 7F makes text that is not valid UTF-8.

### Example
```dksh
print("${text.fromAscii('caf\u{e9}')}\n")
```
```output
café
```

### Example: web page escapes
```dksh
var page = 'caf&eacute; &#x263A;'
print("${text.fromAscii(page, {form: "html"})}\n")
```
```output
café ☺
```

## text.isAscii
- kind: function
- usage: text.isAscii(s)
- summary: Is every byte of s ASCII?

Ask whether a string holds only ASCII characters: English letters, digits, common punctuation and control characters.

### Arguments
    s   the string to check

### Returns
    true or false. An empty string gives true.

See text.toAscii to convert one, and text.nonAscii to find the first character that is not.

### Example
```dksh
print("${text.isAscii("abc")}\n")
print("${text.isAscii("é")}\n")
```
```output
true
false
```

### Example: checking before saving
```dksh
var name = "résumé.txt"
if (!text.isAscii(name)) {
    print("use ${text.toAscii(name)} instead\n")
}
```
```output
use resume.txt instead
```

## text.isUtf8
- kind: function
- usage: text.isUtf8(s)
- summary: Is s valid UTF-8?

UTF-8 is the usual way of storing text as bytes. A file may hold other things, such as pictures or text in an old encoding. This asks whether the bytes of s are valid UTF-8.

### Arguments
    s   the string to check

### Returns
    true or false. An empty string gives true.

If it is not UTF-8 but you know the encoding, text.decode converts it.

### Example
```dksh
print("${text.isUtf8("héllo")}\n")
```
```output
true
```

### Example: spotting a file in another encoding
```dksh
file.write("old.txt", bytes.fromInts([99, 97, 102, 233]))
var content = file.read("old.txt")
if (!text.isUtf8(content)) {
    print("${text.decode(content, "latin1")}\n")
}
```
```output
café
```

## text.nonAscii
- kind: function
- usage: text.nonAscii(s)
- summary: The first character that is not ASCII, or null.

Finds the first character that is not ASCII (not an English letter, digit or common punctuation), to check before saving a file as ASCII.

### Arguments
    s   the string to search

### Returns
    null when all of s is ASCII. Otherwise a map about the first character that is not:
    index       its position in bytes, from 0
    line        its line, from 1
    column      its place in that line, in characters, from 1
    codepoint   its Unicode number; null for a byte that is not valid UTF-8
    char        the character itself, a string; null for a byte that is not valid UTF-8

More: man dksh-language.

### Example
```dksh
var where = text.nonAscii("ab\nc é")
print("line ${where.line}, column ${where.column}: ${where.char}\n")
```
```output
line 2, column 3: é
```

### Example: when all is well
```dksh
if (text.nonAscii("plain text") == null) {
    print("safe to save\n")
}
```
```output
safe to save
```

## text
- kind: group
- usage: text.NAME(...)
- summary: Work on strings.

The functions whose names start with "text." work on strings. A string is a piece of text in quotes, such as "Hello".

    var name = "report.txt"
    text.upper(name)

A function does not change the string you give it; it gives back a new one, which you keep in a variable or print.

Type `help text.NAME` to read about one, for example `help text.split`.

To ask whether one string holds another, you can write `"b" in "abc"` (true). The word `in` also asks whether a list holds a value or a map has a key. text.contains is the same test as a function. text.startsWith and text.endsWith test the two ends. See `help strings` for quoting.

### Example
```dksh
var name = "report.txt"
if (".txt" in name) {
    print("${text.upper(name)}\n")
}
```
```output
REPORT.TXT
```

## bytes
- kind: group
- usage: bytes.NAME(...)
- summary: Strings counted in bytes, for binary data.

The functions whose names start with "bytes." treat a string as a row of bytes. A byte is a number from 0 to 255; files and network data are made of them.

Text functions count characters, and one character can take several bytes: len("é") is 1 but bytes.len("é") is 2.

Use these for sizes on disk and for binary files (files that are not text, such as pictures). Positions, called offsets, start at 0.

    size          bytes.len, bytes.formatSize
    pick out      bytes.slice, bytes.get, bytes.u8 u16 u32 u64
    convert       bytes.toInts, bytes.fromInts, bytes.hex,
                  bytes.fromHex
    fixed layouts bytes.pack, bytes.unpack

Type `help bytes.NAME` to read about one.

### Example
```dksh
var word = "héllo"
print("${len(word)} characters, ${bytes.len(word)} bytes\n")
print("${bytes.toInts("Hi")}\n")
```
```output
5 characters, 6 bytes
[72, 105]
```

## bytes.len
- kind: function
- usage: bytes.len(s)
- summary: Length in bytes.

Find how many bytes a string takes, for example the size it will have in a file or when sent over a network.

### Arguments
    s   the string to measure

### Returns
    A whole number of bytes, 0 for "".

len() counts characters instead. In UTF-8, the usual way of storing text, a letter with an accent takes 2 bytes, so the two can differ.

### Example
```dksh
print("${bytes.len("é")}\n")
```
```output
2
```

### Example: characters and bytes side by side
```dksh
var word = "naïve"
print("${len(word)} characters, ${bytes.len(word)} bytes\n")
```
```output
5 characters, 6 bytes
```

## bytes.random
- kind: function
- usage: bytes.random(n)
- summary: n random bytes from the system, as a binary string.

Random bytes from the system's random source, never from math.seed.

### Arguments
    n   how many bytes, 0 to 1048576

### Returns
    A string of n bytes. They are not text: show them with bytes.hex or base64.encode. 0 gives "".

More: man dksh-language.

### Example
```dksh
print("${bytes.len(bytes.random(16))}\n")
```
```output
16
```

### Example: as hexadecimal text
```dksh
print("${len(bytes.hex(bytes.random(8)))}\n")
```
```output
16
```

## bytes.slice
- kind: function
- usage: bytes.slice(s, start, length = the rest)
- summary: Bytes of s.

Take a piece of a string by byte positions, for reading binary data (data that is not text).

### Arguments
    s        the string
    start    the first byte, counting from 0; negative counts from the end
    length   how many bytes (default all the rest)

### Returns
    A string of those bytes; s is not changed. It is "" when start is the end of s or length is 0.

Unlike text.slice, a start outside the string, or more bytes than there are, is an error. Cutting inside a character gives bytes that are not valid text.

### Example
```dksh
print("${bytes.slice("abcd", 1, 2)}\n")
```
```output
bc
```

### Example: from a position to the end, and from the end
```dksh
print("${bytes.slice("abcd", 2)}\n")
print("${bytes.slice("abcd", -1)}\n")
```
```output
cd
d
```

## bytes.formatSize
- kind: function
- usage: bytes.formatSize(n, {si: false})
- summary: A size as "1.5 KiB", or "1.5 kB" with si: true.

Turns a number of bytes into a size that is easy to read.

### Arguments
    n   the size, a whole number of bytes

### Settings
    si   true: steps of 1000 (kB, MB, GB); false: steps of 1024 (KiB, MiB, GiB) (default false)

### Returns
    A string such as "512 B" or "1.5 KiB": at most one decimal, none when it would be .0. A negative n gets a minus sign.

More: man dksh-language.

### Example
```dksh
print("${bytes.formatSize(1536)}\n")
```
```output
1.5 KiB
```

### Example: both kinds of unit
```dksh
print("${bytes.formatSize(1500, {si: true})}\n")
print("${bytes.formatSize(1048576)}\n")
```
```output
1.5 kB
1 MiB
```

## bytes.get
- kind: function
- usage: bytes.get(s, i)
- summary: The byte at i, from 0 to 255; a negative i counts from the end.

Read one byte of a string as a number.

### Arguments
    s   the string
    i   which byte, counting from 0; -1 is the last

### Returns
    A whole number from 0 to 255.

A position outside the string is an error.

### Example
```dksh
print("${bytes.get("A", 0)}\n")
```
```output
65
```

### Example: the last byte
```dksh
var line = "AB"
print("${bytes.get(line, -1)}\n")
```
```output
66
```

## bytes.toInts
- kind: function
- usage: bytes.toInts(s, start = 0, length = the rest)
- summary: The bytes as a list of numbers.

See a string's bytes as numbers, to find invisible characters.

### Arguments
    s        the string to look at
    start    first byte, from 0 (default 0)
    length   how many bytes (default the rest)

### Returns
    A new list of whole numbers from 0 to 255, one for each byte; s is not changed. [] when there are no bytes to take.

start and length must stay inside the string, otherwise it is an error. Unlike bytes.slice, a negative start is an error. bytes.fromInts does the reverse.

### Example
```dksh
print("${bytes.toInts("Hi!")}\n")
```
```output
[72, 105, 33]
```

### Example: finding a hidden character
```dksh
var line = "ok\r"
print("${bytes.toInts(line)}\n")
```
```output
[111, 107, 13]
```

## bytes.fromInts
- kind: function
- usage: bytes.fromInts(list)
- summary: A string of those bytes, each 0 to 255.

Build a string from numbers, one byte for each. Use it to make binary data.

### Arguments
    list   whole numbers from 0 to 255

### Returns
    A new string of those bytes; the list is not changed. An empty list gives "".

A number outside that range is an error.

bytes.toInts does the reverse.

### Example
```dksh
print("${bytes.fromInts([72, 105])}\n")
```
```output
Hi
```

### Example: writing a small binary file
```dksh
file.write("magic.bin", bytes.fromInts([137, 80, 78, 71]))
print("${bytes.hex(file.read("magic.bin"))}\n")
```
```output
89504e47
```

## bytes.hex
- kind: function
- usage: bytes.hex(s)
- summary: Two lowercase hex digits for each byte.

Show the bytes of a string in hexadecimal ("hex"), a way of writing numbers with the digits 0-9 and a-f that is common for binary data.

### Arguments
    s   the string to show

### Returns
    A new string with two lower case hex digits for each byte, nothing between them; s is not changed. "" gives "".

bytes.fromHex does the reverse.

### Example
```dksh
print("${bytes.hex("Hi")}\n")
```
```output
4869
```

### Example: looking at the first bytes of a file
```dksh
file.write("data.bin", bytes.fromInts([0, 255, 16, 32]))
var data = file.read("data.bin")
print("${bytes.hex(bytes.slice(data, 0, 3))}\n")
```
```output
00ff10
```

## bytes.fromHex
- kind: function
- usage: bytes.fromHex(text)
- summary: The bytes a hex text names; blanks between bytes are fine.

Turn hexadecimal ("hex") text back into bytes. Hex writes each byte as two of the digits 0-9 and a-f.

### Arguments
    text   the hex digits, such as "48 69"; small or capital letters

### Returns
    A string of the bytes; it may not be readable text. Empty or blank text gives "".

Spaces, tabs and new lines may stand between bytes, but not inside one. An odd number of digits, or a character that is not a hex digit, is an error.

### Example
```dksh
print("${bytes.fromHex("48 69")}\n")
```
```output
Hi
```

### Example: seeing the numbers
```dksh
var data = bytes.fromHex("ff0010")
print("${bytes.toInts(data)}\n")
```
```output
[255, 0, 16]
```

## bytes.unpack
- kind: function
- usage: bytes.unpack(layout, s, offset = 0)
- summary: Read numbers and strings from fixed positions, as a list.

Read numbers and strings from fixed places in data, such as the start of a binary file.

### Arguments
    layout   the codes for the fields, see below
    s        the data to read from
    offset   the byte to start at, from 0 (default 0)

The layout codes, one for each field:
    b B  8 bits    h H  16 bits    i I  32 bits    q Q  64 bits
    f d  32, 64 bit decimal        x    skip one byte
    Ns   N bytes of text           Nz   the same, up to a zero byte

Small letters may be negative, and Q is read as a signed number too, so 2^63 and above come out negative. A number before another code repeats it: 2H means HH. Start with < (the default) if a number's smallest byte comes first, > if the biggest does.

### Returns
    A new list with the values in layout order: whole numbers, floats for f and d, strings for Ns and Nz. x adds nothing. s is not changed.

Data shorter than the layout is an error; bytes after it are ignored.

More: man dksh-language.

### Example
```dksh
var data = bytes.fromInts([1, 0, 2, 0])
print("${bytes.unpack("<HH", data)}\n")
```
```output
[1, 2]
```

## bytes.u8
- kind: function
- usage: bytes.u8(s, at)
- summary: The byte at offset at, 0 to 255.

Read one byte as a number. u8 means "unsigned 8-bit": a whole number, never negative.

### Arguments
    s    the data (a string)
    at   the offset: the position in bytes, counting from 0

### Returns
    A whole number from 0 to 255.

An offset outside the string, including a negative one, is an error. It is like bytes.get(s, at), which also counts negative positions from the end, and like the first value of bytes.unpack("B", s, at).

### Example
```dksh
print("${bytes.u8("AB", 1)}\n")
```
```output
66
```

### Example: reading a version number from data
```dksh
var data = bytes.fromInts([80, 75, 3])
print("version ${bytes.u8(data, 2)}\n")
```
```output
version 3
```

## bytes.u16
- kind: function
- usage: bytes.u16(s, at, {big: false})
- summary: Two bytes at offset at as a number, 0 to 65535.

Read a number stored in 2 bytes of binary data (u16: "unsigned 16-bit", never negative).

### Arguments
    s    the data (a string)
    at   where the number starts, in bytes, counting from 0

### Settings
    big   true: the biggest part comes first ("big endian"); false: the smallest (default false). The file format's description says which.

### Returns
    A whole number from 0 to 65535. s is not changed.

Fewer than 2 bytes from at is an error. For several values at once, see bytes.unpack.

### Example
```dksh
var data = bytes.fromInts([1, 2])
print("${bytes.u16(data, 0)}\n")
```
```output
513
```

### Example: the other byte order
```dksh
var data = bytes.fromInts([1, 2])
print("${bytes.u16(data, 0, {big: true})}\n")
```
```output
258
```

## bytes.u32
- kind: function
- usage: bytes.u32(s, at, {big: false})
- summary: Four bytes at offset at as a number, 0 to 4294967295.

Reads a number stored in 4 bytes of binary data (u32: never negative).

### Arguments
    s    the data (a string)
    at   where the number starts, in bytes, counting from 0

### Settings
    big   true: the biggest part comes first ("big endian"); false: the smallest (default false). The file format's description says which.

### Returns
    A whole number from 0 to 4294967295. s is not changed.

Fewer than 4 bytes from at is an error.
More: man dksh-language.

### Example
```dksh
var data = bytes.fromInts([1, 2, 3, 4])
print("${bytes.u32(data, 0)}\n")
```
```output
67305985
```

### Example: big endian, further into the data
```dksh
var data = bytes.fromInts([255, 255, 0, 0, 1, 0])
print("${bytes.u32(data, 2, {big: true})}\n")
```
```output
256
```

## bytes.u64
- kind: function
- usage: bytes.u64(s, at, {big: false})
- summary: Eight bytes at offset at as a number.

Reads a large number stored in 8 bytes of binary data.

### Arguments
    s    the data (a string)
    at   where the number starts, in bytes, counting from 0

### Settings
    big   true: the biggest part comes first ("big endian"); false: the smallest (default false). The file format's description says which.

### Returns
    A whole number. dksh numbers are signed, so 2^63 or more comes out negative. s is not changed.

Fewer than 8 bytes from at is an error.

### Example
```dksh
var data = bytes.fromInts([1, 0, 0, 0, 0, 0, 0, 0])
print("${bytes.u64(data, 0)}\n")
```
```output
1
```

### Example: the other byte order
```dksh
var data = bytes.fromInts([1, 0, 0, 0, 0, 0, 0, 0])
print("${bytes.u64(data, 0, {big: true})}\n")
```
```output
72057594037927936
```

## bytes.pack
- kind: function
- usage: bytes.pack(layout, values)
- summary: Write numbers and strings to a byte string, as a layout says.

Build binary data with fields at fixed places, the reverse of bytes.unpack.

### Arguments
    layout   the codes for the fields, see below
    values   a list with one value for each code (none for x)

The layout codes:
    b B  8 bits    h H  16 bits    i I  32 bits    q Q  64 bits
    f d  32, 64 bit decimal        x    a zero byte
    Ns   N bytes of text (padded with zeros)
    Nz   the same, read back up to a zero byte

Small letters may be negative. 2H means HH and takes two values. Put < first (default, smallest byte first) or > (biggest first).

### Returns
    A new string of bytes laid out as said; the list is not changed.

A value that does not fit, text longer than N, or the wrong number of values is an error, not a silent cut.

### Example
```dksh
var data = bytes.pack(">HB", [258, 7])
print("${bytes.hex(data)}\n")
```
```output
010207
```

## unicode
- kind: topic
- summary: Characters, bytes, UTF-8 and UTF-16.
- aliases: utf-8, utf8, utf-16, utf16, encoding

Unicode gives every character a number, its code point: A is 65, é is 233, あ is 12354. An encoding is the rule for storing those numbers as bytes (numbers 0 to 255).

UTF-8     1 to 4 bytes a character; ASCII stays one byte, the same as ever.
          dksh text is UTF-8, and so are most files on Linux.
UTF-16    2 or 4 bytes a character. Windows files often use it. Two orders:
          utf-16le (low byte first, usual on Windows) and utf-16be.
Latin-1   1 byte a character, only the first 256 (see `help ascii`).

Characters and bytes
    len(s), s[i] and slices count characters. bytes.len(s) counts bytes.

Writing one by number
    "\u{3042}" is あ. text.ord("あ") gives 12354, text.chr(12354) gives あ.

How UTF-16 works
    It counts in units of two bytes. Most characters are one unit. Those above 65535, such as emoji, take two, called a surrogate pair.

    character   code point   utf-16le       utf-16be
    A           U+0041       41 00          00 41
    あ          U+3042       42 30          30 42
    😀          U+1F600      3d d8 00 de    d8 3d de 00

    A file usually starts with a byte order mark (U+FEFF) to say which order it uses: bytes ff fe for little, fe ff for big.

Reading a Windows file
    import "winfiles" as winfiles
    var t = winfiles.read(path)

    It looks at the byte order mark, reads UTF-16 in either order or UTF-8, removes the mark, and takes bytes that are not UTF-8 as Latin-1. Line ends stay as they are, \r\n on Windows. See `help winfiles`.

Converting yourself
    text.decode does not detect anything: you name the encoding.
    var t = text.decode(file.read(path), "utf-16le")
    t = text.trimPrefix(t, "\u{feff}")

    The second line removes the mark, which decode keeps. Left there, ^ and comparisons fail.

    To write a file Windows takes for UTF-16, put the mark first:
    file.write(path, text.encode("\u{feff}" + t, "utf-16le"))

Finding text
    regex works on characters; see the end of `help regex`. The program grep reads bytes: convert a UTF-16 file first.
    iconv -f utf-16 -t utf-8 file | grep 'день'

Things that surprise
    Two spellings    é can be one character, or e and a combining accent. They look the same and are not equal.
    Width            漢 takes two columns on screen: text.width, not len.
    Bad bytes        A byte that is not UTF-8 counts as one character. text.isUtf8(s) checks.

### Example
```dksh
var s = "café あ"
print("${len(s)} characters, ${bytes.len(s)} bytes\n")
print("${text.ord("あ")} ${text.width("漢")}\n")
```
```output
6 characters, 9 bytes
12354 2
```

## ascii
- kind: topic
- summary: The ASCII table and Latin-1.
- aliases: ascii table, latin-1, charset

ASCII is the numbers 0 to 127 for the characters of English text. Latin-1 (ISO 8859-1) is its usual extension to 255, and Unicode uses the same numbers.

In a script
    print("${text.ord("A")}\n")      # 65, the number of a character
    print("${text.chr(65)}\n")        # A, the character with a number
    print("\x41 \u{e9}\n")            # A é, written in a string by hex number

    \x takes two hex digits up to 7F. Above that write \u{...}.

Control characters (0 to 31, and 127)
    dec hex char      dec hex char      dec hex char      dec hex char
      0  00  NUL        9  09  TAB       18  12  DC2       27  1B  ESC
      1  01  SOH       10  0A  LF        19  13  DC3       28  1C  FS
      2  02  STX       11  0B  VT        20  14  DC4       29  1D  GS
      3  03  ETX       12  0C  FF        21  15  NAK       30  1E  RS
      4  04  EOT       13  0D  CR        22  16  SYN       31  1F  US
      5  05  ENQ       14  0E  SO        23  17  ETB      127  7F  DEL
      6  06  ACK       15  0F  SI        24  18  CAN
      7  07  BEL       16  10  DLE       25  19  EM
      8  08  BS        17  11  DC1       26  1A  SUB

    Often used: 0 is \0, 7 rings the bell, 8 is backspace, 9 is \t, 10 is \n (new line), 13 is \r, 27 is \e (escape).

Printable ASCII (32 to 126)
    dec hex char      dec hex char      dec hex char      dec hex char
     32  20  space     56  38  8         80  50  P        104  68  h
     33  21  !         57  39  9         81  51  Q        105  69  i
     34  22  "         58  3A  :         82  52  R        106  6A  j
     35  23  #         59  3B  ;         83  53  S        107  6B  k
     36  24  $         60  3C  <         84  54  T        108  6C  l
     37  25  %         61  3D  =         85  55  U        109  6D  m
     38  26  &         62  3E  >         86  56  V        110  6E  n
     39  27  '         63  3F  ?         87  57  W        111  6F  o
     40  28  (         64  40  @         88  58  X        112  70  p
     41  29  )         65  41  A         89  59  Y        113  71  q
     42  2A  *         66  42  B         90  5A  Z        114  72  r
     43  2B  +         67  43  C         91  5B  [        115  73  s
     44  2C  ,         68  44  D         92  5C  \        116  74  t
     45  2D  -         69  45  E         93  5D  ]        117  75  u
     46  2E  .         70  46  F         94  5E  ^        118  76  v
     47  2F  /         71  47  G         95  5F  _        119  77  w
     48  30  0         72  48  H         96  60  grave    120  78  x
     49  31  1         73  49  I         97  61  a        121  79  y
     50  32  2         74  4A  J         98  62  b        122  7A  z
     51  33  3         75  4B  K         99  63  c        123  7B  {
     52  34  4         76  4C  L        100  64  d        124  7C  |
     53  35  5         77  4D  M        101  65  e        125  7D  }
     54  36  6         78  4E  N        102  66  f        126  7E  ~
     55  37  7         79  4F  O        103  67  g

Latin-1 (160 to 255)
    dec hex char      dec hex char      dec hex char      dec hex char
    160  A0  nbsp     184  B8  ¸        208  D0  Ð        232  E8  è
    161  A1  ¡        185  B9  ¹        209  D1  Ñ        233  E9  é
    162  A2  ¢        186  BA  º        210  D2  Ò        234  EA  ê
    163  A3  £        187  BB  »        211  D3  Ó        235  EB  ë
    164  A4  ¤        188  BC  ¼        212  D4  Ô        236  EC  ì
    165  A5  ¥        189  BD  ½        213  D5  Õ        237  ED  í
    166  A6  ¦        190  BE  ¾        214  D6  Ö        238  EE  î
    167  A7  §        191  BF  ¿        215  D7  ×        239  EF  ï
    168  A8  ¨        192  C0  À        216  D8  Ø        240  F0  ð
    169  A9  ©        193  C1  Á        217  D9  Ù        241  F1  ñ
    170  AA  ª        194  C2  Â        218  DA  Ú        242  F2  ò
    171  AB  «        195  C3  Ã        219  DB  Û        243  F3  ó
    172  AC  ¬        196  C4  Ä        220  DC  Ü        244  F4  ô
    173  AD  shy      197  C5  Å        221  DD  Ý        245  F5  õ
    174  AE  ®        198  C6  Æ        222  DE  Þ        246  F6  ö
    175  AF  ¯        199  C7  Ç        223  DF  ß        247  F7  ÷
    176  B0  °        200  C8  È        224  E0  à        248  F8  ø
    177  B1  ±        201  C9  É        225  E1  á        249  F9  ù
    178  B2  ²        202  CA  Ê        226  E2  â        250  FA  ú
    179  B3  ³        203  CB  Ë        227  E3  ã        251  FB  û
    180  B4  ´        204  CC  Ì        228  E4  ä        252  FC  ü
    181  B5  µ        205  CD  Í        229  E5  å        253  FD  ý
    182  B6  ¶        206  CE  Î        230  E6  æ        254  FE  þ
    183  B7  ·        207  CF  Ï        231  E7  ç        255  FF  ÿ

    nbsp is a space that does not break a line; shy is a hyphen shown only where a line breaks; grave is the backtick.

128 to 159 are more control characters and are not listed. Other sets also call themselves extended ASCII, such as the DOS box-drawing one (code page 437); their numbers above 127 differ.

text.toAscii turns accented text into plain ASCII.

### Example
```dksh
var code = text.ord("a")
print("${code} ${text.chr(code - 32)}\n")
```
```output
97 A
```

## regex.test
- kind: method
- usage: pattern.test(s)
- summary: Does the pattern match anywhere in s?

This is a method: you call it on a pattern you made, not on the word regex. The word before the dot is your variable.
    var pattern = regex('\d+')
    pattern.test(s)

### Arguments
    pattern   the pattern object, from regex()
    s         the string to search

### Returns
    true if the pattern fits somewhere in s, otherwise false. s is not changed.

It may match any part of s. To require the whole string, start the pattern with ^ and end it with $.
More: man dksh-language.

### Example
```dksh
var pattern = regex('\d')
print("${pattern.test("room 4")}\n")
```
```output
true
```

## regex.match
- kind: method
- usage: pattern.match(s)
- summary: The first match with its groups, or null.

This is a method: you call it on a pattern you made, not on the word regex. The word before the dot is your variable.
    var pattern = regex('\d+')
    pattern.match(s)

### Arguments
    pattern   the pattern object, from regex()
    s         the string to search

### Returns
    null ("no value") if nothing fits, so check first. Otherwise a map about the first match:
    m[0]         all the text that matched
    m[1], m[2]   the text of each ( ) group; null if it took no part
    m.NAME       for a group written (?<NAME>...), its text under that name, or null
    m.start      where the match begins, in characters from 0
    m.end        the position just after its last character

s is not changed.

### Example
```dksh
var pattern = regex('(\w+)=(\d+)')
var m = pattern.match("port=80")
print("${m[1]} is ${m[2]}\n")
```
```output
port is 80
```

### Example: handling no match
```dksh
var m = regex('\d+').match("no numbers")
if (m == null) {
    print("nothing found\n")
}
```
```output
nothing found
```

## regex.matchAll
- kind: method
- usage: pattern.matchAll(s)
- summary: Every match.

This is a method: you call it on a pattern you made, not on the word regex. The word before the dot is your variable.
    var pattern = regex('\d+')
    pattern.matchAll(s)

Find every place where a pattern fits, not only the first.

### Arguments
    pattern   the pattern object, from regex()
    s         the string to search

### Returns
    A list with one map per match, in order; [] when there is no match. s is not changed.
    Each map is as regex.match gives: "0" the text found, "1", "2" and so on the groups (null if one took no part), named groups under their names, start and end in characters.

Matches do not overlap.

### Example
```dksh
var pattern = regex('\d+')
var found = pattern.matchAll("3 apples and 12 pears")
print("${len(found)}\n")
```
```output
2
```

### Example: adding up all the numbers in a line
```dksh
var total = 0
for (m in regex('\d+').matchAll("3 apples and 12 pears")) {
    total = total + int(m[0])
}
print("${total}\n")
```
```output
15
```

## regex.replace
- kind: method
- usage: pattern.replace(s, replacement, count = all)
- summary: Replace matches; $1 is the first group.

This is a method: you call it on a pattern you made, not on the word regex. The word before the dot is your variable.
    var pattern = regex('\d+')
    pattern.replace(s, ...)

Change every part of a string that fits a pattern.

### Arguments
    pattern       the pattern object, from regex()
    s             the string to search
    replacement   a string to put in place of each match, or a function (see below)
    count         replace only the first count matches, 0 or more (default all)

In a replacement string, written in single quotes:
    $0       the whole match
    $1, $2   group 1, group 2 (write ${1} if text follows)
    ${name}  a named group; write it with braces, plain $name is not read
    $$       a dollar sign

A function is called with the match (a map, as regex.match gives) and must return a string. A group that does not exist, or took no part, is replaced by nothing.

### Returns
    A new string; s is not changed. With no match, or count 0, it reads the same as s.

### Example
```dksh
var text = "item 7"
var pattern = regex('(\d+)')
var marked = pattern.replace(text, '<$1>')
print("before: ${text}\n")
print("after:  ${marked}\n")
```
```output
before: item 7
after:  item <7>
```

### Example: calculating the replacement
```dksh
var text = "a1 b22"
var pattern = regex('\d+')
var doubled = pattern.replace(text, m => "${int(m[0]) * 2}")
print("before: ${text}\n")
print("after:  ${doubled}\n")
```
```output
before: a1 b22
after:  a2 b44
```

## regex.split
- kind: method
- usage: pattern.split(s, limit = all)
- summary: Cut s at each match.

This is a method: you call it on a pattern you made, not on the word regex. The word before the dot is your variable.
    var pattern = regex('\d+')
    pattern.split(s)

Cuts a string wherever a pattern fits, when the separator varies. (For a fixed one, text.split is simpler.)

### Arguments
    pattern   the pattern object, from regex(); it matches the separators
    s         the string to cut
    limit     the most pieces, 1 or more; the last holds the rest (default no limit)

### Returns
    A new list of strings; s is not changed. With no match it is [s], so "" gives [""].
    Separators are dropped, as is text matched by groups. A separator at the start or end gives an empty piece.

A pattern that can match nothing, such as x*, cuts between characters but not at the two ends.
More: man dksh-language.

### Example
```dksh
var pattern = regex('\s+')
print("${pattern.split("a  b c")}\n")
```
```output
["a", "b", "c"]
```

### Example: several kinds of separator
```dksh
var pattern = regex('\s*[,;]\s*')
print("${pattern.split("red, green ;blue")}\n")
```
```output
["red", "green", "blue"]
```

## strings
- kind: topic
- summary: Quoting and interpolation.

A string is a piece of text between quotes:

    "double"        ${...} and $name become values; \n and such work
    'single'        taken exactly as written (no ' inside)
    """triple"""    like double, over several lines

Putting a value into text (interpolation):
    $name            the variable name
    ${name}s         braces show where the name ends
    ${count + 1}     any calculation or call

Escapes: \n new line, \t tab, \\ backslash, \" quote, \$ dollar, \e or \033 the escape character (see `help color`).

In a """ string the first newline, a last line with only the quotes, and the indentation all lines share are removed. Lengths are in characters: len("héllo") is 5. For an environment variable write ${env.HOME}.

More: man dksh-language.

### Example
```dksh
var name = "Ann"
print("Hello $name\n")
print('Hello $name', "\n")
```
```output
Hello Ann
Hello $name 
```
