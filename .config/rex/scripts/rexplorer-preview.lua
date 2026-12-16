local api, uv = vim.api, vim.uv
local root = vim.fn.getcwd()
local M = {}
local cache, cancel = {}, nil

local function stamp_for(stat)
    if not stat then return 'missing' end
    return table.concat({ stat.ino, stat.mtime.sec, stat.mtime.nsec, stat.size }, ':')
end

local function inspect(path)
    local name = vim.fs.basename(path)
    if name:match('^%.env') or name:match('%.env$') then
        return nil, 'Environment file · preview disabled'
    end
    local parent = vim.fs.dirname(root .. '/' .. path)
    local real = uv.fs_realpath(parent)
    if real and real ~= parent then return nil, 'Symlinked directory · preview disabled' end
    local stat = uv.fs_lstat(path)
    return stamp_for(stat), nil, stat
end

function M.editor_command(path)
    local _, err, stat = inspect(path)
    if err then return nil, err end
    if not stat then return nil, 'File not found in working tree' end
    if stat.type ~= 'file' then return nil, 'Only regular files can be edited' end
    local file, failure = io.open(path, 'rb')
    if not file then return nil, failure end
    local sample = file:read(1024 * 1024) or ''
    file:close()
    local cmd = { vim.v.progpath }
    if sample:find('\0', 1, true) then table.insert(cmd, '-b') end
    return vim.list_extend(cmd, { '--', './' .. path })
end

local function read(path, stat, diff)
    if not stat then return 'Deleted from working tree · Tab for diff' end
    if stat.type == 'link' then return 'Symlink → ' .. (uv.fs_readlink(path) or '?') end
    if stat.type ~= 'file' then return 'Submodule or special file' end
    if stat.size > 1024 * 1024 then return 'File larger than 1 MiB · preview disabled' end
    local file, err = io.open(path, 'rb')
    if not file then return err end
    local data, failure = file:read('*a')
    file:close()
    if not data then return failure end
    if data:find('\0', 1, true) then return 'Binary file · ' .. stat.size .. ' bytes' end
    if diff then return '── Untracked\n+' .. data:gsub('\n', '\n+'):gsub('\n%+$', ''), 'diff' end
    return data, vim.filetype.match({ filename = path }) or ''
end

function M.cancel()
    if cancel then cancel(); cancel = nil end
end

function M.clear()
    M.cancel()
    for _, entry in ipairs(cache) do api.nvim_buf_delete(entry.buf, { force = true }) end
    cache = {}
end

local function highlight(buf, syntax, bytes)
    if syntax == '' then return end
    if syntax ~= 'diff' and bytes <= 256 * 1024 then
        local lang = vim.treesitter.language.get_lang(syntax)
        if lang and pcall(vim.treesitter.start, buf, lang) then return end
    end
    vim.bo[buf].syntax = syntax
end

-- Keep a small LRU of scratch buffers, including their loaded syntax rules.
function M.open(path, status, git, display)
    local stamp, err, stat = inspect(path)
    if not stamp then return display(nil, err) end
    if status then stamp = stamp .. '/' .. stamp_for(uv.fs_stat(git.index)) end
    for i, entry in ipairs(cache) do
        if entry.path == path and entry.status == status and entry.stamp == stamp then
            table.insert(cache, 1, table.remove(cache, i))
            return display(entry.buf, entry.syntax)
        end
    end
    local function save(data, syntax)
        cancel = nil
        if not syntax then return display(nil, data) end
        local buf = api.nvim_create_buf(false, true)
        vim.bo[buf].undolevels = -1
        vim.bo[buf].tabstop = 4
        vim.bo[buf].synmaxcol = 500
        vim.bo[buf].modifiable = true
        local lines = vim.split(data:gsub('\r\n', '\n'):gsub('\n$', ''), '\n', { plain = true })
        api.nvim_buf_set_lines(buf, 0, -1, false, lines)
        vim.bo[buf].modifiable = false
        table.insert(cache, 1, { path = path, status = status, stamp = stamp, buf = buf, syntax = syntax })
        display(buf, syntax)
        highlight(buf, syntax, #data)
        if #cache > 16 then api.nvim_buf_delete(table.remove(cache).buf, { force = true }) end
    end
    if status and status ~= '??' then
        display(nil, 'Loading diff…')
        cancel = git.diff(path, status, function(patch) save(patch, 'diff') end)
    else
        save(read(path, stat, status ~= nil))
    end
end

return M
