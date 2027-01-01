# Data formats

## json
- kind: group
- usage: json.NAME(...)
- summary: Read and write JSON.

JSON is a common text format for data, used by web services and settings files: {"name": "Ann", "tags": ["a", "b"]}.

The json group turns such text into values, and back. A JSON object becomes a map (named values, read as m.name), an array a list (a[0]).

    json.parse      text you already have, to values
    json.stringify  values to text
    json.load       read a file
    json.save       write a file

Type help json.parse and so on for details.

### Example
```dksh
var pet = json.parse('{"name": "Rex", "age": 3}')
print("${pet.name} is ${pet.age}\n")
```
```output
Rex is 3
```

### Example: change a file
```dksh
json.save("pet.json", {name: "Rex", age: 3})
var pet = json.load("pet.json")
pet.age += 1
json.save("pet.json", pet)
print(file.read("pet.json"))
```
```output
{
  "name": "Rex",
  "age": 4
}
```

## yaml
- kind: group
- usage: yaml.NAME(...)
- summary: Read and write YAML.

YAML is a text format for settings files, written with indentation and "name: value" lines. The yaml group reads it into values your script can use and writes values back.

    yaml.parse      text you already have, to values
    yaml.stringify  values to text
    yaml.load       read a file
    yaml.save       change a file, keeping its comments

A file holds one document. Type help yaml.load and so on for details.

### Example
```dksh
var server = yaml.parse("name: web\nport: 80\n")
print("${server.name} listens on ${server.port}\n")
```
```output
web listens on 80
```

## xml
- kind: group
- usage: xml.NAME(...)
- summary: Read and write XML.

XML is a text format made of tags, such as <host name="a">up</host>. The xml group reads it into values and writes values back.

Each tag becomes a map (a collection of named values) with three entries: tag (its name), attrs (the name="value" settings inside the tag) and content (an array, or list, of the text and tags inside it).

    xml.parse, xml.load       read text or a file
    xml.stringify, xml.save   write text or a file

Type help xml.parse and so on for details.

### Example
```dksh
var host = xml.parse('<host name="alpha">up</host>')
print("${host.attrs.name} is ${host.content[0]}\n")
```
```output
alpha is up
```

## plist
- kind: group
- usage: plist.NAME(...)
- summary: Read property lists (macOS).

A property list (plist) is the settings file format of macOS, used by launchd, preferences and SystemVersion.plist. The plist group reads them, in the XML form or the binary form. It can only read, not write.

    plist.parse   text you already have
    plist.load    a file

It works on every system, not only macOS. Type help plist.parse for details.

### Example
```dksh
var xmlText = "<plist><dict><key>Label</key><string>demo</string></dict></plist>"
print("${plist.parse(xmlText).Label}\n")
```
```output
demo
```

## ziggy
- kind: group
- usage: ziggy.NAME(...)
- summary: Read and write Ziggy.

Ziggy is a data format used for settings files by the Zig programming language (ziggy-lang.io). The ziggy group reads it into values and writes values back.

    ziggy.parse      text you already have, to values
    ziggy.stringify  values to text
    ziggy.load       read a file
    ziggy.save       write a file

Type help ziggy.parse and so on for details.

### Example
```dksh
var cfg = ziggy.parse(".port = 80,\n")
print("${cfg.port}\n")
```
```output
80
```

## csv
- kind: group
- usage: csv.NAME(...)
- summary: Read and write CSV.

CSV (comma-separated values) is a plain text table: one line per row, with commas between the cells. Spreadsheets can save and open it. The first line names the columns.

The csv group reads such a table into an array (a list) of records, one map of named values per row, and writes records back.

    csv.parse      text you already have
    csv.stringify  records to text
    csv.load       read a file
    csv.save       write a file

Type help csv.parse and so on for details.

### Example
```dksh
var rows = csv.parse("name,qty\napple,3\npear,5\n")
for (r in rows) {
    print("${r.name}: ${r.qty}\n")
}
```
```output
apple: 3
pear: 5
```

## tsv
- kind: group
- usage: tsv.NAME(...)
- summary: Read and write tab-separated text.

TSV (tab-separated values) is a plain text table like CSV, but with a tab between the cells. The first line names the columns. Many programs print or accept it.

The tsv group reads such a table into an array (a list) of records, one map of named values per row, and writes records back: tsv.parse, tsv.stringify, tsv.load and tsv.save.

Type help tsv.parse and so on for details.

### Example
```dksh
var rows = tsv.parse("name\tqty\napple\t3\n")
print("${rows[0].name}: ${rows[0].qty}\n")
```
```output
apple: 3
```

## zsv
- kind: group
- usage: zsv.NAME(...)
- summary: Read and write zsv, CSV with column types.

zsv is CSV (a plain text table with commas between cells) whose first line also says what kind of value each column holds, such as a whole number or true/false. That way numbers come back as numbers and an empty cell as null (no value). Ordinary CSV readers can still read the file.

    zsv.parse, zsv.load         read text or a file
    zsv.stringify, zsv.save     write text or a file
    zsv.schema                  what the header of a file says

The format is described at codeberg.org/jangorecki/zsv. Type help zsv.load and so on for details.

### Example
```dksh
zsv.save("pets.zsv", [{name: "Rex", age: 3}])
print(file.read("pets.zsv"))
print("${zsv.load("pets.zsv")}\n")
```
```output
name~str~0~zsv,age~u8
Rex,3
[{name: "Rex", age: 3}]
```

## yaml.parse
- kind: function
- usage: yaml.parse(text)
- summary: Read one YAML document.

Turns YAML text you already have into values. To read a file, use yaml.load.

### Arguments
    text   the YAML, as a string

Only one document is read; several (split by ---) are an error.

A merge key (<<) is not merged: it stays a key named <<. A tag such as !!str is accepted and ignored. yes, no, on and off stay text, and 0x1F is read as the number 31.

### Returns
    the value the document holds: usually a map (read as m.name) for "name: value" lines, or a list for "- item" lines; a single word or number alone comes back as itself
    true/false become booleans and numbers become int or float; null, ~ or nothing after "name:" becomes null
    other words, dates such as 2024-01-01 and numbers too large for dksh stay strings; map keys are always strings; an alias (a repeated earlier value) is a separate copy
    null for empty text

### Example
```dksh
var server = yaml.parse("port: 80\nname: web\n")
print("${server.name} ${server.port}\n")
```
```output
web 80
```

## yaml.stringify
- kind: function
- usage: yaml.stringify(v)
- summary: Write a value as YAML.

Turns a value from your script into YAML text. Use it to show data, or to hand it to a program that wants YAML. To write a file, use yaml.save.

### Arguments
    v   the value to write, usually a map or an array

Text that would be read as something else, such as "true", is put in quotes so that it stays text.

### Returns
    a string: the YAML text, ending with a newline

### Example
```dksh
print(yaml.stringify({name: "web", port: 80}))
```
```output
name: web
port: 80
```

### Example: text that looks like true is quoted
```dksh
print(yaml.stringify({answer: "true", list: ["a", "b"]}))
```
```output
answer: "true"
list:
  - a
  - b
```

## yaml.load
- kind: function
- usage: yaml.load(path)
- summary: Read a YAML file.

Reads a YAML file. It is yaml.parse for a file.

### Arguments
    path   the file to read

A file that is missing or not readable as one YAML document is an error you can catch with try and catch. See help yaml.parse for how YAML turns into values.

### Returns
    the value the file holds, usually a map or a list, made as by yaml.parse; null for an empty file

### Example
```dksh
file.write("server.yaml", "port: 80\n")
var server = yaml.load("server.yaml")
print("${server.port}\n")
```
```output
80
```

## yaml.save
- kind: function
- usage: yaml.save(path, v)
- summary: Write a YAML file, keeping its comments.

