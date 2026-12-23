#!/usr/bin/env bash
# PreToolUse hook (Bash): the first `git push` for a given HEAD is blocked with
# a request to run /code-guard:review-loop, unless record-review.sh saw the loop called at that HEAD
# (then it goes through only on a line made of cd and plain pushes of the checked-out branch), or HEAD is one
# commit of just the content that the loop read (recorded at the call and at `record-review.sh done`, which
# this hook sees). The attempt is recorded together with
# the length of the session transcript at that moment. A retry of the same push
# (same HEAD, same push words) goes through once the transcript shows the review
# loop was run after the block; without a readable transcript the retry goes
# through as it is. Commits added on top of the blocked HEAD (the review loop's
# fixes) go through once in the same way: the new HEAD must descend from the blocked
# one, the push and branch must be the same, the blocked session's transcript must show
# the review loop, and no remote-tracking ref may have the blocked HEAD. The added
# commits are not inspected and the grace has no time limit until used (a merge or
# other work committed later counts too). After that a new commit, or a different
# push of the same commit, asks again. Every push on the command line is judged,
# not only the first. A commit of another branch that the push names (or --all) is judged too,
# although upstream already has HEAD, and the grace for fix commits does not apply to such a push.
# Not read: refs given by a wildcard or a variable, refs that only the git config adds
# (push.default=matching, remote.<name>.push) and abbreviated options (--al).
# The body of a heredoc is skipped (needs jq: without it the line breaks are lost and the body is read as commands).
# It fails open: anything it cannot judge (unknown directory, no way to record
# the attempt) lets the command run.
# The userConfig option pre_push_review (default on) turns the hook off when it is
# false, 0, no or off.

set -f # no globbing when the command's words are split below

input=$(cat)

# Read the input first, so that leaving early does not close the pipe under the caller.
case $(printf '%s' "${CLAUDE_PLUGIN_OPTION_PRE_PUSH_REVIEW:-}" | tr '[:upper:]' '[:lower:]') in
  false | 0 | no | off) exit 0 ;;
esac

if command -v jq >/dev/null 2>&1; then
  command_line=$(printf '%s' "$input" | jq -r '.tool_input.command // empty')
  cwd=$(printf '%s' "$input" | jq -r '.cwd // empty')
  transcript=$(printf '%s' "$input" | jq -r '.transcript_path // empty')
else
  # Without jq: pick the string values out of the JSON by hand.
  json_string() {
    printf '%s' "$input" |
      sed -nE 's/.*"'"$1"'"[[:space:]]*:[[:space:]]*"(([^"\\]|\\.)*)".*/\1/p' | head -1 |
      sed -e 's/\\n/ ; /g' -e 's/\\t/ /g' -e 's/\\"/"/g' -e 's/\\\\/\\/g'
  }
  command_line=$(json_string command)
  cwd=$(json_string cwd)
  transcript=$(json_string transcript_path)
fi

# The review loop in a transcript (read from line $2 on): the Skill tool call, or the user's slash command.
# The command text of a Bash call is escaped in the transcript and sits on an assistant line, and a tool
# result carries a tool_use_id, so neither a pushed command nor a file Claude read can pass for the review.
review_ran() {
  local from=$(($1 + 1))
  tail -n +"$from" "$2" 2>/dev/null | grep -Eq '"name":"Skill","input":\{"skill":"(code-guard:)?review-loop"' && return 0
  tail -n +"$from" "$2" 2>/dev/null | grep -E '<command-name>/?code-guard:review-loop' | grep -Ev '"type":"assistant"|tool_use_id' | grep -q .
}

# reviewed_since <record> [strict]: whether a push asked before may go through. The record holds
# the transcript length and path at the block (empty when there was no transcript). What cannot be
# judged goes through, unless strict is given; strict also counts only the session that was blocked.
reviewed_since() {
  local asked=$1 unjudged=0 asked_at asked_path=''
  [ -n "${2:-}" ] && unjudged=1
  asked_at=${asked%% *}
  case $asked in *' '*) asked_path=${asked#* } ;; esac
  case $asked_at in '' | *[!0-9]*) return $unjudged ;; esac
  [ -r "$transcript" ] || return $unjudged
  # Only trust a transcript in the known format (it has assistant messages); an unknown one cannot be judged.
  grep -q '"type":"assistant"' "$transcript" 2>/dev/null || return $unjudged
  # Another session's transcript has its own line numbers: read all of it.
  if [ -n "$asked_path" ] && [ "$asked_path" != "$transcript" ]; then
    [ "$unjudged" = 1 ] && return 1
    asked_at=0
  fi
  review_ran "$asked_at" "$transcript"
}

