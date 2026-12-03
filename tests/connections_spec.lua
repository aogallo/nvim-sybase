local H = require 'tests.helpers'
local connections = require 'sybase.connections'
local scratch = assert(vim.env.SYBASE_TEST_SCRATCH)
local notices = {}

local function capture()
    local original = vim.notify
    vim.notify = function(message, level)
        notices[#notices + 1] = { message = tostring(message), level = level }
    end
    return function()
        vim.notify = original
    end
end

local function reload()
    -- Each case starts from an empty g:dbs so assertions compare against the
    -- registry file written by that case only.
    vim.g.dbs = nil
    package.loaded['sybase.connections'] = nil
    return require 'sybase.connections'
end

local function registry(path, entries)
    local lines = { 'return {' }
    for key, url in pairs(entries) do
        lines[#lines + 1] = ('  [%s] = %s,'):format(vim.inspect(key), vim.inspect(url))
    end
    lines[#lines + 1] = '}'
    vim.fn.writefile(lines, path)
end

H.case('valid registry populates g:dbs and returns a copy', function()
    local path = scratch .. '/component-connections.lua'
    registry(path, { app = 'sybase://u:p@h:5000/app', other = 'postgres://u:p@h/db' })
    vim.env.NVIM_DB_CONNECTIONS = path
    local loaded = reload()
    H.equal(vim.g.dbs, {
        app = 'sybase://u:p@h:5000/app',
        other = 'postgres://u:p@h/db',
    })
    local copy = loaded.load()
    copy.app = 'changed'
    H.equal(vim.g.dbs.app, 'sybase://u:p@h:5000/app')
end)

H.case('override resolution and default fallback', function()
    local override = scratch .. '/override-connections.lua'
    vim.env.NVIM_DB_CONNECTIONS = override
    H.equal(connections.resolve_path(), vim.fn.stdpath 'config' .. '/db-connections.lua')
    vim.fn.writefile({ 'return {}' }, override)
    H.equal(connections.resolve_path(), override)
end)

H.case('malformed registry warns once and stays empty', function()
    local restore = capture()
    local path = scratch .. '/bad-connections.lua'
    vim.fn.writefile({ 'return { broken syntax' }, path)
    vim.env.NVIM_DB_CONNECTIONS = path
    local loaded = reload()
    H.equal(vim.g.dbs, {})
    H.equal(#notices, 1)
    loaded.load()
    H.equal(#notices, 1)
    restore()
end)

H.case('missing registry yields an empty trusted table', function()
    vim.env.NVIM_DB_CONNECTIONS = scratch .. '/absent.lua'
    local loaded = reload()
    H.equal(loaded.load(), {})
    H.equal(vim.g.dbs, {})
end)

H.case('mixed schemes produce redacted eligible choices', function()
    local path = scratch .. '/mixed-connections.lua'
    registry(path, {
        ['prod app'] = 'sybase://u:p@h:5000/prod',
        ['a_dev'] = 'sybase://u:p@h:5000/dev',
        mongo = 'mongodb://localhost:27017/app',
    })
    vim.env.NVIM_DB_CONNECTIONS = path
    local loaded = reload()
    H.equal(loaded.eligible_sybase(), {
        { key = 'a_dev', label = 'a_dev' },
        { key = 'prod app', label = 'prod app' },
    })
    H.equal(vim.inspect(loaded.eligible_sybase()):find('sybase://', 1, true), nil)
end)

H.case('dbui connections.json feeds the plugin without duplicating g:dbs', function()
    local path = scratch .. '/component-connections.lua'
    registry(path, { lua_conn = 'sybase://u:p@h:5000/lua_db' })
    vim.env.NVIM_DB_CONNECTIONS = path

    local dbui_path = scratch .. '/db_ui/connections.json'
    vim.fn.mkdir(vim.fn.fnamemodify(dbui_path, ':h'), 'p')
    vim.fn.writefile({
        vim.fn.json_encode {
            { name = 'dbui_conn', url = 'sybase://u:p@h:5000/dbui_db' },
            { name = 'lua_conn', url = 'sybase://u:p@h:5000/should_be_overridden' },
        },
    }, dbui_path)
    vim.g.db_ui_save_location = scratch .. '/db_ui'

    local loaded = reload()
    -- DBUI lists its own connections.json, so its entries — and any Lua entry
    -- sharing a name with one — must never reach g:dbs: that copy is the
    -- duplicate-connection bug (issue #9).
    H.equal(vim.g.dbs['dbui_conn'], nil)
    H.equal(vim.g.dbs['lua_conn'], nil)
    -- The plugin's own pickers still see both sources; Lua wins on conflict.
    H.equal(loaded.registry()['dbui_conn'], 'sybase://u:p@h:5000/dbui_db')
    H.equal(loaded.registry()['lua_conn'], 'sybase://u:p@h:5000/lua_db')
    H.equal(#loaded.eligible_sybase(), 2)

    vim.g.db_ui_save_location = nil
end)

H.case('dbui connections.json absent or malformed is silently ignored', function()
    local path = scratch .. '/component-connections.lua'
    registry(path, { only_lua = 'sybase://u:p@h:5000/db' })
    vim.env.NVIM_DB_CONNECTIONS = path
    vim.g.db_ui_save_location = scratch .. '/no_such_dir'

    local loaded = reload()
    H.equal(vim.g.dbs, { only_lua = 'sybase://u:p@h:5000/db' })

    -- Malformed JSON is also silently skipped.
    local dbui_path = scratch .. '/bad_db_ui/connections.json'
    vim.fn.mkdir(vim.fn.fnamemodify(dbui_path, ':h'), 'p')
    vim.fn.writefile({ 'not json at all' }, dbui_path)
    vim.g.db_ui_save_location = scratch .. '/bad_db_ui'

    loaded = reload()
    H.equal(vim.g.dbs, { only_lua = 'sybase://u:p@h:5000/db' })

    vim.g.db_ui_save_location = nil
end)

H.case('resolve copies a snapshot and rejects stale keys', function()
    local path = scratch .. '/resolve-connections.lua'
    registry(path, { app = 'sybase://u:p@h:5000/prod' })
    vim.env.NVIM_DB_CONNECTIONS = path
    local loaded = reload()
    local snapshot = assert(select(1, loaded.resolve 'app'))
    H.equal(snapshot, {
        connection_key = 'app',
        url = 'sybase://u:p@h:5000/prod',
        database = 'prod',
    })
    snapshot.database = 'changed'
    H.equal(loaded.resolve('app').database, 'prod')
    local value, err = loaded.resolve 'missing'
    H.equal(value, nil)
    H.equal(err.code, 'E_CONNECTION')
end)
