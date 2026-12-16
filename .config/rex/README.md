# Rexplorer

Press **Ctrl+B, then g** to open a repository browser in a right split for the focused pane’s Git repo. Run `~/.config/rex/scripts/rexplorer` to use the current pane instead. Requires Git and Neovim 0.10+. Rexplorer skips your editor configuration but uses the `modus-themes.nvim` package and Tree-sitter parsers installed by [the Neovim setup](../nvim/init.lua). Without them, it falls back to Neovim’s default colors and syntax highlighting.

| Key | Action |
| --- | --- |
| `j` / `k` | Next / previous tree entry |
| `h` / `l` | Collapse or go to parent / expand or enter |
| `H` / `L` | Previous / next visible folder |
| `gg` / `G` | First / last tree entry, or first / last preview line while zoomed |
| `z` / `Z` | Toggle all folds / expand all folders |
| `/` / `Esc` | Filter paths with fuzzy search / clear filter |
| `Enter` | Toggle folder or zoom preview. `Esc` leaves zoom. |
| `e` | Open the selected regular file in your configured Neovim; return to Rexplorer on exit |
| `J` / `K` | Scroll the preview down / up |
| `Ctrl+D` / `Ctrl+U` | Scroll half a page |
| `Tab` | Toggle tracked files and changes (staged, unstaged, untracked) |
| `[` / `]` | Previous / next diff hunk |
| `t` | Cycle the four Modus palettes. Auto (default) follows the terminal’s light/dark setting. |
| `?` / `r` / `q` | Help / refresh / quit |

Rexplorer caches the two trees and the most recent previews. Press `r` to refresh Git state and clear previews after external changes. Switching modes also checks Git in the background when the snapshot is over two seconds old.

Previews are read-only. Press `e` or click **e edit** to edit the working-tree file, even when viewing a diff. Quit Neovim to refresh the preview and Git status.

Click a folder to toggle it, a file to preview it, or the tree title to switch modes. Double-click to zoom, scroll either panel with the wheel, or click × to quit.

# Rex session names

Install Rex and start its server, then run this on each machine after syncing the dotfiles:

```sh
sh ~/.config/rex/install-session-names.sh
```

The installer enables a launchd agent on macOS or a systemd user service on Linux. Run it again after updating the files to restart the watcher. Each watcher connects only to the local Rex server and retries if the server is unavailable. It does not start the Rex server.

New sessions follow the directory of the first pane in their first tab. The watcher uses the shell's reported directory when available and otherwise reads the terminal's main process working directory. It listens for directory reports and process changes, so shells do not need OSC 7 integration. The label uses the Git repository name when inside a repository, the directory name elsewhere, and `~` at home. The dotfiles repository at home is not treated as the parent repository of every directory.

Rename a session yourself to stop automatic updates, including after a watcher restart. Existing sessions without saved naming state are left alone. Rex does not identify custom labels supplied when creating a session, so those initial labels are also replaced. Rename after creation to keep a custom label.

The implementation is in [scripts/session-names.lua](scripts/session-names.lua). Naming state lives under `${XDG_STATE_HOME:-~/.local/state}/rex`, outside Git. The installer copies the service templates from [services](services) and fills in macOS paths for the current user. Generated service files stay outside Git.

## Check the service

On macOS:

```sh
launchctl print gui/$(id -u)/com.duarteocarmo.rex-session-names
tail -n 20 ~/.local/state/rex/session-names.log
```

The agent starts when the user logs in. On Linux:

```sh
systemctl --user status rex-session-names.service
journalctl _SYSTEMD_USER_UNIT=rex-session-names.service "_UID=$(id -u)" -n 20
```

Enable lingering with `sudo loginctl enable-linger "$(id -un)"` if the Linux service must run before login and after logout.

## Test

With a local Rex server running and the naming service stopped:

```sh
uv run ~/.config/rex/tests/session-names.py
```

The test starts an isolated watcher and creates temporary sessions and a real Git repository. It checks directory changes with and without terminal directory reports, repository names, the first tab, manual names, restarts, and state cleanup. It does not change existing sessions.

# Agent orchestration

The `rex-orchestrator` skill uses these scripts to start and watch pi agents on any host:

- [scripts/agent-launch](scripts/agent-launch) starts an agent or adopts one that is already running, and records it in `~/.local/state/rex/orchestrator.json`. Run `agent-launch --help` for the commands.
- [scripts/agent-watch.lua](scripts/agent-watch.lua) polls every recorded agent through `rex.server()` and pings the orchestrator pane when one stops working. `agent-launch` starts it in the background, and it stops when the orchestrator session closes. Its log is `~/.local/state/rex/agent-watch.log`.
- [scripts/agent-rules.md](scripts/agent-rules.md) holds the working rules added to every agent brief.
