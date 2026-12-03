-- Public facade. Requiring this module does not read a registry, spawn a
-- client, create a buffer, register commands or install a keymap.
local M = {}

local config = require 'sybase.config'
local errors = require 'sybase.errors'

local state = {
    snapshot = nil,
    done = false,
    failure = nil,
}

local commands = { registered = false, conflicts = {} }

local function fail(code, step, message)
    return nil, errors.new(code, step, message)
end

local function dependency_error()
    return errors.new('E_DEPENDENCY', 'setup', 'vim-dadbod is required and could not be found.')
end

function M.setup(opts)
    if state.done then
        if opts == nil or next(opts) == nil then
            return true
        end
        local snapshot, err = config.resolve(opts)
        if err then
            return nil, err
        end
        if config.equivalent(snapshot, state.snapshot) then
            return true
        end
        return fail('E_ALREADY_SETUP', 'setup', 'Sybase is already initialized with different options.')
    end

    local snapshot, err = config.resolve(opts)
    if err then
        state.failure = err
        return nil, err
    end
    local dadbod = vim.api.nvim_get_runtime_file('autoload/db.vim', false)
    if #dadbod == 0 then
        state.failure = dependency_error()
        return nil, state.failure
    end

    local ok = pcall(function()
        require('sybase.connections').load()
        require('sybase.context').setup()
        require('sybase.results').setup()
        require('sybase.completion').setup()
        require('sybase.objects').setup(vim.fn.getcwd())
        require('sybase.query_buffer').setup(snapshot.registrar)
    end)
    if not ok then
        state.failure = errors.new('E_DEPENDENCY', 'setup', 'Sybase could not initialize its editor hooks.')
        return nil, state.failure
    end

    config.bridge(snapshot)
    state.snapshot = vim.deepcopy(snapshot)
    state.done = true
    state.failure = nil
    return true
end

local function ensure_setup()
    if state.done then
        return true
    end
    if state.failure then
        return nil, state.failure
    end
    return M.setup()
end

function M.open_objects(connection_name)
    local ok, err = ensure_setup()
    if not ok then
        return nil, err
    end
    local done, result = pcall(function()
        require('sybase.objects').open(connection_name)
    end)
    if not done then
        return fail('E_CONNECTION', 'connection', 'The object browser could not be opened.')
    end
    return result == false and fail('E_CONNECTION', 'connection', 'The object browser could not be opened.') or true
end

function M.source()
    local ok, err = ensure_setup()
    if not ok then
        return nil, err
    end
    local started, accepted = pcall(function()
        return require('sybase.wizard').start { timeout_ms = state.snapshot.timeout_ms }
    end)
    if not started or not accepted then
        return fail('E_SOURCE', 'retrieval', 'The source wizard could not be started.')
    end
    return true
end

function M.show_result(bufnr)
    local ok, err = ensure_setup()
    if not ok then
        return nil, err
    end
    local opened, window = pcall(function()
        return require('sybase.results').show()
    end)
    if not opened then
        return fail('E_NO_RESULT', 'result', 'The query result could not be inspected.')
    end
    if not window then
        return fail('E_NO_RESULT', 'result', 'No completed query result is available to recall.')
    end
    return window
end

function M.completion_toggle()
    local ok, err = ensure_setup()
    if not ok then
        return nil, err
    end
    require('sybase.completion').toggle()
    return true
end

function M.completion_refresh()
    local ok, err = ensure_setup()
    if not ok then
        return nil, err
    end
    require('sybase.completion').refresh()
    return true
end

function M.completion_enabled()
    local ok, enabled = pcall(function()
        return require('sybase.completion').enabled()
    end)
    return ok and enabled == true
end

-- M.completion_provider(): the vim_dadbod_completion provider entry with the
-- completion gate already attached.
-- Called by: the developer's blink.cmp configuration
-- SQL: none
-- Args: none
-- Returns: table — { name, module, enabled } for blink's sources.providers;
--   nil when the completion module cannot be loaded
-- Side effects: loads sybase.completion on first call; loads no completion
--   engine, installs no keymap and writes no file
function M.completion_provider()
    local ok, provider = pcall(function()
        return require('sybase.completion').blink_provider()
    end)
    return ok and provider or nil
