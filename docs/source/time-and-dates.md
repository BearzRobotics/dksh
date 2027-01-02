# Time and dates

## time
- kind: group
- usage: time.NAME(...)
- summary: Dates and times.

Functions for dates and times. A value holding a date, a time or both is a datetime (help datetime).
    time.now, time.when, time.parse             get a datetime
    time.format                                 turn it into text
    time.add, time.truncate                     move it around
    time.since, time.monotonic, time.measure    measure how long

help time.NAME explains one.
More: man dksh-language.

### Example
```dksh
var due = time.parse("2026-12-31")
print("${due.weekday}\n")
```
```output
Thursday
```

### Example: a week after a date
```dksh
var start = time.parse("2026-12-24")
var later = time.add(start, {days: 7})
print("${later}\n")
```
```output
2026-12-31
```

## time.now
- kind: function
- usage: time.now()
- summary: This moment, with the local offset.

Gives the current date and time. It takes no arguments.

Read parts of it with a dot (time.now().year, time.now().hour) or turn it into text with time.format. To time how long something takes, use time.measure or time.monotonic instead: the clock can be changed while your script runs.

### Returns
    a datetime: the date and time now, to fractions of a second, with the offset of your time zone (how far it is ahead of or behind UTC, the world's reference time)

### Example
```dksh
print("${type(time.now())}\n")
```
```output
datetime
```

### Example: read parts of it
```dksh
var now = time.now()
print("${now.weekday}, ${now.year}-${now.month}-${now.day}\n")
```

## time.at
- kind: function
- usage: time.at(seconds, zone = local)
- summary: The moment so many seconds after 1970.

Computers often store a moment as a number: the seconds since the start of 1970 (UTC). time.at turns that number into a date and time.

### Arguments
    seconds    the number (a fraction is fine); a datetime is also accepted
    zone       optional: show the moment as seen there; without it a number is shown in your local zone, and a datetime is given back unchanged

A zone is written as the TZ setting takes it: a name from the zone database (America/Chicago), UTC, or a rule like EST5EDT. A zone that does not exist is an error.

### Returns
    a datetime with the offset of the zone (your local zone when none is given)
    when seconds is a datetime and no zone is given, that same datetime

### Example
```dksh
print("${time.at(0, "Asia/Tokyo")}\n")
```
```output
1970-01-01T09:00:00+09:00
```

### Example: see a moment in another zone
```dksh
var meeting = time.parse("2026-12-14T12:00:00Z")
print("${time.at(meeting, "Asia/Tokyo")}\n")
```
```output
2026-12-14T21:00:00+09:00
```

## time.parse
- kind: function
- usage: time.parse(text) | time.parse(text, format)
- summary: A date, a time or both from text.

Turns text into a date and time.

### Arguments
    text     the date or time as text
    format   % codes saying how the text is laid out (optional)

Without format, the text must look like one of:
    2026-12-14T09:30:00+01:00    with offset (Z means UTC)
    2026-12-14T09:30:00          local date and time
    2026-12-14    or    09:30

With format, % codes stand for parts: %Y year, %m month, %d day, %H hour, %M minute, %S second. These work too: %y %b %B %e %j %I %p %z %s %F %T %A.

Text that does not fit, or an impossible date, is an error.
More: man dksh-language.

Without format, an offset must be written +01:00, and numbers need two digits (2026-01-05, 09:30).

### Returns
    a datetime holding what the text says: a date and time with an offset, one without, a date alone, or a time of day alone
    nothing is filled in from today; text that does not fit is an error, never null

### Example
```dksh
print("${time.parse("2026-12-14").weekday}\n")
```
```output
Monday
```

### Example: read a day/month/year date
```dksh
print("${time.parse("14/12/2026", "%d/%m/%Y")}\n")
```
```output
2026-12-14
```

## time.format
- kind: function
- usage: time.format(format = "%Y-%m-%d %H:%M:%S", when = now, zone = local)
- summary: A time as text, with strftime conversions.

### Arguments
    format    optional: the layout (default "%Y-%m-%d %H:%M:%S")
    when      optional: a datetime or seconds since 1970 (default now)
    zone      optional: the zone to show it in (see `help time.at`); without it a datetime keeps its own offset, and seconds are shown in your local zone

Codes in the format are replaced, other characters are kept:
    %Y year   %m month   %d day   %H hour   %M minute   %S second
    %A day name   %B month name   %F the date   %T the time
    %% a percent sign; %-m %-d %-H %-I drop the padding (7, not 07)

More: man dksh-language.

Other codes work: %a %b %e %y %I %p %j %z %Z %s %c %D %R. An unknown code (there is no %f) and a lone % are errors. There is no code for fractions of a second.

### Returns
    a string: the format with its codes filled in; a date alone reads as 00:00, a time of day alone as 1970-01-01

### Example
```dksh
var day = time.parse("2026-12-07")
print("${time.format("%A, %-d %B %Y", day)}\n")
```
```output
Monday, 7 December 2026
```

## time.measure
- kind: function
- usage: time.measure(fn)
- summary: Run fn and give the seconds it took.

Find out how slow a piece of work is.

### Arguments
    fn    a function with no arguments, holding the work

It runs once; what it returns is dropped. An error inside it is passed on.

Write a short function as () => sleep(1), several steps as fn() { ... }.

### Returns
    a float (a number with a fraction): the seconds the function took; round it before showing it

### Example
```dksh
var seconds = time.measure(() => sleep(0.01))
print("${seconds > 0.0}\n")
```
```output
true
```

## time.duration
- kind: function
- usage: time.duration(text)
- summary: Seconds, as a float, for text such as 1h30m, 90s or 1.5h.

Lets people write lengths of time the natural way (in a setting or an option) and turns them into seconds.

### Arguments
    text    numbers, each followed by a unit

The units:
    ns  us  ms    billionths, millionths, thousandths of a second
    s   m   h     seconds, minutes, hours
    d   w         days (86400 seconds), weeks

Pieces add up: 1d2h is a day and two hours. A number without a unit, such as "90", or any text that is not a duration, is an error that names it.

Units are lower case (1H is an error). A minus sign, months and years are not allowed. Blanks between pieces are fine: "1h 30m".

### Returns
    a float (a number with a fraction): the length in seconds

### Example
```dksh
print("${time.duration("1h30m")} ${time.duration("250ms")}\n")
```
```output
5400.0 0.25
```

### Example: cope with a missing unit
```dksh
try {
    time.duration("90")
} catch (e) {
    print("please add a unit, such as 90s\n")
}
```
```output
please add a unit, such as 90s
```

## time.since
- kind: function
- usage: time.since(t)
- summary: Seconds from a datetime, or from seconds since 1970, to now.

Answers "how long ago was that?".

### Arguments
    t    a datetime, or a number of seconds since 1970

A time of day without a date is an error, because it does not say which day.

### Returns
    a float (a number with a fraction): the seconds from t to now; negative when t is in the future

### Example
```dksh
var started = time.now()
sleep(0.01)
print("${time.since(started) > 0.0}\n")
```
```output
true
```

### Example: how old something is, in days
```dksh
var days = time.since(time.parse("2026-01-01")) / 86400
if (days > 30) {
    print("more than a month old\n")
}
```

## time.monotonic
- kind: function
- usage: time.monotonic()
- summary: Seconds from a clock that never goes back.

Reads a clock that only moves forward. It takes no arguments.

The number on its own means nothing, since where it starts is not defined: take two readings and subtract.

Unlike time.now, it does not jump when someone (or a time server) sets the clock, so it is the one for timing and for timeouts.

### Returns
    a float (a number with a fraction): the clock reading in seconds

### Example
```dksh
var start = time.monotonic()
sleep(0.01)
var took = time.monotonic() - start
print("${took > 0.0}\n")
```
```output
true
```

### Example: stop trying after a time limit
```dksh
var deadline = time.monotonic() + 0.05
while (time.monotonic() < deadline) {
    sleep(0.01)
}
print("time is up\n")
```
```output
time is up
```

## time.add
- kind: function
- usage: time.add(t, {years, months, days, hours, minutes, seconds}, zone = null)
- summary: A datetime moved by calendar units.

Gives the date some way after (or, with negative numbers, before) another.

    time.add(t, {months: 1, days: 2})
    time.add(t, {days: 1}, "America/Chicago")

### Arguments
    t       the datetime to start from (or seconds since 1970)
    units   a map of how far to move, with any of years, months, days, hours, minutes, seconds; negative numbers go back; years and months must be whole
    zone    optional name of a time zone, such as "America/Chicago" (default null: none)

With no zone a day is 24 hours and the offset stays as it was. Give a zone when the clocks there may change in between (daylight saving): t is converted to that zone, years, months and days keep the time on the clock, and the offset is the one the zone has on the new date. Hours, minutes and seconds are time that passes.

If the new month has no such day you get its last day. A plain date has no time of day, so it can only move by whole days, months and years.
More: man dksh-language.

A time of day cannot be added to. weeks is not a unit: write days: 7.

### Returns
    a new datetime; t itself is not changed. With no zone it is of the same kind as t, with the same offset, even across a daylight saving change. With a zone it has that zone's offset (a date stays a date)

### Example
```dksh
var start = time.parse("2026-01-31")
print("${time.add(start, {months: 1})}\n")
```
```output
2026-02-28
```

### Example: go back in time
```dksh
var meeting = time.parse("2026-12-14T09:00:00")
var reminder = time.add(meeting, {days: -1, minutes: -30})
print("${reminder}\n")
```
```output
2026-12-13T08:30:00
```

### Example: the same time tomorrow across a clock change
```dksh
var t = time.parse("2027-03-13T12:00:00-06:00")
print("${time.add(t, {days: 1})}\n")
print("${time.add(t, {days: 1}, "America/Chicago")}\n")
```
```output
2027-03-14T12:00:00-06:00
2027-03-14T12:00:00-05:00
```

## time.truncate
- kind: function
- usage: time.truncate(t, unit, zone = null)
- summary: The start of the second, minute, hour, day, week, month or year.

Rounds a datetime down, for instance to group log lines by day.

### Arguments
    t       the datetime (or seconds since 1970)
    unit    "second", "minute", "hour", "day", "week", "month" or "year"
    zone    optional name of a time zone, such as "America/Chicago" (default null: none)

With no zone the offset stays as it was, so on the day the clocks change (daylight saving) the "start of the day" can be an hour from midnight. Give a zone to get that zone's midnight: t is converted to it, and the offset is the one it has at that moment.

A week starts on Monday. Every unit drops the fraction of a second. A date stays as it is for units of a day or smaller; a time of day has no day, week, month or year.

### Returns
    a new datetime at the start of that unit, of the same kind as t and with the same offset (even across a daylight saving change). With a zone it has that zone's offset (a date stays a date)

### Example
```dksh
var t = time.parse("2026-12-16 13:45:50")
print("${time.truncate(t, "hour")}\n")
```
```output
2026-12-16T13:00:00
```

### Example: find the Monday of that week
```dksh
var t = time.parse("2026-12-16 13:45:50")
print("${time.truncate(t, "week")}\n")
```
```output
2026-12-14T00:00:00
```

### Example: midnight on the day the clocks change
```dksh
var t = time.parse("2027-03-14T12:00:00-05:00")
print("${time.truncate(t, "day")}\n")
print("${time.truncate(t, "day", "America/Chicago")}\n")
```
```output
2027-03-14T00:00:00-05:00
2027-03-14T00:00:00-06:00
```

## time.when
- kind: function
- usage: time.when(text)
- summary: A moment from the way people write one.

For text a person typed, such as "--since yesterday". It reads what time.parse reads without a format, and more:

    10:30                    that time today
    2026-12-14               midnight at the start of that day
    now  today  yesterday  tomorrow
    -2h  +1d  90m ago        counted from now
    @86400                   seconds since 1970

### Arguments
    text   what a person typed, such as yesterday or -2h

Text it cannot read, such as "next week", is an error.

An offset needs a sign or the word ago: -2h, +1d or 2h ago. 2h alone is an error. Words and units are lower case.

### Returns
    a datetime; now, an offset such as -2h, and @SECONDS carry the offset of your time zone
    a time of day (that time today), a date, today, yesterday, tomorrow (each at midnight) and a date and time without an offset give a local date and time, with no offset
    a full date and time with an offset keeps it

### Example
```dksh
env.TZ = "UTC0"
print("${time.when("2026-12-14 09:00").unix}\n")
```
```output
1797238800
```

### Example: things that happened in the last two hours
```dksh
var cutoff = time.when("2h ago")
if (time.now() > cutoff) {
    print("now is after the cutoff\n")
}
```
```output
now is after the cutoff
```

## time.fromFiletime
- kind: function
- usage: time.fromFiletime(ticks)
- summary: The moment of a Windows FILETIME.

Windows stores many times (on NTFS disks, in the registry, in event logs) as a FILETIME: a huge count of 100-nanosecond steps since 1601-01-01 UTC. This turns one into a date and time.

### Arguments
    ticks    the FILETIME, a whole number

### Returns
    a datetime with the offset of your local zone

### Example
```dksh
env.TZ = "UTC0"
print("${time.fromFiletime(133801234567890000)}\n")
```
```output
2024-12-31T12:57:36.789Z
```

## time.toFiletime
- kind: function
- usage: time.toFiletime(t)
- summary: Windows FILETIME ticks of a datetime or of seconds since 1970.

The reverse of time.fromFiletime: turns a time into the form Windows stores.

### Arguments
    t    a datetime, or seconds since 1970

A time of day without a date is an error.

### Returns
    an int: the number of 100-nanosecond steps since 1601-01-01 UTC

### Example
```dksh
print("${time.toFiletime(0)}\n")
```
```output
116444736000000000
```

## time.fromDos
- kind: function
- usage: time.fromDos(n)
- summary: The date and time of a packed MS-DOS timestamp.

Old disk formats (FAT, as on many USB sticks) and zip files pack a date and time into one 32-bit number. This unpacks it.

### Arguments
    n    that number: the date in the high 16 bits (year since 1980, month, day), the time in the low 16 (hour, minute, seconds divided by two)

The format records no time zone. It covers the years 1980 to 2107, and seconds in steps of 2. A number that does not make a real date is an error.

### Returns
    a datetime without an offset: the local date and time exactly as written

### Example
```dksh
print("${time.fromDos(0x5A8E6000)}\n")
```
```output
2025-04-14T12:00:00
```

## time.toDos
- kind: function
- usage: time.toDos(t)
- summary: The packed MS-DOS timestamp of a datetime.

The reverse of time.fromDos: packs a date and time into the 32-bit number used by FAT disks and zip files.

### Arguments
    t    a datetime (or seconds since 1970)

The date and time are taken as written, and an odd second is rounded down. Years outside 1980 to 2107, and a time of day without a date, are errors.

### Returns
    an int: the 32-bit number, the date in the high 16 bits and the time in the low 16

### Example
```dksh
var t = time.parse("2025-04-14T12:00:00")
print("${time.toDos(t) == 0x5A8E6000}\n")
```
```output
true
```

### Example: see that odd seconds are rounded down
```dksh
var n = time.toDos(time.parse("2025-04-14T12:00:03"))
print("${time.fromDos(n)}\n")
```
```output
2025-04-14T12:00:02
```

## time.formatDuration
- kind: function
- usage: time.formatDuration(seconds)
- summary: Seconds as "1h 30m 5s", or "250ms" under a second.

Turns a number of seconds into text people can read, for instance to report how long a job took. It is the reverse of time.duration.

### Arguments
    seconds    a number, 0 or more

It uses days, hours, minutes and seconds, leaving out the ones that are zero. From one second up it rounds to whole seconds; under a second it gives milliseconds; 0 gives "0s". A negative number is an error.

The number must be finite. Below a second it is rounded to whole milliseconds, so 0.9996 shows as 1000ms.

### Returns
    a string such as "1h 30m 5s", "250ms" or "0s"

### Example
```dksh
print("${time.formatDuration(5405)}\n")
```
```output
1h 30m 5s
```

### Example: short and long lengths
```dksh
print("${time.formatDuration(0.25)}\n")
print("${time.formatDuration(90061)}\n")
```
```output
250ms
1d 1h 1m 1s
```

## datetime.year
- kind: field
- usage: d.year
- summary: The year.

Read it from a datetime (a value holding a date, a time or both; see `help datetime`) with a dot: d.year.

### Returns
    an int such as 2026
    null (no value) for a time of day, which has no date

### Example
```dksh
var meeting = time.parse("2026-12-31T23:30:05+01:00")
print("${meeting.year}\n")
```
```output
2026
```

## datetime.month
- kind: field
- usage: d.month
- summary: The month, 1 to 12.

Read it from a datetime (a value holding a date, a time or both; see `help datetime`) with a dot: d.month.

### Returns
    an int from 1 (January) to 12 (December)
    null (no value) for a time of day, which has no date

### Example
```dksh
var meeting = time.parse("2026-12-31T23:30:05+01:00")
print("${meeting.month}\n")
```
```output
12
```

## datetime.day
- kind: field
- usage: d.day
- summary: The day of the month.

Read it from a datetime (a value holding a date, a time or both; see `help datetime`) with a dot: d.day.

### Returns
    an int from 1 to 31: the day of the month
    null (no value) for a time of day, which has no date

### Example
```dksh
var meeting = time.parse("2026-12-31T23:30:05+01:00")
print("${meeting.day}\n")
```
```output
31
```

## datetime.hour
- kind: field
- usage: d.hour
- summary: The hour, 0 to 23.

Read it from a datetime (a value holding a date, a time or both; see `help datetime`) with a dot: d.hour.

### Returns
    an int from 0 to 23, on a 24-hour clock: 0 is midnight, 23 is 11 at night
    null (no value) for a plain date, which has no time

### Example
```dksh
var meeting = time.parse("2026-12-31T23:30:05+01:00")
print("${meeting.hour}\n")
```
```output
23
```

### Example: greet by time of day
```dksh
var t = time.parse("09:15")
if (t.hour < 12) {
    print("good morning\n")
} else {
    print("good afternoon\n")
}
```
```output
good morning
```

## datetime.minute
- kind: field
- usage: d.minute
- summary: The minute.

Read it from a datetime (a value holding a date, a time or both; see `help datetime`) with a dot: d.minute.

### Returns
    an int from 0 to 59
    null (no value) for a plain date, which has no time

### Example
```dksh
var meeting = time.parse("2026-12-31T23:30:05+01:00")
print("${meeting.minute}\n")
```
```output
30
```

## datetime.second
- kind: field
- usage: d.second
- summary: The second.

Read it from a datetime (a value holding a date, a time or both; see `help datetime`) with a dot: d.second.

### Returns
    an int from 0 to 59 (60 only for a leap second written in text read without a format)
    null (no value) for a plain date, which has no time

### Example
```dksh
var meeting = time.parse("2026-12-31T23:30:05+01:00")
print("${meeting.second}\n")
```
```output
5
```

## datetime.nanosecond
- kind: field
- usage: d.nanosecond
- summary: The part of a second, in nanoseconds.

Read it from a datetime (a value holding a date, a time or both; see `help datetime`) with a dot: d.nanosecond. It is the fraction of the second, counted in billionths.

### Returns
    an int from 0 to 999999999; 500000000 is half a second, 0 when there is no fraction
    null (no value) for a plain date, which has no time

### Example
```dksh
var meeting = time.parse("2026-12-31T23:30:05+01:00")
print("${meeting.nanosecond}\n")
```
```output
0
```

### Example: a time with a fraction
```dksh
var t = time.parse("09:30:05.25")
print("${t.nanosecond}\n")
```
```output
250000000
```

## datetime.offset
- kind: field
- usage: d.offset
- summary: Offset from UTC in minutes; null for a local time.

Read it from a datetime (a value holding a date, a time or both; see `help datetime`) with a dot: d.offset. It says how far the time zone is from UTC (the world's reference time).

### Returns
    an int: the minutes the zone is ahead of UTC; +01:00 is 60, and a zone behind UTC is negative
    null (no value) when there is no offset: a local date and time, a date alone or a time of day

### Example
```dksh
var meeting = time.parse("2026-12-31T23:30:05+01:00")
print("${meeting.offset}\n")
```
```output
60
```

### Example: a local time has none
```dksh
var t = time.parse("2026-12-31T23:30:05")
print("${t.offset}\n")
```
```output
null
```

## datetime.weekday
- kind: field
- usage: d.weekday
- summary: The name of the day.

Read it from a datetime (a value holding a date, a time or both; see `help datetime`) with a dot: d.weekday.

### Returns
    a string, "Monday" to "Sunday", in English
    null (no value) for a time of day, which has no date

### Example
```dksh
var meeting = time.parse("2026-12-31T23:30:05+01:00")
print("${meeting.weekday}\n")
```
```output
Thursday
```

### Example: do something on weekends only
```dksh
var day = time.parse("2026-12-19").weekday
if (day == "Saturday" || day == "Sunday") {
    print("weekend\n")
}
```
```output
weekend
```

## datetime.unix
- kind: field
- usage: d.unix
- summary: Seconds since 1970.

Read it from a datetime (a value holding a date, a time or both; see `help datetime`) with a dot: d.unix. It is the moment as a single number, handy to store or compare. A value without an offset is taken to be in your local zone. time.at turns the number back into a datetime.

### Returns
    an int: the whole seconds since the start of 1970 (UTC); a date alone counts from its midnight
    null (no value) for a time of day, which names no moment

### Example
```dksh
var meeting = time.parse("2026-12-31T23:30:05+01:00")
print("${meeting.unix}\n")
```
```output
1798756205
```

## datetime
- kind: topic
- summary: Dates and times.

A date, a time or both, from time.now, time.parse or time.when; time.format turns it into text.

    a < b   a > b    which comes first
    a - b            the seconds between them, as a float
    a + n   a - n    move by n seconds (a date: whole days only)

A time of day cannot be moved or compared with a date. For months and years use time.add, which stops at the end of a shorter month: 31 January plus one month is 28 February. Read parts with a dot: year, month, day, hour, weekday (its name, such as Saturday), unix (seconds since 1970) and so on.

More: man dksh-language.

A date is never == a date and time, even at midnight: compare .unix. A time parsed without an offset has offset null; time.now() and time.at() carry the offset of your time zone.

### Example
```dksh
var due = time.parse("2026-12-31")
print("${due - 86400}\n")
```
```output
2026-12-30
```

### Example: count the days between two dates
```dksh
var start = time.parse("2026-12-01")
var end = time.parse("2026-12-31")
var days = (end - start) / 86400
print("${days} days\n")
```
```output
30.0 days
```
