# NAME

dksh-modules - the shipped modules: the systemd journal, disk layout, Windows
registry hives, event logs and plain files, and the bash/zsh migration aid

# SYNOPSIS

    import "journal" as journal
    journal.read({n, unit, priority, match, boot, since, until, grep})
    journal.follow({n, unit, priority, match, boot, grep, timeout}, each)
    journal.send(message, {priority, fields})

    import "disk" as disk
    disk.partitions(device)
    disk.filesystem(device, offset = 0)
    disk.check(device)

    import "registry" as registry
    registry.open(path, {logs, write})
    registry.machine(hive)    registry.services(hive)    registry.autoruns(hive)
    registry.accounts(hive)   registry.windows(hive)     registry.installed(hive)
    registry.key(hive, path)  registry.get(hive, path, name)  registry.walk(hive)

    import "evtx" as evtx
    evtx.open(path)
    evtx.read(events, {n, id, level, provider, since, until})

    import "winfiles" as winfiles
    winfiles.hosts(path)   winfiles.services(path)   winfiles.task(path)
    winfiles.unattend(path, {secrets})

    import "migrate" as migrate
    migrate.files()   migrate.read(file)   migrate.show(report, {only, skipped})
    migrate.tui(file)

# DESCRIPTION

A **function** is a named action that you call with parentheses, as in
`journal.read(...)`; what you put inside the parentheses are its **arguments**. A
**module** is a script that `import` runs once and that defines functions, which
then appear as a group named after the module (`journal.read`, `disk.check`).
dksh ships six of them (and the `jctl` viewer built on journal) as ordinary `.dksh` files, so that they can be read,
copied and changed like any script of your own. They are not part of the
binary (the `dksh` program file) and are not built-in groups: they are installed
beside it and switched on by a **drop-in** file (a small file put in a folder
whose every file is read).

They answer the questions people ask when a machine will not start or must be
looked at from a rescue disk: what is in the system's journal, how a disk is
partitioned and whether a file system still fits its partition, what a Windows
installation is (name, time zone, services, programs, accounts), what its event
log recorded, and what its plain configuration files say. Every answer is a
list (values in order) or a map (values with names), so it goes into a pipeline (`|> where(...)`, `|> to("json")`)
the way the output of a built-in does.

Except for `registry.setValue` and `registry.save`, which are described under
WRITING A HIVE, the modules only read. They never mount a disk, unlock a
volume, repair a file system or start a program on the disk they read. Mounting
(`mount`, `ntfs-3g`) and repair (`ntfsfix`, `chkdsk` on Windows, `fsck`) are the
system's job; a script of your own can call them.

# A FIRST EXAMPLE

The **journal** is the log that systemd keeps of what the system and its programs
report. After `import "journal" as journal`, `journal.read({...})` gives it to
you as a list of records. This prints the last two errors:

    import "journal" as journal
    for (e in journal.read({n: 2, priority: "err"})) {
        print("${e.identifier}: ${e.message}\n")
    }

`n: 2` asks for two entries and `priority: "err"` for errors and anything more
urgent. Each entry, here called `e`, has the fields `identifier` (which program
spoke) and `message`. The output might be:

    sshd: Server refused the connection
    kernel: I/O error on device sda

The other modules work the same way: import, call a function, get a list or a map, and use it in a pipeline. In an interactive shell the drop-ins have done the `import` for you, so you can type `journal.read(...)` directly. In a script, write the `import` line yourself.

If it does not work:

`error[E0021]: cannot find module "journal"`
: The module files are not where dksh looks. Check that `share/dksh/lib/journal.dksh` exists under a directory of `XDG_DATA_DIRS` (default `/usr/local/share:/usr/share`) or in `~/.local/share/dksh/lib`. For a build in the source tree, set `XDG_DATA_DIRS=$PWD/zig-out/usr/share`.

`journal.read: no option "bogus"; there are n, unit, priority, match, boot, since, until, grep`
: An option name is misspelled. The message lists the names that exist; an unknown option is always an error, never ignored.

`journal.available()` is `false`
: `libsystemd.so.0` or `dksh-ffi` cannot be opened. See THE SYSTEMD JOURNAL below; set `DKSH_FFI` to the helper's path when it is not next to `dksh`.

`disk.partitions: /nonexistent is not there`
: The device or image file path is wrong. Run `ls -l` on it first; reading a device needs permission, usually root.

