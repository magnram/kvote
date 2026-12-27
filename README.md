# Kvote

A Mac menu bar app that shows how much is left of your AI subscription quotas, and when they reset.
*Kvote* is Norwegian for *quota*.

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="docs/list-dark.png">
  <img src="docs/list.png" width="545" alt="List of accounts with the quota left and the time to each reset">
</picture>

- **All accounts in one list**, with the time to each reset: 5 hours, week, month, and model limits for Claude.
- **Menu bar**: the quota that resets next within 24 hours and still has at least 15% left, as `⏳ Work 65% · 15 h 59 m`.
- **History**: a chart for each quota, and how much was unused at each reset.
- **Saved resets**: resets that you can take when you want, with their expiry.
- **Announced resets**, if you turn them on: a Codex reset that OpenAI has announced, and new saved resets for Claude.
- **Notifications**: when a long quota has at least 20% left and resets within 12 hours, and when a saved reset expires
  within 24 hours.

Kvote only shows numbers. It never uses a saved reset, and it does not change your accounts.
The app is in English and Norwegian.

<img src="docs/history.png" width="640" alt="History window with a chart for each quota">

## Install

You need macOS 14 or later, Xcode 15 or later, and [CodexBar](https://github.com/steipete/CodexBar).
The command line tools are enough if they have an SDK older than macOS 27. `build.sh` finds it. Newer SDKs need Xcode.
Kvote gets all its numbers from CodexBar's `codexbar` command.

```bash
brew install --cask codexbar
git clone https://github.com/magnram/kvote.git
cd kvote
./build.sh
```

This builds the app, installs it in `~/Applications` and starts it.

## Accounts

The first start lists the Claude Code and Codex logins on your Mac. It looks in `~/.claude`, `~/.codex`, and folders
such as `~/.claude-work` and `~/.codex-work`. If you log in to more accounts later, the menu offers to add them.

For another login, give it its own folder:

```bash
CLAUDE_CONFIG_DIR=~/.claude-work claude
```

```bash
mkdir -p ~/.codex-work && CODEX_HOME=~/.codex-work codex login
```

The list is in `~/.config/kvote/accounts.json`. Open it from the menu with **Edit accounts…** to rename accounts or to add
other providers. Changes apply at the next refresh.

```json
[
  { "name": "Claude Work", "short": "Work", "provider": "claude", "source": "cli", "configDir": "~/.claude-work" },
  { "name": "Codex", "short": "Codex", "provider": "codex", "source": "oauth" },
  { "name": "Gemini", "short": "Gemini", "provider": "antigravity" }
]
```

| Field | Meaning |
|---|---|
| `name` | Required. The key for saved numbers and history. To rename an account, set `title` instead. |
| `short` | Required. The name in the menu bar and in notifications. |
| `provider` | Required. The provider's id in CodexBar: `claude`, `codex`, `antigravity`, `mistral` and so on. |
| `source` | CodexBar's `--source` value. Leave it out for the provider's default. |
| `title` | The name in the list. |
| `email` | The login you expect. Kvote warns you if another one is logged in. |
| `configDir` | `CLAUDE_CONFIG_DIR` for this Claude account. |
| `codexHome` | `CODEX_HOME` for this Codex account. |
| `muted` | `true` keeps the account out of the menu bar and the notifications. |

Kvote is tested with Claude, Codex, Antigravity and Mistral. You can add any other provider that CodexBar supports, but
Kvote only shows quotas with a used percentage. A provider that reports just a balance or credits may show no numbers.

## Where the numbers come from

Kvote runs `codexbar` every 10 minutes and when the Mac wakes up. CodexBar uses the logins that the tools already have.
Some of its sources read browser cookies. Mistral does, for example. See CodexBar's documentation for each provider.

If a reading fails, Kvote shows the last known numbers and the error.

Kvote hides the 5-hour quota, or the Fable quota, when the week has less left than that quota could use.
It counts a full 5-hour quota as 15% of the week and a full Fable quota as 50%. Both are estimates.

Kvote sends no data about you anywhere. It goes on the web itself only if you turn on [announced resets](#announced-resets).
Its own files are in two folders:

- `~/.config/kvote/`: accounts and saved resets
- `~/Library/Application Support/Kvote/`: the last numbers, and the history as one JSON Lines file per month

## Saved resets

Kvote reads the saved resets on Codex accounts. Claude does not report them, so you add those yourself under
**Saved resets…** in the menu. When a quota comes back in the middle of the week, Kvote takes the reset off the list
and tells you.

[What is a limit reset?](https://support.claude.com/en/articles/17007452-what-is-a-limit-reset)

## Announced resets

This is off at first. Turn it on in the menu with **Get announced resets from the web**. Kvote then reads two public files.
The sites see your IP address and that you use Kvote, but nothing about your accounts.

- **Codex**: OpenAI sometimes announces a reset for everyone, with a time. The quota you have left then is lost, so Kvote uses
  that time in the menu bar and in notifications when it comes before your own reset. The data is from
  [codex-reset.com](https://codex-reset.com/), read every 10 minutes. Kvote uses only announcements with a stated time, not the
  site's probabilities. The announcement goes away when your quota is refilled, or 12 hours after the stated time.
- **Claude**: Anthropic sometimes gives accounts a saved reset. Kvote tells you, and you choose if it is added to your Claude
  accounts. The data is from [Claude Code Resets](https://claude-reset.com/), read once an hour
  ([CC BY 4.0](https://creativecommons.org/licenses/by/4.0/)).

Both sites are independent projects. If one does not answer, Kvote works as if this was off.

## Development

```bash
swift test
./build.sh --no-install
```

The tests need Xcode. The command line tools alone do not have XCTest.

To run a test copy next to your own Kvote, give it its own bundle id, folders and account list, and a script that prints
made-up `codexbar` JSON. Without an account list it finds your real logins, and without the script it reads your real quotas.

```bash
KVOTE_BUNDLE_ID=test.kvote ./build.sh --no-install
KVOTE_CONFIG_DIR=/tmp/kvote/config KVOTE_DATA_DIR=/tmp/kvote/data KVOTE_CODEXBAR=/tmp/kvote/codexbar \
  build/Kvote.app/Contents/MacOS/Kvote
```

Add `KVOTE_ANNOUNCEMENTS=<folder>` to read announced resets from `codex.json` and `claude.json` there, not from the web.

`./release.sh <version>` builds a zip for Intel and Apple silicon with the `codexbar` command inside.

To add your own features without a fork, put them in a folder outside the repository and build with
`KVOTE_EXTRAS=<folder> ./build.sh`. See [Extras.swift](Sources/Kvote/Extras.swift). An image named
`logo-<provider>.svg` in the folder's `Resources` sets or replaces that provider's logo.
A provider without a logo gets a tile with two letters.

Read [CONTRIBUTING.md](CONTRIBUTING.md) before you open a pull request.

## Licence

[MIT](LICENSE). The licence does not cover the provider logos. They are trademarks of their owners, and Kvote uses them
only to show which service an account belongs to. Kvote is not affiliated with Anthropic, OpenAI, Google, Mistral, CodexBar,
codex-reset.com or claude-reset.com.
