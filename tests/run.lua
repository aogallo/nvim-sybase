local root = vim.fs.dirname(vim.fs.dirname(vim.fn.fnamemodify(debug.getinfo(1, 'S').source:sub(2), ':p')))
local components = {
    'adapter',
    'connections',
    'context',
    'query_buffer',
    'objects',
    'results',
    'completion',
    'wizard',
    'setup',
}
local legacy = {
    'sybase_adapter_smoke',
    'sybase_objects_smoke',
    'db_connections_smoke',
    'db_context_smoke',
    'db_objects_scope_smoke',
    'db_objects_save_smoke',
    'db_results_smoke',
    'db_completion_smoke',
    'db_completion_toggle_smoke',
    'db_completion_gate_healthy_smoke',
}
local consumers = { 'buffer_visibility_smoke', 'db_jump_smoke' }

local function run()
    local dependency = root .. '/.deps/vim-dadbod'
    local lock = vim.json.decode(table.concat(vim.fn.readfile(root .. '/tests/dependencies.json'), '\n'))
    local revision = vim.system({ 'git', '-C', dependency, 'rev-parse', 'HEAD' }, { text = true }):wait()
    assert(
        revision.code == 0 and vim.trim(revision.stdout) == lock['vim-dadbod'].revision,
        'Missing or incorrectly pinned Dadbod fixture'
    )
    local selection, runtime, mode = {}, root, 'plugin'
    local function append(path)
        assert(vim.fn.filereadable(path) == 1, 'Missing suite: ' .. path)
        selection[#selection + 1] = path
    end
    if arg[1] == '--self-test' and #arg == 1 then
        selection = { '--self-test' }
    elseif arg[1] == '--suite' and #arg == 2 then
        assert(vim.tbl_contains(components, arg[2]), 'Unknown suite: ' .. tostring(arg[2]))
        append(root .. '/tests/' .. arg[2] .. '_spec.lua')
        if arg[2] == 'adapter' then
            append(root .. '/tests/adapter_lua_spec.lua')
            append(root .. '/tests/process_integration.lua')
            append(root .. '/tests/legacy/sybase_adapter_smoke.lua')
            append(root .. '/tests/legacy/sybase_objects_smoke.lua')
        elseif arg[2] == 'connections' then
            append(root .. '/tests/legacy/db_connections_smoke.lua')
        elseif arg[2] == 'context' then
            append(root .. '/tests/legacy/db_context_smoke.lua')
        elseif arg[2] == 'objects' then
            append(root .. '/tests/legacy/db_objects_scope_smoke.lua')
            append(root .. '/tests/legacy/db_objects_save_smoke.lua')
        elseif arg[2] == 'results' then
            append(root .. '/tests/legacy/db_results_smoke.lua')
        elseif arg[2] == 'completion' then
            append(root .. '/tests/legacy/db_completion_smoke.lua')
            append(root .. '/tests/legacy/db_completion_toggle_smoke.lua')
            append(root .. '/tests/legacy/db_completion_gate_healthy_smoke.lua')
        elseif arg[2] == 'wizard' then
            append(root .. '/tests/wizard_integration.lua')
        elseif arg[2] == 'setup' then
            append(root .. '/tests/public_api_integration.lua')
        end
    elseif (arg[1] == '--baseline' or arg[1] == '--dotfiles-consumers') and #arg == 2 then
        runtime = vim.fs.normalize(arg[2])
        mode = arg[1] == '--baseline' and 'baseline' or 'consumers'
        if mode == 'baseline' then
            for _, name in ipairs(legacy) do
                append(runtime .. '/lua/tests/' .. name .. '.lua')
            end
        end
        for _, name in ipairs(consumers) do
            append(runtime .. '/lua/tests/' .. name .. '.lua')
        end
    elseif arg[1] == '--all' and #arg == 1 then
        append(root .. '/tests/adapter_lua_spec.lua')
        for _, name in ipairs(components) do
            append(root .. '/tests/' .. name .. '_spec.lua')
        end
        for _, name in ipairs { 'process_integration', 'wizard_integration', 'public_api_integration' } do
            append(root .. '/tests/' .. name .. '.lua')
        end
        for _, name in ipairs(legacy) do
            append(root .. '/tests/legacy/' .. name .. '.lua')
        end
    else
        error 'Unknown selection or invalid arguments'
    end
    assert(#selection > 0, 'Zero suites selected')
    local passed, failed, cases = 0, 0, 0
    for _, path in ipairs(selection) do
        local scratch = root .. '/tests/.scratch/' .. tostring(vim.uv.os_getpid()) .. '-' .. tostring(vim.uv.hrtime())
        vim.fn.mkdir(scratch, 'p')
        local result = vim.system({
            vim.v.progpath,
            '--headless',
            '-u',
            root .. '/tests/minimal_init.lua',
            '-l',
            root .. '/tests/helpers.lua',
            '--child',
            root,
            path,
            runtime,
            mode,
        }, {
            text = true,
            env = {
                NVIM_APPNAME = 'nvim-sybase-test',
                SYBASE_BASELINE_PACK = vim.fn.stdpath 'data' .. '/site/pack/core/opt/',
                SYBASE_TEST_SCRATCH = scratch,
                TMPDIR = scratch,
                TMP = scratch,
                TEMP = scratch,
                XDG_CONFIG_HOME = scratch .. '/config',
                XDG_DATA_HOME = scratch .. '/data',
                XDG_CACHE_HOME = scratch .. '/cache',
                XDG_STATE_HOME = scratch .. '/state',
                PATH = vim.fs.dirname(vim.v.progpath) .. (vim.fn.has 'win32' == 1 and ';' or ':') .. vim.env.PATH,
            },
        }):wait(60000)
        local output = (result.stdout or '') .. (result.stderr or '')
        local count = select(2, output:gsub('PASS ', ''))
        cases = cases + count
        if result.code ~= 0 or count == 0 or output:find('FAIL ', 1, true) then
            io.write(output .. '\n')
            failed = failed + 1
            print('SUITE FAILED: ' .. path .. ' (exit ' .. result.code .. ', assertions ' .. count .. ')')
        else
            passed = passed + 1
            print(('SUITE PASSED: %s (%d assertions/cases)'):format(path, count))
        end
    end
    print(('TOTAL: %d suites passed, %d failed, 0 skipped; %d passing assertions/cases'):format(passed, failed, cases))
    assert(cases > 0 and failed == 0, 'Test selection failed')
end

local ok, err = xpcall(run, debug.traceback)
if not ok then
    print(err)
    vim.cmd 'cquit 1'
end
