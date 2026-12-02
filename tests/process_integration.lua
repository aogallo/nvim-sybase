local H = require 'tests.helpers'
local process = require 'sybase.process'
local adapter = require 'sybase.adapter'
local root = vim.fs.dirname(vim.fs.dirname(debug.getinfo(1, 'S').source:sub(2)))
local fixture = root .. '/tests/fixtures/fake_isql.lua'
local function argv(mode, ...)
    return { vim.v.progpath, '--headless', '-u', 'NONE', '-l', fixture, mode, ... }
end
local function run(options)
    local outcome, calls = nil, 0
    local handle = process.start(options, function(result)
        assert(not vim.in_fast_event(), 'Callback must run on main loop')
        outcome, calls = result, calls + 1
    end)
    assert(outcome == nil, 'Callback ran before return')
    H.wait(function()
        return outcome ~= nil
    end)
    return outcome, handle, function()
        return calls
    end
end

H.case('direct argv preserves spaces, metacharacters and stdin', function()
    local executable = vim.fn.tempname() .. ' client with spaces' .. (vim.fn.has 'win32' == 1 and '.exe' or '')
    assert(vim.uv.fs_copyfile(vim.v.progpath, executable))
    local command = argv('echo', 'path with spaces', 'a;$(not-a-shell)')
    command[1] = executable
    local result = run { argv = command, stdin = 'select synthetic\n', timeout_ms = 1500 }
    assert(result.ok)
    local value = vim.json.decode(result.value.stdout)
    H.equal(value.args, { 'path with spaces', 'a;$(not-a-shell)' })
    H.equal(value.stdin, 'select synthetic\n')
end)

H.case('delayed client permits scheduled editor work before exit', function()
    local tick, done = false, false
    process.start({ argv = argv 'delay', stdin = '', timeout_ms = 1500 }, function(result)
        assert(result.ok and tick)
        done = true
    end)
    vim.schedule(function()
        assert(not done)
        tick = true
    end)
    H.wait(function()
        return done
    end)
end)

H.case('100 ms logical timeout is bounded and discards partial output', function()
    local started = vim.uv.hrtime()
    local result, handle, calls = run { argv = argv 'hang', stdin = '', timeout_ms = 100 }
    H.equal(result.error.code, 'E_TIMEOUT')
    assert(result.value == nil)
    assert((vim.uv.hrtime() - started) / 1e6 < 2000)
    handle.cancel()
    vim.wait(100, function()
        return false
    end)
    H.equal(calls(), 1)
end)

H.case('cancellation wins over late exit and completes once', function()
    local result, calls
    calls = 0
    local handle = process.start({ argv = argv 'delay', stdin = '', timeout_ms = 1500 }, function(value)
        result, calls = value, calls + 1
    end)
    handle.cancel()
    handle.cancel()
    H.wait(function()
        return result ~= nil
    end)
    H.equal(result.error.code, 'E_CANCELLED')
    vim.wait(300, function()
        return false
    end)
    H.equal(calls, 1)
end)

H.case('nonzero client exit yields a sanitized single failure', function()
    local result, handle, calls = run { argv = argv 'exit', stdin = '', timeout_ms = 1500 }
    H.equal(result.error.code, 'E_CLIENT_EXIT')
    assert(not vim.inspect(result):find('synthetic failure', 1, true))
    handle.cancel()
    H.equal(calls(), 1)
end)

local function execute(mode, lines)
    local prefix = argv(mode)
    if lines then
        local path = vim.fn.tempname()
        vim.fn.writefile(lines, path)
        prefix = argv(mode, path)
    end
    vim.g.db_sybase_client = prefix
    local result, calls = nil, 0
    adapter.execute({
        operation = 'source_ddl',
        context = { url = 'sybase://synthetic:synthetic@fixture/target' },
        database = 'target',
        object = 'dbo.p',
        timeout_ms = 1500,
    }, function(value)
        result, calls = value, calls + 1
    end)
    assert(result == nil)
    H.wait(function()
        return result ~= nil
    end)
    H.equal(calls, 1)
    return result
end

H.case('zero exit with server error is failure, not partial source', function()
    local result = execute 'server-error'
    H.equal(result.error.code, 'E_CLIENT_EXIT')
    assert(result.value == nil)
    assert(not vim.inspect(result):find('synthetic:synthetic', 1, true))
end)

H.case('retrieval session scope rejection never returns source', function()
    local result = execute 'scope-error'
    H.equal(result.error.code, 'E_DATABASE')
    assert(result.value == nil)
end)

H.case('complete DDL preserves preamble, comments and long lines', function()
    local lines = {
        'use target',
        'go',
        'drop procedure dbo.p',
        'go',
        'create procedure dbo.p as',
        '-- ' .. string.rep('x', 500),
        'select 1',
        'go',
    }
    local result = execute('canned-source', lines)
    assert(result.ok)
    H.equal(result.value.lines, lines)
end)
