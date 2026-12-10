" Filetype detection for dksh: *.dksh files, and scripts whose first line names
" dksh (#!/usr/bin/dksh, #!/usr/bin/env dksh, #!/usr/bin/env -S dksh ...). The
" first line decides, so it also overrides Vim's guess for a file with no
" extension.
autocmd BufNewFile,BufRead *.dksh setfiletype dksh
autocmd BufNewFile,BufRead * if getline(1) =~# '^#!\s*\%(\S*/\)\?\%(env\s\+\%(-\S\+\s\+\)*\)\?dksh\>' | set filetype=dksh | endif
