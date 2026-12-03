local H = require 'tests.helpers'
local qb = require 'sybase.query_buffer'

vim.opt.hidden = true

local URL = 'sybase://synthetic:synthetic@fixture/app'

local function tail(bufnr)
    return vim.fn.fnamemodify(vim.api.nvim_buf_get_name(bufnr), ':t')
end

H.case('open tracks display name, binding and text', function()
    local lines = { 'create procedure dbo.p as', '  select 1', 'go' }
    local bufnr = qb.open(URL, 'dbo.p', lines, 'app')
    assert(vim.api.nvim_buf_is_valid(bufnr))
    H.equal(tail(bufnr), 'app.dbo.p.sql')
    H.equal(vim.b[bufnr].db, URL)
    H.equal(vim.bo[bufnr].filetype, 'sql')
    H.equal(vim.bo[bufnr].buflisted, true)
    H.equal(vim.api.nvim_buf_get_lines(bufnr, 0, -1, false), lines)
    H.equal(vim.api.nvim_get_current_buf(), bufnr)
end)

H.case('optional reopen handler is registered once', function()
    local calls = {}
    qb.setup(function(handler)
        calls[#calls + 1] = handler
    end)
    qb.setup(function()
        calls[#calls + 1] = 'duplicate'
    end)
    H.equal(#calls, 1)
    H.equal(type(calls[1]), 'function')
    local bufnr = qb.open(URL, 'reopen-handler', { 'select 1' }, 'app')
    calls[1](bufnr)
    assert(vim.api.nvim_buf_is_valid(bufnr))
end)

H.case('snapshot is restored into an empty matching buffer', function()
    local bufnr = qb.open(URL, 'restore', { 'first', 'second' }, 'app')
    qb.snapshot(bufnr)
    vim.api.nvim_buf_set_lines(bufnr, 0, -1, false, {})
    vim.b[bufnr].db = 'postgres://fixture/other'
    vim.bo[bufnr].filetype = 'text'
    qb.reopen(bufnr)
    H.equal(vim.api.nvim_buf_get_lines(bufnr, 0, -1, false), { 'first', 'second' })
    H.equal(vim.b[bufnr].db, URL)
    H.equal(vim.bo[bufnr].filetype, 'sql')
end)

H.case('live nonempty text wins over its snapshot', function()
    local bufnr = qb.open(URL, 'live', { 'snapshot' }, 'app')
    qb.snapshot(bufnr)
    vim.api.nvim_buf_set_lines(bufnr, 0, -1, false, { 'live', 'text' })
    qb.reopen(bufnr)
    H.equal(vim.api.nvim_buf_get_lines(bufnr, 0, -1, false), { 'live', 'text' })
end)

H.case('captured connection survives registry edits and removal', function()
    local bufnr = qb.open(URL, 'stable', { 'select 1' }, 'app')
    qb.snapshot(bufnr)
    vim.g.dbs = { app = 'sybase://synthetic:synthetic@fixture/changed' }
    vim.b[bufnr].db = 'sybase://synthetic:synthetic@fixture/changed'
    vim.api.nvim_buf_set_lines(bufnr, 0, -1, false, {})
    qb.reopen(bufnr)
    H.equal(vim.b[bufnr].db, URL)
    H.equal(vim.api.nvim_buf_get_lines(bufnr, 0, -1, false), { 'select 1' })
    vim.g.dbs = nil
    qb.reopen(bufnr)
    H.equal(vim.b[bufnr].db, URL)
end)

H.case('name collision allocations never raise and reclaim closed buffers', function()
    local first = qb.open(URL, 'collide', { 'one' }, 'app')
    local second = qb.open(URL, 'collide', { 'two' }, 'app')
    assert(first ~= second)
    H.equal(tail(first), 'app.collide.sql')
    H.equal(tail(second), 'app.collide.2.sql')
    vim.bo[first].buflisted = false
    local reclaimed = qb.open(URL, 'collide', { 'three' }, 'app')
    H.equal(reclaimed, first)
    H.equal(tail(reclaimed), 'app.collide.sql')
    H.equal(vim.bo[reclaimed].buflisted, true)
    H.equal(vim.api.nvim_buf_get_lines(reclaimed, 0, -1, false), { 'three' })
end)

H.case('forget drops the draft record and leaves the buffer untouched', function()
    local bufnr = qb.open(URL, 'forget', { 'select 1' }, 'app')
    qb.snapshot(bufnr)
    qb.forget(bufnr)
    -- The buffer itself is exactly as it was: name, text, connection, language.
    H.equal(tail(bufnr), 'app.forget.sql')
    H.equal(vim.api.nvim_buf_get_lines(bufnr, 0, -1, false), { 'select 1' })
    H.equal(vim.b[bufnr].db, URL)
    H.equal(vim.bo[bufnr].filetype, 'sql')
    qb.forget(bufnr) -- a second call is a no-op, not an error
    -- No record survives under either key: the snapshot has nowhere to go and
    -- reopen has nothing to restore, so the buffer keeps what it holds now.
    vim.api.nvim_buf_set_lines(bufnr, 0, -1, false, {})
    vim.bo[bufnr].filetype = 'text'
    qb.snapshot(bufnr)
    qb.reopen(bufnr)
    H.equal(vim.api.nvim_buf_get_lines(bufnr, 0, -1, false), { '' })
    H.equal(vim.bo[bufnr].filetype, 'text')
end)

H.case('a shared file name is not identity for forget or reopen', function()
    -- The save flow renames the buffer to its file, so it and a later draft of
    -- the same object can carry the same tail while both are alive. Acting on
    -- one must never reach the other's record.
    local saved = qb.open(URL, 'shared', { 'select 1' }, 'app')
    qb.forget(saved)
    vim.api.nvim_buf_set_name(saved, '/tmp/shared/app.shared.sql')
    H.equal(tail(saved), 'app.shared.sql')

    local draft = qb.open(URL, 'shared', { 'select 2' }, 'app')
    qb.snapshot(draft)
    H.equal(tail(draft), 'app.shared.sql')

    -- forget on the saved buffer finds no record of its own and leaves the live
    -- draft alone.
    qb.forget(saved)
    vim.api.nvim_buf_set_lines(draft, 0, -1, false, {})
    qb.reopen(draft)
    H.equal(vim.api.nvim_buf_get_lines(draft, 0, -1, false), { 'select 2' })

    -- reopen on the saved buffer does not inherit the draft's connection or
    -- language either.
    vim.bo[saved].filetype = 'text'
    vim.b[saved].db = 'sqlserver://sa@unit-other:1433/other_db'
    qb.reopen(saved)
    H.equal(vim.bo[saved].filetype, 'text')
    H.equal(vim.b[saved].db, 'sqlserver://sa@unit-other:1433/other_db')
end)
