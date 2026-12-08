# Date and time values

2026-12-07.

## Decision

One type, `datetime`, with the four forms TOML has, so a configuration file
reads and writes back without changing what kind of value it holds:

| Form | Example | A moment in time |
|---|---|---|
| with an offset | `2026-12-07T09:30:00-07:00` | yes |
| local date and time | `2026-12-07T09:30:00` | in the local zone |
| local date | `2026-12-07` | its midnight, local zone |
| local time | `09:30:00` | no |

- Made by `time.now()`, `time.at(unixSeconds)`, `time.parse(text)` and by
  loading TOML. There is no literal.
- Immutable. Fields: `year`, `month`, `day`, `hour`, `minute`, `second`,
  `nanosecond`, `offset` (minutes east of UTC), `weekday`, `unix` (whole
  seconds). A field the form does not have is `null`.
- `a < b` compares moments. Two local times compare with each other only.
- `==` needs the same form; two offset values are equal at the same moment,
  whatever their offsets.
- `a - b` is seconds, as a float. `a + n` and `a - n` move by `n` seconds and
  keep the form and offset; a date moves by whole days only, and a local time
  cannot be moved.
- As text, in JSON and as a command argument: the RFC 3339 form above.

## Why

- A separate type, not a string or a number, keeps a date a date through
  `toml.load` and `toml.save`.
- No duration type: seconds are enough for scripts, and `sleep` takes them.
- No time zone names in values: an offset is what TOML and RFC 3339 carry.

## Limits

- A local time that a clock change skips or repeats is taken as one of the two
  possible moments.
- Years 0 to 9999.
