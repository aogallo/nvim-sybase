if vim.g.loaded_sybase == 1 then
    return
end
vim.g.loaded_sybase = 1

local ok, sybase = pcall(require, 'sybase')
if not ok then
    return
end
local registered, err = sybase.register_commands()
if not registered and err then
    vim.notify('Sybase setup: ' .. err.step .. ': ' .. err.message .. ' ' .. (err.remedy or ''), vim.log.levels.WARN)
end
