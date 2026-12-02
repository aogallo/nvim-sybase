-- Migrated argv and confirmation regressions. The confirmation client is the
-- selected Neovim executing the Lua fixture, not a platform-specific shell.
local H = require 'tests.helpers'
local root = vim.fs.dirname(vim.fs.dirname(vim.fs.dirname(debug.getinfo(1, 'S').source:sub(2))))
local url = { scheme = 'sybase', user = 'u', password = 'p', host = 'h', port = '5000', path = '/db', params = {} }
local interactive = vim.fn['db#adapter#sybase#interactive']
local input = vim.fn['db#adapter#sybase#input']
local function check(ok, name, got, want)
    H.case(name, function()
        assert(ok, vim.inspect { actual = got, expected = want })
    end)
end
local default = interactive(url)
check(default[1] == 'isql', 'default client is isql on every platform', default[1], 'isql')
vim.g.db_sybase_client = 'isql'
local isql_base = { 'isql', '-S', 'h:5000', '-U', 'u', '-P', 'p', '-n', '-w', '32000' }
H.case('isql interactive argv (no -D, table flags)', function()
    H.equal(interactive(url), isql_base)
end)
H.case('isql interactive argv honors server name without port', function()
    H.equal(
        interactive { scheme = 'sybase', user = 'u', password = 'p', host = 'dev', path = '/db', params = {} },
        { 'isql', '-S', 'dev', '-U', 'u', '-P', 'p', '-n', '-w', '32000' }
    )
end)
local infile = vim.fn.tempname() .. '.sql'
local batch = { 'select 1', 'go', ' GO ', 'print 2', 'go' }
vim.fn.writefile(batch, infile)
local isql_input = input(url, infile)
H.case('isql input argv prefix (no -D, table flags)', function()
    H.equal(
        vim.list_slice(isql_input, 1, 11),
        { 'isql', '-S', 'h:5000', '-U', 'u', '-P', 'p', '-n', '-w', '32000', '-i' }
    )
end)
H.case('isql input copy prepends use db', function()
    H.equal(vim.fn.readfile(isql_input[#isql_input]), { 'use db', 'select 1', 'go', ' GO ', 'print 2', 'go' })
end)
vim.g.db_sybase_client = 'sqsh'
H.case('sqsh interactive argv (no -D)', function()
    H.equal(interactive(url), { 'sqsh', '-S', 'h:5000', '-U', 'u', '-P', 'p', '-L', 'semicolon_hack=false' })
end)
local sqsh_input = input(url, infile)
H.case('sqsh input argv prefix', function()
    H.equal(
        vim.list_slice(sqsh_input, 1, 10),
        { 'sqsh', '-S', 'h:5000', '-U', 'u', '-P', 'p', '-L', 'semicolon_hack=false', '-i' }
    )
end)
H.case('sqsh input transformed copy (use db + go -> \\go)', function()
    H.equal(vim.fn.readfile(sqsh_input[#sqsh_input]), { 'use db', 'select 1', '\\go', '\\go', 'print 2', '\\go' })
end)
H.case('sqsh input leaves original file untouched', function()
    H.equal(vim.fn.readfile(infile), batch)
end)
local missing_probe = vim.fn.tempname() .. '.nope.sql'
H.case('sqsh input probe passes missing temp through', function()
    H.equal(
        input(url, missing_probe),
        { 'sqsh', '-S', 'h:5000', '-U', 'u', '-P', 'p', '-L', 'semicolon_hack=false', '-i', missing_probe }
    )
end)
H.case('no-db URL omits -D and use lines', function()
    H.equal(
        interactive { scheme = 'sybase', user = 'u', password = 'p', host = 'h', port = '5000', path = '/', params = {} },
        { 'sqsh', '-S', 'h:5000', '-U', 'u', '-P', 'p', '-L', 'semicolon_hack=false' }
    )
end)

local confirm = vim.fn['db#adapter#sybase#confirm_database']
local function confirm_returns(probe)
    local path = vim.fn.tempname()
    vim.fn.writefile(probe, path)
    vim.g.db_sybase_client = {
        vim.v.progpath,
        '--headless',
        '-u',
        'NONE',
        '-l',
        root .. '/tests/fixtures/fake_isql.lua',
        'canned',
        path,
    }
    return confirm { scheme = 'sybase', host = 'h', path = '/target', params = {} }
end
local unknown = confirm_returns { 'DDB~other_db' }
check(
    unknown.result == 'indeterminate',
    "an unreadable probe is 'indeterminate', not absent",
    unknown.result,
    'indeterminate'
)
check(type(unknown.exists) == 'string', 'an unreadable probe keeps exists as a String', type(unknown.exists), 'string')
check(
    unknown.reason ~= nil and unknown.reason ~= '',
    'an indeterminate outcome carries a reason',
    unknown.reason,
    'reason'
)
check(
    unknown.reason:find('does not exist', 1, true) == nil and unknown.reason:find('could not enter', 1, true) == nil,
    'an indeterminate reason names neither absence nor refusal',
    unknown.reason,
    'neither'
)
local absent = confirm_returns { 'DDB~other_db', 'DEX~0' }
check(
    absent.result == 'rejected_absent',
    'a completed probe reporting zero is absent',
    absent.result,
    'rejected_absent'
)
check(absent.exists == 0, 'a completed probe reporting zero keeps exists = 0', absent.exists, 0)
check(absent.reason ~= nil and absent.reason ~= '', 'an absent outcome carries a reason', absent.reason, 'reason')
local forbidden = confirm_returns { 'DDB~other_db', 'DEX~1' }
check(
    forbidden.result == 'rejected_forbidden',
    'a completed probe reporting one is forbidden',
    forbidden.result,
    'rejected_forbidden'
)
check(forbidden.exists == 1, 'a completed probe reporting one keeps exists = 1', forbidden.exists, 1)
check(
    forbidden.reason ~= nil and forbidden.reason ~= '',
    'a forbidden outcome carries a reason',
    forbidden.reason,
    'reason'
)
local confirmed = confirm_returns { 'DDB~target' }
check(confirmed.result == 'confirmed', 'a matching switch is confirmed', confirmed.result, 'confirmed')
check(confirmed.reason == '', 'a confirmed outcome carries no reason', confirmed.reason, '')
local no_db = confirm { scheme = 'sybase', host = 'h', path = '/', params = {} }
check(no_db.result == 'no_database', 'a URL without a database reports no_database', no_db.result, 'no_database')
check(no_db.reason ~= nil and no_db.reason ~= '', 'no_database carries a reason', no_db.reason, 'reason')
vim.g.db_sybase_client = nil
