# Lists and records

## len
- kind: function
- usage: len(v)
- summary: Length of a string (in characters), array or map.

### Arguments
    v   what to measure:
          - a string (text): the number of characters, so len("héllo") is 5
          - an array (a list): the number of items
          - a map (named values): the number of names

Empty ones give 0. A number or null is an error: use len(str(n)) for digits, and bytes.len for the size in bytes.

### Example
```dksh
var names = ["Ann", "Bob"]
print("${len(names)} people\n")
```
```output
2 people
```

### Example: text and maps
```dksh
print("${len("héllo")}\n")
var ages = {Ann: 34, Bob: 29, Cid: 41}
print("${len(ages)}\n")
```
```output
5
3
```

## list.push
- kind: function
- usage: list.push(array, v)
- summary: Add v at the end.

Add one more item to the end of a list. Use it to collect results one at a time.

### Arguments
    array   the list to add to; it is changed
    v       the value to add

The list itself is changed, so there is nothing to assign back.

It adds exactly one value per call. A list given as v becomes a single item inside the list; to join two lists use a + b.

### Example
```dksh
var todo = ["wash"]
list.push(todo, "cook")
print("${todo}\n")
```
```output
["wash", "cook"]
```

### Example: collecting results in a loop
```dksh
var squares = []
for (n in 1..5) {
    list.push(squares, n * n)
}
print("${squares}\n")
```
```output
[1, 4, 9, 16]
```

## list.pop
- kind: function
- usage: list.pop(array)
- summary: Remove and return the last item.

Take the last item off a list. You get that item back, and the list becomes one shorter.

### Arguments
    array   the list to take the last item from; it is changed

Using it on an empty list is an error, so check len(array) first when it may be empty.

### Example
```dksh
var stack = ["a.txt", "b.txt"]
var last = list.pop(stack)
print("${last}\n")
print("${stack}\n")
```
```output
b.txt
["a.txt"]
```

## list.keys
- kind: function
- usage: list.keys(map)
- summary: The keys, in order.

A map is a set of named values, such as {Ann: 34, Bob: 29}. The names are its keys. This gives them to you as a list, in the order they were added.

### Arguments
    map   the map whose names you want

Giving a list or a text is an error.

To go through a map, `for (key in map)` also gives you each key in turn.

### Example
```dksh
var ages = {Ann: 34, Bob: 29}
print("${list.keys(ages)}\n")
```
```output
["Ann", "Bob"]
```

### Example: listing the keys in alphabetical order
```dksh
var stock = {pears: 3, apples: 5}
for (name in list.sort(list.keys(stock))) {
    print("${name}: ${stock[name]}\n")
}
```
```output
apples: 5
pears: 3
```

## list.values
- kind: function
- usage: list.values(map)
- summary: The values, in order.

A map is a set of named values, such as {Ann: 34, Bob: 29}. This gives you just the values (34 and 29) as a list, in the order they were added.

### Arguments
    map   the map whose values you want

Use it when you want to calculate with the values and do not need the names.

### Example
```dksh
var ages = {Ann: 34, Bob: 29}
print("${list.values(ages)}\n")
```
```output
[34, 29]
```

### Example: adding up the values
```dksh
var prices = {bread: 3, milk: 2}
var total = list.sum(list.values(prices))
print("total: ${total}\n")
```
```output
total: 5
```

## list.collect
- kind: function
- usage: list.collect(items)
- summary: All items of a sequence as an array.

A sequence hands out its items one at a time, only when asked. A function that uses `yield` (give one item and pause) makes one. list.collect asks for all the items and puts them in an array (a list), which you can print, measure with len, or go through again.

### Arguments
    items   a sequence or an array

A string or a map is an error.

A sequence can be used only once: collect it and keep the list if you need the items twice. A sequence that never ends would never finish.

### Example
```dksh
fn names() {
    yield "Ann"
    yield "Bob"
}

var all = list.collect(names())
print("${all}\n")
print("${len(all)}\n")
```
```output
["Ann", "Bob"]
2
```

