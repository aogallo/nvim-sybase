-- Asynchronous database → object → DDL source wizard.
--
-- One nonterminal request is current. Every prompt callback and adapter
-- completion rechecks request identity, phase and operation identity before it
-- can advance or present anything. Sensitive context is copied at selection
-- time and is never written back into the origin buffer.
local M = {}

local cancel_hint = require('sybase.ui').CANCEL_HINT

local deps = {
    adapter = require 'sybase.adapter',
    connections = require 'sybase.connections',
    context = require 'sybase.context',
    objects = require 'sybase.objects',
    ui = require 'sybase.ui',
    notify = function(message, level)
        vim.notify(message, level or vim.log.levels.WARN)
    end,
}

local sequence = 0
local operation_sequence = 0
local current = nil
local last = nil
local operations = {}

local terminal = {
    completed = true,
    cancelled = true,
    failed = true,
}

local function report(err)
    local message = 'Sybase'
    if err and err.step ~= '' then
        message = message .. ' ' .. err.step .. ': '
    else
        message = message .. ': '
    end
    message = message .. (err and err.message or 'The operation failed.')
    if err and err.remedy and err.remedy ~= '' then
        message = message .. ' ' .. err.remedy
    end
    deps.notify(message, vim.log.levels.ERROR)
end

local function notice(message, level)
    deps.notify('Sybase: ' .. message, level or vim.log.levels.WARN)
end

local function error_outcome(code, step, message)
    return {
        ok = false,
        error = {
            code = code,
            step = step,
            message = message,
            remedy = 'Check the configuration or start a new source request.',
        },
    }
end

local function request_state(req, fields)
    local state = {}
    for _, name in ipairs(fields) do
        state[name] = req[name]
    end
    if req.snapshot then
        state.connection_key = req.snapshot.connection_key
        state.origin_buffer_id = req.snapshot.origin_bufnr
    end
    if req.database then
        state.database_name = req.database
    end
    if req.object then
        state.object_name = req.object
    end
    state.active_operation_id = req.active_operation_id
    state.completion_status = req.phase
    state.diagnostic = req.diagnostic
    return state
end

local request_fields = {
    'id',
    'phase',
    'pending_operation',
    'operation_kind',
    'timeout_ms',
    'progress',
}

function M._state()
    return current and request_state(current, request_fields) or nil,
        last and request_state(last, request_fields) or nil
end

function M._deps()
    return deps
end

local function finish(req, phase, outcome)
    req.phase = phase
    req.pending_operation = nil
    req.operation_kind = nil
    req.active_operation_id = nil
    req.handle = nil
    req.progress = nil
    if outcome and not outcome.ok and outcome.error then
        req.diagnostic = outcome.error.code .. ': ' .. outcome.error.message
        report(outcome.error)
    end
    deps.ui.clear_progress()
    if current == req then
        current = nil
    end
    last = req
end

function M.cancel()
    local req = current
    if not req or terminal[req.phase] then
        return false
    end
    local handle = req.handle
    finish(req, 'cancelled')
    if handle then
        local ok = pcall(handle.cancel)
        if not ok then
            notice('client cleanup could not be requested.', vim.log.levels.WARN)
        end
    end
    return true
end

local function alive(req, phase, token)
    return current == req
        and not terminal[req.phase]
        and (phase == nil or req.phase == phase)
        and (token == nil or req.pending_operation == token)
end

local function start_operation(req, operation, payload, phase, done)
    if not alive(req) then
        return nil
    end
    operation_sequence = operation_sequence + 1
    local token = operation_sequence
    req.pending_operation = token
    req.operation_kind = operation
    req.active_operation_id = nil
    req.phase = phase
    req.progress = ({
        databases = 'Discovering databases',
        confirm_database = 'Confirming the database',
        source_ddl = 'Retrieving source for ' .. tostring(req.object),
    })[operation] or 'Working'
    operations[token] = true
    deps.ui.progress(req.progress .. ' — ' .. cancel_hint)

    local request = vim.tbl_deep_extend('force', payload, {
        operation = operation,
        context = req.snapshot,
        timeout_ms = req.timeout_ms,
        request_id = req.id,
    })
    local ok, handle = pcall(deps.adapter.execute, request, function(outcome)
        if not operations[token] or not alive(req, phase, token) then
            return
        end
        operations[token] = nil
        req.pending_operation = nil
        req.operation_kind = nil
        req.active_operation_id = nil
        req.handle = nil
        req.progress = nil
        deps.ui.clear_progress()
        done(outcome or error_outcome('E_SOURCE', phase, 'The operation returned no outcome.'))
    end)
    if not ok or not handle then
        operations[token] = nil
        finish(req, 'failed', error_outcome('E_DEPENDENCY', 'retrieval', 'The Sybase operation could not be started.'))
        return nil
    end
    if operations[token] then
        req.handle = handle
        req.active_operation_id = handle.id
    end
    return handle
end

local choose_connection
local prompt_database
local confirm_database
local object_step

