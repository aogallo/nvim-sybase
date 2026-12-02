-- Migrated listing/source regressions. A Vimscript autoload shim captures every
-- batch. Executable guards use a test-local binary copy and no shell fixture.
local H = require 'tests.helpers'
local function check(ok, name, got, want)
    H.case(name, function()
        assert(ok, vim.inspect { actual = got, expected = want })
    end)
end
local base = vim.fn.tempname()
vim.fn.mkdir(base .. '/bin', 'p')
vim.fn.mkdir(base .. '/autoload', 'p')
local suffix = vim.fn.has 'win32' == 1 and '.exe' or ''
for _, name in ipairs { 'sqsh', 'isql' } do
    assert(vim.uv.fs_copyfile(vim.v.progpath, base .. '/bin/' .. name .. suffix))
end
local old_path = vim.env.PATH
vim.env.PATH = base .. '/bin' .. (suffix == '' and ':' or ';') .. old_path
vim.fn.writefile({
    'function! db#systemlist(cmd, ...) abort',
    '  let s = g:__db_objects_smoke',
    "  let s.captured = {'cmd': a:cmd, 'lines': get(a:000, 0, [])}",
    "  let s.all = get(s, 'all', []) + [get(a:000, 0, [])]",
    '  return s.canned',
    'endfunction',
}, base .. '/autoload/db.vim')
-- Dadbod's loader has already defined db#systemlist in the isolated harness.
-- Explicitly source the fixture to replace only that boundary.
vim.cmd.source(base .. '/autoload/db.vim')
local function set_canned(lines)
    vim.g.__db_objects_smoke = { canned = lines, captured = nil, all = {} }
end
local function captured_batches()
    return vim.g.__db_objects_smoke.all or {}
end
local function batches_contain(line)
    for _, batch in ipairs(captured_batches()) do
        if vim.tbl_contains(batch, line) then
            return true
        end
    end
    return false
end
local function captured_cmd()
    return vim.g.__db_objects_smoke.captured.cmd
end
local function captured_lines()
    return vim.g.__db_objects_smoke.captured.lines
end
local url = { scheme = 'sybase', user = 'u', password = 'p', host = 'h', port = '5000', path = '/db', params = {} }
local objects = vim.fn['db#adapter#sybase#objects']
local source = vim.fn['db#adapter#sybase#source']
local tables = vim.fn['db#adapter#sybase#tables']
local complete_database = vim.fn['db#adapter#sybase#complete_database']
local confirm = vim.fn['db#adapter#sybase#confirm_database']
local function row_named(rows, name)
    for _, row in ipairs(rows) do
        if row.name == name then
            return row
        end
    end
