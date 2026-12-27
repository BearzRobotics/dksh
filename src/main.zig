// SPDX-License-Identifier: GPL-2.0-or-later
//! dksh entry point and run modes (SPEC 4.1).

const std = @import("std");
const help = @import("help.zig");
const mem = @import("mem.zig");
const sys = @import("sys.zig");
const parser = @import("parser.zig");
const analysis = @import("analysis.zig");
const resolver = @import("resolver.zig");
const flowchart = @import("flowchart.zig");
const interp = @import("interp.zig");
const testing = @import("testing.zig");
const Interp = interp.Interp;

const version = @import("build_options").version;

const usage =
    \\usage: dksh [options] [script.dksh args...]
    \\       dksh [options] -c 'source' [args...]
    \\       dksh fmt [--check | --diff] FILE...   format scripts (dksh fmt --help)
    \\       dksh config list|get|set|reset|tui    settings of the interactive shell
    \\
    \\options (short flags may be combined, e.g. -nx):
    \\  -c source     run the string
    \\  -s            read the script from standard input; the words after it are its arguments
    \\  -l            login shell: read the login profile (also when argv[0] starts with '-')
    \\  --profile-d-group-write  let the login profile load profile.d files whatever group can write them
    \\  -i            interactive even if standard input is not a terminal
    \\  -n            parse and resolve only; report errors and warnings, run nothing (more files after the first are checked too)
    \\  --explain CODE explain an error code, such as E0001 (colored on a terminal)
    \\  --lsp         serve editors (Language Server Protocol) on stdin and stdout
    \\  --test        run the script's `test` blocks (declarations only otherwise)
    \\  --filter=TEXT with --test, only the tests whose name holds TEXT
    \\  --times       with --test, the time each test took
    \\  --memory      with --test, the change in live memory of each test
    \\  --gc-stress=N with --test, collect garbage every N allocations while the tests run
    \\  --debug       run under the debugger, stopping before the first statement
    \\  --ex COMMAND  with --debug, a debugger command to run (repeat it; no terminal needed)
    \\  --json        with --debug or --postmortem, the debugger speaks JSON, a line each; with --test, the results as one JSON document
    \\  --dap         speak the Debug Adapter Protocol on stdin and stdout; the editor's launch request names the script
    \\  --dump-on-error=FILE  when an error ends the script, write a crash dump to FILE
    \\  --postmortem FILE  look at a crash dump with the debugger's commands; nothing runs
    \\  -x            trace: write '+ file:line function: cmd' to stderr before each command
    \\  --trace=FORMAT trace as text (same as -x), calls (-x and function calls) or json (one object per line)
    \\  --coverage[=FILE] report which lines ran: a summary on stderr, or JSON in FILE
    \\  --profile[=FILE]  report time per function and program: a table on stderr, or JSON in FILE
    \\  -e / +e       failed commands stop the script (the default) / do not
    \\  --dump-ast    parse and resolve, then print the syntax tree instead of running
    \\  --tree        like --dump-ast, but drawn as an ASCII tree
    \\  --flowchart[=ascii|svg|edges]  draw the control flow; nothing is run
    \\  --function=NAME  with --flowchart, only that function or Class.method
    \\  --ratio=W:H   with --flowchart=svg, fit the picture to a shape: 16:9, 4:3, 1:1, slide, paper
    \\  --columns=N   with --flowchart=svg, put the functions in N columns
    \\  --calls=on|off|numbers  with --flowchart=svg or edges, draw the calls between functions (on)
    \\  --welcome     print the welcome a new user gets, and exit
    \\  -v, --version print the version and exit
    \\  -h, --help    print this help and exit
    \\
;

