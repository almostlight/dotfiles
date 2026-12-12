" Vim color scheme: Navy Gold (light) — navy-and-gold palette

set background=light
hi clear
if exists("syntax_on")
  syntax reset
endif

let g:colors_name = "navy-gold-light"

" Palette (light)
" #F9F9F9  white — main background
" #EFEFEF  panel background
" #E4E9F2  line highlight
" #111F3C  navy — text
" #707272  gray — comments
" #4A5A78  steel blue (darkened) — types
" #A87E1A  gold (darkened) — keywords
" #C99A2E  light gold (darkened) — strings, cursor
" #B03A2E  red — errors
" #C06A1E  orange — warnings, boolean constants
" #4E7A3A  green — strings, additions, properties
" #2E7A70  teal — functions
" #6B5A9E  purple — tags
" #A0507A  magenta — numbers

hi Normal       ctermfg=234 ctermbg=255 guifg=#111F3C guibg=#F9F9F9 gui=NONE
hi Cursor       ctermfg=255 ctermbg=94  guifg=#F9F9F9 guibg=#A87E1A gui=NONE
hi CursorLine   ctermbg=254 guibg=#E4E9F2 gui=NONE
hi CursorColumn ctermbg=254 guibg=#E4E9F2 gui=NONE
hi LineNr       ctermfg=248 guifg=#8D8F8F gui=NONE
hi CursorLineNr ctermfg=94  guifg=#A87E1A gui=NONE
hi VertSplit    ctermfg=248 ctermbg=255 guifg=#8D8F8F guibg=#F9F9F9 gui=NONE
hi StatusLine   ctermfg=255 ctermbg=234 guifg=#F9F9F9 guibg=#111F3C gui=NONE
hi StatusLineNC ctermfg=248 ctermbg=255 guifg=#8D8F8F guibg=#F9F9F9 gui=NONE
hi WildMenu     ctermfg=255 ctermbg=94  guifg=#F9F9F9 guibg=#A87E1A gui=NONE
hi Visual       ctermbg=254 guibg=#C9D4E8 gui=NONE
hi VisualNOS    ctermbg=254 guibg=#C9D4E8 gui=NONE
hi Search       ctermfg=255 ctermbg=94  guifg=#F9F9F9 guibg=#A87E1A gui=NONE
hi IncSearch    ctermfg=255 ctermbg=94  guifg=#F9F9F9 guibg=#A87E1A gui=NONE
hi MatchParen   ctermfg=94  ctermbg=254 guifg=#A87E1A guibg=#C9D4E8 gui=bold
hi Pmenu        ctermfg=234 ctermbg=255 guifg=#111F3C guibg=#EFEFEF gui=NONE
hi PmenuSel     ctermfg=234 ctermbg=254 guifg=#111F3C guibg=#C9D4E8 gui=NONE
hi PmenuSbar    ctermbg=248 guibg=#8D8F8F gui=NONE
hi PmenuThumb   ctermbg=94  guibg=#A87E1A gui=NONE
hi TabLine      ctermfg=248 ctermbg=255 guifg=#8D8F8F guibg=#F9F9F9 gui=NONE
hi TabLineSel   ctermfg=234 ctermbg=254 guifg=#111F3C guibg=#E4E9F2 gui=NONE
hi TabLineFill  ctermfg=255 ctermbg=255 guifg=#F9F9F9 guibg=#F9F9F9 gui=NONE
hi Folded       ctermfg=248 ctermbg=255 guifg=#8D8F8F guibg=#F9F9F9 gui=NONE
hi FoldColumn   ctermfg=248 ctermbg=255 guifg=#8D8F8F guibg=#F9F9F9 gui=NONE
hi NonText      ctermfg=248 guifg=#8D8F8F gui=NONE
hi SpecialKey   ctermfg=248 guifg=#8D8F8F gui=NONE
hi EndOfBuffer  ctermfg=248 guifg=#8D8F8F gui=NONE
hi Directory    ctermfg=94  guifg=#A87E1A gui=NONE
hi Title        ctermfg=94  guifg=#A87E1A gui=bold
hi ErrorMsg     ctermfg=255 ctermbg=167 guifg=#F9F9F9 guibg=#B03A2E gui=NONE
hi WarningMsg   ctermfg=166 guifg=#C06A1E gui=NONE
hi MoreMsg      ctermfg=30  guifg=#2E7A70 gui=NONE
hi ModeMsg      ctermfg=94  guifg=#A87E1A gui=NONE
hi Question     ctermfg=94  guifg=#A87E1A gui=NONE
hi ColorColumn  ctermbg=254 guibg=#E4E9F2 gui=NONE
hi SignColumn   ctermfg=248 ctermbg=255 guifg=#8D8F8F guibg=#F9F9F9 gui=NONE
hi DiffAdd      ctermbg=254 guifg=#4E7A3A guibg=#E4E9F2 gui=NONE
hi DiffChange   ctermbg=254 guibg=#E4E9F2 gui=NONE
hi DiffDelete   ctermfg=167 ctermbg=255 guifg=#B03A2E guibg=#F9F9F9 gui=NONE
hi DiffText     ctermbg=248 guibg=#C9D4E8 gui=NONE
hi SpellBad     cterm=underline ctermbg=254 gui=undercurl guisp=#B03A2E
hi SpellCap     cterm=underline ctermbg=254 gui=undercurl guisp=#A87E1A
hi SpellRare    cterm=underline ctermbg=254 gui=undercurl guisp=#6B5A9E
hi SpellLocal   cterm=underline ctermbg=254 gui=undercurl guisp=#2E7A70
hi Conceal      ctermfg=248 guifg=#8D8F8F gui=NONE
hi QuickFixLine ctermfg=255 ctermbg=94  guifg=#F9F9F9 guibg=#A87E1A gui=NONE

