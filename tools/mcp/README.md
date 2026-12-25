# A dksh tool for language models

`server.dksh` is an [MCP](https://modelcontextprotocol.io) server, written in
dksh. It gives a model one tool, `dksh`, that runs a script and returns its
output, errors and exit status. A model has seen little or no dksh, so the tool's
description teaches the differences from bash and tells it to use `help NAME`.

## Add it to Claude Code

Use full paths: the client starts the server from another folder. The server is
installed with dksh, so it is always the one of the installed version:

    claude mcp add dksh -- /usr/bin/dksh /usr/share/dksh/tools/mcp/server.dksh

Then `/mcp` in Claude Code lists it. With a build that is not installed, give
the full paths of `zig-out/usr/bin/dksh` and `tools/mcp/server.dksh`. The server runs scripts with the
same dksh that runs it.

## The tool

| Argument | Meaning |
|---|---|
| `script` | dksh code |
| `cwd` | the folder to run in; default: where the server started |
| `timeout` | seconds, default 120, at most 600 |

Each call is a new non-interactive `dksh -c`: no startup files, nothing kept from
the call before, and an empty stdin. A long output keeps its first and last
15000 characters. The output of a script that times out is lost.

## Safety

The tool runs any code with your rights, like a shell. Allowing the tool allows
every script: a client's rules for single shell commands do not look inside it.

## Test

`tools/mcp/test.py zig-out/usr/bin/dksh`, also part of `zig build spec`.
