-- Extracted database-context scanner. Reads never perform remote I/O.
local M = {}
local function valid(buf)
    if buf == nil or buf == 0 then
        return vim.api.nvim_get_current_buf()
    end
    return type(buf) == 'number' and buf == math.floor(buf) and vim.api.nvim_buf_is_valid(buf) and buf or nil
end

function M.is_sybase(url)
    return type(url) == 'string' and (url:match '^([^:]+)://' or '') == 'sybase'
end

function M.url_database(url)
    if not M.is_sybase(url) then
        return nil
    end
    local rest = url:match '^sybase://[^/]*/(.*)$'
    local db = rest and rest:match '^([^?#]*)'
    return db ~= '' and db or nil
end

function M.url_from_buffer(buf)
    buf = valid(buf)
    if not buf then
        return nil
    end
    local binding = vim.b[buf].db
    if type(binding) == 'table' then
        binding = binding.conn or binding.db_url
    end
    return type(binding) == 'string' and binding or nil
end

function M.database(buf)
    return M.url_database(M.url_from_buffer(buf))
end

function M.snapshot(buf)
    buf = valid(buf)
    local url = buf and M.url_from_buffer(buf)
    if not M.is_sybase(url) then
        return nil
    end
    return { origin_bufnr = buf, url = url, database = M.url_database(url) }
end

local IDENT = '[%a_][%w_$#-]*'
local TWO_PART = '(' .. IDENT .. ')%s*%.%s*%.%s*([%a_$#][%w_$#-]*)'

-- Preserve byte positions while blanking strings/comments. Block state spans
-- lines; the earliest quote/comment opener determines how the rest is scanned.
local function strip_noise(lines)
    local out, in_block = {}, false
    for i, line in ipairs(lines) do
        local kept, n, j = {}, #line, 1
        for k = 1, n do
            kept[k] = ' '
        end
        while j <= n do
            if in_block then
                local _, close_end = line:find('%*/', j)
                if close_end then
                    in_block = false
                    j = close_end + 1
                else
                    j = n + 1
                end
            else
                local candidates = {}
                for _, probe in ipairs { { '/%*', 'block' }, { "'", 'string' }, { '%-%-', 'comment' } } do
                    local from, to = line:find(probe[1], j, probe[1] == "'")
                    if from then
                        candidates[#candidates + 1] = { from, to, probe[2] }
                    end
                end
                table.sort(candidates, function(a, b)
                    return a[1] < b[1]
                end)
                local first = candidates[1]
                if not first then
                    for k = j, n do
                        kept[k] = line:sub(k, k)
                    end
                    j = n + 1
                else
                    for k = j, first[1] - 1 do
                        kept[k] = line:sub(k, k)
                    end
                    if first[3] == 'block' then
                        local _, close_end = line:find('%*/', first[2] + 1)
                        if close_end then
                            j = close_end + 1
                        else
                            in_block, j = true, n + 1
                        end
                    elseif first[3] == 'string' then
                        local _, close_end = line:find("'", first[2] + 1, true)
                        j = close_end and close_end + 1 or n + 1
                    else
                        j = n + 1
                    end
                end
            end
        end
        out[i] = table.concat(kept)
    end
    return out
end
M._strip_noise = strip_noise

function M.switches(buf)
    buf = valid(buf)
    if not buf then
        return nil
    end
    local last_use, first_object
    for _, line in ipairs(strip_noise(vim.api.nvim_buf_get_lines(buf, 0, -1, false))) do
        local used = line:match('^[%s]*[Uu][Ss][Ee]%s+(' .. IDENT .. ')')
        if used then
            last_use = { kind = 'use', name = used, owner = used }
        elseif not first_object then
            local owner, object = line:match(TWO_PART)
            if owner and object then
                first_object = { kind = 'object', name = owner .. '..' .. object, owner = owner }
            end
        end
    end
    return last_use or first_object
end

local function conflicting_switch(buf)
    local switch, database = M.switches(buf), M.database(buf)
    if switch and database and switch.owner:lower() ~= database:lower() then
        return switch
    end
end

function M.label(buf)
    buf = valid(buf)
    if not buf or vim.bo[buf].filetype ~= 'sql' then
        return ''
    end
    local database = M.database(buf)
    if not database then
        return 'DB —'
    end
    local switch = conflicting_switch(buf)
    return switch and ('DB %s ⚠ %s'):format(database, switch.name) or 'DB ' .. database
end

function M.conflict(buf)
    buf = valid(buf)
    return buf ~= nil and vim.bo[buf].filetype == 'sql' and conflicting_switch(buf) ~= nil
end

function M.switch_message(buf)
    buf = valid(buf)
    if not buf or vim.bo[buf].filetype ~= 'sql' then
        return nil
    end
    local switch = conflicting_switch(buf)
    if switch then
        return ('DB query runs on "%s", but the text switches to "%s". Check the statement before executing.'):format(
            M.database(buf),
            switch.name
        )
    end
end

local setup_done = false
function M.setup()
    if setup_done then
        return
    end
    setup_done = true
    vim.api.nvim_create_autocmd('User', {
        pattern = '*/DBExecutePre',
        callback = function()
            local ok, message = pcall(M.switch_message, vim.api.nvim_get_current_buf())
            if not ok then
                vim.notify('DB: the editor could not inspect the query before running it.', vim.log.levels.ERROR)
            elseif message then
                vim.notify(message, vim.log.levels.WARN)
            end
        end,
        desc = 'Warn when query text switches databases without altering execution',
    })
end
return M
