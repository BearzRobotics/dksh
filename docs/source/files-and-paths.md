# Files and paths

## exists
- kind: function
- usage: exists(path)
- summary: Is there anything at path?

True when there is anything with that name: a file, a directory (folder), a device.

### Arguments
    path   the name to look for

### Returns
    true or false: true when something has that name

One that does not start with / is looked for in the current directory. An empty name is false.

A symbolic link (a file that points to another name) is followed: if its target is gone, exists says false. See isLink.

### Example
```dksh
file.write("notes.txt", "")
print("${exists("notes.txt")} ${exists("missing.txt")}\n")
```
```output
true false
```

### Example: make a file only when it is not there yet
```dksh
for (run in 0..2) {
    if (exists("settings.txt")) {
        print("keeping the old settings\n")
    } else {
        file.write("settings.txt", "colour=blue\n")
        print("made new settings\n")
    }
}
```
```output
made new settings
keeping the old settings
```

## isFile
- kind: function
- usage: isFile(path)
- summary: Is path a file?

Asks whether path is an ordinary file, the kind that holds text or data. A directory (folder) is not a file, and neither is a device.

### Arguments
    path   the name to look at

### Returns
    true or false: true for an ordinary file; false for anything else, and for a name that does not exist

A symbolic link (a file that only points to another name) is followed, so a link to a file counts as a file.

### Example
```dksh
file.write("notes.txt", "")
print("${isFile("notes.txt")}\n")
```
```output
true
```

### Example: a directory and a missing name are not files
```dksh
file.mkdir("photos")
print("${isFile("photos")} ${isFile("missing")}\n")
```
```output
false false
```

## isDir
- kind: function
- usage: isDir(path)
- summary: Is path a directory (folder)?

Asks whether path is a directory (the same thing as a folder). "." means the current directory.

### Arguments
    path   the name to look at

### Returns
    true or false: true for a directory; false for anything else, and for a name that does not exist

A symbolic link (a file that only points to another name) is followed, so a link to a directory counts. To ask about the link itself use isLink or path.type.

### Example
```dksh
file.mkdir("photos")
print("${isDir("photos")}\n")
```
```output
true
```

### Example: tell files and directories apart
```dksh
file.mkdir("things")
file.write("things/list.txt", "")
print("${isDir("things")} ${isDir("things/list.txt")}\n")
```
```output
true false
```

## isLink
- kind: function
- usage: isLink(path)
- summary: Is path itself a symbolic link (symlink)?

Asks whether path itself is a symbolic link (also called a symlink): a small file that only points to another name, like a shortcut.

### Arguments
    path   the name to look at

### Returns
    true or false: true when path is a symbolic link; false otherwise, also when nothing is there

isFile, isDir and exists follow a link and answer about what it points to; isLink does not follow it. So a link that points to nothing is a link, although exists says false for it.

### Example
```dksh
ln -s nowhere shortcut
print("${isLink("shortcut")} ${exists("shortcut")}\n")
```
```output
true false
```

### Example: a link to a file is both a link and a file
```dksh
file.write("real.txt", "")
ln -s real.txt shortcut
print("${isLink("shortcut")} ${isFile("shortcut")} ${isLink("real.txt")}\n")
```
```output
true true false
```

## file.read
- kind: function
- usage: file.read(path)
- summary: The whole file as a string.

Reads a whole file at once and gives it back as one string, line breaks included. For a very large file, or to work line by line, see help file.lines.

### Arguments
    path   the file to read

### Returns
    a string with the whole contents of the file; "" for an empty file

A file that is missing, unreadable or a directory stops the script with an error. Catch it with try and catch, or test first with exists(path) or isFile(path).

### Example
```dksh
file.write("greeting.txt", "hello\n")
var words = file.read("greeting.txt")
print(words)
```
```output
hello
```

### Example: handle a file that is not there
```dksh
var name = "guest"
try {
    name = file.read("username.txt")
} catch (e) {
    print("no username file, using a default\n")
}
print("hi ${name}\n")
```
```output
no username file, using a default
hi guest
```

## file.readAt
- kind: function
- usage: file.readAt(path, offset, length)
- summary: A piece of a file or device, from a byte offset.

