local H = require 'tests.helpers'
local adapter = require 'sybase.adapter'
local root = vim.fs.dirname(vim.fs.dirname(debug.getinfo(1, 'S').source:sub(2)))
local fixture = root .. '/tests/fixtures/fake_isql.lua'
local fn = vim.fn
local url =
    { scheme = 'sybase', user = 'synthetic', password = 'synthetic', host = 'fixture', path = '/target', params = {} }
local function canned(lines)
    local path = fn.tempname()
    fn.writefile(lines, path)
    vim.g.db_sybase_client = { vim.v.progpath, '--headless', '-u', 'NONE', '-l', fixture, 'canned', path }
end

H.case('autoload, signatures and isql default', function()
    H.equal(fn['db#adapter#sybase#canonicalize'] 'sybase://fixture/target', 'sybase://fixture/target')
    H.equal(fn['db#adapter#sybase#input_extension'](), 'sql')
    H.equal(fn['db#adapter#sybase#output_extension'](), 'dbout')
    H.equal(fn['db#adapter#sybase#interactive'](url)[1], 'isql')
end)

H.case('char(2), final tilde and all recognized kinds', function()
    canned {
        'DDB~target',
        'DOBJ~a~b~U ',
        'DOBJ~view~V ',
        'DOBJ~proc~P ',
        'DOBJ~scalar~SF',
        'DOBJ~trigger~TR',
        'DOBJ~extended~XP',
        'DOBJ~instead~IT',
        'DOBJ~unknown~SQ',
        'DCNT~8',
    }
    local listing = fn['db#adapter#sybase#objects'](url)
    H.equal(#listing.rows, 8)
    H.equal(listing.rows[1], { name = 'a~b', kind = 'table', database = 'target' })
    H.equal(listing.rows[4].kind, 'function')
    H.equal(listing.rows[5].kind, 'trigger')
    H.equal(listing.rows[8].kind, 'SQ')
    H.equal(listing.count_known, true)
end)

H.case('unknown count is distinct from proven zero', function()
    canned { 'DDB~target' }
    local unknown = fn['db#adapter#sybase#objects'](url)
    H.equal(unknown.count_known, false)
    H.equal(unknown.reported, 0)
    canned { 'DDB~target', 'DCNT~0' }
    H.equal(fn['db#adapter#sybase#objects'](url).count_known, true)
end)

H.case('confirmation keeps sentinel types and absence distinctions', function()
    for _, test in ipairs {
        { { 'DDB~other' }, 'indeterminate', '' },
        { { 'DDB~other', 'DEX~0' }, 'rejected_absent', 0 },
        { { 'DDB~other', 'DEX~1' }, 'rejected_forbidden', 1 },
        { { 'DDB~TARGET', 'DEX~1' }, 'confirmed', 1 },
    } do
        canned(test[1])
        local result = fn['db#adapter#sybase#confirm_database'](url)
        H.equal(result.result, test[2])
        H.equal(result.exists, test[3])
    end
end)

H.case('catalog continuations and opt-in legacy showsql', function()
    canned { 'create procedure p as~+', ' select 1', '~ ' }
    vim.g.db_sybase_source_mode = 'catalog'
    H.equal(fn['db#adapter#sybase#source'](url, 'p'), { 'create procedure p as select 1' })
    canned { '# Lines of Text', '----', '1', 'text', '----', 'use target', 'go', 'drop procedure p', 'go' }
    vim.g.db_sybase_source_mode = 'showsql'
    H.equal(fn['db#adapter#sybase#source'](url, 'p'), { 'use target', 'go', 'drop procedure p', 'go' })
    vim.g.db_sybase_source_mode = nil
end)

H.case('DDL scope, escaping, framing and invalid inputs', function()
    local req = { operation = 'source_ddl', context = { url = url }, database = 'target', object = "dbo.it's_name" }
    local prepared = fn['db#adapter#sybase#_prepare'](req)
    local sql = prepared.stdin
    assert(sql:find('use [target]', 1, true))
    assert(sql:find("if db_name() = 'target'", 1, true))
    assert(sql:find("'dbo.it''s_name', null, null, 'showsql,ddlgen'", 1, true))
    local decoded = fn['db#adapter#sybase#_decode'](req, {
        'client banner',
        'DSOURCE_BEGIN~' .. prepared.frame,
        'use target',
        'go',
        'drop procedure p',
        'go',
        '-- preserved comment',
        '123',
        'create procedure p as select 1',
        'DSOURCE_END~' .. prepared.frame .. '~0~0',
        'client footer',
    }, prepared.frame)
    H.equal(decoded.lines, {
        'use target',
        'go',
        'drop procedure p',
        'go',
        '-- preserved comment',
        '123',
        'create procedure p as select 1',
    })
    assert(not pcall(fn['db#adapter#sybase#_decode'], req, { 'DSCOPE_ERROR~' .. prepared.frame }, prepared.frame))
    assert(
        not pcall(
            fn['db#adapter#sybase#_decode'],
            req,
            { 'DSOURCE_BEGIN~' .. prepared.frame, 'partial' },
            prepared.frame
        )
    )
    assert(not adapter.valid_database 'target;drop')
    assert(not adapter.valid_object 'p\ngo\n')
    assert(not adapter.valid_object 'p\0x')
end)

H.case('DDL comments and multiline strings preserve all fixed framing and diagnostic-looking body text', function()
    local req = { operation = 'source_ddl', context = { url = url }, database = 'target', object = 'dbo.p' }
    local prepared = fn['db#adapter#sybase#_prepare'](req)
    local again = fn['db#adapter#sybase#_prepare'](req)
    assert(prepared.frame ~= again.frame)
    local lines = { 'use target', 'go', 'drop procedure dbo.p', 'go', 'create procedure dbo.p as', '/*' }
    local tokens = {
        'DSOURCE_BEGIN~',
        'DSOURCE_END~',
        'DSCOPE_ERROR~',
        'DDB~other',
        'DOBJ~p~P',
        'DCNT~0',
        'DEX~0',
        'Msg 911, Level 16, State 1:',
        'isql: diagnostic-looking SQL data',
        'sqsh: SQL data',
        '123',
    }
    vim.list_extend(lines, tokens)
    vim.list_extend(lines, { '*/', "select 'multiline" })
    vim.list_extend(lines, tokens)
    vim.list_extend(lines, { "literal'", '-- complete final line', '' })
    local out = { 'DSOURCE_BEGIN~' .. prepared.frame }
    vim.list_extend(out, lines)
    out[#out + 1] = 'DSOURCE_END~' .. prepared.frame .. '~0~0'
    H.equal(fn['db#adapter#sybase#_decode'](req, out, prepared.frame).lines, lines)
end)

H.case('incomplete, duplicate and ambiguous DDL framing fails closed', function()
    local req = { operation = 'source_ddl', context = { url = url }, database = 'target', object = 'dbo.p' }
    local prepared = fn['db#adapter#sybase#_prepare'](req)
    local begin = 'DSOURCE_BEGIN~' .. prepared.frame
    local finish = 'DSOURCE_END~' .. prepared.frame .. '~0~0'
    for _, out in ipairs {
        {},
        { begin, 'partial' },
        { 'partial', finish },
        { begin, begin, 'partial', finish },
        { begin, 'partial', finish, finish },
        { finish, begin, 'partial', finish },
        { begin, 'partial', finish, begin, 'remaining source', finish },
        { 'DSOURCE_BEGIN~', 'partial', 'DSOURCE_END~' },
        { begin, 'partial', 'DSOURCE_END~' .. prepared.frame .. '~' },
    } do
        assert(not pcall(fn['db#adapter#sybase#_decode'], req, out, prepared.frame), vim.inspect(out))
    end
end)

H.case('out-of-body and stderr failures plus failed procedure status reject otherwise complete DDL', function()
    local req = { operation = 'source_ddl', context = { url = url }, database = 'target', object = 'dbo.p' }
    local prepared = fn['db#adapter#sybase#_prepare'](req)
    local begin = 'DSOURCE_BEGIN~' .. prepared.frame
    local finish = 'DSOURCE_END~' .. prepared.frame
    for _, out in ipairs {
        { 'Msg 911, Level 16, State 1:', begin, 'partial', finish .. '~0~0' },
        { begin, 'partial', finish .. '~0~0', 'isql: real failure' },
        { begin, 'Msg 15009, Level 16, State 1:', finish .. '~1~0' },
        { begin, 'partial', finish .. '~0~911' },
        { 'DSCOPE_ERROR~' .. prepared.frame },
    } do
        assert(not pcall(fn['db#adapter#sybase#_decode'], req, out, prepared.frame))
    end
    assert(
        not pcall(
            fn['db#adapter#sybase#_decode'],
            req,
            { begin, 'partial', finish .. '~0~0' },
            prepared.frame,
            { 'Msg 911, Level 16, State 1:' }
        )
    )
end)