/// What a new user is told (`dkshrc.dksh` calls `--welcome`).
const welcome =
    \\Welcome to dksh. Programs, pipes (`|`), `&&` and `||` work as in any Unix shell.
    \\It is also a scripting language: `var n = 3`, `if (n > 2) { ... }`, functions.
    \\
    \\    help               what there is to read; `help NAME` explains one thing
    \\    help coming        coming from bash, zsh, fish or nushell
    \\    man dksh           the manual (`man dksh-language` is the language)
    \\    dksh config tui    change the settings in a menu
    \\
    \\An error says what went wrong and, where it can, what to write instead.
    \\
    \\`|` passes bytes between programs. `|>` passes records, a table of values you can pick from:
    \\
    \\    lsblk |> where(.type == "disk") |> get(.name)
    \\    ip link |> get(.ifname) |> command sort | head -n 2
    \\
    \\A program after `|>` is given the values, one a line; after it `|` is an
    \\ordinary pipe again. (`command` picks the program sort, not the stage sort.)
    \\
    \\A program gives records only when it has a description file and can write JSON
    \\(`--json` or the like); `--json-in` lets it take records. Any other program
    \\gives `|>` its lines of text:
    \\
    \\    ls /etc | grep conf |> lines |> first(3)
    \\
    \\A program with records may show a table at the prompt:
    \\
    \\    command lsblk                 its own text, this once
    \\    env.DKSH_TABLES = "off"       its own text, this shell (`on`: tables again)
    \\    dksh config set tables off    its own text, always (`on`: tables again)
    \\
    \\To turn records off or on for one program NAME, write
    \\~/.local/share/structured/NAME.json:
    \\
    \\    off:  {"version": 1, "command": "NAME"}
    \\    on:   {"version": 1, "command": "NAME", "json_args": ["--json"]}
    \\
    \\`help descriptions` explains the file. `dksh --welcome` shows this again.
    \\
;

/// A crash must not leave the terminal in a script's full screen.
pub const panic = std.debug.FullPanic(onPanic);

fn onPanic(msg: []const u8, first_trace_addr: ?usize) noreturn {
    @import("term.zig").restoreNow();
    // Running out of memory is not a bug to show a trace for.
    if (std.mem.eql(u8, msg, "out of memory")) {
        _ = @import("os.zig").linux.write(2, "dksh: out of memory\n", 20);
        @import("os.zig").linux.exit_group(2);
    }
    std.debug.defaultPanic(msg, first_trace_addr);
}

/// Started with standard input, output or error closed: put /dev/null there,
/// so that no file or pipe opened later is taken for one of them.
fn fillStandardStreams() void {
    const linux = @import("os.zig").linux;
    for (0..3) |n| {
        if (linux.errno(linux.fcntl(@intCast(n), linux.F.GETFD, 0)) != .BADF) continue;
        // The lowest free number is `n`.
        _ = linux.open("/dev/null", .{ .ACCMODE = .RDWR }, 0);
    }
}