# HOW A MODULE IS FOUND AND SWITCHED ON

    /usr/share/dksh/lib/            modules (the files)
        journal.dksh  jctl.dksh  disk.dksh  registry.dksh  evtx.dksh  winfiles.dksh
        migrate.dksh
    /etc/dksh/dkshrc.d/             drop-ins, read by the interactive shell
        30-journal.dksh  40-disk.dksh  45-registry.dksh
        50-evtx.dksh     55-winfiles.dksh  60-migrate.dksh
                |
                v   each drop-in is the one line:  import "NAME" as NAME
    every interactive shell has the group NAME

`import "NAME" as NAME` looks for NAME.dksh next to the importing file, then in
`$XDG_DATA_HOME/dksh/lib` (default `~/.local/share/dksh/lib`), then `dksh/lib`
under each directory of `$XDG_DATA_DIRS` (default `/usr/local/share:/usr/share`),
in that order; the first file found wins. A system that installs under another
prefix puts the files under that prefix's `share/dksh/lib` and its
`etc/dksh/dkshrc.d` (see dksh-config(5)), and either adds `PREFIX/share` to
`XDG_DATA_DIRS` or lets dksh be built for it. To try the modules of a source tree
without installing them, run `zig build` and set
`XDG_DATA_DIRS=$PWD/zig-out/usr/share`; an absolute path (`import "/path/to/file"`)
also works. Relative entries in either variable are ignored.

To leave a module out, rename its drop-in to end in `.disabled`
(`45-registry.dksh.disabled`). A script does not need the drop-in: it writes
its own `import "registry" as registry`. Drop-ins are read only by an
interactive shell, so a script that uses a module always imports it.

A module registers its own help with `module.help`. `help journal`,
`help registry.open` and `help search registry` work after the import, and the
topics appear under "Custom builtin" in `help categories`.

Mount points, file names and device names are always arguments. Paths with
spaces or a leading dash need no special treatment, because they are strings,
not words of a command line.

# THE SYSTEMD JOURNAL: journal

Reads and writes the journal through libsystemd. It needs two things that the
shell does not carry: the library `libsystemd.so.0` and the helper program
`dksh-ffi`, which dksh starts to open libraries (see dksh-language(7), group
`ffi`). It is for a running system that uses systemd; a copy of a journal from
another machine is read with `journalctl --directory`, not with this module.

journal.available()
: True when the library and the helper can be opened. Never fails.

journal.read({n, unit, priority, match, boot, since, until, grep})
: The argument is a map of options; every one of them may be left out. Gives a list of records, oldest first: `{time, priority, unit, identifier,
  pid, message, fields}`. `time` is seconds since 1970, `priority` a number
  from 0 (emerg) to 7 (debug), `fields` every field of the entry as a map of
  text. Options: `n` is how many (default 100: the last `n` that match);
  `unit` a unit name; `priority` is a level and anything more urgent, as a name
  (`"emerg"` to `"debug"`) or a number 0 to 7; `match` is `{FIELD: value}` or
  `{FIELD: [value, ...]}` (a list is "any of these"); `boot` is `true` for the
  current boot or a boot id of 32 hex digits; `since` is seconds since 1970
  (the first `n` entries from then on) and `until` seconds since 1970 (nothing
  later; with no `since`, the last `n` up to then); `n: null` gives all of
  them; `grep` is a regex the message must match. An unknown option is an error
  that names it.

journal.follow({n, unit, priority, match, boot, grep, timeout}, each)
: The second argument, `each`, is a function of yours that takes one entry. Calls `each(entry)` for the last `n` entries (default 10, oldest first), then
  for every new one as it arrives. It ends when `each` returns `false`, when
  `timeout` seconds have passed (default: never) or on Ctrl-C. The options are
  those of `journal.read` without `since` and `until`.

journal.send(message, {priority, fields})
: Writes one entry. Field names are capitals, digits and underscores and do
  not start with an underscore. journald stores the entry a moment later, so a
  `journal.read` right after may not see it.

If the library is missing the error says so and names what to install:
`journal: needs the systemd library (libsystemd.so.0) and the dksh-ffi helper,
and cannot get them here (journal.available() says whether they are there)`.
On BSD and macOS there is no journal; the module loads and `available()` is
false.

# DISK LAYOUT: disk

A disk is divided into **partitions**, separate areas listed in a **partition
table** (of the kind called GPT, or the older MBR). Each usually holds a **file
system**, the structure that keeps files. An **image file** is a copy of a disk
kept as one file.

