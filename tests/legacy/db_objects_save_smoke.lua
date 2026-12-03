-- Procedure save dialog smoke test (specs/archive/2026-09-23-002-procedure-save-dialog,
-- quickstart automated check 4). Asserts the headless-testable parts of the save flow
-- in lua/sybase/objects.lua:
--   - suggest_save_name: database-qualified naming, fallback, collision-freedom
--   - write_source: the buffer BECOMES the file — it takes the chosen path as
--     its name, the text reaches disk byte for byte, 'modified' is cleared — and
--     a failed write reverts the name and leaves the buffer modified
--   - needs_confirmation: overwrite guard before/after a file exists
--   - default_save_dir: startup root seeded by setup(); never mutated (US2)
--   - run_save_flow: exactly one notification per outcome, the buffer state that
--     follows a save, name collisions on the same path, and the draft registry
--     retired once the buffer is a file
-- The assertions are the file on disk and the buffer itself — never a spy on the
-- write primitive. The UI steps are driven through stubbed vim.ui.select/input.
-- Exits with code 1 via :cquit on any assertion failure.

local M = require 'sybase.objects'
local qb = require 'sybase.query_buffer'

local URL = 'sybase://synthetic:synthetic@fixture/app'

local select_calls = {}
local input_calls = {}
local notices = {}

local function fail(ok, name, got, want)
    if ok then
        vim.print('PASS ' .. name)
        return
    end
    vim.print('FAIL ' .. name)
    vim.print('  got:  ' .. vim.inspect(got))
    vim.print('  want: ' .. vim.inspect(want))
    vim.cmd 'cquit'
end

local function next_select()
    if #select_calls == 0 then
        vim.print 'FAIL expected a vim.ui.select call (none pending)'
        vim.cmd 'cquit'
    end
    return table.remove(select_calls, 1)
end

local function next_input()
    if #input_calls == 0 then
        vim.print 'FAIL expected a vim.ui.input call (none pending)'
        vim.cmd 'cquit'
    end
    return table.remove(input_calls, 1)
end

local function pick_tag(choices, tag)
    for _, c in ipairs(choices) do
        if c.tag == tag then
            return c
        end
    end
    vim.print('FAIL could not find saver choice with tag ' .. vim.inspect(tag))
    vim.cmd 'cquit'
end

-- new_buffer(lines): a plain buffer holding `lines`, like the one production
-- creates before the save flow has ever run.
local function new_buffer(lines)
    local bufnr = vim.api.nvim_create_buf(true, false)
    vim.api.nvim_buf_set_lines(bufnr, 0, -1, false, lines)
    return bufnr
end

vim.ui.select = function(items, opts, cb)
    table.insert(select_calls, { items = items, opts = opts, cb = cb })
end
vim.ui.input = function(opts, cb)
    table.insert(input_calls, { opts = opts, cb = cb })
end
vim.notify = function(msg, level)
    table.insert(notices, { msg = msg, level = level })
end

-- US1/US3: file naming (FR-006)
fail(
    M.suggest_save_name('dev_db', 'usp_calc') == 'dev_db.usp_calc.sql',
    'suggest_save_name qualifies by owning database',
    M.suggest_save_name('dev_db', 'usp_calc'),
    'dev_db.usp_calc.sql'
)
fail(
    M.suggest_save_name(nil, 'usp_calc') == 'usp_calc.sql',
    'suggest_save_name falls back to plain name',
    M.suggest_save_name(nil, 'usp_calc'),
    'usp_calc.sql'
)
fail(
    M.suggest_save_name('', 'usp_calc') == 'usp_calc.sql',
    'suggest_save_name treats empty database as absent',
    M.suggest_save_name('', 'usp_calc'),
    'usp_calc.sql'
)
fail(
    M.suggest_save_name('db1', 'proc') ~= M.suggest_save_name('db2', 'proc'),
    'same-named procedures from different databases do not collide',
    { M.suggest_save_name('db1', 'proc'), M.suggest_save_name('db2', 'proc') },
    'two distinct names'
)

-- FR1.1/FR1.3: writing a buffer makes it the file — name assigned, byte-exact
-- text on disk, 'modified' cleared.
local tmp = vim.fn.tempname()
vim.fn.mkdir(tmp, 'p')
local src = {
    'create procedure usp_long as',
    '  -- a line longer than 255 bytes: ' .. string.rep('x', 300),
    '  select 1',
    'go',
}

fail(
    not M.needs_confirmation(tmp, 'usp_long.sql'),
    'overwrite guard is false for a new file',
    M.needs_confirmation(tmp, 'usp_long.sql'),
    false
)

