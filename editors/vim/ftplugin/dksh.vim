" Filetype plugin for dksh.
" Maintainer: the dksh project
" License:    GPL-2.0-or-later

if exists("b:did_ftplugin")
  finish
endif
let b:did_ftplugin = 1

let s:cpo_save = &cpo
set cpo&vim

" Comments start with #. `gq` on a comment keeps the #, and a new line after a
" comment continues it.
setlocal comments=:#
setlocal commentstring=#\ %s
setlocal formatoptions-=t
setlocal formatoptions+=croql

" `gf` on import "./name" opens name.dksh
setlocal suffixesadd=.dksh
setlocal include=^\\s*import\\s\\+[\"']\\zs[^\"']*
setlocal define=^\\s*\\%(pub\\s\\+\\)\\?\\%(fn\\|var\\|const\\|class\\|enum\\)\\s\\+

" The documentation, the examples and the standard library use four spaces.
setlocal expandtab shiftwidth=4 softtabstop=4

let b:undo_ftplugin = "setlocal comments< commentstring< formatoptions< suffixesadd< include< define< expandtab< shiftwidth< softtabstop<"

let &cpo = s:cpo_save
unlet s:cpo_save
