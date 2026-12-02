local H = require 'tests.helpers'

local command_names = { 'SybaseObjects', 'SybaseSource', 'DBCompletionToggle', 'DBCompletionRefresh', 'SybaseCancel' }

local function fresh()
    for _, name in ipairs(command_names) do
        local commands = vim.api.nvim_get_commands {}
        if commands[name] then
            vim.api.nvim_del_user_command(name)
        end
    end
    vim.g.sybase_commands_registered = nil
    vim.g.loaded_sybase = nil
    package.loaded['sybase'] = nil
    local sybase = require 'sybase'
    sybase._reset_for_tests()
    return sybase
end

local function set_legacy(client, width, source_mode)
    vim.g.db_sybase_client = client
    vim.g.db_sybase_width = width
    vim.g.db_sybase_source_mode = source_mode
end

H.case('require purity', function()
    local sentinel = { sybase_sentinel = true }
    vim.g.dbs = sentinel
    set_legacy('isql', '32000', nil)
    local sybase = fresh()
    H.equal(vim.g.dbs, sentinel)
    for _, name in ipairs(command_names) do
        local commands = vim.api.nvim_get_commands {}
        H.equal(commands[name], nil)
    end
    H.equal(vim.g.sybase_commands_registered, nil)
    H.equal(sybase.completion_enabled(), false)
    H.equal(sybase.context_label(999999), '')
    H.equal(sybase.context_conflict(999999), false)
    H.equal(sybase._setup_state().done, false)
end)

H.case('equivalent setup idempotency', function()
    local sybase = fresh()
    local calls = 0
    local registrar = function()
        calls = calls + 1
    end
    local opts = { client = 'isql', integrations = { register_reopen_handler = registrar } }
    H.equal(sybase.setup(opts), true)
    H.equal(sybase.setup(), true)
    H.equal(sybase.setup(vim.deepcopy(opts)), true)
    H.equal(calls, 1)
    local _, err = sybase.setup { width = '4000' }
    assert(err and err.code == 'E_ALREADY_SETUP')
    H.equal(calls, 1)
end)

H.case('explicit, legacy and default precedence', function()
    local sybase = fresh()
    local legacy_client = { '/opt/sybase/bin/isql', '-v' }
    set_legacy(legacy_client, '120', 'showsql')
    H.equal(sybase.setup {}, true)
    H.equal(vim.g.db_sybase_client, legacy_client)
    H.equal(vim.g.db_sybase_width, '120')
    H.equal(vim.g.db_sybase_source_mode, 'showsql')
    H.equal(sybase._setup_state().timeout_ms, 30000)

    sybase = fresh()
    H.equal(sybase.setup { client = 'explicit-isql', width = 90, source_mode = 'catalog', timeout_ms = 1500 }, true)
    H.equal(vim.g.db_sybase_client, 'explicit-isql')
    H.equal(vim.g.db_sybase_width, '90')
    H.equal(vim.g.db_sybase_source_mode, 'catalog')
    H.equal(sybase._setup_state().timeout_ms, 1500)
end)

H.case('invalid settings commit nothing', function()
    local cases = {
        { { typo = true }, 'typo' },
        { { client = '' }, 'client' },
        { { client = { 'isql', 42 } }, 'client' },
        { { width = 0 }, 'width' },
        { { width = '12x' }, 'width' },
        { { source_mode = 'other' }, 'source_mode' },
        { { timeout_ms = 0 }, 'timeout_ms' },
        { { integrations = { register_reopen_handler = 'no' } }, 'integrations.register_reopen_handler' },
    }
    for _, item in ipairs(cases) do
        local sybase = fresh()
        local ok, err = sybase.setup(item[1])
        H.equal(ok, nil)
        assert(err and err.code == 'E_CONFIG')
        assert(err.remedy:find(item[2], 1, true), 'remedy names ' .. item[2])
        H.equal(sybase._setup_state().done, false)
    end
end)

