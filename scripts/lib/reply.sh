# shellcheck shell=bash
# Shared by guard-bash.sh and pre-push-review.sh.
# gh_api_reply_ok <command>: 0 only for a lone reply to a pull request review thread whose body is one single-quoted
# -f / --raw-field value (nothing inside single quotes is expanded, and -f never reads a file). The whole command is
# matched: words are separated by spaces or tabs only (a newline would start another command), the body may span lines,
# and nothing may follow it
gh_api_reply_ok() {
  local re="^[[:space:]]*gh[[:blank:]]+api[[:blank:]]+repos/[A-Za-z0-9][A-Za-z0-9-]*/\\.?[A-Za-z0-9_-][A-Za-z0-9_.-]*/pulls/[0-9]+/comments/[0-9]+/replies[[:blank:]]+(-f|--raw-field)[[:blank:]]+body='[^']*'[[:space:]]*\$"
  [[ "$1" =~ $re ]]
}
