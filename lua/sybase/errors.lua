local M = {}

local remedies = {
    E_CONFIG = 'Correct the setup option and call setup before first use.',
    E_ALREADY_SETUP = 'Configure the plugin before its first use or restart Neovim.',
    E_DEPENDENCY = 'Install the required vim-dadbod dependency.',
    E_COMMAND_CONFLICT = 'Rename or remove the existing command, then restart Neovim.',
    E_NO_RESULT = 'Run a :DB query, then recall its result.',
    E_INPUT = 'Correct the requested input and try again.',
    E_CLIENT_MISSING = 'Install an ASE-compatible isql or configure its executable path.',
    E_CLIENT_EXIT = 'Check the client, network and login configuration, then retry explicitly.',
    E_DATABASE = 'Check database spelling and access permissions, then enter the database again.',
    E_SOURCE = 'Check the object name, ownership, permissions and whether its text is hidden.',
    E_TIMEOUT = 'Check connectivity or increase timeout_ms, then retry explicitly.',
    E_CANCELLED = 'Start a new request when ready.',
    E_PRESENTATION = 'Check the editor state and start a new source request.',
}

-- Never include raw client exceptions, output, argv or connection URLs.
function M.new(code, step, message, request_id)
    return {
        code = code,
        step = step,
        message = message,
        remedy = remedies[code] or 'Check the plugin configuration and try again.',
        request_id = request_id,
    }
end

function M.outcome(code, step, message, request_id)
    return { ok = false, error = M.new(code, step, message, request_id) }
end

return M
