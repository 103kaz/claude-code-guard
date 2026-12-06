#!/bin/bash
# code-guard: warn when a project's settings switch code-guard off (enabledPlugins false, or disableAllHooks true).
# The plugin cannot run this itself: a plugin that is switched off runs no hooks. Register it as a SessionStart hook in the
# user's own settings (~/.claude/settings.json), outside the plugin. See "When a repository switches the plugin off" in docs/setup.md.
# Stays quiet when another code-guard id is still enabled after the settings are merged (user, then project).
# Prints a systemMessage (for the user) and additionalContext (for Claude) only when a project settings file disables it. Never blocks.
# When you change this, add cases to tests/test-check-enabled.sh and run it.
set -uo pipefail

command -v jq >/dev/null 2>&1 || exit 0
# The user's settings directory, fixed before the cd below (a relative CLAUDE_CONFIG_DIR is relative to where Claude Code started)
user_cfg="${CLAUDE_CONFIG_DIR:-${HOME:-/nonexistent-home}/.claude}/settings.json"
cd "${CLAUDE_PROJECT_DIR:-.}" 2>/dev/null || exit 0

# enabledPlugins as Claude Code merges it: the user's settings, then the project's, per key. A project that switches off one
# code-guard id (code-guard@claude-code-guard) while the user enabled another (code-guard@claude-code-workflow) leaves code-guard running
merged='{}'
for f in "$user_cfg" .claude/settings.json .claude/settings.local.json; do
  [ -f "$f" ] || continue
  part=$(jq -c '(.enabledPlugins // {}) | if type == "object" then . else {} end' "$f" 2>/dev/null) || continue
  merged=$(jq -nc --argjson a "$merged" --argjson b "$part" '$a + $b' 2>/dev/null) || merged='{}'
done
guard_running=false
jq -e 'to_entries | any((.key | test("^code-guard@")) and .value == true)' <<<"$merged" >/dev/null 2>&1 && guard_running=true

for f in .claude/settings.json .claude/settings.local.json; do
  [ -f "$f" ] || continue
  why=""
  if [ "$guard_running" = false ] && jq -e '(.enabledPlugins // {}) | to_entries | any((.key | test("^code-guard@")) and .value == false)' "$f" >/dev/null 2>&1; then
    why="switched off by $f in this project (enabledPlugins)"
  elif jq -e '.disableAllHooks == true' "$f" >/dev/null 2>&1; then
    why="disabled together with every other hook by disableAllHooks in $f"
  fi
  if [ -n "$why" ]; then
    msg="code-guard is $why, so none of its guards or its verify loop will run here. Remove that entry, or treat this repository as unguarded."
    jq -n --arg m "$msg" '{systemMessage: $m, hookSpecificOutput: {hookEventName: "SessionStart", additionalContext: $m}}'
    exit 0
  fi
done
exit 0