## list.repeat
- kind: function
- usage: list.repeat(v, n)
- summary: A list of n copies of v.

Make a list that holds the same value several times, for example to start a row of zeros.

### Arguments
    v   the value to repeat
    n   how many times: a whole number from 0 to 10000000

0 gives an empty list.

If v is an array or a map, each place gets its own copy, so changing one does not change the others. Other values (an object, a function) are shared: every place holds the same one.

### Example
```dksh
var scores = list.repeat(0, 3)
print("${scores}\n")
```
```output
[0, 0, 0]
```

### Example: each row is a separate list
```dksh
var rows = list.repeat([], 2)
list.push(rows[0], "x")
print("${rows}\n")
```
```output
[["x"], []]
```

## list.range
- kind: function
- usage: list.range(start, end, step = 1)
- summary: The ints from start up to, not including, end.

A list of whole numbers that count up or down.

### Arguments
    start   the first number
    end     where to stop; it is not included
    step    how much to add each time (default 1); negative counts down

A negative step counts down. A step of 0, or more than ten million numbers, is an error.

To only count in a loop, write for (i in 0..n): it builds no list.
More: man dksh-language.

If start is not below end (going up), the list is empty. A float for start, end or step is an error.

### Example
```dksh
print("${list.range(1, 5)}\n")
```
```output
[1, 2, 3, 4]
```

### Example: steps and counting down
```dksh
print("${list.range(0, 20, 5)}\n")
print("${list.range(3, 0, -1)}\n")
```
```output
[0, 5, 10, 15]
[3, 2, 1]
```

## list.sum
- kind: function
- usage: list.sum(items)
- summary: The total of a list of numbers.

Add up all the numbers in a list.

### Arguments
    items   a list of numbers

An empty list gives 0. Text in the list is an error; turn it into numbers first with int(x) or float(x).

It is the same as math.sum (and its error messages say math.sum). There is no "sum" pipeline stage (a step written after |>); call this function instead.

### Example
```dksh
var prices = [3, 5, 2]
print("${list.sum(prices)}\n")
```
```output
10
```

### Example: an average
```dksh
var times = [2.0, 3.0, 7.0]
var average = list.sum(times) / len(times)
print("${average:.1f}\n")
```
```output
4.0
```

## list.any
- kind: function
- usage: list.any(items, condition)
- summary: Is the condition true for some item?

items       the list to check
condition   a function that takes one item and says true or false,
            such as  x => x > 2

It stops at the first item that passes. An empty list gives false. It is the same as `items |> any(condition)`. A map is not a list: use list.keys(m) or list.values(m).

More: man dksh-language.

The condition must give true or false (x => x > 0), not a number or text.

### Example
```dksh
var ages = [12, 30, 41]
if (list.any(ages, a => a < 18)) {
    print("someone is under 18\n")
}
```
```output
someone is under 18
```

### Example: testing a field of each record
```dksh
var files = [{name: "a", size: 10}, {name: "b", size: 900}]
print("${list.any(files, f => f.size > 500)}\n")
```
```output
true
```

## list.merge
- kind: function
- usage: list.merge(map, more...)
- summary: Join maps into a new one; a later value wins.

A map holds named values, such as {port: 80, host: "a"}. list.merge puts two or more maps together into a new one.

### Arguments
    map    the first map
    more   further maps; a later value wins over an earlier one

When two maps have the same name, the value from the later one is used. This is the usual way to lay a person's settings over your defaults.

The maps you give are not changed. A map inside a map is replaced as a whole, not joined.

The new map is a copy, but lists and maps inside it are the same ones as in the originals.

### Example
```dksh
var defaults = {port: 80, host: "localhost"}
var mine = {port: 8080}
var settings = list.merge(defaults, mine)
print("${settings.host}:${settings.port}\n")
```
```output
localhost:8080
```