" Syntax highlighting
hi Comment      ctermfg=248 guifg=#707272 gui=italic
hi Constant     ctermfg=133 guifg=#A0507A gui=NONE
hi String       ctermfg=64  guifg=#4E7A3A gui=NONE
hi Character    ctermfg=64  guifg=#4E7A3A gui=NONE
hi Number       ctermfg=133 guifg=#A0507A gui=NONE
hi Boolean      ctermfg=166 guifg=#C06A1E gui=NONE
hi Float        ctermfg=133 guifg=#A0507A gui=NONE
hi Identifier   ctermfg=234 guifg=#111F3C gui=NONE
hi Function     ctermfg=30  guifg=#2E7A70 gui=NONE
hi Statement    ctermfg=94  guifg=#A87E1A gui=NONE
hi Conditional  ctermfg=94  guifg=#A87E1A gui=NONE
hi Repeat       ctermfg=94  guifg=#A87E1A gui=NONE
hi Label        ctermfg=94  guifg=#A87E1A gui=NONE
hi Operator     ctermfg=94  guifg=#A87E1A gui=NONE
hi Keyword      ctermfg=94  guifg=#A87E1A gui=NONE
hi Exception    ctermfg=167 guifg=#B03A2E gui=NONE
hi PreProc      ctermfg=30  guifg=#2E7A70 gui=NONE
hi Include      ctermfg=30  guifg=#2E7A70 gui=NONE
hi Define       ctermfg=94  guifg=#A87E1A gui=NONE
hi Macro        ctermfg=94  guifg=#A87E1A gui=NONE
hi PreCondit    ctermfg=94  guifg=#A87E1A gui=NONE
hi Type         ctermfg=24  guifg=#4A5A78 gui=NONE
hi StorageClass ctermfg=94  guifg=#A87E1A gui=NONE
hi Structure    ctermfg=24  guifg=#4A5A78 gui=NONE
hi Typedef      ctermfg=24  guifg=#4A5A78 gui=NONE
hi Special      ctermfg=136 guifg=#C99A2E gui=NONE
hi SpecialChar  ctermfg=136 guifg=#C99A2E gui=NONE
hi Tag          ctermfg=61  guifg=#6B5A9E gui=NONE
hi Delimiter    ctermfg=248 guifg=#707272 gui=NONE
hi SpecialComment ctermfg=248 guifg=#707272 gui=italic
hi Debug        ctermfg=167 guifg=#B03A2E gui=NONE
hi Underlined   cterm=underline ctermfg=24 guifg=#4A5A78 gui=underline
hi Ignore       ctermfg=248 guifg=#707272 gui=NONE
hi Error        ctermfg=255 ctermbg=167 guifg=#F9F9F9 guibg=#B03A2E gui=NONE
hi Todo         ctermfg=255 ctermbg=94  guifg=#F9F9F9 guibg=#A87E1A gui=bold

