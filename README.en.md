<p align="center">
  <img src="docs/images/app-icon.png" width="112" alt="UsageView icon">
</p>

<h1 align="center">UsageView</h1>

<p align="center">
  See how much of your Claude, Codex, Antigravity and OpenCode quota is left, in the macOS menu bar.<br>
  Checking the quota uses no tokens and no messages.
</p>

<p align="center">
  <a href="https://github.com/liaw-boy/UsageView/releases/latest/download/UsageView.dmg"><b>Download UsageView.dmg</b></a> ·
  <a href="#install">Install</a> ·
  <a href="#features">Features</a> ·
  <a href="#updates-and-going-back">Updates and going back</a> ·
  <a href="#read-only-access-and-privacy">Privacy</a> ·
  <a href="README.md">繁體中文</a>
</p>

<p align="center">
  <img src="docs/images/menubar-modes.png" width="620" alt="Four menu bar looks: brand icon with two lines, a single line, a progress ring, and the colours used near a reset or when quota runs low">
</p>

<table align="center">
  <tr>
    <td align="center" valign="top" width="50%">
      <img src="docs/images/dashboard-preview.png" width="380" alt="Main panel: one card per service with a double ring, 5-hour and 7-day bars, a pace hint and spending"><br>
      <sub>Main panel</sub>
    </td>
    <td align="center" valign="top" width="50%">
      <img src="docs/images/settings-preview.png" width="380" alt="Settings: choose where each service appears and how it is shown"><br>
      <sub>Settings (upper part)</sub>
    </td>
  </tr>
</table>

<p align="center"><sub>Plans and numbers in the pictures are made up.</sub></p>

UsageView lives in the menu bar, or in a floating ball on the desktop. It reads the 5-hour and 7-day quota of your AI subscriptions and adds up token use on this Mac, with what the same use would cost through the API.

## Install

You need macOS 14 or later on a Mac with Apple silicon, signed in to at least one supported service. The interface is in English or Traditional Chinese. It follows your Mac, and you can change it in Settings › General › Language.

1. Download [`UsageView.dmg`](https://github.com/liaw-boy/UsageView/releases/latest/download/UsageView.dmg), open it and drag `UsageView.app` into Applications.
2. macOS blocks the first launch because the app is not notarized by Apple:
   - **macOS 15 or later**: press Done, then go to System Settings › Privacy & Security and press Open Anyway near the bottom.
   - **macOS 14**: right-click the app, choose Open, then press Open again.

   You can also remove the download quarantine flag. This skips macOS's first check for this app, so only use it on a copy from this project's Releases page:
   ```bash
   xattr -dr com.apple.quarantine /Applications/UsageView.app
   ```
3. Click the icon in the menu bar to open the panel. There is no Dock icon.

## Supported services

| Service | Where the quota comes from | Local statistics |
| :--- | :--- | :--- |
| **Claude** | Your Claude Code sign-in (read-only), or the Claude Code status line | `~/.claude/projects` |
| **Codex** | `~/.codex/auth.json` (read-only) | `~/.codex/sessions` |
| **Antigravity** | The `agy` sign-in in the Keychain (read-only) | `~/.gemini/antigravity*` |
| **OpenCode** | No quota API. Percentages are estimated from a budget you set | `opencode.db` |

A service you do not track is never contacted and its sign-in is never read.

## Features

- **Menu bar**: show several services, one, or rotate through them, as percent left or percent used. Text turns amber at 80% used and red at 95%. In the last hour before a reset it takes the service's colour.
- **Floating ball**: a round or capsule widget above all windows, with its own settings. It can also hide at the right edge of the screen and slide out when you point at it.
- **Main panel**: a double ring per service (outer 5 hours, inner 7 days), a mark for how much of the period has passed, a forecast, and one pace hint from both quotas together: room in one softens a warning from the other, until either is 82% used.
- **Statistics window**: totals, comparison between services, an hourly heat map, per-project use and 30 days of quota history.
- **Conversation manager**: browse Claude, Codex and Antigravity conversations, export Markdown, or move them to the Trash.
- **Tool manager**: see the skills, MCP servers, plugins and agents of OpenCode, Claude Code and Codex, and turn them off or remove them. Removed files go to the Trash.
- **Notifications**: at 80% and 95% used, when you are on course to run out well before the reset, and when a quota is full again.
- **Global shortcut**: open the panel from any app. It needs no Accessibility permission.

### Command line

```bash
/Applications/UsageView.app/Contents/MacOS/UsageView status          # current quota
/Applications/UsageView.app/Contents/MacOS/UsageView status --json   # for scripts and tmux
```

This prints what the app last saved, without using the network or your sign-ins. The app must be running for the numbers to be current.

## Read-only access and privacy

Requests for quota, service status and new versions must pass the [`EndpointGuard`](Sources/QuotaBarCore/Services/EndpointGuard.swift) allow list: HTTPS only, with fixed method, host and path, no query string and no redirects.

| Purpose | Address |
| :--- | :--- |
| Claude quota | `api.anthropic.com` |
| Codex quota | `chatgpt.com` |
| Antigravity quota and sign-in renewal | `cloudcode-pa.googleapis.com`, `oauth2.googleapis.com` |
| New versions | `api.github.com` |
| Service status, sent without credentials | `status.claude.com`, `status.openai.com` |

- It never calls endpoints that run a model, reset a quota or spend credits, and it does not rotate Claude or Codex refresh tokens.
- Sign-ins are read only while running. Access tokens stay in memory.
- Updates are downloaded from this repository's Releases. If the GitHub CLI (`gh`) is installed, it is used for checking and downloading.
- It never changes your sign-ins. It changes the settings of other programs in two cases only:
  - **Reading the quota from the Claude Code status line**, if you turn it on, changes Claude Code's `~/.claude/settings.json`. It makes a backup first and restores the setting when you turn it off.
  - **Tool management** adds, removes, turns off, turns back on or authorizes MCP servers and plugins of Claude Code and OpenCode when you ask it to, which changes their settings. Most of this runs the `claude` or `opencode` command. Removing an OpenCode MCP server edits OpenCode's settings file directly, after making a backup.
- Conversation and tool management also add or remove files, such as skills, and only when you ask. Removed files and folders go to the Trash.

## Updates and going back

The app checks for a new version at launch and every 6 hours. It installs one only when you press update, after checking its Ed25519 signature. Changes are listed on the [Releases](https://github.com/liaw-boy/UsageView/releases) page.

To go back, quit UsageView, download the `UsageView.dmg` of the version you want from [Releases](https://github.com/liaw-boy/UsageView/releases), drag it into Applications and choose Replace. Allow the first launch again as described under [Install](#install). The older version keeps telling you about the newer one, but stays as it is until you press update.

## Known limits

- Not notarized, and the download supports Apple silicon only.
- Quota comes from interfaces the services use themselves, not from documented public APIs. If they change, numbers can be missing for a while.
- Spending is an estimate based on API prices, not a bill.

## Build and test

Needs macOS 14 and Swift 5.10 or later.

```bash
swift test                    # unit tests
QUOTABAR_LOG=1 swift run      # development run, prints every allowed request
./bundle.sh                   # make UsageView.app, .zip and .dmg
open UsageView.app
```

## Licence

No licence has been chosen yet. Interface icons are from [Lucide](https://lucide.dev) (ISC, see [`docs/icons/LICENSE-lucide.txt`](docs/icons/LICENSE-lucide.txt)).