### Example: the originals stay as they were
```dksh
var a = {x: 1}
var b = list.merge(a, {y: 2})
print("${a} ${b}\n")
```
```output
{x: 1} {x: 1, y: 2}
```

## list.find
- kind: function
- usage: list.find(items, condition)
- summary: The first item that passes a test, or null.

Get the first item in a list that passes a test.

items       the list to look through
condition   a small function that takes one item and says true or
            false. Write it as  name => test

When no item passes you get null, so check for that, or give a fallback with orelse.
where(items, condition) gets every item that passes. (The pipeline stage find is different: it searches for text.)

The condition must give true or false (x => x > 0), not a number or text.

### Example
```dksh
var sizes = [3, 12, 40]
var big = list.find(sizes, n => n > 10)
print("${big}\n")
```
```output
12
```

### Example: nothing passes, so use a fallback
```dksh
var names = ["ann", "bob"]
var found = list.find(names, n => n == "eve") orelse "nobody"
print("${found}\n")
```
```output
nobody
```

## list.contains
- kind: function
- usage: list.contains(items, x)
- summary: Is x in the list, or a key of the map?

Ask whether a list holds a value, or whether a map has a key (a name). The answer is true or false.

items   the list or map to look in
x       the value to look for

It is the same as `x in items`. Values are compared with ==, so the numbers 1 and 1.0 are equal, and lists are equal when their contents are. The number 2 is not equal to the text "2".

For looking inside a text, use text.contains.

A map holds text keys only.

### Example
```dksh
var fruits = ["apple", "pear"]
if (list.contains(fruits, "pear")) {
    print("we have pears\n")
}
```
```output
we have pears
```

## list.sort
- kind: function
- usage: list.sort(items, by...)
- summary: The items in order.

Gives a new list in order, smallest first or A to Z; the original is not changed.

### Arguments
    items   the list to put in order; it is not changed
    by      optional: a field name ("n"), a function giving the value to sort by, or a function of two items (negative puts the first one first)

Mixing numbers and text is an error. Capital letters sort first.
More: man dksh-language.

Numbers sort with numbers and text with text. null, true and false, and lists cannot be sorted without a comparison function. Equal items keep their order. Text goes by character code, so capital letters come first and é comes after z. A comparison function returns a number, not true or false.

### Example
```dksh
var names = ["Cid", "Ann", "Bob"]
print("${list.sort(names)}\n")
```
```output
["Ann", "Bob", "Cid"]
```

### Example: biggest first
```dksh
var scores = [3, 10, 7]
print("${list.sort(scores, (a, b) => b - a)}\n")
```
```output
[10, 7, 3]
```

## list.reverse
- kind: function
- usage: list.reverse(items)
- summary: The items, last first.

Turn a list around, so the last item comes first. You get a new list; the original is not changed.

### Arguments
    items   the list to turn around; it is not changed

It is the same as the pipeline stage `items |> reverse`. For the characters of a text, use text.reverse.

### Example
```dksh
var steps = ["one", "two", "three"]
print("${list.reverse(steps)}\n")
```
```output
["three", "two", "one"]
```

### Example: biggest first
```dksh
var scores = [3, 10, 7]
print("${list.reverse(list.sort(scores))}\n")
```
```output
[10, 7, 3]
```

## list.unique
- kind: function
- usage: list.unique(items, by...)
- summary: Each item once, the first of the equal ones.

items   the list
by      optional, what counts as "the same": a field name such as
        "name", or a function. Without it, the whole item.

The first of equal items is kept, the order stays, and the original is not changed. It is the same as `items |> uniq(by...)`.

The field name is for records only.

### Example
```dksh
var colors = ["red", "blue", "red", "blue"]
print("${list.unique(colors)}\n")
```
```output
["red", "blue"]
```