Reads the partition table and the first bytes of each partition of an image
file or a device (`/dev/sda`, `disk.img`). It reads at most a few megabytes and
changes nothing. A device is read as it is: a disk that is being written to
shows its current state.

disk.partitions(device)
: Gives `{scheme, sector, disk_guid, size, gpt, partitions}`. `scheme` is
  `"gpt"`, `"mbr"` or `"none"`; `sector` 512 or 4096; `size` the size in bytes
  (from the file, or from `/sys/class/block` for a device on Linux, else null).
  `gpt` is `{backup_lba, first_usable, last_usable, header_ok, table_ok,
  backup_ok}` for a GPT, null otherwise. A partition is `{index, start, size,
  type, type_name, name, guid, bootable, filesystem, fs_size}`: `start` and
  `size` in bytes, `type` the GUID or the MBR type byte, `filesystem` as under
  `disk.filesystem`, `fs_size` the size the file system says it has (null when
  not known). Logical partitions of an MBR extended partition are followed.

disk.filesystem(device, offset = 0)
: What starts at a byte offset: `"ntfs"`, `"bitlocker"`, `"exfat"`, `"refs"`,
  `"fat12"`, `"fat16"`, `"fat32"`, `"ext2"`, `"ext3"`, `"ext4"`, `"xfs"`,
  `"btrfs"`, `"swap"`, `"luks"`, `"lvm2"`, `"apfs"` or null. BitLocker and LUKS
  are recognised and never unlocked.

disk.check(device)
: Gives a list of `{level, partition, problem, message}`; the list is empty when
  nothing is wrong. `level` is `"error"` (a boot or mount will fail),
  `"warning"` or `"info"`. The problems are:

      filesystem-larger-than-partition   the file system claims more room than
                                         the partition has (what a resize of
                                         the partition alone leaves behind)
      filesystem-smaller-than-partition  free space after the file system, 1 MiB
                                         or more (information only)
      partition-beyond-disk              a partition ends after the disk does
      partition-outside-usable           a GPT partition lies outside the usable
                                         range
      partitions-overlap                 two partitions share sectors
      gpt-header-crc, gpt-table-crc      the GPT is damaged
      gpt-backup-missing                 there is no backup GPT
      gpt-backup-not-at-end              the backup is not at the end of the
                                         disk (the disk was cloned onto a bigger
                                         one)
      no-partition-table                 neither GPT nor MBR

The message of a `filesystem-larger-than-partition` finding names the tool for
the file system (`ntfsresize`, `resize2fs`, `xfs_growfs`, `btrfs filesystem
resize`), and `disk` never runs it. The partition table is not changed either;
that is for `sgdisk`, `sfdisk` or `parted`, and it destroys data when wrong.

    +------+-----------+----------------------+------------------+
    | MBR  | partition | partition 2          | unused           |
    +------+-----------+----------------------+------------------+
                              ^ file system ends here: its own size
                              |<---- partition ends here ------->|
                     the gap is "filesystem-smaller-than-partition";
                     a file system that ends after the partition is
                     "filesystem-larger-than-partition"

Reading a device needs permission. The error is
`disk.partitions: cannot read /dev/sda: Permission denied (reading a device
needs root, or membership of the group that owns it, usually disk)`; a name
that does not exist is `disk.partitions: NAME is not there`. A file system tool
that is not installed does not matter: `disk` reads the structures itself.

# WINDOWS REGISTRY HIVES: registry

The **registry** is where Windows keeps its settings: a tree of **keys** (like
folders), each holding named **values**. It is stored in files called **hives**.

Reads the hive files (`regf`) of a Windows installation: `SYSTEM`, `SOFTWARE`,
`SAM`, `SECURITY`, `DEFAULT`, a user's `NTUSER.DAT` and `BCD`. They are in
`Windows/System32/config` and in each profile. A hive is a file; the module
reads it whole into memory (a `SOFTWARE` hive of 100 MB takes a few seconds).

registry.open(path, {logs, write})
: Gives a handle (a map holding the file), to give to the other functions. A
  hive that Windows did not close cleanly (its two sequence numbers differ: Fast
  Startup, hibernation, a crash, a power cut) is brought up to date from the
  transaction logs next to it, `NAME.LOG1` and `NAME.LOG2`, the way Windows does
  at boot. Each log entry is applied only if its checksum is right. `h.recovery`
  says what was done. `logs: false` reads the hive as it is. `write: true`
  allows `setValue` and `save`.