# shellcheck source=lib/review-record.sh disable=SC1091 # followed only with -x; CI checks the file itself
. "${0%/*}/lib/review-record.sh" || exit 0
[ -n "$cwd" ] || cwd=$PWD

# The end of the review loop: record the content of the working tree, with the loop's fixes. Only for the command
# on its own (the hook runs before it, so anything else on the line could change the files), and only when the
# loop was called at this commit.
case $command_line in
  *record-review.sh*done*)
    blank=$'[ \t]'
    done_re="^$blank*bash$blank+(\"[^\"\$\`\\\\]*/record-review\\.sh\"|[A-Za-z0-9_./+@:=-]*/record-review\\.sh)$blank+done$blank*\$"
    if [[ $command_line =~ $done_re ]]; then
      top=$(git -C "$cwd" rev-parse --show-toplevel 2>/dev/null) &&
        head=$(git -C "$cwd" rev-parse --verify -q HEAD) &&
        [ -e "$(reviewed_marker "$top" "$head")" ] && record_content "$top" "$head"
      exit 0
    fi
    ;;
esac

# Most Bash calls have no push in them: leave before any work.
case $command_line in *push*) ;; *) exit 0 ;; esac

# A lone review thread reply only posts its body: a line of it that names a push is not one.
# shellcheck source=lib/reply.sh disable=SC1091
. "${0%/*}/lib/reply.sh" && gh_api_reply_ok "$command_line" && exit 0

# The line as given, for plain_line.
raw_line=$command_line

