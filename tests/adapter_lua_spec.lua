-- Actual Vimscript ABI versus direct internal Lua ownership. No setup/registry.
local H = require 'tests.helpers'
local fn = vim.fn
local owner
local url = 'sybase://synthetic:sentinel@fixture:5000/target?charset=utf8'
local record
local function hook(name, ...)
    return fn['db#adapter#sybase#' .. name](...)
end
local function parity(name, ...)
    H.equal(hook(name, ...), owner[name](...))
end

H.case('real Dadbod discovers the shim before Lua setup and dispatches zero-argument hooks', function()
    assert(package.loaded['sybase.config'] == nil)
    assert(package.loaded['sybase.dadbod'] == nil)
    H.equal(fn['db#adapter#supports'](url, 'input'), 1)
    H.equal(fn['db#adapter#call'](url, 'input_extension', {}), 'sql')
    H.equal(fn['db#adapter#call'](url, 'output_extension', {}), 'dbout')
    owner = require 'sybase.dadbod'
    record = fn['db#url#parse'](url)
    parity 'input_extension'
    parity 'output_extension'
    H.equal(fn['db#adapter#dispatch'](url, 'canonicalize'), url)
    assert(package.loaded['sybase.config'] == nil)
end)

H.case('string and parsed URL argv, canonicalization and rewrite have direct Lua parity', function()
    for _, value in ipairs { url, record } do
        parity('canonicalize', value)
        parity('interactive', value)
        parity('with_database', value, 'other_$#')
        parity('with_database', value, 'unsafe;go')
        H.equal(hook('interactive', value), {
            'isql',
            '-S',
            'fixture:5000',
            '-U',
            'synthetic',
            '-P',
            'sentinel',
            '-J',
            'utf8',
            '-n',
            '-w',
            '32000',
        })
    end
    H.equal(hook('with_database', url, 'unsafe;go'), '')
end)

H.case('every autoload hook forwards arguments and return values to its single Lua owner', function()
    for name, args in pairs {
        canonicalize = { record },
        interactive = { record },
        input = { record, 'input.sql' },
        input_extension = {},
        output_extension = {},
        tables = { record },
        complete_database = { record },
        with_database = { record, 'target' },
        confirm_database = { record },
        objects = { record },
        source = { record, 'dbo.p' },
        _prepare = { { operation = 'databases' } },
        _decode = { { operation = 'databases' }, {}, 'frame', {} },
    } do
        local original = owner[name]
        local called = false
        owner[name] = function(...)
            called = true
            H.equal({ ... }, args)
            return { forwarded = true, empty_list = {}, empty_dict = vim.empty_dict() }
        end
        local ok, result = pcall(hook, name, unpack(args))
        owner[name] = original
        assert(ok, result)
        assert(called, name .. ' did not delegate')
        H.equal(result, { forwarded = true, empty_list = {}, empty_dict = vim.empty_dict() })
    end
end)

