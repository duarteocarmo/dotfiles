local api = vim.api
local function module(name)
    return dofile(vim.fn.expand('~/.config/rex/scripts/rexplorer-' .. name .. '.lua'))
end
local ui, git, previews = module('ui'), module('git'), module('preview')
local left, right = ui.left, ui.right
local tree, preview = ui.tree, ui.preview

local function replace(buf, lines)
    vim.bo[buf].modifiable = true
    api.nvim_buf_set_lines(buf, 0, -1, false, lines)
    vim.bo[buf].modifiable = false
end

local tree_root, paths, views = nil, {}, {}
local changes, rows, folded = {}, {}, {}
local loading, refreshed = false, 0
local diff, branch, count, filter = false, '', 0, ''
local filetype = ''

local function selected()
    return rows[api.nvim_win_get_cursor(left)[1]]
end

local function headers()
    local node = selected()
    local mode = diff and 'Changes' or 'Files'
    local position = filter == '' and tostring(count) or (count .. ' / ' .. vim.fn.strtrans(filter))
    local line = api.nvim_win_call(right, function() return vim.fn.line('w0') end)
    local info = ('%s  %d/%d'):format(filetype ~= '' and filetype:upper() or 'TEXT', line, api.nvim_buf_line_count(preview))
    ui.headers(mode, node and node.path or mode, branch, position, info)
end

local function display(buf, value)
    local folder = type(value) == 'table'
    filetype = buf and value or folder and 'dir' or 'info'
    preview = buf or ui.preview
    if not buf then replace(preview, folder and value or vim.split(value, '\n', { plain = true })) end
    if api.nvim_win_get_buf(right) ~= preview then api.nvim_win_set_buf(right, preview) end
    vim.wo[right].number = buf ~= nil and not diff
    api.nvim_win_set_cursor(right, { 1, 0 })
    headers()
end