Reads only a piece of a very large file, or of a device such as /dev/sda.

### Arguments
    path     the file or device to read
    offset   where to start, in bytes from 0
    length   the most bytes to read, up to 1 GiB

### Returns
    a string of the bytes read: at most length, fewer at the end of the file, "" when offset is past it

To turn bytes into numbers see help bytes.unpack.
More: man dksh-language.

### Example
```dksh
file.write("digits.txt", "0123456789")
print("${file.readAt("digits.txt", 3, 4)}\n")
```
```output
3456
```

### Example: near and past the end of the file
```dksh
file.write("digits.txt", "0123456789")
var tail = file.readAt("digits.txt", 8, 10)
var nothing = file.readAt("digits.txt", 20, 5)
print("${tail} ${len(nothing)}\n")
```
```output
89 0
```

## file.write
- kind: function
- usage: file.write(path, text)
- summary: Write text to a file, replacing it.

The file is made when it is missing. When it is already there it is emptied first, so the old text is gone for good; use file.append to add to it instead.

No newline is added: write "line\n" to end a line. The folders above the file must exist; make them with file.mkdir.

The contents must be text: a number is an error. Writing to a link writes to its target. The file is rewritten in place, so a crash half way can leave half a file.

### Arguments
    path   the file's name, as text
    text   what to put in it; use str(x) or "${x}" for a number

### Returns
    null: nothing comes back; it is run for its effect, and a failure is an error

### Example
```dksh
file.write("greeting.txt", "hello\n")
print(file.read("greeting.txt"))
```
```output
hello
```

### Example: writing again replaces the old text
```dksh
file.write("colour.txt", "red")
file.write("colour.txt", "green")
print("${file.read("colour.txt")}\n")
```
```output
green
```

## file.append
- kind: function
- usage: file.append(path, text)
- summary: Add text to the end of a file.

Adds text to the end of a file and keeps what was already there. Use it for logs and lists that grow.

The file is made when it is missing. The directory (folder) it is in must exist.

No newline (end of line mark) is added, so end each piece with "\n" to keep one item per line; without it the pieces run together.

### Arguments
    path   the file's name, as text
    text   what to add, as text

### Returns
    null: nothing comes back; it is run for its effect, and a failure is an error

### Example
```dksh
file.write("word.txt", "sun")
file.append("word.txt", "flower")
print("${file.read("word.txt")}\n")
```
```output
sunflower
```

### Example: keep a list with one item per line
```dksh
file.append("shopping.txt", "milk\n")
file.append("shopping.txt", "bread\n")
print(file.read("shopping.txt"))
```
```output
milk
bread
```

## glob
- kind: function
- usage: glob(pattern)
- summary: Sorted paths matching the pattern.

Find the files whose names fit a pattern, such as every name ending in .txt.

### Arguments
    pattern   the wildcard pattern, with *, ? or [ ]

### Returns
    a list of the matching paths (strings), sorted; [] when nothing matches

In the pattern (text in quotes):
    *        any run of characters (also none)
    ?        exactly one character
    [abc]    one of these; [a-z] a range; [!x] anything but x

It may include directories: "photos/*.jpg".

Hidden names (starting with a dot) need a pattern that starts with a dot. There is no ** for all folders below, and ~ is not replaced (use path.expand first).

Capital letters matter. {a,b} is not understood. A pattern that ends in / matches folders only. A link whose target is missing is not found; use file.list.

### Example
```dksh
file.write("b.log", "")
file.write("a.log", "")
file.write("notes.txt", "")
print("${glob("*.log")}\n")
```
```output
["a.log", "b.log"]
```

## cwd
- kind: function
- usage: cwd()
- summary: The working directory.

Tells you the current directory: the folder the script is working in, where a name such as "notes.txt" is looked for. It is what the program pwd prints.

It takes no arguments (nothing goes between the parentheses). The cd command changes it.

### Returns
    a string: the full path of the current directory

### Example
```dksh
cd /
print("${cwd()}\n")
```
```output
/
```

### Example: remember where you are
```dksh
var start = cwd()
file.mkdir("work")
cd work
print("${path.base(cwd())}\n")
cd $start
print("${cwd() == start}\n")
```
```output
work
true
```

