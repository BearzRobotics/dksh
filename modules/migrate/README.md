# migrate: dksh lines from a bash or zsh startup file

A migration aid. `migrate.dksh` reads one startup file of bash or zsh and prints the dksh lines for what it sets, for you
to review and keep by hand. It is not a second way to configure dksh: your settings stay in `~/.config/dksh/profile.dksh`
and `dkshrc.dksh`. It never writes a file, changes a variable or runs anything from the file, and it does not follow `source`.
It is a shipped module: `share/dksh/lib/migrate.dksh`, imported by `etc/dksh/dkshrc.d/60-migrate.dksh` (rename that to
`.disabled` to leave it out); `help migrate` describes it.

```dksh
migrate.files()                                   # the startup files of bash and zsh in your home
migrate.show(migrate.read("~/.bashrc"))           # the dksh lines, then what was not converted
migrate.tui()                                     # a menu: Enter marks or unmarks a line; the marked ones are printed
```

- `migrate.read(file)`: `{file, proposals, skipped}`. A proposal is `{line, source, target, dksh, note}` (`target` is `"profile"` or `"dkshrc"`); a skipped line is `{line, source, why}`.
- `migrate.show(report, {only, skipped})`: print the report; `only` is a list of proposals to print instead of all of them, `skipped: false` leaves out the list of lines not converted.
- `migrate.tui(file)`: the menu; asks which file when none is given. Needs a terminal.

Converted: `export NAME=value` (and `NAME=value` when NAME is already exported), `$HOME`, `~` and `$NAME` in values, simple aliases
(as functions: dksh has no aliases) and `. ~/.cargo/env`. Everything else is listed with the reason: command substitution,
`${NAME:-x}`, functions, `eval`, options such as `shopt`, prompts, history, unexported variables, `cmd && cmd`. Fish files are not read.
Run `tests/migrate.py` to check it.