# A backslash-newline continuation is one line.
command_line=${command_line//$'\\\n'/ }

# The body of a heredoc is text, not commands (a script or a note that mentions `git push`). Drop the lines from the one after
# `<<WORD`, `<<-WORD`, `<<'WORD'` or `<<"WORD"` up to the line that is WORD (leading tabs ignored for `<<-`); several on one line
# are read in order, and `<<<` is a here-string. An unterminated heredoc hides the rest, as the shell reads it.
case $command_line in
  *'<<'*)
    command_line=$(printf '%s\n' "$command_line" | awk '
      BEGIN { q = ""; ar = 0 }
      {
        if (n > 0) {
          t = $0
          if (dash[1]) sub(/^\t+/, "", t)
          if (t == term[1]) { for (i = 1; i < n; i++) { term[i] = term[i + 1]; dash[i] = dash[i + 1] } n-- }
          next
        }
        print
        # Scan outside quotes (a `<<` inside a string is not a heredoc). The quote state carries over lines, like the
        # splitter below; inside (( )) a `<<` is a shift, not a heredoc
        L = length($0)
        for (i = 1; i <= L; i++) {
          c = substr($0, i, 1)
          if (q != "") { if (c == q) q = ""; continue }
          if (c == "\\") { i++; continue }
          if (c == "\047" || c == "\"") { q = c; continue }
          if (c == "(" && substr($0, i, 2) == "((") { ar += 2; i++; continue }
          if (c == ")" && ar > 0) { ar--; continue }
          if (c == "<" && ar == 0 && substr($0, i, 2) == "<<") {
            if (substr($0, i + 2, 1) == "<") { i += 2; continue }
            rest = substr($0, i + 2)
            if (match(rest, /^-?[ \t]*[\\\047"]*[A-Za-z_][A-Za-z0-9_]*/)) {
              tok = substr(rest, RSTART, RLENGTH)
              n++; dash[n] = (substr(tok, 1, 1) == "-")
              sub(/^-?[ \t]*[\\\047"]*/, "", tok); term[n] = tok
              i += 1 + RLENGTH
              nx = substr($0, i + 1, 1)
              if (nx == "\047" || nx == "\"") i++
            } else i++
          }
        }
      }')
    ;;
esac

# Split the command line at ; & | and newlines that are outside quotes, one
# segment per line, so each `git push` is judged with its own words and directory.
segments=$(printf '%s' "$command_line" | awk '
  BEGIN { RS = "\001"; q = "" }
  {
    s = $0; n = length(s); out = ""
    for (i = 1; i <= n; i++) {
      c = substr(s, i, 1)
      if (c == "\\" && q != "\047") { out = out c substr(s, i + 1, 1); i++; continue }
      if (q != "") { if (c == q) q = ""; out = out c; continue }
      if (c == "\047" || c == "\"") { q = c; out = out c; continue }
      if (c == ";" || c == "&" || c == "|") { out = out "\n"; continue }
      out = out c
    }
    printf "%s", out
  }')

push_re='(^|[^[:alnum:]_-])git(([[:space:]]+(-C|-c)[[:space:]]+[^[:space:]]+)|([[:space:]]+--?[^[:space:]]+))*[[:space:]]+push([^[:alnum:]_-]|$)'

# A leading ~ is the home directory.
expand_home() {
  case $1 in
    "~") printf '%s' "$HOME" ;;
    \~/*) printf '%s' "$HOME/${1#\~/}" ;;
    *) printf '%s' "$1" ;;
  esac
}

# resolve <base> <dir>: <dir> as an absolute path, relative to <base> when it is not.
resolve() {
  local d
  d=$(expand_home "$2")
  case $d in
    /*) printf '%s' "$d" ;;
    *) printf '%s' "$1/$d" ;;
  esac
}

# other_commits <directory> <segment>: the commits other than HEAD that the words of the segment name
# and that no remote-tracking ref has yet, one per line. --all, --mirror and --branches name every branch.
# A lone : (or +:) names every branch that some remote has under the same name. The value of an option
# (-o x) is passed over, as is a word that is not a ref (an option, the remote, a wildcard, a variable).
other_commits() {
  local dir=$1 head word commit branch value=0
  head=$(git -C "$dir" rev-parse HEAD 2>/dev/null) || return 0
  # Before splitting: spell out a quoted word that starts with # (a branch, not a comment), unquote
  # the other quoted words, turn empty values and ones that hold
  # spaces (no ref does) into -, then drop comments and redirections with their targets.
  for word in $(printf '%s' "$2" | sed -E \
    -e "s/\"(#[^\"[:space:]]*)\"/refs\/heads\/\1/g" -e "s/'(#[^'[:space:]]*)'/refs\/heads\/\1/g" \
    -e "s/\"([^\"[:space:]]+)\"/\1/g" -e "s/'([^'[:space:]]+)'/\1/g" \
    -e "s/\"[^\"]*\"/-/g" -e "s/'[^']*'/-/g" \
    -e 's/(^|[[:space:]])#.*//' \
    -e 's/(^|[[:space:]])[0-9]+([<>])/\1\2/g' \
    -e 's/[<>]+[[:space:]]*[^[:space:]<>]*/ /g' | tr -d '()`'); do
    if [ "$value" = 1 ]; then value=0; continue; fi
    case $word in
      -o | -[dfnquv46]o | -[dfnquv46][dfnquv46]o | --push-option | --repo | --receive-pack | --exec | --recurse-submodules)
        value=1
        continue
        ;;
      : | +:)
        git -C "$dir" for-each-ref --format='%(refname:lstrip=2)' refs/heads/ 2>/dev/null |
          while IFS= read -r branch; do
            [ -z "$(git -C "$dir" for-each-ref --count=1 "refs/remotes/*/$branch" 2>/dev/null)" ] ||
              printf 'refs/heads/%s\n' "$branch"
          done
        continue
        ;;
      --all | --mirror | --branches)
        git -C "$dir" for-each-ref --format='%(refname)' refs/heads/ 2>/dev/null
        continue
        ;;
      -*) continue ;;
    esac
    word=${word#+}
    printf '%s\n' "${word%%:*}"
  done | while IFS= read -r word; do
    [ -n "$word" ] || continue
    commit=$(git -C "$dir" rev-parse --verify -q "$word^{commit}" 2>/dev/null) || continue
    [ "$commit" != "$head" ] || continue
    [ -n "$(git -C "$dir" rev-list -n 1 "$commit" --not --remotes 2>/dev/null)" ] || continue
    printf '%s\n' "$commit"
  done | sort -u
}

# plain_line: whether the whole command line is only `cd <word> &&` and plain `git [-C <word>] push ...` commands.
# The hook runs before the line, so anything else on it (commit, merge, switch, a variable, a pipe, -c) may
# change what is sent, and the record of a review at the present HEAD says nothing about it.
# It is an allow-list on the line as it was given: every word has to be one that the shell reads as the hook
# does. A cd is followed by &&, so a cd that fails sends nothing.
plain_line() {
  # shellcheck disable=SC2016 # looked for as text
  case $raw_line in *'$'* | *'`'* | *\\*) return 1 ;; esac
  local blank=$' \t' space=$' \t\n' path='[A-Za-z0-9_./+@:][A-Za-z0-9_./+@:=-]*'
  # A quoted word is on one line: the segments below are read line by line.
  local nl=$'\n'
  local home='~(/[A-Za-z0-9_./+@:=-]*)?' quoted="\"[^\"~$nl-][^\"$nl]*\"|'[^'~$nl-][^'$nl]*'"
  local dir="($path|$home|$quoted)" word="([A-Za-z0-9_./+@:-][A-Za-z0-9_./+@:=-]*|$quoted)"
  local sp="[$blank]+" end="[$blank]*" ws="[$space]*"
  local cd="cd$sp$dir$end&&$ws" push="git($sp-C$sp$dir)*${sp}push($sp$word)*(${sp}[0-9]>&[0-9])?"
  local line="^$ws($cd)*$push($end(&&|;|"$'\n'")$ws($cd)*$push)*$end;?$ws\$"
  [[ $raw_line =~ $line ]]
}

# plain_push <directory> <masked push words>: whether the push sends the checked-out branch and nothing else.
plain_push() {
  local dir=$1 word positional=0 second=''
  # shellcheck disable=SC2086 # the words are split on purpose
  for word in ${2#* push}; do
    case $word in
      -u | --set-upstream | -q | --quiet | -v | --verbose | --progress | --no-progress) ;;
      -f | --force | --force-with-lease | --force-with-lease=*) ;;
      -*) return 1 ;;
      [0-9]'>' | '>') ;; # what is left of 2>&1 after the line was split at &
      *) positional=$((positional + 1)); [ "$positional" != 2 ] || second=$word ;;
    esac
  done
  case $positional in
    2) [ "$second" = HEAD ] || [ "$second" = "$(git -C "$dir" symbolic-ref -q --short HEAD)" ] ;;
    0 | 1)
      # Without a refspec the config picks the branches.
      [ "$(git -C "$dir" config --get push.default)" != matching ] &&
        [ -z "$(git -C "$dir" config --get-regexp '^remote\..*\.(push|mirror)$')" ]
      ;;
    *) return 1 ;;
  esac
}

