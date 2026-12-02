local errors = require 'sybase.errors'
local process = require 'sybase.process'
local dadbod = require 'sybase.dadbod'
local M = {}

function M.valid_database(value)
    return type(value) == 'string' and value:match '^[A-Za-z0-9_$#]+$' ~= nil
end

function M.valid_object(value)
    return type(value) == 'string' and value:find '%S' ~= nil and not value:find '[%z\r\n]'
end

function M.execute(request, callback)
    local step = request.operation == 'source_ddl' and 'retrieval' or 'database'
    local function fail(code, message)
        return errors.outcome(code, step, message, request.request_id)
    end
    local valid = request.operation == 'databases'
        or (
            M.valid_database(request.database)
            and (request.operation ~= 'source_ddl' or M.valid_object(request.object))
        )
    local ok, prepared = false, nil
    if valid then
        ok, prepared = pcall(dadbod._prepare, request)
    end
    if not ok then
        -- Validation failures obey the same deferred, exactly-once process seam.
        return process.start({ timeout_ms = 0, request_id = request.request_id, step = step }, function()
            callback(fail('E_INPUT', 'The requested connection, database or object is invalid.'))
        end)
    end
    return process.start({
        argv = prepared.argv,
        stdin = prepared.stdin,
        timeout_ms = request.timeout_ms or 30000,
        request_id = request.request_id,
        step = step,
    }, function(outcome)
        if not outcome.ok then
            callback(outcome)
            return
        end
        local decoded, value = pcall(
            dadbod._decode,
            request,
            vim.split(outcome.value.stdout:gsub('\r\n', '\n'):gsub('\r', '\n'), '\n', { plain = true }),
            prepared.frame,
            vim.split(outcome.value.stderr:gsub('\r\n', '\n'):gsub('\r', '\n'), '\n', { plain = true })
        )
        if decoded then
            callback { ok = true, value = value }
        elseif tostring(value):find('E_DATABASE', 1, true) then
            callback(fail('E_DATABASE', 'The requested database could not be confirmed in the client session.'))
        elseif tostring(value):find('E_CLIENT_EXIT', 1, true) then
            callback(fail('E_CLIENT_EXIT', 'The server reported a database operation failure.'))
        else
            callback(fail('E_SOURCE', 'Source is absent, inaccessible, hidden or could not be read completely.'))
        end
    end)
end

return M
