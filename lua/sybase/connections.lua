-- The existing trusted Lua registry remains the only credential source.
local M = {}
local warned = false

local function warn()
    if not warned then
        warned = true
        vim.notify(
            'Sybase: could not load the trusted connection registry; check its syntax and returned table.',
            vim.log.levels.WARN
        )
    end
end

function M.resolve_path()
    local override = vim.env.NVIM_DB_CONNECTIONS
    if override and vim.fn.filereadable(override) == 1 then
        return override
    end
    return vim.fn.stdpath 'config' .. '/db-connections.lua'
end

function M.load()
    local path = M.resolve_path()
    local registry = {}
    if vim.fn.filereadable(path) == 1 then
        local chunk = loadfile(path)
        if chunk then
            local ok, loaded = pcall(chunk)
            if ok and type(loaded) == 'table' then
                registry = loaded
            else
                warn()
            end
        else
            warn()
        end
    end
    vim.g.dbs = registry
    return vim.deepcopy(registry)
end

function M.eligible_sybase()
    local choices = {}
    for key, url in pairs(vim.g.dbs or {}) do
        if type(key) == 'string' and type(url) == 'string' and url:match '^sybase://' then
            choices[#choices + 1] = { key = key, label = key:match '^[%w_%- ]+$' and key or 'Sybase connection' }
        end
    end
    table.sort(choices, function(a, b)
        return a.key < b.key
    end)
    return choices
end

function M.resolve(key)
    local url = (vim.g.dbs or {})[key]
    if type(url) ~= 'string' or not url:match '^sybase://' then
        return nil,
            require('sybase.errors').new(
                'E_CONNECTION',
                'connection',
                'The selected Sybase connection is no longer available.'
            )
    end
    return {
        connection_key = key,
        url = url,
        database = require('sybase.context').url_database(url),
    }
end

M.load()
local group = vim.api.nvim_create_augroup('SybaseConnections', { clear = true })
vim.api.nvim_create_autocmd('BufEnter', {
    group = group,
    callback = function()
        if vim.bo.filetype == 'dbui' then
            M.load()
        end
    end,
    desc = 'Reload the trusted connection registry on DBUI entry',
})
return M
