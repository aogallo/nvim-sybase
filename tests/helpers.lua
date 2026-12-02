local H = { cases = 0 }

function H.equal(actual, expected)
    assert(vim.deep_equal(actual, expected), vim.inspect { actual = actual, expected = expected })
end

function H.case(name, body)
    local ok, err = xpcall(body, debug.traceback)
    if not ok then
        error('FAIL ' .. name .. '\n' .. err)
    end
    H.cases = H.cases + 1
    print('PASS ' .. name)
end

function H.wait(predicate, timeout)
    assert(vim.wait(timeout or 2000, predicate, 5), 'Timed out waiting for test condition')
end

-- This file is both the shared assertion module and the isolated child entry.
if arg and arg[1] == '--child' then
    local root, suite, runtime, mode = arg[2], arg[3], arg[4], arg[5]
    local scratch = assert(vim.env.SYBASE_TEST_SCRATCH, 'Missing isolated scratch directory')
    vim.fn.mkdir(scratch, 'p')
    local serial = 0
    vim.fn.tempname = function()
        serial = serial + 1
        return scratch .. '/temp-' .. serial
    end
    vim.env.NVIM_DB_CONNECTIONS = scratch .. '/absent-connections.lua'
    vim.opt.runtimepath:prepend(root .. '/.deps/vim-dadbod')
    vim.opt.runtimepath:prepend(runtime)
    if mode ~= 'baseline' then
        vim.opt.runtimepath:prepend(root)
    end
    vim.cmd.cd(runtime)
    vim.cmd 'runtime plugin/dadbod.vim'
    if mode == 'baseline' then
        -- Explicit local baseline dependencies, never the personal init.
        local opt = assert(vim.env.SYBASE_BASELINE_PACK, 'Missing explicit baseline dependency root')
        for _, name in ipairs { 'vim-dadbod-completion', 'blink.cmp', 'which-key.nvim' } do
            assert(vim.fn.isdirectory(opt .. name) == 1, 'Missing baseline dependency: ' .. name)
            vim.opt.runtimepath:append(opt .. name)
        end
        if suite:find('/db_completion', 1, true) then
            require('config.db_completion').setup()
        end
    end
    local ok, err = xpcall(function()
        if suite == '--self-test' then
            H.case('child uses selected executable', function()
                assert(vim.fn.executable(vim.v.progpath) == 1)
            end)
            H.case('personal packages disabled', function()
                H.equal(vim.o.packpath, '')
            end)
            H.case('scratch stays inside checkout', function()
                assert(vim.fn.tempname():sub(1, #scratch) == scratch)
                local native = vim.api.nvim_eval 'tempname()'
                assert(native:sub(1, #scratch) == scratch, 'Native Vimscript temp files escaped test scratch')
            end)
            H.case('no real registry', function()
                H.equal(vim.fn.filereadable(vim.env.NVIM_DB_CONNECTIONS), 0)
            end)
            H.case('fixture exists', function()
                H.equal(vim.fn.filereadable(root .. '/tests/fixtures/fake_isql.lua'), 1)
            end)
            H.case('dependency is discoverable', function()
                assert(#vim.api.nvim_get_runtime_file('autoload/db.vim', false) == 1)
            end)
        else
            assert(vim.fn.filereadable(suite) == 1, 'Missing suite: ' .. suite)
            package.loaded['tests.helpers'] = H
            vim.cmd.source(suite)
        end
    end, debug.traceback)
    if not ok then
        print(err)
        vim.cmd 'cquit 1'
    end
    vim.cmd 'qa!'
end

return H
