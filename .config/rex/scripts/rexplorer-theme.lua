-- --clean skips the user's plugins. Load only the Modus package and installed parsers.
local site = vim.fn.stdpath('data') .. '/site'
vim.opt.runtimepath:append(site)
vim.opt.runtimepath:append(site .. '/pack/core/opt/modus-themes.nvim')
local installed, modus = pcall(require, 'modus-themes')
local M = {}
local mode, order = 0, {}
local automatic, switching = vim.o.background, false
local names = { 'Modus Vivendi', 'Modus Operandi', 'Modus Vivendi Tinted', 'Modus Operandi Tinted' }

local function current()
    if mode ~= 0 then return mode end
    return automatic == 'light' and 2 or 1
end

local function apply()
    if installed then
        local theme = current()
        local variant = theme > 2 and 'tinted' or 'default'
        local background = theme % 2 == 0 and 'light' or 'dark'
        if vim.o.background ~= background then
            switching = true
            vim.o.background = background
            switching = false
        end
        modus.load({
            style = 'auto',
            variants = { modus_vivendi = variant, modus_operandi = variant },
        })
    end
    for group, target in pairs({
        GVTree = installed and 'NormalSB' or 'Normal', GVGuide = 'NonText',
        GVActive = 'FloatBorder', GVBorder = 'WinSeparator', GVTitle = 'Title', GVMuted = 'Comment',
        GVFolder = installed and 'NvimTreeRootFolder' or 'Directory',
        GVAdd = installed and 'NvimTreeGitNew' or 'DiagnosticOk',
        GVDelete = installed and 'NvimTreeGitDeleted' or 'DiagnosticError',
        GVChange = installed and 'NvimTreeGitDirty' or 'DiagnosticWarn',
    }) do vim.api.nvim_set_hl(0, group, { link = target }) end
end

function M.setup()
    vim.opt.termguicolors = true
    if installed then
        modus.setup({
            styles = { comments = { italic = true }, keywords = { bold = true } },
            on_highlights = function(hl, colors)
                -- Same active segments as the theme's lualine integration.
                hl.GVMode = { fg = colors.bg_dim, bg = colors.blue_faint, bold = true }
                hl.GVChanges = { fg = colors.bg_dim, bg = colors.yellow_faint, bold = true }
                hl.GVKey = { fg = colors.blue_faint, bg = colors.bg_status_line_active, bold = true }
            end,
        })
    else
        for _, name in ipairs({ 'GVMode', 'GVChanges', 'GVKey' }) do
            vim.api.nvim_set_hl(0, name, { link = 'StatusLine' })
        end
    end
    vim.api.nvim_create_autocmd('OptionSet', { pattern = 'background', callback = function()
        if switching then return end
        automatic = vim.o.background
        apply()
    end })
    apply()
end

function M.cycle()
    if not installed then return end
    if mode == 0 then
        order = automatic == 'dark' and { 2, 1, 4, 3 } or { 1, 2, 3, 4 }
    end
    mode = table.remove(order, 1) or 0
    apply()
end

function M.name()
    if not installed then return 'Neovim default' end
    return (mode == 0 and 'Auto · ' or '') .. names[current()]
end

return M
