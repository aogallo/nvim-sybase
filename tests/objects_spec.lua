local H = require 'tests.helpers'
local objects = require 'sybase.objects'
local scratch = assert(vim.env.SYBASE_TEST_SCRATCH)

local URL = 'sybase://synthetic:synthetic@fixture/app'

local function capture_ui()
    local state = { selects = {}, inputs = {}, notices = {} }
    state.select = vim.ui.select
    state.input = vim.ui.input
    state.notify = vim.notify
    vim.ui.select = function(items, opts, callback)
        state.selects[#state.selects + 1] = { items = items, opts = opts, callback = callback }
    end
    vim.ui.input = function(opts, callback)
        state.inputs[#state.inputs + 1] = { opts = opts, callback = callback }
    end
    vim.notify = function(message, level)
        state.notices[#state.notices + 1] = { message = tostring(message), level = level }
    end
    return state,
        function()
            vim.ui.select = state.select
            vim.ui.input = state.input
            vim.notify = state.notify
        end
end

local function next_select(state)
    assert(#state.selects > 0, 'Expected another vim.ui.select call')
    return table.remove(state.selects, 1)
end

local function find_choice(items, predicate)
    for _, item in ipairs(items) do
        if predicate(item) then
            return item
        end
    end
    error('Expected chooser item not found: ' .. vim.inspect(items))
end

local function tail(bufnr)
    return vim.fn.fnamemodify(vim.api.nvim_buf_get_name(bufnr), ':t')
end

local function retrieved()
    return {
        context = { url = 'sybase://synthetic:synthetic@fixture/original', database = 'original', origin_bufnr = 0 },
        database = 'chosen',
        object = 'dbo.p',
        lines = {
            'use chosen',
            'go',
            'drop procedure dbo.p',
            'go',
            'create procedure dbo.p as',
            '  select 1',
            'go',
        },
    }
end

H.case('existing listing reconciliation is shown and rows are scoped', function()
    local state, restore = capture_ui()
    vim.fn['db#adapter#sybase#confirm_database'] = function()
        return { requested = 'app', confirmed = 'app', result = 'confirmed', exists = 1 }
    end
    vim.fn['db#adapter#sybase#objects'] = function()
        return {
            rows = { { name = 'dbo.p', kind = 'procedure' } },
            reported = 2,
            excluded = 0,
            diagnostics = {},
            count_known = true,
        }
    end
    local bufnr = vim.api.nvim_create_buf(true, false)
    vim.bo[bufnr].filetype = 'sql'
    vim.b[bufnr].db = URL
    vim.api.nvim_set_current_buf(bufnr)
    objects.open()
    local picker = next_select(state)
    assert(picker.opts.prompt:find('app', 1, true), picker.opts.prompt)
    assert(picker.opts.prompt:find('partial: 1 of 2 objects shown, 1 not shown', 1, true), picker.opts.prompt)
    assert(picker.opts.prompt:find('triggers', 1, true), picker.opts.prompt)
    H.equal(picker.items[1].scope, true)
    H.equal(picker.items[1].database, 'app')
    H.equal(picker.items[2].database, 'app')
    restore()
end)

H.case('complete source is presented in a tracked SQL buffer', function()
    local state, restore = capture_ui()
    local source = retrieved()
    local bufnr, err = objects.present_source(source)
    assert(bufnr, tostring(err and err.code))
    H.equal(tail(bufnr), 'chosen.dbo.p.sql')
    H.equal(vim.b[bufnr].db, 'sybase://synthetic:synthetic@fixture/chosen')
    H.equal(vim.bo[bufnr].filetype, 'sql')
    H.equal(vim.api.nvim_buf_get_lines(bufnr, 0, -1, false), source.lines)
    source.lines[1] = 'mutated after presentation'
    H.equal(vim.api.nvim_buf_get_lines(bufnr, 1, 2, false), { 'go' })
    assert(vim.api.nvim_buf_get_lines(bufnr, 0, 1, false)[1] ~= source.lines[1])
    local save = next_select(state)
    assert(save.opts.prompt:find('Save procedure to', 1, true), save.opts.prompt)
    save.callback(nil)
    restore()
end)

H.case('presenting completed source issues no second retrieval', function()
    local state, restore = capture_ui()
    local source = retrieved()
    local source_calls, with_calls = 0, 0
    vim.fn['db#adapter#sybase#source'] = function()
        source_calls = source_calls + 1
        error 'a second retrieval must not happen'
    end
    local original = vim.fn['db#adapter#sybase#with_database']
    vim.fn['db#adapter#sybase#with_database'] = function(url, database)
        with_calls = with_calls + 1
        assert(url == source.context.url and database == source.database)
        return 'sybase://synthetic:synthetic@fixture/' .. database
    end
    local bufnr, err = objects.present_source(source)
    assert(bufnr, tostring(err and err.code))
    H.equal(source_calls, 0)
    H.equal(with_calls, 1)
    next_select(state).callback(nil)
    vim.fn['db#adapter#sybase#with_database'] = original
    restore()
end)

H.case('cancelling the save prompt keeps the source and writes nothing', function()
    local state, restore = capture_ui()
    objects.setup(scratch)
    local target = vim.fs.joinpath(scratch, 'chosen.dbo.p.sql')
    H.equal(vim.fn.filereadable(target), 0)
    local bufnr, err = objects.present_source(retrieved())
    assert(bufnr, tostring(err and err.code))
    next_select(state).callback(nil)
    assert(vim.api.nvim_buf_is_valid(bufnr))
    H.equal(vim.fn.filereadable(target), 0)
    H.equal(#state.notices, 0)
    restore()
end)

H.case('overwrite refusal keeps the old file and the open source', function()
    local state, restore = capture_ui()
    local dir = vim.fs.joinpath(scratch, 'overwrite-dir')
    vim.fn.mkdir(dir, 'p')
    local target = vim.fs.joinpath(dir, 'chosen.dbo.p.sql')
    vim.fn.writefile({ 'old file' }, target)
    objects.setup(dir)
    local bufnr, err = objects.present_source(retrieved())
    assert(bufnr, tostring(err and err.code))
    local picker = next_select(state)
    picker.callback(find_choice(picker.items, function(item)
        return item.tag == 'here'
    end))
    local confirm = next_select(state)
    H.equal(confirm.items, { 'Overwrite', 'Keep existing (cancel)' })
    confirm.callback 'Keep existing (cancel)'
    H.equal(vim.fn.readfile(target), { 'old file' })
    assert(vim.api.nvim_buf_is_valid(bufnr))
    H.equal(#state.notices, 0)
    restore()
end)

H.case('write failure reports once and keeps the open source', function()
    local state, restore = capture_ui()
    local missing = vim.fs.joinpath(scratch, 'missing-write-dir')
    objects.setup(missing)
    local bufnr, err = objects.present_source(retrieved())
    assert(bufnr, tostring(err and err.code))
    local picker = next_select(state)
    picker.callback(find_choice(picker.items, function(item)
        return item.tag == 'here'
    end))
    H.equal(#state.notices, 1)
    H.equal(state.notices[1].level, vim.log.levels.ERROR)
    assert(state.notices[1].message:find('chosen.dbo.p.sql', 1, true))
    assert(vim.api.nvim_buf_is_valid(bufnr))
    H.equal(vim.fn.filereadable(vim.fs.joinpath(missing, 'chosen.dbo.p.sql')), 0)
    restore()
end)

local function assert_private(state, url, password, diagnostic)
    for _, notice in ipairs(state.notices) do
        assert(not notice.message:find(url, 1, true), 'connection URL leaked')
        assert(not notice.message:find(password, 1, true), 'password leaked')
        assert(not notice.message:find(diagnostic, 1, true), 'raw diagnostic leaked')
    end
    for _, picker in ipairs(state.selects) do
        assert(not picker.opts.prompt:find(password, 1, true), 'picker diagnostic leaked')
        assert(not picker.opts.prompt:find(diagnostic, 1, true), 'raw picker diagnostic leaked')
    end
end

H.case('empty and unsupported mixed-scheme browsing never publishes credentials', function()
    local state, restore = capture_ui()
    local password = 'browser_password_sentinel'
    local url = 'postgresql://synthetic:' .. password .. '@fixture/app'
    local supported, rows = 0, {}
    vim.g.dbs = { other = url, ase = URL }
    vim.fn['db#adapter#supports'] = function(actual)
        H.equal(actual, url)
        return supported
    end
    vim.fn['db#adapter#dispatch'] = function(actual, operation)
        H.equal({ actual, operation }, { url, 'tables' })
        return rows
    end
    objects.open 'other'
    supported = 1
    objects.open 'other'
    H.equal(#state.notices, 2)
    assert_private(state, url, password, 'raw_browser_diagnostic')
    rows = { 'public.accounts' }
    objects.open 'other'
    local picker = next_select(state)
    H.equal(picker.items, { { name = 'public.accounts', kind = 'table' } })
    picker.callback(nil)
    restore()
end)

H.case('Sybase empty listings classify error and informational diagnostics without publishing raw output', function()
    local state, restore = capture_ui()
    local password = 'ase_browser_password_sentinel'
    local url = 'sybase://synthetic:' .. password .. '@fixture/app'
    local diagnostic = 'raw_browser_diagnostic ' .. url .. ' password=' .. password
    vim.g.dbs = { ase = url }
    vim.fn['db#adapter#sybase#confirm_database'] = function()
        return { requested = 'app', confirmed = 'app', result = 'confirmed' }
    end
    vim.fn['db#adapter#sybase#objects'] = function()
        return {
            rows = {},
            reported = 0,
            count_known = true,
            diagnostics = {
                { text = diagnostic, severity = 'error' },
                { text = diagnostic, severity = 'error' },
                { text = diagnostic, severity = 'info', reason = 'no_marker' },
            },
        }
    end
    objects.open 'ase'
    H.equal(#state.notices, 2) -- one deduplicated error plus the known-empty notice
    assert(state.notices[1].message:find('check the client', 1, true))
    assert_private(state, url, password, diagnostic)
    assert(next_select(state).opts.prompt:find('server notes: unrecognized client output', 1, true))
    restore()
end)

H.case('Sybase confirmation failures never publish URL fallbacks or raw reasons', function()
    local state, restore = capture_ui()
    local password = 'confirmation_password_sentinel'
    local url = 'sybase://synthetic:' .. password .. '@fixture'
    local diagnostic = 'raw_confirmation_diagnostic ' .. url .. ' password=' .. password
    vim.g.dbs = { ase = url }
    for _, result in ipairs { 'not_attempted', 'indeterminate', 'unknown_result' } do
        vim.fn['db#adapter#sybase#confirm_database'] = function()
            return { requested = '', confirmed = '', result = result, reason = diagnostic }
        end
        objects.open 'ase'
    end
    H.equal(#state.notices, 3)
    H.equal(#state.selects, 0)
    assert_private(state, url, password, diagnostic)
    restore()
end)
