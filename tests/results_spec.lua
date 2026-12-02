local H = require 'tests.helpers'
local results = require 'sybase.results'

results.setup()

local slot = results._current_slot()
local notices = {}
local original_notify = vim.notify
vim.notify = function(message, level)
    notices[#notices + 1] = { message = tostring(message), level = level }
end

local function clear_notices()
    notices = {}
end

local function seen(text)
    for _, notice in ipairs(notices) do
        if notice.message:find(text, 1, true) then
            return true
        end
    end
    return false
end

local function reset_slot()
    slot.outfile, slot.bufnr, slot.running = nil, nil, false
    slot.outcome, slot.lines, slot.query_buf = nil, nil, nil
end

local function fire(event, path)
    vim.api.nvim_exec_autocmds('User', { pattern = path .. '/' .. event, modeline = false })
end

local function fixture(lines)
    local path = vim.fn.tempname() .. '.dbout'
    vim.fn.writefile(lines, path)
    return path
end

local function close(win, bufnr, path)
    if win and vim.api.nvim_win_is_valid(win) then
        vim.api.nvim_win_close(win, true)
    end
    if bufnr and vim.api.nvim_buf_is_valid(bufnr) then
        vim.api.nvim_buf_delete(bufnr, { force = true })
    end
    if path then
        os.remove(path)
    end
end

H.case('focus existing result', function()
    reset_slot()
    local path = fixture { 'col1|col2', 'a|1' }
    vim.cmd.pedit(vim.fn.fnameescape(path))
    local result_buf = vim.fn.bufnr(path)
    local preview_win = vim.fn.win_findbuf(result_buf)[1]
    fire('DBExecutePost', path)

    local code_buf = vim.api.nvim_create_buf(true, true)
    local code_win = vim.api.nvim_open_win(code_buf, true, { split = 'right' })
    vim.api.nvim_set_current_win(code_win)
    clear_notices()

    local focused = results.show()
    H.equal(focused, preview_win)
    H.equal(vim.api.nvim_get_current_buf(), result_buf)
    H.equal(results.show(), focused)
    close(code_win, code_buf)
    close(preview_win, result_buf, path)
end)

H.case('reopen output with drawer options', function()
    reset_slot()
    local path = fixture { 'col1|col2', 'a|1' }
    fire('DBExecutePost', path)
    clear_notices()

    local reopened = results.show()
    assert(reopened and vim.api.nvim_win_is_valid(reopened))
    local bufnr = vim.api.nvim_win_get_buf(reopened)
    H.equal(vim.fn.bufname(bufnr), path)
    H.equal(vim.api.nvim_get_current_win(), reopened)
    H.equal(vim.bo[bufnr].buflisted, false)
    H.equal(vim.bo[bufnr].readonly, true)
    H.equal(vim.bo[bufnr].modifiable, false)
    H.equal(vim.bo[bufnr].bufhidden, 'delete')
    close(reopened, bufnr, path)
end)

H.case('no recorded result', function()
    reset_slot()
    clear_notices()
    H.equal(results.show(), nil)
    assert(seen 'no query result recorded yet')
    H.equal(#notices, 1)
end)

H.case('running result is not summoned', function()
    reset_slot()
    slot.running = true
    clear_notices()
    H.equal(results.show(), nil)
    assert(seen 'query still running')
    H.equal(#notices, 1)
end)

H.case('disappeared output warns once', function()
    reset_slot()
    local missing = vim.fn.tempname() .. '.dbout'
    slot.outfile = missing
    clear_notices()
    local before = #vim.api.nvim_list_bufs()
    H.equal(results.show(), nil)
    assert(seen 'output file no longer exists')
    H.equal(#notices, 1)
    H.equal(#vim.api.nvim_list_bufs(), before)
end)

H.case('safe diagnostic is reported once', function()
    reset_slot()
    local path = fixture {
        'Msg 156, Level 15, State 1, Server srv, Line 1',
        "Incorrect syntax near the keyword 'FROM'.",
    }
    clear_notices()
    fire('DBExecutePost', path)
    assert(seen 'Incorrect syntax')
    H.equal(#notices, 1)
    fire('DBExecutePost', path)
    H.equal(#notices, 1)
    H.equal(slot.lines, vim.fn.readfile(path))
    H.equal(slot.outcome.kind, 'failed')
    close(nil, vim.fn.bufnr(path), path)
end)

vim.notify = original_notify