pub fn main(init: std.process.Init.Minimal) u8 {
    sys.term_with_parent = true; // a script's programs end with it; the interactive shell turns this off
    @import("jobs.zig").noteInherited();
    @import("gc.zig").init(@frameAddress());
    @import("coro.zig").setMainFloor(@frameAddress());
    fillStandardStreams();
    sys.initReaper();
    const argv = init.args.vector;
    if (argv.len > 0) sys.argv0 = std.mem.span(argv[0]);
    const env_block = init.environ.block.slice;
    const environ: []const [*:0]const u8 = @ptrCast(env_block);
    // Testing aid: collect every N allocations to expose missing GC roots.
    for (environ) |e| {
        const s = std.mem.span(e);
        if (std.mem.startsWith(u8, s, "DKSH_GC_STRESS=")) {
            @import("gc.zig").stress = std.fmt.parseInt(usize, s["DKSH_GC_STRESS=".len..], 10) catch 0;
        }
    }

    // `dksh fmt ...`: the formatter. (A script named `fmt` is `dksh ./fmt`.)
    if (argv.len > 1 and std.mem.eql(u8, std.mem.span(argv[1]), "fmt")) {
        var fmt_args: std.ArrayList([]const u8) = .empty;
        for (argv[2..]) |a| fmt_args.append(mem.gpa, std.mem.span(a)) catch return 2;
        for (environ) |e| {
            if (std.mem.startsWith(u8, std.mem.span(e), "DKSH_FMT_UNCHECKED=")) @import("fmt.zig").unchecked = true;
        }
        return @import("fmt.zig").run(fmt_args.items);
    }

    // `dksh config ...`: the settings. (A script named `config` is `dksh ./config`.)
    var config_menu = false;
    if (argv.len > 1 and std.mem.eql(u8, std.mem.span(argv[1]), "config")) {
        var config_args: std.ArrayList([]const u8) = .empty;
        for (argv[2..]) |a| config_args.append(mem.gpa, std.mem.span(a)) catch return 2;
        if (config_args.items.len >= 1 and std.mem.eql(u8, config_args.items[0], "check")) {
            const fix = config_args.items.len == 2 and std.mem.eql(u8, config_args.items[1], "--fix");
            if (config_args.items.len > 2 or (config_args.items.len == 2 and !fix)) {
                sys.write(2, "usage: dksh config check [--fix]\n");
                return 2;
            }
            return @import("loadcheck.zig").run(environ, fix);
        }
        config_menu = config_args.items.len == 1 and std.mem.eql(u8, config_args.items[0], "tui");
        if (!config_menu) return @import("config.zig").run(config_args.items, environ);
        if (!sys.isatty(0) or !sys.isatty(1)) {
            sys.write(2, "dksh config tui needs a terminal; `dksh config list` and `set` do not\n");
            return 2;
        }
    }

    var login = argv.len > 0 and std.mem.span(argv[0])[0] == '-';
    var check_only = false;
    var dump_ast = false;
    var draw_tree = false;
    var flow: ?flowchart.Format = null;
    var only: ?[]const u8 = null;
    var flow_ratio: ?f64 = null;
    var flow_columns: ?usize = null;
    var flow_calls: ?flowchart.CallsMode = null;
    var run_tests = false;
    var test_options: testing.RunOptions = .{};
    var test_option_given: ?[]const u8 = null;
    var debugging = false;
    var dap_mode = false;
    var debug_commands: std.ArrayList([]const u8) = .empty;
    var debug_json = false;
    var dump_path: ?[]const u8 = null;
    var postmortem_path: ?[]const u8 = null;
    var trace = false;
    var analysis_options: analysis.Options = .{};
    var errexit = true;
    var force_interactive = false;
    var command: ?[]const u8 = null;
    var script: ?[]const u8 = null;
    var rest: std.ArrayList([]const u8) = .empty;

    if (config_menu) command = @embedFile("config.dksh");
    var i: usize = if (config_menu) argv.len else 1;
    var options_done = false;
    // `-c`: the first word that is not an option is the script. `-s`: the script
    // is read from standard input and every such word is an argument.
    var want_command = false;
    var from_stdin = false;
    var operands_begun = false;
    var group_write = false;
    while (i < argv.len) : (i += 1) {
        const a: []const u8 = std.mem.span(argv[i]);
        if (script != null or command != null or operands_begun) {
            rest.append(mem.gpa, a) catch return 1;
        } else if (!options_done and std.mem.eql(u8, a, "--")) {
            options_done = true;
        } else if (!options_done and std.mem.eql(u8, a, "-") and (want_command or from_stdin)) {
            options_done = true;
        } else if (!options_done and std.mem.eql(u8, a, "--profile-d-group-write")) {
            group_write = true;
        } else if (!options_done and std.mem.eql(u8, a, "--help")) {
            sys.write(1, usage);
            return 0;
        } else if (!options_done and std.mem.eql(u8, a, "--welcome")) {
            sys.write(1, welcome);
            return 0;
        } else if (!options_done and std.mem.eql(u8, a, "--explain")) {
            var code: []const u8 = "";
            var no_color = false;
            while (i + 1 < argv.len) {
                const w: []const u8 = std.mem.span(argv[i + 1]);
                if (std.mem.eql(u8, w, "--no-color")) {
                    no_color = true;
                } else if (code.len == 0) {
                    code = w;
                } else break;
                i += 1;
            }
            return help.explain(code, no_color, environ);
        } else if (!options_done and std.mem.eql(u8, a, "--lsp")) {
            if (argv.len != 2) {
                sys.write(2, "dksh: --lsp is the language server and takes no other option or file; start it as `dksh --lsp`\n");
                return 2;
            }
            return @import("lsp.zig").run(environ);
        } else if (!options_done and std.mem.eql(u8, a, "--version")) {
            sys.write(1, mem.print("dksh {s}\n", .{version}));
            return 0;
        } else if (!options_done and std.mem.eql(u8, a, "--dump-ast")) {
            dump_ast = true;
        } else if (!options_done and std.mem.eql(u8, a, "--test")) {
            run_tests = true;
        } else if (!options_done and std.mem.startsWith(u8, a, "--filter=")) {
            test_options.filter = a["--filter=".len..];
            test_option_given = "--filter";
            if (test_options.filter.?.len == 0) {
                sys.write(2, "dksh: --filter needs some text from a test's name: --filter=parse\n");
                return 2;
            }
        } else if (!options_done and std.mem.eql(u8, a, "--times")) {
            test_options.times = true;
            test_option_given = "--times";
        } else if (!options_done and std.mem.eql(u8, a, "--memory")) {
            test_options.memory = true;
            test_option_given = "--memory";
        } else if (!options_done and std.mem.startsWith(u8, a, "--gc-stress=")) {
            test_options.gc_stress = std.fmt.parseInt(usize, a["--gc-stress=".len..], 10) catch 0;
            test_option_given = "--gc-stress";
            if (test_options.gc_stress == 0) {
                sys.write(2, "dksh: --gc-stress needs a number of allocations, 1 or more: --gc-stress=100\n");
                return 2;
            }
        } else if (!options_done and std.mem.eql(u8, a, "--debug")) {
            debugging = true;
        } else if (!options_done and (std.mem.eql(u8, a, "--trace") or std.mem.startsWith(u8, a, "--trace="))) {
            const how = if (a.len > "--trace=".len) a["--trace=".len..] else "";
            if (std.mem.eql(u8, how, "text")) {
                trace = true;
            } else if (std.mem.eql(u8, how, "calls")) {
                trace = true;
                analysis_options.format = .calls;
            } else if (std.mem.eql(u8, how, "json")) {
                analysis_options.format = .json;
            } else {
                sys.write(2, mem.print("dksh: --trace is text, calls or json (--trace=json), not '{s}'\n", .{how}));
                return 2;
            }
        } else if (!options_done and (std.mem.eql(u8, a, "--coverage") or std.mem.startsWith(u8, a, "--coverage="))) {
            analysis_options.coverage = true;
            if (a.len > "--coverage".len) analysis_options.coverage_file = a["--coverage=".len..];
            if (analysis_options.coverage_file != null and analysis_options.coverage_file.?.len == 0) {
                sys.write(2, "dksh: --coverage= needs a file name; use --coverage alone for a summary\n");
                return 2;
            }
        } else if (!options_done and (std.mem.eql(u8, a, "--profile") or std.mem.startsWith(u8, a, "--profile="))) {
            analysis_options.profile = true;
            if (a.len > "--profile".len) analysis_options.profile_file = a["--profile=".len..];
            if (analysis_options.profile_file != null and analysis_options.profile_file.?.len == 0) {
                sys.write(2, "dksh: --profile= needs a file name; use --profile alone for a table\n");
                return 2;
            }
        } else if (!options_done and (std.mem.eql(u8, a, "--ex") or std.mem.eql(u8, a, "--postmortem"))) {
            if (i + 1 >= argv.len) {
                sys.write(2, mem.print("dksh: {s} needs an argument\n", .{a}));
                return 2;
            }
            i += 1;
            const arg: []const u8 = std.mem.span(argv[i]);
            if (a[2] == 'e') debug_commands.append(mem.gpa, arg) catch return 1 else postmortem_path = arg;
        } else if (!options_done and std.mem.eql(u8, a, "--dap")) {
            dap_mode = true;
        } else if (!options_done and std.mem.eql(u8, a, "--json")) {
            debug_json = true;
        } else if (!options_done and std.mem.startsWith(u8, a, "--dump-on-error=")) {
            dump_path = a["--dump-on-error=".len..];
            if (dump_path.?.len == 0) {
                sys.write(2, "dksh: --dump-on-error needs a file name: --dump-on-error=crash.json\n");
                return 2;
            }
        } else if (!options_done and std.mem.eql(u8, a, "--tree")) {
            draw_tree = true;
        } else if (!options_done and std.mem.eql(u8, a, "--flowchart")) {
            flow = .ascii;
        } else if (!options_done and std.mem.startsWith(u8, a, "--flowchart=")) {
            flow = std.meta.stringToEnum(flowchart.Format, a["--flowchart=".len..]) orelse {
                sys.write(2, "dksh: --flowchart is ascii, svg or edges\n");
                return 2;
            };
        } else if (!options_done and std.mem.startsWith(u8, a, "--function=")) {
            only = a["--function=".len..];
        } else if (!options_done and std.mem.startsWith(u8, a, "--ratio=")) {
            flow_ratio = flowchart.parseRatio(a["--ratio=".len..]) orelse {
                sys.write(2, "dksh: --ratio is W:H, such as 16:9, or slide or paper\n");
                return 2;
            };
        } else if (!options_done and std.mem.startsWith(u8, a, "--columns=")) {
            flow_columns = std.fmt.parseInt(usize, a["--columns=".len..], 10) catch 0;
            if (flow_columns.? == 0 or flow_columns.? > 100) {
                sys.write(2, "dksh: --columns is a number from 1 to 100\n");
                return 2;
            }
        } else if (!options_done and std.mem.startsWith(u8, a, "--calls=")) {
            flow_calls = std.meta.stringToEnum(flowchart.CallsMode, a["--calls=".len..]) orelse {
                sys.write(2, "dksh: --calls is on, off or numbers\n");
                return 2;
            };
        } else if (!options_done and a.len > 1 and (a[0] == '-' or a[0] == '+') and a[1] != '-') {
            // Clustered short flags: -nx, -xc 'cmd', +e.
            const on = a[0] == '-';
            for (a[1..]) |f| switch (f) {
                'l' => login = on,
                'n' => check_only = on,
                'x' => trace = on,
                'e' => errexit = on,
                'i' => force_interactive = on,
                'v' => {
                    sys.write(1, mem.print("dksh {s}\n", .{version}));
                    return 0;
                },
                'h' => {
                    sys.write(1, usage);
                    return 0;
                },
                'c' => {
                    if (!on) {
                        sys.write(2, "dksh: +c is not an option\n");
                        return 2;
                    }
                    want_command = true;
                },
                's' => from_stdin = on,
                else => {
                    sys.write(2, mem.print("dksh: unknown option {s}{c}\n{s}", .{ a[0..1], f, usage }));
                    return 2;
                },
            };
        } else if (!options_done and a.len > 1 and a[0] == '-') {
            sys.write(2, mem.print("dksh: unknown option {s}\n{s}", .{ a, usage }));
            return 2;
        } else if (want_command) {
            command = a;
        } else if (from_stdin) {
            operands_begun = true;
            rest.append(mem.gpa, a) catch return 1;
        } else script = a;
    }
    if (want_command and command == null) {
        sys.write(2, "dksh: -c needs an argument\n");
        return 2;
    }

    const checking = check_only or dump_ast or draw_tree or flow != null;
    if (only != null and flow == null) {
        sys.write(2, "dksh: --function goes with --flowchart\n");
        return 2;
    }
    if ((flow_ratio != null or flow_columns != null) and (flow == null or flow.? != .svg)) {
        sys.write(2, "dksh: --ratio and --columns go with --flowchart=svg\n");
        return 2;
    }
    if (flow_calls != null and (flow == null or flow.? == .ascii)) {
        sys.write(2, "dksh: --calls goes with --flowchart=svg or --flowchart=edges\n");
        return 2;
    }
    if (flow_ratio != null and flow_columns != null) {
        sys.write(2, "dksh: use --ratio or --columns, not both\n");
        return 2;
    }
    if (flow != null and script == null and command == null) {
        sys.write(2, "dksh: --flowchart needs a script\n");
        return 2;
    }
    if (run_tests and !checking and script == null and command == null) {
        sys.write(2, "dksh: --test needs a script\n");
        return 2;
    }
    if (debugging and !checking and script == null and command == null) {
        sys.write(2, "dksh: --debug needs a script\n");
        return 2;
    }
    if (debug_commands.items.len > 0 and !debugging and postmortem_path == null) {
        sys.write(2, "dksh: --ex goes with --debug (or --postmortem): it gives the debugger its commands\n");
        return 2;
    }
    if (debug_json and !debugging and postmortem_path == null and !run_tests) {
        sys.write(2, "dksh: --json goes with --debug, --postmortem or --test\n");
        return 2;
    }
    if (test_option_given) |which| {
        if (!run_tests) {
            sys.write(2, mem.print("dksh: {s} goes with --test\n", .{which}));
            return 2;
        }
    }
    test_options.json = debug_json and run_tests;
    if (postmortem_path != null and (debugging or script != null or command != null or checking)) {
        sys.write(2, "dksh: --postmortem FILE looks at a crash dump; it takes no script and no --debug\n");
        return 2;
    }

    if (dap_mode and (script != null or command != null or checking or debugging or run_tests or postmortem_path != null or debug_json or debug_commands.items.len > 0 or dump_path != null)) {
        sys.write(2, "dksh: --dap takes nothing else: the editor names the script in its launch request (see `dksh --help` and docs/shell.md, \"Debugging from an editor\")\n");
        return 2;
    }

    if ((analysis_options.coverage or analysis_options.profile) and (checking or (script == null and command == null))) {
        sys.write(2, if (checking) "dksh: --coverage and --profile run the script; they do not go with -n, --tree, --dump-ast or --flowchart\n" else "dksh: --coverage and --profile need a script or -c\n");
        return 2;
    }
    for (environ) |e| {
        const entry: []const u8 = std.mem.span(e);
        if (std.mem.startsWith(u8, entry, "DKSH_TRACE_FILE=") and entry.len > "DKSH_TRACE_FILE=".len) analysis.trace_path = entry["DKSH_TRACE_FILE=".len..];
    }

    // The editor's launch request names the script, its arguments and its environment.
    var run_environ = environ;
    var dap_launch: ?@import("dap.zig").Launch = null;
    if (dap_mode) {
        const launch = @import("dap.zig").start(environ) orelse return 0;
        dap_launch = launch;
        script = launch.program;
        for (launch.args) |arg| rest.append(mem.gpa, arg) catch return 1;
        run_environ = withEnvironment(environ, launch.env);
        debugging = true;
    }

    @import("jobs.zig").restoreSigpipe();
    const ip = Interp.init(rest.items, run_environ);
    ip.trace = trace;
    ip.errexit = errexit;
    // Login profile first, so every mode sees the environment it sets up. Not
    // for checks (-n, --tree, --flowchart), which must not execute anything.
    if (login and !checking) {
        // The option is for reading the profile only: programs do not inherit it.
        const set_here = group_write and !ip.env_map.m.contains(group_write_var);
        if (set_here) ip.env_map.put(group_write_var, .{ .str = "1" });
        @import("repl.zig").sourceProfiles(ip);
        if (set_here) _ = ip.env_map.m.orderedRemove(group_write_var);
    }

    // After the profile too: its files are not what is measured.
    if (analysis_options.format != .off or analysis_options.coverage or analysis_options.profile) analysis.start(analysis_options);
    if (postmortem_path) |path| return @import("debug.zig").postmortem(ip, path, .{ .commands = debug_commands.items, .json = debug_json });

    // After the profile, which is not what is being debugged.
    if (dap_launch != null) {
        @import("debug.zig").beginDap(ip, @import("dap.zig").stop_on_entry_asked(), @import("dap.zig").no_debug_asked());
    } else if (debugging and !checking) {
        if (!@import("debug.zig").begin(ip, .{ .commands = debug_commands.items, .json = debug_json, .dump_path = dump_path })) {
            sys.write(2, "dksh: --debug needs a terminal, or --ex COMMAND to give it commands (--ex 'b main' --ex c)\n");
            return 2;
        }
    } else if (dump_path != null and !checking) {
        @import("debug.zig").recordFor(ip, dump_path.?);
    }

    if (command) |src| {
        if (!checking and !run_tests and !debugging) ip.exec_wanted = true;
        const st = if (run_tests and !checking) ip.runTests("-c", src, test_options) else runText(ip, "-c", src, .{ .check_only = check_only, .dump_ast = dump_ast, .draw_tree = draw_tree, .flow = flow, .only = only, .flow_options = .{ .ratio = flow_ratio, .columns = flow_columns, .calls = flow_calls orelse .on } });
        const final = ip.runExitTrap() orelse st;
        analysis.finish();
        if (debugging and !checking) @import("debug.zig").ended(final);
        return final;
    }
    if (script) |path| {
        const text = sys.readFile(mem.gpa, path) catch {
            sys.write(2, mem.print("dksh: cannot read {s}: {s}\n", .{ path, sys.errnoText() }));
            return 127;
        };
        if (foreignShebang(ip, path, text, rest.items, checking or run_tests or debugging)) |st| return st;
        if (check_only and !dump_ast and !draw_tree and flow == null and rest.items.len > 0) {
            // -n over several files: every one is checked, every warning shown, and the worst status is the answer.
            var worst = runText(ip, path, text, .{ .check_only = true, .dump_ast = false, .draw_tree = false, .flow = null, .only = null });
            for (rest.items) |other| {
                const more = sys.readFile(mem.gpa, other) catch {
                    sys.write(2, mem.print("dksh: cannot read {s}: {s}\n", .{ other, sys.errnoText() }));
                    worst = @max(worst, 127);
                    continue;
                };
                worst = @max(worst, runText(ip, other, more, .{ .check_only = true, .dump_ast = false, .draw_tree = false, .flow = null, .only = null }));
            }
            return worst;
        }
        const st = if (run_tests and !checking) ip.runTests(path, text, test_options) else runText(ip, path, text, .{ .check_only = check_only, .dump_ast = dump_ast, .draw_tree = draw_tree, .flow = flow, .only = only, .flow_options = .{ .ratio = flow_ratio, .columns = flow_columns, .calls = flow_calls orelse .on } });
        const final = ip.runExitTrap() orelse st;
        analysis.finish();
        if (debugging and !checking) @import("debug.zig").ended(final);
        return final;
    }
    // `-n` and the other looking modes never run what comes from standard input either.
    if (checking) {
        const text = sys.readAll(mem.gpa, 0) catch {
            sys.write(2, mem.print("dksh: cannot read standard input: {s}\n", .{sys.errnoText()}));
            return 127;
        };
        return runText(ip, "<stdin>", text, .{ .check_only = check_only, .dump_ast = dump_ast, .draw_tree = draw_tree, .flow = null, .only = null });
    }
    const st = @import("repl.zig").run(ip, login, force_interactive);
    return ip.runExitTrap() orelse st;
}

