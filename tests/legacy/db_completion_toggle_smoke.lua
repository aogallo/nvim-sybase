-- Toggle and recovery smoke test (specs/archive/2026-10-06-001-db-completion-gate).
--
-- Covers User Story 2 (the switch and its visible state), User Story 4 (both
-- recovery routes), and the notice discipline User Story 3 depends on.
--
-- The optional provider is replaced with a counting fixture; the real Dadbod
-- connection path is retained through the Lua fake client. No shell script,
-- optional plugin, database or live client is involved.
-- Exits with code 1 via :cquit on any assertion failure.

local function fail(ok, name, got, want)
    if ok then
        vim.print('PASS ' .. name)
        return
    end
    vim.print('FAIL ' .. name)
    vim.print('  got:  ' .. vim.inspect(got))
    vim.print('  want: ' .. vim.inspect(want))
    vim.cmd 'cquit'
end

--------------------------------------------------------------------------------
-- Harness
--------------------------------------------------------------------------------

local harness = require 'tests.fixtures.completion_harness'
local state = harness.setup()
local gate = require 'sybase.completion'
gate.setup()

local notices = {}
local original_notify = vim.notify
vim.notify = function(message, level, _opts)
    notices[#notices + 1] = { message = tostring(message), level = level }
end

local function reset_notices()
    notices = {}
end

local function notices_matching(pattern)
    local found = {}
    for _, notice in ipairs(notices) do
        if notice.message:find(pattern, 1, true) then
            found[#found + 1] = notice.message
        end
    end
    return found
end

local function stub_set(mode)
    state:set_client(mode)
end

local function stub_count()
    return state:calls()
end

--------------------------------------------------------------------------------
-- Fixtures
--------------------------------------------------------------------------------

local down = 'sybase://u:p@down:5000/toggle_down_db'
local back = 'sybase://u:p@back:5000/toggle_back_db'
local other = 'sybase://u:p@other:5000/toggle_other_db'

local function sql_buffer(url)
    local bufnr = vim.api.nvim_create_buf(false, true)
    vim.api.nvim_buf_set_name(bufnr, 'scratch:' .. bufnr .. '.sql')
    vim.api.nvim_set_current_buf(bufnr)
    vim.bo[bufnr].filetype = 'sql'
    if url then
        vim.b[bufnr].db = url
    end
    return bufnr
end

--------------------------------------------------------------------------------
-- T018 — toggling is reversible and announces itself exactly once per press
--------------------------------------------------------------------------------

vim.print '--- T018: toggle reversibility ---'

do
    gate._set_enabled(true)
    local start_count = gate._gate.change_count
    reset_notices()

    gate.toggle()
    fail(#notices == 1, 'one notice per toggle', #notices, 1)
    fail(gate._gate.enabled == false, 'switch is off', gate._gate.enabled, false)
    fail(
        notices[1].message:find 'off' ~= nil,
        'notice says which state it is now',
        notices[1].message,
        'contains "off"'
    )

    gate.toggle()
    fail(#notices == 2, 'two notices after two presses', #notices, 2)
    fail(gate._gate.enabled == true, 'starting state restored', gate._gate.enabled, true)
    fail(gate._gate.change_count == start_count + 2, 'one change per press', gate._gate.change_count - start_count, 2)

    local leaked = false
    for _, notice in ipairs(notices) do
        if notice.message:find 'sybase://' or notice.message:find 'u:p@' then
            leaked = true
        end
    end
    fail(leaked == false, 'no toggle notice contains a URL', leaked, false)
end

--------------------------------------------------------------------------------
-- T020 — the switch closes the gate for every connection, and spares the rest
--------------------------------------------------------------------------------

vim.print '--- T020: switch scope ---'

do
    stub_set 'ok'
    local healthy = sql_buffer(other)
    gate._open(healthy)
    fail(gate._state(other) == 'usable', 'healthy connection usable', gate._state(other), 'usable')
    fail(gate.enabled() == true, 'gate open for the healthy connection', gate.enabled(), true)

    gate._set_enabled(false)
    fail(gate.enabled() == false, 'switch off closes the gate', gate.enabled(), false)

    gate._set_enabled(true)
    local second = sql_buffer 'sybase://u:p@second:5000/toggle_second_db'
    gate._open(second)
    fail(
        gate._state 'sybase://u:p@second:5000/toggle_second_db' == 'usable',
        'second connection usable',
        gate._state 'sybase://u:p@second:5000/toggle_second_db',
        'usable'
    )
    fail(gate.enabled() == true, 'gate open again', gate.enabled(), true)
    fail(gate._state(other) == 'usable', 'switch left the ledger untouched', gate._state(other), 'usable')
end

--------------------------------------------------------------------------------
-- T019 — the keymap label tracks the live state
--------------------------------------------------------------------------------

vim.print '--- T019: label tracks state ---'

do
    local registered = {}
    package.loaded['which-key'] = {
        add = function(specs)
            for _, spec in ipairs(specs) do
                if spec[1] == '<leader>qc' and spec.desc then
                    registered[#registered + 1] = spec.desc
                end
            end
        end,
    }

    reset_notices()
    gate._set_enabled(true)
    gate.toggle()
    gate.toggle()
    package.loaded['which-key'] = nil

    local saw_on, saw_off = false, false
    for _, desc in ipairs(registered) do
        if desc:find('(on)', 1, true) then
            saw_on = true
        end
        if desc:find('(off)', 1, true) then
            saw_off = true
        end
    end
    fail(saw_off == true, 'label showed (off) while off', saw_off, true)
    fail(saw_on == true, 'label showed (on) after toggling back', saw_on, true)
    fail(registered[1]:find 'database:' ~= nil, 'label names its group', registered[1], 'contains "database:"')
end

--------------------------------------------------------------------------------
-- T029 / T030 / T032 — the explicit recovery route
--------------------------------------------------------------------------------

vim.print '--- T029/T030: DBCompletionRefresh ---'

do
    stub_set 'fail'
    local bufnr = sql_buffer(down)
    gate._open(bufnr)
    fail(gate._state(down) == 'unusable', 'connection starts unusable', gate._state(down), 'unusable')
    fail(gate.enabled() == false, 'gate closed while down', gate.enabled(), false)

    stub_set 'ok'
    local attempts_before = stub_count()
    gate.refresh()
    fail(gate._state(down) == 'usable', 'refresh reopened the connection', gate._state(down), 'usable')
    fail(gate.enabled() == true, 'gate open after refresh', gate.enabled(), true)
    fail(stub_count() > attempts_before, 'refresh made a new attempt', stub_count() > attempts_before, true)
end

do
    stub_set 'fail'
    local connection = 'sybase://u:p@still:5000/toggle_still_db'
    local bufnr = sql_buffer(connection)
    gate._open(bufnr)
    fail(gate._state(connection) == 'unusable', 'connection unusable', gate._state(connection), 'unusable')

    reset_notices()
    local attempts_before = stub_count()
    gate.refresh()
    fail(gate._state(connection) == 'unusable', 'still unusable after refresh', gate._state(connection), 'unusable')
    fail(stub_count() == attempts_before + 1, 'refresh attempted exactly once', stub_count() - attempts_before, 1)

    local failures = notices_matching 'unavailable'
    fail(#failures == 1, 'the still-down failure is reported once', #failures, 1)

    local framed_wrongly = false
    for _, message in ipairs(failures) do
        if message:lower():find 'completion error' or message:find 'stack traceback' then
            framed_wrongly = true
        end
    end
    fail(framed_wrongly == false, 'failure framed as the database, not the feature', framed_wrongly, false)
    local named = false
    for _, message in ipairs(failures) do
        if message:find 'toggle_still_db' then
            named = true
        end
    end
    fail(named == true, 'failure names the database', named, true)
end

do
    local bare = sql_buffer(nil)
    reset_notices()
    local attempts_before = stub_count()
    gate.refresh()
    fail(#notices == 1, 'one notice for an unbound buffer', #notices, 1)
    fail(stub_count() == attempts_before, 'no attempt for an unbound buffer', stub_count() - attempts_before, 0)
    fail(gate.enabled() == false, 'gate stays closed', gate.enabled(), false)
    local _ = bare
end

--------------------------------------------------------------------------------
-- T031 / T033 — the query-triggered recovery route
--------------------------------------------------------------------------------

vim.print '--- T031: DBExecutePre recovery ---'

do
    local query_event = vim.fn.tempname() .. '.dbout/DBExecutePre'
    local connection = 'sybase://u:p@query:5000/toggle_query_db'

    stub_set 'fail'
    local bufnr = sql_buffer(connection)
    gate._open(bufnr)
    fail(gate._state(connection) == 'unusable', 'connection unusable', gate._state(connection), 'unusable')

    local attempts_before = stub_count()
    vim.api.nvim_exec_autocmds('User', { pattern = query_event, modeline = false })
    fail(stub_count() == attempts_before + 1, 'query route attempted exactly once', stub_count() - attempts_before, 1)

    stub_set 'ok'
    local before_ok = stub_count()
    vim.api.nvim_exec_autocmds('User', { pattern = query_event, modeline = false })
    fail(gate._state(connection) == 'usable', 'query route reopened the connection', gate._state(connection), 'usable')
    fail(stub_count() > before_ok, 'query route made a new attempt', stub_count() > before_ok, true)

    local settled = stub_count()
    vim.api.nvim_exec_autocmds('User', { pattern = query_event, modeline = false })
    fail(stub_count() == settled, 'healthy connection is not re-probed', stub_count() - settled, 0)
end

--------------------------------------------------------------------------------
-- FR-020 — a recovery action changes no buffer state
--------------------------------------------------------------------------------

vim.print '--- buffer untouched by toggle/refresh ---'
do
    stub_set 'ok'
    local bufnr = sql_buffer(back)
    local text = { 'select count(*) from t' }
    vim.api.nvim_buf_set_lines(bufnr, 0, -1, false, text)
    local db_before = vim.b[bufnr].db

    gate._set_enabled(true)
    gate.toggle()
    gate.toggle()
    gate.refresh()

    fail(
        vim.deep_equal(vim.api.nvim_buf_get_lines(bufnr, 0, -1, false), text),
        'buffer text unchanged by toggle and refresh',
        vim.api.nvim_buf_get_lines(bufnr, 0, -1, false),
        text
    )
    fail(vim.b[bufnr].db == db_before, 'b:db unchanged', vim.b[bufnr].db, db_before)
    fail(vim.bo[bufnr].filetype == 'sql', 'filetype unchanged', vim.bo[bufnr].filetype, 'sql')
end

state:restore()
vim.notify = original_notify
vim.print 'ALL db_completion_toggle_smoke ASSERTIONS PASSED'