local source_buf = new_buffer(src)
local ok = M.write_source(source_buf, tmp, 'usp_long.sql')
local target = vim.fs.joinpath(tmp, 'usp_long.sql')
fail(
    ok.ok == true and ok.path == target and vim.fn.filereadable(target) == 1,
    'write_source succeeds, creates the file and returns its path',
    ok,
    { ok = true, path = target }
)

local read_back = vim.fn.readfile(target)
fail(vim.deep_equal(read_back, src), 'write_source roundtrip is byte-exact (incl. >255-byte line)', read_back, src)
fail(
    vim.api.nvim_buf_get_name(source_buf) == target,
    'the saved buffer takes the target path as its name',
    vim.api.nvim_buf_get_name(source_buf),
    target
)
fail(vim.bo[source_buf].modified == false, 'the saved buffer is no longer modified', vim.bo[source_buf].modified, false)

fail(
    M.needs_confirmation(tmp, 'usp_long.sql'),
    'overwrite guard is true once the file exists',
    M.needs_confirmation(tmp, 'usp_long.sql'),
    true
)

-- FR2.4: a failed write reports an actionable error, reverts the name the buffer
-- carried before, and leaves it modified — never claiming a file it did not write.
local bad = vim.fs.joinpath(tmp, 'does-not-exist') -- parent does not exist
local failed = M.write_source(source_buf, bad, 'usp_long.sql')
fail(
    failed.ok == false and type(failed.error) == 'string' and failed.error ~= '',
    'write_source to a non-existent target returns an actionable error',
    failed,
    { ok = false, error = '<message>' }
)
fail(
    type(failed.error) == 'string' and failed.error:find('usp_long.sql', 1, true) ~= nil,
    'the failure names the file it could not write',
    failed.error,
    '<message naming usp_long.sql>'
)
fail(
    vim.api.nvim_buf_get_name(source_buf) == target,
    'a failed write reverts the name to the file the buffer still represents',
    vim.api.nvim_buf_get_name(source_buf),
    target
)
fail(
    vim.bo[source_buf].modified == true,
    'a failed write leaves the buffer modified',
    vim.bo[source_buf].modified,
    true
)
fail(
    vim.fn.filereadable(vim.fs.joinpath(bad, 'usp_long.sql')) == 0,
    'a failed write creates no file',
    vim.fn.filereadable(vim.fs.joinpath(bad, 'usp_long.sql')),
    0
)

-- US2: startup root default is seeded once and never mutated (FR-002/FR-003)
local root = vim.fs.joinpath(tmp, 'launch-root')
M.setup(root)
fail(
    M.default_save_dir() == vim.fs.normalize(root),
    'default_save_dir reflects the startup root from setup()',
    M.default_save_dir(),
    vim.fs.normalize(root)
)
local flow = M.run_save_flow -- UI flow is interactive; asserting it exists as a callable entry
fail(type(flow) == 'function', 'run_save_flow entry is a function', type(flow), 'function')
fail(
    M.default_save_dir() == vim.fs.normalize(root),
    'default dir is not mutated by touching the flow',
    M.default_save_dir(),
    vim.fs.normalize(root)
)

-- US2 (007) / FR1.2: the flow saves the BUFFER, so the file and the editor agree
-- afterwards — the file holds the buffer text, the buffer carries its path as its
-- name, and it is no longer modified.
--
-- Drive run_save_flow headlessly: pick_save_target -> [type a path…] ->
-- vim.ui.input(relative) -> create-directory confirm -> write through the buffer -> notify.
local flow_row = { name = 'usp_flow', database = 'flow_db' }
local flow_lines = { 'create procedure usp_flow as', 'go' }
local dest = vim.fs.joinpath(root, 'dest')
local flow_target = vim.fs.joinpath(dest, 'flow_db.usp_flow.sql')
local flow_buf = qb.open(URL, 'usp_flow', flow_lines, 'flow_db')

