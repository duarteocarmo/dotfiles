-- Git jobs never wait on the input loop. Results are delivered on Neovim's main thread.
local M = {}
local function run(args, done, limit)
    local cmd = { 'git', '--no-optional-locks', '--literal-pathspecs' }
    vim.list_extend(cmd, args)
    local opts, chunks, bytes = {}, {}, 0
    if limit then
        opts.stdout = function(_, data)
            if not data or bytes >= limit then return end
            chunks[#chunks + 1] = data:sub(1, limit - bytes)
            bytes = bytes + #data
            if bytes > limit then chunks[#chunks + 1] = '\n… diff truncated at 1 MiB' end
        end
    end
    return vim.system(cmd, opts, vim.schedule_wrap(function(result)
        if result.code ~= 0 then return done(nil, vim.trim(result.stderr or 'Git failed')) end
        done(limit and table.concat(chunks) or result.stdout)
    end))
end

function M.snapshot(done)
    local results, remaining = {}, 3
    local function collect(key, args)
        run(args, function(data, err)
            if remaining == 0 then return end
            if not data then
                remaining = 0
                return done(nil, err)
            end
            results[key] = data
            remaining = remaining - 1
            if remaining == 0 then done(results) end
        end)
    end
    collect('files', { 'ls-files', '-z', '--cached', '--deduplicate' })
    collect('status', { 'status', '--porcelain=v2', '--branch', '--no-ahead-behind', '-z', '--no-renames', '-uall' })
    collect('index', { 'rev-parse', '--git-path', 'index' })
end

-- With renames disabled, v2 has ordinary, unmerged and untracked entries.
-- Keep the raw snapshot (including HEAD and index blob IDs) for change detection.
local ordinary = '^1 (..) ' .. ('%S+ '):rep(6) .. '(.*)$'
local unmerged = '^u (..) ' .. ('%S+ '):rep(8) .. '(.*)$'
function M.parse(result)
    M.index = vim.trim(result.index)
    local branch = result.status:match('# branch%.head ([^%z]+)')
    if branch == '(detached)' then branch = result.status:match('# branch%.oid (%x+)'):sub(1, 8) end
    local changes, paths = {}, { [false] = {}, [true] = {} }
    for path in result.files:gmatch('[^%z]+') do table.insert(paths[false], path) end
    for entry in result.status:gmatch('[^%z]+') do
        local xy, path
        if entry:sub(1, 2) == '? ' then
            xy, path = '??', entry:sub(3)
        else
            xy, path = entry:match(ordinary)
            if not xy then xy, path = entry:match(unmerged) end
        end
        if path then
            if not changes[path] then table.insert(paths[true], path) end
            changes[path] = xy:gsub('%.', ' ')
        end
    end
    return branch or '', changes, paths
end

function M.diff(path, status, done)
    local jobs, parts, pending = {}, { '', '' }, 0
    local cancelled = false
    for i, label in ipairs({ 'Staged', 'Working tree' }) do
        if status:sub(i, i) ~= ' ' then
            local args = { 'diff', '--no-ext-diff', '--no-textconv', '--no-color', '--no-renames' }
            if i == 1 then table.insert(args, '--cached') end
            vim.list_extend(args, { '--', path })
            pending = pending + 1
            jobs[i] = run(args, function(patch, err)
                if cancelled then return end
                jobs[i] = nil
                if not patch then parts[i] = err
                elseif patch ~= '' then parts[i] = '── ' .. label .. '\n' .. patch end
                pending = pending - 1
                if pending == 0 then done(table.concat(parts, '\n'):gsub('^\n', '')) end
            end, 1024 * 1024)
        end
    end
    return function()
        cancelled = true
        for _, job in pairs(jobs) do
            if not job:is_closing() then job:kill('sigterm') end
        end
    end
end

return M
