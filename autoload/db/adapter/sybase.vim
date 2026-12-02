" Sybase ASE adapter for vim-dadbod, extracted from Allan's Neovim configuration.
" The legacy Dadbod hooks remain synchronous; wizard operations use the private
" prepare/decode seams below with an asynchronous Lua process owner.
" Credentials are passed as argv and remain visible to OS process inspection.
let s:marker_object = 'DOBJ~'
let s:marker_count = 'DCNT~'
let s:marker_database = 'DDB~'
let s:marker_exists = 'DEX~'
let s:transport_sequence = 0
let s:covered_types = ['U', 'V', 'P', 'SF', 'TR', 'XP']
let s:object_kinds = {
      \ 'U': 'table', 'V': 'view', 'P': 'procedure', 'SF': 'function',
      \ 'XP': 'function', 'TR': 'trigger', 'IT': 'trigger',
      \ }

" Literal string handling: a bare tilde in a Vim pattern means the last
" substitute string, not the protocol's literal separator.
function! s:starts_with(text, marker) abort
  return stridx(a:text, a:marker) == 0
endfunction

function! s:split_marker_row(text) abort
  let body = strpart(a:text, strlen(s:marker_object))
  if body ==# ''
    return ['', '']
  endif
  for i in reverse(range(strlen(body) - 1))
    if strpart(body, i, 1) ==# '~'
      return [strpart(body, 0, i), strpart(body, i + 1)]
    endif
  endfor
  return [body, '']
endfunction

function! s:number_after(text, marker) abort
  let rest = strpart(a:text, strlen(a:marker))
  return matchstr(rest, '^\d\+$') ==# '' ? -1 : str2nr(rest)
endfunction

function! s:type_in_list() abort
  let quoted = []
  for t in s:covered_types
    call add(quoted, "'" . t . "'")
  endfor
  return '(' . join(quoted, ',') . ')'
endfunction

" Effective setup options win only after setup commits its validated snapshot.
" Direct legacy adapter use continues to resolve globals without Lua setup.
function! s:option(name, fallback) abort
  if has('nvim')
    let configured = luaeval("package.loaded['sybase.config'] and package.loaded['sybase.config'].option(_A) or vim.NIL", a:name)
    if configured isnot v:null
      return configured
    endif
  endif
  return get(g:, 'db_sybase_' . a:name, a:fallback)
endfunction

function! s:client() abort
  let c = s:option('client', 'isql')
  return type(c) == v:t_string ? [c] : copy(c)
endfunction

function! s:uses_sqsh() abort
  return s:client()[0] =~# 'sqsh'
endfunction

function! s:parsed(url) abort
  return type(a:url) == v:t_dict ? a:url : db#url#parse(a:url)
endfunction

function! s:server(url) abort
  let url = s:parsed(a:url)
  return get(url, 'host', '') . (has_key(url, 'port') ? ':' . url.port : '')
endfunction

function! s:database(url) abort
  let url = s:parsed(a:url)
  return get(url, 'path', '') =~# '^/\=$' ? '' : substitute(url.path, '^/', '', '')
endfunction

function! s:connect_args(url) abort
  let url = s:parsed(a:url)
  let args = ['-S', s:server(a:url)]
  if has_key(url, 'user')
    let args += ['-U', url.user]
  endif
  if has_key(url, 'password')
    let args += ['-P', url.password]
  endif
  let charset = get(get(url, 'params', {}), 'charset', '')
  if !empty(charset)
    let args += ['-J', charset]
  endif
  return args
endfunction

" Select databases in the batch, not through client-specific -D flags.
function! s:use_lines(url, batch) abort
  let db = s:database(a:url)
  return empty(db) ? a:batch : ['use ' . db, s:batch_sep(), ''] + a:batch
endfunction

function! s:batch_flags() abort
  return s:uses_sqsh() ? ['-L', 'semicolon_hack=false'] : ['-n', '-w', s:display_width()]
endfunction

function! s:display_width() abort
  return '' . s:option('width', '32000')
endfunction