## file.lines
- kind: function
- usage: file.lines(path = "-")
- summary: The lines of a file, or of standard input.

Gives the lines of a text file, without the end-of-line marks (a Windows ending, CR LF, goes whole).

### Arguments
    path   the file to read; "-" (default) is standard input

### Returns
    a list of strings, one per line, without the line endings; [] for an empty file or input

With no path, or "-", it reads standard input: piped text, or what you type, ended with Ctrl-D. A missing file is an error you can catch.
More: man dksh-language.

One final line break does not make an extra empty item.

### Example
```dksh
file.write("fruit.txt", "apple\npear\n")
print("${file.lines("fruit.txt")}\n")
```
```output
["apple", "pear"]
```

### Example: number each line
```dksh
file.write("todo.txt", "wash\ncook\n")
var n = 0
for (line in file.lines("todo.txt")) {
    n += 1
    print("${n}. ${line}\n")
}
```
```output
1. wash
2. cook
```

## file.mkdir
- kind: function
- usage: file.mkdir(path)
- summary: Make a directory and the parents it lacks.

Missing directories above it are made too.

### Arguments
    path   the directory to make

### Returns
    null: nothing comes back; it is run for its effect, and a failure is an error

It does nothing when the directory is already there. It is an error when path, or one of its parents, is a file, or when you may not write there.

More: man dksh-language.

### Example
```dksh
file.mkdir("a/b/c")
print("${isDir("a/b/c")}\n")
```
```output
true
```

### Example: calling it again is harmless, a file in the way is not
```dksh
file.mkdir("logs")
file.mkdir("logs")
file.write("notes", "")
try {
    file.mkdir("notes")
} catch (e) {
    print("notes is already a file\n")
}
```
```output
notes is already a file
```

## file.lock
- kind: function
- usage: file.lock(path, fn, {timeout, shared})
- summary: Run fn while holding a lock on a file, so that scripts take turns.

Two scripts that change the same file at once spoil it; inside file.lock only one does the work at a time.

The lock is dropped when fn ends, also by an error, exit or a killed script.

A lock not got in time raises a LockError, as does locking the same file twice in one script (unless both are shared).
The lock is advisory: it stops only those who ask for it. flock is not reliable on every network file system, so use a local disk.

More: man dksh-language.

The folder of path must exist.

### Arguments
    path   the lock file, only a marker; it is made when missing and never removed
    fn     the work: a function taking no arguments, as fn() { ... }

### Settings
    timeout   seconds to wait for the lock; 0 tries once (default: wait for ever)
    shared    true lets other shared locks in, for readers (default false)

### Returns
    what fn returns (null when it returns nothing)

### Example
```dksh
var answer = file.lock("job.lock", fn() {
    return 42
})
print("${answer}\n")
```
```output
42
```

## file.copy
- kind: function
- usage: file.copy(src, dst)
- summary: Copy a file; dst may be a directory.

Makes a second copy of a file.

A file already at the new name is replaced without asking; check with exists first if that would be a loss. A new file gets the permissions of src, less what your umask removes; a file that is replaced keeps its own. A symbolic link as src is copied as what it points to. A link as dst that points at nothing is refused, not written through.

A missing src, a directory as src, the same file twice or an unwritable dst is an error. To copy whole folders, run cp -r.

### Arguments
    src   the file to copy
    dst   where the copy goes; into a directory, it keeps its name

### Returns
    null: nothing comes back; it is run for its effect, and a failure is an error

### Example
```dksh
file.write("letter.txt", "dear Ann\n")
file.copy("letter.txt", "backup.txt")
print(file.read("backup.txt"))
```
```output
dear Ann
```

## file.move
- kind: function
- usage: file.move(src, dst)
- summary: Rename or move a file or directory; dst may be a directory.

Renames or moves a file or folder, like the program mv.

### Arguments
    src   the file or folder to move
    dst   its new name, or a folder to put it in

### Returns
    null: nothing comes back; it is run for its effect, and a failure is an error

When dst is a folder, src is put inside it. A file or link already at dst is replaced without asking.

A file moved to another disk is copied, then removed; a folder or a link cannot be. A missing src is an error.
More: man dksh-language.

