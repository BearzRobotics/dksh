; Scopes and definitions, for nvim-treesitter's local highlighting and rename.
[
  (source_file)
  (block)
  (function_expression)
  (arrow_function)
  (class_declaration)
] @local.scope

(variable_declaration name: (identifier) @local.definition.var)
(unpack_declaration (identifier) @local.definition.var)
(function_declaration name: (identifier) @local.definition.function)
(parameter (identifier) @local.definition.parameter)
(rest_parameter (identifier) @local.definition.parameter)
(catch_clause (identifier) @local.definition.var)
(for_statement (identifier) @local.definition.var)
(class_declaration name: (type_identifier) @local.definition.type)
(enum_declaration name: (type_identifier) @local.definition.type)
(import_statement (identifier) @local.definition.import)

(identifier) @local.reference
