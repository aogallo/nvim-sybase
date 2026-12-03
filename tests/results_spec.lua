-- results component spec: the rendered view (composition, realignment, row
-- count, complaint block) and the summon paths, plus the diagnostics contract
-- that must keep its shape.
--
-- Every case drives the recorded slot through the same dadbod `User`
-- autocmds the plugin listens to, then reads the view buffer back. No client,
-- no server and no plugins are involved.
local H = require 'tests.helpers'
local results = require 'sybase.results'
local sybase = require 'sybase'

results.setup()

local root = vim.fs.dirname(vim.fs.dirname(debug.getinfo(1, 'S').source:sub(2)))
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
    if slot.view and vim.api.nvim_buf_is_valid(slot.view) then
        vim.api.nvim_buf_delete(slot.view, { force = true })
    end
    slot.outfile, slot.bufnr, slot.running = nil, nil, false
    slot.outcome, slot.lines, slot.query_buf = nil, nil, nil
    slot.view, slot.view_outfile = nil, nil
end

local function fire(event, path)
    vim.api.nvim_exec_autocmds('User', { pattern = path .. '/' .. event, modeline = false })
end

local function fixture(lines)
    local path = vim.fn.tempname() .. '.dbout'
    vim.fn.writefile(lines, path)
    return path
end

local function view_lines(win)
    return vim.api.nvim_buf_get_lines(vim.api.nvim_win_get_buf(win), 0, -1, false)
end

local function find_line(lines, text)
    for i, line in ipairs(lines) do
        if line:find(text, 1, true) then
            return i
        end
    end
    return nil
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

H.case('SybaseResults is registered and documented', function()
    H.equal(sybase.register_commands(), true)
    assert(vim.api.nvim_get_commands({}).SybaseResults, 'Missing command SybaseResults')
    local readme = table.concat(vim.fn.readfile(root .. '/README.md'), '\n')
    local help = table.concat(vim.fn.readfile(root .. '/doc/sybase.txt'), '\n')
    assert(readme:find(':SybaseResults', 1, true), 'README missing :SybaseResults')
    assert(help:find(':SybaseResults', 1, true), 'Help missing :SybaseResults')
end)

H.case('table realigns each column to its widest content', function()
    reset_slot()
    local path = fixture { 'col1|col2', '----|----', 'a|1', 'bbbb|22' }
    fire('DBExecutePost', path)
    clear_notices()

    local win = results.show()
    assert(win and vim.api.nvim_win_is_valid(win))
    H.equal(view_lines(win), {
        'Result: 2 rows',
        'col1|col2',
        '----|----',
        'a   |1   ',
        'bbbb|22  ',
    })
    close(win, nil, path)
end)

H.case('default isql layout realigns on its space separator', function()
    reset_slot()
    local path = fixture {
        ' col1        col2',
        ' ----------- -----------',
        ' a           1',
        ' bbbbbbbbbb  22',
        ' ',
        '(2 rows affected)',
    }
    fire('DBExecutePost', path)
    clear_notices()

    local win = results.show()
    assert(win and vim.api.nvim_win_is_valid(win))
    local lines = view_lines(win)
    H.equal(lines[1], 'Result: 2 rows · 2 rows affected')
    H.equal(lines[2], 'col1       col2')
    H.equal(lines[3], ('-'):rep(10) .. ' ' .. ('-'):rep(4))
    -- Every row starts its second column where the header does.
    H.equal(lines[2]:find('col2', 1, true), 12)
    H.equal(lines[4]:find('1', 1, true), 12)
    H.equal(lines[5]:find('22', 1, true), 12)
    close(win, nil, path)
end)

H.case('unrecognized shape is shown as text', function()
    reset_slot()
    local path = fixture { 'col1|col2', 'a|1', 'b|2' }
    fire('DBExecutePost', path)
    clear_notices()

    local win = results.show()
    assert(win and vim.api.nvim_win_is_valid(win))
    H.equal(view_lines(win), { 'Result: 3 rows', 'col1|col2', 'a|1', 'b|2' })
    close(win, nil, path)
end)

H.case('unreadable response keeps its text visible', function()
    reset_slot()
    local path = fixture { 'ct_something: not a shape we know' }
    fire('DBExecutePost', path)
    -- Model the listener's fail-closed outcome: no complaint, non-zero exit.
    results._store(slot, results.classify(vim.fn.readfile(path), { exit_status = 1 }))
    clear_notices()

    local win = results.show()
    assert(win and vim.api.nvim_win_is_valid(win))
    local lines = view_lines(win)
    H.equal(lines[1], 'Result: 1 row')
    H.equal(lines[2], 'ct_something: not a shape we know')
    close(win, nil, path)
end)

