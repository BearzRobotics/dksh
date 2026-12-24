// SPDX-License-Identifier: GPL-2.0-or-later
//! Syntax tree. Every node carries a `Span` so errors can point at source.

const std = @import("std");

/// Byte range inside one loaded source file (`file` indexes `source.files`).
pub const Span = struct {
    file: u16 = 0,
    start: u32 = 0,
    end: u32 = 0,

    pub fn join(a: Span, b: Span) Span {
        return .{ .file = a.file, .start = a.start, .end = @max(a.end, b.end) };
    }
};

// ---------------------------------------------------------------- expressions

pub const BinOp = enum { add, sub, mul, div, mod, lt, le, gt, ge, eq, ne, match, nomatch, in, and_, or_, bit_and, bit_or, bit_xor, shl, shr, orelse_ };
pub const UnOp = enum { not, neg, bit_not };

/// The `spec` of `${value:spec}`: printf's flags, width, precision and type.
pub const Format = struct {
    minus: bool = false,
    plus: bool = false,
    space: bool = false,
    alt: bool = false,
    zero: bool = false,
    width: usize = 0,
    prec: ?usize = null,
    /// The type letter, or 0 when the value's type settles it.
    conv: u8 = 0,
    text: []const u8 = "",
};

/// A pointer holds this, to keep every expression node small.
pub const Formatted = struct { value: *Expr, format: Format };

pub const StrPart = union(enum) {
    lit: []const u8,
    expr: *Expr,
};

pub const MapEntry = struct { key: *Expr, value: *Expr };

pub const Expr = struct {
    span: Span,
    kind: Kind,

    pub const Kind = union(enum) {
        null_,
        bool_: bool,
        int: i64,
        float: f64,
        str: []const StrPart,
        ident: []const u8,
        array: []const *Expr,
        map: []const MapEntry,
        unary: struct { op: UnOp, e: *Expr },
        binary: struct { op: BinOp, l: *Expr, r: *Expr },
        ternary: struct { c: *Expr, a: *Expr, b: *Expr },
        call: struct { callee: *Expr, args: []const *Expr },
        /// `name: value` in the arguments of a call.
        named: struct { name: []const u8, value: *Expr },
        index: struct { obj: *Expr, idx: *Expr },
        /// `obj[lo..hi]`, `obj[lo..]` or `obj[..hi]`: a copy of that part.
        slice: struct { obj: *Expr, lo: ?*Expr, hi: ?*Expr },
        member: struct { obj: *Expr, name: []const u8 },
        fn_: *FnDecl,
        /// `$(cmd)` (lines=false) or `@(cmd)` (lines=true).
        cmd_sub: struct { list: *CommandList, lines: bool },
        /// `status(cmd)`.
        status: *CommandList,
        /// `status()`: the status of the last command.
        last_status: void,
        /// `capture(cmd)`.
        capture: *CommandList,
        switch_: *Switch,
        /// `${value:spec}` inside a string or a word.
        formatted: *const Formatted,
        /// `subshell { }` used for the value it returns.
        subshell: []const Stmt,
        /// `$name` or `$name.field` at the start of a `|>` chain.
        shell_var: struct { name: []const u8, fields: []const []const u8 },
        /// A command as the source of a chain; with `input`, `|> command ...`.
        source: struct { list: *CommandList, input: ?*Expr },
        /// `input |> name`: a function of that name, else the program.
        pipe_name: struct { name: []const u8, source: *Expr },
        /// `input |> name(args)` where `name` is a stage.
        stage: struct { input: *Expr, name: []const u8, args: []const *Expr },
        /// `$(... |> ...)`: the chain's result, a sequence read to the end.
        collected: *Expr,
    };
};

/// One thing a `switch` arm matches.
pub const Pattern = struct {
    span: Span,
    kind: union(enum) {
        /// `.name`: a member of the enum being switched on.
        dot: []const u8,
        value: *Expr,
        /// `lo..hi`, end not included.
        range: struct { lo: *Expr, hi: *Expr },
    },
};

pub const ArmBody = union(enum) { expr: *Expr, block: []const Stmt };

pub const Arm = struct { span: Span, patterns: []const Pattern, body: ArmBody };

pub const Switch = struct {
    span: Span,
    subject: *Expr,
    arms: []const Arm,
    else_: ?ArmBody,
};

// ------------------------------------------------------------------- commands

pub const WordPart = union(enum) {
    /// Literal text. `quoted` text is never globbed.
    text: struct { s: []const u8, quoted: bool },
    /// `$name` or `$name.field...` in command mode.
    var_: struct { name: []const u8, fields: []const []const u8 },
    /// `${expr}` / interpolation inside quotes.
    expr: *Expr,
    /// `$(cmd)` or `@(cmd)` (lines splice into several arguments).
    cmd_sub: struct { list: *CommandList, lines: bool },
    /// `@name` splice of an array.
    splice: *Expr,
    /// `~` or `~user`.
    tilde: []const u8,
};

pub const Word = struct {
    span: Span,
    parts: []const WordPart,
};

pub const RedirKind = enum { out, append, in, err, err_append, both, both_append, err_to_out, here_string };

pub const Redirect = struct {
    kind: RedirKind,
    target: ?Word,
    span: Span,
};

/// `NAME=value` before a command: set for that command only.
pub const Assign = struct { name: []const u8, value: Word };