### Example
```dksh
file.write("draft.txt", "1")
file.move("draft.txt", "final.txt")
print("${exists("draft.txt")} ${file.read("final.txt")}\n")
```
```output
false 1
```

### Example: move a file into a folder
```dksh
file.write("photo.jpg", "")
file.mkdir("pictures")
file.move("photo.jpg", "pictures")
print("${file.list("pictures")}\n")
```
```output
["photo.jpg"]
```

## file.remove
- kind: function
- usage: file.remove(path)
- summary: Remove a file, a link or an empty directory.

Deletes one file, one symbolic link (a shortcut to another name) or one empty directory. There is no undo and no trash can.

### Arguments
    path   the file, link or empty directory to delete

### Returns
    null: nothing comes back; it is run for its effect, and a failure is an error

A directory that still has things in it is not removed; to remove a whole tree, on purpose, run rm -r. For a link, what it points to stays. It is an error when nothing has that name; test with exists(path) first.

### Example
```dksh
file.write("old.txt", "")
file.remove("old.txt")
print("${exists("old.txt")}\n")
```
```output
false
```

### Example: remove it only if it is there
```dksh
if (exists("cache.txt")) {
    file.remove("cache.txt")
}
print("clean\n")
```
```output
clean
```

## file.list
- kind: function
- usage: file.list(dir)
- summary: The names in a directory, sorted.

Tells you what is inside a directory (folder).

### Arguments
    dir   the directory to look in

### Returns
    a list of the names (strings), sorted; [] for an empty directory

The names are not full paths. They are sorted by their bytes (capitals come first). Hidden names are included; . and .. are not. Links are not followed. For a full path use path.join(dir, name).

A path that is not a readable directory is an error.

For sizes and times use ls, which gives records. To pick names by a pattern use glob.

### Example
```dksh
file.mkdir("pets")
file.write("pets/dog", "")
file.write("pets/cat", "")
print("${file.list("pets")}\n")
```
```output
["cat", "dog"]
```

## file.walk
- kind: function
- usage: file.walk(dir, settings = {})
- summary: Every path under a directory, at any depth, sorted.

Lists a folder and everything inside it, as the program find does.

For "." the paths are just the path inside, without "./". A folder comes before what it holds; the names in each folder are in byte order. Links are listed but never followed, so a link to a folder inside dir is not entered. A link given as dir itself is walked. A folder you cannot read below the top is skipped. A top folder that cannot be read is an error.
More: man dksh-language.

### Arguments
    dir        the directory; "." is the current one
    settings   optional map of the settings below

### Settings
    type     "file", "dir", "link" or "any"; only that kind is listed (default "any": everything)
    depth    how many levels to go down, 1 or more; 1 is what file.list shows (default: no limit)
    hidden   false leaves out names that start with a dot, and does not go into such folders (default true)

### Returns
    a list of paths (strings): dir joined with the path inside it; [] when there is nothing to list

### Example
```dksh
file.mkdir("proj/src")
file.write("proj/main.dksh", "")
file.write("proj/src/util.dksh", "")
print("${file.walk("proj")}\n")
```
```output
["proj/main.dksh", "proj/src", "proj/src/util.dksh"]
```

### Example: only files, two levels down
```dksh
file.mkdir("proj/src/deep")
file.write("proj/main.dksh", "")
file.write("proj/src/util.dksh", "")
file.write("proj/src/deep/x", "")
print("${file.walk("proj", {type: "file", depth: 2})}\n")
```
```output
["proj/main.dksh", "proj/src/util.dksh"]
```

## file.chmod
- kind: function
- usage: file.chmod(path, mode)
- summary: Set the permission bits of a file or folder.

Does what the program chmod does with a number.

The bits are set exactly, not changed by the umask. Only the owner or root may change them.
More: man dksh-language.

Write the mode in octal, with 0o: file.chmod(path, 0o644). Plain 644 is the decimal number 644, which is not what you want.

### Arguments
    path   the file or folder (a link is followed)
    mode   a whole number from 0 to 0o7777, written in octal: 0o644, 0o755

### Returns
    null: nothing comes back; it is run for its effect, and a failure is an error

### Example
```dksh
file.write("run.sh", "echo hi\n")
file.chmod("run.sh", 0o755)
print("${path.stat("run.sh").perms}\n")
```
```output
0755
```