H.case('header without rows counts zero', function()
    reset_slot()
    local path = fixture { 'col1|col2', '----|----' }
    fire('DBExecutePost', path)
    clear_notices()

    local win = results.show()
    assert(win and vim.api.nvim_win_is_valid(win))
    H.equal(view_lines(win), { 'Result: 0 rows', 'col1|col2', '----|----' })
    close(win, nil, path)
end)

H.case('server complaint is shown above the rows', function()
    reset_slot()
    local path = fixture {
        'col1|col2',
        '----|----',
        'a|1',
        'Msg 50000, Level 16, State 1, Server srv, Line 2',
        'Divide by zero occurred.',
    }
    fire('DBExecutePost', path)
    clear_notices()

    local win = results.show()
    assert(win and vim.api.nvim_win_is_valid(win))
    local lines = view_lines(win)
    local error_at = find_line(lines, 'Server error')
    local header_at = find_line(lines, 'col1|col2')
    assert(error_at, 'Missing Server error heading')
    assert(header_at, 'Missing table header')
    assert(error_at < header_at, 'The complaint block must sit above the rows')
    assert(find_line(lines, 'Msg 50000, Level 16, State 1, Server srv, Line 2'), 'Missing complaint header')
    assert(find_line(lines, 'Divide by zero occurred.'), 'Missing complaint prose')
    H.equal(lines[1], 'Result: 1 row')
    H.equal(lines[error_at + 1], 'Msg 50000, Level 16, State 1, Server srv, Line 2')
    close(win, nil, path)
end)

H.case('cancelled run is a cancellation, not a server error', function()
    reset_slot()
    local path = fixture { 'col1|col2', '----|----', 'a|1' }
    fire('DBExecutePost', path)
    results._store(slot, results.classify(vim.fn.readfile(path), { cancelled = true }))
    clear_notices()

    local win = results.show()
    assert(win and vim.api.nvim_win_is_valid(win))
    local lines = view_lines(win)
    assert(find_line(lines, 'Query cancelled'), 'Missing cancellation heading')
    H.equal(find_line(lines, 'Server error'), nil)
    close(win, nil, path)
end)