registry.logs(path)
: Describes the logs without applying them: `{hive: {sequence1, sequence2,
  dirty}, logs: [{file, size, format, entries}], replay}`. `replay` lists the
  entries `open` would apply. Only the current log format (Windows 8.1 and
  later) is read; an older log shows `format: "old"` and is not applied.

registry.key(hive, path), registry.subkeys(hive, path), registry.get(hive, path,
name), registry.walk(hive, path, limit)
: The tree. `path` is key names joined by a backslash
  (`Microsoft\Windows NT\CurrentVersion`); case does not matter; `""` is the
  root. A value is `{name, type, data}`: text for REG_SZ and REG_EXPAND_SZ, a
  list for REG_MULTI_SZ, numbers for REG_DWORD, REG_QWORD, a byte string for the
  rest. The default value has the name `""`. A missing key or value is null.
  `walk` stops after `limit` keys (default 100000).

The questions people ask:

In the table, the word after the call is the hive file to open for it:

    registry.windows(h)    SOFTWARE   product, edition, build, version, install
                                      time, owner, root
    registry.installed(h)  SOFTWARE   [{name, version, publisher, installed, size}]
    registry.machine(h)    SYSTEM     {computer_name, time_zone,
                                      utc_offset_minutes, control_set,
                                      last_shutdown}
    registry.services(h)   SYSTEM     [{name, display, start, type, image,
                                      account}]; start is boot, system,
                                      automatic, manual or disabled
    registry.autoruns(h)   SOFTWARE   [{where, name, command}] from Run,
                           NTUSER.DAT RunOnce and the Winlogon shell
    registry.accounts(h)   SAM        [{name, rid, enabled, has_password,
                                      full_name, last_logon, password_set,
                                      logons}]

`registry.accounts` tells whether an account has a password record. It does not
read, print or decrypt the hashes. An account that has the record may still
have an empty password: Windows cannot say without decrypting. A hive of the
wrong kind gives an empty list (or null for `machine` and `windows`), not an
error.

## Writing a hive

A hive is the database a Windows installation boots from. Changing one is
destructive, and a wrong change can stop the installation from starting. Work
on a copy, close the hive's owner first, and keep the original.

registry.setValue(hive, path, name, value)
: Changes the data of a value that exists, in place. The type stays: text for
  REG_SZ, REG_EXPAND_SZ and REG_LINK, a list of text for REG_MULTI_SZ, numbers
  for REG_DWORD and REG_QWORD, a byte string for anything else. The new data
  must fit the room the old data has. Otherwise it refuses and changes nothing:
  `registry.setValue: KEY\NAME: 12 bytes do not fit the 8 bytes of room it
  has; this module only changes values in place`. It makes no new keys or
  values and does not touch big data (over 16344 bytes). It needs `open` with
  `{write: true}`. Nothing reaches the disk until `save`.

registry.save(hive, to, {inPlace})
: Writes the changed hive, with the logs applied, the next sequence number in
  both places and a correct checksum, so that Windows takes it as cleanly
  closed. By default it writes a new file; saving over the file that was read
  needs `{inPlace: true}` (through a temporary file and a rename). The logs next
  to it are then older than the hive, and the answer's `stale` list names them:
  move them away. Gives `{path, bytes, sequence, stale}`.

Do not edit a disk Windows has hibernated or started with Fast Startup: Windows
will restore its own memory image and the change is lost or conflicts. Turn Fast
Startup off in Windows first, or boot it fully before the edit.

# WINDOWS EVENT LOGS: evtx

Reads `.evtx` files (`Windows/System32/winevt/Logs`: `System.evtx`,
`Application.evtx`, `Security.evtx`, and many more). Only the current format
(Windows Vista and later) is read.

evtx.open(path)
: Opens and indexes a log. Errors: `evtx.open: FILE is not a file`,
  `evtx.open: FILE is not an event log (no ElfFile header)`.

evtx.info(events)
: `{version, chunks, records, first, last, next_record, dirty, full}`; `first`
  and `last` are times (seconds since 1970). `dirty` is true for a log that
  Windows had open when the machine stopped; `full` for one that has wrapped.

