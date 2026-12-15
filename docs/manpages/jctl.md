# NAME

jctl - show entries from the systemd journal

# SYNOPSIS

    jctl [-n N] [-u UNIT] [-p PRIORITY] [-g REGEX] [-b] [--since TIME]
         [--until TIME] [-f] [-o FORMAT] [--view]

    jctl -h | --help

# DESCRIPTION

In short: type `jctl` to read the latest lines of the system log, then add options to narrow them down (one service, only errors, only this boot, a word to search for). It is a friendlier `journalctl` for the dksh shell. Use it when you ask "what did that service just say?" or "why did it fail?".

The simplest use, and what it prints (your lines will differ):

    $ jctl -n 2
    Dec 15 06:10:26 dksh-ffi: dksh-follow-test-2271505
    Dec 15 06:10:26 dksh-ffi: dksh-jctl-test-2271505

Each line is the time, the name of the program that wrote it, a colon, and its message.

**jctl** prints the newest journal entries, oldest first, one per line: the local time (`MON DD HH:MM:SS`), the syslog identifier of the program that wrote the entry (`-` when it has none), then the message.

It is not a program in a bin directory. It is a module installed in the dksh library directory (`share/dksh/lib/jctl.dksh`), and the drop-in `30-journal.dksh` defines the shell function `jctl` that calls it, so it exists in interactive dksh. Remove the drop-in to remove the command.

On a terminal, errors are red, warnings yellow and debug messages dim (`NO_COLOR` is respected).

It reads the local journal only. It needs Linux with systemd, `libsystemd.so.0` and the `dksh-ffi` helper.

# OPTIONS

-n N
: How many entries to show: the newest N that match. N is a whole number, 0 or more. Default: 20 (10 with `-f`; all of them with `--since` or `--until`, unless `-n` is given, which then keeps the last N of them).

-u UNIT
: Only entries of this systemd unit, written in full with its suffix (`ssh.service`, not `ssh`).

-p PRIORITY
: Only entries of this priority or more urgent. A name or a number: emerg 0, alert 1, crit 2, err 3, warning 4, notice 5, info 6, debug 7.

-g REGEX
: Only entries whose message matches this regular expression (dksh regex syntax; matched anywhere in the message, case sensitive).

-b, --boot
: Only entries of the current boot.

--since TIME, --until TIME
: Only entries from, or up to, TIME. TIME is a date and time (`2026-12-14 10:30`), a date (its midnight), a time (of today), `now`, `today`, `yesterday`, `tomorrow`, an offset from now (`-2h`, `+1d`, `90m ago`) or `@SECONDS` since 1970. Local time unless it ends in `Z` or an offset.

-f, --follow
: Show the newest entries, then new ones as they arrive, until Ctrl-C. Not with `--since`, `--until` or `--view`.

-o FORMAT
: `short` (the default), `cat` (the message only) or `json` (one JSON record per line: `time`, `priority`, `unit`, `identifier`, `pid`, `message`, `fields`).

--view
: Show the entries in a full-screen viewer (arrows, PgUp, PgDn, `q`), or through `less` where there is no screen. Without a terminal the entries are printed.

-h, --help
: Print help on standard output and exit with status 0.

Options given together must all match. An option that takes a value is given once, as its own word (`-n 50`, not `-n50`); the value may start with a dash. A repeated option replaces the earlier one. There are no operands.

# OUTPUT

Standard output holds the entries, one per line. Nothing is printed when no entry matches. Standard error holds the reason for a failure.

# EXIT STATUS

| Status | Meaning |
|---|---|
| 0 | Success, including when no entry matches. |
| 1 | The journal cannot be read: libsystemd or dksh-ffi is missing, or the read failed. |
| 2 | Invalid usage; the reason is on standard error. |

# FILES

share/dksh/lib/jctl.dksh
: The module with the code and the help text.

etc/dksh/dkshrc.d/30-journal.dksh
: The drop-in that defines the `jctl` function.

# EXAMPLES

Last 20 entries:

    jctl

One service, warnings and worse:

    jctl -u ssh.service -p warning

Search the messages:

    jctl -n 200 -g 'refused|denied'

This boot, errors only:

    jctl -b -p err

The last two hours, and a window:

    jctl --since -2h
    jctl --since '2026-12-14 09:00' --until 10:00

Watch a service:

    jctl -f -u ssh.service

Records for a script:

    jctl -n 50 -o json

Count errors in a pipeline:

    jctl -n 1000 -p err | grep -c sshd

Only the message text, for `grep` or a file (`-o cat` drops the time and the program name):

    $ jctl -n 2 -o cat
    dksh-follow-test-2271505
    dksh-jctl-test-2271505

# TROUBLESHOOTING

`jctl` prints nothing.
: No entry matches. Remove options one at a time, starting with `-g` and `-u`. A unit must be written in full: `ssh.service`, not `ssh`. Try `jctl -b` to see this boot's entries without a filter.

`jctl: -p needs emerg, alert, crit, err, warning, notice, info, debug or 0 to 7, not "bogus"`
: A priority is one of the eight names or a number from 0 (worst) to 7. Status 2.

`jctl: -n needs a whole number of 0 or more, not "abc"`
: `-n` counts entries; give digits only.

`jctl: --since needs a time such as 2026-12-14 10:30, 10:30, -2h, yesterday or @SECONDS, not "junk"`
: Write the time in one of the forms listed under `--since`. Quote it when it has a space: `--since '2026-12-14 09:00'`.

`jctl: -f cannot be used with --since or --until`
: `-f` shows what arrives from now on; pick one. For a window in the past leave `-f` out.

`jctl: option --since needs a value`
: Every option except `-b`, `-f` and `--view` takes a value as the next word.

Status 1 and a message about libsystemd or dksh-ffi
: This system has no systemd journal, or the `dksh-ffi` helper is not installed beside `dksh`. `jctl` works only on Linux with systemd. On other systems read the system's own log files.

"Permission denied" or only your own entries
: Reading the whole system journal needs membership of the `systemd-journal` (or `adm`) group, or root. Add your account to the group and log in again.

# SEE ALSO

dksh(1), dksh-modules(7)
