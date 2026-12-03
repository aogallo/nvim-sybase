-- Gate smoke test (specs/archive/2026-10-06-001-db-completion-gate).
--
-- The guarantee under test is that suggestion generation cannot reach the
-- database. The harness shadows vim_dadbod_completion#omni with a counting
-- override and models what blink.cmp does on each keystroke: ask the gate, and
-- only call the provider if it says yes.
--
-- That gives a differential rather than a vacuous zero -- the healthy-connection
-- control proves the harness really does reach the provider when the gate is
-- open, so a zero in the broken-connection case means the gate, not a broken
-- measurement (SC-002, SC-010, SC-011).
--
-- The optional completion provider is not installed. The real Dadbod
-- connection path is retained through a Lua fake client: db#connect() still
-- runs as shipped and every invocation is counted, with no shell script and no
-- database server.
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

local function clear_notices()
    notices = {}
end

local stub_set = function(mode)
    state:set_client(mode)
end

local function client_calls()
    return state:calls()
end

local function with_client(on)
    state:set_client(on and 'ok' or 'missing')
end

--------------------------------------------------------------------------------
-- Fixtures
--------------------------------------------------------------------------------

local reachable = 'sybase://u:p@healthy:5000/reachable_db'
local no_client = 'sybase://u:p@noclient:5000/no_client_db'
local bad_listing = 'sybase://u:p@badlist:5000/bad_listing_db'

local function sql_buffer(url)
    local bufnr = vim.api.nvim_create_buf(false, true)
    vim.api.nvim_buf_set_name(bufnr, 'scratch:' .. bufnr .. '.sql')
    vim.api.nvim_set_current_buf(bufnr)
    vim.bo[bufnr].filetype = 'sql'
    -- b:db is assigned last so FileType/BufEnter sees no connection. Each case
    -- reaches its first determination through the seam it means to exercise.
    if url then
        vim.b[bufnr].db = url
    end
    return bufnr
end

--- Model one keystroke exactly as blink.cmp performs it: ask the gate, and only
--- call the provider if the gate opens.
local function simulate_typing(n)
    local consulted, errors = 0, 0
    for _ = 1, n do
        if gate.enabled() then
            consulted = consulted + 1
            local ok = pcall(vim.fn['vim_dadbod_completion#omni'], 0, 'sel')
            if not ok then
                errors = errors + 1
            end
        end
    end
    return consulted, errors
end

--------------------------------------------------------------------------------
-- T011 — gate truth table
--------------------------------------------------------------------------------

local function gate_for(bufnr)
    gate._bind(bufnr)
    return gate.enabled()
end

vim.print '--- T011: gate truth table ---'

do
    local bufnr = sql_buffer(reachable)
    fail(gate_for(bufnr) == false, 'undetermined connection is closed', gate_for(bufnr), false)

    gate._force(reachable, 'usable')
    fail(gate.enabled() == true, 'usable connection is open', gate.enabled(), true)

    gate._force(reachable, 'warming')
    fail(gate.enabled() == false, 'warming connection is closed', gate.enabled(), false)

    gate._force(reachable, 'unusable')
    fail(gate.enabled() == false, 'unusable connection is closed', gate.enabled(), false)

    gate._force(reachable, 'undetermined')
    fail(gate.enabled() == false, 'undetermined is not readable as usable', gate.enabled(), false)
end

do
    local bufnr = sql_buffer(nil)
    fail(gate_for(bufnr) == false, 'SQL buffer without a connection stays closed', gate_for(bufnr), false)
end

do
    local bufnr = sql_buffer(reachable)
    gate._bind(bufnr)
    gate._force(reachable, 'usable')
    fail(gate.enabled() == true, 'gate open before toggling', gate.enabled(), true)
    gate._set_enabled(false)
    fail(gate.enabled() == false, 'switch off closes the gate', gate.enabled(), false)
    gate._set_enabled(true)
    fail(gate.enabled() == true, 'switch on reopens it', gate.enabled(), true)
