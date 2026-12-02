" Required Dadbod autoload discovery/compatibility shim. Implementation is Lua.
function! db#adapter#sybase#canonicalize(url) abort
  return luaeval("require('sybase.dadbod').canonicalize(_A)", a:url)
endfunction

function! db#adapter#sybase#interactive(url) abort
  return luaeval("require('sybase.dadbod').interactive(_A)", a:url)
endfunction

function! db#adapter#sybase#input(url, in) abort
  return luaeval("require('sybase.dadbod').input(unpack(_A))", [a:url, a:in])
endfunction

function! db#adapter#sybase#input_extension() abort
  return luaeval("require('sybase.dadbod').input_extension()")
endfunction

function! db#adapter#sybase#output_extension() abort
  return luaeval("require('sybase.dadbod').output_extension()")
endfunction

function! db#adapter#sybase#tables(url) abort
  return luaeval("require('sybase.dadbod').tables(_A)", a:url)
endfunction

function! db#adapter#sybase#complete_database(url) abort
  return luaeval("require('sybase.dadbod').complete_database(_A)", a:url)
endfunction

function! db#adapter#sybase#with_database(url, database) abort
  return luaeval("require('sybase.dadbod').with_database(unpack(_A))", [a:url, a:database])
endfunction

function! db#adapter#sybase#confirm_database(url) abort
  return luaeval("require('sybase.dadbod').confirm_database(_A)", a:url)
endfunction

function! db#adapter#sybase#objects(url) abort
  return luaeval("require('sybase.dadbod').objects(_A)", a:url)
endfunction

function! db#adapter#sybase#source(url, name) abort
  return luaeval("require('sybase.dadbod').source(unpack(_A))", [a:url, a:name])
endfunction

" Retained private seams for compatibility; the asynchronous caller uses Lua.
function! db#adapter#sybase#_prepare(request) abort
  return luaeval("require('sybase.dadbod')._prepare(_A)", a:request)
endfunction

function! db#adapter#sybase#_decode(request, out, ...) abort
  return luaeval("require('sybase.dadbod')._decode(unpack(_A))", [a:request, a:out] + a:000)
endfunction