-- fresh save to a relative typed path
local notices_before = #notices
M.run_save_flow(flow_row, flow_lines, flow_buf)
local saver = next_select()
fail(
    saver.opts.prompt:find('Save procedure to', 1, true) ~= nil,
    'US2: save picker opens from run_save_flow',
    saver.opts.prompt,
    '<Save procedure to>'
)
saver.cb(pick_tag(saver.items, 'type'))
next_input().cb 'dest'
local create_dir = next_select()
fail(
    create_dir.items[1] == 'Create directory',
    'US2: typed non-existent path asks to create the directory',
    create_dir.items,
    '{"Create directory", "Cancel"}'
)
create_dir.cb 'Create directory'
fail(#notices == notices_before + 1, 'US2: fresh save fires exactly one notification', #notices, notices_before + 1)
local saved_notice = notices[#notices]
fail(
    saved_notice ~= nil
        and saved_notice.msg:find('flow_db.usp_flow.sql', 1, true) ~= nil
        and saved_notice.msg:find(dest, 1, true) ~= nil
        and saved_notice.level == vim.log.levels.INFO,
    'US2: notification carries the full resolved path and filename',
    saved_notice,
    '<SybaseObjects: saved <dest>/flow_db.usp_flow.sql>'
)
fail(
    vim.fn.filereadable(flow_target) == 1,
    'US2: file exists in the confirmed destination',
    vim.fn.filereadable(flow_target),
    1
)
fail(
    vim.deep_equal(vim.fn.readfile(flow_target), flow_lines),
    'US2: the file holds exactly the buffer text',
    vim.fn.readfile(flow_target),
    flow_lines
)
fail(
    vim.api.nvim_buf_get_name(flow_buf) == flow_target,
    'FR1.1: the saved source buffer is named by the file it was saved to',
    vim.api.nvim_buf_get_name(flow_buf),
    flow_target
)
fail(
    vim.bo[flow_buf].modified == false,
    'FR1.3: the saved source buffer is not modified',
    vim.bo[flow_buf].modified,
    false
)
fail(vim.b[flow_buf].db == URL, 'FR3.2: the saved source buffer keeps its connection', vim.b[flow_buf].db, URL)
fail(
    vim.bo[flow_buf].filetype == 'sql',
    'FR3.2: the saved source buffer keeps its filetype',
    vim.bo[flow_buf].filetype,
    'sql'
)
fail(
    vim.fn.filereadable(vim.fs.joinpath(root, 'flow_db.usp_flow.sql')) == 0,
    'US2: no file leaked into the startup root',
    vim.fn.filereadable(vim.fs.joinpath(root, 'flow_db.usp_flow.sql')),
    0
)

-- FR1.4: a later :w on that buffer writes the same path — no bang, no dialog.
local appended = { 'create procedure usp_flow as', 'go', '-- appended after the save' }
vim.api.nvim_buf_set_lines(flow_buf, -1, -1, false, { '-- appended after the save' })
local rewritten, write_error = pcall(vim.api.nvim_buf_call, flow_buf, function()
    vim.cmd 'write'
end)
fail(rewritten == true, 'FR1.4: a later :w on the saved buffer writes without a bang', write_error, nil)
fail(
    vim.deep_equal(vim.fn.readfile(flow_target), appended),
    'FR1.4: a later :w targets the same file',
    vim.fn.readfile(flow_target),
    appended
)
fail(
    vim.bo[flow_buf].modified == false,
    'FR1.4: the buffer is clean after its own :w',
    vim.bo[flow_buf].modified,
    false
)
fail(#select_calls == 0, 'FR1.4: a later :w asks nothing', #select_calls, 0)
fail(#input_calls == 0, 'FR1.4: a later :w asks for no path', #input_calls, 0)

-- FR1.1/R-01: saving a second time to the SAME path must not raise E95 — the
-- buffer already owns the name it is about to take.
notices_before = #notices
M.run_save_flow(flow_row, flow_lines, flow_buf)
local again_saver = next_select()
again_saver.cb(pick_tag(again_saver.items, 'type'))
next_input().cb 'dest'
local overwrite = next_select()
fail(
    overwrite.items[1] == 'Overwrite' and overwrite.items[2] == 'Keep existing (cancel)',
    'US2: existing file triggers the overwrite guard',
    overwrite.items,
    '{"Overwrite", "Keep existing (cancel)"}'
)
overwrite.cb 'Overwrite'
fail(#notices == notices_before + 1, 'US2: overwrite save fires exactly one notification', #notices, notices_before + 1)
fail(
    notices[#notices].level == vim.log.levels.INFO,
    'R-01: a second save to the same path succeeds instead of raising E95',
    notices[#notices],
    '<INFO>'
)
fail(
    vim.api.nvim_buf_get_name(flow_buf) == flow_target,
    'R-01: the second save keeps the same buffer name',
    vim.api.nvim_buf_get_name(flow_buf),
    flow_target
)
fail(
    vim.bo[flow_buf].modified == false,
    'R-01: the buffer is clean after the second save',
    vim.bo[flow_buf].modified,
    false
)
fail(
    vim.deep_equal(vim.fn.readfile(flow_target), appended),
    'FR4.1: the second save writes the buffer text it holds now',
    vim.fn.readfile(flow_target),
    appended
)

-- FR2.2/FR2.3: keep-existing writes nothing. A sentinel in the file makes
-- "nothing" observable.
vim.fn.writefile({ 'old file' }, flow_target)
notices_before = #notices
M.run_save_flow(flow_row, flow_lines, flow_buf)
local cancel_saver = next_select()
cancel_saver.cb(pick_tag(cancel_saver.items, 'type'))
next_input().cb 'dest'
local cancel_confirm = next_select()
cancel_confirm.cb 'Keep existing (cancel)'
fail(
    vim.deep_equal(vim.fn.readfile(flow_target), { 'old file' }),
    'US2: keep-existing leaves the file untouched',
    vim.fn.readfile(flow_target),
    { 'old file' }
)
fail(#notices == notices_before, 'US2: keep-existing fires no notification', #notices, notices_before)
fail(
    vim.bo[flow_buf].modified == false,
    'US2: a cancelled overwrite changes no buffer state',
    vim.bo[flow_buf].modified,
    false
)

-- FR2.3/R-02: cancelling the dialog itself touches nothing — the buffer keeps the
-- 'modified' it already had, because its text came from no file.
local cancel_lines = { 'create procedure usp_cancel as', 'go' }
local cancel_buf = qb.open(URL, 'usp_cancel', cancel_lines, 'cancel_db')
local cancel_name = vim.api.nvim_buf_get_name(cancel_buf)
local cancel_target = vim.fs.joinpath(root, 'cancel_db.usp_cancel.sql')
notices_before = #notices
M.run_save_flow({ name = 'usp_cancel', database = 'cancel_db' }, cancel_lines, cancel_buf)
next_select().cb(nil)
fail(#notices == notices_before, 'R-02: cancelling the dialog fires no notification', #notices, notices_before)
fail(
    vim.api.nvim_buf_get_name(cancel_buf) == cancel_name,
    'R-02: cancelling the dialog leaves the buffer name alone',
    vim.api.nvim_buf_get_name(cancel_buf),
    cancel_name
)
fail(
    vim.bo[cancel_buf].modified == true,
    'R-02: cancelling the dialog leaves the buffer modified',
    vim.bo[cancel_buf].modified,
    true
)
fail(
    vim.fn.filereadable(cancel_target) == 0,
    'R-02: cancelling the dialog writes nothing',
    vim.fn.filereadable(cancel_target),
    0
)
fail(#select_calls == 0, 'R-02: cancelling the dialog leaves no pending picker', #select_calls, 0)

-- FR1.1/R-01: a path held by a buffer with NO changes is reclaimed.
local claim_dir = vim.fs.joinpath(tmp, 'claim')
vim.fn.mkdir(claim_dir, 'p')
local claim_path = vim.fs.joinpath(claim_dir, 'holder.sql')
local holder = vim.api.nvim_create_buf(true, false)
vim.api.nvim_buf_set_name(holder, claim_path)
local claimer = new_buffer { 'select 42' }
local claimed = M.write_source(claimer, claim_dir, 'holder.sql')
fail(
    claimed.ok == true and claimed.path == claim_path,
    'R-01: a path held by an unmodified buffer is reclaimed',
    claimed,
    { ok = true, path = claim_path }
)
fail(
    vim.api.nvim_buf_is_valid(holder) == false,
    'R-01: the discarded unmodified holder no longer exists',
    vim.api.nvim_buf_is_valid(holder),
    false
)
fail(
    vim.api.nvim_buf_get_name(claimer) == claim_path,
    'R-01: the claiming buffer takes the path',
    vim.api.nvim_buf_get_name(claimer),
    claim_path
)
fail(vim.bo[claimer].modified == false, 'R-01: the claiming buffer is clean', vim.bo[claimer].modified, false)
fail(
    vim.deep_equal(vim.fn.readfile(claim_path), { 'select 42' }),
    'R-01: the claimed path holds the claiming buffer text',
    vim.fn.readfile(claim_path),
    { 'select 42' }
)

-- FR2.4/R-01: a path held by a buffer WITH unsaved changes is refused with one
-- notice — nothing renamed, nothing written, that buffer left intact.
local block_dir = vim.fs.joinpath(root, 'block')
vim.fn.mkdir(block_dir, 'p')
local block_path = vim.fs.joinpath(block_dir, 'busy_db.usp_busy.sql')
local busy = vim.api.nvim_create_buf(true, false)
vim.api.nvim_buf_set_name(busy, block_path)
vim.api.nvim_buf_set_lines(busy, 0, -1, false, { 'unsaved work' })
local busy_lines = { 'create procedure usp_busy as', 'go' }
local busy_buf = qb.open(URL, 'usp_busy', busy_lines, 'busy_db')
local busy_name = vim.api.nvim_buf_get_name(busy_buf)
notices_before = #notices
M.run_save_flow({ name = 'usp_busy', database = 'busy_db' }, busy_lines, busy_buf)
local busy_saver = next_select()
busy_saver.cb(pick_tag(busy_saver.items, 'type'))
next_input().cb 'block'
fail(#notices == notices_before + 1, 'R-01: a refused save reports exactly once', #notices, notices_before + 1)
fail(
    notices[#notices].level == vim.log.levels.ERROR,
    'R-01: a refused save reports an error',
    notices[#notices],
    '<ERROR>'
)
fail(
    notices[#notices].msg:find('unsaved changes', 1, true) ~= nil,
    'R-01: the refusal says the file is open in another buffer with unsaved changes',
    notices[#notices].msg,
    '<message naming unsaved changes>'
)
fail(
    vim.api.nvim_buf_get_name(busy_buf) == busy_name,
    'R-01: a refused save does not rename the buffer',
    vim.api.nvim_buf_get_name(busy_buf),
    busy_name
)
fail(
    vim.bo[busy_buf].modified == true,
    'R-01: a refused save leaves the buffer modified',
    vim.bo[busy_buf].modified,
    true
)
fail(
    vim.api.nvim_buf_is_valid(busy) == true and vim.bo[busy].modified == true,
    'R-01: the buffer holding the unsaved changes survives',
    vim.api.nvim_buf_is_valid(busy),
    true
)
fail(vim.fn.filereadable(block_path) == 0, 'R-01: a refused save writes nothing', vim.fn.filereadable(block_path), 0)

-- FR3.1/FR3.2: once the buffer is a file the draft registry no longer owns it —
-- no snapshot, no reopen under the old display name — while the connection and
-- the filetype stay.
local done_lines = { 'create procedure usp_done as', 'go' }
local done_target = vim.fs.joinpath(dest, 'done_db.usp_done.sql')
local done_buf = qb.open(URL, 'usp_done', done_lines, 'done_db')
qb.snapshot(done_buf) -- a snapshot taken before the save must not come back either
M.run_save_flow({ name = 'usp_done', database = 'done_db' }, done_lines, done_buf)
local done_saver = next_select()
done_saver.cb(pick_tag(done_saver.items, 'type'))
next_input().cb 'dest'
fail(
    vim.fn.filereadable(done_target) == 1,
    'FR3.1: the saved source exists on disk',
    vim.fn.filereadable(done_target),
    1
)
fail(
    vim.api.nvim_buf_get_name(done_buf) == done_target,
    'FR3.1: the saved source buffer is named by the file',
    vim.api.nvim_buf_get_name(done_buf),
    done_target
)
fail(vim.bo[done_buf].modified == false, 'FR3.1: the saved source buffer is clean', vim.bo[done_buf].modified, false)
fail(vim.b[done_buf].db == URL, 'FR3.2: the saved source buffer keeps its connection', vim.b[done_buf].db, URL)
fail(
    vim.bo[done_buf].filetype == 'sql',
    'FR3.2: the saved source buffer keeps its filetype',
    vim.bo[done_buf].filetype,
    'sql'
)
-- The registry forgot it: an emptied buffer that would otherwise be restored from
-- the snapshot stays empty, and its language is not forced back to sql.
vim.api.nvim_buf_set_lines(done_buf, 0, -1, false, {})
vim.bo[done_buf].filetype = 'text'
qb.snapshot(done_buf)
qb.reopen(done_buf)
fail(
    vim.deep_equal(vim.api.nvim_buf_get_lines(done_buf, 0, -1, false), { '' }),
    'FR3.1: the saved buffer is not restored from its draft snapshot',
    vim.api.nvim_buf_get_lines(done_buf, 0, -1, false),
    { '' }
)
fail(
    vim.bo[done_buf].filetype == 'text',
    'FR3.1: the saved buffer is not reopened as a draft',
    vim.bo[done_buf].filetype,
    'text'
)

-- dialog always starts at the startup root (FR-008)
M.run_save_flow(flow_row, flow_lines, flow_buf)
local start_saver = next_select()
fail(
    start_saver.items[1].label:find(vim.fs.normalize(root), 1, true) ~= nil,
    'US2: save picker always starts at the startup root',
    start_saver.items[1].label,
    '[save here: <startup root>]'
)

vim.fn.delete(tmp, 'rf')
vim.print 'All db_objects save smoke assertions passed'