/// What `--profile-d-group-write` sets while the profile is read.
const group_write_var = "DKSH_PROFILE_D_GROUP_WRITE";

/// `environ` with the variables of `extra` set.
fn withEnvironment(environ: []const [*:0]const u8, extra: []const [2][]const u8) []const [*:0]const u8 {
    if (extra.len == 0) return environ;
    var list: std.ArrayList([*:0]const u8) = .empty;
    outer: for (environ) |e| {
        const entry: []const u8 = std.mem.span(e);
        for (extra) |pair| {
            if (entry.len > pair[0].len and entry[pair[0].len] == '=' and std.mem.startsWith(u8, entry, pair[0])) continue :outer;
        }
        list.append(mem.gpa, e) catch return environ;
    }
    for (extra) |pair| {
        const line = sys.dupeZ(mem.gpa, mem.print("{s}={s}", .{ pair[0], pair[1] })) catch return environ;
        list.append(mem.gpa, line.ptr) catch return environ;
    }
    return list.items;
}

/// A script whose first line is `#!interp [arg]` for something other than dksh
/// belongs to that interpreter (SPEC 1.1: dksh never tries to run sh or bash
/// syntax). Returns the exit status if the script was handed off or refused,
/// null if it is a dksh script.
fn foreignShebang(ip: *Interp, path: []const u8, text: []const u8, rest: []const []const u8, only_check: bool) ?u8 {
    if (!std.mem.startsWith(u8, text, "#!")) return null;
    const eol = std.mem.indexOfScalar(u8, text, '\n') orelse text.len;
    const line = std.mem.trim(u8, text[2..eol], " \t\r");
    var it = std.mem.tokenizeAny(u8, line, " \t");
    const interp_path = it.next() orelse return null;
    // Linux passes everything after the interpreter as one argument.
    const opt_arg = std.mem.trim(u8, line[@min(line.len, interp_path.len)..], " \t");
    var name = std.fs.path.basename(interp_path);
    if (std.mem.eql(u8, name, "env")) {
        var env_it = std.mem.tokenizeAny(u8, opt_arg, " \t");
        while (env_it.next()) |tok| {
            if (tok[0] == '-' or std.mem.indexOfScalar(u8, tok, '=') != null) continue;
            name = std.fs.path.basename(tok);
            break;
        }
    }
    if (std.mem.eql(u8, name, "dksh")) return null;

    if (only_check) {
        sys.write(2, mem.print("dksh: {s} is a {s} script, not a dksh script; not checked, tested or debugged\n", .{ path, name }));
        return 2;
    }
    var argv: std.ArrayList(?[*:0]const u8) = .empty;
    const add = struct {
        fn f(list: *std.ArrayList(?[*:0]const u8), s: []const u8) void {
            const z = sys.dupeZ(mem.gpa, s) catch return;
            list.append(mem.gpa, z.ptr) catch {};
        }
    }.f;
    add(&argv, interp_path);
    if (opt_arg.len > 0) add(&argv, opt_arg);
    add(&argv, path);
    for (rest) |a| add(&argv, a);
    argv.append(mem.gpa, null) catch return 1;
    const z = sys.dupeZ(mem.gpa, interp_path) catch return 1;
    const e = sys.execve(z, @ptrCast(argv.items.ptr), @import("builtins.zig").envBlock(ip));
    sys.write(2, mem.print("dksh: cannot run {s} for {s}: {s}\n", .{ interp_path, path, @tagName(e) }));
    return if (e == .NOENT) 127 else 126;
}

