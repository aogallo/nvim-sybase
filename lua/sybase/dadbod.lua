-- Internal Dadbod adapter owner. The autoload file is discovery/ABI glue only.
-- Legacy queries remain synchronous through db#systemlist; the wizard shares
-- preparation/decoding here but owns its asynchronous process separately.
local M = {}
local fn = vim.fn
local transport_sequence = 0
local kinds =
    { U = 'table', V = 'view', P = 'procedure', SF = 'function', XP = 'function', TR = 'trigger', IT = 'trigger' }
local covered_types = "('U','V','P','SF','TR','XP')"

-- Keep Vim's exact regex/whitespace and binary-file semantics at the boundary.
local function matches(text, pattern)
    -- The old =~# checks ignored the editor's 'ignorecase' setting. Explicit
    -- \c patterns below still opt into the few intentional case-insensitive checks.
    return fn.match(text, [[\C]] .. pattern) >= 0
end

local function strip(text)
    return fn.substitute(text, [[^\s*\|\s\+$]], '', 'g')
end

-- strip_cr(lines): remove trailing \r from every line (Windows CRLF output).
-- Called by: clean_result(), join_chunks()
-- SQL: none
-- Args: lines = raw output lines from isql on any platform
-- Returns: a new list with every trailing \r removed
-- Side effects: none
local function strip_cr(lines)
    local out = {}
    for _, line in ipairs(lines) do
        out[#out + 1] = fn.substitute(line, [[\r$]], '', '')
    end
    return out
end

local function starts(text, marker)
    return text:sub(1, #marker) == marker
end

local function number_after(text, marker)
    local rest = text:sub(#marker + 1)
    return matches(rest, [[^\d\+$]]) and fn.str2nr(rest) or -1
end

local function option(name, fallback)
    local config = package.loaded['sybase.config']
    local configured = config and config.option(name)
    if configured ~= nil then
        return configured
    end
    local legacy = vim.g['db_sybase_' .. name]
    if legacy ~= nil then
        return legacy
    end
    return fallback
end

local function client()
    local value = option('client', 'isql')
    return type(value) == 'string' and { value } or vim.deepcopy(value)
end

local function uses_sqsh()
    return matches(client()[1], 'sqsh')
end

local function parsed(url)
    return type(url) == 'table' and url or fn['db#url#parse'](url)
end

local function server(url)
    url = parsed(url)
    return (url.host or '') .. (url.port ~= nil and ':' .. url.port or '')
end

local function database(url)
    url = parsed(url)
    return matches(url.path or '', [[^/\=$]]) and '' or fn.substitute(url.path, '^/', '', '')
end

local function connect_args(url)
    url = parsed(url)
    local args = { '-S', server(url) }
    if url.user ~= nil then
        vim.list_extend(args, { '-U', url.user })
    end
    if url.password ~= nil then
        vim.list_extend(args, { '-P', url.password })
    end
    local charset = (url.params or {}).charset or ''
    if fn.empty(charset) == 0 then
        vim.list_extend(args, { '-J', charset })
    end
    return args
end

local function batch_flags()
    return uses_sqsh() and { '-L', 'semicolon_hack=false' } or { '-n', '-w', tostring(option('width', '32000')) }
end

local function script_flags()
    return uses_sqsh() and { '-h' } or { '-b' }
end

local function batch_sep()
    return uses_sqsh() and '\\go' or 'go'
end

local function argv(url)
    return vim.list_extend(vim.list_extend(client(), connect_args(url)), batch_flags())
end

local function run_query(url, sql)
    local cmd = vim.list_extend(argv(url), script_flags())
    local batch = {}
    local db = database(url)
    if db ~= '' then
        vim.list_extend(batch, { 'use ' .. db, batch_sep(), '' })
    end
    vim.list_extend(batch, { 'set nocount on', '' })
    vim.list_extend(batch, fn.split(sql, '\n', 1))
    batch[#batch + 1] = batch_sep()
    -- Do not bypass Dadbod: its systemlist boundary is also interceptable in tests.
    return fn['db#systemlist'](cmd, batch)
end

local function transform(url, input)
    if fn.filereadable(input) == 0 then
        return input
    end
    local db = database(url)
    if not uses_sqsh() and db == '' then
        return input
    end
    local copy = fn.tempname()
    local lines = fn.readfile(input, 'b')
    if db ~= '' then
        table.insert(lines, 1, 'use ' .. db)
    end
    if uses_sqsh() then
        for i, line in ipairs(lines) do
            if matches(line, [[\c^\s*go\s*$]]) then
                lines[i] = '\\go'
            end
        end
    end
    fn.writefile(lines, copy, 'b')
    return copy
end

function M.canonicalize(url)
    return url
end

function M.interactive(url)
    return argv(url)
end

function M.input(url, input)
    return vim.list_extend(argv(url), { '-i', transform(url, input) })
end

function M.input_extension()
    return 'sql'
end

function M.output_extension()
    return 'dbout'
end

local function first_tokens(out)
    local tokens = {}
    for _, line in ipairs(out) do
        if matches(line, [[^\s*\S\+\s*$]]) then
            tokens[#tokens + 1] = fn.matchstr(line, [[\S\+]])
        end
    end
    return tokens
end

function M.tables(url)
    if fn.executable(client()[1]) == 0 then
        return {}
    end
    return first_tokens(run_query(url, "select name from sysobjects where type in ('U','V') order by name"))
end

function M.complete_database(url)
    if fn.executable(client()[1]) == 0 then
        return {}
    end
    local record = vim.deepcopy(parsed(url))
    record.path = '/'
    return first_tokens(run_query(record, 'select name from sysdatabases order by name'))
end

function M.with_database(url, name)
    if not matches(name, [[^[A-Za-z0-9_$#]\+$]]) then
        return ''
    end
    url = parsed(url)
    local auth = ''
    if url.user ~= nil then
        auth = url.user .. (url.password ~= nil and ':' .. url.password or '') .. '@'
    end
    local query = ''
    if fn.empty(url.params or {}) == 0 then
        local pairs = {}
        for _, pair in ipairs(fn.items(url.params)) do
            pairs[#pairs + 1] = pair[1] .. '=' .. pair[2]
        end
        query = '?' .. table.concat(pairs, '&')
    end
    return 'sybase://' .. auth .. server(url) .. '/' .. name .. query
end

local function parse_listing(out)
    local rows, diagnostics = {}, {}
    local db, reported = '', -1
    for _, line in ipairs(out) do
        local text = strip(line)
        if text == '' then
            -- Ignore blank transport rows.
        elseif starts(text, 'DCNT~') then
            local n = number_after(text, 'DCNT~')
            if n >= 0 then
                reported = n
            end
        elseif starts(text, 'DDB~') then
            db = text:sub(5)
        elseif starts(text, 'DOBJ~') then
            local body = text:sub(6)
            local name, kind = body:match '^(.*)~([^~]*)$'
            name, kind = name or body, kind or ''
            if kind == '' then
                diagnostics[#diagnostics + 1] = { text = text, severity = 'info', reason = 'missing_type' }
            elseif name == '' then
                diagnostics[#diagnostics + 1] = { text = text, severity = 'info', reason = 'malformed_marker' }
            else
                kind = strip(kind)
                rows[#rows + 1] = { name = name, kind = kinds[kind] or kind, database = db }
            end
        elseif matches(text, [[^Msg \d\+\s*,\s*Level \d\+]]) then
            diagnostics[#diagnostics + 1] = { text = text, severity = 'error' }
        else
            diagnostics[#diagnostics + 1] = { text = text, severity = 'info', reason = 'no_marker' }
        end
    end
    for _, row in ipairs(rows) do
        if row.database == '' then
            row.database = db
        end
    end
    local known = reported >= 0
    return {
        rows = rows,
        reported = known and reported or 0,
        excluded = known and math.max(0, reported - #rows) or 0,
        diagnostics = diagnostics,
        count_known = known,
    }
end

function M.objects(url)
    if fn.executable(client()[1]) == 0 then
        return parse_listing {}
    end
    local sql = "select 'DDB~' + db_name()"
        .. "\nselect 'DOBJ~' + name + '~' + convert(char(2), type) from sysobjects where type in "
        .. covered_types
        .. ' order by name'
        .. "\nselect 'DCNT~' + convert(varchar(10), count(*)) from sysobjects where type in "
        .. covered_types
    return parse_listing(run_query(url, sql))
end

local function decode_confirmation(requested, out)
    local actual, exists = '', ''
    for _, line in ipairs(out) do
        local text = strip(line)
        if starts(text, 'DDB~') then
            actual = text:sub(5)
        elseif starts(text, 'DEX~') then
            local n = number_after(text, 'DEX~')
            if n >= 0 then
                exists = n
            end
        end
    end
    if actual ~= '' and fn.tolower(actual) == fn.tolower(requested) then
        return {
            requested = requested,
            confirmed = actual,
            result = 'confirmed',
            exists = exists == '' and 1 or exists,
            reason = '',
        }
    end
    if type(exists) == 'string' then
        return {
            requested = requested,
            confirmed = '',
            result = 'indeterminate',
            exists = exists,
            reason = "the existence probe returned no readable result for '" .. requested .. "'",
        }
    end
    return {
        requested = requested,
        confirmed = '',
        result = exists == 0 and 'rejected_absent' or 'rejected_forbidden',
        exists = exists,
        reason = exists == 0 and "master..sysdatabases does not list '" .. requested .. "'"
            or "the switch to '" .. requested .. "' did not take effect although the server knows it",
    }
end

function M.confirm_database(url)
    local requested = database(url)
    if requested == '' then
        return {
            requested = '',
            confirmed = '',
            result = 'no_database',
            exists = '',
            reason = 'the connection URL names no database',
        }
    end
    if fn.executable(client()[1]) == 0 then
        return {
            requested = requested,
            confirmed = '',
            result = 'not_attempted',
            exists = '',
            reason = 'the database client is not installed or not on PATH for this connection',
        }
    end
    local safe = requested:gsub("'", "''")
    local sql = "select 'DDB~' + db_name()"
        .. "\nselect 'DEX~' + convert(char(2), count(*)) from master..sysdatabases where name = '"
        .. safe
        .. "'"
    return decode_confirmation(requested, run_query(url, sql))
end

local separator = [[^\s*[-=]\{3,}\s*$]]
local function clean_result(out)
    local lines, i = {}, 1
    out = strip_cr(out)
    while i <= #out do
        local line = out[i]
        if matches(line, [[^\s*Msg \d\+\s*,\s*Level \d\+]]) then
            return {}
        elseif matches(line, [[^\s*#\s*[Ll]ines of [Tt]ext\s*$]]) then
            i = i + 1
            while i <= #out and (matches(out[i], separator) or matches(out[i], [[^\s*\d\+\s*$]])) do
                i = i + 1
            end
        elseif matches(line, separator) or matches(line, [[^\s*\d\+ rows\? affected\s*$]]) then
            i = i + 1
        elseif i < #out and matches(out[i + 1], separator) and matches(line, [[^\s*[A-Za-z_]\+\s*$]]) then
            i = i + 2
        else
            lines[#lines + 1] = line
            i = i + 1
        end
    end
    return lines
end

local function trim_edges(lines)
    lines = vim.deepcopy(lines)
    while #lines > 0 and matches(lines[1], [[^\s*$]]) do
        table.remove(lines, 1)
    end
    while #lines > 0 and matches(lines[#lines], [[^\s*$]]) do
        table.remove(lines)
    end
    return lines
end

-- Preserve 255-byte catalog continuations, including the legacy terminal-tilde
-- ambiguity and lone-CR limitation. Lua slices here are byte-based, not Unicode.
local function join_chunks(out)
    local text = ''
    for _, line in ipairs(strip_cr(out)) do
        local t = fn.substitute(line, [[\s\+$]], '', '')
        if t == '~' then
            -- Catalog newline sentinel.
        elseif matches(t, [[\~+$]]) then
            text = text .. t:sub(1, #t - 2)
        else
            text = text .. t .. '\n'
        end
    end
    local lines = fn.split(text, '\n', 1)
    -- strip_cr already removed \r from the input; this guards any \r that
    -- survived concatenation inside a chunk (belt-and-suspenders for Windows).
    for i, line in ipairs(lines) do
        lines[i] = fn.substitute(line, [[\r$]], '', '')
    end
    return trim_edges(lines)
end

function M.source(url, name)
    if fn.executable(client()[1]) == 0 then
        return {}
    end
    local safe = name:gsub("'", "''")
    if option('source_mode', 'catalog') == 'showsql' then
        return trim_edges(
            clean_result(run_query(url, "exec sp_helptext '" .. safe .. "', NULL, NULL, 'showsql,noparams'"))
        )
    end
    local probe = "select case when count(*) > 0 then 'HIDDEN' else 'OK' end from syscomments where id = object_id('"
        .. safe
        .. "') and (status & 1 = 1 or version is not null)"
    for _, line in ipairs(run_query(url, probe)) do
        if strip(line) == 'HIDDEN' then
            return {}
        end
    end
    local sql = "select convert(varchar(255), text) + '~' + case when text like '%' + char(10) then ' ' else '+' end from syscomments where id = object_id('"
        .. safe
        .. "') order by number, colid2, colid"
    return join_chunks(clean_result(run_query(url, sql)))
end

-- Private wizard seams, not new public plugin API.
function M._prepare(request)
    local url = parsed(request.context.url)
    if (url.scheme or '') ~= 'sybase' then
        error 'E_INPUT'
    end
    local cmd = vim.list_extend(argv(url), script_flags())
    local frame, sep, batch = '', batch_sep(), nil
    if request.operation == 'databases' then
        batch = { 'set nocount on', "select 'DDB~' + name from master..sysdatabases order by name", sep }
    else
        local db = request.database or ''
        if not matches(db, [[^[A-Za-z0-9_$#]\+$]]) then
            error 'E_INPUT'
        end
        local safe = db:gsub("'", "''")
        batch = { 'use [' .. db .. ']', sep, 'set nocount on' }
        if request.operation == 'confirm_database' then
            vim.list_extend(batch, {
                "select 'DDB~' + db_name()",
                "select 'DEX~' + convert(varchar(10), count(*)) from master..sysdatabases where name = '"
                    .. safe
                    .. "'",
                sep,
            })
        elseif request.operation == 'source_ddl' then
            local object = request.object or ''
            if matches(object, '[\\r\\n]') or object:find('\n', 1, true) or matches(object, [[^\s*$]]) then
                error 'E_INPUT'
            end
            object = object:gsub("'", "''")
            transport_sequence = transport_sequence + 1
            frame = fn.sha256(fn.getpid() .. ':' .. fn.reltimestr(fn.reltime()) .. ':' .. transport_sequence)
            vim.list_extend(batch, {
                "if db_name() = '" .. safe .. "'",
                'begin',
                'declare @sybase_status int, @sybase_error int, @sybase_frame varchar(128)',
                "print 'DSOURCE_BEGIN~" .. frame .. "'",
                "exec @sybase_status = sp_helptext '" .. object .. "', null, null, 'showsql,ddlgen'",
                'select @sybase_error = @@error',
                "select @sybase_frame = 'DSOURCE_END~"
                    .. frame
                    .. "~' + convert(varchar(12), @sybase_status) + '~' + convert(varchar(12), @sybase_error)",
                'print @sybase_frame',
                'end',
                'else',
                'begin',
                "print 'DSCOPE_ERROR~" .. frame .. "'",
                'end',
                sep,
            })
        else
            error 'E_INPUT'
        end
    end
    return { argv = cmd, stdin = table.concat(batch, '\n') .. '\n', frame = frame }
end

local function client_error(line)
    return matches(line, [[^\s*Msg \d\+\s*,\s*Level \d\+]]) or matches(line, [[\c^\s*\%(isql\|sqsh\):]])
end

local function decode_source(request, out, frame)
    if not matches(frame, [[^[0-9a-f]\{64}$]]) then
        error 'E_SOURCE'
    end
    local begin, finish, scope = 'DSOURCE_BEGIN~' .. frame, 'DSOURCE_END~' .. frame .. '~', 'DSCOPE_ERROR~' .. frame
    local lines, state = {}, 0
    for _, line in ipairs(out) do
        local text = fn.trim(line)
        if text == begin then
            if state ~= 0 then
                error 'E_SOURCE'
            end
            state = 1
        elseif starts(text, finish) then
            if state ~= 1 then
                error 'E_SOURCE'
            end
            if text ~= finish .. '0~0' then
                error 'E_CLIENT_EXIT'
            end
            state = 2
        elseif text == scope then
            error 'E_DATABASE'
        elseif state == 1 then
            -- Body text is data: only the invocation-specific trailer gives status.
            -- Strip trailing \r so Windows CRLF output never reaches the buffer.
            lines[#lines + 1] = line:gsub('\r$', '')
        elseif client_error(line) then
            error 'E_CLIENT_EXIT'
        elseif line:find(frame, 1, true) then
            error 'E_SOURCE'
        end
    end
    local nonblank = false
    for _, line in ipairs(lines) do
        nonblank = nonblank or not matches(line, [[^\s*$]])
    end
    if state ~= 2 or not nonblank then
        error 'E_SOURCE'
    end
    return { database = request.database, object = request.object, lines = lines }
end

function M._decode(request, out, frame, stderr)
    frame, stderr = frame or '', stderr or {}
    for _, line in ipairs(stderr) do
        if client_error(line) then
            error 'E_CLIENT_EXIT'
        end
    end
    if request.operation == 'source_ddl' then
        return decode_source(request, out, frame)
    end
    for _, line in ipairs(out) do
        if client_error(line) then
            error 'E_CLIENT_EXIT'
        end
        if fn.trim(line) == 'DSCOPE_ERROR~' then
            error 'E_DATABASE'
        end
    end
    if request.operation == 'databases' then
        local names = {}
        for _, line in ipairs(out) do
            local text = fn.trim(line)
            if starts(text, 'DDB~') then
                names[#names + 1] = text:sub(5)
            end
        end
        return { names = names }
    end
    if request.operation == 'confirm_database' then
        local result = decode_confirmation(request.database, out)
        if result.result ~= 'confirmed' then
            error 'E_DATABASE'
        end
        return { requested = result.requested, confirmed = result.confirmed }
    end
    error 'E_INPUT'
end

return M
