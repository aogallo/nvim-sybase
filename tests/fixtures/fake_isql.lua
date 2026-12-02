-- Invoked as: selected-nvim --headless -u NONE -l fake_isql.lua <mode> [args].
-- Reads stdin as data; it never evaluates returned SQL.
local mode = arg[1]
local input = io.read '*a'
if mode == 'legacy-source-probe' then
    assert(arg[2] == 'snapshot-fixed-argument')
    local width
    for index, argument in ipairs(arg) do
        if argument == '-w' then
            width = arg[index + 1]
        end
    end
    if input:find("'showsql,noparams'", 1, true) then
        io.write('create procedure p as select ' .. assert(width) .. ' as showsql_mode\n')
    elseif input:find('convert(varchar(255), text)', 1, true) then
        io.write('create procedure p as select ' .. assert(width) .. ' as catalog_mode\n')
    else
        io.write 'OK\n' -- hidden-text probe
    end
elseif mode == 'scope-error' then
    io.write('DSCOPE_ERROR~' .. assert(input:match "DSOURCE_BEGIN~([0-9a-f]+)'") .. '\n')
elseif mode == 'canned-source' then
    local frame = assert(input:match "DSOURCE_BEGIN~([0-9a-f]+)'")
    io.write('DSOURCE_BEGIN~' .. frame .. '\n')
    for _, line in ipairs(vim.fn.readfile(assert(arg[2]))) do
        io.write(line .. '\n')
    end
    io.write('DSOURCE_END~' .. frame .. '~0~0\n')
elseif mode == 'canned' then
    for _, line in ipairs(vim.fn.readfile(assert(arg[2]))) do
        io.write(line .. '\n')
    end
elseif mode == 'hang' then
    io.write 'partial source'
    io.flush()
    vim.wait(60000, function()
        return false
    end, 10)
elseif mode == 'delay' then
    vim.wait(200, function()
        return false
    end, 10)
    io.write 'complete source\n'
elseif mode == 'exit' then
    io.write 'synthetic failure\n'
    os.exit(2)
elseif mode == 'server-error' then
    io.write 'Msg 911, Level 16, State 1:\nSynthetic database failure\n'
elseif mode == 'echo' then
    io.write(vim.json.encode { args = vim.list_slice(arg, 2), stdin = input })
elseif mode == 'count-ok' or mode == 'count-fail' or mode == 'count-empty' then
    -- Completion-gate harness: one counted invocation, no shell dependency.
    local path = vim.env.DB_SMOKE_COUNT
    if path then
        local handle = io.open(path, 'a')
        if handle then
            handle:write 'x\n'
            handle:close()
        end
    end
    if mode == 'count-fail' then
        io.write 'sqsh: Unable to connect to server\n'
        os.exit(1)
    elseif mode == 'count-ok' then
        io.write 'mytable\n'
    end
else
    error 'Unknown fake client mode'
end
