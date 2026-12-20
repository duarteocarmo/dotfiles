# Personal menu bar apps

Run `~/.config/personal-apps/install.sh` on macOS 14+ with the Xcode Command Line Tools. Quit running copies before rebuilding. Pass `SpotiSkip` or `"Atuin Menu"` to rebuild just one app. The installer signs both apps locally and places them in `~/Applications`. It doesn't launch them or change login items.

- **SpotiSkip** (`open ~/Applications/SpotiSkip.app`): click the song or artwork to open Spotify. Drag the playback slider to seek. SpotiSkip listens for Spotify playback changes. Use Refresh in the options menu if the player gets out of sync. Allow Spotify control when macOS asks. To change permission later, use System Settings → Privacy & Security → Automation. Artwork loads from the URL Spotify provides.
- **Atuin Menu** (`open ~/Applications/Atuin\ Menu.app`): hover a bar to preview the breakdown, click to pin it, and click again to clear. Switch between agents and models. Refresh reads `atuin threads list --style json` locally, including previously synced threads. Threads with zero messages are excluded. Each remaining thread counts once by local start date. Known model aliases are grouped across agents. Each vertical bar shows the top three named agents or models for the full date range in the same colors as their rows. Gray covers everything else, including unreported models. The calendar menu remembers the selected range. Day ranges include today, while Last 24 hours and the rolling month ranges count back from now. Calendar periods follow your Mac’s settings.

Choose **Tokens** to rank agents or models by reported usage. Click ⓘ for exact totals and coverage. [Atuin’s token counts](https://github.com/atuinsh/atuin/blob/v18.24.4/crates/atuin-common/src/harnesstools/session/model.rs#L127-L168) include fresh input, cache reads, cache writes and output. Reasoning is part of output. Totals are grouped by thread start date and reported model, not individual call times or billing rates. Threads without usage still count in Threads mode.

Agent and model marks are bundled offline from [Lobe Icons](https://www.npmjs.com/package/@lobehub/icons-static-png/v/2.13.0) and [Oh My Pi](https://github.com/can1357/oh-my-pi/blob/85110c366c5bc2da17ab71a7f071b78b30119aec/assets/icon.svg). See `Logos/` for licenses.

To start either app at login, add it in System Settings → General → Login Items & Extensions.