local function database_step(req, default)
    if not alive(req) then
        return
    end
    req.phase = 'choosing_database'
    deps.ui.select({ 'Enter database name', 'Select database' }, {
        prompt = 'Database access',
        format_item = function(item)
            return item
        end,
    }, function(action)
        if not alive(req, 'choosing_database') then
            return
        end
        if not action then
            M.cancel()
        elseif action == 'Select database' then
            start_operation(req, 'databases', {}, 'choosing_database', function(outcome)
                if not outcome.ok then
                    report(outcome.error)
                    deps.ui.select({ 'Enter database name', 'Cancel' }, {
                        prompt = 'Database discovery failed; choose an alternative',
                    }, function(alternative)
                        if not alive(req, 'choosing_database') then
                            return
                        end
                        if not alternative or alternative == 'Cancel' then
                            M.cancel()
                        else
                            database_step(req, default)
                        end
                    end)
                    return
                end
                local names = outcome.value.names or {}
                if #names == 0 then
                    notice('database discovery returned no names; enter one manually.', vim.log.levels.WARN)
                end
                local choices = { 'Enter database name' }
                for _, name in ipairs(names) do
                    choices[#choices + 1] = name
                end
                deps.ui.select(choices, {
                    prompt = #names == 0 and 'No databases were returned; choose an alternative' or 'Database',
                }, function(choice)
                    if not alive(req, 'choosing_database') then
                        return
                    end
                    if not choice then
                        M.cancel()
                    elseif choice == 'Enter database name' then
                        database_step(req, default)
                    else
                        confirm_database(req, choice)
                    end
                end)
            end)
        else
            prompt_database(req, default)
        end
    end)
end

prompt_database = function(req, default)
    if not alive(req, 'choosing_database') then
        return
    end
    deps.ui.input({ prompt = 'Database name: ', default = default or '' }, function(value)
        if not alive(req, 'choosing_database') then
            return
        end
        if not value then
            M.cancel()
            return
        end
        local name = vim.trim(value)
        if not deps.adapter.valid_database(name) then
            notice('that database name is unsupported; correct it or cancel.', vim.log.levels.WARN)
            prompt_database(req, name)
            return
        end
        confirm_database(req, name)
    end)
end

confirm_database = function(req, name)
    if not alive(req) then
        return
    end
    req.database = name
    start_operation(req, 'confirm_database', { database = name }, 'confirming_database', function(outcome)
        if not outcome.ok then
            req.phase = 'choosing_database'
            report(outcome.error)
            prompt_database(req, name)
            return
        end
        local confirmed = outcome.value.confirmed
        if type(confirmed) ~= 'string' or confirmed == '' then
            req.phase = 'choosing_database'
            report(error_outcome('E_DATABASE', 'database', 'The requested database was not confirmed.').error)
            prompt_database(req, name)
            return
        end
        req.database = confirmed
        object_step(req)
    end)
end

object_step = function(req)
    if not alive(req) then
        return
    end
    req.phase = 'choosing_object'
    local chosen_database = req.database
    deps.ui.input({
        prompt = ('Object in %s: '):format(chosen_database),
        default = req.object or '',
    }, function(value)
        if not alive(req, 'choosing_object') then
            return
        end
        if not value then
            M.cancel()
            return
        end
        if not deps.adapter.valid_object(value) then
            notice('that object name is blank or contains a line break; correct it or cancel.', vim.log.levels.WARN)
            object_step(req)
            return
        end
        req.object = value
        start_operation(
            req,
            'source_ddl',
            {
                database = req.database,
                object = req.object,
            },
            'retrieving',
            function(outcome)
                if not outcome.ok then
                    finish(req, 'failed', outcome)
                    return
                end
                req.phase = 'presenting'
                local source = {
                    context = vim.deepcopy(req.snapshot),
                    database = req.database,
                    object = req.object,
                    lines = vim.deepcopy(outcome.value.lines),
                }
                local bufnr, err = deps.objects.present_source(source)
                if err or not bufnr then
                    finish(
                        req,
                        'failed',
                        err or error_outcome('E_PRESENTATION', 'presentation', 'The source buffer could not be opened.')
                    )
                    return
                end
                req.buffer_id = bufnr
                finish(req, 'completed')
            end
        )
    end)
end

local function use_snapshot(req, snapshot)
    req.snapshot = vim.deepcopy(snapshot)
    req.phase = 'choosing_database'
    database_step(req, req.snapshot.database)
end

choose_connection = function(req)
    req.phase = 'choosing_connection'
    -- Reload the registry here so the picker reflects the current state even
    -- when the plugin was just loaded (lazy trigger) and no DBUI enter has
    -- happened yet to reload it.
    deps.connections.load()
    local choices = deps.connections.eligible_sybase()
    if #choices == 0 then
        finish(
            req,
            'failed',
            error_outcome(
                'E_CONNECTION',
                'connection',
                'No Sybase connections are available; add one to the trusted registry or bind the current buffer.'
            )
        )
        return
    end
    deps.ui.select(choices, {
        prompt = 'Sybase connection',
        format_item = function(choice)
            return choice.label
        end,
    }, function(choice)
        if not alive(req, 'choosing_connection') then
            return
        end
        if not choice then
            M.cancel()
            return
        end
        local snapshot, err = deps.connections.resolve(choice.key)
        if err or not snapshot then
            finish(
                req,
                'failed',
                err or error_outcome('E_CONNECTION', 'connection', 'The selected connection is no longer available.')
            )
            return
        end
        use_snapshot(req, snapshot)
    end)
end

function M.start(opts)
    opts = opts or {}
    if current then
        M.cancel()
    end
    sequence = sequence + 1
    local req = {
        id = sequence,
        phase = 'choosing_connection',
        origin_bufnr = opts.origin or vim.api.nvim_get_current_buf(),
        timeout_ms = type(opts.timeout_ms) == 'number' and opts.timeout_ms > 0 and math.floor(opts.timeout_ms) or 30000,
    }
    current = req
    last = req
    local snapshot = deps.context.snapshot(req.origin_bufnr)
    if snapshot then
        use_snapshot(req, snapshot)
    else
        choose_connection(req)
    end
    return true
end

M._finish = finish
M._terminal = terminal

return M