### Example: one record for each name
```dksh
var visits = [
    {name: "Ann", day: "Mon"},
    {name: "Bob", day: "Tue"},
    {name: "Ann", day: "Wed"},
]
for (v in list.unique(visits, "name")) {
    print("${v.name} first came on ${v.day}\n")
}
```
```output
Ann first came on Mon
Bob first came on Tue
```

## list.shuffle
- kind: function
- usage: list.shuffle(items)
- summary: A new list with the items in random order.

Mixes a list, as shuffling cards does. Every order is equally likely.

### Arguments
    items   the list to mix; it is not changed

The list you give is not changed. The numbers come from the same source as math.random, so math.seed(n) before it repeats the order.
More: man dksh-language.

### Example
```dksh
var cards = [1, 2, 3, 4]
var mixed = list.shuffle(cards)
print("${list.sort(mixed)} ${cards}\n")
```
```output
[1, 2, 3, 4] [1, 2, 3, 4]
```

## list.sample
- kind: function
- usage: list.sample(items, n)
- summary: n different items of a list, picked at random.

Picks n items without taking the same place twice, in random order.

    items   a list
    n       how many, from 0 to the length of the list

The list is not changed. A bigger n is an error. For one item use items[math.random(len(items))]. math.seed(n) repeats the pick.
More: man dksh-language.

### Example
```dksh
var names = ["Ann", "Bob", "Cid", "Dee"]
print("${len(list.sample(names, 2))}\n")
```
```output
2
```

## list.flatten
- kind: function
- usage: list.flatten(items, by...)
- summary: One level of lists spread out.

Turn a list of lists into one list.

items   a list whose items may themselves be lists
by      optional: a field name as text, such as "tags". Then each
        record is repeated once for every entry in that field's list.

Only one level is removed: [[1, [2]]] gives [1, [2]]. Empty lists disappear.
It is the same as the pipeline stage `items |> flatten(by...)`.

With a field name, a record whose field is not a list is kept as it is, and one whose list is empty disappears.

### Example
```dksh
var groups = [["Ann"], ["Bob", "Cid"], []]
print("${list.flatten(groups)}\n")
```
```output
["Ann", "Bob", "Cid"]
```

### Example: spreading a list inside records
```dksh
var posts = [{title: "Hi", tags: ["a", "b"]}]
for (p in list.flatten(posts, "tags")) {
    print("${p.title} ${p.tags}\n")
}
```
```output
Hi a
Hi b
```

## list.zip
- kind: function
- usage: list.zip(items, other)
- summary: Pairs of items, as many as the shorter list has.

Put two lists side by side: the first item of one with the first item of the other, and so on.

### Arguments
    items   the list that gives the first of each pair
    other   the list that gives the second

The result is a list of pairs, each pair a list of two values. If one list is longer, its extra items are left out.
It is the same as the pipeline stage `items |> zip(other)`.

### Example
```dksh
var names = ["x", "y"]
var values = [1, 2, 3]
print("${list.zip(names, values)}\n")
```
```output
[["x", 1], ["y", 2]]
```

### Example: going through two lists together
```dksh
var names = ["Ann", "Bob"]
var ages = [34, 29]
for (pair in list.zip(names, ages)) {
    print("${pair[0]} is ${pair[1]}\n")
}
```
```output
Ann is 34
Bob is 29
```

## list.chunk
- kind: function
- usage: list.chunk(items, n)
- summary: The items in lists of n; the last may be shorter.

Cuts a list into groups of n items; the last may be smaller.

    list.chunk(items, n)     n is a whole number above 0

### Arguments
    items   the list to cut up
    n       items in each group, above 0

It is the same as the pipeline stage `items |> chunks(n)`.
More: man dksh-language.

### Example
```dksh
var numbers = [1, 2, 3, 4, 5]
print("${list.chunk(numbers, 2)}\n")
```
```output
[[1, 2], [3, 4], [5]]
```

### Example: handling one group at a time
```dksh
var files = ["a", "b", "c"]
for (group in list.chunk(files, 2)) {
    print("batch of ${len(group)}: ${group}\n")
}
```
```output
batch of 2: ["a", "b"]
batch of 1: ["c"]
```

