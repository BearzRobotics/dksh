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

### Returns
    a new list with what fn made of each item, in the same order and of the same length; [] for an empty list
    when the items come from a program's output (a sequence), a sequence that gives them one at a time as they are asked for
    with .name, each result is that field of the record, or null for a record without it

The list you gave is not changed. Naming a field that no record has is an error.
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

### Returns
    a new list of the items that passed, in the same order; [] when none did
    when the items come from a program's output (a sequence), a sequence that gives them one at a time as they are asked for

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

### Arguments
    items   a list, or the output before |>
    n       how many to take, 0 or more (leave out for one item)

### Returns
    without n: the first item itself, or null when there are no items
    with n: a list of the first n items, fewer when there are not that many; [] when there are none
    with n, and items from a program's output (a sequence): a sequence of those items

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
    a         a field to keep, written .name
    b         another; more may follow

### Returns
    a list of new records holding only the listed fields, in the order you list them; [] for an empty list
    for one record: one new record, not a list
    a listed field that a record lacks is null there
    when the items come from a program's output (a sequence), a sequence that gives them one at a time as they are asked for

Naming a field that no record has is an error. To remove some fields instead, use reject.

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
    field   what to sort by (optional); more may follow to break ties, see below

### Returns
    a new list with the same items in order, even when they came from a program's output; [] when there are none
    the list you gave is not changed

What you give decides the order:
    nothing                  the items themselves
    .field or "field"        that field
    a function of one item   sorts by what it returns
    (a, b) => b - a          compares two; a negative number puts a first

Smallest comes first; use |> reverse for largest first. Rows marked "total": true go last. When sorting by a field or a one-item function, so do missing (null) values. Equal items keep their order.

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

### Returns
    a new list with what fn made of each item, in the same order and of the same length; [] for an empty list
    when the items come from a program's output (a sequence), a sequence that gives them one at a time as they are asked for
    with .name, each result is that field of the record, or null for a record without it

