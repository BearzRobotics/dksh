# Pipelines and stages

## map
- kind: function
- usage: map(items, fn)
- summary: Change every item with fn; `.field` takes that field of each record.

Make a new list by changing every item the same way. Both forms mean the same:
    map(items, fn)
    items |> map(fn)

### Arguments
    items   a list, or the output before |>
    fn      what to make of one item: a function such as x => x * 10, or .name to take that field of each record

The list you gave is not changed. A sequence (such as a program's output) is changed one item at a time, as needed.
Start a line with $rows |> ..., with the $.
More: man dksh-language.

### Example
```dksh
var prices = [1, 2, 3]
print("${map(prices, p => p * 10)}\n")
```
```output
[10, 20, 30]
```

### Example: taking one field out of each record
```dksh
var people = [{name: "Ann", age: 31}, {name: "Bob", age: 25}]
$people |> map(.name)
```
```output
Ann
Bob
```

## pipes
- kind: topic
- summary: Pipelines.

A pipe connects steps, so that what one step produces is given to the next.

    a | b     joins two programs: the text that a writes is what b reads
    x |> f    passes a value to a function or a stage (a built-in step such as where or sortBy)

A command before |> gives its output as items, one after another. They are records (named values, such as name and size) when dksh has a description file telling it how to ask the program for data (help descriptions); otherwise each item is one line of text.

A program that comes after |> is started when the first item arrives and is given the others as they are made. debug.pipeStatus() gives the exit status of each step of the last | pipeline. Ctrl-C ends the whole statement; Ctrl-Z stops it as a job that fg continues (help jobs).

See help stages for what can follow |>.

### Example
```dksh
printf 'banana\napple\n' |> sortBy(line => line)
```
```output
apple
banana
```

### Example: passing a value to a function
```dksh
var shout = "hello" |> text.upper()
print("${shout}\n")
```
```output
HELLO
```

## stages
- kind: topic
- summary: What can follow |>.

A stage is a step after |> that takes the list or records (sets of named values) on its left and passes on a changed list:
    $rows |> where(.n > 1) |> select(.n)

    Rows:    where first last skip uniq any all compact
    Fields:  select reject get columns insert update rename default
    Order:   sortBy groupBy reverse
    Items:   map each tap flatten enumerate append prepend merge zip
    Totals:  count measure reduce schema
    Text:    from to lines table list

help NAME explains one. .field means a field of the current item. A line starting with a bare word is a command, so write $rows for a variable.

"int has no members" means plain text or numbers came in, not records: add from("json").
More: man dksh-language.

### Example
```dksh
var rows = [{name: "pen", price: 2}, {name: "bag", price: 20}]
$rows |> where(.price > 5)
```
```output
{"name":"bag","price":20}
```

## where
- kind: stage
- usage: items |> where(condition)  or  where(items, condition)
- summary: The items for which the condition is true.

Keeps only the items that pass a test. A record is named values such as {name: "Ann", age: 31}; .age is the current record's age.

    items |> where(condition)     or     where(items, condition)

### Arguments
    items       a list of records or values
    condition   a field comparison (.age > 30), or a function giving true or false

Naming a field no record has is an error. Rows marked "total": true (summary lines) are left out.

Start a line with $rows, not rows.
More: man dksh-language.

### Example
```dksh
var people = [{name: "Ann", age: 31}, {name: "Bob", age: 25}]
$people |> where(.age > 30)
```
```output
{"name":"Ann","age":31}
```

### Example: testing plain numbers with a function
```dksh
print("${where([1, 2, 3, 4], n => n % 2 == 0)}\n")
```
```output
[2, 4]
```

## first
- kind: stage
- usage: items |> first(n)  or  items |> first
- summary: The first n items, or the first item.

    items |> first(n)   a list of the first n items (or fewer)
    items |> first      just the first item, or null when none

### Arguments
    items   a list, or the output before |>
    n       how many to take (leave out for one item)

When the items come from a running command, it is stopped once first has enough, as with | head.

### Example
```dksh
var names = ["Ann", "Bob", "Cy"]
print("${$($names |> first(2))}\n")
```
```output
["Ann", "Bob"]
```

### Example: stopping a command that never ends
```dksh
yes |> first(2)
```
```output
y
y
```

## select
- kind: stage
- usage: records |> select(.a, .b)
- summary: Only these fields.

Keep only some of the fields of each record, like keeping some columns of a spreadsheet. A record is a set of named values such as {name: "Ann", age: 31}.

    records |> select(.name, .age)
    select(records, .name, .age)

### Arguments
    records   a list of records, or one record
    a         a field to keep
    b         another; more may follow

Give one .field for each field to keep. They come out in the order you list them. It works on a list of records or on one record.

A record that lacks a listed field gets null there. Naming a field that no record has is an error. To remove some fields instead, use reject.

### Example
```dksh
var people = [{name: "Ann", age: 31, city: "Oslo"}]
$people |> select(.city, .name)
```
```output
{"city":"Oslo","name":"Ann"}
```

## sortBy
- kind: stage
- usage: items |> sortBy(.field, ...)  or  sortBy(items, ...)
- summary: Sorted by a field or by a function of the item.

Put a list in order.

    items |> sortBy(.field, ...)
    sortBy(items, .field, ...)      (the same)

### Arguments
    items   the list to put in order
    field   what to sort by; see below

What you give decides the order:
    nothing              the items themselves
    .field               that field; give several to break ties
    a function of one item  sorts by what it returns
    (a, b) => b - a      compares two; negative puts a first

Smallest comes first; use |> reverse for largest first. Missing (null) values and rows marked "total": true go last. Equal items keep their order.

### Example
```dksh
var numbers = [3, 1, 2]
print("${sortBy(numbers)}\n")
```
```output
[1, 2, 3]
```

## map
- kind: stage
- usage: items |> map(function)  or  map(items, function)
- summary: Change every item with fn; `.field` takes that field of each record.

Make a new list by changing every item the same way. Both forms mean the same:
    map(items, fn)
    items |> map(fn)

### Arguments
    items      a list, or the output before |>
    function   a function that makes the new item from one item, or a .field

The list you gave is not changed. A sequence (such as a program's output) is changed one item at a time, as needed.
Start a line with $rows |> ..., with the $.
More: man dksh-language.

### Example
```dksh
var prices = [1, 2, 3]
print("${map(prices, p => p * 10)}\n")
```
```output
[10, 20, 30]
```

### Example: taking one field out of each record
```dksh
var people = [{name: "Ann", age: 31}, {name: "Bob", age: 25}]
$people |> map(.name)
```
```output
Ann
Bob
```

## from
- kind: stage
- usage: text |> from(format)  or  from("csv", {types: false})
- summary: Read text as data: json, jsonl, csv, tsv, zsv, toml, yaml, xml or ziggy.

Reads text in a known format into records and lists.

    text |> from(format)
    text |> from("csv", {types: false})

### Arguments
    format   "json", "jsonl", "csv", "tsv", "zsv", "toml", "yaml", "xml" or "ziggy"

### Settings
    types   csv and tsv: false keeps every field as text (default true)

In csv and tsv the first line names the fields, and numbers and true/false are converted (007 and +5 stay text). Bad text is an error that says the line.
More: man dksh-language.

### Example
```dksh
printf 'name,size\n"a, b",2\n' |> from("csv")
```
```output
{"name":"a, b","size":2}
```

### Example: keeping numbers as text
```dksh
printf 'code\n42\n' |> from("csv", {types: false})
```
```output
{"code":"42"}
```

## to
- kind: stage
- usage: value |> to(format)
- summary: Write data as text: json, jsonl, csv, tsv, zsv, toml, yaml, xml or ziggy.

Turns data into text in a chosen format; the opposite of from. The result is a string.

### Arguments
    value    the data to turn into text
    format   the format name in quotes, see below

"json", "jsonl", "csv", "tsv", "zsv", "toml", "yaml", "xml" or "ziggy".

csv and tsv need records and write the names on the first line. tsv cannot hold a tab or line break. toml needs one record, not a list.

More: man dksh-language.

### Example
```dksh
var rows = [{name: "a, b", size: 2}]
$rows |> to("csv")
```
```output
name,size
"a, b",2
```

### Example: saving a list as JSON and reading it back
```dksh
var rows = [{name: "pen", price: 2}]
file.write("stock.json", rows |> to("json"))
var back = file.read("stock.json") |> from("json")
print("${back[0].name} costs ${back[0].price}\n")
```
```output
pen costs 2
```

## last
- kind: stage
- usage: items |> last(n)  or  items |> last
- summary: The last n items, or the last item.

Take from the end of a list.

    items |> last(n)   gives a list of the last n items, in their original order
    items |> last      gives just the last item, or null when there is none

### Arguments
    items   a list, or the output before |>
    n       how many to take (leave out for one item)

Items from a command are read to the end, but only n of them are kept in memory.

### Example
```dksh
var days = ["Mon", "Tue", "Wed"]
print("${$($days |> last)} ${$($days |> last(2))}\n")
```
```output
Wed ["Tue", "Wed"]
```

## skip
- kind: stage
- usage: items |> skip(n)
- summary: All but the first n items.

Leave out the first n items and keep the rest, for example to drop a title line.

### Arguments
    items   a list, or the output before |>
    n       how many to leave out, from the start

If there are n items or fewer, nothing is left. To leave out items at the end instead, use drop.

### Example
```dksh
printf 'name\nAnn\nBob\n' |> skip(1)
```
```output
Ann
Bob
```

### Example: skipping numbers in a list
```dksh
print("${[1, 2, 3, 4] |> skip(2)}\n")
```
```output
[3, 4]
```

## drop
- kind: stage
- usage: items |> drop(n)
- summary: All but the last n items.

Leave out the LAST n items and keep the rest. This is the other end from skip, which leaves out the first ones.

### Arguments
    items   a list, or the output before |>
    n       how many to leave out, from the end

It holds n items back while reading, so it can only give an item once it knows n more have come after it.

### Example
```dksh
print("${[1, 2, 3, 4, 5] |> drop(2)}\n")
```
```output
[1, 2, 3]
```

### Example: cutting off a closing line
```dksh
printf 'apple\npear\nEND\n' |> drop(1)
```
```output
apple
pear
```

## takeWhile
- kind: stage
- usage: items |> takeWhile(condition)
- summary: The items before the first one for which the condition is false.

Take items from the start for as long as a test is true, and stop at the first one that fails it.

### Arguments
    items       a list, or the output before |>
    condition   a function giving true or false, or a field comparison

The first item that fails the test ends the result: later items are not looked at, even if they would pass. A command that is giving the items is stopped there. Compare where, which looks at every item.

### Example
```dksh
print("${[1, 2, 3, 4, 1] |> takeWhile(x => x < 3)}\n")
```
```output
[1, 2]
```

### Example: reading lines up to a marker
```dksh
printf 'a\nb\nEND\nc\n' |> takeWhile(line => line != "END")
```
```output
a
b
```

## skipWhile
- kind: stage
- usage: items |> skipWhile(condition)
- summary: The items from the first one for which the condition is false.

Throw away items from the start for as long as a test is true, then keep everything from the first item that fails it.

### Arguments
    items       a list, or the output before |>
    condition   a function giving true or false, or a field comparison

After the first failure the test is not applied any more, so later items are kept even if they would pass it.

### Example
```dksh
print("${[1, 2, 3, 4, 1] |> skipWhile(x => x < 3)}\n")
```
```output
[3, 4, 1]
```

### Example: skipping header lines that start with #
```dksh
printf '# title\n# date\nAnn\nBob\n' |> skipWhile(line => text.startsWith(line, "#"))
```
```output
Ann
Bob
```

## chunks
- kind: stage
- usage: items |> chunks(n)
- summary: The items in lists of n; the last may be shorter.

Cut a list into pieces of a fixed size, for example to handle 100 files at a time.

### Arguments
    items   a list, or the output before |>
    n       items in each piece, 1 or more

It gives a list of lists; the last one may be shorter when the items do not divide evenly.

### Example
```dksh
print("${[1, 2, 3, 4, 5] |> chunks(2)}\n")
```
```output
[[1, 2], [3, 4], [5]]
```

### Example: working through names two at a time
```dksh
var names = ["Ann", "Bob", "Cy"]
$names |> chunks(2) |> each(pair => print("batch: ${pair}\n"))
```
```output
batch: ["Ann", "Bob"]
batch: ["Cy"]
```

## window
- kind: stage
- usage: items |> window(n)
- summary: Every run of n items in a row, as lists.

Look at every group of n neighbouring items: the first n, then the same moved on by one, and so on. It is useful for comparing each value with the ones around it.

### Arguments
    items   a list, or the output before |>
    n       items in each group, 1 or more

It gives a list of lists. With fewer than n items the result is empty.

Only n items are held at a time, but each group is a new list of n items, so for a long stream of items the copying costs the length times n.

### Example
```dksh
print("${[1, 2, 3, 4] |> window(3)}\n")
```
```output
[[1, 2, 3], [2, 3, 4]]
```

### Example: how much each value rose over the one before
```dksh
var temps = [10, 12, 15]
print("${temps |> window(2) |> map(w => w[1] - w[0])}\n")
```
```output
[2, 3]
```

## upsert
- kind: stage
- usage: records |> upsert("name", value or function)
- summary: Set a field, adding it when it is missing.

Set a field in every record (named values such as {name: "Ann"}), adding it if missing. The name is from "update" and "insert".

    records |> upsert("name", value)

value is the new value, or a function given the whole record that returns it, such as p => p.age > 30.

You get new records; the old ones are not changed. insert is an error when the field exists; update leaves records without it alone.

### Example
```dksh
var people = [{name: "Ann"}, {name: "Bob"}]
$people |> upsert("team", "red")
```
```output
{"name":"Ann","team":"red"}
{"name":"Bob","team":"red"}
```

## transpose
- kind: stage
- usage: records |> transpose  or  record |> transpose
- summary: A list of records as a record of lists, and back.

Swap rows and columns. A list of records (rows) becomes one record that holds a list for each field (columns), and the other way round.

    records |> transpose    [{a: 1}, {a: 2}] becomes {a: [1, 2]}
    record |> transpose     {a: [1, 2]} becomes [{a: 1}, {a: 2}]

It takes no arguments. Going from rows to columns, a record that lacks a field gives null there. Going back, every field of the record must be a list, and all lists must be the same length, or it is an error.

### Example
```dksh
var people = [{name: "Ann", age: 31}, {name: "Bob", age: 25}]
var columns = people |> transpose
print("${columns.age}\n")
```
```output
[31, 25]
```

### Example: turning columns back into rows
```dksh
var columns = {name: ["Ann", "Bob"], age: [31, 25]}
$columns |> transpose
```
```output
{"name":"Ann","age":31}
{"name":"Bob","age":25}
```

## join
- kind: stage
- usage: records |> join(other, .key)  or  join(other, .left, .right)
- summary: Records of two lists that share a key value, as one record.

Combine two lists of records that share a value, like looking up each person's team in a second table.

    records |> join(other, .key)
    records |> join(other, .left, .right)
    records |> join(other, .key, {left: true})

### Arguments
    records   your list of records
    other     the second list of records
    key       the field both share
    left      the field name in your records
    right     the field name in the other records

Records with the same .key value become one record with the fields of both. Use two names when the field is called differently (yours first).

A field in both keeps your value; the other is added as name_right. A record with no partner is left out, unless {left: true} keeps yours. A null key matches nothing.

It suits lists of thousands, not millions.

### Example
```dksh
var people = [{name: "Ann", team: "red"}]
var teams = [{team: "red", lead: "Zed"}]
$people |> join(teams, .team)
```
```output
{"name":"Ann","team":"red","lead":"Zed"}
```

## items
- kind: stage
- usage: record |> items
- summary: A record as a list of {key, value}.

Turn one record (a set of named values) into a list of its entries, so that you can go through them one at a time.

It takes no arguments and gives a list of {key, value}: key is the field's name and value is what it holds.

### Example
```dksh
var ages = {Ann: 31, Bob: 25}
print("${ages |> items}\n")
```
```output
[{key: "Ann", value: 31}, {key: "Bob", value: 25}]
```

### Example: printing each entry
```dksh
var ages = {Ann: 31, Bob: 25}
for (entry in ages |> items) {
    print("${entry.key} is ${entry.value}\n")
}
```
```output
Ann is 31
Bob is 25
```

## find
- kind: stage
- usage: items |> find("text")
- summary: The items, or the records with a field, that show the text; case is ignored.

Keep the items that contain some text, like searching in a list.

"text" is what to look for; it must not be empty. Upper and lower case are treated as the same. For plain values it looks at the value as text; for records it looks at every field and keeps the record if any field contains it.

### Example
```dksh
var fruit = ["Apple", "pear", "banana"]
print("${fruit |> find("AP")}\n")
```
```output
["Apple"]
```

### Example: searching all fields of records
```dksh
var people = [{name: "Ann", city: "Oslo"}, {name: "Bob", city: "Rome"}]
$people |> find("rom")
```
```output
{"name":"Bob","city":"Rome"}
```

## union
- kind: stage
- usage: items |> union(list)
- summary: The items of both lists, each once.

Put two lists together and drop the repeats.

### Arguments
    items   your list
    list    the other list

It gives every item that is in either list, each once, in the order first seen: yours first. Items count as the same when == says so.

### Example
```dksh
print("${[1, 2, 3] |> union([3, 4])}\n")
```
```output
[1, 2, 3, 4]
```

### Example: merging two lists of names
```dksh
var monday = ["Ann", "Bob"]
var tuesday = ["Bob", "Cy"]
print("${monday |> union(tuesday)}\n")
```
```output
["Ann", "Bob", "Cy"]
```

## intersect
- kind: stage
- usage: items |> intersect(list)
- summary: The items that are also in the other list, each once.

Keep what two lists have in common.

### Arguments
    items   your list
    list    the other list

It gives the items of your list that are also in the other list, each once, in your list's order.

### Example
```dksh
var monday = ["Ann", "Bob"]
var tuesday = ["Bob", "Cy"]
print("${monday |> intersect(tuesday)}\n")
```
```output
["Bob"]
```

## except
- kind: stage
- usage: items |> except(list)
- summary: The items that are not in the other list, each once.

Take away from one list whatever is in another.

### Arguments
    items   your list
    list    the list of things to take away

It gives the items of your list that are not in the other list, each once, in your list's order.

### Example
```dksh
var everyone = ["Ann", "Bob", "Cy"]
var here = ["Bob"]
print("${everyone |> except(here)}\n")
```
```output
["Ann", "Cy"]
```

## uniq
- kind: stage
- usage: items |> uniq  or  items |> uniq(.field)
- summary: Each item once, keeping the first of those that are equal.

Drop repeated items, keeping the first of each.

    items |> uniq             each different item once
    records |> uniq(.field)   one record for each different value of that field
    uniq(items)               the same as items |> uniq

### Arguments
    items   a list, or the output before |>
    field   a field to compare by (optional)

Unlike the program uniq, the items need not be sorted first; the order of what is left is the order first seen.

### Example
```dksh
var colors = ["blue", "red", "blue"]
print("${$($colors |> uniq)}\n")
```
```output
["blue", "red"]
```

### Example: one record for each team
```dksh
var people = [{name: "Ann", team: "a"}, {name: "Bob", team: "a"}, {name: "Cy", team: "b"}]
$people |> uniq(.team)
```
```output
{"name":"Ann","team":"a"}
{"name":"Cy","team":"b"}
```

## any
- kind: stage
- usage: items |> any(condition)
- summary: Is the condition true for some item?

Ask a yes-or-no question about a list: is the test true for at least one item?

### Arguments
    items       a list, or the output before |>
    condition   a field comparison, or a function giving true or false

It gives true or false. It stops reading at the first item that passes. For an empty list it gives false.

### Example
```dksh
var people = [{name: "Bob", age: 25}, {name: "Cy", age: 40}]
print("${$($people |> any(.age > 30))}\n")
```
```output
true
```

### Example: using it in an if
```dksh
var sizes = [2, 8, 3]
if (sizes |> any(n => n > 5)) {
    print("something is big\n")
}
```
```output
something is big
```

## all
- kind: stage
- usage: items |> all(condition)
- summary: Is the condition true for every item?

Ask a yes-or-no question about a list: is the test true for every item?

### Arguments
    items       a list, or the output before |>
    condition   a field comparison, or a function giving true or false

It gives true or false. It stops reading at the first item that fails. For an empty list it gives true (nothing fails).

### Example
```dksh
var people = [{name: "Bob", age: 25}, {name: "Cy", age: 40}]
print("${$($people |> all(.age > 30))}\n")
```
```output
false
```

### Example: checking that all numbers are positive
```dksh
var prices = [3, 10, 1]
if (prices |> all(p => p > 0)) {
    print("all prices are fine\n")
}
```
```output
all prices are fine
```

## compact
- kind: stage
- usage: items |> compact  or  records |> compact(.field)
- summary: Leave out null items, or records where a field is null.

Remove missing values (null, the value that means "nothing here").

    items |> compact              leaves out items that are null
    records |> compact(.field)    leaves out records where that field is null (or missing)

### Arguments
    items     a list, or the output before |>
    records   a list of records
    field     the field that must not be null

Naming a field that no record has is an error.

### Example
```dksh
var rows = [{name: "Ann", phone: "555"}, {name: "Bob", phone: null}]
$rows |> compact(.phone)
```
```output
{"name":"Ann","phone":"555"}
```

### Example: removing nulls from a list
```dksh
print("${[1, null, 2] |> compact}\n")
```
```output
[1, 2]
```

## reject
- kind: stage
- usage: records |> reject(.a, .b)
- summary: All fields but these.

Keep every field except the ones you name, the opposite of select.

### Arguments
    records   a list of records, or one record
    a         a field to remove
    b         another; more may follow

Give one .field for each field to remove. It works on a list of records or on one record, and gives new records; the originals are not changed. Naming a field that no record has is an error.

### Example
```dksh
var users = [{name: "Ann", password: "x1"}]
$users |> reject(.password)
```
```output
{"name":"Ann"}
```

### Example: removing two fields
```dksh
var rows = [{id: 7, name: "pen", note: "old"}]
$rows |> reject(.id, .note)
```
```output
{"name":"pen"}
```

## get
- kind: stage
- usage: records |> get(.field)  or  get("a.b")
- summary: The value of one field.

Take out the value of one field, without the rest of the record.

    records |> get(.field)    a list with that field's value from each record
    records |> get("a.b")     b inside a, for records that hold records

### Arguments
    field   one .field, or its name in quotes

Given a single record (or a command that describes itself as one record, such as printenv), you get the value itself, not a list. A record that lacks the field gives null; if no record has it, that is an error.

### Example
```dksh
var rows = [{a: {b: 1}}, {a: {b: 2}}]
$rows |> get("a.b")
```
```output
1
2
```

### Example: getting one value from one record
```dksh
var person = {name: "Ann", age: 31}
var age = person |> get(.age)
print("${age}\n")
```
```output
31
```

## columns
- kind: stage
- usage: records |> columns
- summary: The names of the fields.

List the names of the fields that a list of records has, to find out what you can ask for.

It takes no arguments. It gives a list of names, in the order first met; records need not all have the same fields. It needs records: text is an error.

### Example
```dksh
var rows = [{name: "Ann"}, {age: 31}]
print("${$($rows |> columns)}\n")
```
```output
["name", "age"]
```

## groupBy
- kind: stage
- usage: records |> groupBy(.field)
- summary: Records gathered by a value: {key, count, items}.

Gathers records that share a value into groups.

### Arguments
    records   a list of records
    field     the field, or a function, to group by

The argument is a .field or a function. You get one record per value, in the order first seen: key (the value), count and items (the records). Rows marked "total": true are left out.
More: man dksh-language.

### Example
```dksh
var people = [{name: "Ann", team: "a"}, {name: "Bob", team: "b"}, {name: "Cy", team: "a"}]
$people |> groupBy(.team) |> select(.key, .count)
```
```output
{"key":"a","count":2}
{"key":"b","count":1}
```

## reverse
- kind: stage
- usage: items |> reverse
- summary: Last item first.

Turn a list round, so that the last item comes first.

It takes no arguments. It reads all items before it can give the first one. A common use is after sortBy, to get the largest first.

### Example
```dksh
var numbers = [1, 2, 3]
print("${$($numbers |> reverse)}\n")
```
```output
[3, 2, 1]
```

### Example: largest first
```dksh
var scores = [40, 90, 70]
print("${scores |> sortBy |> reverse}\n")
```
```output
[90, 70, 40]
```

## each
- kind: stage
- usage: items |> each(function)
- summary: Call the function for each item; gives nothing.

Do something with every item, one after the other, such as printing it. Unlike map, it makes no new list: it gives nothing back.

### Arguments
    items      a list, or the output before |>
    function   what to do with each item

To do something and keep the items going to the next stage, use tap.

### Example
```dksh
var names = ["Ann", "Bob"]
$names |> each(name => print("hello ${name}\n"))
```
```output
hello Ann
hello Bob
```

## insert
- kind: stage
- usage: records |> insert("name", value or function)
- summary: Add a field.

Add a new field to every record.

    records |> insert("name", value)

The first argument is the new field's name. The second is its value, or a function that is given the whole record and returns the value, such as r => r.price * 2.

It is an error if a record already has that field (use update to change it, or upsert to set it either way). (The function insert() that works on lists is something else.)

### Example
```dksh
var items = [{name: "pen", price: 2}]
$items |> insert("cheap", item => item.price < 5)
```
```output
{"name":"pen","price":2,"cheap":true}
```

### Example: giving every record the same value
```dksh
var people = [{name: "Ann"}, {name: "Bob"}]
$people |> insert("team", "red")
```
```output
{"name":"Ann","team":"red"}
{"name":"Bob","team":"red"}
```

## update
- kind: stage
- usage: records |> update("name", value or function)
- summary: Change a field.

Change a field that records already have.

    records |> update("name", value)

The first argument is the field's name. The second is the new value, or a function that is given the whole record, such as r => r.price * 2; .price * 2 works too.

Records without the field are left as they are (nothing is added: use upsert for that). Naming a field that no record has is an error.

### Example
```dksh
var items = [{name: "pen", price: 2}]
$items |> update("price", item => item.price * 10)
```
```output
{"name":"pen","price":20}
```

### Example: the short .field form
```dksh
var rows = [{s: 2}, {s: 5}]
$rows |> update("s", .s * 10) |> map(.s)
```
```output
20
50
```

## rename
- kind: stage
- usage: records |> rename("old", "new")
- summary: Give a field another name.

Give a field a different name.

old is the name it has, new the name you want; the order of the fields stays. Records without the old name are left as they are. It is an error if a record already has the new name, or if no record has the old one.

### Example
```dksh
var rows = [{nm: "pen", qty: 2}]
$rows |> rename("nm", "name")
```
```output
{"name":"pen","qty":2}
```

## default
- kind: stage
- usage: records |> default("name", value)  or  items |> default(value)
- summary: Fill in a field, or items, that are missing or null.

Fill in missing values (null, or a field that is not there) with a value of your choosing.

    records |> default("name", value)   for a field of records
    items |> default(value)             for items that are null

### Arguments
    name    the field to fill in, in quotes (records only)
    value   what to put where something is missing or null

The other values are left alone, including 0, false and empty text.

### Example
```dksh
var rows = [{name: "Ann", team: null}, {name: "Bob", team: "red"}]
$rows |> default("team", "none")
```
```output
{"name":"Ann","team":"none"}
{"name":"Bob","team":"red"}
```

### Example: replacing nulls in a list
```dksh
print("${[1, null, 3] |> default(0)}\n")
```
```output
[1, 0, 3]
```

## flatten
- kind: stage
- usage: items |> flatten  or  records |> flatten(.field)
- summary: One level of lists spread out.

Spread out lists that sit inside a list, one level deep.

    items |> flatten            [[1, 2], [3]] becomes [1, 2, 3]
    records |> flatten(.field)  one record for each value in that field's list

### Arguments
    items     a list holding lists
    records   a list of records
    field     the field holding a list

Only one level is opened: a list inside an inner list stays. With a field, the other fields are copied into each new record; a record whose field is not a list is kept as it is, and one with an empty list gives nothing.

### Example
```dksh
print("${[[1, 2], [3]] |> flatten}\n")
```
```output
[1, 2, 3]
```

### Example: one record per tag
```dksh
var posts = [{title: "hi", tags: ["a", "b"]}]
$posts |> flatten(.tags)
```
```output
{"title":"hi","tags":"a"}
{"title":"hi","tags":"b"}
```

## enumerate
- kind: stage
- usage: items |> enumerate
- summary: Each item with its number: {index, item}.

Number the items.

It takes no arguments. Each item becomes {index, item}: index is its position, counting from 0, and item is the value itself.

### Example
```dksh
var names = ["Ann", "Bob"]
$names |> enumerate
```
```output
{"index":0,"item":"Ann"}
{"index":1,"item":"Bob"}
```

### Example: printing a numbered list from 1
```dksh
var names = ["Ann", "Bob"]
for (entry in names |> enumerate) {
    print("${entry.index + 1}. ${entry.item}\n")
}
```
```output
1. Ann
2. Bob
```

## append
- kind: stage
- usage: items |> append(value or list, ...)
- summary: Add items at the end.

Add items at the end of a list.

Give one or more values. A list you give is opened up, so its items are added one by one, not as a list. It gives a new list; the original is not changed.

### Example
```dksh
var numbers = [1]
print("${$($numbers |> append(2, [3, 4]))}\n")
```
```output
[1, 2, 3, 4]
```

## prepend
- kind: stage
- usage: items |> prepend(value or list, ...)
- summary: Add items at the start.

Add items at the start of a list.

Give one or more values; they appear in the order you write them, before the list's own items. A list you give is opened up, one item at a time.

### Example
```dksh
var numbers = [3]
print("${$($numbers |> prepend(1, 2))}\n")
```
```output
[1, 2, 3]
```

## merge
- kind: stage
- usage: records |> merge(record or list of records)
- summary: Add the fields of another record, or of a list row by row.

Add the fields of another record to each record.

    records |> merge(record)           the same extra fields for every record
    records |> merge(list of records)  the first gets the first extra record, the second the second, and so on

When both have a field with the same name, the one you merge in wins. With a list that is shorter than yours, the remaining records are left as they are.

### Example
```dksh
var rows = [{name: "pen"}]
$rows |> merge({price: 2})
```
```output
{"name":"pen","price":2}
```

### Example: adding different fields row by row
```dksh
var names = [{name: "pen"}, {name: "bag"}]
var prices = [{price: 2}, {price: 20}]
$names |> merge(prices)
```
```output
{"name":"pen","price":2}
{"name":"bag","price":20}
```

## zip
- kind: stage
- usage: items |> zip(list)
- summary: Pairs of items, as many as the shorter has.

Pair up two lists, first with first, second with second.

### Arguments
    items   the list that gives the first of each pair
    list    the list that gives the second

It gives a list of pairs, each a list of two. There are as many pairs as the shorter list has; the rest of the longer one is dropped.

### Example
```dksh
var names = ["Ann", "Bob"]
var ages = [31, 25, 99]
print("${$($names |> zip(ages))}\n")
```
```output
[["Ann", 31], ["Bob", 25]]
```

## count
- kind: stage
- usage: items |> count
- summary: How many items.

How many items there are.

It takes no arguments and gives a whole number. Rows marked "total": true (summary lines that some programs add) are not counted. Items from a command are counted as they arrive, without keeping them in memory.

### Example
```dksh
printf 'a\nb\n' |> count
```
```output
2
```

### Example: counting the records that pass a test
```dksh
var people = [{age: 31}, {age: 20}, {age: 44}]
print("${people |> where(.age > 25) |> count}\n")
```
```output
2
```

## measure
- kind: stage
- usage: items |> measure  or  records |> measure(.field)
- summary: count, sum, min, max and avg of numbers.

Work out the totals of some numbers in one go.

    numbers |> measure           for a list of numbers
    records |> measure(.field)   for that field of records

### Arguments
    items     a list of numbers
    records   a list of records
    field     the field holding the numbers

It gives a record with count (how many numbers), sum, min (smallest), max (largest) and avg (the average). Nulls and rows marked "total": true are left out. A value that is not a number is an error. With no numbers, count and sum are 0 and the others are null.

### Example
```dksh
var prices = [2, 5]
print("${prices |> measure}\n")
```
```output
{count: 2, sum: 7, min: 2, max: 5, avg: 3.5}
```

### Example: measuring a field and using one result
```dksh
var files = [{name: "a", size: 120}, {name: "b", size: 300}]
var totals = files |> measure(.size)
print("${totals.sum} bytes in ${totals.count} files\n")
```
```output
420 bytes in 2 files
```

## reduce
- kind: stage
- usage: items |> reduce((sofar, item) => ..., start)
- summary: One value built from all items.

### Arguments
    items   a list, or the output before |>
    sofar   the result so far
    item    the next item
    start   the first value of sofar (optional)

The function gets sofar, the result so far, and item, the next one; what it returns is the new sofar. Without a start, the first item is used. An empty list without a start gives null.

### Example
```dksh
var numbers = [1, 2, 3]
print("${numbers |> reduce((sum, n) => sum + n)}\n")
```
```output
6
```

### Example: starting from a given value
```dksh
var numbers = [1, 2, 3]
print("${numbers |> reduce((sum, n) => sum + n, 10)}\n")
```
```output
16
```

## schema
- kind: stage
- usage: records |> schema
- summary: Each field and the types it holds.

Look at the shape of some records: which fields there are, and what type each holds (int for a whole number, float for a number with a fraction, string for text, bool for true or false, null for nothing). It is a good first step with data you do not know.

It takes no arguments and gives one record {field, type} for each field. Types that differ between records are joined with |, such as int|null. It needs records: text is an error.

### Example
```dksh
var rows = [{name: "pen", price: 2}]
$rows |> schema
```
```output
{"field":"name","type":"string"}
{"field":"price","type":"int"}
```

### Example: a field that is sometimes missing
```dksh
var rows = [{a: 1}, {a: null}]
$rows |> schema
```
```output
{"field":"a","type":"int|null"}
```

## tap
- kind: stage
- usage: items |> tap(function)
- summary: Call the function for each item and pass the item on.

Look at items as they pass by, without changing them. It runs your function for each item and then hands the same item on, so it is handy for seeing what goes through a chain.

### Arguments
    items      a list, or the output before |>
    function   run with each item; its result is ignored

To only act on the items and give nothing on, use each.

### Example
```dksh
var numbers = [1, 2]
var total = numbers |> tap(n => print("saw ${n}\n")) |> count
print("${total}\n")
```
```output
saw 1
saw 2
2
```

## lines
- kind: stage
- usage: text |> lines
- summary: A string split into its lines.

Cut a piece of text into its lines.

It takes no arguments and gives a list of the lines, without the line breaks. A line break at the very end does not make an extra empty line. Lines ending in CR LF (from Windows files) lose both characters, so
joining them again writes plain line breaks.

A text that is just a new line gives one empty line: [""].

### Example
```dksh
var poem = "roses\nviolets\n"
print("${poem |> lines}\n")
```
```output
["roses", "violets"]
```

### Example: counting the lines of a file
```dksh
file.write("list.txt", "milk\neggs\nbread\n")
var n = file.read("list.txt") |> lines |> count
print("${n} things to buy\n")
```
```output
3 things to buy
```

## table
- kind: stage
- usage: records |> table(field...)
- summary: The records drawn as a table, as text.

Draw records as a table of columns, as text.

    records |> table                 all fields
    records |> table(.name, .size)   only these

### Arguments
    records   a list of records
    field     the columns to show (default all)

The result is a string. On a terminal it fits the screen, leaving out right-hand columns that do not fit. A chain of records ending a statement on a terminal is shown this way anyway. It needs records, not text.

### Example
```dksh
var files = [{name: "a", size: 3}, {name: "bb", size: 12}]
$files |> table
```
```output
name  size
a        3
bb      12
```

### Example: showing only some fields
```dksh
var files = [{name: "a", size: 3, owner: "ann"}]
$files |> table(.name, .size)
```
```output
name  size
a        3
```

## list
- kind: stage
- usage: records |> list(field...)
- summary: Each record one field a line, as text.

Show records one field to a line, as text. It is for records too wide to fit in a table: every field is shown.

    records |> list
    records |> list(.name)    only these fields

### Arguments
    records   a list of records
    field     the fields to show (default all)

The result is a string. It needs records: text is an error.

### Example
```dksh
var book = {title: "Dune", pages: 412}
$book |> list
```
```output
title: Dune
pages: 412
```

### Example: choosing fields
```dksh
var book = {title: "Dune", pages: 412, shelf: "B2"}
$book |> list(.title, .shelf)
```
```output
title: Dune
shelf: B2
```

## tables
- kind: topic
- summary: Tables at the prompt.

When you type a command at the prompt and it has a description file (help descriptions), dksh can show its output as a neat table with boxed lines and rows numbered from 0. This happens with programs such as ls, df and du when the output goes to your screen.

In these cases you get the program's own, usual output instead:
    in scripts, pipes, redirections (> file) and $( )
    with command ls, or a path such as /bin/ls
    with an option that is about the text itself, such as ls -1 or ls --color

Set env.DKSH_TABLES = "off" (for example in your startup file) to turn tables off.

In a script, you can draw one yourself with |> table (help table).

### Example
```dksh
var rows = [{name: "pen", price: 2}]
$rows |> table
```
```output
name  price
pen       2
```

## subshell
- kind: topic
- summary: Isolated blocks.

A subshell is a block that runs in a separate copy of the shell. Changes to variables, env or the current folder (cd) are gone when it ends.

    subshell {
        statements
    }

It can be used as a value: what it returns comes back, but only data (numbers, text, lists, records). Files it writes or removes stay that way. Returning anything else, a function for example, is an error.

exit inside a subshell ends only the subshell. If it ends with a status other than 0, an error is raised where the subshell was called, which try can catch.
More: man dksh-language.

### Example
```dksh
var a = 1
var doubled = subshell {
    a = 3
    return a * 2
}
print("${a} ${doubled}\n")
```
```output
1 6
```

### Example: a subshell that exits with a failure
```dksh
try {
    subshell {
        exit(3)
    }
} catch (e) {
    print("${e.message}\n")
}
```
```output
subshell exited with status 3
```
