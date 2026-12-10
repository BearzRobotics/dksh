; Indentation for dksh: one level inside {}, [] and () that open a block or list.
[
  (block)
  (array)
  (map)
  (parameters)
  (arguments)
  (class_declaration)
  (enum_declaration)
  (switch_expression)
  (pipe_tail)
] @indent.begin

[ "}" "]" ")" ] @indent.end
[ "}" "]" ")" ] @indent.branch

(comment) @indent.ignore
(string) @indent.auto
