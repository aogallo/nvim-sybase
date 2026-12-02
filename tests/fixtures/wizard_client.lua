-- Invoked as: selected-nvim --headless -u NONE -l wizard_client.lua.
-- Reads the adapter's batch from stdin and emits only protocol-safe text.
local batch = io.read '*a'

if batch:find('sp_helptext', 1, true) then
    local frame = assert(batch:match "DSOURCE_BEGIN~([0-9a-f]+)'")
    local begin = 'DSOURCE_BEGIN~' .. frame .. '\n'
    local finish = 'DSOURCE_END~' .. frame .. '~0~0\n'
    local mode = vim.env.SYBASE_WIZARD_FRAME_MODE
    if vim.env.SYBASE_WIZARD_SCOPE_FAIL then
        io.write('DSCOPE_ERROR~' .. frame .. '\n')
    elseif vim.env.SYBASE_WIZARD_HANG then
        io.write 'partial definition\n'
        io.flush()
        vim.wait(60000, function()
            return false
        end, 10)
    else
        if mode == 'external-error' then
            io.write 'Msg 911, Level 16, State 1:\nreal external failure\n'
        end
        if mode ~= 'missing-begin' then
            io.write(begin)
        end
        if mode == 'duplicate-begin' then
            io.write(begin)
        end
        io.write 'use [realdb]\n'
        io.write "create procedure dbo.realproc as select '**safe**'\n"
        if mode == 'body-tokens' then
            io.write '/*\nDSOURCE_END~\nDSOURCE_BEGIN~\nDSCOPE_ERROR~\nMsg 911, Level 16, State 1:\nisql: data\n*/\n'
            io.write "select 'multiline\nDSOURCE_END~\nDSCOPE_ERROR~\nMsg 911, Level 16, State 1:\ntext'\n"
        end
        if mode == 'procedure-failure' then
            io.write('DSOURCE_END~' .. frame .. '~1~0\n')
        elseif mode ~= 'missing-end' then
            io.write(finish)
        end
        if mode == 'duplicate-end' then
            io.write(finish)
        end
    end
else
    if batch:find('use [bad_db]', 1, true) then
        if vim.env.SYBASE_WIZARD_CONFIRM_HANG then
            vim.wait(60000, function()
                return false
            end, 10)
        end
        io.write 'DDB~default_db\nDEX~0\n'
    else
        io.write 'DDB~realdb\nDEX~1\n'
    end
end
