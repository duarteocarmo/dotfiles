local api = vim.api
local theme = dofile(vim.fn.expand('~/.config/rex/scripts/rexplorer-theme.lua'))
theme.setup()
vim.opt.laststatus = 3
vim.opt.cmdheight = 0
vim.opt.showmode = false
vim.opt.ruler = false
vim.opt.showcmd = false
vim.opt.shortmess:append('I')
vim.opt.fillchars:append({ eob = ' ' })
vim.opt.mouse = 'a'

local function panel(active)
    local buf = api.nvim_create_buf(false, true)
    vim.bo[buf].undolevels = -1
    vim.bo[buf].modifiable = false
    local win = api.nvim_open_win(buf, active, {
        relative = 'editor', col = 0, row = 0, width = 1, height = 1,
        style = 'minimal', border = 'single', focusable = true,
        zindex = active and 40 or 45,
    })
    vim.wo[win].winhighlight = active and 'Normal:GVTree,NormalFloat:GVTree,NormalNC:GVTree,FloatBorder:GVActive'
        or 'NormalFloat:Normal,NormalNC:Normal,FloatBorder:GVBorder'
    vim.wo[win].wrap = not active
    return buf, win
end

local tree, left = panel(true)
local preview, right = panel(false)
vim.wo[right].breakindent = true
vim.wo[right].linebreak = true
vim.wo[right].showbreak = '↳ '
vim.wo[right].numberwidth = 4
vim.wo[right].list = false
vim.bo[preview].tabstop = 4
api.nvim_buf_call(preview, function()
    vim.cmd([[syntax match GVFolder /^  .*\/$/]])
    vim.cmd([[syntax match GVTitle /^  \d\+ entr.*$/]])
end)
local ui = { tree = tree, left = left, preview = preview, right = right, zoom = false }

-- Switching scratch buffers restores their window-local options.
function ui.set_tree(buf)
    api.nvim_win_set_buf(left, buf)
    vim.wo[left].cursorline = true
    vim.wo[left].scrolloff = 3
end

local buttons = {}
local function toolbar()
    buttons = {}
    local line, x = '', 1
    if vim.o.columns >= 64 then
        line, x = '%#GVMode# Rexplorer ', 12
    end
    local function hint(key, label, action)
        local width = #key + #label + 3
        if x + width > vim.o.columns + 1 then return end
        line = line .. '%#GVKey# ' .. key .. ' %#StatusLine#' .. label .. ' '
        for col = x, x + width - 1 do buttons[col] = action or key end
        x = x + width
    end
    hint('Tab', 'mode', '<Tab>')
    if vim.o.columns >= 93 then hint('j/k', 'move', 'j') end
    if vim.o.columns >= 83 then hint('J/K', 'scroll', 'J') end
    if vim.o.columns >= 106 then hint('H/L', 'folders', 'L') end
    hint('z', 'folds')
    hint('/', 'find')
    hint('e', 'edit')
    if vim.o.columns >= 118 then hint('Enter', 'zoom', '<CR>') end
    if vim.o.columns >= 129 then hint('r', 'refresh') end
    if vim.o.columns >= 64 then hint('t', 'theme') end
    hint('?', 'help')
    hint('q', 'quit')
    vim.o.statusline = line
end

function ui.hit(col)
    return buttons[col]
end

function ui.layout()
    local cols, height = vim.o.columns, math.max(1, vim.o.lines - 3)
    local split = math.floor(cols / 3)
    local offset = ui.zoom and 0 or split
    api.nvim_win_set_config(left, { relative = 'editor', row = 0, col = 0,
        width = math.max(1, split - 2), height = height, hide = ui.zoom })
    api.nvim_win_set_config(right, { relative = 'editor', row = 0, col = offset,
        width = math.max(1, cols - offset - 2), height = height })
    toolbar()
end

local function fit(text, width)
    text = vim.fn.strtrans(text)
    if vim.fn.strdisplaywidth(text) <= width then return text end
    local tail = vim.fn.strcharpart(text, math.max(0, vim.fn.strchars(text) - width + 1))
    while #tail > 0 and vim.fn.strdisplaywidth(tail) >= width do tail = vim.fn.strcharpart(tail, 1) end
    return '…' .. tail
end

function ui.filename(name, width)
    width = math.max(3, width)
    if #name <= width then return name end
    if name:find('[\128-\255]') then return fit(name, width) end
    local tail = math.floor(width / 2)
    return name:sub(1, width - tail - 1) .. '…' .. name:sub(-tail)
