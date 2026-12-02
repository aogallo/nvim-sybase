-- Wizard integration with the real adapter/process seam and scripted prompts.
-- The fake client is Lua, receives SQL on stdin and never evaluates output.
local wizard = require 'sybase.wizard'
local deps = wizard._deps()
local root = vim.fs.dirname(vim.fs.dirname(debug.getinfo(1, 'S').source:sub(2)))
local client = root .. '/tests/fixtures/wizard_client.lua'

local original_objects = deps.objects
local original_ui = deps.ui
local original_notify = deps.notify
local original_client = vim.g.db_sybase_client

local passed, failed = 0, 0
local function check(ok, name, got, want)
    if ok then
        passed = passed + 1
        print('PASS ' .. name)
    else
        failed = failed + 1
        print('FAIL ' .. name)
        if got ~= nil then
            print('  got:  ' .. vim.inspect(got))
        end
        if want ~= nil then
            print('  want: ' .. vim.inspect(want))
        end
    end
end

local function script_ui(inputs)
    local ui = { inputs = vim.deepcopy(inputs), prompts = {}, defaults = {}, progress_messages = {} }
    function ui.input(opts, callback)
        ui.prompts[#ui.prompts + 1] = opts.prompt
        ui.defaults[#ui.defaults + 1] = opts.default or ''
        assert(#ui.inputs > 0, 'Unexpected input prompt')
        callback(table.remove(ui.inputs, 1))
    end
    function ui.select(_, _, callback)
        callback 'Enter database name'
    end
    function ui.progress(message)
        ui.progress_messages[#ui.progress_messages + 1] = message
    end
    function ui.clear_progress() end
    deps.ui = ui
    return ui
end

local function script_presenter()
    local presenter = { calls = {} }
    function presenter.present_source(source)
        presenter.calls[#presenter.calls + 1] = source
        return 9001
    end
    deps.objects = presenter
    return presenter
end

local function notices()
    local found = {}
    deps.notify = function(message, level)
        found[#found + 1] = { message = tostring(message), level = level }
    end
    return found
end

local function wait_phase(phase, timeout)
    assert(
        vim.wait(timeout or 5000, function()
            local _, last = wizard._state()
            return last and last.completion_status == phase
        end, 10),
        'Timed out waiting for wizard phase ' .. phase
    )
end

local function origin(url)
    local bufnr = vim.api.nvim_create_buf(false, true)
    vim.api.nvim_set_current_buf(bufnr)
    vim.b[bufnr].db = url
    return bufnr
end

vim.g.db_sybase_client = { vim.v.progpath, '--headless', '-u', 'NONE', '-l', client }

do
    local bufnr = origin 'sybase://user:secret@localhost:5000/default_db'
    local presenter = script_presenter()
    local ui = script_ui { 'realdb', 'dbo.realproc' }
    notices()
    wizard.start { origin = bufnr }
    wait_phase 'completed'
    check(#presenter.calls == 1, 'real adapter source is presented once', #presenter.calls, 1)
    local source = presenter.calls[1]
    check(source.database == 'realdb' and source.object == 'dbo.realproc', 'requested scope and object are retained', {
        source.database,
        source.object,
    }, { 'realdb', 'dbo.realproc' })
    check(
        #source.lines == 2 and source.lines[1] == 'use [realdb]' and source.lines[2]:find 'showsql' == nil,
        'DDL framing is decoded without leaking client diagnostics',
        source.lines,
        'two DDL lines'
    )
    check(
        ui.progress_messages[1]:find('Cancel: :SybaseCancel', 1, true) ~= nil,
        'retrieval progress names the cancel command'
    )
end

do
    vim.env.SYBASE_WIZARD_SCOPE_FAIL = '1'
    local bufnr = origin 'sybase://user:secret@localhost:5000/default_db'
    local presenter = script_presenter()
    script_ui { 'realdb', 'dbo.realproc' }
    local messages = notices()
    wizard.start { origin = bufnr }
    wait_phase 'failed'
    vim.env.SYBASE_WIZARD_SCOPE_FAIL = nil
    check(#presenter.calls == 0, 'wrong-database guard opens no source buffer', #presenter.calls, 0)
    check(#messages == 1, 'one sanitized failure notice', #messages, 1)
    check(
        messages[1].message:find('database could not be confirmed', 1, true) ~= nil,
        'failure reason is actionable without raw output',
        messages[1].message,
        'confirmed-database message'
    )
    check(messages[1].message:find('secret', 1, true) == nil, 'failure notice contains no credential')
end

do
    vim.env.SYBASE_WIZARD_HANG = '1'
    local bufnr = origin 'sybase://user:secret@localhost:5000/default_db'
    local presenter = script_presenter()
    script_ui { 'realdb', 'dbo.realproc' }
    local messages = notices()
    wizard.start { origin = bufnr, timeout_ms = 30000 }
    wait_phase 'retrieving'
    check(wizard.cancel() == true, 'hanging retrieval accepts cancellation')
    vim.wait(300)
    vim.env.SYBASE_WIZARD_HANG = nil
    local _, last = wizard._state()
    check(
        last.completion_status == 'cancelled',
        'cancellation is the terminal state',
        last.completion_status,
        'cancelled'
    )
    check(#presenter.calls == 0, 'late client exit cannot publish partial source', #presenter.calls, 0)
    check(#messages == 0, 'normal cancellation is silent', #messages, 0)
end

do
    vim.env.SYBASE_WIZARD_FRAME_MODE = 'body-tokens'
    local bufnr = origin 'sybase://user:secret@localhost:5000/default_db'
    local presenter = script_presenter()
    script_ui { 'realdb', 'dbo.realproc' }
    local messages = notices()
    wizard.start { origin = bufnr }
    wait_phase 'completed'
    check(#presenter.calls == 1, 'marker-bearing source presents exactly once')
    check(
        vim.deep_equal(presenter.calls[1].lines, {
            'use [realdb]',
            "create procedure dbo.realproc as select '**safe**'",
            '/*',
            'DSOURCE_END~',
            'DSOURCE_BEGIN~',
            'DSCOPE_ERROR~',
            'Msg 911, Level 16, State 1:',
            'isql: data',
            '*/',
            "select 'multiline",
            'DSOURCE_END~',
            'DSCOPE_ERROR~',
            'Msg 911, Level 16, State 1:',
            "text'",
        }),
        'complete comments and multiline literals survive the real process boundary'
    )
    check(#messages == 0, 'diagnostic-looking source produces no error notice')
    for _, mode in ipairs {
        'missing-begin',
        'missing-end',
        'duplicate-begin',
        'duplicate-end',
        'external-error',
        'procedure-failure',
    } do
        vim.env.SYBASE_WIZARD_FRAME_MODE = mode
        presenter = script_presenter()
        script_ui { 'realdb', 'dbo.realproc' }
        messages = notices()
        wizard.start { origin = bufnr }
        wait_phase 'failed'
        check(#presenter.calls == 0 and #messages == 1, mode .. ' fails once without publishing partial source')
    end
    vim.env.SYBASE_WIZARD_FRAME_MODE = nil
end

do
    local bufnr = origin 'sybase://user:secret@localhost:5000/default_db'
    local presenter = script_presenter()
    local ui = script_ui { 'bad_db', 'realdb', 'dbo.realproc' }
    local messages = notices()
    wizard.start { origin = bufnr }
    wait_phase 'completed'
    check(ui.defaults[2] == 'bad_db', 'real confirmation rejection retains the attempted database')
    check(
        #presenter.calls == 1 and presenter.calls[1].database == 'realdb' and #messages == 1,
        'real rejection permits explicit correction and one complete source presentation'
    )
    for _, mode in ipairs { 'timeout', 'missing-client' } do
        if mode == 'timeout' then
            vim.env.SYBASE_WIZARD_CONFIRM_HANG = '1'
        else
            vim.g.db_sybase_client = root .. '/tests/.scratch/nonexistent-isql'
        end
        presenter = script_presenter()
        ui = script_ui { 'bad_db', false }
        messages = notices()
        wizard.start { origin = bufnr, timeout_ms = 100 }
        wait_phase('cancelled', 2000)
        local current, last = wizard._state()
        check(ui.defaults[2] == 'bad_db' and #ui.prompts == 2, mode .. ' returns to the correction field')
        check(
            current == nil and last.pending_operation == nil and #presenter.calls == 0 and #messages == 1,
            mode .. ' cancels without a stranded request or partial source'
        )
        vim.env.SYBASE_WIZARD_CONFIRM_HANG = nil
        vim.g.db_sybase_client = { vim.v.progpath, '--headless', '-u', 'NONE', '-l', client }
    end
end

vim.g.db_sybase_client = original_client
deps.objects = original_objects
deps.ui = original_ui
deps.notify = original_notify
print(string.format('WIZARD INTEGRATION: %d passed, %d failed', passed, failed))
if failed > 0 then
    vim.cmd 'cquit 1'
end