# judge <directory> <push words> <other commits>: block once per (repository, HEAD, push words, other commits).
judge() {
  local dir=$1 words=$2 others=$3 plain=$4 head top state_dir key marker
  git -C "$dir" rev-parse --git-dir >/dev/null 2>&1 || return 0
  head=$(git -C "$dir" rev-parse HEAD 2>/dev/null) || return 0
  top=$(git -C "$dir" rev-parse --show-toplevel)

  # Nothing new to push (upstream already has HEAD, and no other commit is named).
  if [ -z "$others" ] && git -C "$dir" rev-parse --verify -q '@{u}' >/dev/null 2>&1 &&
    [ "$(git -C "$dir" rev-list --count '@{u}..HEAD')" = 0 ]; then
    return 0
  fi

  state_dir=$(pre_push_state_dir)
  # A new commit on a named branch asks again although HEAD did not move.
  key=$(record_name "$top $head $words${others:+ $others}")
  [ -n "$key" ] || return 0
  marker=$state_dir/$key
  # The last block of this push on this branch (same repository, branch and push words), with the
  # blocked HEAD in front of the record. The branch is in the key because a bare `git push` names none.
  last=$state_dir/last-$(record_name "$top $(git -C "$dir" symbolic-ref -q HEAD) $words")
  # The review loop was called at this commit, or read just its content: nothing to ask. Only for a plain push of this branch.
  if [ -z "$others" ] && { [ -e "$(reviewed_marker "$top" "$head")" ] || content_reviewed "$top" "$head"; } &&
    plain_line && plain_push "$dir" "$plain"; then
    rm -f "$last"
    return 0
  fi
  if [ -e "$marker" ]; then
    if reviewed_since "$(cat "$marker" 2>/dev/null)"; then
      # The review after the block is spent on this push: the next commit asks again.
      case $(cat "$last" 2>/dev/null) in "$head"*) rm -f "$last" ;; esac
      return 0
    fi
    asked_again=1
    [ -e "$top/.claude/verify.sh" ] || no_verify=1
    return 1
  fi

  # A block at another commit: the commits the review loop's fixes add on top of the
  # blocked HEAD go through once, and only when this session's transcript shows the review loop
  # ran after the block; the record then moves to this HEAD, so the next commit asks again.
  # A blocked HEAD that a remote-tracking ref already has was pushed some other way (another push
  # word, a terminal), so its block is over.
  followed=0
  # No grace while another branch's commits are sent: the review loop did not read them.
  if [ -z "$others" ] && [ -e "$last" ]; then
    blocked_record=$(cat "$last" 2>/dev/null)
    blocked_head=${blocked_record%% *} record=''
    case $blocked_record in *' '*) record=${blocked_record#* } ;; esac
    if [ -n "$blocked_head" ] && [ "$blocked_head" != "$head" ] &&
      git -C "$dir" merge-base --is-ancestor "$blocked_head" "$head" 2>/dev/null &&
      [ -z "$(git -C "$dir" for-each-ref --count=1 --contains "$blocked_head" refs/remotes/ 2>/dev/null)" ]; then
      if reviewed_since "$record" strict; then
        { printf '%s' "$record" >"$marker" && rm -f "$last"; } 2>/dev/null
        return 0
      fi
      followed=1
    fi
  fi

  lines=''
  if [ -n "$transcript" ] && [ -r "$transcript" ]; then
    lines="$(wc -l <"$transcript" 2>/dev/null | tr -d '[:space:]') $transcript"
  fi
  if ! { mkdir -p "$state_dir" && printf '%s' "$lines" >"$marker"; } 2>/dev/null; then
    echo "code-guard: cannot write $state_dir, so the pre-push review request is skipped." >&2
    return 0
  fi
  printf '%s %s' "$head" "$lines" >"$last" 2>/dev/null
  find "$state_dir" -type f -mtime +30 -delete 2>/dev/null
  [ -e "$top/.claude/verify.sh" ] || no_verify=1
  # Commits on top of a block that the review loop has not followed: the block goes on.
  if [ "$followed" = 1 ]; then asked_again=1; else first_ask=1; fi
  return 1
}

