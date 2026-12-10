// External scanner for tree-sitter-dksh: the newline that ends a statement.
// SPDX-License-Identifier: GPL-2.0-or-later
//
// A newline ends a statement only where the grammar accepts a terminator, and
// not when the next non-blank line goes on with `|>` (a value pipe continued on
// the next line). Everywhere else (inside brackets, after `&&`, `||`, `|`, `,`)
// the grammar does not ask for one and the newline is plain whitespace.

#include "tree_sitter/parser.h"

enum TokenType { NEWLINE };

void *tree_sitter_dksh_external_scanner_create(void) { return NULL; }
void tree_sitter_dksh_external_scanner_destroy(void *payload) { (void)payload; }
unsigned tree_sitter_dksh_external_scanner_serialize(void *payload, char *buffer) {
  (void)payload;
  (void)buffer;
  return 0;
}
void tree_sitter_dksh_external_scanner_deserialize(void *payload, const char *buffer, unsigned length) {
  (void)payload;
  (void)buffer;
  (void)length;
}

bool tree_sitter_dksh_external_scanner_scan(void *payload, TSLexer *lexer, const bool *valid_symbols) {
  (void)payload;
  if (!valid_symbols[NEWLINE]) return false;

  while (lexer->lookahead == ' ' || lexer->lookahead == '\t' || lexer->lookahead == '\r') lexer->advance(lexer, true);
  if (lexer->lookahead != '\n') return false;
  lexer->advance(lexer, false);
  lexer->mark_end(lexer);
  lexer->result_symbol = NEWLINE;

  // Look ahead over blank lines and comment lines for a `|>`.
  for (;;) {
    while (lexer->lookahead == ' ' || lexer->lookahead == '\t' || lexer->lookahead == '\r' || lexer->lookahead == '\n') lexer->advance(lexer, true);
    if (lexer->lookahead == '#') {
      while (lexer->lookahead != '\n' && !lexer->eof(lexer)) lexer->advance(lexer, true);
      continue;
    }
    break;
  }
  if (lexer->lookahead == '|') {
    lexer->advance(lexer, true);
    if (lexer->lookahead == '>') return false; // the pipe goes on: not the end of the statement
    return true;
  }
  // `else`, `catch` and `finally` may start the next line: the statement goes on
  static const char *const words[] = {"else", "catch", "finally"};
  for (unsigned w = 0; w < 3; w++) {
    const char *word = words[w];
    unsigned i = 0;
    // each candidate is tried from the same place; the lexer cannot rewind, so match the first letter only
    if (lexer->lookahead != (int32_t)word[0]) continue;
    while (word[i] != 0 && lexer->lookahead == (int32_t)word[i]) {
      lexer->advance(lexer, true);
      i++;
    }
    if (word[i] == 0) {
      int32_t c = lexer->lookahead;
      if (!((c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z') || (c >= '0' && c <= '9') || c == '_')) return false;
    }
    return true;
  }
  return true;
}