pub const Command = struct {
    span: Span,
    words: []const Word,
    redirs: []const Redirect,
    assigns: []const Assign = &.{},
};

pub const Pipeline = struct {
    span: Span,
    cmds: []const Command,
    /// `! cmd`: success and failure swap, and the result never raises.
    negate: bool = false,
};

/// One part after `&&` or `||`: a pipeline, or (`stmt` set, `p` empty) a call of
/// a function, `break`, `continue` or `return`.
pub const Chain = struct { and_: bool, p: Pipeline, stmt: ?*const Stmt = null };

pub const CommandList = struct {
    span: Span,
    first: Pipeline,
    rest: []const Chain,
    background: bool,
    /// A whole statement of a line typed at the prompt.
    at_prompt: bool = false,
};

// ----------------------------------------------------------------- statements

/// `rest` is `...name`, always last: an array of the remaining arguments.
/// What a parameter may be declared to hold: `port: int`.
pub const ParamType = enum {
    string,
    int,
    float,
    bool,

    pub fn word(t: ParamType) []const u8 {
        return switch (t) {
            .string => "a string",
            .int => "an int",
            .float => "a float",
            .bool => "a bool",
        };
    }
};

/// A parameter. A `flag` is declared `--dry-run` or `-v`: it is given by name,
/// as `--dry-run` or `--port 22` after a command, or `dryRun: true` in a call.
/// A flag with no default is a switch: false unless given.
pub const Param = struct {
    name: []const u8,
    default: ?*Expr,
    rest: bool = false,
    flag: bool = false,
    ty: ?ParamType = null,
    /// The comment after it on the same line.
    doc: []const u8 = "",
};

pub const FnDecl = struct {
    span: Span,
    name: []const u8,
    params: []const Param,
    /// The comment lines directly above it.
    doc: []const u8 = "",
    body: []const Stmt,
    /// The body has a `yield`: calling it gives a sequence.
    is_producer: bool = false,
    /// For the function a `.field` argument makes: the fields it reads.
    item_fields: []const []const u8 = &.{},
    /// The same with what follows, `a.b`.
    item_paths: []const []const u8 = &.{},
};

/// A field of a class (`var n = 0`) or of a struct (`n: int = 0`). A struct field
/// has a type: `ty` for string, int, float and bool, `ty_name` for a struct or an
/// enum. `has_init` is false for a struct field that must be given.
pub const FieldDecl = struct {
    name: []const u8,
    init: *Expr,
    span: Span,
    ty: ?ParamType = null,
    ty_name: []const u8 = "",
    has_init: bool = true,
};

pub const ClassDecl = struct {
    span: Span,
    name: []const u8,
    parent: ?[]const u8,
    fields: []const FieldDecl,
    methods: []const *FnDecl,
    /// `struct`: a value that is copied, with typed fields and no parent.
    is_struct: bool = false,
};

/// `catch (name)` or `catch (name: Type)`.
pub const Catch = struct { span: Span, name: []const u8, type: ?*Expr, body: []const Stmt };

pub const EnumDecl = struct { span: Span, name: []const u8, members: []const []const u8 };

pub const Cond = union(enum) {
    expr: *Expr,
    cmd: *CommandList,
};

pub const AssignOp = enum { set, add, sub, mul, div, mod, inc, dec, bit_and, bit_or, bit_xor, shl, shr };

pub const Stmt = struct {
    span: Span,
    kind: Kind,
    /// A top-level declaration that importers can see.
    is_pub: bool = false,

    pub const Kind = union(enum) {
        var_decl: struct { name: []const u8, is_const: bool, init: *Expr },
        /// `var [a, b] = list`; `_` skips an item.
        unpack: struct { names: []const []const u8, is_const: bool, init: *Expr },
        assign: struct { target: *Expr, op: AssignOp, value: ?*Expr },
        if_: struct { cond: Cond, then: []const Stmt, else_: ?[]const Stmt },
        while_: struct { cond: Cond, body: []const Stmt, label: ?[]const u8 = null },
        /// `to` is set for `for (i in a..b)`; `iter` is then the start.
        for_in: struct { name: []const u8, iter: *Expr, to: ?*Expr = null, body: []const Stmt, label: ?[]const u8 = null },
        for_c: struct { init: ?*const Stmt, cond: ?*Expr, step: ?*const Stmt, body: []const Stmt, label: ?[]const u8 = null },
        fn_decl: *FnDecl,
        class_decl: *ClassDecl,
        enum_decl: *EnumDecl,
        return_: ?*Expr,
        yield_: *Expr,
        /// The label of the loop to leave or continue; null is the nearest.
        break_: ?[]const u8,
        continue_: ?[]const u8,
        /// Runs when the enclosing block is left.
        defer_: []const Stmt,
        try_: struct { body: []const Stmt, catches: []const Catch, finally_: ?[]const Stmt },
        subshell: []const Stmt,
        /// `test "name" { }`: run only by `dksh --test`.
        test_: struct { name: []const u8, body: []const Stmt },
        import: struct { path: []const u8, alias: []const u8 },
        expr: *Expr,
        command: *CommandList,
        /// A `|>` chain as a statement: its result is written out.
        show: struct { e: *Expr, redirs: []const Redirect },
        block: []const Stmt,
    };
};