H.case('live view is focused, not duplicated', function()
    reset_slot()
    local path = fixture { 'col1|col2', '----|----', 'a|1' }
    fire('DBExecutePost', path)
    clear_notices()

    local origin_row = vim.api.nvim_win_get_position(0)[1]
    local first = results.show()
    assert(first and vim.api.nvim_win_is_valid(first))
    H.equal(vim.api.nvim_win_get_position(first)[1] > origin_row, true)
    local bufnr = vim.api.nvim_win_get_buf(first)
    H.equal(vim.bo[bufnr].modified, false)
    H.equal(vim.bo[bufnr].modifiable, false)
    local after_first = #vim.api.nvim_list_bufs()

    local other = vim.api.nvim_create_buf(true, true)
    local other_win = vim.api.nvim_open_win(other, true, { split = 'right' })
    local second = results.show()
    H.equal(second, first)
    H.equal(vim.api.nvim_win_get_buf(second), bufnr)
    H.equal(#vim.api.nvim_list_bufs(), after_first + 1)
    H.equal(vim.bo[bufnr].readonly, true)
    H.equal(vim.bo[bufnr].modified, false)

    vim.api.nvim_win_close(other_win, true)
    vim.api.nvim_buf_delete(other, { force = true })
    close(first, bufnr, path)
end)

H.case('closed view is rebuilt from the output file', function()
    reset_slot()
    local path = fixture { 'col1|col2', '----|----', 'a|1' }
    fire('DBExecutePost', path)
    clear_notices()

    local first = results.show()
    local first_buf = vim.api.nvim_win_get_buf(first)
    vim.api.nvim_win_close(first, true)
    -- `bufhidden=delete` unloads the view: the buffer number survives, its text
    -- does not, so the rebuild has to come from the output file.
    H.equal(vim.api.nvim_buf_is_valid(first_buf), true)
    H.equal(vim.api.nvim_buf_is_loaded(first_buf), false)

    clear_notices()
    local rebuilt = results.show()
    assert(rebuilt and rebuilt ~= first)
    H.equal(vim.api.nvim_get_current_win(), rebuilt)
    H.equal(vim.api.nvim_win_get_buf(rebuilt), first_buf)
    local lines = view_lines(rebuilt)
    H.equal(lines[1], 'Result: 1 row')
    H.equal(lines[2], 'col1|col2')
    H.equal(vim.bo[vim.api.nvim_win_get_buf(rebuilt)].modified, false)
    H.equal(#notices, 0)
    close(rebuilt, nil, path)
end)

H.case('missing output file warns and opens nothing', function()
    reset_slot()
    slot.outfile = vim.fn.tempname() .. '.dbout'
    clear_notices()

    local before = #vim.api.nvim_list_bufs()
    H.equal(results.show(), nil)
    assert(seen 'output file no longer exists')
    H.equal(#notices, 1)
    H.equal(#vim.api.nvim_list_bufs(), before)
end)

H.case('view stays read-only and writes no file', function()
    reset_slot()
    local path = fixture { 'col1|col2', '----|----', 'a|1' }
    local on_disk = vim.fn.readfile(path)
    fire('DBExecutePost', path)
    clear_notices()

    local win = results.show()
    local bufnr = vim.api.nvim_win_get_buf(win)
    H.equal(vim.bo[bufnr].buftype, 'nofile')
    H.equal(vim.fn.bufname(bufnr), 'sybase://results')
    H.equal(vim.bo[bufnr].buflisted, false)
    H.equal(vim.bo[bufnr].readonly, true)
    H.equal(vim.bo[bufnr].modifiable, false)
    H.equal(vim.bo[bufnr].modified, false)
    H.equal(vim.bo[bufnr].bufhidden, 'delete')
    H.equal(vim.fn.readfile(path), on_disk)

    -- The classifier keeps counting data lines; the view counts table rows.
    H.equal(slot.outcome.row_count, 3)
    assert(find_line(view_lines(win), 'Result: 1 row'))
    close(win, nil, path)
end)

H.case('show_result opens the same view', function()
    reset_slot()
    local path = fixture { 'col1|col2', '----|----', 'a|1' }
    fire('DBExecutePost', path)

    local win = sybase.show_result()
    assert(type(win) == 'number' and vim.api.nvim_win_is_valid(win))
    H.equal(vim.fn.bufname(vim.api.nvim_win_get_buf(win)), 'sybase://results')
    close(win, nil, path)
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

H.case('a statement with no result set reports what it affected', function()
    reset_slot()
    local path = fixture { '', '(1 row affected)', '' }
    fire('DBExecutePost', path)
    clear_notices()

    local win = results.show()
    assert(win and vim.api.nvim_win_is_valid(win))
    local lines = view_lines(win)
    -- The trailer is the whole of the output, and it is a sentence about the
    -- statement, not a row of a table that has no header.
    H.equal(lines[1], '1 row affected')
    H.equal(#lines, 1)
    close(win, nil, path)
end)

H.case('a statement trailer rides the summary next to the row count', function()
    reset_slot()
    local path = fixture {
        'col1|col2',
        '----|----',
        'a   |1',
        'bbbb|22',
        '(2 rows affected)',
    }
    fire('DBExecutePost', path)
    clear_notices()

    local win = results.show()
    assert(win and vim.api.nvim_win_is_valid(win))
    local lines = view_lines(win)
    H.equal(lines[1], 'Result: 2 rows · 2 rows affected')
    -- The trailer never appears in the body.
    for i = 2, #lines do
        H.equal(lines[i]:find('rows affected', 1, true), nil)
    end
    close(win, nil, path)
end)

H.case('the preview buffer loses the statement trailer and the file keeps it', function()
    reset_slot()
    local path = fixture { 'col1|col2', '----|----', 'a   |1', '(1 row affected)' }
    -- dadbod's preview is a buffer over the output file; make one like it.
    local bufnr = vim.fn.bufadd(path)
    vim.fn.bufload(bufnr)
    vim.bo[bufnr].buflisted = false
    vim.bo[bufnr].readonly = true

    fire('DBExecutePost', path)
    clear_notices()

    for _, line in ipairs(vim.api.nvim_buf_get_lines(bufnr, 0, -1, false)) do
        H.equal(line:find('rows affected', 1, true), nil)
    end
    -- Rewriting the text must not leave the preview looking unsaved.
    H.equal(vim.bo[bufnr].modified, false)
    -- The file still carries it, so the view can report what was affected.
    H.equal(vim.fn.readfile(path), { 'col1|col2', '----|----', 'a   |1', '(1 row affected)' })

    local win = results.show()
    H.equal(view_lines(win)[1], 'Result: 1 row · 1 row affected')
    close(win, bufnr, path)
end)