# The -C directories of the git command that runs `push` in one command segment, one per line, in order.
# The words are split like the shell does (quotes removed), and git's own options are skipped, so a
# directory name that holds spaces or the word push is read as one word.
git_c_dirs() {
  printf '%s' "$1" | awk '
    function flush() { if (w != "" || have) tok[++n] = w; w = ""; have = 0 }
    {
      s = $0; q = ""; w = ""; have = 0; n = 0
      for (i = 1; i <= length(s); i++) {
        c = substr(s, i, 1)
        if (q != "") { if (c == q) q = ""; else w = w c; continue }
        if (c == "\047" || c == "\"") { q = c; have = 1; continue }
        if (c == " " || c == "\t") { flush(); continue }
        w = w c
      }
      flush()
      out = ""
      for (i = 1; i <= n; i++) {
        if (tok[i] !~ /(^|\/)git$/) continue
        d = ""; j = i + 1
        while (j <= n) {
          if (tok[j] == "-C") { d = d tok[j + 1] "\n"; j += 2 }
          else if (tok[j] == "-c") j += 2
          else if (tok[j] ~ /^-/) j++
          else break
        }
        if (tok[j] == "push") out = d
      }
      printf "%s", out
    }'
}

# `cd <dir>` in an earlier segment moves the directory of the later ones. A cd
# that cannot be followed (an option, a variable, a directory that does not
# exist) leaves the directory as it was; a cd inside ( ) ends with the ).
current=$cwd
saved='' close_prev=0 blocked=0
while IFS= read -r segment; do
  if [ "$close_prev" = 1 ] && [ -n "$saved" ]; then current=$saved saved=''; fi

  # Quoted strings become "Q", so `git commit -m "git push"` does not match and
  # `git -C "my dir" push` does.
  # A quoted ":branch" keeps its colon (:Q), so a deletion stays recognisable.
  masked=$(printf '%s' "$segment" | sed -E "s/\":[^\" ]+\"/:Q/g; s/':[^' ]+'/:Q/g; s/\"[^\"]*\"/Q/g; s/'[^']*'/Q/g")
  case $masked in *")"*) close_prev=1 ;; *) close_prev=0 ;; esac

  cd_dir=$(printf '%s' "$segment" | sed -nE "s/^[[:space:]]*[({]?[[:space:]]*cd[[:space:]]+(\"([^\"]*)\"|'([^']*)'|([^[:space:]]+)).*/\2\3\4/p" | head -1)
  case $cd_dir in
    '' | -* | *'$'* | *'`'*) ;;
    *)
      target=$(resolve "$current" "$cd_dir")
      if [ -d "$target" ]; then
        case $segment in *"("*) [ -n "$saved" ] || saved=$current ;; esac
        current=$target
      fi
      ;;
  esac

  printf '%s' "$masked" | grep -Eq "$push_re" || continue

  # Pushes that do not publish commits. Only the words of the push itself count.
  push_args=$(printf '%s' "$masked" | grep -oE "${push_re}.*" | head -1 | sed -E "s/^${push_re}//")
  tags_only=0 positional=0 deletions=0 exempt=0 skip_next=0
  for word in $push_args; do
    if [ "$skip_next" = 1 ]; then skip_next=0; continue; fi # the target of a redirection
    case $word in
      --dry-run | -n | --de* | -d | -[a-np-z]d | -d[a-z]) exempt=1 ;;
      --tags) tags_only=1 ;;
      *'>' | *'<') skip_next=1 ;; # a redirection (>, 2>, <) with its target as the next word
      *'>'* | *'<'*) ;; # a redirection with its target attached (>/dev/null)
      -*) ;;
      :?*) positional=$((positional + 1)) deletions=$((deletions + 1)) ;;
      *) positional=$((positional + 1)) ;;
    esac
  done
  [ "$exempt" = 1 ] && continue
  # Only ":branch" refspecs after the remote delete branches and send nothing.
  [ "$deletions" -ge 1 ] && [ "$deletions" -eq $((positional - 1)) ] && continue
  # --tags alone (or with just a remote) sends tags; with a branch it sends that too.
  [ "$tags_only" = 1 ] && [ "$positional" -le 1 ] && continue

  # The repository the push acts on: the -C options of the git command (each relative to the one before,
  # as git reads them), starting from the current directory.
  dir=$current
  while IFS= read -r c_dir; do
    [ -n "$c_dir" ] && dir=$(resolve "$dir" "$c_dir")
  done <<EOF
