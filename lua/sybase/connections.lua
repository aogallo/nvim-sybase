-- The existing trusted Lua registry remains the only credential source.
-- vim-dadbod-ui's connections.json is read as a secondary source when present,
-- so connections added via DBUI are available without a separate db-connections.lua.
-- Precedence: Lua registry > DBUI file > g:dbs already in memory.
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

-- M.dbui_connections_path(): path to vim-dadbod-ui's connections.json.
-- Called by: M.load()
-- Returns: the path string, whether or not the file exists
-- Side effects: none
function M.dbui_connections_path()
    local save_location = vim.g.db_ui_save_location
    if type(save_location) == 'string' and save_location ~= '' then
        return vim.fs.normalize(save_location) .. '/connections.json'
    end
    return vim.fn.stdpath 'data' .. '/db_ui/connections.json'
end

-- M.load_dbui(): read vim-dadbod-ui's connections.json.
-- Called by: M.load()
-- Returns: table<name, url> — entries from the JSON file whose URL is non-empty;
--   empty table when the file is absent, unreadable, or malformed
-- Side effects: none
function M.load_dbui()
    local path = M.dbui_connections_path()
    if vim.fn.filereadable(path) ~= 1 then
        return {}
    end
    local ok, raw = pcall(vim.fn.readfile, path)
    if not ok or #raw == 0 then
        return {}
    end
    local ok2, decoded = pcall(vim.fn.json_decode, table.concat(raw, ''))
    if not ok2 or type(decoded) ~= 'table' then
        return {}
    end
    local result = {}
    for _, entry in ipairs(decoded) do
        if
            type(entry) == 'table'
            and type(entry.name) == 'string'
            and type(entry.url) == 'string'
            and entry.url ~= ''
        then
            result[entry.name] = entry.url
        end
    end
    return result
end

function M.load()
    local path = M.resolve_path()
    -- Start from the DBUI file so the Lua registry can override any entry.
    local registry = M.load_dbui()

    if vim.fn.filereadable(path) == 1 then
        local chunk = loadfile(path)
        if chunk then
            local ok, loaded = pcall(chunk)
            if ok and type(loaded) == 'table' then
                -- Lua registry wins: overwrite any DBUI entry with the same name.
                for k, v in pairs(loaded) do
                    registry[k] = v
                end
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
