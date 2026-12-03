-- Summon and render the last finished dadbod query result.
--
-- dadbod renders each query result in a preview window (`:pedit`) backed by a
-- `nobuflisted`/`bufhidden=delete` buffer over a temp `.dbout` file. Dadbod
-- publishes `User */DBExecutePre|Post` autocmds whose match name is that output
-- file; this module records the finished result (file path + buffer) in a single
-- per-session slot, and `:SybaseResults` (or `require('sybase').show_result()`)
-- opens this plugin's own read-only view of it: the client's table realigned to
-- its widest content, the number of data rows it shows, and the server's
-- complaints kept in a block apart from the data.
--
-- The view composes the text the client already returned, from the `.dbout`
-- file; it never re-runs the query and never writes a copy of the result, so a
-- result whose file is gone is reported as lost instead of shown stale.
--
-- The native dadbod `DB: Query finished in ...` command-line echo stays (not
-- configurable upstream). This module never alters query execution and never
-- touches the DBUI drawer's "Query results" list (contracts/db-results.md).
--
-- DOCUMENTATION CONVENTION (see nvim/README.md, "Documenting a function"):
--   every function carries a header with Purpose / Called by / SQL / Args /
--   Returns / Side effects. Required for new functions too.

local M = {}

-- Diagnostics use Neovim's own notification surface. A private UI plugin is
-- never required for result recall or complaint reporting.
local function notify(message, level)
    vim.notify(message, level)
end

local slot = {
    outfile = nil,
    bufnr = nil,
    running = false,
    outcome = nil,
    lines = nil,
    query_buf = nil,
    view = nil,
    view_outfile = nil,
}

-- The name of the view's own scratch buffer. It is never a file: it gives the
-- split a readable title and lets a rebuilt buffer be recognized without ever
-- touching the client's output file.
local VIEW_NAME = 'sybase://results'

local setup_done = false
local diagnostics_done = false

-- The ASE complaint header already used across the module (sybase.vim:510). The
-- classifier recognizes this one shape and nothing client-specific beyond it, so
-- a client that words things differently degrades to M.classify()'s fail-closed
-- default rather than being silently treated as a success.
local MSG_HEADER = '^Msg%s+(%d+)%s*,%s*Level%s+(%d+)'

-- Runs whose notice was already emitted, keyed by output path plus notice text,
-- so a run that is observed twice does not report twice (FR-027).
local notified = {}

-- trim(value): strip leading and trailing whitespace.
-- Called by: M.classify(), origin_label()
-- SQL: none
-- Args: value = any value (coerced with tostring)
-- Returns: the value without surrounding whitespace
-- Side effects: none
local function trim(value)
    return (tostring(value or ''):gsub('^%s+', ''):gsub('%s+$', ''))
end

-- origin_label(run): the line naming the buffer the failing query came from.
-- Called by: M.notice_text()
-- SQL: none
-- Args: run = the per-session slot
-- Returns: a short locator line, or '' when no usable buffer name is known
-- Side effects: none
--
-- A buffer name can be a connection URL, which may carry credentials, so a URL
-- name is reduced to its last path component and never rendered whole (FR-031).
local function origin_label(run)
    if not run or not run.query_buf or run.query_buf <= 0 then
        return ''
    end
    if not vim.api.nvim_buf_is_valid(run.query_buf) then
        return ''
    end
    local name = vim.api.nvim_buf_get_name(run.query_buf)
    if name == '' then
        return 'DB: query from an unnamed buffer'
    end
    if name:find('://', 1, true) then
        name = vim.fn.fnamemodify(name, ':t')
        if name == '' then
            return ''
        end
    end
    return 'DB: query from ' .. name
end