### Example: make a file private
```dksh
file.write("key.txt", "secret")
file.chmod("key.txt", 0o600)
print("${path.stat("key.txt").perms}\n")
```
```output
0600
```

## file.chown
- kind: function
- usage: file.chown(path, uid, gid)
- summary: Set the owner and group of a file or folder.

Does what the program chown does with numbers.

Only root may give a file to someone else. The ids come from path.stat (uid, gid) or sys.uid().
More: man dksh-language.

### Arguments
    path   the file or folder (a link is followed)
    uid    the user id, or null to leave the owner as it is
    gid    the group id, or null to leave the group as it is

### Returns
    null: nothing comes back; it is run for its effect, and a failure is an error

### Example
```dksh
file.write("note.txt", "")
file.chown("note.txt", sys.uid(), null)
print("owner kept\n")
```
```output
owner kept
```

## file.symlink
- kind: function
- usage: file.symlink(target, link)
- summary: Make a symbolic link.

Makes link a symbolic link that holds the text target, as ln -s target link does.

### Arguments
    target   the text the link points to
    link     the name of the link to make

### Returns
    null: nothing comes back; it is run for its effect, and a failure is an error

The target is kept as written and is not checked: it may be missing, and a relative one is read from the folder of the link. A link that already exists is an error.
More: man dksh-language.

### Example
```dksh
file.write("real.txt", "hi")
file.symlink("real.txt", "alias.txt")
print("${file.read("alias.txt")} ${path.type("alias.txt")}\n")
```
```output
hi link
```

## file.readLink
- kind: function
- usage: file.readLink(path)
- summary: The text a symbolic link holds.

Gives where a link points, as the program readlink does.

### Arguments
    path   the link to read

### Returns
    a string: the link's text exactly as stored

The text may be relative, and the target may not exist. A path that is not a link, or not there, is an error. Use path.abs for a full path of the target.
More: man dksh-language.

### Example
```dksh
file.write("real.txt", "hi")
file.symlink("real.txt", "alias.txt")
print("${file.readLink("alias.txt")}\n")
```
```output
real.txt
```

## file.touch
- kind: function
- usage: file.touch(path, time = null)
- summary: Make an empty file, or set the time of a file.

Does what the program touch does.

A folder cannot be touched: that is an error.
More: man dksh-language.

### Arguments
    path   the file; it is made empty when it is not there
    time   a datetime, or seconds since 1970, for both the modification and access time (default null: now)

### Returns
    null: nothing comes back; it is run for its effect, and a failure is an error

### Example
```dksh
file.touch("stamp")
print("${exists("stamp")} ${file.read("stamp") == ""}\n")
```
```output
true true
```

### Example: set an old time
```dksh
file.touch("old.txt", 86400)
print("${path.stat("old.txt").mtime == time.at(86400)}\n")
```
```output
true
```

## file
- kind: group
- usage: file.NAME(...)
- summary: Read, write and manage files.

The file group holds the functions that work with the contents of files and with the files themselves. You write the group name, a dot and the function, as in file.read("notes.txt"). NAME in the usage line stands for one of them.

The list below says what each does; type help and the full name, such as help file.write, for the details and examples.

Mistakes such as a missing file stop the script with an error, which you can handle with try and catch.

### Example
```dksh
file.write("notes.txt", "first line\n")
file.append("notes.txt", "second line\n")
print(file.read("notes.txt"))
```
```output
first line
second line
```

## path
- kind: group
- usage: path.NAME(...)
- summary: Take file names apart and put them together.

A path is the name of a file or directory (folder) with the folders that lead to it, such as /home/ann/notes.txt. The path group works with these names: getting the last part, the extension, joining parts, or asking what is there. You write path.base(p), and so on; NAME in the usage line stands for one of the functions listed below.

Most of them only look at the text and do not check that anything exists. path.type and path.stat do look at the disk.

Type help and the full name, such as help path.join, for details.

### Example
```dksh
var p = "/home/ann/notes.txt"
print("${path.base(p)} is in ${path.dir(p)}\n")
```
```output
notes.txt is in /home/ann
```

