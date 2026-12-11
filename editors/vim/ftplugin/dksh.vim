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

" The documentation, the examples and the standard library use one tab per level,
" shown four columns wide (`dksh fmt --indent=4` writes spaces; use `setlocal expandtab
" shiftwidth=4` in your own ftplugin after this one if you prefer them).
setlocal noexpandtab shiftwidth=0 softtabstop=0 tabstop=4

let b:undo_ftplugin = "setlocal comments< commentstring< formatoptions< suffixesadd< include< define< expandtab< shiftwidth< softtabstop< tabstop<"

let &cpo = s:cpo_save
unlet s:cpo_save
