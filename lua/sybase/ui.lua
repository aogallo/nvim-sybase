-- Thin editor-facing seams for the source wizard. Every prompt and progress
-- surface is replaceable in tests; the wizard itself never owns a UI plugin.
local M = {}

M.CANCEL_HINT = 'Cancel: :SybaseCancel'

function M.input(opts, callback)
    vim.ui.input(opts, callback)
end

function M.select(items, opts, callback)
    vim.ui.select(items, opts, callback)
end

-- Progress is informational, not a prompt. The caller supplies the full text,
-- including the visible cancellation hint, so progress seams are testable.
function M.progress(message)
    vim.notify(message, vim.log.levels.INFO)
end

function M.clear_progress() end

return M