### Example: build a new name from an old one
```dksh
var p = "photos/cat.jpg"
var small = path.join(path.dir(p), "${path.stem(p)}-small${path.ext(p)}")
print("${small}\n")
```
```output
photos/cat-small.jpg
```

## path.base
- kind: function
- usage: path.base(p)
- summary: The last part of a path.

Gives the last part of a path: the file or folder name without the folders leading to it. For /a/b.txt that is b.txt.

### Arguments
    p   the path, as text

### Returns
    a string: the last part; "/" for "/", and "" for ""

Only the text is looked at; nothing is read from the disk, so the file need not exist. A / at the end is ignored: path.base("/a/b/") is b. The extension stays: path.base("/a/c.tar.gz") is c.tar.gz (see path.stem to drop it).

### Example
```dksh
print("${path.base("/home/ann/notes.txt")}\n")
```
```output
notes.txt
```

### Example: show just the names of the files found
```dksh
file.mkdir("docs")
file.write("docs/a.txt", "")
for (p in glob("docs/*.txt")) {
    print("${path.base(p)}\n")
}
```
```output
a.txt
```

## path.dir
- kind: function
- usage: path.dir(p)
- summary: The path without its last part.

Gives the path without its last part: the directory (folder) a file is in. For /a/b.txt that is /a.

### Arguments
    p   the path, as text

### Returns
    a string: the path without its last part; "." when there is no /

Only the text is looked at; nothing is read from the disk. A / at the end is ignored, and several together count as one. The "." means the current directory, and path.dir("/") is /. Together with path.base it takes a path apart, and path.join(path.dir(p), path.base(p)) names the same file.

### Example
```dksh
print("${path.dir("/home/ann/notes.txt")}\n")
```
```output
/home/ann
```

### Example: a name without folders
```dksh
print("${path.dir("notes.txt")}\n")
```
```output
.
```

## path.short
- kind: function
- usage: path.short(p)
- summary: The home directory written as ~.

Makes a path shorter to show a person: your home directory (your personal folder, such as /home/ann) at the start is written as ~.

### Arguments
    p   the path to shorten

### Returns
    a string: the path with your home directory written as ~, or the path unchanged

This is for display. To turn ~ back into the full path, use path.expand.

### Example
```dksh
print("${path.short(env.HOME + "/notes.txt")}\n")
```
```output
~/notes.txt
```

### Example: paths elsewhere are left alone
```dksh
print("${path.short("/etc/hosts")}\n")
```
```output
/etc/hosts
```

## path.join
- kind: function
- usage: path.join(a, b, ...)
- summary: Join parts with one /.

Puts parts of a path together with one / between them, so you do not have to worry about whether a part already ends in one.

A part that ends in / does not get a second one: path.join("a/", "b") is a/b. An empty part is skipped. A later part that starts with / does not start over from the top, as it does in some other languages: path.join("a", "/b") is a/b.

Only the text is put together; nothing is made on the disk.

### Arguments
    a     the first part, as text
    b     more parts, as text; any number may follow

### Returns
    a string: the joined path; "" when every part is empty

### Example
```dksh
print("${path.join("/usr", "lib", "x")}\n")
```
```output
/usr/lib/x
```

### Example: join a folder and each name in it
```dksh
file.mkdir("pets")
file.write("pets/cat", "")
for (name in file.list("pets")) {
    print("${path.join("pets", name)}\n")
}
```
```output
pets/cat
```

## path.type
- kind: function
- usage: path.type(p)
- summary: What a path is: file, dir, link, device and so on.

Tells you what kind of thing is at the path p.

### Arguments
    p   the path to look at

### Returns
    a string naming the kind, one of the list below; null when nothing is there (not an error)

It does not follow a symbolic link (a shortcut to another name). The names are:

    "file"          an ordinary file
    "dir"           a directory (folder)
    "link"          a symbolic link
    "blockDevice"   a disk or similar device
    "charDevice"    a device such as /dev/null
    "pipe"          a named pipe, a channel between programs
    "socket"        a network-like connection point
    "unknown"       something else

### Example
```dksh
print("${path.type(".")} ${path.type("/dev/null")} ${path.type("missing")}\n")
```
```output
dir charDevice null
```

## path.ext
- kind: function
- usage: path.ext(p)
- summary: The extension of the last part, with its dot.