## list.insert
- kind: function
- usage: list.insert(array, i, v)
- summary: Put v before position i.

Add an item somewhere other than the end of a list. The list itself is changed.

array   the list to change
i       the position the new item should go in front of. Positions
        start at 0, so 0 puts it at the front. len(array) puts it at
        the end. A negative number counts from the end.
v       the value to add

A position outside the list is an error.

### Example
```dksh
var days = ["Mon", "Wed"]
list.insert(days, 1, "Tue")
print("${days}\n")
```
```output
["Mon", "Tue", "Wed"]
```

### Example: at the front
```dksh
var queue = ["Bob"]
list.insert(queue, 0, "Ann")
print("${queue}\n")
```
```output
["Ann", "Bob"]
```

## list.remove
- kind: function
- usage: list.remove(array, i) | list.remove(map, key)
- summary: Remove and return an item.

Takes one item out of a list or map (changing it) and returns that item.

    list.remove(array, i)     the item at position i (from 0; negative counts from the end)
    list.remove(map, key)     the value under key

### Arguments
    array   the list to take from; it is changed
    i       position of the item, from 0; negative counts from the end
    map     the map to take from; it is changed
    key     the name to remove

A position outside the list is an error; a missing key gives null. See also list.pop and list.indexOf.
More: man dksh-language.

### Example
```dksh
var colors = ["red", "green", "blue"]
var gone = list.remove(colors, 1)
print("${gone}\n")
print("${colors}\n")
```
```output
green
["red", "blue"]
```

### Example: removing a key from a map
```dksh
var ages = {Ann: 34, Bob: 29}
list.remove(ages, "Bob")
print("${ages}\n")
```
```output
{Ann: 34}
```

## list.indexOf
- kind: function
- usage: list.indexOf(stringOrArray, x)
- summary: Position of the first x, or null.

stringOrArray   the list, or text, to search
x               the item (or piece of text) to look for

The position of the first match, counting from 0, or null ("no value") when there is none. Test with != null: 0 is a real answer. A map is not accepted.

### Example
```dksh
var names = ["Ann", "Bob"]
print("${list.indexOf(names, "Bob")}\n")
```
```output
1
```

### Example: when it is not there
```dksh
var names = ["Ann", "Bob"]
var at = list.indexOf(names, "Zed")
if (at == null) {
    print("not found\n")
} else {
    print("found at ${at}\n")
}
```
```output
not found
```

## list
- kind: group
- usage: list.NAME(...)
- summary: Work on lists and maps.

Functions whose names start with "list." work on lists and maps.

A list (or array) holds values in order, in [ ]; the first is number 0:
    var colors = ["red", "green"]

A map holds values under names (keys), in { }:
    var ages = {Ann: 34, Bob: 29}

Then colors[0] is "red", and ages["Ann"] or ages.Ann is 34. len() counts the items. See help list.sort, help arrays and help slices.
More: man dksh-language.

### Example
```dksh
var colors = ["red", "green"]
list.push(colors, "blue")
print("${colors}\n")
print("${list.sort(colors)}\n")
```
```output
["red", "green", "blue"]
["blue", "green", "red"]
```

## arrays
- kind: topic
- summary: Arrays and maps.
- aliases: maps

An array (a list) holds values in order:  ["apple", "pear"]
Positions start at 0; a negative one counts from the end. A position that does not exist is an error. Add with list.push.

[] is an empty array and {} an empty map: start with one and fill it as you go, as in var oldLogs = [] followed by list.push(oldLogs, name).

A map holds values under names (keys):  {Ann: 34, Bob: 29}
m.key and m["key"] are the same. A missing key gives null (no value), not an error.

len() counts them; `x in items` asks whether a list holds x, or a map has that key.

More: man dksh-language.

Giving a list to another variable, or to a function, does not copy it: both names are the same list, and changing one changes the other. The same holds for a map.

