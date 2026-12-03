-- The trusted Lua registry is published to g:dbs for Dadbod (and any adapter).
-- vim-dadbod-ui's connections.json is read as a secondary source, but only for
-- this plugin's own pickers: DBUI already lists its own file, so publishing
-- those entries in g:dbs makes every connection appear twice in its drawer.
-- Precedence: Lua registry > DBUI file > g:dbs already in memory.
local M = {}
local warned = false

-- Last loaded sources, kept so registry() can answer without re-reading files.
local sources = { lua = {}, dbui = {} }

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

-- M.load_lua(): read the trusted Lua registry.
-- Called by: M.load()
-- Returns: table<name, url> — entries from the Lua file; empty table when the
--   file is absent or unreadable, and one sanitized warning when it is malformed
-- Side effects: none
local function load_lua(path)
    if vim.fn.filereadable(path) ~= 1 then
        return {}
    end
    local chunk = loadfile(path)
    if not chunk then
        warn()
        return {}
    end
    local ok, loaded = pcall(chunk)
    if not ok or type(loaded) ~= 'table' then
        warn()
        return {}
    end
    local entries = {}
    for key, url in pairs(loaded) do
        entries[key] = url
    end
    return entries
end

-- M.registry(): the merged view used by this plugin's pickers and lookups.
-- Called by: M.eligible_sybase(), M.resolve(), sybase.objects
-- Returns: table<name, url> — current g:dbs overlaid by the DBUI file, then by
--   the Lua registry (Lua wins on a name conflict)
-- Side effects: none; the returned table is a copy
function M.registry()
    local merged = {}
    for key, url in pairs(vim.g.dbs or {}) do
        merged[key] = url
    end
    for key, url in pairs(sources.dbui) do
        merged[key] = url
    end
    for key, url in pairs(sources.lua) do
        merged[key] = url
    end
    return merged
end

function M.load()
    local dbui = M.load_dbui()
    local lua = load_lua(M.resolve_path())

    -- Publish only the Lua registry to g:dbs. DBUI entries are deliberately
    -- left out (issue #9): vim-dadbod-ui reads connections.json itself, so a
    -- published copy shows every saved connection twice. A Lua entry whose name
    -- already exists in the DBUI file is skipped for the same reason; the
    -- merged registry() still resolves it to the Lua URL.
    local entries = {}
    for key, url in pairs(lua) do
        if dbui[key] == nil then
            entries[key] = url
        end
    end
    vim.g.dbs = entries
    sources = { lua = lua, dbui = dbui }
    return M.registry()
end

function M.eligible_sybase()
    local choices = {}
    for key, url in pairs(M.registry()) do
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
    local url = M.registry()[key]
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