" Never modify Dadbod's input file. A missing probe path passes through so
" Dadbod can report its own missing-client diagnostic.
function! s:transform(url, in) abort
  if !filereadable(a:in)
    return a:in
  endif
  let db = s:database(a:url)
  if !s:uses_sqsh() && empty(db)
    return a:in
  endif
  let copy = tempname()
  let lines = readfile(a:in, 'b')
  if !empty(db)
    call insert(lines, 'use ' . db)
  endif
  if s:uses_sqsh()
    for i in range(len(lines))
      if lines[i] =~? '^\s*go\s*$'
        let lines[i] = '\go'
      endif
    endfor
  endif
  call writefile(lines, copy, 'b')
  return copy
endfunction

function! db#adapter#sybase#canonicalize(url) abort
  return a:url
endfunction

function! db#adapter#sybase#interactive(url) abort
  return s:client() + s:connect_args(a:url) + s:batch_flags()
endfunction

function! db#adapter#sybase#input(url, in) abort
  return s:client() + s:connect_args(a:url) + s:batch_flags() + ['-i', s:transform(a:url, a:in)]
endfunction

function! s:script_flags() abort
  return s:uses_sqsh() ? ['-h'] : ['-b']
endfunction

function! s:batch_sep() abort
  return s:uses_sqsh() ? '\go' : 'go'
endfunction

function! s:run_query(url, sql) abort
  let cmd = s:client() + s:connect_args(a:url) + s:batch_flags() + s:script_flags()
  let batch = s:use_lines(a:url, ['set nocount on', ''])
  let batch += split(a:sql, "\n", 1)
  call add(batch, s:batch_sep())
  return db#systemlist(cmd, batch)
endfunction

function! s:first_tokens(out) abort
  return map(filter(copy(a:out), 'v:val =~# "^\\s*\\S\\+\\s*$"'), 'matchstr(v:val, "\\S\\+")')
endfunction

function! s:object_kind(type) abort
  let key = substitute(a:type, '^\s*\|\s\+$', '', 'g')
  return get(s:object_kinds, key, key)
endfunction

function! db#adapter#sybase#tables(url) abort
  if !executable(s:client()[0])
    return []
  endif
  return s:first_tokens(s:run_query(a:url, "select name from sysobjects where type in ('U','V') order by name"))
endfunction

function! db#adapter#sybase#complete_database(url) abort
  if !executable(s:client()[0])
    return []
  endif
  let server = extend(copy(s:parsed(a:url)), {'path': '/'})
  return s:first_tokens(s:run_query(server, 'select name from sysdatabases order by name'))
endfunction

function! db#adapter#sybase#with_database(url, database) abort
  if a:database !~# '^[A-Za-z0-9_$#]\+$'
    return ''
  endif
  let url = s:parsed(a:url)
  let auth = ''
  if has_key(url, 'user')
    let auth .= url.user
    if has_key(url, 'password')
      let auth .= ':' . url.password
    endif
    let auth .= '@'
  endif
  let server = get(url, 'host', '') . (has_key(url, 'port') ? ':' . url.port : '')
  let qs = ''
  if !empty(get(url, 'params', {}))
    let pairs = map(items(url.params), 'v:val[0] . "=" . v:val[1]')
    let qs = '?' . join(pairs, '&')
  endif
  return 'sybase://' . auth . server . '/' . a:database . qs
endfunction

" Counts are unknown until DCNT arrives. Return actual Vim booleans, since
" numeric zero is truthy to Lua. Preserve all unparsed listing diagnostics.
function! s:parse_listing(out) abort
  let rows = []
  let diagnostics = []
  let database = ''
  let reported = -1
  for line in a:out
    let text = substitute(line, '^\s*\|\s\+$', '', 'g')
    if text ==# ''
      continue
    endif
    if s:starts_with(text, s:marker_count)
      let n = s:number_after(text, s:marker_count)
      if n >= 0
        let reported = n
      endif
      continue
    endif
    if s:starts_with(text, s:marker_database)
      let database = strpart(text, strlen(s:marker_database))
      continue
    endif
    if s:starts_with(text, s:marker_object)
      let [name, type] = s:split_marker_row(text)
      if type ==# ''
        call add(diagnostics, {'text': text, 'severity': 'info', 'reason': 'missing_type'})
      elseif name ==# ''
        call add(diagnostics, {'text': text, 'severity': 'info', 'reason': 'malformed_marker'})
      else
        call add(rows, {'name': name, 'kind': s:object_kind(type), 'database': database})
      endif
      continue
    endif
    if text =~# '^Msg \d\+\s*,\s*Level \d\+'
      call add(diagnostics, {'text': text, 'severity': 'error'})
      continue
    endif
    call add(diagnostics, {'text': text, 'severity': 'info', 'reason': 'no_marker'})
  endfor
  for row in rows
    if row.database ==# ''
      let row.database = database
    endif
  endfor
  let known = reported >= 0
  if !known
    let reported = 0
  endif
  let excluded = known && reported > len(rows) ? reported - len(rows) : 0
  return {'rows': rows, 'reported': reported, 'excluded': excluded,
        \ 'diagnostics': diagnostics, 'count_known': known ? v:true : v:false}
