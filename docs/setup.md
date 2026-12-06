# Setup

[日本語](setup.ja.md)

How to install code-guard, check that it works, change its settings, update it and remove it. Use the terminal if you are unsure: every step below works there.

## Requirements

- macOS or Linux (Windows is not supported)
- bash 3.2 or later, `jq` and `perl`
- Claude Code. See [Tested versions](../README.md#tested-versions)

Without `jq` or `perl` the guards block everything they cover and say how to install the tool.

## Install

The plugin is installed at user scope: it applies to every project on this machine. The terminal, the local sessions of the desktop app and the VS Code extension read the same settings files, so a plugin installed in one is available in the others. A cloud session does not load it.

### Terminal

In your shell:

```bash
claude plugin marketplace add https://github.com/103kaz/claude-code-guard.git
claude plugin install code-guard@claude-code-guard
```

The https URL keeps the install from using an SSH key (the `103kaz/claude-code-guard` shorthand clones over SSH when a key is configured).

The second command prints `Successfully installed plugin: code-guard@claude-code-guard (scope: user)`. It also prints that some `userConfig` options are not set yet. Every option has a default, so you can ignore this; see [Settings](#settings).

Start a new session (`claude`) after installing. A session that was already open does not have the plugin; `/reload-plugins` loads it into that session.

You can also run the same steps inside a `claude` session: `/plugin marketplace add https://github.com/103kaz/claude-code-guard.git`, then `/plugin install code-guard@claude-code-guard`. The install command opens the plugin's details; choose **Install for you (user scope)**.

### Desktop app

The marketplace has to be added first, and the desktop app's plugin browser lists only marketplaces that are already added. Add it once with the terminal command above (`claude plugin marketplace add https://github.com/103kaz/claude-code-guard.git`).

Then, in a local or SSH session in the **Code** tab:

1. Click **+** next to the prompt box and select **Add plugins**. If the menu shows **Plugins** instead, select it, then **Browse plugins**.
2. Select **code-guard**.
3. Choose a scope. Your user account is the usual choice.

To enable, disable or uninstall the plugin later, use **Manage plugins** in the same menu. The plugin browser is not available in cloud sessions, and plugins are not available in WSL sessions.

## Check that it works

- In a new session, type `/`. `/code-guard:setup-verify` should be listed.
- In `/plugin`, open the **Installed** tab. `code-guard @ claude-code-guard` should show `Version: 0.2.1` (or later) and `Status: Enabled`.
- In your shell, `claude plugin list` prints the same information.

The plugin screens of the desktop app's settings can show a different list from the terminal. `claude plugin list` is the one to trust.

## Settings

Every option has a default, so nothing has to be set. To change one, open `/plugin` in a session, go to the **Installed** tab, select **code-guard** and choose **Configure options**. The options and their defaults are in the [README](../README.md#settings). They are read from the user's and managed settings only; a project cannot supply them.

## Update

Open the plugin on the **Installed** tab in `/plugin` and choose **Update now**, or run:

```bash
claude plugin update code-guard@claude-code-guard
```

The new version loads in the next session. Check `Version` as described above.

## Uninstall

```bash
claude plugin uninstall code-guard@claude-code-guard
```

Or choose **Uninstall** in the plugin's details in `/plugin`.

## When a repository switches the plugin off

`enabledPlugins` in the project's `.claude/settings.json` overrides the user's settings. Claude's own edits to that file are stopped, but a setting that arrived with a cloned repository is not. A switched-off plugin runs no hooks, so code-guard cannot notice this itself.

To notice, register `scripts/check-enabled.sh` as a SessionStart hook in your own settings. It warns (it does not block) only in one of these cases:

- the project's settings turn `code-guard@...` off and no other enabled `code-guard@...` remains
- the project's settings set `disableAllHooks` to true

To register it:

1. Copy `scripts/check-enabled.sh` to `~/.claude/hooks/code-guard-check-enabled.sh`.
2. Add this to `~/.claude/settings.json`:

```json
{
  "hooks": {
    "SessionStart": [
      { "hooks": [ { "type": "command", "command": "bash \"$HOME/.claude/hooks/code-guard-check-enabled.sh\"" } ] }
    ]
  }
}
```

- Claude cannot write to `~/.claude`, so do this yourself. It needs `jq`.
- It reads only the project's two settings files, not managed settings. To make the setting impossible to override, put `enabledPlugins` in managed settings.

## Using it with the sandbox

The sandbox limits writes and network at the OS level; code-guard stops operations by what they mean. They do different jobs, so they work together. A plugin cannot configure the sandbox, so put it in your own settings:

```json
{
  "sandbox": {
    "enabled": true,
    "allowUnsandboxedCommands": false,
    "excludedCommands": ["gh pr *", "gh issue *", "gh api *", "gh run *", "gh auth status"],
    "network": { "allowedDomains": ["github.com"] }
  }
}
```

- Whether a remote is empty is decided with `git ls-remote`. If the remote host is not in `allowedDomains`, it fails and the guard blocks.
- Adjust `excludedCommands` to the `gh` subcommands you use. A pattern matches only at the start of a command. A compound command such as `cd x && gh pr view` runs inside the sandbox, so run an excluded command on its own.
- Checked with Claude Code 2.1.293 and the settings above.

## Calling the verify check from pre-push or CI

To run the same check from `.githooks/pre-push` or CI, keep `.claude/verify.sh` as a thin entry and put the check in `scripts/verify.sh`:

```bash
#!/bin/bash
exec "${CLAUDE_PROJECT_DIR:-.}/scripts/verify.sh"
```

If `scripts/verify.sh` changes after you approved the entry, it runs without a new confirmation. Use this only in repositories whose content you trust. In a cloned repository, write the check directly in `.claude/verify.sh`.

## When something does not work

| Symptom | Cause and fix |
|---|---|
| `claude plugin install` fails because the marketplace is unknown | Add it first: `claude plugin marketplace add https://github.com/103kaz/claude-code-guard.git` |
| `/code-guard:...` is an unknown skill, or the guards do not stop anything | The session was opened before the install. Start a new session |
| Everything a guard covers is blocked and the message names `jq` or `perl` | Install the missing tool (`brew install jq` on macOS) |
| A project turned the plugin off | See [When a repository switches the plugin off](#when-a-repository-switches-the-plugin-off) |
| An error message from Claude Code | Open the **Errors** tab in `/plugin`, and see [Troubleshoot plugins](https://code.claude.com/docs/en/plugins/troubleshooting) |

## Next

- [What is guarded](../README.md#what-is-guarded)
- [Verify loop](../README.md#verify-loop): create `.claude/verify.sh` with `/code-guard:setup-verify`