/// The modes that look at a script and run nothing.
const Look = struct {
    check_only: bool,
    dump_ast: bool,
    draw_tree: bool,
    flow: ?flowchart.Format,
    only: ?[]const u8,
    flow_options: flowchart.Options = .{},
};

fn runText(ip: *Interp, name: []const u8, text: []const u8, look: Look) u8 {
    if (look.check_only or look.dump_ast or look.draw_tree or look.flow != null) {
        resolver.warn_shadow = true;
        const prog = parser.parseSource(name, text) catch |e| {
            interp.reportParse(e);
            return 2;
        };
        var bad = false;
        for (resolver.resolve(prog.stmts)) |d| {
            resolver.report(d);
            if (!d.warning) bad = true;
        }
        if (look.dump_ast and !bad) sys.write(1, @import("dump.zig").program(prog.stmts));
        if (look.draw_tree and !bad) sys.write(1, @import("tree.zig").program(prog.stmts));
        if (look.flow != null and !bad) switch (flowchart.render(prog.stmts, look.flow.?, blk: {
            var o = look.flow_options;
            o.only = look.only;
            o.name = name;
            break :blk o;
        })) {
            .drawn => |chart| sys.write(1, chart),
            .unknown => |names| {
                sys.write(2, mem.print("dksh: no function of that name; there are: {s}\n", .{if (names.len > 0) names else "none"}));
                return 2;
            },
        };
        return if (bad) 2 else 0;
    }
    return ip.runSource(name, text, ip.globals);
}

