-- Offline harness for the completion gate. It replaces the optional provider
-- with counting overrides and drives the real Dadbod connection path through
-- the Lua fake client, so no shell script, optional plugin or database is
-- needed.
local M = {}

local source = debug.getinfo(1, 'S').source:sub(2)
local root = vim.fs.dirname(vim.fs.dirname(vim.fs.dirname(source)))
local client = root .. '/tests/fixtures/fake_isql.lua'

local provider = { fetch_calls = 0, omni_calls = 0, tables = { 'mytable' }, warmed = false }

function provider.fetch(bufnr)
    provider.fetch_calls = provider.fetch_calls + 1
    local url = vim.b[bufnr].db
    if type(url) ~= 'string' or url == '' then
        error 'completion fixture: no bound connection'
    end
    -- The real provider connects before it can cache a buffer. This is the
    -- only client call a determination is allowed to make.
    vim.fn['db#connect'](url)
    provider.warmed = true
    return true
end

function provider.omni(findstart, base)
    provider.omni_calls = provider.omni_calls + 1
    if findstart == 1 then
        return 0
    end
    -- Without the deliberate pre-warm, the upstream provider connects on the
    -- typing path. The gate exists to keep this call unreachable.
    if not provider.warmed then
        local url = vim.b[vim.api.nvim_get_current_buf()].db
        vim.fn['db#connect'](url)
    end
    base = tostring(base or '')
    local words = {}
    for _, word in ipairs(provider.tables) do
        if word:sub(1, #base) == base then
            words[#words + 1] = { word = word }
        end
    end
    if ('SELECT'):sub(1, #base) == base:upper() then
        words[#words + 1] = { word = 'SELECT' }
    end
    return words
end

M.provider = provider

function M.setup()
    local scratch = assert(vim.env.SYBASE_TEST_SCRATCH, 'Missing isolated scratch directory')
    local count = scratch .. '/completion-client-count'
    vim.fn.writefile({}, count)
    vim.env.DB_SMOKE_COUNT = count

    local state = {
        count = count,
        original_client = vim.g.db_sybase_client,
        original_fetch = vim.fn['vim_dadbod_completion#fetch'],
        original_omni = vim.fn['vim_dadbod_completion#omni'],
    }

    vim.fn['vim_dadbod_completion#fetch'] = provider.fetch
    vim.fn['vim_dadbod_completion#omni'] = provider.omni

    function state:set_client(mode)
        provider.warmed = false
        if mode == 'missing' then
            vim.g.db_sybase_client = { scratch .. '/definitely-missing-client' }
        else
            vim.g.db_sybase_client = { vim.v.progpath, '--headless', '-u', 'NONE', '-l', client, 'count-' .. mode }
        end
        provider.tables = mode == 'empty' and {} or { 'mytable' }
    end

    function state:calls()
        if vim.fn.filereadable(self.count) == 1 then
            return #vim.fn.readfile(self.count)
        end
        return 0
    end

    function state:reset()
        provider.fetch_calls, provider.omni_calls = 0, 0
        vim.fn.writefile({}, self.count)
    end

    function state:restore()
        vim.g.db_sybase_client = self.original_client
        vim.fn['vim_dadbod_completion#fetch'] = self.original_fetch
        vim.fn['vim_dadbod_completion#omni'] = self.original_omni
    end

    state:set_client 'ok'
    return state
end

return M