H.case('binary input copying preserves original bytes, CR and sqsh go semantics', function()
    local input = fn.tempname()
    local original = { 'select 1\r', ' Go ', 'select 2', '' }
    fn.writefile(original, input, 'b')
    for _, client in ipairs { 'isql', 'sqsh' } do
        vim.g.db_sybase_client = client
        for _, value in ipairs { url, record } do
            local bridge, direct = hook('input', value, input), owner.input(value, input)
            H.equal(vim.list_slice(bridge, 1, #bridge - 1), vim.list_slice(direct, 1, #direct - 1))
            assert(bridge[#bridge] ~= input and direct[#direct] ~= input)
            local expected = { 'use target', 'select 1\r', client == 'sqsh' and '\\go' or ' Go ', 'select 2', '' }
            H.equal(fn.readfile(bridge[#bridge], 'b'), expected)
            H.equal(fn.readfile(direct[#direct], 'b'), expected)
            H.equal(fn.readfile(input, 'b'), original)
        end
    end
    vim.g.db_sybase_client = 'isql'
    local no_db = vim.tbl_extend('force', record, { path = '/' })
    H.equal(hook('input', no_db, input)[#hook('input', no_db, input)], input)
    parity('input', url, input .. '-missing')
end)

-- Replace the same Dadbod boundary used by the existing legacy fixtures. This
-- keeps queries synchronous/interceptable without spawning a client or shell.
local saved_systemlist = fn['db#systemlist']
local canned, captured = {}, {}
fn['db#systemlist'] = function(cmd, batch)
    captured[#captured + 1] = { cmd = cmd, batch = batch }
    return vim.deepcopy(canned)
end
vim.g.db_sybase_client = { vim.v.progpath }

H.case('listing types, final tilde and unknown count cross as Vim booleans/lists/dictionaries', function()
    for _, lines in ipairs {
        {},
        { 'DCNT~0' },
        { 'DDB~target', 'DOBJ~dbo.a~b~SF', 'DOBJ~p~P ', 'DOBJ~tr~IT', 'DOBJ~odd~SQ', 'DCNT~7' },
        { 'DDB~target', 'DOBJ~broken', 'Msg 911, Level 16', 'DCNT~invalid' },
    } do
        canned = lines
        parity('objects', url)
        parity('objects', record)
        local listing = hook('objects', url)
        H.equal(fn.type(listing), fn.type(vim.empty_dict()))
        H.equal(fn.type(listing.rows), fn.type {})
        -- Evaluate on the Vim side, not after Lua has coerced a numeric result.
        H.equal(
            vim.api.nvim_eval "type(db#adapter#sybase#objects('sybase://fixture/target').count_known)",
            fn.type(true)
        )
        if #lines == 0 then
            H.equal(vim.api.nvim_eval "type(db#adapter#sybase#objects('sybase://fixture/target').rows)", fn.type {})
            H.equal(listing.count_known, false)
        elseif lines[1] == 'DCNT~0' then
            H.equal(listing.count_known, true)
        elseif #lines == 6 then
            H.equal(listing.rows[1], { database = 'target', name = 'dbo.a~b', kind = 'function' })
            H.equal(listing.excluded, 3)
        end
    end
end)

H.case('legacy confirmations preserve unknown string versus numeric absence and all outcomes', function()
    for _, test in ipairs {
        { {}, 'indeterminate', '' },
        { { 'DDB~other', 'DEX~0' }, 'rejected_absent', 0 },
        { { 'DDB~other', 'DEX~1' }, 'rejected_forbidden', 1 },
        { { 'DDB~TARGET' }, 'confirmed', 1 },
        { { 'DDB~target', 'DEX~0' }, 'confirmed', 0 },
    } do
        canned = test[1]
        for _, value in ipairs { url, record } do
            parity('confirm_database', value)
            local result = hook('confirm_database', value)
            H.equal(result.result, test[2])
            H.equal(result.exists, test[3])
            H.equal(fn.type(result.exists), fn.type(test[3]))
        end
    end
    H.equal(hook('confirm_database', 'sybase://fixture/').result, 'no_database')
    vim.g.db_sybase_client = 'nvim-sybase-intentionally-absent-client'
    parity('objects', record)
    parity('source', record, 'dbo.p')
    parity('tables', record)
    parity('complete_database', record)
    parity('confirm_database', record)
    H.equal(hook('confirm_database', record).result, 'not_attempted')
    H.equal(vim.api.nvim_eval "type(db#adapter#sybase#source('sybase://fixture/target', 'p'))", fn.type {})
    vim.g.db_sybase_client = { vim.v.progpath }
end)

H.case('legacy tokens, SQL quoting and byte-based catalog chunks retain direct parity', function()
    canned = { 'one', ' two ', 'not a token', '', 'dbo.p' }
    parity('tables', url)
    parity('complete_database', record)
    assert(not table.concat(captured[#captured].batch, '\n'):find 'use target')
    H.equal(hook('tables', url), { 'one', 'two', 'dbo.p' })
    canned = { string.rep('x', 255) .. '~+', '終わり\r', '~ ', '' }
    vim.g.db_sybase_source_mode = 'catalog'
    for _, value in ipairs { url, record } do
        parity('source', value, "dbo.it's")
        H.equal(hook('source', value, "dbo.it's"), { string.rep('x', 255) .. '終わり' })
        assert(table.concat(captured[#captured].batch, '\n'):find("object_id('dbo.it''s')", 1, true))
    end
    vim.g.db_sybase_source_mode = 'showsql'
    canned =
        { '', '# Lines of Text', '---', '1', 'text', '---', 'use target', 'go', 'create procedure p as select 1', '' }
    parity('source', url, 'p')
    H.equal(hook('source', url, 'p'), { 'use target', 'go', 'create procedure p as select 1' })
    canned = { 'Msg 911, Level 16' }
    H.equal(hook('source', url, 'p'), {})
    parity('source', record, 'p')
    vim.g.db_sybase_source_mode = 'catalog'
    canned = { 'HIDDEN' }
    H.equal(hook('source', url, 'p'), {})
    parity('source', record, 'p')
end)

H.case('wizard preparation shares SQL, argv and invocation-specific frames without setup', function()
    for _, operation in ipairs { 'databases', 'confirm_database', 'source_ddl' } do
        for _, value in ipairs { url, record } do
            for _, object in ipairs { 'p', "dbo.名前'quoted" } do
                local req = { context = { url = value }, operation = operation, database = 'target', object = object }
                local bridge, direct = hook('_prepare', req), owner._prepare(req)
                H.equal(bridge.argv, direct.argv)
                H.equal(bridge.stdin:gsub(bridge.frame, '<frame>'), direct.stdin:gsub(direct.frame, '<frame>'))
                if operation == 'source_ddl' then
                    assert(bridge.frame ~= direct.frame)
                    assert(bridge.stdin:find("if db_name() = 'target'", 1, true))
                    assert(bridge.stdin:find(object:gsub("'", "''"), 1, true))
                end
            end
        end
    end
    parity('_decode', { operation = 'databases' }, {})
    parity('_decode', { operation = 'databases' }, { 'DDB~target' })
    parity('_decode', { operation = 'confirm_database', database = 'target' }, { 'DDB~TARGET', 'DEX~1' })
    H.equal(vim.api.nvim_eval "type(db#adapter#sybase#_decode({'operation': 'databases'}, []).names)", fn.type {})
end)

H.case('adversarial complete DDL is data across Lua and autoload with long Unicode chunks', function()
    local req = { context = { url = record }, operation = 'source_ddl', database = 'target', object = 'dbo.p' }
    local prepared = owner._prepare(req)
    local body = {
        'use target',
        'go',
        'drop procedure dbo.p',
        'go',
        '/*',
        'DSOURCE_BEGIN~',
        'DSOURCE_END~',
        'DSCOPE_ERROR~',
        'Msg 911, Level 16',
        'isql: not a failure',
        '*/',
        "select 'multiline",
        string.rep('名前', 300),
        "literal'",
        '',
        '-- final',
    }
    local out = { 'DSOURCE_BEGIN~' .. prepared.frame }
    vim.list_extend(out, body)
    out[#out + 1] = 'DSOURCE_END~' .. prepared.frame .. '~0~0'
    parity('_decode', req, out, prepared.frame, {})
    H.equal(owner._decode(req, out, prepared.frame).lines, body)
    H.equal(hook('_decode', req, out, prepared.frame).lines, body)
end)

H.case('invalid inputs and missing, duplicate, failed and stderr framing reject on both boundaries', function()
    local req = { context = { url = url }, operation = 'source_ddl', database = 'target', object = 'p' }
    local frame = owner._prepare(req).frame
    local begin, finish = 'DSOURCE_BEGIN~' .. frame, 'DSOURCE_END~' .. frame .. '~0~0'
    for _, out in ipairs {
        {},
        { begin, 'partial' },
        { 'partial', finish },
        { begin, 'data', finish, finish },
        { begin, begin, 'data', finish },
        { begin, 'data', 'DSOURCE_END~' .. frame .. '~1~0' },
        { begin, 'data', finish, 'Msg 911, Level 16' },
        { 'DSCOPE_ERROR~' .. frame },
    } do
        assert(not pcall(owner._decode, req, out, frame))
        assert(not pcall(hook, '_decode', req, out, frame))
    end
    for _, call in ipairs {
        { '_decode', req, { begin, 'data', finish }, frame, { 'isql: failed' } },
        { '_decode', req, { begin, 'data', finish } },
        { '_decode', { operation = 'unknown' }, {} },
        { '_decode', { operation = 'confirm_database', database = 'target' }, { 'DEX~0' } },
        { '_prepare', vim.tbl_extend('force', req, { database = 'unsafe;go' }) },
        { '_prepare', vim.tbl_extend('force', req, { object = 'p\ngo' }) },
        { '_prepare', vim.tbl_extend('force', req, { object = 'p\0go' }) },
        { '_prepare', vim.tbl_extend('force', req, { object = ' \t' }) },
        { '_prepare', vim.tbl_extend('force', req, { context = { url = 'postgres://fixture/target' } }) },
        { 'interactive', 'not a URL' },
    } do
        assert(not pcall(owner[call[1]], unpack(call, 2)), vim.inspect(call))
        assert(not pcall(hook, unpack(call)), vim.inspect(call))
    end
end)

H.case('case-sensitive protocol checks stay independent of editor ignorecase', function()
    vim.o.ignorecase = true
    local req = { context = { url = url }, operation = 'source_ddl', database = 'target', object = 'p' }
    local frame = owner._prepare(req).frame
    local out = { 'msg 911, Level 16', 'DSOURCE_BEGIN~' .. frame, 'select 1', 'DSOURCE_END~' .. frame .. '~0~0' }
    parity('_decode', req, out, frame)
    H.equal(owner._decode(req, out, frame).lines, { 'select 1' })
    assert(not pcall(owner._decode, req, out, frame:upper()))
    assert(not pcall(hook, '_decode', req, out, frame:upper()))
    assert(not pcall(owner._decode, req, out, frame, { 'ISQL: client failure' }))
    vim.o.ignorecase = false
end)

fn['db#systemlist'] = saved_systemlist