// Unit tests are collected only from files referenced here.
test {
    _ = @import("argcomplete.zig");
    _ = @import("version.zig");
    _ = @import("loadcheck.zig");
    _ = @import("cdpath.zig");
    _ = @import("fmt.zig");
    _ = @import("config.zig");
    _ = @import("colors.zig");
    _ = @import("terminfo.zig");
    _ = @import("term.zig");
    _ = @import("screen.zig");
    _ = @import("gc.zig");
    _ = @import("coro.zig");
    _ = @import("csv.zig");
    _ = @import("debug.zig");
    _ = @import("datetime.zig");
    _ = @import("seq.zig");
    _ = @import("glob.zig");
    _ = @import("help.zig");
    _ = @import("hints.zig");
    _ = @import("lsp.zig");
    _ = @import("ziggy.zig");
    _ = @import("envfile.zig");
    _ = @import("ini.zig");
    _ = @import("tablefmt.zig");
    _ = @import("textfiles.zig");
    _ = @import("pathx.zig");
    _ = @import("sysinfo.zig");
    _ = @import("analysis.zig");
    _ = @import("parser.zig");
    _ = @import("regex.zig");
    _ = @import("text.zig");
    _ = @import("time.zig");
    _ = @import("value.zig");
    _ = @import("testing.zig");
}