Writes a YAML file, changing only what differs, so comments (starting with #) stay.

### Arguments
    path   the file to write
    v      the whole new contents

A name left out of v is REMOVED from the file.

If the file cannot be changed without losing something, it is left alone and that is an error. A failed write keeps the old file.
More: man dksh-language.

A comment above a name that is removed goes with it.

### Returns
    null (nothing): it is run to change the file; if the file already says the same, it is not touched

### Example
```dksh
file.write("server.yaml", "# the web port\nport: 80\n")
var server = yaml.load("server.yaml")
server.port = 8080
yaml.save("server.yaml", server)
print(file.read("server.yaml"))
```
```output
# the web port
port: 8080
```

## csv.parse
- kind: function
- usage: csv.parse(text, options)
- summary: Records from CSV text: the first row names the fields.

The first line names the columns. Use csv.load for a file.

### Arguments
    text      the CSV (a table with commas between cells), as a string
    options   optional map of settings, see below

### Settings
    types   false: keep every cell as text (default true: numbers and true/false are converted)

Quote a cell that holds a comma, quote or line break. A row with the wrong number of cells is an error, and so is a header with the same name twice.

More: man dksh-language.

Only a comma separates cells. Blank lines are skipped.

### Returns
    a list with one map per row after the first line; each map has one entry for each column, named as the header names it, so you write row.name
    a cell is a string, or an int, float or boolean when it looks like one and types is not false; a quoted cell stays a string; an empty cell is ""
    [] for empty text, or a header with no rows

### Example
```dksh
var rows = csv.parse("name,qty\napple,3\npear,5\n")
print("${rows[1].name} ${rows[0].qty + rows[1].qty}\n")
```
```output
pear 8
```

### Example: keep leading zeros by leaving everything as text
```dksh
var rows = csv.parse("code\n007\n", {types: false})
print("${rows[0].code}\n")
```
```output
007
```

## csv.stringify
- kind: function
- usage: csv.stringify(records)
- summary: Records as CSV text, with a header row.

Turn records into CSV text with a header line naming the columns. To write a file, use csv.save.

### Arguments
    records   a list of maps, one for each row

The columns are all the names, in the order first seen; a missing or null one leaves the cell empty. A cell with a comma, quote, line break, or a space at its start or end is quoted. A list or map in a cell is written as JSON. One map on its own is written as one row.

Text that looks like a number or true or false is written without quotes, so csv.parse reads it back as a number or a boolean. Read with {types: false} to keep every cell as text.

### Returns
    a string: the header line and one line per map, with no line break after the last row (except when that row is a single empty cell)
    "" for an empty list

### Example
```dksh
var fruit = [{name: "apple", qty: 3}, {name: "pear", qty: 5}]
print("${csv.stringify(fruit)}\n")
```
```output
name,qty
apple,3
pear,5
```

### Example: quoting and a missing value
```dksh
var people = [{name: "Ann", likes: "tea, cake"}, {name: "Bo"}]
print("${csv.stringify(people)}\n")
```
```output
name,likes
Ann,"tea, cake"
Bo,
```

## csv.load
- kind: function
- usage: csv.load(path, options)
- summary: Read a CSV file.

Reads a CSV file (a table with commas between the cells). The first line of the file names the columns.

### Arguments
    path      the file, as text in quotes
    options   optional map of settings, see below

### Settings
    types   false: keep every cell as text (default true: numbers and true/false are converted)

A missing file, or a row with the wrong number of cells, is an error you can catch.
See help csv.parse for how cells become values.

### Returns
    a list with one map per row, its entries named by the header line; cells are converted as by csv.parse, and an empty cell is ""
    [] for an empty file, or one with only the header line

### Example
```dksh
file.write("fruit.csv", "name,qty\napple,3\n")
var rows = csv.load("fruit.csv")
print("${rows[0].name} ${rows[0].qty}\n")
```
```output
apple 3
```

### Example: add up a column
```dksh
file.write("sales.csv", "item,price\npen,2\nbag,30\n")
var total = 0
for (row in csv.load("sales.csv")) {
    total += row.price
}
print("${total}\n")
```
```output
32
```

## csv.save
- kind: function
- usage: csv.save(path, records)
- summary: Replace a file with CSV.

Writes records to a file as CSV (a table with commas between the cells).

### Arguments
    path      the file, as text in quotes
    records   a list of maps (named values), one per row

The whole file is replaced (old contents are lost) and ends with a line break (an empty list leaves an empty file). To change some rows, load them, change them and save them all. See help csv.stringify for how the header and cells are written.

### Returns
    null (nothing): it is run to write the file

### Example
```dksh
csv.save("pets.csv", [{name: "Rex", age: 3}])
print(file.read("pets.csv"))
```
```output
name,age
Rex,3
```

### Example: load, change, save
```dksh
file.write("pets.csv", "name,age\nRex,3\n")
var pets = csv.load("pets.csv")
pets[0].age += 1
csv.save("pets.csv", pets)
print(file.read("pets.csv"))
```
```output
name,age
Rex,4
```

## tsv.parse
- kind: function
- usage: tsv.parse(text, options)
- summary: Records from TSV text: the first row names the fields.

Reads TSV text (a table with a tab between cells). The first line names the columns. For a file use tsv.load.

### Arguments
    text      the TSV, as a string
    options   optional map of settings, see below

### Settings
    types   false: keep every cell as text (default true: numbers and true/false are converted)

Quotes are ordinary characters. A row with the wrong number of cells is an error.
More: man dksh-language.

### Returns
    a list with one map per row after the first line; each map has one entry for each column, named as the header names it
    a cell is a string, or an int, float or boolean when it looks like one and types is not false; an empty cell is ""
    [] for empty text, or a header with no rows

### Example
```dksh
var rows = tsv.parse("name\tqty\napple\t3\n")
print("${rows[0].name} ${rows[0].qty}\n")
```
```output
apple 3
```

### Example: spaces stay inside a cell
```dksh
var rows = tsv.parse("city\tcode\nNew York\t007\n", {types: false})
print("${rows[0].city} / ${rows[0].code}\n")
```
```output
New York / 007
```

## tsv.stringify
- kind: function
- usage: tsv.stringify(records)
- summary: Records as TSV text, with a header row.

TSV is a table with a tab between the cells; the first line names the columns. To write a file, use tsv.save.

### Arguments
    records   a list of maps, one for each row

The columns are all the names, in the order first seen; a missing or null value leaves the cell empty. One map on its own is written as one row. A cell that holds a tab or a line break is an error; use csv.stringify for such data.

More: man dksh-language.

### Returns
    a string: the header line and one line per map, with no line break after the last row (except when that row is a single empty cell)
    "" for an empty list

### Example
```dksh
print("${tsv.stringify([{name: "apple", qty: 3}])}\n")
```
```output
name	qty
apple	3
```

### Example: a tab inside a cell is refused
```dksh
try {
    tsv.stringify([{note: "a\tb"}])
} catch (e) {
    print("cannot be written as TSV\n")
}
```
```output
cannot be written as TSV
```

## tsv.load
- kind: function
- usage: tsv.load(path, options)
- summary: Read a TSV file.

Reads a TSV file (a table with a tab between the cells). The first line of the file names the columns.

### Arguments
    path      the file, as text in quotes
    options   optional map of settings, see below

### Settings
    types   false: keep every cell as text (default true: numbers and true/false are converted)

A missing file, or a row with the wrong number of cells, is an error you can catch.

See help tsv.parse for how cells become values.

### Returns
    a list with one map per row, its entries named by the header line; cells are converted as by tsv.parse, and an empty cell is ""
    [] for an empty file, or one with only the header line

### Example
```dksh
file.write("fruit.tsv", "name\tqty\napple\t3\n")
var rows = tsv.load("fruit.tsv")
print("${rows[0].name} ${rows[0].qty}\n")
```
```output
apple 3
```

## tsv.save
- kind: function
- usage: tsv.save(path, records)
- summary: Replace a file with TSV.

Writes records to a file as TSV (a table with a tab between the cells).

### Arguments
    path      the file, as text in quotes
    records   a list of maps (named values), one per row

The whole file is replaced (old contents are lost) and ends with a line break (an empty list leaves an empty file). A cell that holds a tab or a line break is an error. See help tsv.stringify.

### Returns
    null (nothing): it is run to write the file

### Example
```dksh
tsv.save("pets.tsv", [{name: "Rex", age: 3}])
print(file.read("pets.tsv"))
```
```output
name	age
Rex	3
```

## zsv.parse
- kind: function
- usage: zsv.parse(text, options)
- summary: Records from zsv text, each field of its column's type.

Read zsv text. zsv is CSV whose header says each column's type, as in n~u8~0~zsv (column n, a small whole number). Use zsv.load for a file.

### Arguments
    text      the zsv, as a string
    options   optional map of settings, see below

### Settings
    partition   one value, or a list: read only the rows with these in the grouping column (default: all rows)
    dense       true: add all-null rows where the index skips numbers (default false)
    check       true: also verify the index, partitions, rpl mark and checksum (default false)

Without the ~zsv mark on the header the text is read as plain CSV.

A cell that does not fit its type is an error naming the line.

More: man dksh-language.

### Returns
    a list with one map per row, with one entry for each column, named as the header names it
    each value has its column's type: int, float, boolean or string; an empty cell is null and "" is an empty string; a whole number too large for dksh stays a string
    for plain CSV (no ~zsv mark) every value is a string and an empty cell is ""
    [] for empty text, or a header with no rows

### Example
```dksh
var rows = zsv.parse("n~u8~0~zsv,ok~bool\n1,true\n2,\n")
print("${rows}\n")
```
```output
[{n: 1, ok: true}, {n: 2, ok: null}]
```

## zsv.stringify
- kind: function
- usage: zsv.stringify(records, options)
- summary: Records as zsv text, types chosen from the values.

Turns records (a list of maps, one per row; one map is one row) into zsv text: CSV whose header line says the type of each column. To write a file, use zsv.save.

### Arguments
    records   a list of maps, one for each row
    options   optional map of settings, see below

### Settings
    types       a map of column name to type, such as {n: "i32"}; {date: ""} means no type (default: chosen from the values)
    detect      true: also read numbers and true/false out of strings when choosing types (default false)
    index       the name of a whole-number column whose values only grow (default: none)
    partition   the name of a column to group the rows by (default: none)
    rpl         true: mark that every row is one line; left out if a value has a line break (default false)
    ts          true: record in the header the time it was written (default false)
    md5         true: record in the header a checksum of the rows (default false)
    sep         one character to put between cells instead of a comma (default ",")

Types are chosen from the values: the smallest whole-number type that fits, else f64, bool or str. A column that is all null gets no type. Dates, lists and maps are written as text. With partition, rows of the same group are moved together.

More: man dksh-language.

### Returns
    a string: the header line and one line per record, ending with a line break
    "" for an empty list

### Example
```dksh
print(zsv.stringify([{n: 1}, {n: -2}]))
```
```output
n~i8~0~zsv
1
-2
```

## zsv.load
- kind: function
- usage: zsv.load(path, options)
- summary: Read a zsv file.

Reads a zsv file (CSV with a type for each column).

### Arguments
    path      the file, as text in quotes
    options   optional map of settings, see below

### Settings
    partition   one value, or a list: read only the rows with these in the grouping column (default: all rows)
    dense       true: add all-null rows where the index skips numbers (default false)
    check       true: also verify the index, partitions, rpl mark and checksum (default false)

With partition (and not check), only the header and those parts of the file are read, which is quick for big files.

A missing file or a badly formed one is an error you can catch.

### Returns
    a list with one map per row, as zsv.parse gives: numbers as int or float, true/false as booleans, empty cells as null (all strings for plain CSV)
    [] for an empty file, or one with only the header line

### Example
```dksh
file.write("pets.zsv", "name~str~0~zsv,age~u8\nRex,3\n")
var pets = zsv.load("pets.zsv")
print("${pets[0].name} is ${pets[0].age}\n")
```
```output
Rex is 3
```

### Example: read only one group of rows
```dksh
var sales = [{year: 2024, total: 5}, {year: 2025, total: 7}]
zsv.save("sales.zsv", sales, {partition: "year"})
print("${zsv.load("sales.zsv", {partition: 2025})}\n")
```
```output
[{year: 2025, total: 7}]
```

## zsv.save
- kind: function
- usage: zsv.save(path, records, options)
- summary: Replace a file with zsv.

Writes records to a file as zsv (CSV with a type for each column).

### Arguments
    path      the file, as text in quotes
    records   a list of maps (named values), one per row
    options   optional map of settings, see below

### Settings
    types       a map of column name to type; "" means no type (default: chosen from the values)
    detect      true: also read numbers and true/false out of strings (default false)
    index       the name of a whole-number column whose values only grow (default: none)
    partition   the name of a column to group the rows by (default: none)
    rpl         true: mark that every row is one line (default false)
    ts          true: record the time written (default false)
    md5         true: record a checksum of the rows (default false)
    sep         one character between cells (default ",")

The whole file is replaced. If you edit a zsv file by hand, its partition map or checksum may become wrong: load it with {check: true} to find out, and save the records again to rebuild them.

### Returns
    null (nothing): it is run to write the file

### Example
```dksh
zsv.save("ids.zsv", [{id: 1}], {index: "id"})
print(file.read("ids.zsv"))
```
```output
id~u8-index~0~zsv
1
```

### Example: turn a CSV file into zsv
```dksh
file.write("data.csv", "n,name\n1,a\n")
zsv.save("data.zsv", csv.load("data.csv"))
print(file.read("data.zsv"))
```
```output
n~u8~0~zsv,name~str
1,a
```

## zsv.schema
- kind: function
- usage: zsv.schema(path)
- summary: What the header of a zsv file says.

Reads only the first line of a zsv file (CSV with column types), to tell you what is in it without reading the rows.
More: man dksh-language.

### Arguments
    path   the zsv or CSV file to look at

### Returns
    a map with these entries:
    zsv          true when the header has the ~zsv mark, false for a plain CSV file
    columns      a list with one map per column: name, type, index and partitions (below)
      name         the column name, a string
      type         a string such as "u8" or "str"; null when the column has no type (always for plain CSV)
      index        true for the column whose values only grow
      partitions   for the grouping column, a list of its values as strings; null for every other column
    separator    the character between cells, a string
    rowPerLine   true when the header marks every row as one line
    time         when it was written, in seconds since 1970; null if not recorded
    md5          the recorded checksum, a string; null if not recorded
    for an empty file, columns is []

### Example
```dksh
zsv.save("ids.zsv", [{id: 1}])
print("${zsv.schema("ids.zsv").columns[0].type}\n")
```
```output
u8
```

### Example: list the columns
```dksh
zsv.save("pets.zsv", [{name: "Rex", age: 3}])
for (c in zsv.schema("pets.zsv").columns) {
    print("${c.name}: ${c.type}\n")
}
```
```output
name: str
age: u8
```

## ziggy.parse
- kind: function
- usage: ziggy.parse(text)
- summary: Read a Ziggy document.

Reads Ziggy text that you already have. Use ziggy.load for a file.

### Arguments
    text   the Ziggy, as a string

Braces are optional at the top. An empty document or a name written twice is an error.

More: man dksh-language.

### Returns
    the value the document holds, usually a map (named values):
    struct  .{ .k = v }  and dictionary  { "k": v }  become a map; a list becomes a list
    enum  .name  becomes the string "name"; union  .name(v)  becomes the map {name: v}
    strings, numbers (int or float), true, false and null stay themselves

### Example
```dksh
var c = ziggy.parse(".port = 80,\n.tags = [\"a\", \"b\"], // a comment")
print("${c.port} ${c.tags}\n")
```
```output
80 ["a", "b"]
```

## ziggy.stringify
- kind: function
- usage: ziggy.stringify(v, {structs: false})
- summary: Write a value as Ziggy.

Turns a value into Ziggy text. To write a file, use ziggy.save.

### Arguments
    v   the value to write, usually a map (named values)

### Settings
    structs   true: write a map whose names are all plain words as a struct .{ .k = v }, the outer one without braces, as config files look (default false: maps are dictionaries)

A dksh enum value is written as .name. Functions and objects are an error. Text bytes that are not UTF-8 are written as \xNN.

### Returns
    a string: the Ziggy text, with no newline at the end

### Example
```dksh
print("${ziggy.stringify({a: 1, b: [1, 2]})}\n")
```
```output
{
  "a": 1,
  "b": [1, 2],
}
```

### Example: written the way config files look
```dksh
print("${ziggy.stringify({name: "dksh", ports: [80, 443]}, {structs: true})}\n")
```
```output
.name = "dksh",
.ports = [80, 443],
```

## ziggy.load
- kind: function
- usage: ziggy.load(path)
- summary: Read a Ziggy file.

Reads a Ziggy file. It is ziggy.parse for a file.

### Arguments
    path   the file to read

A missing file, or one that is not valid Ziggy, is an error you can catch. See help ziggy.parse for how Ziggy turns into values.

### Returns
    the value the file holds, usually a map, made as by ziggy.parse

### Example
```dksh
file.write("app.ziggy", ".port = 80,\n")
print("${ziggy.load("app.ziggy").port}\n")
```
```output
80
```

## ziggy.save
- kind: function
- usage: ziggy.save(path, v, {structs: false})
- summary: Replace a file with Ziggy.

Writes a value to a file as Ziggy.

### Arguments
    path   the file, as text in quotes
    v      the value, usually a map (named values)

### Settings
    structs   true: write a map whose names are all plain words as a struct .{ .k = v }, the outer one without braces, as config files look (default false: maps are dictionaries)

The whole file is replaced, and comments in the old file are not kept. Only dksh enum values are written as enums, and unions are never written, so do not use this to rewrite a file whose enum or union names another program checks.

### Returns
    null (nothing): it is run to write the file

### Example
```dksh
ziggy.save("app.ziggy", {port: 80}, {structs: true})
print(file.read("app.ziggy"))
```
```output
.port = 80,
```

### Example: without the option, a dictionary
```dksh
ziggy.save("app.ziggy", {port: 80})
print(file.read("app.ziggy"))
```
```output
{
  "port": 80,
}
```

## xml.parse
- kind: function
- usage: xml.parse(text)
- summary: Read XML as {tag, attrs, content}.

Read XML text (tags such as <a x="1">hi</a>). Use xml.load for a file.

### Arguments
    text   the XML, as a string

Comments, the DOCTYPE line and white space between tags are dropped. External entities (references to other files or web pages) are never read. Badly formed XML is an error saying where.

More, with the size limits: man dksh-language.

Prefixes are kept as written (the tag is "ns:a"); namespaces are not resolved. CDATA is read as ordinary text.

### Returns
    the outer tag as a map (named values) with three entries:
    tag       the tag's name, a string
    attrs     a map of the name="value" settings in the tag, every value a string; {} when there are none
    content   a list of what is inside: strings for text, and maps of this same shape for tags; [] when empty

### Example
```dksh
var d = xml.parse("<a x='1'><b>hi</b></a>")
print("${d.tag} ${d.attrs.x} ${d.content[0].content[0]}\n")
```
```output
a 1 hi
```

## xml.stringify
- kind: function
- usage: xml.stringify(element, indent = 0)
- summary: Write {tag, attrs, content} as XML.

Turns a tag, written as a map, into XML text.

### Arguments
    element   a map with tag (the name), and optionally attrs (a map of settings) and content (a list of text and more tags of the same shape)
    indent    optional: spaces for each level, 0 to 16; the default 0 puts everything on one line

Characters that mean something in XML, such as < and &, are written safely for you (as &lt; and &amp;). A name other than tag, attrs and content in the map is an error.

A tag or attribute name must be a valid XML name (no spaces). A number in content or an attribute is written as text; null is an error. An element that holds text next to other tags is written on one line, whatever the indent.

### Returns
    a string: the XML text, with no newline at the end and no <?xml ...?> line

### Example
```dksh
print("${xml.stringify({tag: "a", attrs: {x: 1}, content: ["<hi>"]})}\n")
```
```output
<a x="1">&lt;hi&gt;</a>
```

### Example: indented
```dksh
var pets = {tag: "pets", content: [{tag: "pet", content: ["Rex"]}]}
print("${xml.stringify(pets, 2)}\n")
```
```output
<pets>
  <pet>Rex</pet>
</pets>
```

## xml.load
- kind: function
- usage: xml.load(path)
- summary: Read an XML file.

Reads an XML file. It is xml.parse for a file.

### Arguments
    path   the file to read

A missing or badly formed file is an error you can catch. See help xml.parse.

### Returns
    the outer tag as a map (named values) with three entries:
    tag       the tag's name, a string
    attrs     a map of the settings in the tag, every value a string; {} when there are none
    content   a list of text strings and maps of this same shape; [] when empty

### Example
```dksh
file.write("host.xml", "<host name='alpha'/>")
var h = xml.load("host.xml")
print("${h.tag} ${h.attrs.name}\n")
```
```output
host alpha
```

## xml.save
- kind: function
- usage: xml.save(path, element, indent = 2)
- summary: Replace a file with XML.

Writes a tag, given as a map, to a file as XML.

### Arguments
    path      the file, as text in quotes
    element   a map with tag, attrs and content, as for xml.stringify
    indent    optional: spaces for each level, 0 to 16 (default 2)

The whole file is replaced. Comments and a DOCTYPE line in the old file are not kept.

### Returns
    null (nothing): it is run to write the file

### Example
```dksh
xml.save("host.xml", {tag: "host", attrs: {name: "alpha"}})
print(file.read("host.xml"))
```
```output
<?xml version="1.0" encoding="UTF-8"?>
<host name="alpha"/>
```

### Example: change a value and save
```dksh
file.write("app.xml", "<app port='80'/>")
var app = xml.load("app.xml")
app.attrs.port = "8080"
xml.save("app.xml", app)
print(file.read("app.xml"))
```
```output
<?xml version="1.0" encoding="UTF-8"?>
<app port="8080"/>
```

## plist.parse
- kind: function
- usage: plist.parse(text)
- summary: Read a property list, XML or binary.

Reads a property list, the settings format of macOS (used by launchd, preferences and SystemVersion.plist), from text you already have. Use plist.load for a file.

### Arguments
    text   the property list, XML or binary, as a string

It can only read; there is no way to write a property list. Text that is not a property list is an error.

### Returns
    the value the property list holds, usually a map (named values):
    a dict becomes a map, an array a list, a string a string, integer an int, real a float, true/false a boolean
    <data> becomes a string of the bytes; <date> a datetime, in UTC (the universal time zone) when written with Z, as property lists are
    the binary form can also hold null, and a UID, which becomes the map {uid: number}

### Example
```dksh
var x = "<plist><dict><key>Label</key><string>demo</string>"
x += "<key>RunAtLoad</key><true/><key>Args</key><array><integer>1</integer>"
x += "<real>2.5</real></array></dict></plist>"
var p = plist.parse(x)
print("${p.Label} ${p.RunAtLoad} ${p.Args[0]} ${p.Args[1]}\n")
```
```output
demo true 1 2.5
```

## plist.load
- kind: function
- usage: plist.load(path)
- summary: Read a property list file, XML or binary.

Reads a macOS property list file, XML or binary. It is plist.parse for a file.

### Arguments
    path   the file to read

A missing file, or one that is not a property list, is an error you can catch. See help plist.parse.

### Returns
    the value the file holds, usually a map (named values), made as by plist.parse

### Example
```dksh
file.write("c.plist", "<plist><dict><key>Label</key><string>demo</string></dict></plist>")
print("${plist.load("c.plist").Label}\n")
```
```output
demo
```

## toml
- kind: group
- usage: toml.NAME(...)
- summary: Read and write TOML.

TOML is a text format for settings files, with "name = value" lines under [section] headings. The toml group reads it into values and writes values back.

    toml.parse      text you already have, to a map (named values)
    toml.stringify  a map to text
    toml.load       read a file
    toml.save       change a file, keeping its comments

Type help toml.load and so on for details.

### Example
```dksh
var c = toml.parse("""
[server]
port = 80
""")
print("${c.server.port}\n")
```
```output
80
```

## envfile
- kind: group
- usage: envfile.NAME(...)
- summary: Read and write KEY=value files.

Many system files are lines of the form KEY=value: /etc/os-release, the files in /etc/default, /etc/environment and .env files. The envfile group reads them into a map (named values) and writes such files.

    envfile.parse      text you already have
    envfile.stringify  a map to text
    envfile.load       read a file
    envfile.save       write a file

Every value is text. Type help envfile.parse for the exact rules.

### Example
```dksh
var c = envfile.parse("NAME=web\nPORT=80\n")
print("${c.NAME} ${c.PORT}\n")
```
```output
web 80
```

## ini
- kind: group
- usage: ini.NAME(...)
- summary: Read and write INI files.

INI files have "name = value" lines under [section] headings. systemd unit files, .gitconfig and .desktop files are of this kind. The ini group reads them into a map (named values), with a map inside for each section, and writes them back.

    ini.parse      text you already have
    ini.stringify  a map to text
    ini.load       read a file
    ini.save       write a file

Every value is text. Type help ini.parse for the exact rules.

### Example
```dksh
var c = ini.parse("[user]\nname = Ann\n")
print("${c.user.name}\n")
```
```output
Ann
```

## table
- kind: group
- usage: table.NAME(...)
- summary: Read the columns of programs such as ps, df and ss.

Programs such as ps (running programs), df (disk space) and ss (network connections) print tables in columns. The table group turns that text into records you can use in a script, so you do not have to cut lines apart yourself. It has one function, table.parse; type help table.parse for the details.

It only reads; no program wants a table written back.

(The pipeline stage written table, as in rows |> table, is something else: it draws records as a table. In that drawing a missing or null field shows as -, and a list or a record inside shows as JSON. See help table.)

### Example
```dksh
var rows = table.parse("NAME  SIZE\na     10\n")
print("${rows[0].NAME} ${rows[0].SIZE}\n")
```
```output
a 10
```

## json.parse
- kind: function
- usage: json.parse(text)
- summary: JSON text to values.

Turn JSON text you already have into values. To read a file use json.load.

### Arguments
    text   the JSON, as a string

In a script, put the text in single quotes so its double quotes need no escaping.

Badly written JSON is an error with line and column. Names need double quotes. A whole number too big for 64 bits is an error.

A name written twice keeps its last value. A number too big for a float, such as 1e400, becomes inf, which json.stringify cannot write.

### Returns
    the value the text holds: an object becomes a map (read as m.name), an array a list, text a string
    true and false are booleans, null is null (no value); a number with a . or an e is a float, any other an int
    {} gives an empty map and [] an empty list

### Example
```dksh
var data = json.parse('{"a": [1, 2]}')
print("${data.a[1]}\n")
```
```output
2
```

## json.stringify
- kind: function
- usage: json.stringify(v, indent = 0)
- summary: Values to JSON text.

Turns a value from your script into JSON text.

### Arguments
    v        the value: a map (named values), list, text, number, true/false or null
    indent   optional: 0 to 16 spaces per level, to spread it over lines for people to read; the default 0 makes one compact line

Functions, objects and the numbers "not a number" and infinity cannot be written and are an error. Dates and times are written as text. Bytes that are not valid text (UTF-8) become a replacement mark.

### Returns
    a string: the JSON text, with no newline at the end

### Example
```dksh
print("${json.stringify({name: "Rex", age: 3})}\n")
```
```output
{"name":"Rex","age":3}
```

### Example: spread over lines for reading
```dksh
print("${json.stringify({tags: ["a", "b"]}, 2)}\n")
```
```output
{
  "tags": [
    "a",
    "b"
  ]
}
```

## json.load
- kind: function
- usage: json.load(path)
- summary: Read a JSON file.

Reads a JSON file. It is json.parse for a file.

### Arguments
    path   the file to read

A missing file or bad JSON is an error you can catch with try and catch. See help json.parse for how JSON turns into values.

### Returns
    the value the file holds, usually a map or a list, made as by json.parse

### Example
```dksh
file.write("pet.json", '{"name": "Rex"}')
var pet = json.load("pet.json")
print("${pet.name}\n")
```
```output
Rex
```

### Example: use a default when the file is missing
```dksh
var settings = {port: 80}
if (exists("settings.json")) {
    settings = json.load("settings.json")
}
print("${settings.port}\n")
```
```output
80
```

## json.save
- kind: function
- usage: json.save(path, v, indent = 2)
- summary: Write a value to a JSON file; a failed write keeps the old one.

Writes a value to a file as JSON.

### Arguments
    path     the file, as text in quotes; its folder must exist
    v        the value, usually a map (named values) or a list
    indent   optional: 0 to 16 spaces per level (default 2); 0 writes one compact line

The whole file is replaced. The new file is written beside the old one and then swapped in, so a failed write leaves the old file whole. The file's permissions are kept, and a symbolic link (a shortcut to another file) stays a link.

### Returns
    null (nothing): it is run to write the file

### Example
```dksh
json.save("pet.json", {name: "Rex", age: 3})
print(file.read("pet.json"))
```
```output
{
  "name": "Rex",
  "age": 3
}
```

### Example: one compact line
```dksh
json.save("pet.json", {name: "Rex"}, 0)
print(file.read("pet.json"))
```
```output
{"name":"Rex"}
```

## toml.parse
- kind: function
- usage: toml.parse(text)
- summary: TOML text to a map.

Turns TOML text (name = value lines under [section] headings) that you already have into values. Use toml.load for a file.

### Arguments
    text   the TOML, as a string

Each [section] becomes a map inside the result, so port under [server] is read as c.server.port. Bad TOML, such as a name set twice, is an error that says the line and column.

### Returns
    a map (named values) with one entry per name; each [section] is a map inside it
    values are strings, ints, floats, booleans, datetimes (for dates and times), lists and maps
    {} (an empty map) for empty text

### Example
```dksh
var c = toml.parse("port = 80")
print("${c.port}\n")
```
```output
80
```

### Example: sections
```dksh
var c = toml.parse("""
[server]
name = "web"
ports = [80, 443]
""")
print("${c.server.name} ${c.server.ports[1]}\n")
```
```output
web 443
```

## toml.stringify
- kind: function
- usage: toml.stringify(map)
- summary: A map as a TOML document.

Turns a map (named values) into a TOML document. Maps inside it become [section] headings.

### Arguments
    map   the map to write

The top level must be a map; anything else is an error.

A name whose value is null (no value) is left out; a null inside a list is an error, since TOML cannot hold it.

Values that are not maps are written first, then each map as a [section], so the order of keys may change.

### Returns
    a string: the TOML document, ending with a newline
    "" for an empty map

### Example
```dksh
print(toml.stringify({port: 80}))
```
```output
port = 80
```

### Example: a section, and a null that is left out
```dksh
print(toml.stringify({title: "demo", gone: null, server: {port: 80}}))
```
```output
title = "demo"

[server]
port = 80
```

## toml.load
- kind: function
- usage: toml.load(path)
- summary: Read a TOML file.

Reads a TOML file. It is toml.parse for a file.

### Arguments
    path   the file to read

A missing file or bad TOML is an error you can catch with try and catch. See help toml.parse.

### Returns
    a map (named values), each [section] a map inside it, made as by toml.parse; {} for an empty file

### Example
```dksh
file.write("app.toml", "[server]\nport = 80\n")
var app = toml.load("app.toml")
print("${app.server.port}\n")
```
```output
80
```

## toml.save
- kind: function
- usage: toml.save(path, map)
- summary: Write a TOML file, keeping its comments.

Writes a map to a TOML file, keeping comments (starting with #) already there.

### Arguments
    path   the file to write
    map    the whole new contents

Only differences are changed, and comments at the top of the file, set
off by a blank line, stay even if the first name goes. Comments inside lists and inline tables are LOST, and layout is tidied. A file that is not valid TOML is not overwritten, and a failed write keeps the old one.
More: man dksh-language.

### Returns
    null (nothing): it is run to change the file; if nothing differs, the file is not touched

### Example
```dksh
file.write("a.toml", "# keep\nn = 1\n")
var c = toml.load("a.toml")
c.n = 2
toml.save("a.toml", c)
print(file.read("a.toml"))
```
```output
# keep
n = 2
```

### Example: make a new file
```dksh
toml.save("new.toml", {server: {port: 80}})
print(file.read("new.toml"))
```
```output
[server]
port = 80
```

## envfile.parse
- kind: function
- usage: envfile.parse(text)
- summary: KEY=value text to a map of strings.

For KEY=value files such as /etc/os-release or .env. Use envfile.load for a file.

### Arguments
    text   the KEY=value lines, as a string

  - "export " before a name is allowed; blank and # lines are skipped.
  - 'single quotes' keep a value as written; "double quotes" read \n and \".
  - Unquoted, a # after a space starts a comment. $HOME is not replaced.

A repeated name keeps the last value; a line that is not an assignment is an error.

More: man dksh-language.

A quoted value must fit on one line: write \n for a line break.

Spaces around = are allowed. A name must start with a letter or _.

### Returns
    a map with one entry for each name; every value is a string (KEY= gives "")
    {} (an empty map) when there are no assignments

### Example
```dksh
var c = envfile.parse("NAME=web\nPORT=80\n")
print("${c.NAME} ${int(c.PORT) + 1}\n")
```
```output
web 81
```

### Example: quotes and comments
```dksh
var c = envfile.parse("""
export A=1
B="x y" # a note
""")
print("${c.A}|${c.B}\n")
```
```output
1|x y
```

## envfile.stringify
- kind: function
- usage: envfile.stringify(map)
- summary: A map of strings as KEY=value lines.

Turns a map (named values) into KEY=value lines, one per name.

### Arguments
    map   the map to write; every value a string

Every value must be a string; turn a number into text with str() first, or you get an error.

A value is put in quotes only when it needs to be.

### Returns
    a string: one KEY=value line per name, ending with a newline
    "" for an empty map

### Example
```dksh
print(envfile.stringify({NAME: "web", GREETING: "hello there"}))
```
```output
NAME=web
GREETING="hello there"
```

### Example: numbers have to be turned into text
```dksh
var port = 80
print(envfile.stringify({PORT: str(port)}))
```
```output
PORT=80
```

## envfile.load
- kind: function
- usage: envfile.load(path)
- summary: Read a KEY=value file.

Reads a KEY=value file, such as /etc/os-release or a .env file, with the same rules as envfile.parse.

### Arguments
    path   the file to read

A missing file or a bad line is an error you can catch. See help envfile.parse for the rules.

### Returns
    a map with one entry for each name; every value is a string
    {} (an empty map) for a file with no assignments

### Example
```dksh
file.write("a.env", "PORT=80\n")
print("${envfile.load("a.env").PORT}\n")
```
```output
80
```

### Example: use a default when a file is missing
```dksh
file.write("a.env", "NAME=web\n")
var c = envfile.load("a.env")
var port = "8080"
if (exists("port.env")) {
    port = envfile.load("port.env").PORT
}
print("${c.NAME} ${port}\n")
```
```output
web 8080
```

## envfile.save
- kind: function
- usage: envfile.save(path, map)
- summary: Write a KEY=value file.

Writes a map (named values) to a file as KEY=value lines.

### Arguments
    path   the file, as text in quotes
    map    the whole new contents; every value must be a string

In an existing file only what differs changes: comment lines, blank lines,
the order, "export" and comments after a value stay. New names go at the
end; names that are not in the map are removed. A name written twice stays
so while its value is the same, and is otherwise written once.

A file that is not a KEY=value file is not overwritten (an error you can
catch), and a failed write keeps the old file.

### Returns
    null (nothing): it is run to change the file; if nothing differs, the file is not touched

### Example
```dksh
envfile.save("a.env", {PORT: "80"})
print(file.read("a.env"))
```
```output
PORT=80
```

### Example: change one value
```dksh
file.write("a.env", "NAME=web\nPORT=80\n")
var c = envfile.load("a.env")
c.PORT = "8080"
envfile.save("a.env", c)
print(file.read("a.env"))
```
```output
NAME=web
PORT=8080
```

## ini.parse
- kind: function
- usage: ini.parse(text, {duplicates: "last"})
- summary: INI text to a map; each [section] is a map inside it.

Read INI text (name = value lines under [section] headings, as in .gitconfig or systemd units) into values. Use ini.load for a file.

### Arguments
    text   the INI text, as a string

### Settings
    duplicates   "last" keeps the last value of a repeated name (default); "list" makes every value a list of all of them

Lines starting with ; or # are comments. A line that is neither is an error.

More: man dksh-language.

A value in double quotes loses them. A ; or # after a value is part of the value: only a line that starts with ; or # is a comment. A colon works in place of =.

### Returns
    a map (named values): names before any section are entries of it, and each [section] is a map inside it, so name under [user] is c.user.name
    every value is a string; with duplicates: "list" every value is a list of strings, even a name written once
    {} (an empty map) for text with no names or sections

### Example
```dksh
var c = ini.parse("name = x\n[srv]\nport = 80\n")
print("${c.name} ${c.srv.port}\n")
```
```output
x 80
```

### Example: repeated names, as in a systemd unit
```dksh
var unit = ini.parse("[Service]\nExecStart=/bin/a\nExecStart=/bin/b\n", {duplicates: "list"})
print("${unit.Service.ExecStart}\n")
```
```output
["/bin/a", "/bin/b"]
```

## ini.stringify
- kind: function
- usage: ini.stringify(map)
- summary: A map as INI text.

Turns a map (named values) into INI text.

### Arguments
    map   the map to write

A value that is itself a map becomes a [section]; the other names are written first, before any section.

A value must be a string, or an array (a list) of strings, which is written as the same name repeated. Numbers must be turned into text with str() first. A map inside a section is an error, since INI files have nothing deeper.

A value with a line break is an error: an INI file cannot hold one.

### Returns
    a string: the INI text, ending with a newline
    "" for an empty map

### Example
```dksh
print(ini.stringify({name: "x", srv: {port: "80"}}))
```
```output
name = x

[srv]
port = 80
```

### Example: a repeated name
```dksh
print(ini.stringify({Service: {ExecStart: ["/bin/a", "/bin/b"]}}))
```
```output
[Service]
ExecStart = /bin/a
ExecStart = /bin/b
```

## ini.load
- kind: function
- usage: ini.load(path, {duplicates: "last"})
- summary: Read an INI file.

Reads an INI file (name = value lines under [section] headings). It is ini.parse for a file.

### Arguments
    path   the file's name, as text in quotes

### Settings
    duplicates   "last" keeps the last value of a repeated name (default); "list" makes every value a list of all of them

A missing file or a bad line is an error you can catch.

### Returns
    a map (named values) with a map inside for each [section], as ini.parse gives
    every value is a string, or with duplicates: "list" a list of strings; {} for a file with no names or sections

### Example
```dksh
file.write("a.ini", "[user]\nname = Ann\n")
print("${ini.load("a.ini").user.name}\n")
```
```output
Ann
```

## ini.save
- kind: function
- usage: ini.save(path, map)
- summary: Write an INI file.

Writes a map (named values) to a file in INI form.

### Arguments
    path   the file, as text in quotes
    map    the whole new contents; see help ini.stringify

In an existing file only what differs changes: comment lines, blank lines
and the order stay. New names go after the others of their section, new
sections at the end; what is not in the map is removed. A name written
several times stays so while its last value (or its list) is the same.

A file that is not an INI file is not overwritten (an error you can catch),
and a failed write keeps the old file.

### Returns
    null (nothing): it is run to change the file; if nothing differs, the file is not touched

### Example
```dksh
ini.save("a.ini", {user: {name: "Ann"}})
print(file.read("a.ini"))
```
```output
[user]
name = Ann
```

### Example: change one setting
```dksh
file.write("a.ini", "[user]\nname = Ann\n")
var c = ini.load("a.ini")
c.user.name = "Bo"
ini.save("a.ini", c)
print(file.read("a.ini"))
```
```output
[user]
name = Bo
```

## table.parse
- kind: function
- usage: table.parse(text, options)
- summary: Columns of text, as in ps, df and ss, to an array of maps.

Turns a table of text in columns, as printed by ps, df or free, into records you can use, so you can write row.PID.

### Arguments
    text      the table, as a string
    options   optional map of settings, see below

The first line names the columns, spaces and tabs separate them, and the last column takes the rest of the line. Blank lines are skipped. text is often capture(ps).out.

### Settings
    columns     a list of names for the columns; the first line is then data, unless header is true (default: none)
    header      whether the first line names the columns (default true, but false when columns or separator is given)
    skip        drop this many lines from the start (default 0)
    types       true: turn numbers into int or float; "007" and "49%" stay strings (default false)
    separator   one character between columns, such as ":" (default: any run of spaces and tabs)
    fixed       true: cut each line where the header words start; needs a header (default false)
    comment     text that starts a comment, such as "#", at the start of a line or after a blank (default: none)
    quotes      true: "quoted words" are one column (default false)

More: man dksh-language.

Two columns with the same name overwrite each other: the last wins. A header with a space in it, such as "Mounted on", becomes two columns: name them yourself with {columns: [...], skip: 1}.

When there is no header and no columns, the columns are named column1, column2, and so on.

### Returns
    a list with one map per row, with one entry for each column name
    every value is a string, or an int or float when types is true and it is a number; a missing cell is ""
    [] for empty text, or a header with no rows

### Example
```dksh
var rows = table.parse("NAME  SIZE\na     10\nb     20\n")
print("${rows[1].NAME} ${rows[1].SIZE}\n")
```
```output
b 20
```

## hash
- kind: group
- usage: hash.NAME(...)
- summary: Checksums (fingerprints) of text or of a file.

A checksum, or hash, is a short string worked out from text or a file. The same data gives the same checksum; changed data changes it. It checks that a download arrived whole, or whether two files are the same.

There is sha256, sha1, sha512, md5 and crc32, each for text (hash.sha256) and a file (hash.sha256File), and hash.hmac to sign messages with a secret key. Use sha256 unless someone publishes another kind. md5, sha1 and crc32 are not for security, and none are for storing passwords.

(The command hash, without a dot, is different: see help hash.)

### Example
```dksh
print("${hash.sha256("abc")}\n")
```
```output
ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad
```

### Example: see whether two files are the same
```dksh
file.write("a.txt", "same\n")
file.write("b.txt", "same\n")
if (hash.sha256File("a.txt") == hash.sha256File("b.txt")) {
    print("identical\n")
}
```
```output
identical
```

## base64
- kind: group
- usage: base64.NAME(...)
- summary: Turn bytes into plain letters and back (base64).

Base64 writes any bytes using only letters, digits and a few signs, so that they can travel through places that accept only plain text, such as emails, web requests or settings files. It is not encryption: anyone can turn it back.

    base64.encode(s)      bytes to base64 text
    base64.decode(text)   base64 text back to bytes

### Example
```dksh
var packed = base64.encode("hello")
print("${packed} ${base64.decode(packed)}\n")
```
```output
aGVsbG8= hello
```

## url
- kind: group
- usage: url.NAME(...)
- summary: Make text safe to put in a web address, and undo it.

A web address (URL) cannot hold spaces and some other characters. Percent-encoding writes each such byte as % and two hexadecimal digits, for example a space as %20.

    url.encode(s)   text to the encoded form
    url.decode(s)   back again

### Example
```dksh
var q = url.encode("cats & dogs")
print("https://example.com/search?q=${q}\n")
```
```output
https://example.com/search?q=cats%20%26%20dogs
```

## base64.encode
- kind: function
- usage: base64.encode(s, {url: false, pad: true})
- summary: The bytes of s as base64 text.

Writes bytes as base64 text, made of letters, digits, + and /, often ending in =. Use it where only plain text is allowed. It does not hide anything.

### Arguments
    s   the text or bytes to encode (a string)

### Settings
    url   true: use - and _ instead of + and /, safe in web addresses and file names (default false)
    pad   false: leave off the = at the end (default true)

### Returns
    a string: the base64 text; "" for empty input

### Example
```dksh
print("${base64.encode("hello, world")}\n")
```
```output
aGVsbG8sIHdvcmxk
```

### Example: the form used in web addresses
```dksh
print("${base64.encode("hi?>")}\n")
print("${base64.encode("hi?>", {url: true, pad: false})}\n")
```
```output
aGk/Pg==
aGk_Pg
```

## base64.decode
- kind: function
- usage: base64.decode(text)
- summary: The bytes a base64 text stands for.

Turns base64 text back into the bytes it stands for.

### Arguments
    text   the base64 text

Both alphabets (with + / or - _) are read, with or without the = at the end, and blanks are ignored.

Text that is not base64 is an error.

Bytes that are not valid text show as a replacement mark but are kept: encoding the result again gives the same base64.

### Returns
    a string holding the decoded bytes, which need not be readable text; "" for empty input

### Example
```dksh
print("${base64.decode("aGVsbG8=")}\n")
```
```output
hello
```

### Example: the web form, and bad text
```dksh
print("${base64.decode("aGk_Pg")}\n")
try {
    base64.decode("!!")
} catch (e) {
    print("${e.message}\n")
}
```
```output
hi?>
base64.decode: not valid base64
```

## url.encode
- kind: function
- usage: url.encode(s)
- summary: Everything but letters, digits and -_.~ as %XX.

Makes text safe to put into a web address. Every byte other than letters, digits and - _ . ~ is written as % followed by two hexadecimal digits (a space is %20).

### Arguments
    s   the text to encode

Encode each value on its own, not a whole address, or the : and / would be encoded too.

### Returns
    a string: the encoded text; "" for empty input

### Example
```dksh
print("${url.encode("a b&c")}\n")
```
```output
a%20b%26c
```

### Example: build an address
```dksh
var word = "green tea"
print("https://example.com/find?q=${url.encode(word)}\n")
```
```output
https://example.com/find?q=green%20tea
```

## url.decode
- kind: function
- usage: url.decode(s)
- summary: %XX back to bytes.

Undoes percent-encoding: each % followed by two hexadecimal digits becomes the byte it stands for.

### Arguments
    s   the encoded text

A + stays a plus (some web forms use + for a space; change it yourself if you need to). A % that is not followed by two digits is an error.

Bytes that are not valid text show as a replacement mark.

### Returns
    a string: the decoded text; "" for empty input

### Example
```dksh
print("${url.decode("a%20b%26c")}\n")
```
```output
a b&c
```

### Example: a plus stays a plus
```dksh
print("${url.decode("1+1%3D2")}\n")
```
```output
1+1=2
```

## hash.sha256
- kind: function
- usage: hash.sha256(text)
- summary: The SHA-256 of a string, as 64 lowercase hex digits.

Works out the SHA-256 checksum of a piece of text: a fingerprint of 64 characters (digits 0-9 and letters a-f).

### Arguments
    text   the string to fingerprint

The same text always gives the same result. A number must be turned into text first with str().

For a file use hash.sha256File; for a longer fingerprint hash.sha512. Do not use this to store passwords; use a program made for that.

### Returns
    a string of 64 characters (0-9 and a-f), whatever the length of the text, even for ""

### Example
```dksh
print("${hash.sha256("abc")}\n")
```
```output
ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad
```

### Example: a small change makes a different result
```dksh
var a = hash.sha256("hello")
var b = hash.sha256("Hello")
print("${a == b} ${len(a)}\n")
```
```output
false 64
```

## hash.sha256File
- kind: function
- usage: hash.sha256File(path)
- summary: The SHA-256 of a file's contents, as 64 lowercase hex digits.

Works out the SHA-256 checksum of a file: 64 characters (0-9, a-f). Use it to check a download against the publisher's checksum, or to tell whether two files are the same.

### Arguments
    path   the file to fingerprint

Large files are fine. A missing file is an error.

A folder is an error, as a missing file is.

### Returns
    a string of 64 characters (0-9 and a-f): the checksum of the bytes in the file

### Example
```dksh
file.write("data.txt", "abc")
print("${hash.sha256File("data.txt")}\n")
```
```output
ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad
```

### Example: check a file against a published checksum
```dksh
file.write("data.txt", "abc")
var published = "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad"
if (hash.sha256File("data.txt") == published) {
    print("ok\n")
} else {
    print("damaged or changed\n")
}
```
```output
ok
```

## hash.hmac
- kind: function
- usage: hash.hmac(algorithm, key, message)
- summary: The HMAC of message under key, as lowercase hex.

Signs a message with a secret key (HMAC), showing who sent it and that it was not changed.

### Arguments
    algorithm   "sha256" or "sha512", in lower case
    key         the secret key
    message     the text to sign

When checking a signature, compare the whole value.
More: man dksh-language.

### Returns
    a string of lowercase hex digits (0-9 and a-f): 64 for "sha256", 128 for "sha512"

### Example
```dksh
print("${hash.hmac("sha256", "key", "The quick brown fox jumps over the lazy dog")}\n")
```
```output
f7bc83f430538424b13298e6aa6fb143ef4d59a14946175997479dbc2d1a3cd8
```

## hash.sha1
- kind: function
- usage: hash.sha1(text)
- summary: The SHA1 of a string, as lowercase hex digits.

Works out the SHA-1 checksum (a fingerprint of 40 characters, 0-9 and a-f) of a piece of text.

### Arguments
    text   the string to fingerprint

Use it to compare with a number someone has published. It is not safe for security; use hash.sha256 when you have the choice.

### Returns
    a string of 40 characters (0-9 and a-f)

### Example
```dksh
print("${hash.sha1("abc")}\n")
```
```output
a9993e364706816aba3e25717850c26c9cd0d89d
```

## hash.sha1File
- kind: function
- usage: hash.sha1File(path)
- summary: The SHA1 of a file's contents.

Works out the SHA-1 checksum (40 characters) of a file's contents, to compare with a published number. It is not safe for security.

### Arguments
    path   the file to fingerprint

The file is read in pieces, so it can be large. A missing file is an error.

### Returns
    a string of 40 characters (0-9 and a-f): the checksum of the bytes in the file

### Example
```dksh
file.write("data.txt", "abc")
print("${hash.sha1File("data.txt")}\n")
```
```output
a9993e364706816aba3e25717850c26c9cd0d89d
```

## hash.sha512
- kind: function
- usage: hash.sha512(text)
- summary: The SHA512 of a string, as lowercase hex digits.

Works out the SHA-512 checksum of a piece of text: a fingerprint of 128 characters (0-9, a-f), longer than SHA-256.

### Arguments
    text   the string to fingerprint

The same text always gives the same result.

Not for storing passwords.

### Returns
    a string of 128 characters (0-9 and a-f)

### Example
```dksh
print("${hash.sha512("abc")}\n")
```
```output
ddaf35a193617abacc417349ae20413112e6fa4e89a97ea20a9eeee64b55d39a2192992a274fc1a836ba3c23a3feebbd454d4423643ce80e2a9ac94fa54ca49f
```

## hash.sha512File
- kind: function
- usage: hash.sha512File(path)
- summary: The SHA512 of a file's contents.

Works out the SHA-512 checksum (128 characters) of a file's contents. Use it when a publisher gives a SHA-512 for a download.

### Arguments
    path   the file to fingerprint

The file is read in pieces, so it can be large. A missing file is an error.

### Returns
    a string of 128 characters (0-9 and a-f): the checksum of the bytes in the file

### Example
```dksh
file.write("data.txt", "abc")
print("${hash.sha512File("data.txt")}\n")
```
```output
ddaf35a193617abacc417349ae20413112e6fa4e89a97ea20a9eeee64b55d39a2192992a274fc1a836ba3c23a3feebbd454d4423643ce80e2a9ac94fa54ca49f
```

## hash.md5
- kind: function
- usage: hash.md5(text)
- summary: The MD5 of a string, as lowercase hex digits.

Works out the MD5 checksum (32 characters, 0-9 and a-f) of a piece of text.

### Arguments
    text   the string to fingerprint

Use it only to compare with a number someone has published. It is not safe for security, because it can be forged.

### Returns
    a string of 32 characters (0-9 and a-f)

### Example
```dksh
print("${hash.md5("abc")}\n")
```
```output
900150983cd24fb0d6963f7d28e17f72
```

## hash.md5File
- kind: function
- usage: hash.md5File(path)
- summary: The MD5 of a file's contents.

Works out the MD5 checksum (32 characters) of a file's contents, to compare with a published number. It is not safe for security.

### Arguments
    path   the file to fingerprint

The file is read in pieces, so it can be large. A missing file is an error.

### Returns
    a string of 32 characters (0-9 and a-f): the checksum of the bytes in the file

### Example
```dksh
file.write("data.txt", "abc")
print("${hash.md5File("data.txt")}\n")
```
```output
900150983cd24fb0d6963f7d28e17f72
```

## hash.crc32
- kind: function
- usage: hash.crc32(text)
- summary: The CRC32 of a string, as lowercase hex digits.

Works out the CRC32 checksum (8 characters, 0-9 and a-f) of a piece of text. It is quick and finds accidental damage, such as in a transfer, but anyone can fake it; it is not for security.

### Arguments
    text   the string to check

### Returns
    a string of 8 characters (0-9 and a-f), not a number

### Example
```dksh
print("${hash.crc32("abc")}\n")
```
```output
352441c2
```

## hash.crc32File
- kind: function
- usage: hash.crc32File(path)
- summary: The CRC32 of a file's contents.

Works out the CRC32 checksum (8 characters) of a file's contents, to spot accidental damage. It is not for security.

### Arguments
    path   the file to check

The file is read in pieces, so it can be large. A missing file is an error.

### Returns
    a string of 8 characters (0-9 and a-f), not a number: the checksum of the bytes in the file

### Example
```dksh
file.write("data.txt", "abc")
print("${hash.crc32File("data.txt")}\n")
```
```output
352441c2
```
