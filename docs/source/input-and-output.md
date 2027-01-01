# Input and output

## echo
- kind: command
- usage: echo [-neE] [WORD...]
- summary: Write the words, separated by spaces, and a newline.

Show text on the screen, followed by a newline (the invisible character that ends a line).

A WORD is one piece of text after echo. Several spaces between two words come out as one; put quotes around text to keep it as one word with its spaces.

Options, before the words:
    -n   leave out the newline
    -e   read backslash escapes, such as \n (new line) and \t (tab)
    -E   do not read them (the normal way)

In single quotes a backslash stays, and needs -e to be read. `--` is printed like any word. In a script, use print(...) to write values.
If the text cannot be written (a full disk), echo fails.

More, with all the escapes: man dksh-language.

### Example
```dksh
echo Hello Ann
echo -n 'Working... '
echo done
```
```output
Hello Ann
Working... done
```

## print
- kind: function
- usage: print(...)
- summary: Write the arguments with one space between them. It adds no newline: end a line with \n.

Shows its arguments, with one space between each.

### Returns
    Nothing (null): the text is written to standard output. If it cannot be written (a full disk), the script stops with an error.

It does not end the line: write \n (new line) inside double quotes. In single quotes \n stays as two characters.

To put a value inside text, write ${...} in a double-quoted string, as below.

Related: echo ends the line itself; printErr writes to standard error (where error messages go).
More: man dksh-language.

### Example
```dksh
var name = "Ann"
print("Hello ${name}!\n")
```
```output
Hello Ann!
```

### Example: several arguments get one space between them
```dksh
var files = ["a.txt", "b.txt"]
print("Found", len(files), "files:", files, "\n")
```
```output
Found 2 files: ["a.txt", "b.txt"] 
```

## printErr
- kind: function
- usage: printErr(...)
- summary: Like print, to standard error.

Use it for warnings and error messages. Like print, it puts one space between arguments and adds no newline.

### Returns
    Nothing (null): the text is written to standard error.

Standard output is for results, standard error for messages to the person. When output is saved to a file or passed to another command, only standard output goes there.

### Example
```dksh
printErr("careful: the disk is almost full\n")
print("done\n")
```
```output
done
```

### Example: keeping messages out of a saved file
```dksh
fn report() {
    printErr("writing the report\n")
    print("total: 3\n")
}

report > report.txt
cat report.txt
```
```output
total: 3
```

## format
- kind: topic
- summary: Formatting a value in a string: ${value:spec}.
- aliases: printf, sprintf

Choose how a value looks inside a double-quoted string.

Write ${value:spec}. The spec, after the colon, says how:

    ${price:.2f}    2 digits after the point
    ${name:-10}     padded with spaces to 10 wide, on the right
    ${count:05}     padded with zeros to 5 digits

The parts, all optional, in this order:
    flags       - left   + show plus   space   # 0x/0b/0   0 zeros
    width       least number of columns (up to 1000)
    .precision  digits after the point, or most characters of a text
    type        d whole   x X hex   o octal   b binary
                f decimal   e exponent   g shorter of f and e
                c character from its number   s text

You may leave the type out when the value settles it; a whole number with a precision needs it: ${n:.2f}. A spec that does not fit the value is an error.

More: man dksh-language.

Text and numbers are right-aligned by default; a - in front left-aligns. A negative number in x, o or b shows its 64-bit form. A half rounds away from zero: 2.5 with .0f is 3.

### Example
```dksh
print("Total: ${3.5:.2f} euros\n")
```
```output
Total: 3.50 euros
```

### Example: lining up columns
```dksh
var stock = [["apples", 7], ["bananas", 120]]
for (row in stock) {
    print("${row[0]:-10}|${row[1]:5}\n")
}
```
```output
apples    |    7
bananas   |  120
```

## input
- kind: function
- usage: input(prompt = "")
- summary: Read a line from standard input; null at its end.

Waits for one line and gives it to your script.

### Arguments
    prompt   a string written to standard output before waiting (default none)

### Returns
    A string: the line typed or read, without its line ending (a Windows ending, CR LF, goes whole). An empty line gives "".
    A last line that has no line ending is still returned.
    null ("no value") when nothing is left to read; `orelse` gives a value to use instead.

It reads "standard input": the keyboard, a file or another command's output.

The result is always text: use int(...) to calculate with it. For a password use term.readPassword.
More: man dksh-language.

### Example
```dksh
var name = input() orelse "stranger"
print("Hello ${name}\n")
```
```output
Hello stranger
```

## readStdin
- kind: function
- usage: readStdin()
- summary: All of standard input as a string.

Read all that is sent into your script, as one string with its newlines.

### Returns
    A string with everything that was left to read, newlines included.
    An empty string "" when there is nothing to read.

"Standard input" is the keyboard, a file (`< file`) or a pipe (the `|` that passes one command's output to the next). At the keyboard, it waits until you press Ctrl-D on an empty line.

To read one line at a time, use input() or file.lines().

### Example
```dksh
var text_in = readStdin()
print("received ${len(text_in)} characters\n")
```
```output
received 0 characters
```

### Example: reading a whole file that is sent in
```dksh
echo apple > fruit.txt

fn show() {
    print(readStdin())
}

cat fruit.txt | show
```
```output
apple
```

## redirection
- kind: topic
- summary: Files and streams.

Send what a command writes into a file, or give a command input.

A command reads "standard input", writes results to "standard output" and errors to "standard error". Write these after the command:

    > file      results go into file, replacing what was there
    >> file     add results to the end of file
    < file      read file as input
    2> file     errors go into file (2>> adds)
    &> file     results and errors both go into file (&>> adds)
    2>&1        errors go wherever results are going now
    <<< word    read this text as input (a newline is added)

`> file` alone empties the file, or makes it. If a file cannot be opened,
the command does not run and the script stops with an error; try catches it.
Careful: > empties an existing file without asking.
Write `> file 2>&1` in that order.

More: man dksh-language.

There is no >&2 (use printErr), no 3> and no way to redirect a call such as print(...) (use file.write or file.append). The order matters: 2>&1 > f sends the errors to the screen and the results to f.

### Example
```dksh
echo apples > list.txt
echo pears >> list.txt
cat < list.txt
```
```output
apples
pears
```
