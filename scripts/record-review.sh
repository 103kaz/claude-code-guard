#!/usr/bin/env bash
# PostToolUse hook (Skill): when the review loop is called, record the HEAD of the repository it runs in,
# so pre-push-review.sh lets that commit be pushed without asking for the review again.
# `record-review.sh done` is what the loop runs from Bash at its end. It does nothing here: pre-push-review.sh
# sees the command and records the content of the working tree then (a sandboxed Bash cannot write the record).
# The content is not recorded at the call: the loop has not read it yet, and may find bugs in it or be cut short.
# Only the call is seen: not whether the loop was finished, nor which repository it reviews (a loop run
# from here on another repository records this one's HEAD). It never blocks and records nothing when it
# cannot tell (not the review loop, no repository, no commit, no way to write).

[ "${1:-}" != 'done' ] || exit 0

input=$(cat)
if command -v jq >/dev/null 2>&1; then
  skill=$(printf '%s' "$input" | jq -r '.tool_input.skill // empty')
  cwd=$(printf '%s' "$input" | jq -r '.cwd // empty')
else
  json_string() {
    printf '%s' "$input" |
      sed -nE 's/.*"'"$1"'"[[:space:]]*:[[:space:]]*"(([^"\\]|\\.)*)".*/\1/p' | head -1 |
      sed -e 's/\\"/"/g' -e 's/\\\\/\\/g'
  }
  skill=$(json_string skill)
  cwd=$(json_string cwd)
fi
case $skill in review-loop | code-guard:review-loop) ;; *) exit 0 ;; esac

# shellcheck source=lib/review-record.sh disable=SC1091 # followed only with -x; CI checks the file itself
. "${0%/*}/lib/review-record.sh" || exit 0
[ -n "$cwd" ] || cwd=$PWD
top=$(git -C "$cwd" rev-parse --show-toplevel 2>/dev/null) || exit 0
head=$(git -C "$cwd" rev-parse --verify -q HEAD) || exit 0
marker=$(reviewed_marker "$top" "$head") || exit 0
{ mkdir -p "$(pre_push_state_dir)" && : >"$marker"; } 2>/dev/null
# A new loop has to end before its content counts.
content=$(reviewed_content_file "$top" "$head") && rm -f "$content" 2>/dev/null
exit 0
