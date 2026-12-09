
if status is-interactive
    # Commands to run in interactive sessions can go here
end

alias brow='/usr/local/homebrew/bin/brew'
alias gst="git status"
alias ga="git add "
alias gc="git commit -m "
alias gp="git push"
alias gpc="git push origin (git branch --show-current)"
alias gcz="npx cz"
alias gcr="git commit --amend --no-edit && git push origin HEAD --force-with-lease"
# alias tn="zellij -s"
# alias tl="zellij ls"
# alias ta="zellij attach"
# alias tk="zellij ka -y && zellij da -y"
alias htop="btop"
alias tn="tmux new -s "
alias tl="tmux ls"
alias ta="tmux attach-session -t "
alias tk="tmux kill-server"

function __tmux_window_name --argument-names command
    if not set -q TMUX
        return
    end

    set -l directory_name (basename (pwd))
    if test -z "$command"
        tmux rename-window "$directory_name"
        return
    end

    set -l program_name (string split --max 1 " " -- $command)[1]
    tmux rename-window "$directory_name:"(basename "$program_name")
end

function __tmux_window_name_prompt --on-event fish_prompt
    __tmux_window_name
end

function __tmux_window_name_preexec --on-event fish_preexec
    __tmux_window_name $argv[1]
end
alias tree="tree -I __pycache__"
alias vi="nvim"
alias joplin="~/.joplin-bin/bin/joplin"
alias vc="python -m venv .env"
function va
    if test -f poetry.lock
        poetry shell
        return
    end

    if test -d .venv
        source .venv/bin/activate.fish
    else if test -d .env
        source .env/bin/activate.fish
    else
        echo "No .venv, .env, or poetry.lock found"
    end
end
alias vd="deactivate"
alias cat="bat"
alias l="eza -l -a"
# alias docker-clean="docker stop $(docker ps -a -q) && docker rm -vf $(docker ps -aq) && docker rmi -f $(docker images -aq)"
alias mkdir="mkdir -p"
alias gcm="bash /Users/duarteocarmo/commiter.sh"
alias pa="poetry shell"
alias pd="exit"
alias psh="poetry shell"

set PATH /usr/local/bin $PATH
set -gx ATUIN_NOBIND true
command -q atuin; and atuin init fish | source

# bind to ctrl-r in normal and insert mode, add any other bindings you want here too
if command -q atuin
    bind \cr _atuin_search
    bind -M insert \cr _atuin_search
end
command -q uvx; and uvx --generate-shell-completion fish | source

set fish_greeting

# Created by `pipx` on 2025-01-02 13:49:01
set PATH $PATH /Users/duarteocarmo/.local/bin

set -e NVIM_APPNAME
set -gx EDITOR nvim
set -gx VISUAL nvim

# pnpm
set -gx PNPM_HOME /Users/duarteocarmo/Library/pnpm
if not string match -q -- $PNPM_HOME $PATH
    set -gx PATH "$PNPM_HOME" $PATH
end
# pnpm end

# Added by LM Studio CLI (lms)
set -gx PATH $PATH /Users/duarteocarmo/.lmstudio/bin
# End of LM Studio CLI section

# Added by OrbStack: command-line tools and integration
# This won't be added again if you remove it.
source ~/.orbstack/shell/init2.fish 2>/dev/null || :

# bun
set --export BUN_INSTALL "$HOME/.bun"
set --export PATH $BUN_INSTALL/bin $PATH
fish_add_path $HOME/.local/bin

# The next line updates PATH for the Google Cloud SDK.
if test -f '/opt/homebrew/share/google-cloud-sdk/path.fish.inc'
    source '/opt/homebrew/share/google-cloud-sdk/path.fish.inc'
end

command -q zoxide; and zoxide init fish | source

~/.local/bin/mise activate fish | source

# claude code 
function claude-z
    env \
        ANTHROPIC_BASE_URL="https://api.z.ai/api/anthropic" \
        ANTHROPIC_AUTH_TOKEN=(cat ~/Nextcloud/dots/.z_ai_api_key | string trim) \
        command claude $argv
end

# Everything should points to a single AGENTS.md file
for dest in ~/.codex/AGENTS.md ~/.claude/CLAUDE.md ~/.config/opencode/AGENTS.md
    test -d (dirname $dest); and ln -sf ~/.AGENTS.md $dest
end



# drtv downloader
function drtv
    /Users/duarteocarmo/repos/drtv-downloader/dr_download.sh $argv
end

test -e ~/.config/fish/secrets.fish; and source ~/.config/fish/secrets.fish

# Added by Verda CLI installer
set -gx PATH /Users/duarteocarmo/.verda/bin $PATH

# Added by the Hunk installer (https://hunk.dev)
fish_add_path ~/.hunk/bin

# Pi
fish_add_path "$HOME/.local/bin"

command -q direnv; and direnv hook fish | source


# Added by Antigravity CLI installer
set -gx PATH "/Users/duarteocarmo/.local/bin" $PATH
