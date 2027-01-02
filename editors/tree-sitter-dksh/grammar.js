// Tree-sitter grammar for dksh (https://github.com/BearzRobotics/dksh).
// SPDX-License-Identifier: GPL-2.0-or-later
//
// Written from docs/grammar.ebnf, which is the source of truth. dksh has two
// modes (command and expression); the parser knows which names are declared,
// a tree-sitter grammar cannot. So a line is read as:
//   - a statement starting with a keyword,
//   - an assignment when it starts with `name =`, `name +=`, `name++` ...,
//   - a call when a name is followed at once by `(`,
//   - otherwise a command: words, redirections, pipes, `&&`, `||`, `&`.
// This is exact for highlighting, folding and indenting; it is not a checker.
// `dksh -n` and `dksh --lsp` are the checkers.

const PREC = {
  ternary: 1,
  or: 2,
  and: 3,
  equal: 4,
  compare: 5,
  bitor: 6,
  shift: 7,
  add: 8,
  mul: 9,
  unary: 10,
  postfix: 11,
};

const ASSIGN_OPS = ['=', '+=', '-=', '*=', '/=', '%=', '&=', '|=', '^=', '<<=', '>>='];

module.exports = grammar({
  name: 'dksh',

  extras: $ => [/[ \t\r\n]/, /\\\r?\n/, $.comment],

  externals: $ => [$._newline],

  supertypes: $ => [$._statement, $._expression],

  conflicts: $ => [
    [$._command_rest],
    [$.assign_word],
    [$.loop_label,$.map_entry],
    [$._terminator,$.map],
    [$.lvalue,$._postfix],
    [$.lvalue,$.call_statement,$._primary],
    [$.stage,$._primary],
    [$.pattern,$.field_ref],
    [$.variable_expansion],
    [$.test_block,$._keyword_word],
    [$._primary,$.arrow_function],
    [$.stage,$._postfix],
    [$.stage],
    [$.for_statement,$._primary],
    [$.variable_expansion,$._triple_string],
    [$.variable_expansion,$._double_string],
    [$.line_splice],
    [$.parameter,$._primary],
    [$.call_statement],
    [$.map, $.block],
    [$.lvalue, $._primary],
  ],

  rules: {
    source_file: $ => repeat(choice($._statement, $._terminator)),

    _terminator: $ => choice($._newline, ';'),
    _index_open: _ => token.immediate(prec(2, '[')),
    glob: _ => token(/\[[^\]\s]+\][^\s"'$|&;<>(){}\[\]]*/),

    comment: _ => token(seq('#', /[^\n]*/)),

    // ------------------------------------------------------------ statements
    _statement: $ => choice(
      $.pub_declaration,
      $.variable_declaration,
      $.unpack_declaration,
      $.assignment,
      $.if_statement,
      $.while_statement,
      $.for_statement,
      $.labeled_loop,
      $.function_declaration,
      $.class_declaration,
      $.struct_declaration,
      $.enum_declaration,
      $.switch_statement,
      $.return_statement,
      $.yield_statement,
      $.break_statement,
      $.continue_statement,
      $.try_statement,
      $.defer_statement,
      $.subshell_statement,
      $.import_statement,
      $.test_block,
      $.chain_statement,
      $.call_statement,
      $.command_list,
    ),

    block: $ => seq('{', repeat(choice($._statement, $._terminator)), '}'),

    pub_declaration: $ => seq('pub', choice($.variable_declaration, $.function_declaration, $.class_declaration, $.struct_declaration, $.enum_declaration)),

    variable_declaration: $ => seq(choice('var', 'const'), field('name', $.identifier), '=', field('value', $._expression_or_pipe)),

    unpack_declaration: $ => seq(choice('var', 'const'), '[', commaSep1($.identifier), ']', '=', field('value', $._expression_or_pipe)),

    assignment: $ => choice(
      seq($.lvalue, alias(choice(...ASSIGN_OPS), $.assignment_operator), field('value', $._expression_or_pipe)),
      seq($.lvalue, alias(choice('++', '--'), $.assignment_operator)),
    ),

    lvalue: $ => seq(choice($.identifier, $.call_expression), repeat(choice($.property, seq($._index_open, $._expression, ']')))),

    if_statement: $ => seq(
      'if', field('condition', $.condition), field('consequence', $.block),
      repeat(seq('else', 'if', field('condition', $.condition), $.block)),
      optional(seq('else', $.block)),
    ),

    condition: $ => choice(seq('(', $._expression_or_pipe, ')'), $.command_list),

    while_statement: $ => seq('while', field('condition', $.condition), $.block),

    for_statement: $ => seq(
      'for', '(',
      choice(
        seq($.identifier, 'in', $._expression_or_pipe, optional(seq('..', $._expression))),
        seq(optional(choice($.variable_declaration, $.assignment, $._expression)), ';', optional($._expression), ';', optional(choice($.assignment, $._expression))),
      ),
      ')', $.block,
    ),

    labeled_loop: $ => seq($.loop_label, ':', choice($.while_statement, $.for_statement)),
    loop_label: $ => $.identifier,

    function_declaration: $ => seq('fn', field('name', choice($.identifier, $.subcommand_name)), $.parameters, $.block),

    subcommand_name: _ => /"[A-Za-z0-9_-]+( [A-Za-z0-9_-]+){1,2}"/,

    parameters: $ => seq('(', optional(list($, choice($.parameter, $.rest_parameter))), ')'),
    parameter: $ => seq(
      choice($.identifier, $.flag),
      optional(seq(':', alias(choice('string', 'int', 'float', 'bool'), $.type_name))),
      optional(seq('=', $._expression)),
    ),
    // --dry-run, -v
    flag: _ => token(seq('-', choice(/[a-zA-Z]/, seq('-', /[a-z][a-z0-9]*(-[a-z][a-z0-9]*)*/)))),
    rest_parameter: $ => seq('...', $.identifier),

    class_declaration: $ => seq(
      'class', field('name', $.type_identifier), optional(seq('extends', $.type_identifier)),
      '{', repeat(choice($.field_declaration, $.function_declaration, $._terminator)), '}',
    ),
    field_declaration: $ => seq('var', $.identifier, '=', $._expression),

    struct_declaration: $ => seq(
      'struct', field('name', $.type_identifier),
      '{', repeat(choice($.struct_field, $.function_declaration, $._terminator)), '}',
    ),
    struct_field: $ => seq($.identifier, ':', $.type_identifier, optional(seq('=', $._expression))),
    type_identifier: $ => $.identifier,

    enum_declaration: $ => seq('enum', field('name', $.type_identifier), '{', repeat(choice($.enum_member, ',', $._terminator)), '}'),
    enum_member: $ => $.identifier,

    switch_statement: $ => seq('switch', '(', $._expression, ')', '{', repeat(choice($.switch_arm, ',', $._terminator)), '}'),
    switch_expression: $ => seq('switch', '(', $._expression, ')', '{', repeat(choice($.switch_arm, ',', $._terminator)), '}'),
    switch_arm: $ => seq(
      choice(seq($.pattern, repeat(seq(',', $.pattern))), 'else'),
      '=>', choice($.block, $._expression),
    ),
    pattern: $ => choice(seq('.', $.identifier), seq($._expression, optional(seq('..', $._expression)))),

    return_statement: $ => prec.right(seq('return', optional($._expression_or_pipe))),
    yield_statement: $ => seq('yield', $._expression_or_pipe),
    break_statement: $ => seq('break', optional(seq(':', $.identifier))),
    continue_statement: $ => seq('continue', optional(seq(':', $.identifier))),

    try_statement: $ => seq('try', $.block, repeat($.catch_clause), optional(seq('finally', $.block))),
    catch_clause: $ => seq('catch', '(', $.identifier, optional(seq(':', $._expression)), ')', $.block),

    defer_statement: $ => seq('defer', choice($.block, $.assignment, $.call_statement, $.command_list)),
    subshell_statement: $ => seq('subshell', $.block),
    import_statement: $ => seq('import', $.string, 'as', $.identifier),
    test_block: $ => seq('test', $.string, $.block),

    // ------------------------------------------------------------ calls and chains
    call_statement: $ => seq($.call_expression, repeat($._postfix)),

    chain_statement: $ => prec.right(seq(
      choice($.variable_expansion, $.call_expression, $.pipeline),
      repeat1($.pipe_tail),
      repeat(seq(choice('>', '>>'), $.word)),
    )),

    pipe_tail: $ => seq('|>', $.stage),

    stage: $ => choice(
      seq('command', $.pipeline),
      seq($.call_expression, repeat($._postfix)),
      $.parenthesized_expression,
      seq($.stage_name, optional(seq('(', optional($.arguments), ')')), repeat($._postfix)),
      $.pipeline,
    ),

    // ------------------------------------------------------------ commands
    command_list: $ => prec.right(seq(
      $.pipeline,
      repeat(seq(choice('&&', '||'), choice($.pipeline, $.call_expression, $.jump))),
      optional('&'),
    )),
    jump: $ => choice($.break_statement, $.continue_statement, $.return_statement),

    pipeline: $ => seq(optional('!'), $.command, repeat(seq('|', $.command))),

    command: $ => prec.right(choice(
      seq(repeat1($.assign_word), optional($._command_rest)),
      $._command_rest,
    )),
    _command_rest: $ => seq(
      choice(
        seq($.command_name, repeat(choice($._argument, $.redirect))),
        $.redirect,
      ),
      repeat(choice($._argument, $.redirect)),
    ),

    // Statements need no separator here, so `sh --ex continue` would end the command at `continue`:
    // after a command, on its line, the words that start a statement are arguments.
    _argument: $ => choice($.word, alias($._keyword_argument, $.word), alias($._punctuation, $.word)),
    // `ls .`, `echo [`: a mark that stands alone as an argument
    _punctuation: $ => alias(choice('.', ',', '[', ']'), $.bare_text),
    _keyword_argument: $ => alias(choice(
      'break', 'class', 'const', 'continue', 'defer', 'enum', 'fn', 'for', 'if', 'import', 'pub', 'return',
      'struct', 'subshell', 'switch', 'try', 'var', 'while', 'yield',
    ), $.bare_text),
    command_name: $ => choice($.identifier, $.bare_text, $.string, $._keyword_word, prec(-1, $.variable_expansion)),
    // `NAME=value` before a command (or alone): set for that command only
    assign_word: $ => choice(seq($.assign_name, prec.dynamic(2, $.word)), $.assign_name),
    assign_name: _ => token(prec(2, /[A-Za-z_][A-Za-z0-9_]*=/)),

    redirect: $ => choice(
      '2>&1',
      seq(choice('>', '>>', '<', '2>', '2>>', '&>', '&>>', '<<<'), $.word),
    ),

    word: $ => $._word_part,
    _keyword_word: $ => alias(choice('true', 'false', 'null', 'test', 'status', '..', '...', $.number), $.bare_text),
    _word_part: $ => choice(
      $.identifier,
      $._keyword_word,
      $.bare_text,
      alias($.glob, $.bare_text),
      alias($.dotted_text, $.bare_text),
      alias($.brace_text, $.bare_text),
      $.string,
      $.variable_expansion,
      $.command_substitution,
      $.line_splice,
      $.home,
    ),

    bare_text: _ => token(choice(
      /[A-Za-z0-9_]+[^\s"'$|&;<>(){}\[\]A-Za-z0-9_.+][^\s"'$|&;<>(){}\[\]]*/,
      prec(1, /[^\s"'$|&;<>(){}\[\]#@~,:A-Za-z0-9_][^\s"'$|&;<>(){}\[\]]*/),
    )),
    // a word with a dot after a name (file.txt): only as an argument, where `a.b` cannot be a member
    dotted_text: _ => token(/[A-Za-z0-9_]+\.[^\s"'$|&;<>(){}\[\]]*/),
    // `{}` or `{a,b}c` as an argument: braces that a space or a newline would make a map or a block
    brace_text: _ => token(/\{([^\s{}"'$;|&()]*,[^\s{}"'$;|&()]*)?\}[^\s"'$|&;<>(){}\[\]]*/),
    home: _ => token(seq('~', optional(/[A-Za-z_][\w-]*/))),
    line_splice: $ => choice(seq('@(', $.command_list, ')'), seq('@', $.identifier, repeat(seq('.', $.identifier)))),

    command_substitution: $ => seq('$(', choice($.command_list, seq(choice($.variable_expansion, $.pipeline), repeat1($.pipe_tail))), ')'),
    variable_expansion: $ => choice(
      seq('$', $.identifier, repeat(seq('.', $.identifier))),
      $.interpolation,
    ),

    // ------------------------------------------------------------ expressions
    _expression_or_pipe: $ => choice($._expression, seq($._expression, repeat1($.pipe_tail))),

    _expression: $ => choice(
      $.ternary_expression,
      $.binary_expression,
      $.unary_expression,
      $._primary,
    ),

    ternary_expression: $ => prec.right(PREC.ternary, seq($._expression, '?', $._expression, ':', $._expression)),

    binary_expression: $ => choice(
      ...[
        [PREC.or, '||'],
        [PREC.and, '&&'],
        [PREC.equal, choice('==', '!=', '=~', '!~')],
        [PREC.compare, choice('<', '<=', '>', '>=', 'in')],
        [PREC.bitor, choice('|', '&', '^', 'orelse')],
        [PREC.shift, choice('<<', '>>')],
        [PREC.add, choice('+', '-')],
        [PREC.mul, choice('*', '/', '%')],
      ].map(([p, op]) => prec.left(p, seq($._expression, field('operator', op), $._expression))),
    ),

    unary_expression: $ => prec(PREC.unary, seq(choice('!', '-', '~'), $._expression)),

    _primary: $ => choice(
      $.number,
      $.string,
      $.identifier,
      $.boolean,
      $.null,
      $.array,
      $.map,
      $.parenthesized_expression,
      $.function_expression,
      $.arrow_function,
      $.switch_expression,
      $.command_substitution,
      $.line_splice,
      $.status_expression,
      $.call_expression,
      $.member_expression,
      $.index_expression,
      $.slice_expression,
      $.subshell_expression,
      $.field_ref,
    ),

    // `.name` right after a value: a member (a space before it would make it a word such as `.hidden`)
    property: _ => token.immediate(prec(2, /\.[A-Za-z_][A-Za-z0-9_]*/)),

    field_ref: $ => seq('.', $.identifier),

    parenthesized_expression: $ => seq('(', $._expression_or_pipe, ')'),

    _postfix: $ => choice(
      seq('(', optional($.arguments), ')'),
      seq($._index_open, $._expression, ']'),
      $.property,
    ),

    call_expression: $ => prec(PREC.postfix, seq(
      field('function', choice($.identifier, $.member_expression, $.index_expression, $.call_expression, $.parenthesized_expression)),
      token.immediate('('),
      optional($.arguments),
      ')',
    )),
    arguments: $ => list($, choice($.named_argument, $._expression_or_pipe)),
    named_argument: $ => seq(field('name', $.identifier), ':', $._expression),

    member_expression: $ => prec(PREC.postfix, seq(field('object', $._primary), field('property', $.property))),
    index_expression: $ => prec(PREC.postfix, seq(field('object', $._primary), $._index_open, $._expression, ']')),
    slice_expression: $ => prec(PREC.postfix, seq(field('object', $._primary), $._index_open, choice(seq($._expression, '..', optional($._expression)), seq('..', $._expression)), ']')),

    status_expression: $ => seq(choice('status', 'capture'), token.immediate('('), optional($.command_list), ')'),
    subshell_expression: $ => seq('subshell', $.block),

    function_expression: $ => seq('fn', $.parameters, $.block),
    arrow_function: $ => seq(choice($.identifier, $.parameters), '=>', choice($.block, $._expression)),

    array: $ => seq('[', optional(list($, $._expression_or_pipe)), ']'),
    map: $ => seq('{', repeat($._newline), optional(list($, $.map_entry)), '}'),
    map_entry: $ => seq(field('key', choice($.identifier, $.string, $.number, $.parenthesized_expression, $.member_expression)), ':', field('value', $._expression)),

    // ------------------------------------------------------------ literals
    identifier: _ => /[A-Za-z_][A-Za-z0-9_]*/,

    number: _ => token(choice(
      /0[xX][0-9a-fA-F_]+/,
      /0[oO][0-7_]+/,
      /0[bB][01_]+/,
      /[0-9][0-9_]*\.[0-9][0-9_]*([eE][+-]?[0-9]+)?/,
      /[0-9][0-9_]*[eE][+-]?[0-9]+/,
      /[0-9][0-9_]*/,
    )),

    boolean: _ => choice('true', 'false'),
    null: _ => 'null',


    string: $ => choice($._triple_string, $._double_string, $._single_string),
    _single_string: $ => seq("'", optional($.string_content_single), "'"),
    string_content_single: _ => token.immediate(prec(1, /[^']+/)),
    _double_string: $ => seq('"', repeat(choice($.string_content, $.escape_sequence, $.interpolation, $.variable_expansion, $.command_substitution)), choice('"', $._dollar_quote)),
    _triple_string: $ => seq('"""', repeat(choice($.string_content_triple, $.escape_sequence, $.interpolation, $.variable_expansion, $.command_substitution)), '"""'),
    // a `$` right before the closing quote, as in '"^a$"', is text: it and the quote are one token, which
    // is longer than the `$` of `$name` and so wins only there
    _dollar_quote: _ => token.immediate('$"'),
    string_content: _ => token.immediate(prec(1, /([^"\\$]|\$[^A-Za-z_({"\\])+/)),
    string_content_triple: _ => token.immediate(prec(1, /([^"\\$]|"[^"]|""[^"])+/)),
    escape_sequence: _ => token.immediate(choice(
      /\\[ntre\\"$]/,
      /\\0[0-7]{0,3}/,
      /\\u\{[0-9a-fA-F]+\}/,
      /\\x[0-9a-fA-F]{2}/,
      /\\\r?\n/,
    )),
    interpolation: $ => seq('${', $._expression_or_pipe, optional(seq(':', alias($.format_spec, $.format))), '}'),
    format_spec: _ => token.immediate(prec(3, /[-+ #0]+([0-9]+(\.[0-9]*)?|\.[0-9]*)?[diuxXobfFeEgGacs]?|([0-9]+(\.[0-9]*)?|\.[0-9]+)[diuxXobfFeEgGacs]?|\.[0-9]*[diuxXobfFeEgGacs]|[diuxXobfFeEgGacs]/)),

    stage_name: _ => choice(
      'where', 'first', 'last', 'skip', 'uniq', 'any', 'all', 'compact', 'select', 'reject',
      'get', 'columns', 'sortBy', 'groupBy', 'reverse', 'map', 'each', 'insert', 'update',
      'rename', 'default', 'flatten', 'enumerate', 'append', 'prepend', 'merge', 'zip',
      'count', 'measure', 'reduce', 'schema', 'tap', 'from', 'to', 'lines', 'table', 'list',
      'drop', 'takeWhile', 'skipWhile', 'chunks', 'window', 'upsert', 'transpose', 'join',
      'items', 'find', 'union', 'intersect', 'except',
    ),
  },
});

function list($, item) {
  return seq(item, repeat(seq(',', item)), optional(','));
}

function commaSep1(rule) {
  return seq(rule, repeat(seq(',', rule)));
}
