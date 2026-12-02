local H = require 'tests.helpers'
local context = require 'sybase.context'

local function buffer(lines, url)
    local bufnr = vim.api.nvim_create_buf(true, false)
    vim.bo[bufnr].filetype = 'sql'
    if url ~= nil then
        vim.b[bufnr].db = url
    end
    vim.api.nvim_buf_set_lines(bufnr, 0, -1, false, lines or {})
    return bufnr
end

H.case('string and accepted table bindings are read', function()
    local url = 'sybase://u:p@h:5000/app'
    H.equal(context.url_from_buffer(buffer({}, url)), url)
    H.equal(context.url_from_buffer(buffer({}, { conn = url })), url)
    H.equal(context.url_from_buffer(buffer({}, { db_url = url })), url)
    H.equal(context.url_from_buffer(0), nil)
end)

H.case('unbound, non-Sybase and malformed bindings stay unbound', function()
    H.equal(context.url_from_buffer(buffer {}), nil)
    H.equal(context.url_from_buffer(buffer({}, 42)), nil)
    H.equal(context.url_from_buffer(buffer({}, {})), nil)
    H.equal(context.url_database 'postgres://u:p@h/db', nil)
    H.equal(context.url_database 'not a url', nil)
end)

H.case('database derivation agrees with the URL boundary', function()
    H.equal(context.url_database 'sybase://u:p@h:5000/app', 'app')
    H.equal(context.url_database 'sybase://u@h/tmp$db?charset=utf8', 'tmp$db')
    H.equal(context.url_database 'sybase://u@h/tmp$#fragment', 'tmp$')
    H.equal(context.url_database 'sybase://u@h', nil)
    H.equal(context.database(buffer({}, 'sybase://u:p@h:5000/app')), 'app')
end)

H.case('status label stays redacted and warns on conflicting switches', function()
    local safe = buffer({ 'use other', 'select 1' }, 'sybase://u:p@h:5000/app')
    H.equal(context.label(safe), 'DB app ⚠ other')
    H.equal(context.conflict(safe), true)
    local message = context.switch_message(safe)
    assert(message:find('app', 1, true) and message:find('other', 1, true))
    assert(not message:find('sybase://', 1, true))
    local clean = buffer({ 'use app', 'select 1' }, 'sybase://u:p@h:5000/app')
    H.equal(context.label(clean), 'DB app')
    H.equal(context.conflict(clean), false)
end)

H.case('comments and strings do not create a switch', function()
    H.equal(context.switches(buffer { '-- use other' }), nil)
    H.equal(context.switches(buffer { "select 'use other'" }), nil)
    H.equal(context.switches(buffer { '/*', 'use other', '*/' }), nil)
    H.equal(context.switches(buffer { 'use first', 'use second' }).name, 'second')
    H.equal(context.switches(buffer { 'select * from owner..thing' }).name, 'owner..thing')
end)

H.case('snapshots are private and invalid buffers are safe', function()
    local url = 'sybase://u:p@h:5000/app'
    local bufnr = buffer({}, url)
    local snapshot = assert(context.snapshot(bufnr))
    H.equal(snapshot, { origin_bufnr = bufnr, url = url, database = 'app' })
    snapshot.database = 'changed'
    H.equal(context.database(bufnr), 'app')
    vim.api.nvim_buf_delete(bufnr, { force = true })
    H.equal(context.url_from_buffer(bufnr), nil)
    H.equal(context.snapshot(bufnr), nil)
    H.equal(context.label(bufnr), '')
    H.equal(context.conflict(bufnr), false)
    H.equal(context.label(999999), '')
end)