H.case('command collision is reported, never overwritten', function()
    local sybase = fresh()
    vim.api.nvim_create_user_command('SybaseObjects', function()
        vim.g.foreign_dbobjects_ran = true
    end, {})
    local ok, err = sybase.register_commands()
    H.equal(ok, nil)
    assert(err and err.code == 'E_COMMAND_CONFLICT')
    H.equal(sybase._command_state().conflicts.SybaseObjects, true)
    local commands = vim.api.nvim_get_commands {}
    H.equal(commands.SybaseObjects ~= nil, true)
    vim.cmd.SybaseObjects()
    H.equal(vim.g.foreign_dbobjects_ran, true)
    H.equal(vim.g.sybase_commands_registered, true)
end)

H.case('optional providers are absent and readers stay pure', function()
    package.loaded['notifications'] = nil
    package.loaded['which-key'] = nil
    package.loaded['blink.cmp'] = nil
    local sybase = fresh()
    H.equal(sybase.setup {}, true)
    H.equal(sybase.completion_enabled(), false)
    H.equal(sybase.context_label(999999), '')
    H.equal(sybase.context_conflict(999999), false)
    local ok, err = sybase.reopen_query(999999)
    H.equal(ok, nil)
    assert(err and err.code == 'E_INPUT')
    H.equal(vim.g.sybase_commands_registered, nil)
end)

H.case('direct legacy adapter options remain live before setup and after failed setup', function()
    local sybase = fresh()
    local config = require 'sybase.config'
    local url = 'sybase://synthetic:synthetic@fixture/app'
    set_legacy('before-isql', '101', 'showsql')
    local argv = vim.fn['db#adapter#sybase#interactive'](url)
    H.equal(argv[1], 'before-isql')
    H.equal(argv[#argv], '101')
    local ok, err = sybase.setup { timeout_ms = 0, client = 'must-not-commit' }
    H.equal(ok, nil)
    H.equal(err.code, 'E_CONFIG')
    H.equal(config.option 'client', nil)
    set_legacy('after-failure-isql', '202', 'catalog')
    argv = vim.fn['db#adapter#sybase#interactive'](url)
    H.equal(argv[1], 'after-failure-isql')
    H.equal(argv[#argv], '202')
    -- A late hook failure must also leave the adapter on its legacy fallback.
    local objects = require 'sybase.objects'
    local setup = objects.setup
    objects.setup = function()
        error 'synthetic hook failure'
    end
    ok, err = sybase.setup { client = 'must-not-commit', width = '999', source_mode = 'showsql' }
    objects.setup = setup
    H.equal(ok, nil)
    H.equal(err.code, 'E_DEPENDENCY')
    H.equal(config.option 'client', nil)
    H.equal(vim.fn['db#adapter#sybase#interactive'](url), argv)
end)

H.case('successful setup protects adapter client, width and both legacy source modes from global mutation', function()
    local config = require 'sybase.config'
    local url = 'sybase://synthetic:synthetic@fixture/app'
    local root = vim.fs.dirname(vim.fs.dirname(debug.getinfo(1, 'S').source:sub(2)))
    for _, mode in ipairs { 'catalog', 'showsql' } do
        local sybase = fresh()
        local client = {
            vim.v.progpath,
            '--headless',
            '-u',
            'NONE',
            '-l',
            root .. '/tests/fixtures/fake_isql.lua',
            'legacy-source-probe',
            'snapshot-fixed-argument',
        }
        H.equal(sybase.setup { client = client, width = 777, source_mode = mode }, true)
        client[1] = 'mutated-input-must-not-run'
        local copy = config.option 'client'
        copy[1] = 'mutated-accessor-must-not-run'
        set_legacy('changed-global-must-not-run', '1', mode == 'catalog' and 'showsql' or 'catalog')
        local lines = vim.fn['db#adapter#sybase#source'](url, 'p')
        H.equal(lines, { 'create procedure p as select 777 as ' .. mode .. '_mode' })
        H.equal(vim.fn['db#adapter#sybase#interactive'](url)[1], vim.v.progpath)
        H.equal(config.effective, nil)
    end
end)