The list you gave is not changed. Naming a field that no record has is an error.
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
    text     the text, or lines of text (such as a program's output)
    format   "json", "jsonl", "csv", "tsv", "zsv", "toml", "yaml", "xml" or "ziggy"

### Settings
    types       csv and tsv: false keeps every field as text (default true)
    partition   zsv: one value, or a list, of the partition column; only those rows are read (default all)
    dense       zsv: true puts back rows the index column shows are missing, with null fields (default false)
    check       zsv: true verifies what the file's first line promises (index, partitions, checksum) (default false)

### Returns
    json: whatever the text holds: a record, list, string, number, true, false or null
    jsonl: a list with one value per line that is not blank; [] for no lines
    csv, tsv and zsv: a list of records, one per row, keyed by the names in the first line; [] when there are no rows
    toml: one record; {} for empty text
    yaml: whatever the document holds (record, list or single value); null for empty text
    xml: the top element as a record {tag, attrs, content}: tag is its name, attrs a record of strings, content a list of strings and child elements ({} and [] when empty)
    ziggy: whatever the text holds; empty text is an error
    jsonl, csv, tsv and plain zsv reading a program's output give a sequence: one value or record at a time

In csv and tsv the first line names the fields, and numbers and true/false are converted (007, +5 and quoted fields stay text). Bad text is an error that says the line.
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

Turns data into text in a chosen format; the opposite of from.

### Arguments
    value    the data to turn into text
    format   "json", "jsonl", "csv", "tsv", "zsv", "toml", "yaml", "xml" or "ziggy"

### Settings
    structs   ziggy only: true writes records as structs .{ .name = v } where the names allow it (default false)

### Returns
    a string holding the data in that format, with no line break at the end
    csv and tsv: the line of names and one line per record; an empty list gives ""
    jsonl: one line of JSON per item

csv and tsv need records and write the names on the first line. tsv cannot hold a tab or line break. toml needs one record, not a list. xml needs a record of the form {tag, attrs, content}, as from("xml") gives.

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

### Arguments
    items   a list, or the output before |>
    n       how many to take, 0 or more (leave out for one item)

### Returns
    without n: the last item itself, or null when there are no items
    with n: a list of the last n items in their original order, fewer when there are not that many; [] when none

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

### Returns
    a new list of the items after the first n; [] when there are n items or fewer
    when the items come from a program's output (a sequence), a sequence that gives them one at a time as they are asked for

To leave out items at the end instead, use drop.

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

### Returns
    a new list without the last n items; [] when there are n items or fewer
    when the items come from a program's output (a sequence), a sequence that gives them one at a time as they are asked for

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

### Returns
    a new list of the items before the first one that fails the test; [] when the first item already fails
    when the items come from a program's output (a sequence), a sequence that gives them one at a time as they are asked for

The first item that fails the test ends the reading: later items are not looked at, even if they would pass. A command that is giving the items is stopped there. Compare where, which looks at every item.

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

### Returns
    a new list of the first item that fails the test and everything after it; [] when every item passes
    when the items come from a program's output (a sequence), a sequence that gives them one at a time as they are asked for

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

### Returns
    a list of lists of n items each; the last is shorter when the items do not divide evenly; [] when there are no items
    when the items come from a program's output (a sequence), a sequence that gives them one at a time as they are asked for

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

### Returns
    a list of lists, each holding n neighbouring items; [] when there are fewer than n items
    when the items come from a program's output (a sequence), a sequence that gives them one at a time as they are asked for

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
    records |> upsert("adult", p => p.age > 30)

The old records are not changed. insert is an error when the field exists; update leaves records without it alone.

### Arguments
    records   a list of records, or one record
    name      the field to set, as "name" or .name
    value     the new value, or a function that is given the whole record and returns it

### Returns
    a list of new records with the field set; [] for an empty list
    for one record: one new record, not a list
    when the items come from a program's output (a sequence), a sequence that gives them one at a time as they are asked for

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

Going from rows to columns, a record that lacks a field gives null there. Going back, every field of the record must be a list, and all lists must be the same length, or it is an error.

### Arguments
    records   a list of records; or one record whose fields all hold lists of the same length

### Returns
    for a list of records: one record with a list for each field, such as {name: [..], age: [..]}; {} for an empty list
    for a record of lists: a list of records, one per position; [] when the lists are empty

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
    key       the field both share, as .name or "name"
    left      used instead of key: the field name in your records
    right     and the field name in the other records

### Settings
    left   true also keeps your records that have no partner (default false)

### Returns
    a new list of records, one for each pair that match: your fields, then the other record's
    a field in both keeps your value and the other is added as name_right (the shared key is not repeated)
    [] when nothing matches; with {left: true}, your records without a partner are included unchanged

Records with the same .key value become one record with the fields of both. Use two names when the field is called differently (yours first). A null key matches nothing.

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

### Arguments
    record   one record

### Returns
    a list with one record {key, value} per field, in the record's order: key is the field's name, value what it holds
    [] for an empty record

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

Upper and lower case are treated as the same. For plain values it looks at the value as text; for records it looks at every field and keeps the record if any field contains it.

### Arguments
    items   a list, or the output before |>
    text    what to look for; it must not be empty

### Returns
    a new list of the items or records that contain the text, unchanged; [] when none does
    when the items come from a program's output (a sequence), a sequence that gives them one at a time as they are asked for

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

### Returns
    a new list of every item that is in either list, each once, in the order first seen: yours first; [] when both are empty

Items count as the same when == says so.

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

### Returns
    a new list of your items that are also in the other list, each once, in your list's order; [] when none are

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

### Returns
    a new list of your items that are not in the other list, each once, in your list's order; [] when none are left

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
    field   a field to compare by (optional); more may follow, up to 8

### Returns
    a new list without repeats, keeping the first of each, in the order first seen; [] for an empty list
    when the items come from a program's output (a sequence), a sequence that gives them one at a time as they are asked for

Unlike the program uniq, the items need not be sorted first.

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

### Returns
    true when at least one item passes the test, else false; false for an empty list

It stops reading at the first item that passes.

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

### Returns
    true when every item passes the test, else false; true for an empty list (nothing fails)

It stops reading at the first item that fails.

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
    field     the field that must not be null (optional); more may follow, and all must not be null

### Returns
    a new list without the null items, or without the records where the field is null or missing; [] when nothing is left
    when the items come from a program's output (a sequence), a sequence that gives them one at a time as they are asked for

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
    a         a field to remove, written .name
    b         another; more may follow

### Returns
    a list of new records without the named fields; [] for an empty list
    for one record: one new record, not a list
    when the items come from a program's output (a sequence), a sequence that gives them one at a time as they are asked for

The originals are not changed. Naming a field that no record has is an error.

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

    records |> get(.name)
    records |> get("a.b")     b inside a, for records that hold records

### Arguments
    records   a list of records, or one record
    field     one .field, or its name in quotes; "a.b" reaches inside

### Returns
    a list with the field's value from each record, null where a record lacks it; [] for an empty list
    for one record: the value itself, or null
    when the items come from a program's output (a sequence), a sequence that gives them one at a time as they are asked for

A command that describes itself as one record (such as printenv) counts as one record. If no record has the field, that is an error.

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

The records need not all have the same fields. It needs records: text is an error.

### Arguments
    records   a list of records, or one record

### Returns
    a list of the field names (strings), each once, in the order first met; [] for an empty list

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
    field     what to group by: .name, "name" or a function of one record

### Returns
    a list with one record per group, in the order first seen; [] for no items
    key     the value the group shares (null for records without the field)
    count   how many records are in the group
    items   the list of those records

Rows marked "total": true are left out.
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

It reads all items before it can give the first one. A common use is after sortBy, to get the largest first.

### Arguments
    items   a list, or the output before |>

### Returns
    a new list with the same items, last first; [] for an empty list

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

Do something with every item, one after the other, such as printing it. Unlike map, it makes no new list.

### Arguments
    items      a list, or the output before |>
    function   what to do with each item

### Returns
    null: nothing comes back, since it is run for what the function does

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

A function is written like this: r => r.price * 2.

It is an error if a record already has that field (use update to change it, or upsert to set it either way). (The function insert() that works on lists is something else.)

### Arguments
    records   a list of records, or one record
    name      the new field's name, as "name" or .name
    value     its value, or a function that is given the whole record and returns it

### Returns
    a list of new records with the field added at the end; [] for an empty list
    for one record: one new record, not a list
    when the items come from a program's output (a sequence), a sequence that gives them one at a time as they are asked for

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

A function is written like this: r => r.price * 2; .price * 2 works too.

Nothing is added to records without the field: use upsert for that. Naming a field that no record has is an error.

### Arguments
    records   a list of records, or one record
    name      the field to change, as "name" or .name
    value     the new value, or a function that is given the whole record and returns it

### Returns
    a list of records with the field changed; records without the field are as they were; [] for an empty list
    for one record: one record, not a list
    when the items come from a program's output (a sequence), a sequence that gives them one at a time as they are asked for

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

The order of the fields stays. It is an error if a record already has the new name, or if no record has the old one.

### Arguments
    records   a list of records, or one record
    old       the name the field has, as "old" or .old
    new       the name you want

### Returns
    a list of records with the field renamed; records without the old name are as they were; [] for an empty list
    for one record: one record, not a list
    when the items come from a program's output (a sequence), a sequence that gives them one at a time as they are asked for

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
    items     a list, or the output before |>
    name      the field to fill in, in quotes (records only)
    value     what to put where something is missing or null

### Returns
    a list with the missing values filled in; other items and fields are as they were; [] for an empty list
    for one record and a name: one record, not a list
    when the items come from a program's output (a sequence), a sequence that gives them one at a time as they are asked for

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
    field     the field holding a list (optional)

### Returns
    a new list, one level flatter; [] when there is nothing to give
    with a field: new records, one per value in that field's list, with the field holding that single value
    when the items come from a program's output (a sequence), a sequence that gives them one at a time as they are asked for

Only one level is opened: a list inside an inner list stays. With a field, the other fields are copied into each new record; a record whose field is not a list is kept as it is, and one with an empty list adds no record.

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

### Arguments
    items   a list, or the output before |>

### Returns
    a list with one record {index, item} per item: index is its position counting from 0, item the value; [] for none
    when the items come from a program's output (a sequence), a sequence that gives them one at a time as they are asked for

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

The original list is not changed.

### Arguments
    items   a list, or the output before |>
    value   one or more values; a list is opened up, so its items are added one by one

### Returns
    a new list of the old items followed by the added ones
    when the items come from a program's output (a sequence), a sequence that gives them one at a time as they are asked for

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

### Arguments
    items   a list, or the output before |>
    value   one or more values; a list is opened up, one item at a time

### Returns
    a new list of the added values, in the order you write them, followed by the old items
    when the items come from a program's output (a sequence), a sequence that gives them one at a time as they are asked for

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

### Arguments
    records   a list of records, or one record
    other     one record, or a list of records

### Returns
    a list of new records with the extra fields; [] for an empty list
    for one record: one record, not a list
    when the items come from a program's output (a sequence), a sequence that gives them one at a time as they are asked for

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

### Returns
    a list of pairs, each a list of two: [yours, other]; as many as the shorter list has; [] when either is empty
    when the items come from a program's output (a sequence), a sequence that gives them one at a time as they are asked for

The rest of the longer one is dropped.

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

Rows marked "total": true (summary lines that some programs add) are not counted. Items from a command are counted as they arrive, without keeping them in memory.

### Arguments
    items   a list, or the output before |>

### Returns
    a whole number: how many items there are; 0 for none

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
    field     the field holding the numbers, or a function of the item (optional)

### Returns
    one record with these fields:
    count   how many numbers there were
    sum     their total: a whole number if all were whole, else a float
    min     the smallest; null when there are no numbers
    max     the largest; null when there are no numbers
    avg     the average, a float; null when there are no numbers (count and sum are then 0)

Nulls and rows marked "total": true are left out. A value that is not a number is an error.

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

### Returns
    what the function returned last: any type
    with no items: start, or null without a start
    with one item and no start: that item

The function gets sofar, the result so far, and item, the next one; what it returns is the new sofar. Without a start, the first item is used.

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

It needs records: text is an error.

### Arguments
    records   a list of records, or one record

### Returns
    a list with one record {field, type} per field, in the order first met; [] for an empty list
    field   the field's name
    type    the type name, or several joined with | such as int|null (null also when a record lacks the field)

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

### Returns
    a new list of the same items, unchanged; [] for an empty list
    when the items come from a program's output (a sequence), a sequence that gives them one at a time as they are asked for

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

A line break at the very end does not make an extra empty line. Lines ending in CR LF (from Windows files) lose both characters, so
joining them again writes plain line breaks.

A text that is just a new line gives one empty line: [""].

### Arguments
    text   the text to cut; or a list of texts, each of which is cut

### Returns
    a list of strings, one per line, without the line breaks; [] for empty text
    for lines coming from a program's output (a sequence), a sequence of them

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
    records   a list of records, or one record
    field     the columns to show, as .name; more may follow (default all)

### Returns
    a string: the drawn table, with no line break at the end; "" for an empty list

On a terminal it fits the screen, leaving out right-hand columns that do not fit. A chain of records ending a statement on a terminal is shown this way anyway. It needs records, not text.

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
    records   a list of records, or one record
    field     the fields to show, as .name; more may follow (default all)

### Returns
    a string: one line "name: value" for each field, with no line break at the end; "" for an empty list

It needs records: text is an error.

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
