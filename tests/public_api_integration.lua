-- Public-surface integration: runtime loading, real Dadbod discovery and setup
-- in a standalone editor with no private or optional plugins.
local H = require 'tests.helpers'

local sybase = require 'sybase'
local command_names = { 'SybaseObjects', 'SybaseSource', 'DBCompletionToggle', 'DBCompletionRefresh', 'SybaseCancel' }

local original_notify = vim.notify
local notices = {}

local function capture()
    notices = {}
    vim.notify = function(message, level)
        notices[#notices + 1] = { message = tostring(message), level = level }
    end
end

local function restore()
    vim.notify = original_notify
end

local function assert_non_error_notice(notice)
    assert(notice.level ~= vim.log.levels.ERROR, notice.message)
end

H.case('notification guard accepts INFO and rejects ERROR', function()
    local info_ok = pcall(assert_non_error_notice, { level = vim.log.levels.INFO, message = 'Synthetic progress' })
    H.equal(info_ok, true)
    local error_ok, err = pcall(assert_non_error_notice, {
        level = vim.log.levels.ERROR,
        message = 'Synthetic operation failure',
    })
    H.equal(error_ok, false)
    assert(tostring(err):find('Synthetic operation failure', 1, true))
end)

local function seen(text)
    for _, notice in ipairs(notices) do
        if notice.message:find(text, 1, true) then
            return true
        end
    end
    return false
end

sybase._reset_for_tests()

H.case('runtime loading registers commands without keymaps', function()
    H.equal(sybase._setup_state().done, false)
    local normal_before = #vim.api.nvim_get_keymap 'n'
    local visual_before = #vim.api.nvim_get_keymap 'v'
    capture()
    vim.cmd 'runtime plugin/sybase.lua'
    restore()
    H.equal(vim.g.loaded_sybase, 1)
    local commands = vim.api.nvim_get_commands {}
    for _, name in ipairs(command_names) do
        assert(commands[name], 'Missing command ' .. name)
    end
    H.equal(commands.SybaseObjects.nargs, '?')
    H.equal(commands.SybaseSource.nargs, '0')
    H.equal(commands.SybaseCancel.nargs, '0')
    H.equal(#vim.api.nvim_get_keymap 'n', normal_before)
    H.equal(#vim.api.nvim_get_keymap 'v', visual_before)
end)

H.case('plugin runtime file is idempotent', function()
    local before = vim.tbl_count(vim.api.nvim_get_commands {})
    capture()
    vim.cmd 'runtime plugin/sybase.lua'
    restore()
    H.equal(vim.g.loaded_sybase, 1)
    H.equal(vim.tbl_count(vim.api.nvim_get_commands {}), before)
    H.equal(sybase._setup_state().done, false)
end)

H.case('real Dadbod adapter autoload is reachable', function()
    local url = 'sybase://user:secret@localhost:5000/db'
    H.equal(#vim.api.nvim_get_runtime_file('autoload/db.vim', false) > 0, true)
    H.equal(vim.fn['db#adapter#dispatch'](url, 'canonicalize'), url)
    H.equal(vim.fn.exists '*db#adapter#sybase#input_extension', 1)
    H.equal(vim.fn['db#adapter#sybase#input_extension'](), 'sql')
end)

H.case('first action defers and bridges legacy configuration', function()
    local client = { '/opt/sybase/bin/isql', '-v' }
    vim.g.db_sybase_client = client
    vim.g.db_sybase_width = '99'
    vim.g.db_sybase_source_mode = 'showsql'
    capture()
    vim.cmd.DBCompletionToggle()
    restore()
    H.equal(sybase._setup_state().done, true)
    H.equal(vim.g.db_sybase_client, client)
    H.equal(vim.g.db_sybase_width, '99')
    H.equal(vim.g.db_sybase_source_mode, 'showsql')
    H.equal(sybase.completion_enabled(), false)
    assert(seen 'Database completion off')
end)

H.case('no private or optional provider is loaded', function()
    for _, name in ipairs { 'notifications', 'which-key', 'blink.cmp', 'config.db_completion' } do
        H.equal(package.loaded[name], nil)
    end
end)

H.case('status readers stay pure and reopen validates input', function()
    H.equal(sybase.context_label(999999), '')
    H.equal(sybase.context_conflict(999999), false)
    local ok, err = sybase.reopen_query(999999)
    H.equal(ok, nil)
    assert(err and err.code == 'E_INPUT')

    local bufnr = vim.api.nvim_create_buf(false, true)
    vim.api.nvim_buf_set_lines(bufnr, 0, -1, false, { 'keep' })
    H.equal(sybase.reopen_query(bufnr), true)
    H.equal(vim.api.nvim_buf_get_lines(bufnr, 0, -1, false), { 'keep' })
end)

H.case('result recall returns an actionable error', function()
    capture()
    local window, err = sybase.show_result()
    restore()
    H.equal(window, nil)
    assert(err and err.code == 'E_NO_RESULT')
    assert(err.remedy:find('DB query', 1, true))
    assert(seen 'no query result recorded yet')
end)

H.case('object command reports the empty registry without a client call', function()
    capture()
    vim.cmd.SybaseObjects()
    restore()
    assert(seen 'no registered connections')
end)

H.case('missing Dadbod fails setup without committing state', function()
    sybase._reset_for_tests()
    local original = vim.o.runtimepath
    local filtered = {}
    for _, part in ipairs(vim.split(original, ',', { plain = true })) do
        if not part:find('.deps/vim-dadbod', 1, true) then
            filtered[#filtered + 1] = part
        end
    end
    H.equal(#filtered < #vim.split(original, ',', { plain = true }), true)
    vim.o.runtimepath = table.concat(filtered, ',')
    capture()
    local ok, err = sybase.setup {}
    restore()
    vim.o.runtimepath = original
    H.equal(ok, nil)
    assert(err and err.code == 'E_DEPENDENCY')
    H.equal(sybase._setup_state().done, false)
end)

H.case('documentation matches the public facade and real repository', function()
    local root = vim.fs.dirname(vim.fs.dirname(debug.getinfo(1, 'S').source:sub(2)))
    local readme = table.concat(vim.fn.readfile(root .. '/README.md'), '\n')
    local help = table.concat(vim.fn.readfile(root .. '/doc/sybase.txt'), '\n')
    for _, name in ipairs(command_names) do
        assert(readme:find(':' .. name, 1, true), 'README missing command ' .. name)
        assert(help:find(':' .. name, 1, true), 'Help missing command ' .. name)
    end
    for _, name in ipairs {
        'setup',
        'open_objects',
        'source',
        'show_result',
        'completion_toggle',
        'completion_refresh',
        'completion_enabled',
        'context_label',
        'context_conflict',
        'reopen_query',
    } do
        assert(type(sybase[name]) == 'function', 'Documented API missing: ' .. name)
        assert(readme:find('sybase.' .. name .. '(', 1, true), 'README missing API ' .. name)
        assert(help:find('sybase.' .. name .. '(', 1, true), 'Help missing API ' .. name)
    end
    for _, text in ipairs { readme, help } do
        assert(text:find('https://github.com/aogallo/nvim-sybase', 1, true))
        assert(text:find('0.10.0', 1, true) and text:find('0.12.1', 1, true))
        assert(text:find('Cancel: :SybaseCancel', 1, true))
        assert(text:find('c:\\\\sql65\\\\BINN\\\\ISQL.EXE', 1, true))
        assert(not text:find('checkout has no remote', 1, true))
    end
end)

H.case('wizard operations use the committed adapter snapshot after legacy globals and input options change', function()
    sybase._reset_for_tests()
    local root = vim.fs.dirname(vim.fs.dirname(debug.getinfo(1, 'S').source:sub(2)))
    local client = { vim.v.progpath, '--headless', '-u', 'NONE', '-l', root .. '/tests/fixtures/wizard_client.lua' }
    H.equal(sybase.setup { client = client, width = '444', source_mode = 'showsql' }, true)
    client[1] = 'mutated-input-executable'
    vim.g.db_sybase_client = 'mutated-global-executable'
    vim.g.db_sybase_width = '1'
    vim.g.db_sybase_source_mode = 'catalog'
    local origin = vim.api.nvim_create_buf(true, false)
    vim.api.nvim_set_current_buf(origin)
    vim.b[origin].db = 'sybase://synthetic:synthetic@fixture/original'
    local process = require 'sybase.process'
    local start = process.start
    local requests = {}
    process.start = function(request, callback)
        requests[#requests + 1] = vim.deepcopy(request)
        return start(request, callback)
    end
    local select, input = vim.ui.select, vim.ui.input
    local inputs = { 'realdb', 'dbo.realproc' }
    vim.ui.select = function(_, opts, callback)
        callback(opts.prompt == 'Database access' and 'Enter database name' or nil)
    end
    vim.ui.input = function(_, callback)
        callback(table.remove(inputs, 1))
    end
    capture()
    H.equal(sybase.source(), true)
    H.wait(function()
        local _, last = require('sybase.wizard')._state()
        return last and last.completion_status == 'completed'
    end)
    restore()
    process.start = start
    vim.ui.select, vim.ui.input = select, input
    H.equal(#requests, 2)
    for _, request in ipairs(requests) do
        H.equal(request.argv[1], vim.v.progpath)
        local width
        for index, argument in ipairs(request.argv) do
            if argument == '-w' then
                width = request.argv[index + 1]
            end
        end
        H.equal(width, '444')
    end
    assert(requests[2].stdin:find("'showsql,ddlgen'", 1, true))
    H.equal(vim.b[origin].db, 'sybase://synthetic:synthetic@fixture/original')
    H.equal(vim.api.nvim_buf_get_lines(0, 0, -1, false), {
        'use [realdb]',
        "create procedure dbo.realproc as select '**safe**'",
    })
    for _, notice in ipairs(notices) do
        assert_non_error_notice(notice)
        assert(not notice.message:find('mutated-global-executable', 1, true))
    end
end)

restore()
print(string.format('PUBLIC API INTEGRATION: %d cases', H.cases - 1))