$(git_c_dirs "$segment")
EOF

  # The record is made from the whole segment (not the masked words, which hide what is inside quotes),
  # with its spacing collapsed (unquoted on purpose).
  # shellcheck disable=SC2086,SC2116
  others=$(other_commits "$dir" "$segment" | tr '\n' ' ')
  # shellcheck disable=SC2086,SC2116
  if ! judge "$dir" "$(echo $segment)" "$others" "$(echo $masked)"; then
    blocked=1
    [ -z "$others" ] || names_others=1
  fi
done <<EOF
$segments
EOF

# Every push on the line is recorded before this, so one retry of the line goes through.
if [ "$blocked" = 1 ]; then
  if [ "${asked_again:-0}" = 1 ]; then
    echo "Blocked again: /code-guard:review-loop has not been run since the last block." >&2
    echo "Run it on the branch, fix what it finds, then run the same git push again. To push without it, the user can push from a terminal." >&2
  fi
  if [ "${first_ask:-0}" = 1 ]; then
    cat >&2 <<'EOF'
Blocked once: this commit has not been through the review loop.
Run /code-guard:review-loop on the branch, fix what it finds, then run the same git push again.
If the loop leaves changes uncommitted, tell the user to commit them first; in this session, the same push of those commits on top of this one then goes through once.
EOF
  fi
  if [ "${names_others:-0}" = 1 ]; then
    echo "The push also sends commits of a branch that is not checked out. The review loop reads the checked-out branch: switch to that branch first and run the same git push there; it asks for the review on that branch." >&2
  fi
  if [ "${no_verify:-0}" = 1 ]; then
    echo "There is no .claude/verify.sh, so nothing is verified. Create it with /code-guard:setup-verify." >&2
  fi
  exit 2
fi
exit 0