end
vim.g.db_sybase_client = 'sqsh'
set_canned {
    'DDB~db',
    'DOBJ~orders~U ',
    'DOBJ~v_user_total~V ',
    'DOBJ~usp_calc~P ',
    'DOBJ~fn_avg~SF',
    'DOBJ~trg_orders~TR',
    'DOBJ~x_custom~XP',
    'DCNT~6',
}
local listing = objects(url)
local rows = listing.rows
check(#rows == 6, 'objects parses all six covered kinds (char(2) types)', rows, 6)
check(
    rows[1].kind == 'table' and rows[1].name == 'orders' and rows[1].database == 'db',
    'objects kind table, stamped with the reported database',
    rows[1],
    { name = 'orders', kind = 'table', database = 'db' }
)
check(row_named(rows, 'v_user_total').kind == 'view', 'objects kind view', rows, 'view')
check(row_named(rows, 'usp_calc').kind == 'procedure', 'objects kind procedure', rows, 'procedure')
check(row_named(rows, 'fn_avg').kind == 'function', 'objects kind function (SF)', rows, 'function')
check(row_named(rows, 'trg_orders').kind == 'trigger', 'objects kind trigger (TR)', rows, 'trigger')
check(row_named(rows, 'x_custom').kind == 'function', 'objects kind function (XP)', rows, 'function')
local listing_sql = ''
for _, batch in ipairs(captured_batches()) do
    for _, line in ipairs(batch) do
        if line:find('from sysobjects', 1, true) then
            listing_sql = line
        end
    end
end
check(
    listing_sql:find("'SF'", 1, true) and listing_sql:find("'TR'", 1, true) and listing_sql:find("'XP'", 1, true),
    "listing query filters on 'SF', 'TR' and 'XP'",
    listing_sql,
    'char(2) types'
)
check(
    not listing_sql:find("'F'", 1, true) and not listing_sql:find("'X'", 1, true),
    "listing query drops the never-matching single-letter 'F' and 'X'",
    listing_sql,
    'char(2) types'
)
set_canned { 'DDB~db', 'DOBJ~padded_tbl~U', 'DOBJ~seq_ids~SQ', 'DCNT~2' }
local odd = objects(url)
check(
    row_named(odd.rows, 'padded_tbl').kind == 'table',
    'a blank-padded char(2) type is trimmed and still a table',
    odd.rows,
    'table'
)
check(
    row_named(odd.rows, 'seq_ids').kind == 'SQ',
    'an unmapped type is carried through verbatim, not dropped',
    odd.rows,
    'SQ'
)
set_canned { 'DDB~db', 'name', '-----', 'DOBJ~real_obj~P ', '(2 rows affected)', "Changed database context to 'db'." }
local framed = objects(url)
check(
    #framed.rows == 1 and framed.rows[1].name == 'real_obj',
    'headings, separators, row trailers and the switch notice never become objects',
    framed.rows,
    'real_obj'
)
local reasons = {}
for _, item in ipairs(framed.diagnostics) do
    reasons[item.reason or item.severity] = item.text
end
check(
    reasons.no_marker ~= nil and reasons.no_marker:find('Changed database context', 1, true),
    "the client's switch notice is recorded as a dropped row, not silently dropped",
    framed.diagnostics,
    'no_marker'
)
check(#framed.diagnostics == 4, 'every unparsed line is accounted for', #framed.diagnostics, 4)
set_canned { 'DDB~db', 'DOBJ~a~U ', 'DOBJ~b~P ', 'DCNT~5' }
local partial = objects(url)
check(#captured_batches() == 1, 'the whole listing costs one client invocation', #captured_batches(), 1)
check(
    partial.reported == 5 and #partial.rows == 2 and partial.excluded == 3,
    'reported comes from the count row and shown + excluded = reported',
    partial,
    { 5, 2, 3 }
)
check(#partial.rows + partial.excluded == partial.reported, 'invariant I5: shown + excluded = reported', partial, 5)
set_canned { 'DDB~db', 'DOBJ~a~U ' }
local uncounted = objects(url)
check(
    uncounted.reported == 0 and not uncounted.count_known,
    'a missing count row yields reported = 0 and an unprovable total',
    uncounted,
    false
)
set_canned { 'DDB~db', 'DOBJ~a~U ', 'Msg 2812, Level 16, State 62:', 'Could not find stored procedure.', 'DCNT~1' }
local with_msg = objects(url)
local diagnostics = {}
for _, item in ipairs(with_msg.diagnostics) do
    if item.severity == 'error' then
        diagnostics[#diagnostics + 1] = item.text
    end
end
check(
    #diagnostics == 1 and diagnostics[1]:find('Msg 2812', 1, true),
    'a server Msg line is captured as an error diagnostic, not discarded',
    diagnostics,
    'Msg 2812'
)
check(#with_msg.rows == 1, 'a diagnostic beside a row does not become an object', with_msg.rows, 1)
check(
    vim.deep_equal(captured_cmd(), { 'sqsh', '-S', 'h:5000', '-U', 'u', '-P', 'p', '-L', 'semicolon_hack=false', '-h' }),
    'objects sqsh argv',
    captured_cmd(),
    'sqsh argv'
)
check(
    captured_lines()[#captured_lines()] == '\\go',
    'objects sqsh batch uses \\go terminator',
    captured_lines(),
    '\\go'
)
set_canned { 'DDB~db' }
local ok_scope = confirm(url)
check(
    ok_scope.result == 'confirmed' and ok_scope.confirmed == 'db' and ok_scope.requested == 'db',
    'confirm_database reports a match as confirmed',
    ok_scope,
    'confirmed'
)
set_canned { 'DDB~master', 'DEX~0' }
local absent = confirm(url)
check(
    absent.result == 'rejected_absent' and absent.confirmed == '' and absent.exists == 0,
    'confirm_database distinguishes a database that does not exist',
    absent,
    'rejected_absent'
)
set_canned { 'DDB~master', 'DEX~1' }
local forbidden = confirm(url)
check(
    forbidden.result == 'rejected_forbidden' and forbidden.exists == 1,
    'confirm_database distinguishes a login that may not enter it',
    forbidden,
    'rejected_forbidden'
)
set_canned { 'DDB~DB' }
local cased = confirm(url)
check(
    cased.result == 'confirmed' and cased.confirmed == 'DB',
    'the comparison is case-insensitive (ASE collation) and keeps the server spelling',
    cased,
    'DB'
)
set_canned { 'DDB~master' }
local nourl = confirm { scheme = 'sybase', host = 'h', path = '/', params = {} }
check(
    nourl.result == 'no_database' and nourl.confirmed == '' and nourl.requested == '',
    'a connection with no database is reported as no_database, never invented',
    nourl,
    'no_database'
)
set_canned { 'DDB~db', 'DEX~1' }
confirm(url)
check(#captured_batches() == 1, 'confirmation costs exactly one client invocation (FR-042)', #captured_batches(), 1)
local many = { 'DDB~db', 'DEX~1' }
for i = 1, 3000 do
    many[#many + 1] = 'DOBJ~obj' .. i .. '~P '
end
many[#many + 1] = 'DCNT~3000'
set_canned(many)
confirm(url)
check(
    #captured_batches() == 1,
    'the same single invocation for a 3,000-object database as for a 3-row one',
    #captured_batches(),
    1
)
set_canned { 'DDB~db', 'DEX~1' }
confirm(url)
check(
    vim.tbl_contains(captured_lines(), "select 'DDB~' + db_name()"),
    'confirmation asks the server which database is in effect',
    captured_lines(),
    'db_name()'
)
check(
    vim.tbl_contains(
        captured_lines(),
        "select 'DEX~' + convert(char(2), count(*)) from master..sysdatabases where name = 'db'"
    ),
    'the existence probe shares the confirmation batch, not a second round trip',
    captured_lines(),
    'existence probe'
)
set_canned { 'create procedure usp_calc as', '  select @var = substring(@dat~+', 'o, @poscicion, 1)', 'go', '~ ' }
local text = source(url, 'usp_calc')
check(
    vim.deep_equal(text, { 'create procedure usp_calc as', '  select @var = substring(@dato, @poscicion, 1)', 'go' }),
    'source reassembles 255-byte syscomments chunks into whole lines',
    text,
    'joined text'
)
check(
    vim.tbl_contains(
        captured_lines(),
        "select convert(varchar(255), text) + '~' + case when text like '%' + char(10) then ' ' else '+' end from syscomments where id = object_id('usp_calc') order by number, colid2, colid"
    ),
    'source reads syscomments ordered by number, colid2, colid',
    captured_lines(),
    'ordered catalog query'
)
check(
    batches_contain "select case when count(*) > 0 then 'HIDDEN' else 'OK' end from syscomments where id = object_id('usp_calc') and (status & 1 = 1 or version is not null)",
    'source checks hidden/encrypted text before reading it',
    captured_batches(),
    'hidden-text count query'
)
set_canned { 'text', '--------', 'create proc usp_x as', 'select 1', 'go', '~ ' }
check(
    vim.deep_equal(source(url, 'usp_x'), { 'create proc usp_x as', 'select 1', 'go' }),
    'source strips column heading and separator rows',
    source(url, 'usp_x'),
    'source only'
)
set_canned { 'create proc usp_x as', 'go' }
check(
    vim.deep_equal(source(url, 'usp_x'), { 'create proc usp_x as', 'go' }),
    'source keeps a truncated final row on its own line',
    source(url, 'usp_x'),
    'source only'
)
set_canned { 'HIDDEN' }
check(
    vim.tbl_isempty(source(url, 'usp_hidden')),
    'source returns nothing for hidden/encrypted text',
    source(url, 'usp_hidden'),
    {}
)
set_canned { 'create proc usp_x as~', 'Msg 2812, Level 16, State 62:', 'Procedure not found.' }
check(
    vim.tbl_isempty(source(url, 'usp_x')),
    'source returns nothing when the server reports an error',
    source(url, 'usp_x'),
    {}
)
vim.g.db_sybase_source_mode = 'showsql'
set_canned {
    '# Lines of Text',
    '---------------',
    '3',
    'text',
    '-------',
    'create procedure usp_calc as',
    'as',
    'select 1',
}
check(
    vim.deep_equal(source(url, 'usp_calc'), { 'create procedure usp_calc as', 'as', 'select 1' }),
    'showsql mode strips the # Lines of Text block and headings',
    source(url, 'usp_calc'),
    'showsql source'
)
check(
    vim.tbl_contains(captured_lines(), "exec sp_helptext 'usp_calc', NULL, NULL, 'showsql,noparams'"),
    'showsql mode calls sp_helptext with showsql,noparams',
    captured_lines(),
    'showsql,noparams'
)
vim.g.db_sybase_source_mode = nil
set_canned { "create proc it''s as", '~ ' }
source(url, "it's")
check(
    batches_contain "select convert(varchar(255), text) + '~' + case when text like '%' + char(10) then ' ' else '+' end from syscomments where id = object_id('it''s') order by number, colid2, colid",
    'source escapes single quotes',
    captured_batches(),
    "object_id('it''s')"
)
set_canned { 'customers', 'orders', 'Msg 2812, Level 16' }
check(vim.deep_equal(tables(url), { 'customers', 'orders' }), 'tables parses single-token names', tables(url), 'tables')
check(
    captured_lines()[#captured_lines() - 1] == "select name from sysobjects where type in ('U','V') order by name",
    'tables uses sysobjects U/V query',
    captured_lines(),
    'U/V query'
)
set_canned { 'master', 'model', 'sybsystemdb', 'tempdb' }
check(
    vim.deep_equal(complete_database(url), { 'master', 'model', 'sybsystemdb', 'tempdb' }),
    'complete_database lists databases',
    complete_database(url),
    'database names'
)
check(not vim.tbl_contains(captured_cmd(), '-D'), 'complete_database connects without -D', captured_cmd(), 'no -D')
vim.g.db_sybase_client = 'isql'
set_canned { 'DDB~db', 'DOBJ~orders~U ', 'DCNT~1' }
objects(url)
check(
    vim.deep_equal(captured_cmd(), { 'isql', '-S', 'h:5000', '-U', 'u', '-P', 'p', '-n', '-w', '32000', '-b' }),
    'objects isql argv',
    captured_cmd(),
    'isql argv'
)
check(captured_lines()[#captured_lines()] == 'go', 'objects isql batch uses go terminator', captured_lines(), 'go')
vim.g.db_sybase_client = 'definitely-missing-db-client'
set_canned { 'nope' }
check(vim.tbl_isempty(tables(url)), 'tables returns [] for missing client', tables(url), {})
check(
    vim.g.__db_objects_smoke.captured == nil,
    'missing client never spawns a job',
    vim.g.__db_objects_smoke.captured,
    nil
)
check(vim.tbl_isempty(source(url, 'usp_calc')), 'source returns [] for missing client', source(url, 'usp_calc'), {})
local no_client = confirm(url)
check(
    no_client.result == 'not_attempted' and no_client.confirmed == '',
    'confirm_database returns a value for a missing client, never raises',
    no_client,
    'not_attempted'
)
check(vim.tbl_isempty(objects(url).rows), 'objects returns an empty listing for a missing client', objects(url), {})
check(
    vim.g.__db_objects_smoke.captured == nil,
    'a missing client still never spawns a job for objects/confirm',
    vim.g.__db_objects_smoke.captured,
    nil
)
vim.g.db_sybase_client = nil
vim.g.__db_objects_smoke = nil
vim.env.PATH = old_path
