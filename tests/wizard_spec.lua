local H = require 'tests.helpers'
local wizard = require 'sybase.wizard'
local real_adapter = require 'sybase.adapter'

local deps = wizard._deps()
local original_adapter = deps.adapter
local original_objects = deps.objects
local original_connections = deps.connections
local original_context = deps.context
local original_ui = deps.ui
local original_notify = deps.notify

local success_confirm = function(name)
    return { ok = true, value = { requested = name, confirmed = name } }
end

local success_source = function(name, object)
    return {
        ok = true,
        value = {
            database = name,
            object = object,
            lines = { 'use ' .. name, 'create proc ' .. object .. ' as select 1' },
        },
    }
end

local function script_ui()
    local ui = { inputs = {}, selects = {}, input_prompts = {}, select_items = {}, progress_messages = {}, clears = 0 }

    function ui.input(opts, callback)
        ui.input_prompts[#ui.input_prompts + 1] = { prompt = opts.prompt, default = opts.default }
        assert(#ui.inputs > 0, 'Unexpected input prompt: ' .. tostring(opts.prompt))
        local value = table.remove(ui.inputs, 1)
        callback(value)
    end

    function ui.select(items, opts, callback)
        ui.select_items[#ui.select_items + 1] = { items = vim.deepcopy(items), prompt = opts.prompt }
        assert(#ui.selects > 0, 'Unexpected selector: ' .. tostring(opts.prompt))
        local value = table.remove(ui.selects, 1)
        callback(value)
    end

    function ui.progress(message)
        ui.progress_messages[#ui.progress_messages + 1] = message
    end

    function ui.clear_progress()
        ui.clears = ui.clears + 1
    end

    deps.ui = ui
    return ui
end

local function script_adapter(plan)
    local adapter = {
        calls = {},
        pending = {},
        handles = 0,
        valid_database = real_adapter.valid_database,
        valid_object = real_adapter.valid_object,
    }

    function adapter.execute(request, callback)
        adapter.calls[#adapter.calls + 1] = { request = request, callback = callback }
        adapter.handles = adapter.handles + 1
        local handle = { id = adapter.handles, cancelled = false }
        handle.cancel = function()
            handle.cancelled = true
        end
        local queue = plan[request.operation] or {}
        local outcome = table.remove(queue, 1)
        if outcome == 'pending' then
            adapter.pending[request.operation] = { handle = handle, callback = callback, request = request }
        else
            vim.schedule(function()
                callback(outcome)
            end)
        end
        return handle
    end

    deps.adapter = adapter
    return adapter
end

local function script_presenter()
    local presenter = { calls = {}, bufnr = 4242 }
    function presenter.present_source(source)
        presenter.calls[#presenter.calls + 1] = source
        return presenter.bufnr
    end
    deps.objects = presenter
    return presenter
end

local function notices_capture()
    local notices = {}
    deps.notify = function(message, level)
        notices[#notices + 1] = { message = tostring(message), level = level }
    end
    return notices
end

local function seen(notices, text)
    for _, notice in ipairs(notices) do
        if notice.message:find(text, 1, true) then
            return true
        end
    end
    return false
end

local function bound_buffer(url)
    local bufnr = vim.api.nvim_create_buf(false, true)
    vim.api.nvim_set_current_buf(bufnr)
    if url then
        vim.b[bufnr].db = url
    end
    return bufnr
end

local function wait_phase(phase)
    H.wait(function()
        local _, last = wizard._state()
        return last and last.completion_status == phase
    end)
end

local function restore()
    deps.adapter = original_adapter
    deps.objects = original_objects
    deps.connections = original_connections
    deps.context = original_context
    deps.ui = original_ui
    deps.notify = original_notify
end

local url = 'sybase://user:secret@localhost:5000/default_db'

H.case('bound flow and typing-first database action', function()
    bound_buffer(url)
    local ui = script_ui()
    local presenter = script_presenter()
    notices_capture()
    local adapter = script_adapter {
        confirm_database = { success_confirm 'reportdb' },
        source_ddl = { success_source('reportdb', 'dbo.myproc') },
    }
    ui.selects = { 'Enter database name' }
    ui.inputs = { 'reportdb', 'dbo.myproc' }

    H.equal(wizard.start {}, true)
    wait_phase 'completed'

    H.equal(#adapter.calls, 2)
    H.equal(adapter.calls[1].request.operation, 'confirm_database')
    H.equal(adapter.calls[2].request.operation, 'source_ddl')
    H.equal(adapter.calls[2].request.database, 'reportdb')
    H.equal(adapter.calls[2].request.object, 'dbo.myproc')
    H.equal(ui.select_items[1].items, { 'Enter database name', 'Select database' })
    H.equal(#presenter.calls, 1)
    H.equal(presenter.calls[1].database, 'reportdb')
    H.equal(presenter.calls[1].context.url, url)
    H.equal(vim.b[vim.api.nvim_get_current_buf()].db, url)
    restore()
end)

H.case('fallback eligible connection selection', function()
    local origin = bound_buffer(nil)
    local ui = script_ui()
    local presenter = script_presenter()
    notices_capture()
    script_adapter {
        confirm_database = { success_confirm 'selected_db' },
        source_ddl = { success_source('selected_db', 'myproc') },
    }
    deps.connections = {
        load = function() end,
        eligible_sybase = function()
            return {
                { key = 'prod', label = 'prod' },
                { key = 'other', label = 'other' },
            }
        end,
        resolve = function(key)
            H.equal(key, 'prod')
            return { origin_bufnr = origin, connection_key = key, url = url, database = 'login_db' }, nil
        end,
    }
    ui.selects = { { key = 'prod', label = 'prod' }, 'Enter database name' }
    ui.inputs = { 'selected_db', 'myproc' }

    wizard.start {}
    wait_phase 'completed'

    H.equal(ui.select_items[1].items, { { key = 'prod', label = 'prod' }, { key = 'other', label = 'other' } })
    H.equal(ui.input_prompts[1].default, 'login_db')
    H.equal(#presenter.calls, 1)
    H.equal(vim.b[origin].db, nil)
    restore()
end)

H.case('discovery empty and failure preserve manual entry', function()
    bound_buffer(url)
    local ui = script_ui()
    local presenter = script_presenter()
    local notices = notices_capture()
    local adapter = script_adapter {
        databases = {
            { ok = true, value = { names = {} } },
            {
                ok = false,
                error = {
                    code = 'E_CLIENT_MISSING',
                    step = 'database',
                    message = 'client unavailable',
                    remedy = 'Install isql.',
                },
            },
        },
        confirm_database = { success_confirm 'manual_db' },
        source_ddl = { success_source('manual_db', 'manual_proc') },
    }
    ui.selects = {
        'Select database',
        'Enter database name',
        'Select database',
        'Enter database name',
        'Enter database name',
    }
    ui.inputs = { 'manual_db', 'manual_proc' }

    wizard.start {}
    wait_phase 'completed'

    H.equal(#adapter.calls, 4)
    H.equal(adapter.calls[1].request.operation, 'databases')
    H.equal(adapter.calls[2].request.operation, 'databases')
    H.equal(adapter.calls[3].request.operation, 'confirm_database')
    H.equal(adapter.calls[4].request.operation, 'source_ddl')
    H.equal(ui.select_items[2].items, { 'Enter database name' })
    H.equal(ui.select_items[4].items, { 'Enter database name', 'Cancel' })
    assert(seen(notices, 'returned no names'))
    assert(seen(notices, 'client unavailable'))
    assert(seen(notices, 'Install isql.'))
    H.equal(#presenter.calls, 1)
    restore()
end)

H.case('invalid input remains available for correction', function()
    bound_buffer(url)
    local ui = script_ui()
    local presenter = script_presenter()
    local notices = notices_capture()
    script_adapter {
        confirm_database = { success_confirm 'valid_db' },
        source_ddl = { success_source('valid_db', 'valid_proc') },
    }
    ui.selects = { 'Enter database name' }
    ui.inputs = { 'bad-name', 'valid_db', '', 'valid_proc' }

    wizard.start {}
    wait_phase 'completed'

    H.equal(ui.input_prompts[1].default, 'default_db')
    H.equal(ui.input_prompts[2].default, 'bad-name')
    H.equal(ui.input_prompts[3].default, '')
    assert(seen(notices, 'database name is unsupported'))
    assert(seen(notices, 'object name is blank'))
    H.equal(#presenter.calls, 1)
    H.equal(presenter.calls[1].object, 'valid_proc')
    restore()
end)

H.case('explicit cancel at each pending step', function()
    local bufnr = bound_buffer(url)
    local ui = script_ui()
    local presenter = script_presenter()
    local notices = notices_capture()

    for _, step in ipairs { 'databases', 'confirm_database', 'source_ddl' } do
        local adapter = script_adapter {
            databases = { 'pending', { ok = true, value = { names = { 'db' } } } },
            confirm_database = step == 'source_ddl' and { success_confirm 'db' } or { 'pending', success_confirm 'db' },
            source_ddl = { 'pending', success_source('db', 'proc') },
        }
        ui.selects = {}
        ui.inputs = {}
        if step == 'databases' then
            ui.selects = { 'Select database' }
        else
            ui.selects = { 'Enter database name' }
            ui.inputs = { 'db' }
            if step == 'source_ddl' then
                ui.inputs[2] = 'proc'
            end
        end

        H.equal(wizard.start { origin = bufnr }, true)
        H.wait(function()
            return adapter.pending[step] ~= nil
        end)
        local pending = adapter.pending[step]
        assert(seen({ { message = ui.progress_messages[#ui.progress_messages] } }, 'Cancel: :SybaseCancel'))
        H.equal(wizard.cancel(), true)
        H.equal(pending.handle.cancelled, true)
        local _, last = wizard._state()
        H.equal(last.completion_status, 'cancelled')
        H.equal(wizard.cancel(), false)

        pending.callback(success_source('db', 'late_proc'))
        vim.wait(20)
        H.equal(#presenter.calls, 0)
        H.equal(#notices, 0)
    end
    restore()
end)

H.case('supersession ignores stale callbacks', function()
    local bufnr = bound_buffer(url)
    local ui = script_ui()
    local presenter = script_presenter()
    local adapter = script_adapter {
        confirm_database = { success_confirm 'db', success_confirm 'new_db' },
        source_ddl = { 'pending', success_source('new_db', 'new_proc') },
    }
    notices_capture()

    ui.selects = { 'Enter database name' }
    ui.inputs = { 'db', 'old_proc' }
    wizard.start { origin = bufnr }
    H.wait(function()
        return adapter.pending.source_ddl ~= nil
    end)
    local stale = adapter.pending.source_ddl
    local old_id = stale.request.request_id

    ui.selects = { 'Enter database name' }
    ui.inputs = { 'new_db', 'new_proc' }
    H.equal(wizard.start { origin = bufnr }, true)
    H.equal(stale.handle.cancelled, true)
    wait_phase 'completed'

    local source = presenter.calls[1]
    H.equal(#presenter.calls, 1)
    H.equal(source.database, 'new_db')
    H.equal(source.object, 'new_proc')

    stale.callback(success_source('db', 'old_proc'))
    vim.wait(20)
    H.equal(#presenter.calls, 1)
    H.equal(adapter.calls[1].request.request_id, old_id)
    H.equal(adapter.calls[3].request.request_id, old_id + 1)
    restore()
end)

H.case('rejected database confirmation retains the attempted name and permits successful correction', function()
    local errors = require 'sybase.errors'
    for _, rejected in ipairs {
        errors.outcome('E_DATABASE', 'database', 'Database is absent.'),
        errors.outcome('E_DATABASE', 'database', 'Database access was refused.'),
        errors.outcome('E_TIMEOUT', 'database', 'Confirmation timed out.'),
        errors.outcome('E_CLIENT_MISSING', 'database', 'Client is unavailable.'),
        { ok = true, value = { requested = 'attempted_db', confirmed = '' } },
    } do
        local origin = bound_buffer(url)
        local ui = script_ui()
        local presenter = script_presenter()
        local notices = notices_capture()
        local adapter = script_adapter {
            confirm_database = { rejected, success_confirm 'corrected_db' },
            source_ddl = { success_source('corrected_db', 'dbo.corrected') },
        }
        ui.selects = { 'Enter database name' }
        ui.inputs = { 'attempted_db', 'corrected_db', 'dbo.corrected' }
        wizard.start { origin = origin }
        wait_phase 'completed'
        H.equal(#ui.input_prompts, 3)
        H.equal(ui.input_prompts[2].default, 'attempted_db')
        H.equal(#adapter.calls, 3)
        H.equal(adapter.calls[1].request.database, 'attempted_db')
        H.equal(adapter.calls[2].request.database, 'corrected_db')
        H.equal(adapter.calls[3].request.database, 'corrected_db')
        H.equal(#notices, 1)
        H.equal(#presenter.calls, 1)
        H.equal(presenter.calls[1].database, 'corrected_db')
        H.equal(vim.b[origin].db, url)
        local current, last = wizard._state()
        H.equal(current, nil)
        H.equal(last.pending_operation, nil)
        adapter.calls[1].callback(success_confirm 'attempted_db')
        H.equal(#ui.input_prompts, 3)
        H.equal(#presenter.calls, 1)
        restore()
    end
end)

H.case('confirmation rejection, timeout and missing client can be cancelled at the correction field', function()
    local errors = require 'sybase.errors'
    for _, code in ipairs { 'E_DATABASE', 'E_TIMEOUT', 'E_CLIENT_MISSING' } do
        bound_buffer(url)
        local ui = script_ui()
        local presenter = script_presenter()
        local notices = notices_capture()
        local adapter = script_adapter {
            confirm_database = { errors.outcome(code, 'database', 'Confirmation did not succeed.') },
        }
        ui.selects = { 'Enter database name' }
        ui.inputs = { 'attempted_db', false }
        wizard.start {}
        wait_phase 'cancelled'
        H.equal(#ui.input_prompts, 2)
        H.equal(ui.input_prompts[2].default, 'attempted_db')
        H.equal(#adapter.calls, 1)
        H.equal(#notices, 1)
        H.equal(#presenter.calls, 0)
        local current, last = wizard._state()
        H.equal(current, nil)
        H.equal(last.pending_operation, nil)
        H.equal(last.progress, nil)
        H.equal(wizard.cancel(), false)
        adapter.calls[1].callback(success_confirm 'attempted_db')
        H.equal(#ui.input_prompts, 2)
        H.equal(#presenter.calls, 0)
        restore()
    end
end)

restore()
