; Regular expressions written as strings after `=~` and in `regex(...)` are
; regex; comments may hold TODO markers.
((comment) @injection.content
  (#set! injection.language "comment"))

((call_expression
  function: (identifier) @_f
  (arguments . (string (string_content_single) @injection.content)))
  (#eq? @_f "regex")
  (#set! injection.language "regex"))