end

--------------------------------------------------------------------------------
-- T012 — the differential: typing reaches the provider only when the gate opens
--------------------------------------------------------------------------------

vim.print '--- T012: what typing costs ---'

do
    with_client(true)
    stub_set 'ok'
    local bufnr = sql_buffer(reachable)
    gate._open(bufnr)
    fail(gate._state(reachable) == 'usable', 'control: the determination succeeds', gate._state(reachable), 'usable')

    local consulted, control_errors = simulate_typing(20)
    fail(consulted == 20, 'control: gate open means 20 of 20 keystrokes reach the provider', consulted, 20)
    fail(control_errors == 0, 'control: a healthy connection raises nothing', control_errors, 0)
end

do
    with_client(false)
    local bufnr = sql_buffer(no_client)
    gate._bind(bufnr)
    gate._force(no_client, 'usable') -- defeat the gate to measure the old path

    local consulted, errors = simulate_typing(20)
    fail(consulted == 20, 'ungated: the provider is consulted on every keystroke', consulted, 20)
    fail(errors == 20, 'ungated: every keystroke raises the connection error', errors, 20)
end

do
    with_client(false)
    local bufnr = sql_buffer(no_client)
    gate._bind(bufnr)
    gate._force(no_client, 'unusable')

    local consulted, errors = simulate_typing(50)
    fail(consulted == 0, 'gated: 50 keystrokes consult the provider zero times', consulted, 0)
    fail(errors == 0, 'gated: 50 keystrokes raise zero errors', errors, 0)
    fail(gate.enabled() == false, 'gate stays closed while typing', gate.enabled(), false)
end

do
    with_client(true)
    stub_set 'fail'
    local bufnr = sql_buffer(bad_listing)
    local before = client_calls()
    gate._open(bufnr)
    fail(client_calls() == before + 1, 'a determination costs exactly one client call', client_calls() - before, 1)
    fail(
        gate._state(bad_listing) == 'unusable',
        'an unreachable connection is marked unusable',
        gate._state(bad_listing),
        'unusable'
    )

    local settled = client_calls()
    simulate_typing(50)
    fail(client_calls() == settled, '50 keystrokes after a failure cost zero client calls', client_calls() - settled, 0)
end

do
    with_client(true)
    stub_set 'empty'
    local connection = 'sybase://u:p@empt:5000/empty_listing_db'
    local bufnr = sql_buffer(connection)
    gate._open(bufnr)
    fail(
        gate._state(connection) == 'usable',
        'a healthy connection with an empty listing is usable',
        gate._state(connection),
        'usable'
    )
    fail(gate.enabled() == true, 'gate open on the empty listing', gate.enabled(), true)
end

--------------------------------------------------------------------------------
-- T013 — buffer immutability and plugin surface
--------------------------------------------------------------------------------

vim.print '--- T013: buffer untouched, host wiring intact ---'

do
    with_client(false)
    local bufnr = sql_buffer(no_client)
    local text = { 'select name from sysobjects', 'where type = "U"' }
    vim.api.nvim_buf_set_lines(bufnr, 0, -1, false, text)
    local modified_before = vim.bo[bufnr].modified
    local db_before = vim.b[bufnr].db

    gate._open(bufnr)
    simulate_typing(50)

    fail(vim.bo[bufnr].filetype == 'sql', 'filetype unchanged', vim.bo[bufnr].filetype, 'sql')
    fail(
        vim.deep_equal(vim.api.nvim_buf_get_lines(bufnr, 0, -1, false), text),
        'buffer text unchanged',
        vim.api.nvim_buf_get_lines(bufnr, 0, -1, false),
        text
    )
    fail(vim.b[bufnr].db == db_before, 'b:db unchanged', vim.b[bufnr].db, db_before)
    fail(vim.bo[bufnr].modified == modified_before, 'unsaved state unchanged', vim.bo[bufnr].modified, modified_before)
