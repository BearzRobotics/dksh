" Indent file for dksh: brace blocks, brackets and backslash continuations.
" Maintainer: the dksh project
" License:    GPL-2.0-or-later

if exists("b:did_indent")
  finish
endif
let b:did_indent = 1

setlocal indentexpr=GetDkshIndent()
setlocal indentkeys=0{,0},0),0],!^F,o,O
let b:undo_indent = "setlocal indentexpr< indentkeys<"

if exists("*GetDkshIndent")
  finish
endif

let s:cpo_save = &cpo
set cpo&vim

" The line with strings and the comment taken out, so a bracket inside either
" does not count.
function! s:Bare(lnum) abort
  let l = getline(a:lnum)
  let l = substitute(l, '"\%(\\.\|[^"\\]\)*"', '""', 'g')
  let l = substitute(l, "'[^']*'", "''", 'g')
  let l = substitute(l, '\%(^\|\s\)#.*$', '', '')
  return l
endfunction

" How many more brackets the line opens than it closes.
function! s:Net(line) abort
  " the closers at the start end blocks that began before; the line's own
  " indent was set for them
  let line = substitute(a:line, '^\s*[})\]]\+', '', '')
  let opens = len(substitute(line, '[^{(\[]', '', 'g'))
  let closes = len(substitute(line, '[^})\]]', '', 'g'))
  return opens - closes
endfunction

" The first line of the statement that the line at lnum continues with `\`.
function! s:Start(lnum) abort
  let n = a:lnum
  while n > 1 && getline(n - 1) =~# '\\$'
    let n -= 1
  endwhile
  return n
endfunction

function! GetDkshIndent() abort
  let lnum = prevnonblank(v:lnum - 1)
  if lnum == 0
    return 0
  endif
  " inside a multi-line string: leave the text alone
  if synIDattr(synID(v:lnum, 1, 1), 'name') =~# 'dkshString'
    return -1
  endif
  let sw = shiftwidth()
  let prev = s:Bare(lnum)
  let first = s:Start(lnum)
  if getline(lnum) =~# '\\$'
    " the line before goes on in this one: one step in from where it began
    let ind = indent(first) + sw
  else
    " a statement that took several lines ends where it began
    let ind = indent(first)
    if s:Net(prev) > 0
      let ind += sw
    endif
  endif
  if s:Bare(v:lnum) =~# '^\s*[})\]]'
    let ind -= sw
  endif
  return ind < 0 ? 0 : ind
endfunction

let &cpo = s:cpo_save
unlet s:cpo_save