end

function M.context_label(bufnr)
    local ok, label = pcall(function()
        return require('sybase.context').label(bufnr)
    end)
    return ok and type(label) == 'string' and label or ''
end

function M.context_conflict(bufnr)
    local ok, conflict = pcall(function()
        return require('sybase.context').conflict(bufnr)
    end)
    return ok and conflict == true
end

function M.reopen_query(bufnr)
    if type(bufnr) ~= 'number' or vim.api.nvim_buf_is_valid(bufnr) == false then
        return fail('E_INPUT', 'reopen', 'A valid buffer is required to restore a query draft.')
    end
    local ok, err = ensure_setup()
    if not ok then
        return nil, err
    end
    local done = pcall(require('sybase.query_buffer').reopen, bufnr)
    if not done then
        return fail('E_PRESENTATION', 'reopen', 'The query draft could not be restored.')
    end
    return true
end

-- Internal cancellation seam for :SybaseCancel. It is deliberately not part
-- of the documented public Lua facade.
function M._cancel()
    return require('sybase.wizard').cancel()
end

local command_specs = {
    {
        name = 'SybaseObjects',
        nargs = '?',
        action = function(args)
            return M.open_objects(args.args ~= '' and args.args or nil)
        end,
        complete = function()
            local ok, choices = pcall(function()
                return require('sybase.connections').eligible_sybase()
            end)
            if not ok then
                return {}
            end
            local names = {}
            for _, choice in ipairs(choices) do
                names[#names + 1] = choice.key
            end
            table.sort(names)
            return names
        end,
    },
    {
        name = 'SybaseSource',
        nargs = 0,
        action = function()
            return M.source()
        end,
    },
    {
        name = 'SybaseResults',
        nargs = 0,
        action = function()
            return M.show_result()
        end,
    },
    {
        name = 'DBCompletionToggle',
        nargs = 0,
        action = function()
            return M.completion_toggle()
        end,
    },
    {
        name = 'DBCompletionRefresh',
        nargs = 0,
        action = function()
            return M.completion_refresh()
        end,
    },
    {
        name = 'SybaseCancel',
        nargs = 0,
        action = function()
            M._cancel()
            return true
        end,
    },
}

local function report(name, err)
    local message = 'Sybase ' .. name .. ': ' .. (err.step or 'setup') .. ': ' .. (err.message or 'The command failed.')
    if err.remedy and err.remedy ~= '' then
        message = message .. ' ' .. err.remedy
    end
    vim.notify(message, vim.log.levels.ERROR)
end

local function adapter(name, action)
    return function(args)
        local ok, result, err = pcall(action, args)
        if not ok then
            report(name, errors.new('E_SOURCE', 'setup', 'The command could not be completed.'))
            return
        end
        if not result and err then
            report(name, err)
        end
    end
end

function M.register_commands()
    if commands.registered or vim.g.sybase_commands_registered then
        commands.registered = true
        return true
    end
    local existing = vim.api.nvim_get_commands {}
    for _, spec in ipairs(command_specs) do
        if existing[spec.name] then
            commands.conflicts[spec.name] = true
        else
            vim.api.nvim_create_user_command(spec.name, adapter(spec.name, spec.action), {
                nargs = spec.nargs,
                complete = spec.complete,
                desc = 'Sybase plugin: ' .. spec.name,
            })
        end
    end
    commands.registered = true
    vim.g.sybase_commands_registered = true
    if next(commands.conflicts) then
        local names = vim.tbl_keys(commands.conflicts)
        table.sort(names)
        return fail(
            'E_COMMAND_CONFLICT',
            'setup',
            'Existing command not replaced: ' .. table.concat(names, ', ') .. '.'
        )
    end
    return true
end

function M._command_state()
    return { registered = commands.registered, conflicts = vim.deepcopy(commands.conflicts) }
end

function M._setup_state()
    return { done = state.done, timeout_ms = state.snapshot and state.snapshot.timeout_ms or nil }
end

M._reset_for_tests = function()
    config._reset_for_tests()
    state.snapshot = nil
    state.done = false
    state.failure = nil
    commands.registered = false
    commands.conflicts = {}
end

return M