evtx.read(events, {n, id, level, provider, since, until})
: The newest `n` events (default 100) that match, oldest first. `id` is an
  event id or a list of them; `level` is that severity or worse: `"critical"`,
  `"error"`, `"warning"`, `"information"`, `"verbose"` or 1 to 5; `provider` is
  a name in any case; `since` and `until` are seconds since 1970. An event is
  `{record, time, id, level, level_name, provider, provider_guid, channel,
  computer, task, opcode, keywords, process, thread, user, data, values}`.
  `data` holds the named fields as a map (numbers, hex values as text, times,
  binary as hex, lists of text); `values` the fields without a name.

The text of an event's message is in the provider's DLL on the Windows disk, not
in the log, so the module gives the provider, the id and the data, not the
sentence that the Event Viewer shows. A log damaged in its middle gives the
events that can be read, and an error `evtx: FILE: ...` naming what could not.

# PLAIN WINDOWS FILES: winfiles

Reads the text and XML files of a Windows installation. Windows writes text as
UTF-16 (scheduled tasks), UTF-8 with a byte order mark, or an 8-bit code page;
`winfiles.read(path)` returns the text of any of them (Latin-1 for bytes that are
not UTF-8) and every other function uses it. Files over 64 MiB are refused.

    winfiles.hosts(path)      [{address, names, comment}]
    winfiles.services(path)   [{name, port, protocol, aliases, comment}]
    winfiles.protocols(path)  [{name, number, aliases, comment}]
    winfiles.bootini(path)    {timeout, default, systems: [{path, name, options}], other}
    winfiles.task(path)       {uri, author, description, date, enabled, hidden,
                              principal, triggers, actions}
    winfiles.unattend(path, {secrets})
                              {passes, accounts, computer_name, product_key,
                              time_zone}

`winfiles.task` reads a file of `Windows/System32/Tasks`: `triggers` are
`{type, enabled, start, data}` and `actions` `{type, command, arguments,
working_directory, data}`; `data` holds the element's other settings as nested
maps. An answer file can hold passwords: `winfiles.unattend` replaces them with
`"<redacted>"` unless `{secrets: true}` is given, and `accounts` tells which
accounts have one (`has_password`) either way. The product key is shown. A file
of the wrong kind is refused with an error that names it
(`winfiles.task: FILE is not a scheduled task (the root element is ...)`).

# MANUAL PAGES: manpage

Converts manual pages between dksh's Markdown and the traditional Unix forms.
The drop-in `65-manpage.dksh` imports it for every shell.

    manpage.toRoff(markdown, {name, section, title, source, comment})
                              the roff text of a man(7) page
    manpage.fromRoff(roff)    {markdown, unconverted: [{line, text}]}

`toRoff` reads headings, paragraphs, indented and fenced code, lists, tables,
definition lists, `code`, **bold**, *italic* and links. `name` defaults to the
first word under `# NAME`, `section` to `"1"` and `title` to the name.

`fromRoff` reads the ordinary macros of man(7) and mdoc(7). roff is a
programming language: what it cannot convert, such as a macro the page defines
for itself, is listed in `unconverted` with its line number. Unpack a
compressed page first.

    var page = manpage.fromRoff(capture(zcat /usr/share/man/man1/ls.1.gz).out)
    for (u in page.unconverted) { print("line ${u.line}: ${u.text}\n") }

# BASH AND ZSH STARTUP FILES: migrate

A migration aid for someone coming from bash or zsh: it reads one startup file
and prints the dksh lines for what it sets, so the lines can be reviewed and
kept by hand. It is not a way to configure dksh: the settings stay in
`~/.config/dksh/profile.dksh` and `dkshrc.dksh`. It never writes a file, never
changes PATH or any variable, never runs anything from the file, and does not
follow `source`. A line becomes a dksh line only when it can be converted
without guessing; every other line is listed with the reason.

    migrate.files()          paths of the bash and zsh startup files in your home
                             (.bash_profile .bash_login .profile .bashrc
                             .bash_aliases .zshenv .zprofile .zshrc .zlogin)
    migrate.read(file)       {file, proposals, skipped}
    migrate.show(report, {only, skipped})
                             print the lines for review (standard output)
    migrate.tui(file)        a menu: Enter marks or unmarks a line, then the
                             marked lines are printed; needs a terminal

A proposal is `{line, source, target, dksh, note}`: `target` is `"profile"`
(`profile.dksh`, read by login shells: the environment) or `"dkshrc"`
(`dkshrc.dksh`, read by interactive shells: functions). A skipped line is
`{line, source, why}`.