Gives the extension of a file name, with its dot: ".txt" for notes.txt. Use it to tell kinds of file apart by name.

### Arguments
    p   the path or file name

### Returns
    a string: the extension with its dot, or "" when there is none

Only the text is looked at.

Only the last extension counts: b.tar.gz gives ".gz". A dot at the very start of a name belongs to the name, so ".bashrc" has no extension. "a." gives ".", and "Makefile" has none.

### Example
```dksh
print("${path.ext("photo.jpg")}\n")
```
```output
.jpg
```

### Example: names with two dots, or none
```dksh
print("${path.ext("/a/b.tar.gz")} [${path.ext(".bashrc")}] [${path.ext("Makefile")}]\n")
```
```output
.gz [] []
```

## path.stem
- kind: function
- usage: path.stem(p)
- summary: The last part without its extension.

Gives the last part of a path without its extension: notes for /a/notes.txt. Use it to build a new name from an old one.

### Arguments
    p   the path or file name

### Returns
    a string: the last part without its extension

Only the text is looked at.

Only the last extension goes: b.tar.gz gives b.tar. A name that only starts with a dot, such as .bashrc, has no extension, so it is returned whole.

### Example
```dksh
print("${path.stem("/home/ann/notes.txt")}\n")
```
```output
notes
```

### Example: make a new name with another extension
```dksh
var p = "report.txt"
print("${path.stem(p)}.pdf\n")
print("${path.stem("/a/b.tar.gz")} ${path.stem(".bashrc")}\n")
```
```output
report.pdf
b.tar .bashrc
```

## path.match
- kind: function
- usage: path.match(name, pattern)
- summary: Does a string fit a wildcard pattern such as "*.txt"?

Is this string a fit for a wildcard pattern? The file need not exist.

### Arguments
    name      the string to test; all of it must fit
    pattern   the wildcard pattern, with *, ? or [ ]

### Returns
    true when the whole name fits the pattern, else false

  *        any run of characters, also none
  ?        any one character
  [abc]    one of these characters

The whole string must fit, and capitals matter. * also matches /: pass path.base(p) to test only a file name. glob(pattern) lists matching files.
More: man dksh-language.

Ranges [a-c] and [!x] work; {a,b} does not. Unlike glob, * also matches a name that starts with a dot.

### Example
```dksh
print("${path.match("notes.txt", "*.txt")}\n")
print("${path.match("notes.txt", "*.md")}\n")
```
```output
true
false
```

## path.abs
- kind: function
- usage: path.abs(p)
- summary: The path made absolute and tidy, from the current directory.

Turns a path into a full (absolute) one, starting at /, and tidies it. A relative path such as notes.txt is taken to start at the current directory.

### Arguments
    p   the path to make full

### Returns
    a string: the full path, starting with /

It removes ".", ".." and repeated slashes (".." means "the folder above"; going above / stays at /). "" gives the current directory. Only the text is looked at: symbolic links are not followed and the path need not exist.

~ is not expanded: call path.expand first.

### Example
```dksh
print("${path.abs("/a/./b/../c//")}\n")
```
```output
/a/c
```

### Example: make a relative name full
```dksh
cd /usr
print("${path.abs("lib/../bin")}\n")
```
```output
/usr/bin
```

## path.clean
- kind: function
- usage: path.clean(p)
- summary: The path without ".", repeated slashes and what ".." cancels, not made absolute.

Tidies a path without making it a full path: it removes ".", repeated slashes, and each "folder/.." pair (".." means "the folder above").

### Arguments
    p   the path to tidy

### Returns
    a string: the tidied path; "." when nothing is left of a relative one

A relative path keeps the ".." it cannot cancel; a path starting with / drops those above the top. Nothing is read from the disk. Use path.abs if you want the full path.

### Example
```dksh
print("${path.clean("a//b/./c/../d")}\n")
```
```output
a/b/d
```

### Example: what it cannot cancel stays
```dksh
print("${path.clean("../x/.")} ${path.clean("/../y")} ${path.clean("")}\n")
```
```output
../x /y .
```

## path.relative
- kind: function
- usage: path.relative(p, base)
- summary: How to get to p from the directory base.