endfunction

function! db#adapter#sybase#objects(url) abort
  if !executable(s:client()[0])
    return {'rows': [], 'reported': 0, 'excluded': 0, 'diagnostics': [], 'count_known': v:false}
  endif
  let sql = "select '" . s:marker_database . "' + db_name()"
        \ . "\nselect '" . s:marker_object . "' + name + '~' + convert(char(2), type) from sysobjects where type in "
        \ . s:type_in_list() . ' order by name'
        \ . "\nselect '" . s:marker_count . "' + convert(varchar(10), count(*)) from sysobjects where type in "
        \ . s:type_in_list()
  return s:parse_listing(s:run_query(a:url, sql))
endfunction

" Shared legacy confirmation decoder. Empty string is unknown, NOT zero:
" Vim's implicit coercion would otherwise turn unreadable into absent.
function! s:decode_confirmation(requested, out) abort
  let actual = ''
  let exists = ''
  for line in a:out
    let text = substitute(line, '^\s*\|\s\+$', '', 'g')
    if s:starts_with(text, s:marker_database)
      let actual = strpart(text, strlen(s:marker_database))
    elseif s:starts_with(text, s:marker_exists)
      let n = s:number_after(text, s:marker_exists)
      if n >= 0
        let exists = n
      endif
    endif
  endfor
  if actual !=# '' && tolower(actual) ==# tolower(a:requested)
    return {'requested': a:requested, 'confirmed': actual, 'result': 'confirmed',
          \ 'exists': exists ==# '' ? 1 : exists, 'reason': ''}
  endif
  if type(exists) == v:t_string
    return {'requested': a:requested, 'confirmed': '', 'result': 'indeterminate',
          \ 'exists': exists,
          \ 'reason': "the existence probe returned no readable result for '" . a:requested . "'"}
  endif
  return {'requested': a:requested, 'confirmed': '',
        \ 'result': exists == 0 ? 'rejected_absent' : 'rejected_forbidden',
        \ 'exists': exists,
        \ 'reason': exists == 0
        \   ? "master..sysdatabases does not list '" . a:requested . "'"
        \   : "the switch to '" . a:requested . "' did not take effect although the server knows it"}
endfunction

function! db#adapter#sybase#confirm_database(url) abort
  let requested = s:database(a:url)
  if requested ==# ''
    return {'requested': '', 'confirmed': '', 'result': 'no_database', 'exists': '',
          \ 'reason': 'the connection URL names no database'}
  endif
  if !executable(s:client()[0])
    return {'requested': requested, 'confirmed': '', 'result': 'not_attempted', 'exists': '',
          \ 'reason': 'the database client is not installed or not on PATH for this connection'}
  endif
  let safe = substitute(requested, "'", "''", 'g')
  let sql = "select '" . s:marker_database . "' + db_name()"
        \ . "\nselect '" . s:marker_exists . "' + convert(char(2), count(*)) from master..sysdatabases where name = '"
        \ . safe . "'"
  return s:decode_confirmation(requested, s:run_query(a:url, sql))
endfunction

function! s:source_mode() abort
  return s:option('source_mode', 'catalog')
endfunction

" Legacy catalog/showsql framing policy is intentionally unchanged. Wizard DDL
" uses invocation-specific framing instead of stripping SQL comments/numbers.
function! s:clean_result(out) abort
  let lines = []
  let i = 0
  while i < len(a:out)
    let line = a:out[i]
    if line =~# '^\s*Msg \d\+\s*,\s*Level \d\+'
      return []
    endif
    if line =~# '^\s*#\s*[Ll]ines of [Tt]ext\s*$'
      let i += 1
      while i < len(a:out) && (a:out[i] =~# '^\s*[-=]\{3,}\s*$' || a:out[i] =~# '^\s*\d\+\s*$')
        let i += 1
      endwhile
      continue
    endif
    if line =~# '^\s*[-=]\{3,}\s*$' || line =~# '^\s*\d\+ rows\? affected\s*$'
      let i += 1
      continue
    endif
    if i + 1 < len(a:out) && a:out[i + 1] =~# '^\s*[-=]\{3,}\s*$' && line =~# '^\s*[A-Za-z_]\+\s*$'
      let i += 2
      continue
    endif
    call add(lines, line)
    let i += 1
  endwhile
  return lines
endfunction

function! s:trim_edges(lines) abort
  let lines = copy(a:lines)
  while !empty(lines) && lines[0] =~# '^\s*$'
    call remove(lines, 0)
  endwhile
  while !empty(lines) && lines[-1] =~# '^\s*$'
    call remove(lines, -1)
  endwhile
  return lines
endfunction

" Preserve syscomments' 255-byte continuation sentinels and real newlines.
" Known legacy limits: a literal terminal tilde can resemble a sentinel;
" lone CR endings are not treated as a break.
function! s:join_chunks(out) abort
  let text = ''
  for line in a:out
    let t = substitute(line, '\s\+$', '', '')
    if t ==# '~'
      continue
    endif
    if t =~# '\~+$'
      let text .= strpart(t, 0, strlen(t) - 2)
      continue
    endif
    let text .= t . "\n"
  endfor
  let lines = split(text, "\n", 1)
  for i in range(len(lines))
    let lines[i] = substitute(lines[i], '\r$', '', '')
  endfor
  return s:trim_edges(lines)
endfunction

function! s:text_is_hidden(url, safe_name) abort
  let sql = "select case when count(*) > 0 then 'HIDDEN' else 'OK' end from syscomments where id = object_id('" . a:safe_name . "') and (status & 1 = 1 or version is not null)"
  for line in s:run_query(a:url, sql)
    if substitute(line, '^\s*\|\s\+$', '', 'g') ==# 'HIDDEN'
      return 1
    endif
  endfor
  return 0
endfunction

function! s:source_catalog(url, safe_name) abort
  if s:text_is_hidden(a:url, a:safe_name)
    return []
  endif
  let sql = "select convert(varchar(255), text) + '~' + case when text like '%' + char(10) then ' ' else '+' end from syscomments where id = object_id('" . a:safe_name . "') order by number, colid2, colid"
  return s:join_chunks(s:clean_result(s:run_query(a:url, sql)))
endfunction

function! s:source_showsql(url, safe_name) abort
  let sql = "exec sp_helptext '" . a:safe_name . "', NULL, NULL, 'showsql,noparams'"
  return s:trim_edges(s:clean_result(s:run_query(a:url, sql)))
endfunction

function! db#adapter#sybase#source(url, name) abort
  if !executable(s:client()[0])
    return []
  endif
  let safe = substitute(a:name, "'", "''", 'g')
  if s:source_mode() ==# 'showsql'
    return s:source_showsql(a:url, safe)
  endif
  return s:source_catalog(a:url, safe)
endfunction

function! db#adapter#sybase#input_extension() abort
  return 'sql'
endfunction

function! db#adapter#sybase#output_extension() abort
  return 'dbout'
endfunction

" Private wizard seams: SQL preparation and parsing stay in the adapter.
" These are not additional supported Dadbod/public API contracts.
function! db#adapter#sybase#_prepare(request) abort
  let req = a:request
  let url = s:parsed(req.context.url)
  if get(url, 'scheme', '') !=# 'sybase'
    throw 'E_INPUT'
  endif
  let cmd = s:client() + s:connect_args(url) + s:batch_flags() + s:script_flags()
  let frame = ''
  let sep = s:batch_sep()
  if req.operation ==# 'databases'
    let batch = ['set nocount on', "select 'DDB~' + name from master..sysdatabases order by name", sep]
  else
    let db = get(req, 'database', '')
    if db !~# '^[A-Za-z0-9_$#]\+$'
      throw 'E_INPUT'
    endif
    let safe = substitute(db, "'", "''", 'g')
    let batch = ['use [' . db . ']', sep, 'set nocount on']
    if req.operation ==# 'confirm_database'
      let batch += ["select 'DDB~' + db_name()",
            \ "select 'DEX~' + convert(varchar(10), count(*)) from master..sysdatabases where name = '" . safe . "'", sep]
    elseif req.operation ==# 'source_ddl'
      let object = get(req, 'object', '')
      if object =~# '[\r\n]' || stridx(object, nr2char(10)) >= 0 || object =~# '^\s*$'
        throw 'E_INPUT'
      endif
      let object = substitute(object, "'", "''", 'g')
      " A source definition predates this invocation's token. Fixed marker-like
      " lines in comments/literals are data. Any duplicate matching token makes
      " the transport ambiguous and fails closed rather than truncating source.
      let s:transport_sequence += 1
      let frame = sha256(getpid() . ':' . reltimestr(reltime()) . ':' . s:transport_sequence)
      let batch += ["if db_name() = '" . safe . "'", 'begin',
            \ 'declare @sybase_status int, @sybase_error int, @sybase_frame varchar(128)',
            \ "print 'DSOURCE_BEGIN~" . frame . "'",
            \ "exec @sybase_status = sp_helptext '" . object . "', null, null, 'showsql,ddlgen'",
            \ 'select @sybase_error = @@error',
            \ "select @sybase_frame = 'DSOURCE_END~" . frame . "~' + convert(varchar(12), @sybase_status) + '~' + convert(varchar(12), @sybase_error)",
            \ 'print @sybase_frame', 'end', 'else', 'begin',
            \ "print 'DSCOPE_ERROR~" . frame . "'", 'end', sep]
    else
      throw 'E_INPUT'
    endif
  endif
  return {'argv': cmd, 'stdin': join(batch, "\n") . "\n", 'frame': frame}
endfunction

function! s:client_error(line) abort
  return a:line =~# '^\s*Msg \d\+\s*,\s*Level \d\+' || a:line =~? '^\s*\%(isql\|sqsh\):'
endfunction

" The streams stay separate: stderr can never impersonate source framing.
function! db#adapter#sybase#_decode(request, out, ...) abort
  let frame = get(a:000, 0, '')
  for line in get(a:000, 1, [])
    if s:client_error(line)
      throw 'E_CLIENT_EXIT'
    endif
  endfor
  if a:request.operation ==# 'source_ddl'
    return s:decode_source(a:request, a:out, frame)
  endif
  for line in a:out
    if s:client_error(line)
      throw 'E_CLIENT_EXIT'
    endif
    if trim(line) ==# 'DSCOPE_ERROR~'
      throw 'E_DATABASE'
    endif
  endfor
  if a:request.operation ==# 'databases'
    let names = []
    for line in a:out
      let text = trim(line)
      if s:starts_with(text, 'DDB~')
        call add(names, strpart(text, 4))
      endif
    endfor
    return {'names': names}
  endif
  if a:request.operation ==# 'confirm_database'
    let result = s:decode_confirmation(a:request.database, a:out)
    if result.result !=# 'confirmed'
      throw 'E_DATABASE'
    endif
    return {'requested': result.requested, 'confirmed': result.confirmed}
  endif
  throw 'E_INPUT'
endfunction

function! s:decode_source(request, out, frame) abort
  if a:frame !~# '^[0-9a-f]\{64}$'
    throw 'E_SOURCE'
  endif
  let begin = 'DSOURCE_BEGIN~' . a:frame
  let end = 'DSOURCE_END~' . a:frame . '~'
  let scope = 'DSCOPE_ERROR~' . a:frame
  let lines = []
  let state = 0
  for line in a:out
    let text = trim(line)
    if text ==# begin
      if state != 0
        throw 'E_SOURCE'
      endif
      let state = 1
    elseif s:starts_with(text, end)
      if state != 1
        throw 'E_SOURCE'
      endif
      if text !=# end . '0~0'
        throw 'E_CLIENT_EXIT'
      endif
      let state = 2
    elseif text ==# scope
      throw 'E_DATABASE'
    elseif state == 1
      " No keyword/diagnostic recognition inside source. sp_helptext's return
      " status and @@error in the invocation-specific trailer determine success.
      call add(lines, line)
    elseif s:client_error(line)
      throw 'E_CLIENT_EXIT'
    elseif stridx(line, a:frame) >= 0
      throw 'E_SOURCE'
    endif
  endfor
  if state != 2 || empty(filter(copy(lines), 'v:val !~# ''^\s*$'''))
    throw 'E_SOURCE'
  endif
  return {'database': a:request.database, 'object': a:request.object, 'lines': lines}
endfunction