What is converted:

    export NAME=value          env.NAME = "value"
    NAME=value                 the same, only when NAME is already in the environment
    export PATH="$PATH:~/x"    env.PATH = "${env.PATH}:${env.HOME}/x"
    alias ll='ls -l'           fn ll(...rest) { ls -l @rest }
    . "$HOME/.cargo/env"       env.PATH = "${env.HOME}/.cargo/bin:${env.PATH}"

`$HOME`, `~` and `$NAME` in a value become `${env.HOME}`, `${env.NAME}`. A line
inside an `if`, loop or `case` is converted without its condition and says so
in its note. Not converted, and listed with a reason: command substitution,
`${NAME:-x}`, backslashes and quotes inside a value, aliases with pipes,
variables or several commands, functions, `eval`, `source`, `shopt`/`set`/`bind`
and similar options, prompts and history variables, shell variables that are
not exported, and conditional commands (`cmd && cmd`). Files of fish are not
read.

    $ dksh -c 'migrate.show(migrate.read("~/.bashrc"))' > review.dksh

In that line `-c` runs the text that follows as a script, and `>` sends what it
prints into the file `review.dksh`.

`migrate.show` writes standard output, so the lines can go to a file by
redirection and be edited before anything is copied to the real files.

# EXAMPLES

Why will this Windows disk not boot (the disk is `/dev/sda`, read as root):

    import "disk" as disk
    for (f in disk.check("/dev/sda")) {
        print("${f.level}: ${f.message}\n")
    }

Which programs run at login, and the services that start automatically, on a
mounted Windows system (`ntfs-3g` mounts it read-only with `-o ro`):

    import "registry" as registry
    var config = "/mnt/windows/Windows/System32/config"
    var software = registry.open("${config}/SOFTWARE")
    for (a in registry.autoruns(software)) {
        print("${a.name}: ${a.command}\n")
    }
    var system = registry.open("${config}/SYSTEM")
    registry.services(system)
        |> where(s => s.start == "automatic")
        |> to("jsonl")

`where(...)` keeps the services, each called `s`, whose `start` is `"automatic"`;
`to("jsonl")` prints one JSON object per line.

The errors of the last day, newest last:

    import "evtx" as evtx
    var events = evtx.open("/mnt/windows/Windows/System32/winevt/Logs/System.evtx")
    var day = time.since(0) - 86400          # seconds since 1970, a day ago
    for (e in evtx.read(events, {n: 50, level: "error", since: day})) {
        print("${e.record} ${e.provider} ${e.id}\n")
    }

Reset a forgotten setting on a copy (this changes a hive; read WRITING A HIVE
first). Here the value `Start` of a service is set to 4 (disabled), which is a
DWORD and so fits in place:

    import "registry" as registry
    var h = registry.open("SYSTEM", {write: true})    # your copy of the hive
    registry.setValue(h, "ControlSet001\\Services\\Spooler", "Start", 4)
    registry.save(h, "SYSTEM.changed")

The arguments of `setValue` are the opened hive, the key's path (each `\\` in a
string is one backslash), the value's name and the new data. `save` writes the
result to a new file, `SYSTEM.changed`.

# FILES

/usr/share/dksh/lib/NAME.dksh
: The modules (`$PREFIX/share/dksh/lib` for another prefix). The user's own are
  in `$XDG_DATA_HOME/dksh/lib` (default `~/.local/share/dksh/lib`).

/etc/dksh/dkshrc.d/NN-NAME.dksh
: The drop-in that imports a module for interactive shells; `.disabled` at the
  end of the name switches it off.

# ENVIRONMENT

XDG_DATA_HOME
: Where `import` looks for modules first after the importing file's directory:
  `$XDG_DATA_HOME/dksh/lib`.

XDG_DATA_DIRS
: Colon-separated system directories; `import` looks in `dksh/lib` under each,
  after the user's. Default `/usr/local/share:/usr/share`.

# EXIT STATUS

A module function that fails stops the script with the error shown, status 1,
like any other error; `try` catches it. Nothing is half-written: `registry.save`
writes a temporary file and renames it, and a refusal of `setValue` changes
nothing.

# SEE ALSO

**dksh**(1), **dksh-language**(7), **dksh-config**(5), **dksh-scripting**(7),
`modules/NAME/README.md` in the source, **ntfs-3g**(8), **sgdisk**(8)

# BUGS

The registry module reads a hive whole; a hive over a few hundred megabytes is
slow. Only the current transaction log format is applied. `evtx` reads no
format older than Windows Vista and no message text. A BitLocker volume is never
read. `disk` knows the file systems listed above and calls anything else null.
