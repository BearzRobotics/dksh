// SPDX-License-Identifier: GPL-2.0-or-later
const std = @import("std");

// The version lives in build.zig.zon and nowhere else in the code.
const zon = @import("build.zig.zon");

/// Where the system keeps the configuration of a program that is not part of its base: dksh as the system's own
/// shell on Linux reads /etc/dksh; on the BSDs and macOS a package's files live under the package prefix.
fn defaultSysconfdir(t: std.Target) []const u8 {
    return switch (t.os.tag) {
        .freebsd, .dragonfly => "/usr/local/etc/dksh",
        .netbsd => "/usr/pkg/etc/dksh", // pkgsrc
        .openbsd => "/etc/dksh", // ports keep their configuration in /etc
        .macos => "/usr/local/etc/dksh", // macOS has no standard; a Homebrew formula passes its own -Dsysconfdir
        else => "/etc/dksh",
    };
}

pub fn build(b: *std.Build) void {
    // No libc, ever (SPEC 4.2): the default target is freestanding of any C runtime.
    const target = b.standardTargetOptions(.{
        .default_target = .{ .cpu_arch = .x86_64, .os_tag = .linux, .abi = .none },
    });
    const optimize = b.standardOptimizeOption(.{});
    // Linux: no libc, raw system calls (docs/PORTING.md). The BSDs and macOS do not promise stable
    // raw system calls, so they link the system libc; -Dlibc=true asks for that on Linux too
    // (a glibc build), -Dlibc=false is the default there.
    const link_libc = b.option(bool, "libc", "link the C library (default: yes except on Linux)") orelse (target.result.os.tag != .linux);

    const mod = b.createModule(.{
        .root_source_file = b.path("src/main.zig"),
        .target = target,
        .optimize = optimize,
        .link_libc = link_libc,
        // The collector scans the stack by frame; rbp/x29 must never hold a heap pointer.
        .omit_frame_pointer = false,
    });

    const regex = b.dependency("regex", .{ .target = target, .optimize = optimize });
    mod.addImport("regex_zig", regex.module("regex"));
    const toml = b.dependency("toml", .{ .target = target, .optimize = optimize });
    mod.addImport("toml_zig", toml.module("toml"));
    const yaml = b.dependency("yaml", .{ .target = target, .optimize = optimize });
    mod.addImport("yaml_zig", yaml.module("yaml"));
    const xml = b.dependency("xml", .{ .target = target, .optimize = optimize });
    mod.addImport("xml_zig", xml.module("xml"));
    const kitty = b.dependency("kitty", .{ .target = target, .optimize = optimize });
    mod.addImport("kitty_zig", kitty.module("kitty"));

    const options = b.addOptions();
    options.addOption([]const u8, "version", zon.version);
    // Where the binary looks for the system startup files. The target decides (defaultSysconfdir); a packager
    // who keeps them elsewhere says so with -Dsysconfdir. DKSH_SYSCONFDIR in the environment still overrides it
    // when dksh runs.
    const sysconfdir = b.option([]const u8, "sysconfdir", "directory of the system startup files, built into dksh (default: by target, /etc/dksh on Linux)") orelse defaultSysconfdir(target.result);
    if (sysconfdir.len == 0 or sysconfdir[0] != '/') @panic("-Dsysconfdir must be an absolute path");
    options.addOption([]const u8, "sysconfdir", sysconfdir);
    mod.addOptions("build_options", options);

    const exe = b.addExecutable(.{ .name = "dksh", .root_module = mod });
    b.getInstallStep().dependOn(&b.addInstallArtifact(exe, .{ .dest_dir = .{ .override = .{ .custom = "usr/bin" } } }).step);
    // zig-out is laid out like a root file system: usr/{bin,lib,share} and etc/. The configuration goes to etc/dksh: the
    // defaults. A distribution copies that etc/ tree to /etc and adds
    // /usr/bin/dksh to /etc/shells. The manual pages follow.
    b.installFile("data/profile.dksh", "etc/dksh/profile.dksh");
    b.installFile("data/dkshrc.dksh", "etc/dksh/dkshrc.dksh");
    b.installFile("data/dkshrc.d/README", "etc/dksh/dkshrc.d/README");
    b.installFile("data/dkshrc.d/example.dksh.disabled", "etc/dksh/dkshrc.d/example.dksh.disabled");
    // The drop-in directories of the profile: the packages' (usr/lib/profile.d under
    // /usr) and this machine's (etc/profile.d). A README and two disabled examples each, so that the
    // directories exist and say what goes in them.
    for ([_][]const u8{ "usr/lib/profile.d", "etc/profile.d" }) |dir| {
        for ([_][]const u8{ "README", "example.dksh.disabled", "example.sh.disabled" }) |name| {
            b.installFile(b.fmt("data/profile.d/{s}", .{name}), b.fmt("{s}/{s}", .{ dir, name }));
        }
    }
    // What useradd copies into a new account's home.
    b.installFile("data/skel/profile.dksh", "etc/skel/.config/dksh/profile.dksh");
    b.installFile("data/skel/dkshrc.dksh", "etc/skel/.config/dksh/dkshrc.dksh");
    b.installFile("docs/man/dksh.1", "usr/share/man/man1/dksh.1");
    // The same pages in Markdown, named NAME.SECTION.md (what dkman reads).
    const md_pages = [_][3][]const u8{
        .{ "docs/manpages/dksh.md", "usr/share/man/man1", "dksh.1.md" },
        .{ "docs/manpages/jctl.md", "usr/share/man/man1", "jctl.1.md" },
        .{ "docs/manpages/dksh-language.md", "usr/share/man/man7", "dksh-language.7.md" },
        .{ "docs/manpages/dksh-scripting.md", "usr/share/man/man7", "dksh-scripting.7.md" },
        .{ "docs/manpages/dksh-config.md", "usr/share/man/man5", "dksh-config.5.md" },
        .{ "docs/manpages/dksh-terminal.md", "usr/share/man/man7", "dksh-terminal.7.md" },
        .{ "docs/manpages/dksh-descriptions.md", "usr/share/man/man5", "dksh-descriptions.5.md" },
        .{ "docs/manpages/dksh-modules.md", "usr/share/man/man7", "dksh-modules.7.md" },
        .{ "docs/manpages/dksh-reference.md", "usr/share/man/man7", "dksh-reference.7.md" },
    };
    // And in roff, for man(1): made from the Markdown by tools/mkroff.dksh and
    // kept in docs/man. A system whose man program reads the Markdown pages
    // (dkman) does not need these.
    const roff_pages = [_][2][]const u8{
        .{ "jctl.1", "usr/share/man/man1" },
        .{ "dksh-language.7", "usr/share/man/man7" },
        .{ "dksh-scripting.7", "usr/share/man/man7" },
        .{ "dksh-terminal.7", "usr/share/man/man7" },
        .{ "dksh-config.5", "usr/share/man/man5" },
        .{ "dksh-descriptions.5", "usr/share/man/man5" },
        .{ "dksh-modules.7", "usr/share/man/man7" },
        .{ "dksh-reference.7", "usr/share/man/man7" },
    };
    for (roff_pages) |pg| {
        b.getInstallStep().dependOn(&b.addInstallFileWithDir(b.path(b.fmt("docs/man/{s}", .{pg[0]})), .{ .custom = pg[1] }, pg[0]).step);
    }
    for (md_pages) |pg| {
        b.getInstallStep().dependOn(&b.addInstallFileWithDir(b.path(pg[0]), .{ .custom = pg[1] }, pg[2]).step);
    }
    // The guides and the grammar, where distributions put a package's documents.
    const guides = [_][2][]const u8{
        .{ "docs/language.md", "language.md" },
        .{ "docs/shell.md", "shell.md" },
        .{ "docs/advanced-scripting.md", "advanced-scripting.md" },
        .{ "docs/style.md", "style.md" },
        .{ "docs/ffi.md", "ffi.md" },
        .{ "docs/philosophy.md", "philosophy.md" },
        .{ "docs/ui-toolkit.md", "ui-toolkit.md" },
        .{ "docs/PACKAGING.md", "PACKAGING.md" },
        .{ "docs/grammar.ebnf", "grammar.ebnf" },
        .{ "README.md", "README.md" },
        .{ "CHANGELOG.md", "CHANGELOG.md" },
    };
    for (guides) |g| {
        b.getInstallStep().dependOn(&b.addInstallFileWithDir(b.path(g[0]), .{ .custom = "usr/share/doc/dksh" }, g[1]).step);
    }
    // Vim and Neovim: the runtime files go where distributions put system-wide ones.
    for ([_][]const u8{ "syntax", "ftdetect", "ftplugin", "indent" }) |dir| {
        b.installFile(b.fmt("editors/vim/{s}/dksh.vim", .{dir}), b.fmt("usr/share/vim/vimfiles/{s}/dksh.vim", .{dir}));
    }
    // The Pygments lexer, for documentation tools that colour code (pygmentize -l dksh_lexer.py:DkshLexer -x).
    b.installFile("editors/pygments/dksh_lexer.py", "usr/share/dksh/syntax/dksh_lexer.py");
    // The MCP server, so that a release has the one that goes with its dksh (its test stays in the tree).
    b.installFile("tools/mcp/server.dksh", "usr/share/dksh/tools/mcp/server.dksh");
    b.installFile("tools/mcp/README.md", "usr/share/dksh/tools/mcp/README.md");
    b.installDirectory(.{ .source_dir = b.path("examples/tetris"), .install_dir = .prefix, .install_subdir = "usr/share/dksh/examples/tetris" });
    b.installDirectory(.{ .source_dir = b.path("examples/doom"), .install_dir = .prefix, .install_subdir = "usr/share/dksh/examples/doom" });
    b.installDirectory(.{ .source_dir = b.path("examples/pacman"), .install_dir = .prefix, .install_subdir = "usr/share/dksh/examples/pacman" });
    b.installDirectory(.{ .source_dir = b.path("examples/ui-mouse"), .install_dir = .prefix, .install_subdir = "usr/share/dksh/examples/ui-mouse" });

    // dksh-ffi: the helper that calls C libraries (docs/ffi.md says why it is a
    // separate program). It is linked to the C library and libffi, so it is built
    // for the C ABI of the machine even though dksh itself has none. `-Dffi=false`
    // leaves it, and the libffi source it fetches, out.
    const want_ffi = b.option(bool, "ffi", "Build the dksh-ffi helper (needs libffi, built from source)") orelse true;
    // Shipped modules (modules/NAME): written in dksh, installed where `import` looks (share/dksh/lib),
    // switched on for every shell by a drop-in in etc/dksh/dkshrc.d. The journal needs ffi, and systemd is Linux's.
    b.installFile("modules/evtx/evtx.dksh", "usr/share/dksh/lib/evtx.dksh");
    b.installFile("modules/winfiles/winfiles.dksh", "usr/share/dksh/lib/winfiles.dksh");
    b.installFile("data/dkshrc.d/55-winfiles.dksh", "etc/dksh/dkshrc.d/55-winfiles.dksh");
    b.installFile("data/dkshrc.d/50-evtx.dksh", "etc/dksh/dkshrc.d/50-evtx.dksh");
    b.installFile("modules/registry/registry.dksh", "usr/share/dksh/lib/registry.dksh");
    b.installFile("data/dkshrc.d/45-registry.dksh", "etc/dksh/dkshrc.d/45-registry.dksh");
    b.installFile("modules/migrate/migrate.dksh", "usr/share/dksh/lib/migrate.dksh");
    b.installFile("data/dkshrc.d/60-migrate.dksh", "etc/dksh/dkshrc.d/60-migrate.dksh");
    b.installFile("modules/manpage/manpage.dksh", "usr/share/dksh/lib/manpage.dksh");
    b.installFile("data/dkshrc.d/65-manpage.dksh", "etc/dksh/dkshrc.d/65-manpage.dksh");
    b.installFile("modules/disk/disk.dksh", "usr/share/dksh/lib/disk.dksh");
    b.installFile("data/dkshrc.d/40-disk.dksh", "etc/dksh/dkshrc.d/40-disk.dksh");
    if (want_ffi and target.result.os.tag == .linux) {
        b.installFile("modules/journal/journal.dksh", "usr/share/dksh/lib/journal.dksh");
        b.installFile("data/dkshrc.d/30-journal.dksh", "etc/dksh/dkshrc.d/30-journal.dksh");
        b.installFile("modules/journal/jctl.dksh", "usr/share/dksh/lib/jctl.dksh");
    }
    if (want_ffi) {
        // dksh's own target has no C ABI; a build for this machine uses the
        // machine's (glibc or musl, dynamic), and a cross build asks for -Dtarget with one.
        // `-Dffi-target=x86_64-linux-musl` builds it for the C library of the
        // machine it will run on (a musl system needs the musl one: a glibc
        // helper does not start there). It is always linked dynamically, because
        // a static program cannot dlopen.
        const ffi_triple = b.option([]const u8, "ffi-target", "Target of the dksh-ffi helper, e.g. x86_64-linux-musl (default: this machine)");
        const helper_target = if (ffi_triple) |t|
            b.resolveTargetQuery(std.Target.Query.parse(.{ .arch_os_abi = t }) catch @panic("bad -Dffi-target"))
        else if (target.result.abi == .none) b.graph.host else target;
        const libffi = b.lazyDependency("libffi", .{ .target = helper_target, .optimize = optimize });
        if (libffi) |dep| {
            const ffi_lib = dep.artifact("ffi");
            const tc = b.addTranslateC(.{ .root_source_file = b.path("src/ffi/c.h"), .target = helper_target, .optimize = optimize, .link_libc = true });
            tc.addIncludePath(ffi_lib.getEmittedIncludeTree());
            const hmod = b.createModule(.{ .root_source_file = b.path("src/ffi/helper.zig"), .target = helper_target, .optimize = optimize, .link_libc = true });
            hmod.addImport("c", tc.createModule());
            hmod.addOptions("build_options", options);
            hmod.linkLibrary(ffi_lib);
            const helper = b.addExecutable(.{ .name = "dksh-ffi", .root_module = hmod, .linkage = .dynamic });
            b.getInstallStep().dependOn(&b.addInstallArtifact(helper, .{ .dest_dir = .{ .override = .{ .custom = "usr/bin" } } }).step);
        }
    }

    const run = b.addRunArtifact(exe);
    b.step("run", "Build and run dksh").dependOn(&run.step);

    // Golden tests (tests/spec) against the installed binary.
    const spec = b.addSystemCommand(&.{"tests/run_spec.sh"});
    spec.addArtifactArg(exe);
    spec.step.dependOn(b.getInstallStep());
    // The examples in the embedded help must print what they say.
    const examples = b.addSystemCommand(&.{"tests/help_examples.py"});
    examples.addArtifactArg(exe);
    // Every `help:` line must name something that works.
    const hint_tests = b.addSystemCommand(&.{"tests/hints.py"});
    hint_tests.addArtifactArg(exe);
    // The VS Code extension's templates must be valid dksh and run.
    const template_tests = b.addSystemCommand(&.{"tests/templates.py"});
    template_tests.addArtifactArg(exe);
    // The `testing` group and the options of `dksh --test`.
    const testing_tests = b.addSystemCommand(&.{"tests/testing.py"});
    testing_tests.addArtifactArg(exe);
    // The `log` group, retry, waitFor, timeout, time.duration and `hash`.
    const glue_tests = b.addSystemCommand(&.{"tests/glue.py"});
    glue_tests.addArtifactArg(exe);
    // Flowcharts: the drawing, the graph and real runs must agree.
    const flow_tests = b.addSystemCommand(&.{"tests/flowchart.py"});
    flow_tests.addArtifactArg(exe);
    // Every builtin's options: the usage lines are true, `--help` and invalid options behave alike.
    const option_tests = b.addSystemCommand(&.{"tests/builtin_options.py"});
    option_tests.addArtifactArg(exe);
    // Ziggy: parse, stringify, load, save, the stages, error positions and a fuzz.
    const ziggy_tests = b.addSystemCommand(&.{"tests/ziggy.py"});
    ziggy_tests.addArtifactArg(exe);
    // --trace, --coverage and --profile.
    const tracing_tests = b.addSystemCommand(&.{"tests/tracing.py"});
    tracing_tests.addArtifactArg(exe);
    // The debugger without a terminal: --ex, --json, conditions, watches, crash dumps, follow-fork.
    const debug_tests = b.addSystemCommand(&.{"tests/debug_batch.py"});
    debug_tests.addArtifactArg(exe);
    // The editor protocol: dksh --dap.
    const dap_tests = b.addSystemCommand(&.{"tests/dap.py"});
    dap_tests.addArtifactArg(exe);
    // Every help entry is laid out to be read: short paragraphs, short list lines.
    const layout_tests = b.addSystemCommand(&.{"tests/help_layout.py"});
    layout_tests.addArtifactArg(exe);
    // Every built-in function, called with awkward arguments: no crash, no hang, no message that is not text.
    const edge_tests = b.addSystemCommand(&.{"tests/stdlib_edges.py"});
    edge_tests.addArtifactArg(exe);
    edge_tests.has_side_effects = true;
    // Every stage and regex method given awkward input.
    const stage_tests = b.addSystemCommand(&.{"tests/stage_edges.py"});
    stage_tests.addArtifactArg(exe);
    stage_tests.has_side_effects = true;
    // The disk module (partition tables, file systems) against sgdisk, sfdisk and mkfs.
    const disk_tests = b.addSystemCommand(&.{"tests/disk_layout.py"});
    disk_tests.addArtifactArg(exe);
    disk_tests.has_side_effects = true;
    // The event log module against logs written by tests/evtx/evtxbuilder.py.
    const evtx_tests = b.addSystemCommand(&.{"tests/evtx_log.py"});
    evtx_tests.addArtifactArg(exe);
    evtx_tests.has_side_effects = true;
    const completion_files_tests = b.addSystemCommand(&.{"tests/completion_files.py"});
    completion_files_tests.addArtifactArg(exe);
    completion_files_tests.has_side_effects = true;
    const profile_d_tests = b.addSystemCommand(&.{"tests/profile_d.py"});
    profile_d_tests.addArtifactArg(exe);
    profile_d_tests.has_side_effects = true;
    const winfiles_tests = b.addSystemCommand(&.{"tests/winfiles.py"});
    winfiles_tests.addArtifactArg(exe);
    winfiles_tests.has_side_effects = true;
    const manpage_module_tests = b.addSystemCommand(&.{"tests/manpage.py"});
    manpage_module_tests.addArtifactArg(exe);
    manpage_module_tests.has_side_effects = true;
    // Every shipped module and example: clean, documented, installed, its calls real, its tests passing.
    const module_tests = b.addSystemCommand(&.{"tests/modules.py"});
    module_tests.addArtifactArg(exe);
    module_tests.has_side_effects = true;
    // The registry module against hive files (hivex reads the same ones).
    const registry_tests = b.addSystemCommand(&.{"tests/registry_hive.py"});
    registry_tests.addArtifactArg(exe);
    registry_tests.has_side_effects = true;
    // The shell part of dksh against /bin/sh, and what dksh does differently on purpose.
    const shell_tests = b.addSystemCommand(&.{"tests/shell_semantics.py"});
    shell_tests.addArtifactArg(exe);
    shell_tests.has_side_effects = true;
    // A script stopped by SIGTERM takes its running programs with it; a background job it started goes on.
    const signals_script = b.addSystemCommand(&.{"tests/signals_script.py"});
    signals_script.addArtifactArg(exe);
    signals_script.has_side_effects = true;
    // Running under the debugger changes nothing a script does.
    const debug_diff = b.addSystemCommand(&.{"tests/debug_differential.py"});
    debug_diff.addArtifactArg(exe);
    debug_diff.has_side_effects = true;
    // The parser, the language server and the debug adapter given broken input (fixed seeds).
    const fuzz_parser = b.addSystemCommand(&.{"tests/fuzz_parser.py"});
    fuzz_parser.addArtifactArg(exe);
    fuzz_parser.addArgs(&.{ "3000", "1" });
    fuzz_parser.has_side_effects = true;
    const fuzz_text_time = b.addSystemCommand(&.{"tests/fuzz_text_time.py"});
    fuzz_text_time.addArtifactArg(exe);
    fuzz_text_time.addArgs(&.{ "1500", "1" });
    fuzz_text_time.has_side_effects = true;
    // `|>`: what streams, what stops, what is refused; Ctrl-C and Ctrl-Z of a chain are in the interactive suites.
    const stage_stream = b.addSystemCommand(&.{"tests/stage_stream.py"});
    stage_stream.addArtifactArg(exe);
    stage_stream.has_side_effects = true;
    const fuzz_servers = b.addSystemCommand(&.{"tests/fuzz_servers.py"});
    fuzz_servers.addArtifactArg(exe);
    fuzz_servers.has_side_effects = true;
    // The manual pages say what the shell does: builtins, variables, options, keywords, escapes.
    const migrate_tests = b.addSystemCommand(&.{"tests/migrate.py"});
    migrate_tests.addArtifactArg(exe);
    migrate_tests.has_side_effects = true; // reads files the build does not track
    const wrappers_tests = b.addSystemCommand(&.{"tests/wrappers.py"});
    wrappers_tests.addArtifactArg(exe);
    wrappers_tests.has_side_effects = true;
    const jctl_tests = b.addSystemCommand(&.{"tests/jctl.py"});
    jctl_tests.addArtifactArg(exe);
    jctl_tests.has_side_effects = true;
    const manpage_tests = b.addSystemCommand(&.{"tests/manpages.py"});
    manpage_tests.addArtifactArg(exe);
    manpage_tests.has_side_effects = true; // reads files the build does not track
    const guide_table_tests = b.addSystemCommand(&.{"tests/guide_tables.py"});
    guide_table_tests.addArtifactArg(exe);
    guide_table_tests.has_side_effects = true;
    // `zig build manpages` writes the generated manual pages from their sources: dksh-language(7) and
    // dksh-scripting(7) from the guides (tools/mkmanuals.py), then every roff page from the Markdown ones
    // (tools/mkroff.dksh, run with the dksh just built). `release-check` and CI only check; run this after
    // a change to a guide or a page, then commit what it wrote.
    const mkmanuals = b.addSystemCommand(&.{ "python3", "tools/mkmanuals.py" });
    mkmanuals.has_side_effects = true;
    const mkroff = b.addRunArtifact(exe);
    mkroff.addArg("tools/mkroff.dksh");
    mkroff.has_side_effects = true;
    mkroff.step.dependOn(&mkmanuals.step);
    b.step("manpages", "Write the generated manual pages (docs/manpages/dksh-language.md, dksh-scripting.md and docs/man/*) from the guides").dependOn(&mkroff.step);
    // The same two generators with --check: exit 1 when a generated page differs from what its source gives, and
    // nothing else (no examples are run), so scripts/release.sh can ask this on any machine.
    const check_manuals = b.addSystemCommand(&.{ "python3", "tools/mkmanuals.py", "--check" });
    check_manuals.has_side_effects = true;
    const check_roff = b.addRunArtifact(exe);
    check_roff.addArgs(&.{ "tools/mkroff.dksh", "--check" });
    check_roff.has_side_effects = true;
    check_roff.step.dependOn(&check_manuals.step);
    b.step("manpages-check", "Fail if a generated manual page is older than its source (run zig build manpages)").dependOn(&check_roff.step);
    // The language server, as an editor would use it and worse.
    const lsp_tests = b.addSystemCommand(&.{"tests/lsp.py"});
    lsp_tests.addArtifactArg(exe);
    // The formatter: golden files, the whole corpus, the spec suite on formatted copies, the command line.
    const fmt_tests = b.addSystemCommand(&.{"tests/fmt.py"});
    fmt_tests.addArtifactArg(exe);
    fmt_tests.has_side_effects = true; // reads files the build does not track
    // Examples in the documents, the grammar, names and links.
    const doc_tests = b.addSystemCommand(&.{"tests/docs.py"});
    doc_tests.addArtifactArg(exe);
    doc_tests.has_side_effects = true; // reads documents the build does not track
    // The suites that need a pseudo-terminal: the editor, history, the pager, the full-screen programs. They wait on
    // timers, so they take several minutes. A suite for one system says so in its first lines (tests/run_interactive.py).
    const interactive_tests = b.addSystemCommand(&.{"tests/run_interactive.py"});
    interactive_tests.addArtifactArg(exe);
    interactive_tests.has_side_effects = true; // reads files the build does not track
    const interactive_step = b.step("interactive", "Run the pseudo-terminal suites (tests/interactive)");
    interactive_step.dependOn(&interactive_tests.step);
    // The drift rule: the formatter, documents, highlighting and language server know what the compiler knows.
    const toolsync_tests = b.addSystemCommand(&.{"tests/toolsync.py"});
    toolsync_tests.addArtifactArg(exe);
    toolsync_tests.has_side_effects = true; // reads files the build does not track
    // The tree-sitter grammar, generated, tested and run in Neovim (skipped where those are missing).
    const treesitter_tests = b.addSystemCommand(&.{"tests/treesitter.py"});
    treesitter_tests.has_side_effects = true;
    // The Pygments lexer, against the compiler's lists and every script and document block (skipped without Pygments 2.19).
    const pygments_tests = b.addSystemCommand(&.{"tests/pygments_lexer.py"});
    pygments_tests.has_side_effects = true;
    // Nothing dksh ships may need what Ghostty lacks.
    const ghostty_tests = b.addSystemCommand(&.{"tests/ghostty.py"});
    ghostty_tests.has_side_effects = true;
    // Tests that run ffi use the helper installed beside dksh.
    for ([_]*std.Build.Step.Run{ spec, examples, doc_tests }) |t| t.step.dependOn(b.getInstallStep());
    const spec_step = b.step("spec", "Run the golden tests, the help examples, and the document, hint, flowchart, language server, formatter and Ghostty tests");
    spec_step.dependOn(&interactive_tests.step);
    spec_step.dependOn(&ghostty_tests.step);
    spec_step.dependOn(&template_tests.step);
    spec_step.dependOn(&testing_tests.step);
    spec_step.dependOn(&glue_tests.step);
    spec_step.dependOn(&spec.step);
    spec_step.dependOn(&examples.step);
    spec_step.dependOn(&hint_tests.step);
    spec_step.dependOn(&flow_tests.step);
    spec_step.dependOn(&option_tests.step);
    spec_step.dependOn(&tracing_tests.step);
    spec_step.dependOn(&ziggy_tests.step);
    spec_step.dependOn(&debug_tests.step);
    spec_step.dependOn(&dap_tests.step);
    spec_step.dependOn(&layout_tests.step);
    spec_step.dependOn(&edge_tests.step);
    spec_step.dependOn(&stage_tests.step);
    spec_step.dependOn(&disk_tests.step);
    spec_step.dependOn(&registry_tests.step);
    spec_step.dependOn(&evtx_tests.step);
    spec_step.dependOn(&winfiles_tests.step);
    spec_step.dependOn(&manpage_module_tests.step);
    spec_step.dependOn(&profile_d_tests.step);
    spec_step.dependOn(&completion_files_tests.step);
    spec_step.dependOn(&module_tests.step);
    spec_step.dependOn(&shell_tests.step);
    spec_step.dependOn(&debug_diff.step);
    spec_step.dependOn(&fuzz_parser.step);
    spec_step.dependOn(&fuzz_servers.step);
    spec_step.dependOn(&fuzz_text_time.step);
    spec_step.dependOn(&stage_stream.step);
    spec_step.dependOn(&signals_script.step);
    spec_step.dependOn(&manpage_tests.step);
    spec_step.dependOn(&guide_table_tests.step);
    // Before a release, and on every push: the generated manual pages are current, and the examples in the
    // documents and in `help` print what they say. It checks and never writes, so that a package holds
    // what was committed.
    const release_step = b.step("release-check", "Check that the manual pages are current and the documented examples work");
    release_step.dependOn(&manpage_tests.step);
    release_step.dependOn(&doc_tests.step);
    release_step.dependOn(&examples.step);
    spec_step.dependOn(&migrate_tests.step);
    spec_step.dependOn(&jctl_tests.step);
    spec_step.dependOn(&wrappers_tests.step);
    spec_step.dependOn(&lsp_tests.step);
    spec_step.dependOn(&fmt_tests.step);
    spec_step.dependOn(&doc_tests.step);
    spec_step.dependOn(&toolsync_tests.step);
    spec_step.dependOn(&treesitter_tests.step);
    spec_step.dependOn(&pygments_tests.step);
    const cli = b.addSystemCommand(&.{"tests/cli_options.sh"});
    cli.addArtifactArg(exe);
    cli.step.dependOn(b.getInstallStep());
    b.step("cli", "Run the command-line option tests").dependOn(&cli.step);
    // The MCP server that lets a language model run dksh (tools/mcp).
    const mcp_tests = b.addSystemCommand(&.{"tools/mcp/test.py"});
    mcp_tests.addArtifactArg(exe);
    mcp_tests.has_side_effects = true;
    spec_step.dependOn(&mcp_tests.step);
    // dksh as process 1, in a PID namespace: orphans are collected, statuses are not stolen.
    const init_tests = b.addSystemCommand(&.{"tests/init_reap.sh"});
    init_tests.addArtifactArg(exe);
    spec_step.dependOn(&init_tests.step);

    // The Doom example's rules, when a Doom WAD can be found (it says "skipped" otherwise).
    const doom_tests = b.addSystemCommand(&.{"tests/doom.sh"});
    doom_tests.addArtifactArg(exe);
    spec_step.dependOn(&doom_tests.step);

    // The safety of ffi: stale pointers, crashes, a helper of another protocol. Skips what needs the helper.
    const ffi_safety = b.addSystemCommand(&.{"tests/ffi_safety.sh"});
    ffi_safety.addArtifactArg(exe);
    spec_step.dependOn(&ffi_safety.step);
    const journal_tests = b.addSystemCommand(&.{"tests/journal.sh"});
    journal_tests.addArtifactArg(exe);
    spec_step.dependOn(&journal_tests.step);

    const tests = b.addTest(.{ .root_module = mod });
    b.step("test", "Run unit tests").dependOn(&b.addRunArtifact(tests).step);
}