local function show()
    previews.cancel()
    local node = selected()
    if not node then
        display(nil, filter ~= '' and 'No matching paths · Esc to reset' or diff and 'Working tree clean' or 'No tracked files')
    elseif node.children then
        local action = folded[node.path] and 'l  Expand' or 'h  Collapse'
        local total = #node.children
        local lines = { ('  %d %s   ·   %s'):format(total, total == 1 and 'entry' or 'entries', action), '' }
        for _, child in ipairs(node.children) do
            lines[#lines + 1] = '  ' .. child.name .. (child.children and '/' or '')
        end
        display(nil, lines)
    else
        previews.open(node.path, diff and changes[node.path] or nil, git, display)
    end
end

local function highlight_tree()
    vim.cmd([[syntax match GVGuide /\%2c\%([│ ] \)*[├└]─/ nextgroup=GVFolder]])
    vim.cmd([[syntax match GVFolder /[▸▾].*$/ contained]])
    vim.cmd([[syntax match GVChange /^M/]])
    vim.cmd([[syntax match GVDelete /^D/]])
    vim.cmd([[syntax match GVAdd /^[A+]/]])
end
local function draw(target, resize)
    local lines, index, cursor = {}, {}, nil
    local width = api.nvim_win_get_width(left)
    tree_root.width = width
    rows = {}
    local function walk(parent, prefix, depth)
        for i, node in ipairs(parent.children) do
            local dir = node.children ~= nil
            local last = i == #parent.children
            local mark = dir and (folded[node.path] and '▸ ' or '▾ ') or ' '
            local status = not dir and changes[node.path]
            local badge = status and vim.trim(status):sub(1, 1) or ' '
            if badge == '?' then badge = '+' end
            rows[#rows + 1] = node
            local name = ui.filename(node.name, width - depth * 2 - (dir and 6 or 4))
            lines[#lines + 1] = badge .. prefix .. (last and '└─' or '├─') .. mark .. name .. (dir and '/' or '')
            index[node.path] = #rows
            if node.path == target then cursor = #rows end
            if dir and not folded[node.path] then
                if depth * 2 + 16 > width then walk(node, prefix, depth)
                else walk(node, prefix .. (last and '  ' or '│ '), depth + 1) end
            end
        end
    end
    walk(tree_root, '', 0)
    replace(tree, lines)

    if not cursor and target and target ~= '' then
        for i, node in ipairs(rows) do
            if not node.children and vim.startswith(node.path, target .. '/') then cursor = i; break end
        end
    end
    if not cursor then
        for i, node in ipairs(rows) do
            if not node.children then cursor = i; break end
        end
    end
    if filter == '' then
        views[diff] = { tree = tree, root = tree_root, rows = rows, count = count, folded = folded, index = index }
    end
    api.nvim_win_set_cursor(left, { cursor or 1, 0 })
    if not resize then show() end
end

local function current_path()
    local node = selected()
    return node and node.path
end

local function switch(target)
    if not paths[diff] then return end
    local saved = filter == '' and views[diff]
    if saved then
        tree, tree_root, rows, count, folded = saved.tree, saved.root, saved.rows, saved.count, saved.folded
        ui.set_tree(tree)
        local cursor = saved.index[target] or saved.cursor or 1
        if tree_root.width ~= api.nvim_win_get_width(left) then
            return draw(rows[cursor] and rows[cursor].path)
        end
        api.nvim_win_set_cursor(left, { math.min(cursor, math.max(1, #rows)), 0 })
        return show()
    end
    tree = filter == '' and api.nvim_create_buf(false, true) or ui.tree
    vim.bo[tree].undolevels = -1
    ui.set_tree(tree)
    if not vim.b[tree].guides then
        api.nvim_buf_call(tree, highlight_tree)
        vim.b[tree].guides = true
    end
    folded = {}
    local files = filter == '' and paths[diff] or vim.fn.matchfuzzy(paths[diff], filter)
    count = #files
    tree_root = { children = {} }
    local dirs = { [''] = tree_root }
    local function add(path, dir)
        if dir and dirs[path] then return dirs[path] end
        local prefix, name = path:match('^(.*)/([^/]+)$')
        local parent = prefix and add(prefix, true) or tree_root
        name = name or path
        if name:find('%c') then name = vim.fn.strtrans(name) end
        local node = { name = name, path = path, parent = parent }
        parent.children[#parent.children + 1] = node
        if dir then
            node.children = {}
            dirs[path] = node
        end
        return node
    end
    for _, path in ipairs(files) do add(path, false) end
    for _, dir in pairs(dirs) do
        table.sort(dir.children, function(a, b)
            if (a.children == nil) ~= (b.children == nil) then return a.children ~= nil end
            return a.name < b.name
        end)
    end
    draw(target)
end

local function remember()
    if filter == '' and views[diff] then views[diff].cursor = api.nvim_win_get_cursor(left)[1] end
end

local snapshot, queued
local function reload(initial, automatic)
    if loading then
        if not automatic then queued = true end
        return
    end
    loading = true
    if initial then display(nil, 'Reading Git index…') end
    git.snapshot(function(result, err)
        loading = false
        if queued then
            queued = false
            return reload(initial)
        end
        if not result then
            previews.cancel()
            return display(nil, err)
        end
        refreshed = vim.uv.now()
        if automatic and vim.deep_equal(snapshot, result) then return end
        snapshot = result
        local target = initial or current_path()
        branch, changes, paths = git.parse(result)
        ui.set_tree(ui.tree)
        api.nvim_win_set_buf(right, ui.preview)
        previews.clear()
        for _, view in pairs(views) do api.nvim_buf_delete(view.tree, { force = true }) end
        views = {}
        switch(target)
    end)
end

local actions, editor = {}, nil
local function map(key, action)
    actions[key] = action
    vim.keymap.set('n', key, function()
        if editor then return vim.cmd.startinsert() end
        action()
    end, { silent = true, nowait = true })
end
local function layout()
    if editor then
        api.nvim_win_set_config(editor, { width = vim.o.columns, height = vim.o.lines })
        return
    end
    ui.layout()
    if tree_root and tree_root.width ~= api.nvim_win_get_width(left) then draw(current_path(), true) end
    headers()
end
api.nvim_create_autocmd('VimResized', { callback = layout })
local function zoom()
    ui.zoom = not ui.zoom
    if ui.zoom then api.nvim_set_current_win(right) end
    layout()
    if not ui.zoom then api.nvim_set_current_win(left) end
end
local function move(delta)
    local line = api.nvim_win_get_cursor(left)[1]
    local next_line = math.max(1, math.min(#rows, line + delta))
    if next_line == line then return end
    api.nvim_win_set_cursor(left, { next_line, 0 })
    show()
end
local function go(key)
    if ui.zoom then
        local count = vim.v.count > 0 and tostring(vim.v.count) or ''
        api.nvim_win_call(right, function() vim.cmd.normal({ count .. key, bang = true }) end)
        return headers()
    end
    local target = vim.v.count > 0 and vim.v.count or (key == 'gg' and 1 or #rows)
    move(target - api.nvim_win_get_cursor(left)[1])
end

local function edit()
    local node = selected()
    if not node or node.children then return end
    local cmd, err = previews.editor_command(node.path)
    if not cmd then return display(nil, err) end

    local buf = api.nvim_create_buf(false, true)
    vim.o.laststatus = 0
    editor = api.nvim_open_win(buf, true, {
        relative = 'editor', row = 0, col = 0, width = vim.o.columns, height = vim.o.lines,
        style = 'minimal', border = 'none', zindex = 70,
    })
    local function finish()
        vim.cmd.stopinsert()
        editor = nil
        vim.o.laststatus = 3
        api.nvim_buf_delete(buf, { force = true })
        api.nvim_set_current_win(ui.zoom and right or left)
        layout()
        reload()
    end
    local opts = { on_exit = vim.schedule_wrap(finish) }
    local job
    if vim.fn.has('nvim-0.11') == 1 then
        opts.term = true
        job = vim.fn.jobstart(cmd, opts)
    else
        job = vim.fn.termopen(cmd, opts)
    end
    if job <= 0 then return finish() end
    vim.cmd.startinsert()
end

local function folder(delta)
    local line = api.nvim_win_get_cursor(left)[1] + delta
    while rows[line] do
        if rows[line].children then
            api.nvim_win_set_cursor(left, { line, 0 })
            return show()
        end
        line = line + delta
    end
end

local function fold_all(expand)
    local node = selected()
    if not node then return end
    local has_open = false
    for _, row in ipairs(rows) do
        if row.children and not folded[row.path] then has_open = true; break end
    end
    if expand or not has_open then
        folded = {}
        local target = node == tree_root.anchor and tree_root.previous or node.path
        tree_root.anchor, tree_root.previous = nil, nil
        return draw(target)
    end
    tree_root.previous = node.path
    while node.parent.path do node = node.parent end
    tree_root.anchor = node
    for _, row in ipairs(rows) do
        if row.children then folded[row.path] = true end
    end
    draw(node.path)
end

local function fold(close)
    local node = selected()
    if not node then return end
    if close and (not node.children or folded[node.path]) then node = node.parent end
    if not node.path or not node.children then return end
    if not close and not folded[node.path] then return move(1) end
    folded[node.path] = close or nil
    draw(node.path)
end
-- Reconfiguring a float for its line counter invalidates the entire window.
local footer_pending = false
local function scroll(keys)
    api.nvim_win_call(right, function() vim.cmd.normal({ keys, bang = true }) end)
    if footer_pending then return end
    footer_pending = true
    vim.defer_fn(function()
        footer_pending = false
        if api.nvim_win_is_valid(right) then headers() end
    end, 50)
end
local function jump(direction)
    if not diff then return end
    api.nvim_win_call(right, function()
        local line = vim.fn.line('w0')
        api.nvim_win_set_cursor(right, { line, 0 })
        if vim.fn.search('^@@', direction) > 0 then vim.cmd('normal! zt') end
    end)
    headers()
end
local function search(text)
    if not text then
        local ok, value = pcall(vim.fn.input, { prompt = 'Find file: ', default = filter, cancelreturn = filter })
        if not ok then return end
        text = value
    end
    if filter == text then return end
    remember()
    filter = text
    switch(current_path())
end
local function activate()
    local node = selected()
    if ui.zoom then zoom()
    elseif node and node.children then fold(not folded[node.path])
    elseif node then zoom() end
end
map('j', function() move(1) end)
map('k', function() move(-1) end)
map('H', function() folder(-1) end)
map('L', function() folder(1) end)
map('h', function() fold(true) end)
map('l', function() fold(false) end)
map('<CR>', activate)
map('<Down>', actions.j)
map('<Up>', actions.k)
map('<Right>', actions.l)
map('<Left>', actions.h)
map('gg', function() go('gg') end)
map('G', function() go('G') end)
map('e', edit)
map('J', function() scroll('3\005') end)
map('K', function() scroll('3\025') end)
map('<C-d>', function() scroll('\004') end)
map('<C-u>', function() scroll('\021') end)
map('<PageDown>', actions['<C-d>'])
map('<PageUp>', actions['<C-u>'])
map(']', function() jump('') end)
map('[', function() jump('b') end)
map('z', fold_all)
map('Z', function() fold_all(true) end)
map('/', function() search() end)
map('<Esc>', function()
    if ui.zoom then zoom()
    elseif filter ~= '' then search('') end
end)
map('<Tab>', function()
    remember()
    diff = not diff
    switch(current_path())
    if vim.uv.now() - refreshed > 2000 then reload(nil, true) end
end)
map('r', function() reload() end)
map('t', function() ui.cycle(); headers() end)
map('?', ui.help)
map('q', function() vim.cmd('qa!') end)

local function click(double)
    local pos = vim.fn.getmousepos()
    if pos.screenrow == vim.o.lines then
        local action = actions[ui.hit(pos.screencol)]
        if action then action() end
    elseif pos.screenrow == 1 then
        if pos.screencol >= vim.o.columns - 4 then actions.q()
        elseif not ui.zoom and pos.screencol <= math.floor(vim.o.columns / 3) then actions['<Tab>']() end
    elseif pos.winid == left and rows[pos.line] then
        api.nvim_win_set_cursor(left, { pos.line, 0 })
        local node = selected()
        if node.children and not double then activate()
        elseif not node.children and double then zoom()
        else show() end
    elseif pos.winid == right and double then zoom() end
end
map('<LeftMouse>', function() click(false) end)
map('<2-LeftMouse>', function() click(true) end)
map('<LeftDrag>', function() end)
map('<LeftRelease>', function() end)
for key, delta in pairs({ ScrollWheelDown = 3, ScrollWheelUp = -3 }) do
    map('<' .. key .. '>', function()
        if vim.fn.getmousepos().winid == left then move(delta)
        else actions[delta > 0 and 'J' or 'K']() end
    end)
end

local start = vim.env.REXPLORER_START or ''
reload(start ~= '' and vim.fs.normalize(start) or 'README.md')
