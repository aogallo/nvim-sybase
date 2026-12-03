local H = require 'tests.helpers'
local completion = require 'sybase.completion'
local harness = require 'tests.fixtures.completion_harness'

completion.setup()

local state = harness.setup()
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

local function sql_buffer(url)
    local bufnr = vim.api.nvim_create_buf(false, true)
    vim.api.nvim_buf_set_name(bufnr, 'completion:' .. bufnr .. '.sql')
    vim.api.nvim_set_current_buf(bufnr)
    vim.bo[bufnr].filetype = 'sql'
    if url then
        vim.b[bufnr].db = url
    end
    return bufnr
end

H.case('disabled predicate', function()
    local url = 'sybase://u:p@unit-disabled:5000/disabled_db'
    local bufnr = sql_buffer(url)
    completion._bind(bufnr)
    completion._force(url, 'usable')
    completion._set_enabled(false)
    H.equal(completion.enabled(), false)
    completion._set_enabled(true)
    H.equal(completion.enabled(), true)
end)

H.case('usable predicate and state truth table', function()
    local url = 'sybase://u:p@unit-usable:5000/usable_db'
    local bufnr = sql_buffer(url)
    completion._bind(bufnr)
    completion._force(url, 'usable')
    H.equal(completion.enabled(), true)
    completion._force(url, 'warming')
    H.equal(completion.enabled(), false)
    completion._force(url, 'unusable')
    H.equal(completion.enabled(), false)
    completion._force(url, 'undetermined')
    H.equal(completion.enabled(), false)
    completion._force(url, 'usable')
    local bare = sql_buffer(nil)
    completion._bind(bare)
    H.equal(completion.enabled(), false)
end)

H.case('predicate performs no I/O', function()
    local url = 'sybase://u:p@unit-pure:5000/pure_db'
    local bufnr = sql_buffer(url)
    completion._bind(bufnr)
    completion._force(url, 'usable')
    state:reset()
    for _ = 1, 50 do
        H.equal(completion.enabled(), true)
    end
    H.equal(harness.provider.fetch_calls, 0)
    H.equal(state:calls(), 0)
end)

H.case('toggle makes no determination', function()
    local url = 'sybase://u:p@unit-toggle:5000/toggle_db'
    local bufnr = sql_buffer(url)
    completion._bind(bufnr)
    completion._force(url, 'usable')
    state:reset()
    clear_notices()
    completion.toggle()
    H.equal(completion._state(url), 'usable')
    H.equal(completion.enabled(), false)
    completion.toggle()
    H.equal(completion._state(url), 'usable')
    H.equal(harness.provider.fetch_calls, 0)
    H.equal(state:calls(), 0)
    assert(seen 'Database completion off')
    assert(seen 'Database completion on')
end)

H.case('toggle advertises the mapping only when one exists', function()
    local url = 'sybase://u:p@unit-toggle-key:5000/toggle_key_db'
    local bufnr = sql_buffer(url)
    completion._bind(bufnr)
    clear_notices()
    completion.toggle()
    assert(seen 'Database completion')
    assert(not seen '(<leader>')
    vim.keymap.set('n', '<leader>Dc', '<cmd>DBCompletionToggle<cr>')
    clear_notices()
    completion.toggle()
    assert(seen '(<leader>Dc)')
    pcall(vim.keymap.del, 'n', '<leader>Dc')
end)

H.case('explicit refresh recovers a failed connection', function()
    local url = 'sybase://u:p@unit-refresh:5000/refresh_db'
    state:set_client 'fail'
    state:reset()
    local bufnr = sql_buffer(url)
    completion._open(bufnr)
    H.equal(completion._state(url), 'unusable')
    H.equal(harness.provider.fetch_calls, 1)

    state:set_client 'ok'
    state:reset()
    clear_notices()
    completion.refresh()
    H.equal(completion._state(url), 'usable')
    H.equal(completion.enabled(), true)
    H.equal(harness.provider.fetch_calls, 1)
    H.equal(state:calls(), 1)
end)

H.case('missing provider is isolated', function()
    local url = 'sybase://u:p@unit-missing:5000/missing_db'
    state:set_client 'ok'
    state:reset()
    clear_notices()
    sql_buffer(url)
    vim.fn['vim_dadbod_completion#fetch'] = nil
    completion.refresh()
    vim.fn['vim_dadbod_completion#fetch'] = harness.provider.fetch
    H.equal(completion._state(url), 'unusable')
    H.equal(completion.enabled(), false)
    assert(seen 'database is unavailable')
    H.equal(state:calls(), 0)
end)

state:restore()
vim.notify = original_notify