end

do
    local module = debug.getinfo(gate.setup, 'S').source:sub(2)
    local source = table.concat(vim.fn.readfile(module), '\n')
    local imports_engine = source:find("require 'blink", 1, true) ~= nil
        or source:find('require "blink', 1, true) ~= nil
        or source:find("require('blink", 1, true) ~= nil
        or source:find('require("blink', 1, true) ~= nil
    fail(imports_engine == false, 'completion module imports no completion engine', imports_engine, false)
    local installs_map = source:find('nvim_set_keymap', 1, true) ~= nil
        or source:find('nvim_buf_set_keymap', 1, true) ~= nil
    fail(installs_map == false, 'completion module installs no default keymap', installs_map, false)
    local seams = type(gate.enabled) == 'function'
        and type(gate.toggle) == 'function'
        and type(gate.refresh) == 'function'
    fail(seams == true, 'facade seams are exposed for host wiring', seams, true)
end

--------------------------------------------------------------------------------
-- T024 / T025 — one notice per connection, no cross-talk (US3)
--------------------------------------------------------------------------------

vim.print '--- T024/T025: notice discipline and per-connection scoping ---'

do
    clear_notices()
    with_client(true)

    local function fail_one(connection)
        stub_set 'fail'
        local bufnr = sql_buffer(connection)
        gate._open(bufnr)
    end

    fail_one 'sybase://u:p@a:5000/db_a'
    fail_one 'sybase://u:p@b:5000/db_b'
    fail_one 'sybase://u:p@c:5000/db_c'
    fail_one 'sybase://u:p@a:5000/db_a'
    fail_one 'sybase://u:p@b:5000/db_b'
    fail_one 'sybase://u:p@c:5000/db_c'

    fail(#notices == 3, 'exactly one notice per failing connection', #notices, 3)

    local leaked = false
    for _, notice in ipairs(notices) do
        if notice.message:find 'sybase://' or notice.message:find 'u:p@' or notice.message:find '%-P ' then
            leaked = true
        end
    end
    fail(leaked == false, 'no notice contains a connection URL or client argv', leaked, false)

    local named = false
    for _, notice in ipairs(notices) do
        if notice.message:find 'db_a' then
            named = true
        end
    end
    fail(named == true, 'notice names the database', named, true)
end

do
    stub_set 'fail'
    local bad = sql_buffer 'sybase://u:p@down2:5000/bad_db'
    gate._open(bad)
    fail(
        gate._state 'sybase://u:p@down2:5000/bad_db' == 'unusable',
        'bad connection unusable',
        gate._state 'sybase://u:p@down2:5000/bad_db',
        'unusable'
    )

    stub_set 'ok'
    local good = sql_buffer 'sybase://u:p@good2:5000/good_db'
    gate._open(good)
    fail(
        gate._state 'sybase://u:p@good2:5000/good_db' == 'usable',
        'good connection usable',
        gate._state 'sybase://u:p@good2:5000/good_db',
        'usable'
    )
    fail(gate.enabled() == true, 'gate open on the good connection', gate.enabled(), true)

    vim.api.nvim_set_current_buf(bad)
    gate._bind(bad)
    fail(gate.enabled() == false, 'bad connection still closed', gate.enabled(), false)
end

--------------------------------------------------------------------------------
-- No writes
--------------------------------------------------------------------------------

vim.print '--- module writes no file ---'
do
    local module = debug.getinfo(gate.setup, 'S').source:sub(2)
    local source = table.concat(vim.fn.readfile(module), '\n')
    for _, forbidden in ipairs { 'writefile', 'io.open', 'vim.fn.mkdir', 'vim.uv.fs_' } do
        local used = source:find(forbidden, 1, true) ~= nil
        fail(used == false, 'module does not call ' .. forbidden, used, false)
    end
end

state:restore()
vim.notify = original_notify
vim.print 'ALL db_completion_smoke ASSERTIONS PASSED'