-- row_count_of(line): the client's own row-count trailer, read as a number.
-- Called by: split_trailer(), hide_row_count_trailer()
-- SQL: none
-- Args: line = one line from the client's output
-- Returns: the number of affected rows for `(2 rows affected)` or
--   `2 rows affected`, nil for anything else
-- Side effects: none
--
-- The trailer is the client's report about the statement, not a result row:
-- the view renders it in its summary line, and the preview dadbod opens is
-- spared it (FR4.1).
local function row_count_of(line)
    local count = trim(line):match '^%(?(%d+) rows? affected%)?$'
    return count and tonumber(count)
end

-- hide_row_count_trailer(bufnr): drop the trailer lines from the preview buffer.
-- Called by: on_post()
-- SQL: none
-- Args: bufnr = dadbod's preview buffer over the run's output file, or a number
--   that no longer maps to a buffer
-- Returns: nothing
-- Side effects: replaces the buffer's text without its trailers and clears its
--   modified flag. Best effort by design: the file is left untouched, so the
--   view still reads the trailer from it and the count stays available, and a
--   buffer dadbod has already dropped is simply skipped.
local function hide_row_count_trailer(bufnr)
    if type(bufnr) ~= 'number' or bufnr <= 0 or not vim.api.nvim_buf_is_valid(bufnr) then
        return
    end
    local kept, dropped = {}, false
    for _, line in ipairs(vim.api.nvim_buf_get_lines(bufnr, 0, -1, false)) do
        if row_count_of(line) then
            dropped = true
        else
            kept[#kept + 1] = line
        end
    end
    if not dropped then
        return
    end
    -- The preview is read-only and unlisted: write the text, then clear the flag
    -- the write sets, or the editor would offer to save a buffer nobody edits.
    vim.api.nvim_buf_set_lines(bufnr, 0, -1, false, kept)
    vim.bo[bufnr].modified = false
end

-- on_pre(): mark the latest query as still running.
-- Called by: the `User */DBExecutePre` autocmd registered in M.setup()
-- SQL: none
-- Args: none (autocmd callback)
-- Returns: nothing
-- Side effects: sets slot.running = true, which makes M.show() refuse to
--   summon a half-written result file, and records the buffer the query ran from
--   so a later failure notice can name it
local function on_pre()
    slot.running = true
    slot.query_buf = vim.api.nvim_get_current_buf()
end

-- on_post(args): record the finished result (output file + its buffer).
-- Called by: the `User */DBExecutePost` autocmd registered in M.setup()
-- SQL: none
-- Args: args.match = the matched event pattern, which dadbod fires as
--   `<output file>/DBExecutePost` (the `*` in the registered pattern)
-- Returns: nothing
-- Side effects: writes slot.outfile/slot.bufnr, clears slot.running, and drops
--   the previous run's classification so the view can never render an old
--   outcome over a new file
--
-- The `:h` is load-bearing and easy to misread: it strips the trailing
-- `DBExecutePost` component and leaves the .dbout file itself. Taking `:t` or
-- treating the result as a directory would break M.show() (measured, R-0008).
local function on_post(args)
    slot.outfile = vim.fn.fnamemodify(args.match, ':h')
    slot.bufnr = vim.fn.bufnr(slot.outfile)
    slot.running = false
    slot.outcome = nil
    slot.lines = nil
    hide_row_count_trailer(slot.bufnr)
end

-- M._current_slot(): the per-session record of the last finished run.
-- Called by: the diagnostics listener in M.setup_diagnostics(), and the tests
-- SQL: none
-- Args: none
-- Returns: the slot table (outfile, bufnr, running, outcome, lines, query_buf,
--   view, view_outfile)
-- Side effects: none
function M._current_slot()
    return slot
end

-- M._store(slot, outcome): retain a finished run's classification and full text.
-- Called by: the diagnostics listener in M.setup_diagnostics(), and the tests
-- SQL: none
-- Args: slot = the run record from M._current_slot(), outcome = a RunOutcome
--   whose `lines` field is the complete server response, unmodified
-- Returns: the outcome
-- Side effects: writes slot.outcome and keeps slot.lines = the full response,
--   so a complaint can be reported without re-running the query (FR-025)
function M._store(slot, outcome)
    slot.outcome = outcome
    slot.lines = outcome.lines or {}
    return outcome
end

-- M.classify(lines, opts): classify one completed run's server response.
-- Called by: M.setup_diagnostics()'s listener, and the tests
-- SQL: none
-- Args: lines = the complete response from the output file, in server order,
--   unmodified; opts.cancelled = true when dadbod recorded query.canceled;
--   opts.exit_status = the client's own status (nil when unknown)
-- Returns: a RunOutcome { kind, complaints, rows, row_count, lines } where kind
--   is one of success | failed | cancelled | unreadable
-- Side effects: none (the input is never mutated)
--
-- Ordered recognition rules (contracts/query_diagnostics.lua.md): a cancelled
-- run; any `Msg N, Level N` line (every one captured, FR-004), where the prose
-- that follows a header belongs to that complaint; a non-zero exit with no
-- complaint, which is the fail-closed unreadable default (FR-012); otherwise a
-- success -- zero rows included, which is never a failure (FR-007). The full
-- `lines` are retained so surfacing a complaint never consumes the response
-- (FR-005, FR-025).
function M.classify(lines, opts)
    opts = opts or {}
    lines = lines or {}
    local complaints, rows = {}, {}
    local i, n = 1, #lines
    while i <= n do
        local line = lines[i]
        local code, level = line:match(MSG_HEADER)
        if code then
            local block = { trim(line) }
            local j = i + 1
            while j <= n do
                local next_line = lines[j]
                if trim(next_line) == '' or next_line:match(MSG_HEADER) then
                    break
                end
                block[#block + 1] = trim(next_line)
                j = j + 1
            end
            complaints[#complaints + 1] = {
                code = tonumber(code),
                level = tonumber(level),
                text = table.concat(block, '\n'),
                line_no = i,
            }
            i = j
        else
            if trim(line) ~= '' then
                rows[#rows + 1] = line
            end
            i = i + 1
        end
    end

    local kind
    if opts.cancelled then
        kind = 'cancelled'
    elseif #complaints > 0 then
        kind = 'failed'
    elseif opts.exit_status ~= nil and opts.exit_status ~= 0 then
        kind = 'unreadable'
    else
        kind = 'success'
    end

    return { kind = kind, complaints = complaints, rows = rows, row_count = #rows, lines = lines }
end

-- M.notice_text(outcome, run): the developer-facing text for a failed run.
-- Called by: M._notify_once()
-- SQL: none
-- Args: outcome = a RunOutcome, run = the per-session slot (for the locator)
-- Returns: the server's own complaint text, or a clear "could not read" warning
--   for an unreadable run; '' for a success
-- Side effects: none
--
-- Each complaint's own line breaks are reflowed to spaces so the first
-- complaint is wholly visible in the notification summary, but the words are
-- never rewritten or abbreviated (FR-014). The complaint lines are the server's
-- response; the trailing locator line is the editor's own, kept separate so it
-- is never presented as part of the response (FR-024).
function M.notice_text(outcome, run)
    if outcome.kind == 'failed' then
        local parts = {}
        for _, complaint in ipairs(outcome.complaints) do
            parts[#parts + 1] = (complaint.text:gsub('%s*\n%s*', ' '))
        end
        local message = table.concat(parts, '\n')
        local origin = origin_label(run)
        if origin ~= '' then
            message = message .. '\n' .. origin
        end
        return message
    end
    if outcome.kind == 'unreadable' then
        return 'DB: the server response for the last query could not be read; open the result to inspect it in full'
    end
    return ''
end

-- M._notify_once(slot, outcome): emit one notice per failed run.
-- Called by: the diagnostics listener in M.setup_diagnostics(), and the tests
-- SQL: none
-- Args: slot = the run record, outcome = a failed or unreadable RunOutcome
-- Returns: true when a notice was emitted, false when this run already reported
-- Side effects: one WARN notification built from the server's own complaint
--   text; never renders a connection URL (FR-024, FR-027, FR-031)
function M._notify_once(slot, outcome)
    local message = M.notice_text(outcome, slot)
    if message == '' then
        return false
    end
    local key = (slot.outfile or '') .. '\0' .. message
    if notified[key] then
        return false
    end
    notified[key] = true
    notify(message, vim.log.levels.WARN)
    return true
end

-- M.setup_diagnostics(): register the per-run reporting listener (idempotent).
-- Called by: M.setup(), after on_post's listener is registered
-- SQL: none
-- Args: none
-- Returns: nothing (a second call is a no-op via diagnostics_done)
-- Side effects: creates a second `User */DBExecutePost` autocmd
--
-- Registered after on_post so the run's output path is recorded first, and on
-- the same event dadbod raises once the output file is complete
-- (autoload/db.vim:316 writes it, :329 raises Post). Reading the file rather
-- than the job's line list is load-bearing: db#systemlist() returns [] on a
-- non-zero exit, so the line list is the one source guaranteed to have lost the
-- complaint (R-0005, D-0001). The body is wrapped so a fault in reporting is
-- reported as an internal error and never as a server complaint (FR-011).
function M.setup_diagnostics()
    if diagnostics_done then
        return
    end
    diagnostics_done = true
    vim.api.nvim_create_autocmd('User', {
        pattern = '*/DBExecutePost',
        callback = function()
            local ok, err = pcall(function()
                local run = slot
                if not run.outfile then
                    return
                end
                local preview_buf = vim.fn.bufnr(run.outfile)
                local query = preview_buf > 0 and vim.b[preview_buf].db or nil

                local lines, readable
                if vim.fn.filereadable(run.outfile) == 1 then
                    local read_ok, read_lines = pcall(vim.fn.readfile, run.outfile)
                    readable = read_ok
                    lines = read_ok and read_lines or nil
                end

                local outcome
                if not readable then
                    outcome = { kind = 'unreadable', complaints = {}, rows = {}, row_count = 0, lines = {} }
                else
                    outcome = M.classify(lines, {
                        cancelled = query and query.canceled == 1 or false,
                        exit_status = query and query.exit_status or nil,
                    })
                end

                if outcome.kind == 'failed' or outcome.kind == 'unreadable' then
                    M._notify_once(run, outcome)
                end
                M._store(run, outcome)
            end)
            if not ok then
                pcall(
                    notify,
                    'DB: the editor could not inspect the query result: ' .. tostring(err),
                    vim.log.levels.ERROR
                )
            end
        end,
        desc = 'db_results: report the server complaint for the finished run',
    })
end

-- M.setup(): register the dadbod query autocmds (idempotent).
-- Called by: nvim/plugin/database.lua at plugin source time
-- SQL: none
-- Args: none
-- Returns: nothing (a second call is a no-op via setup_done)
-- Side effects: creates the `User */DBExecutePre|Post` autocmds, the
--   reporting listener from M.setup_diagnostics(), and a BufReadPost autocmd
--   that strips Windows CRLF from .dbout result files and sets presentation
--   options (nowrap, number off, clean display)
function M.setup()
    if setup_done then
        return
    end
    setup_done = true
    vim.api.nvim_create_autocmd('User', {
        pattern = '*/DBExecutePre',
        callback = on_pre,
        desc = 'db_results: mark latest query as running',
    })
    vim.api.nvim_create_autocmd('User', {
        pattern = '*/DBExecutePost',
        callback = on_post,
        desc = 'db_results: record last finished query result',
    })
    -- Strip Windows CRLF and apply clean display options on every .dbout open.
    -- dadbod sets readonly/nomodifiable after this fires, so we write through
    -- the modifiable flag explicitly and restore it; readonly is not set yet.
    vim.api.nvim_create_autocmd('BufReadPost', {
        pattern = '*.dbout',
        callback = function(args)
            local bufnr = args.buf
            if not vim.api.nvim_buf_is_valid(bufnr) then
                return
            end
            -- Strip \r from every line so Windows CRLF never appears in the result.
            local lines = vim.api.nvim_buf_get_lines(bufnr, 0, -1, false)
            local changed = false
            for i, line in ipairs(lines) do
                local stripped = line:gsub('\r$', '')
                if stripped ~= line then
                    lines[i] = stripped
                    changed = true
                end
            end
            if changed then
                local was_modifiable = vim.bo[bufnr].modifiable
                vim.bo[bufnr].modifiable = true
                vim.api.nvim_buf_set_lines(bufnr, 0, -1, false, lines)
                vim.bo[bufnr].modifiable = was_modifiable
            end
            -- Presentation: no line numbers, no wrap, consistent tab width.
            local win = vim.fn.bufwinid(bufnr)
            if win ~= -1 then
                vim.wo[win].number = false
                vim.wo[win].relativenumber = false
                vim.wo[win].wrap = false
                vim.wo[win].list = false
            end
        end,
        desc = 'db_results: clean CRLF and set display options on result buffer',
    })
    M.setup_diagnostics()
end

-- read_result_lines(path): the client's own output text, without CRLF noise.
-- Called by: M.show(), when the view has to be built or rebuilt from disk
-- SQL: none
-- Args: path = the recorded .dbout output file
-- Returns: the file's lines, or nil when the file is missing or unreadable
-- Side effects: none (one read-only filesystem access, no buffer, no write)
local function read_result_lines(path)
    if vim.fn.filereadable(path) ~= 1 then
        return nil
    end
    local ok, lines = pcall(vim.fn.readfile, path)
    if not ok then
        return nil
    end
    -- dadbod writes the client's stdout verbatim; on Windows that can carry a
    -- trailing CR per line, which the BufReadPost handler strips from the file
    -- buffer and this path strips from the view's source.
    for i, line in ipairs(lines) do
        lines[i] = line:gsub('\r$', '')
    end
    return lines
end

-- split_fields(line, separator_char): one table line split into its columns.
-- Called by: compose_table()
-- SQL: none
-- Args: line = a header or data line from the client's output;
--   separator_char = the client's column separator, where ' ' means the default
--   isql layout that pads columns with spaces
-- Returns: a list of trimmed fields, empty fields included
-- Side effects: none
--
-- The default layout separates columns with two or more spaces, so a single
-- space is part of the value and is never a column break.
local function split_fields(line, separator_char)
    local text = trim(line)
    local fields = {}
    local from = 1
    while true do
        local first, last
        if separator_char == ' ' then
            first, last = text:find('%s%s+', from)
        else
            local at = text:find(separator_char, from, true)
            first = at
            last = at and at + #separator_char - 1 or nil
        end
        if not first then
            fields[#fields + 1] = trim(text:sub(from))
            break
        end
        fields[#fields + 1] = trim(text:sub(from, first - 1))
        from = last + 1
    end
    return fields
end

-- separator_of(line): the client's column separator, read off its dashes line.
-- Called by: compose_table()
-- SQL: none
-- Args: line = a candidate underline line from the client's output
-- Returns: the separator character, or nil when the line is not dashes
-- Side effects: none
--
-- isql underlines each column with dashes joined by the column separator. A line
-- of dashes alone is the default space-padded layout; a repeated non-dash
-- character is a custom `-s` separator and is kept as-is (FR2.2).
local function separator_of(line)
    local text = trim(line)
    if text:match '^%-%-%-+$' then
        return ' '
    end
    local char = text:match '^%-+(.)'
    if not char then
        return nil
    end
    -- Every non-dash character must be that same separator, once per column
    -- break: a mixed line like `----+---|----` is not a client underline.
    local breaks = text:gsub('%-+', '')
    if breaks == '' or breaks ~= char:rep(#breaks) then
        return nil
    end
    return char
end

-- split_trailer(lines): separate the affected-row trailers from the data lines.
-- Called by: view_content()
-- SQL: none
-- Args: lines = the run's data lines
-- Returns: the affected-row total (0 when the client reported none) and the
--   lines with the trailers removed
-- Side effects: none
local function split_trailer(lines)
    local affected, body = 0, {}
    for _, line in ipairs(lines) do
        local count = row_count_of(line)
        if count then
            affected = affected + count
        else
            body[#body + 1] = line
        end
    end
    return affected, body
end

-- compose_table(lines): the client's tabular lines as columns and rows.
-- Called by: view_content()
-- SQL: none
-- Args: lines = the run's data lines, in the order the server returned them
-- Returns: { header, separator, rows, separator_char } -- header is the header's
--   fields, separator is the client's raw dashes line, rows is a list of field
--   lists, separator_char is the client's column separator -- or nil when the
--   shape is not recognized, in which case the view shows the lines as text (A1)
-- Side effects: none
local function compose_table(lines)
    local at
    for i = 2, #lines do
        if separator_of(lines[i]) then
            at = i
            break
        end
    end
    if not at then
        return nil
    end
    local separator_char = separator_of(lines[at])
    local header = split_fields(lines[at - 1], separator_char)
    if #header == 0 then
        return nil
    end
    local rows = {}
    for i = at + 1, #lines do
        local line = lines[i]
        if trim(line) ~= '' then
            local fields = split_fields(line, separator_char)
            -- A wrapped or malformed row cannot be assigned to columns, so the
            -- whole response degrades to text instead of misaligning values.
            if #fields ~= #header then
                return nil
            end
            rows[#rows + 1] = fields
        end
    end
    return { header = header, separator = lines[at], rows = rows, separator_char = separator_char }
end

-- render_table(composed): a recognized table realigned to its widest content.
-- Called by: view_content()
-- SQL: none
-- Args: composed = the structure returned by compose_table()
-- Returns: the header line, the underline, then one line per row, each column
--   padded to the widest header or value in that column and joined by the
--   client's separator (FR2.2, FR2.3)
-- Side effects: none
local function render_table(composed)
    local columns = #composed.header
    local widths = {}
    local function measure(fields)
        for i = 1, columns do
            local width = vim.fn.strdisplaywidth(fields[i] or '')
            if width > (widths[i] or 0) then
                widths[i] = width
            end
        end
    end
    measure(composed.header)
    for _, fields in ipairs(composed.rows) do
        measure(fields)
    end
    local function line(fields)
        local cells = {}
        for i = 1, columns do
            local value = fields[i] or ''
            cells[i] = value .. (' '):rep(widths[i] - vim.fn.strdisplaywidth(value))
        end
        return table.concat(cells, composed.separator_char)
    end
    local underline = {}
    for i = 1, columns do
        underline[i] = ('-'):rep(widths[i])
    end
    local lines = { line(composed.header), table.concat(underline, composed.separator_char) }
    for _, fields in ipairs(composed.rows) do
        lines[#lines + 1] = line(fields)
    end
    return lines
end

-- view_content(outcome): the view's text and the lines that carry a highlight.
-- Called by: fill_view()
-- SQL: none
-- Args: outcome = the run's RunOutcome (its `rows` are the data lines)
-- Returns: lines (the buffer text) and spans ({ line, group } pairs, 1-based)
-- Side effects: none
--
-- Order is the requirement's: the count, then the server's complaints, then the
-- rows (FR3.3, FR4.1). The complaint block never shares the data region's
-- highlight (FR3.2), and a cancelled run is reported as a cancellation, never
-- as a server error (FR3.4).
local function view_content(outcome)
    local affected, data = split_trailer(outcome.rows or {})
    local composed = compose_table(data)
    local count = composed and #composed.rows or 0
    if not composed then
        for _, line in ipairs(data) do
            if trim(line) ~= '' then
                count = count + 1
            end
        end
    end
    local lines, spans = {}, {}
    local function add(text, group)
        lines[#lines + 1] = text
        if group then
            spans[#spans + 1] = { #lines, group }
        end
    end
    -- The summary carries both numbers: what the query returned, and what a
    -- statement changed. A statement with no result set reports only the latter,
    -- which is the whole of its output.
    local affected_text = ('%d %s affected'):format(affected, affected == 1 and 'row' or 'rows')
    if count == 0 and affected > 0 then
        add(affected_text, 'Title')
    else
        local summary = ('Result: %d %s'):format(count, count == 1 and 'row' or 'rows')
        if affected > 0 then
            summary = summary .. ' · ' .. affected_text
        end
        add(summary, 'Title')
    end
    if outcome.kind == 'failed' then
        add ''
        add('Server error', 'ErrorMsg')
        for _, complaint in ipairs(outcome.complaints or {}) do
            for _, piece in ipairs(vim.split(complaint.text, '\n', { plain = true })) do
                add(piece, 'ErrorMsg')
            end
        end
        if count > 0 then
            add ''
        end
    elseif outcome.kind == 'cancelled' then
        add ''
        add('Query cancelled', 'WarningMsg')
        if count > 0 then
            add ''
        end
    end
    if composed then
        for i, text in ipairs(render_table(composed)) do
            add(text, i == 1 and 'Title' or nil)
        end
    elseif count > 0 then
        -- Text mode: the lines the table could not take, with the blank edges
        -- the client wraps them in trimmed off.
        local first, last = 1, #data
        while first <= last and trim(data[first]) == '' do
            first = first + 1
        end
        while last >= first and trim(data[last]) == '' do
            last = last - 1
        end
        for i = first, last do
            add(data[i])
        end
    end
    return lines, spans
end

-- create_view(): a scratch buffer for the rendered result.
-- Called by: M.show(), when no view buffer exists yet
-- SQL: none
-- Args: none
-- Returns: the new buffer number
-- Side effects: allocates an unlisted buffer, names it VIEW_NAME when that name
--   is free, and applies the view's options. No window, no file, no write.
local function create_view()
    local bufnr = vim.api.nvim_create_buf(false, false)
    -- A surviving buffer with the same name would raise E95; an unnamed view is
    -- still a correct view, so the name is best effort.
    pcall(vim.api.nvim_buf_set_name, bufnr, VIEW_NAME)
    return bufnr
end

-- view_options(bufnr): the presentation contract of the view buffer.
-- Called by: fill_view(), open_view()
-- SQL: none
-- Args: bufnr = the view buffer
-- Returns: nothing
-- Side effects: makes the buffer a read-only scratch buffer that is not a work
--   buffer and carries no modified flag (FR5.1, FR5.2). `bufhidden=delete` is
--   what lets a closed window discard the view, so the next summon rebuilds it
--   from the output file instead of showing a stale one (FR1.5).
local function view_options(bufnr)
    vim.bo[bufnr].buftype = 'nofile'
    vim.bo[bufnr].bufhidden = 'delete'
    vim.bo[bufnr].swapfile = false
    vim.bo[bufnr].buflisted = false
    vim.bo[bufnr].readonly = true
    vim.bo[bufnr].modifiable = false
    vim.bo[bufnr].modified = false
end

-- fill_view(bufnr, outcome): write the rendered result into the view buffer.
-- Called by: M.show()
-- SQL: none
-- Args: bufnr = the view buffer, outcome = the run's RunOutcome
-- Returns: nothing
-- Side effects: replaces the buffer's text and highlights, then restores the
--   read-only, unmodified state (FR5.2, FR5.4). Touches no file (FR5.3).
local function fill_view(bufnr, outcome)
    local lines, spans = view_content(outcome)
    vim.bo[bufnr].modifiable = true
    vim.api.nvim_buf_set_lines(bufnr, 0, -1, false, lines)
    vim.api.nvim_buf_clear_namespace(bufnr, -1, 0, -1)
    for _, span in ipairs(spans) do
        vim.api.nvim_buf_add_highlight(bufnr, -1, span[2], span[1] - 1, 0, -1)
    end
    vim.bo[bufnr].modifiable = false
    vim.bo[bufnr].modified = false
end

-- focus_win_for(bufnr): move the cursor to a window showing bufnr.
-- Called by: open_view()
-- SQL: none
-- Args: bufnr = buffer number
-- Returns: the focused window id, or nil when the buffer is not visible in any
--   window (a buffer can be alive without a window, and then a split is needed)
-- Side effects: changes the current window; prefers a window in the current tab
local function focus_win_for(bufnr)
    local wins = vim.fn.win_findbuf(bufnr)
    if #wins == 0 then
        return nil
    end
    local current_tab = vim.api.nvim_get_current_tabpage()
    local target = wins[1]
    for _, win in ipairs(wins) do
        if vim.api.nvim_win_get_tabpage(win) == current_tab then
            target = win
            break
        end
    end
    vim.api.nvim_set_current_win(target)
    return target
end

-- open_view(bufnr): show the view buffer, focused, in a horizontal split.
-- Called by: M.show()
-- SQL: none
-- Args: bufnr = the view buffer
-- Returns: the window id showing it
-- Side effects: focuses an existing window that shows the buffer, or opens one
--   below the current window; re-applies the buffer and window presentation, so
--   a reopened view comes back read-only and without a modified flag (FR1.3,
--   FR5.4)
local function open_view(bufnr)
    local win = focus_win_for(bufnr)
    if not win then
        vim.cmd 'belowright split'
        vim.api.nvim_win_set_buf(0, bufnr)
        win = vim.api.nvim_get_current_win()
    end
    vim.wo[win].number = false
    vim.wo[win].relativenumber = false
    vim.wo[win].wrap = false
    vim.wo[win].list = false
    view_options(bufnr)
    return win
end

-- M.show(): open the view of the last finished query result.
-- Called by: `:SybaseResults` and `require('sybase').show_result()`
-- SQL: none (reads the recorded dadbod output file; never queries the server)
-- Args: none
-- Returns: the window id the view ended up in, or nil when a query is still
--   running / nothing was recorded / the output file is gone (each notifies)
-- Side effects: builds or refills a read-only scratch buffer from the output
--   file, opens it in a horizontal split below the current window (or focuses
--   its window when it is already visible), and never writes any file (FR1.6,
--   FR5.3)
function M.show()
    if slot.running then
        vim.notify('db_results: query still running', vim.log.levels.INFO)
        return nil
    end
    if not slot.outfile then
        vim.notify('db_results: no query result recorded yet', vim.log.levels.INFO)
        return nil
    end

    -- A live view for the current run is the whole answer: focusing it must not
    -- rebuild anything, and must not create a second buffer (FR1.4). A buffer
    -- that lost its window is kept but unloaded (`bufhidden=delete`) and has no
    -- content to show, so only a loaded buffer counts as live; an unloaded one
    -- is refilled below instead of being replaced by a second view buffer.
    local known = nil
    if slot.view and vim.api.nvim_buf_is_valid(slot.view) then
        known = slot.view
    end
    if known and vim.api.nvim_buf_is_loaded(known) and slot.view_outfile == slot.outfile then
        return open_view(known)
    end

    local lines = read_result_lines(slot.outfile)
    if not lines then
        -- No copy is kept on purpose: a result whose file died is reported, not
        -- rendered from a stale buffer (FR1.6, decision Q4).
        vim.notify('db_results: output file no longer exists (' .. slot.outfile .. ')', vim.log.levels.WARN)
        return nil
    end

    local outcome = slot.outcome
    if not outcome or outcome.kind == 'unreadable' then
        -- An unreadable run keeps no lines in its outcome, and the notice asks
        -- the developer to inspect the response in full: the file is the only
        -- source of that text, so the view classifies it here.
        outcome = M.classify(lines, outcome and { exit_status = 1 } or {})
    end
    local bufnr = known or create_view()
    fill_view(bufnr, outcome)
    slot.view = bufnr
    slot.view_outfile = slot.outfile
    return open_view(bufnr)
end

return M