" Tree-sitter / modern syntax groups
hi @comment               ctermfg=248 guifg=#707272 gui=italic
hi @constant              ctermfg=133 guifg=#A0507A gui=NONE
hi @constant.builtin      ctermfg=166 guifg=#C06A1E gui=NONE
hi @string                ctermfg=64  guifg=#4E7A3A gui=NONE
hi @string.escape         ctermfg=94  guifg=#A87E1A gui=NONE
hi @character             ctermfg=64  guifg=#4E7A3A gui=NONE
hi @number                ctermfg=133 guifg=#A0507A gui=NONE
hi @boolean               ctermfg=166 guifg=#C06A1E gui=NONE
hi @float                 ctermfg=133 guifg=#A0507A gui=NONE
hi @function              ctermfg=30  guifg=#2E7A70 gui=NONE
hi @function.builtin      ctermfg=30  guifg=#2E7A70 gui=NONE
hi @function.call         ctermfg=30  guifg=#2E7A70 gui=NONE
hi @method                ctermfg=30  guifg=#2E7A70 gui=NONE
hi @method.call           ctermfg=30  guifg=#2E7A70 gui=NONE
hi @constructor           ctermfg=24  guifg=#4A5A78 gui=NONE
hi @keyword               ctermfg=94  guifg=#A87E1A gui=NONE
hi @keyword.function      ctermfg=94  guifg=#A87E1A gui=NONE
hi @keyword.operator      ctermfg=94  guifg=#A87E1A gui=NONE
hi @operator              ctermfg=94  guifg=#A87E1A gui=NONE
hi @variable              ctermfg=234 guifg=#111F3C gui=NONE
hi @variable.builtin      ctermfg=234 guifg=#111F3C gui=NONE
hi @type                  ctermfg=24  guifg=#4A5A78 gui=NONE
hi @type.builtin          ctermfg=24  guifg=#4A5A78 gui=NONE
hi @type.definition       ctermfg=24  guifg=#4A5A78 gui=NONE
hi @parameter             ctermfg=234 guifg=#111F3C gui=NONE
hi @property              ctermfg=64  guifg=#4E7A3A gui=NONE
hi @field                 ctermfg=64  guifg=#4E7A3A gui=NONE
hi @tag                   ctermfg=61  guifg=#6B5A9E gui=NONE
hi @tag.attribute         ctermfg=30  guifg=#2E7A70 gui=NONE
hi @tag.delimiter         ctermfg=248 guifg=#707272 gui=NONE
hi @punctuation           ctermfg=248 guifg=#707272 gui=NONE
hi @punctuation.bracket   ctermfg=94  guifg=#A87E1A gui=NONE
hi @punctuation.delimiter ctermfg=248 guifg=#707272 gui=NONE
hi @markup.heading        ctermfg=94  guifg=#A87E1A gui=bold
hi @markup.bold           ctermfg=234 guifg=#111F3C gui=bold
hi @markup.italic         ctermfg=234 guifg=#111F3C gui=italic
hi @markup.link           ctermfg=30  guifg=#2E7A70 gui=underline
hi @markup.link.url       ctermfg=94  guifg=#A87E1A gui=underline
hi @markup.raw             ctermfg=136 guifg=#C99A2E gui=NONE
hi @markup.list           ctermfg=94  guifg=#A87E1A gui=NONE
hi @diff.plus             ctermfg=64  guifg=#4E7A3A gui=NONE
hi @diff.minus            ctermfg=167 guifg=#B03A2E gui=NONE
hi @diff.delta            ctermfg=166 guifg=#C06A1E gui=NONE
