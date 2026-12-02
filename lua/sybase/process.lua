local errors = require 'sybase.errors'
local M = {}
local sequence = 0
local owned = {}

-- Logical completion is independent of process reaping. Retain ownership until
-- exit even when a deadline or cancellation has already delivered an outcome.
function M.start(options, callback)
    sequence = sequence + 1
    local id = sequence
    local operation = { id = id, done = false }
    owned[id] = operation
    local timer = assert(vim.uv.new_timer())
    local function finish(outcome)
        if operation.done then
            return
        end
        operation.done = true
        timer:stop()
        timer:close()
        vim.schedule(function()
            callback(outcome)
        end)
    end
    local function fail(code, message)
        finish(errors.outcome(code, options.step or 'retrieval', message, options.request_id))
    end
    local function terminate()
        if operation.process then
            -- SIGKILL is supported by the selected 0.10 API on Unix and is
            -- translated by libuv on Windows. No blocking wait or shell.
            local ok = pcall(operation.process.kill, operation.process, 9)
            if not ok then
                vim.schedule(function()
                    vim.notify('Sybase: client cleanup could not be requested.', vim.log.levels.WARN)
                end)
            end
        end
    end
    local handle = {
        id = id,
        cancel = function()
            if operation.done then
                return
            end
            fail('E_CANCELLED', 'Operation cancelled.')
            terminate()
        end,
    }
    if type(options.timeout_ms) ~= 'number' or options.timeout_ms <= 0 then
        fail('E_INPUT', 'Operation requires a positive timeout.')
        owned[id] = nil
        return handle
    end
    local ok, process = pcall(vim.system, options.argv, {
        stdin = options.stdin,
        text = true,
    }, function(result)
        owned[id] = nil
        if operation.done then
            return
        end
        if result.code ~= 0 then
            fail('E_CLIENT_EXIT', 'The database client exited unsuccessfully.')
        else
            finish { ok = true, value = { stdout = result.stdout or '', stderr = result.stderr or '' } }
        end
    end)
    if not ok then
        owned[id] = nil
        fail('E_CLIENT_MISSING', 'The configured database client could not be started.')
        return handle
    end
    operation.process = process
    timer:start(options.timeout_ms, 0, function()
        if operation.done then
            return
        end
        fail('E_TIMEOUT', 'The database operation exceeded its deadline.')
        terminate()
    end)
    return handle
end

return M