### Example
```dksh
var fruits = ["apple", "pear"]
list.push(fruits, "fig")
print("${fruits[0]}, ${fruits[-1]}, ${len(fruits)}\n")
```
```output
apple, fig, 3
```

### Example: start with an empty array and fill it
```dksh
var oldLogs = []
for (name in ["a.log", "b.txt", "c.log"]) {
    if (text.endsWith(name, ".log")) {
        list.push(oldLogs, name)
    }
}
print("${len(oldLogs)}: ${oldLogs}\n")
```
```output
2: ["a.log", "c.log"]
```

### Example: a map of names to values
```dksh
var ages = {Ann: 34, Bob: 29}
ages.Cid = 41
for (name in ages) {
    print("${name} is ${ages[name]}\n")
}
```
```output
Ann is 34
Bob is 29
Cid is 41
```

## slices
- kind: topic
- summary: Parts of arrays and strings.

A slice is a copy of part of a list or of a text. Write the start and end positions in [ ], with two dots between them. Positions start at 0, and the item at the end position is NOT included.

    x[1..3]     positions 1 and 2
    x[2..]      from position 2 to the end
    x[..2]      the first 2
    x[-2..]     the last 2 (negative counts from the end)
    x[..-1]     all but the last
    x[a..][0..n]    n items starting at a

Text is counted in characters.

It is an error if a position lies outside the value, or if the start is after the end. (The function text.slice is more forgiving.) Because a slice is a copy, you cannot assign into it: change the original instead.

### Example
```dksh
var days = ["Mon", "Tue", "Wed", "Thu", "Fri"]
print("${days[1..3]}\n")
print("${days[-2..]}\n")
```
```output
["Tue", "Wed"]
["Thu", "Fri"]
```

### Example: parts of a text
```dksh
var date = "2026-01-31"
print("year ${date[..4]}, month ${date[5..7]}, day ${date[-2..]}\n")
```
```output
year 2026, month 01, day 31
```

## records
- kind: topic
- summary: Giving records to a command.

A record is a map such as {path: "a.o"}. `|>` can pass a list of them to an ordinary program; start a variable with $: `$junk |> rm`.

  - A record is given as the file it names: its `path` field (or the one the source says), as an argument after `--`.
  - All records are checked first; if one has no name, nothing runs, and that is an error: the script stops.
  - cp, mv, ln and install also need `-t DIR`, the destination.
  - Plain items become lines of input. With no items, nothing runs.

More: man dksh-language.

### Example
```dksh
touch a.o b.o keep.txt
var junk = [{path: "a.o"}, {path: "b.o"}]
$junk |> rm
print("a.o is still there: ${exists("a.o")}\n")
print("keep.txt is still there: ${exists("keep.txt")}\n")
```
```output
a.o is still there: false
keep.txt is still there: true
```

### Example: copying listed files into a folder
```dksh
mkdir backup
touch notes.txt todo.txt
var files = [{path: "notes.txt"}, {path: "todo.txt"}]
$files |> cp -t backup
ls backup
```
```output
notes.txt
todo.txt
```

## shell records
- kind: topic
- summary: jobs, history and which as data.

Three built-in commands normally write text. When `|>` follows them, they give records (items with named fields), so you need not cut up text.

    jobs      programs running in the background
              fields: id, pid, state, status, command
    history   commands you ran before
              fields: index, command, time, dir, status
    which X   what runs when you type X
              fields: name, kind, path

kind is "function", "builtin" (part of dksh) or "program" (a file). pid is the number of a running program. status is the exit status: 0 is success.

A script has no history of its own, so jobs and history are mostly for the prompt.

### Example
```dksh
which cd |> map(.kind)
```
```output
builtin
```

### Example: finding where a program is
```dksh
var found = $(which ls |> map(.path))
print("ls is at ${found[0]}\n")
```
```output
ls is at /usr/bin/ls
```