end

local left_header, right_header = {}, {}

function ui.headers(mode, path, branch, position, info)
    local w, cwd, home = api.nvim_win_get_width(left), vim.fn.getcwd(), vim.env.HOME
    if left_header.width ~= w or left_header.cwd ~= cwd or left_header.home ~= home
        or left_header.mode ~= mode or left_header.branch ~= branch or left_header.position ~= position then
        local repo = cwd == home and 'dotfiles' or vim.fn.fnamemodify(cwd, ':t')
        local ref = fit(branch, w >= 24 and math.floor(w / 2) or w - 6)
        local label = w >= 24 and fit(repo, w - vim.fn.strdisplaywidth(ref) - 7) .. ' ' or ''
        api.nvim_win_set_config(left, {
            title = { { ' ' .. mode:upper() .. ' ', mode == 'Changes' and 'GVChanges' or 'GVMode' },
                { ' ' .. fit(position, math.max(3, w - #mode - 6)) .. ' ', 'GVTitle' } },
            footer = { { ' ' .. label, 'GVMuted' }, { 'git:', 'GVFolder' }, { ref .. ' ', 'GVTitle' } }, footer_pos = 'left',
        })
        left_header = { width = w, cwd = cwd, home = home, mode = mode, branch = branch, position = position }
    end
    local available = api.nvim_win_get_width(right)
    local name = available >= 46 and theme.name() or ''
    if right_header.width ~= available or right_header.path ~= path or right_header.info ~= info or right_header.name ~= name then
        local title = fit(path, available - 9)
        local dir, file = title:match('^(.*/)(.*)$')
        if not dir then dir, file = '', title end
        local spacer = string.rep('─', math.max(0, available - vim.fn.strdisplaywidth(title) - 8))
        api.nvim_win_set_config(right, {
            title = { { ' > ', 'GVTitle' }, { dir, 'GVMuted' }, { file .. ' ', 'GVTitle' },
                { spacer, 'GVBorder' }, { ' × ', 'GVDelete' } },
            footer = { { name ~= '' and ' ' .. name .. ' / ' or ' ', 'GVMuted' },
                { info .. ' ', 'GVFolder' } }, footer_pos = 'right',
        })
        right_header = { width = available, path = path, info = info, name = name }
    end
end

function ui.cycle()
    theme.cycle()
end

function ui.help()
    local lines = {
        '  j k      Move through the tree',
        '  h l      Parent / expand or enter',
        '  H L      Previous / next folder',
        '  gg G     Top / bottom (preview in zoom)',
        '  z        Toggle all folds',
        '  Z        Expand all folders',
        '  /        Find files by path',
        '  Esc      Clear filter or leave zoom',
        '  Tab      Tracked files / changes',
        '  Enter    Toggle folder or zoom file',
        '  e        Edit in Neovim; quit to return',
        '  J K      Scroll preview',
        '  ^D ^U    Half page down / up',
        '  [ ]      Previous / next diff hunk',
        '  r        Refresh Git status',
        '  t        Cycle Modus themes',
        '  q        Quit',
        '  Click    File, folder, toolbar or ×',
        '  Wheel    Scroll the pointed panel',
        '',
        '  ' .. theme.name(),
    }
    local buf = api.nvim_create_buf(false, true)
    vim.bo[buf].modifiable = true
    api.nvim_buf_set_lines(buf, 0, -1, false, lines)
    vim.bo[buf].modifiable = false
    local width, height = math.min(43, vim.o.columns - 2), math.min(#lines, vim.o.lines - 3)
    local win = api.nvim_open_win(buf, false, {
        relative = 'editor', col = math.floor((vim.o.columns - width) / 2) - 1,
        row = math.floor((vim.o.lines - height) / 2) - 1, width = width, height = height,
        border = 'single', style = 'minimal', title = { { ' Rexplorer ', 'GVMode' } }, footer = ' any key to close ', zindex = 60,
    })
    vim.wo[win].winhighlight = 'NormalFloat:GVTree,FloatBorder:GVActive'
    vim.fn.matchadd('GVTitle', [[^  \zs.\{1,7}\ze  ]], 10, -1, { window = win })
    vim.cmd.redraw()
    pcall(vim.fn.getcharstr)
    api.nvim_win_close(win, true)
    api.nvim_buf_delete(buf, { force = true })
end

ui.layout()
return ui
