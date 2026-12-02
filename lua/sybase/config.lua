-- Effective configuration resolution. Explicit setup options win over the
-- legacy globals; a successful setup freezes the snapshot for the session.
local M = {}
local effective = nil

M.defaults = {
    client = 'isql',
    width = '32000',
    source_mode = 'catalog',
    timeout_ms = 30000,
}

local known = {
    client = true,
    width = true,
    source_mode = true,
    timeout_ms = true,
    integrations = true,
}

local function invalid(key, message)
    return nil,
        {
            code = 'E_CONFIG',
            step = 'setup',
            message = message,
            remedy = 'Correct option ' .. key .. ' before calling setup.',
        }
end

local function valid_client(value)
    if type(value) == 'string' then
        return value ~= ''
    end
    if type(value) ~= 'table' or #value == 0 then
        return false
    end
    for _, part in ipairs(value) do
        if type(part) ~= 'string' or part == '' then
            return false
        end
    end
    return true
end

local function normalize_width(value)
    if type(value) == 'number' and value > 0 and value == math.floor(value) then
        return tostring(value)
    end
    if type(value) == 'string' and value:match '^[0-9]+$' and tonumber(value) > 0 then
        return value
    end
    return nil
end

function M.resolve(opts)
    opts = opts or {}
    if type(opts) ~= 'table' then
        return invalid('opts', 'setup expects a table of options.')
    end
    for key in pairs(opts) do
        if not known[key] then
            return invalid(key, 'Unknown setup option.')
        end
    end

    local integrations = opts.integrations or {}
    if type(integrations) ~= 'table' then
        return invalid('integrations', 'integrations must be a table.')
    end
    local registrar = integrations.register_reopen_handler
    if registrar ~= nil and type(registrar) ~= 'function' then
        return invalid('integrations.register_reopen_handler', 'The optional registrar must be a function.')
    end

    local client = opts.client
    if client == nil then
        client = vim.g.db_sybase_client
    end
    if client == nil then
        client = M.defaults.client
    end
    if not valid_client(client) then
        return invalid('client', 'The client must be a nonempty string or argument list.')
    end

    local width = opts.width
    if width == nil then
        width = vim.g.db_sybase_width
    end
    if width == nil then
        width = M.defaults.width
    end
    width = normalize_width(width)
    if not width then
        return invalid('width', 'The client width must be a positive decimal value.')
    end

    local source_mode = opts.source_mode
    if source_mode == nil then
        local legacy = vim.g.db_sybase_source_mode
        source_mode = legacy == 'showsql' and 'showsql' or 'catalog'
    elseif source_mode ~= 'catalog' and source_mode ~= 'showsql' then
        return invalid('source_mode', 'source_mode must be catalog or showsql.')
    end

    local timeout_ms = opts.timeout_ms
    if timeout_ms == nil then
        timeout_ms = M.defaults.timeout_ms
    end
    if type(timeout_ms) ~= 'number' or timeout_ms <= 0 or timeout_ms ~= math.floor(timeout_ms) then
        return invalid('timeout_ms', 'The timeout must be a positive integer.')
    end

    return {
        client = vim.deepcopy(client),
        width = width,
        source_mode = source_mode,
        timeout_ms = timeout_ms,
        registrar = registrar,
    }
end

function M.equivalent(a, b)
    if a == b then
        return true
    end
    if type(a) ~= 'table' or type(b) ~= 'table' then
        return false
    end
    return vim.deep_equal(a.client, b.client)
        and a.width == b.width
        and a.source_mode == b.source_mode
        and a.timeout_ms == b.timeout_ms
        and a.registrar == b.registrar
end

-- Called only at successful setup's commit boundary. The adapter receives
-- defensive copies through option(), never the private effective table.
function M.bridge(snapshot)
    vim.g.db_sybase_client = vim.deepcopy(snapshot.client)
    vim.g.db_sybase_width = snapshot.width
    vim.g.db_sybase_source_mode = snapshot.source_mode
    effective = vim.deepcopy(snapshot)
end

function M.option(name)
    return effective and vim.deepcopy(effective[name]) or nil
end

function M._reset_for_tests()
    effective = nil
end

return M