Works out how to get from one directory (folder) to another place, as a relative path such as ../b/c (".." means "up one folder").

Both are first made full paths, from the current directory, and tidied as path.abs does. Links are not followed and nothing needs to exist.

### Arguments
    p      where you want to go
    base   the directory you are starting from

### Returns
    a string: the relative path from base to p; "." when they are the same place

### Example
```dksh
print("${path.relative("/a/b/c", "/a/x")}\n")
```
```output
../b/c
```

### Example: inside the folder, and the same place
```dksh
print("${path.relative("/srv/site/img/a.png", "/srv/site")}\n")
print("${path.relative("/srv", "/srv")}\n")
```
```output
img/a.png
.
```

## path.expand
- kind: function
- usage: path.expand(p)
- summary: A leading ~ or ~user replaced by a home directory.

Replaces a ~ at the start of a path by a home directory (a user's personal folder). dksh does this by itself for words typed in commands, but not for text inside quotes; this function does it for text such as a name read from a file.

### Arguments
    p   the path that may start with ~

### Returns
    a string: the path with the leading ~ replaced, or the path unchanged

~ alone or ~/... uses your home directory (the HOME variable, or the password file when HOME is empty). ~name uses that user's home directory. Anything else, including a ~ that is not first or a user that does not exist, is left as it is.

### Example
```dksh
print("${path.expand("~") == env.HOME}\n")
```
```output
true
```

### Example: a ~ in the middle is left alone
```dksh
var p = path.expand("~/notes.txt")
print("${p == env.HOME + "/notes.txt"}\n")
print("${path.expand("/x/~")}\n")
```
```output
true
/x/~
```

## path.stat
- kind: function
- usage: path.stat(p, {follow: true})
- summary: Size, permissions, owner and times of a path; null when there is nothing.

### Arguments
    p   the path, as text

### Settings
    follow   false: describe a symbolic link itself, not what it points to (default true)

### Returns
    null when nothing is there; otherwise a map with these fields:
    size    bytes (int)
    type    the kind, as path.type names it: "file", "dir" and so on
    links   how many names the file has (int)
    mode    permission bits as a number, such as 420
    perms   the same bits as octal text, such as "0644"
    uid, gid       owner and group ids (int)
    owner, group   their names (strings); null when an id has no name
    mtime, atime, ctime   datetimes: content changed, last read, details changed

More: man dksh-language.

A link whose target is missing counts as nothing there. Pass {follow: false} to see the link itself.

### Example
```dksh
file.write("a.txt", "hello")
var s = path.stat("a.txt")
print("${s.size} ${s.type}\n")
```
```output
5 file
```

### Example: check for a missing file first
```dksh
if (path.stat("missing") == null) {
    print("no such file\n")
}
```
```output
no such file
```

## file.tempDir
- kind: function
- usage: file.tempDir()
- summary: A new empty directory that is removed automatically.

Makes a new, empty directory (folder) for work you want to throw away, so that you do not clutter your own folders or clash with another script.

It takes no arguments.

You need not delete it: inside a test it is removed when the test ends, and otherwise when the script ends. It is made under the folder named by the TMPDIR variable (else /tmp), inside a private directory.

### Returns
    a string: the full path of the new directory

### Example
```dksh
var d = file.tempDir()
print("${isDir(d)}\n")
```
```output
true
```

### Example: work with files in it
```dksh
var d = file.tempDir()
var notes = path.join(d, "notes.txt")
file.write(notes, "scratch\n")
print(file.read(notes))
```
```output
scratch
```

## file.tempFile
- kind: function
- usage: file.tempFile(text = "")
- summary: A new file, holding the text you give, that is removed automatically.

Makes a new file for throwaway work and puts the text in it. Use it to give a program a file to read, or for data in a test.

### Arguments
    text   what the file should hold (default "": an empty file)

### Returns
    a string: the full path of the new file

The file is removed by itself: inside a test when the test ends, otherwise when the script ends. It is made in the same place as file.tempDir (under TMPDIR, else /tmp).

### Example
```dksh
var f = file.tempFile("hello\n")
print(file.read(f))
```
```output
hello
```

### Example: hand it to a program
```dksh
var f = file.tempFile("b\na\n")
sort $f
```
```output
a
b
```
