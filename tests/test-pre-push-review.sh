#!/usr/bin/env bash
# Tests for pre-push-review.sh. Usage: bash tests/test-pre-push-review.sh
set -u
hook=$(cd "$(dirname "$0")" && pwd)/../scripts/pre-push-review.sh
work=$(mktemp -d "${TMPDIR:-/tmp}/pre-push-review.XXXXXX") || exit 1
trap 'rm -rf "$work"' EXIT
export CLAUDE_PLUGIN_DATA=$work/data
repo=$work/my\ repo
git init -q "$repo"
# Each commit changes a file: a commit with the content of a reviewed one is let through.
commit() {
  printf '%s\n' "$1" >>"$repo/content"
  git -C "$repo" add content
  git -C "$repo" -c user.name=t -c user.email=t@t commit -q -m "$1"
}
commit a

fail=0
# A PATH without jq, to test the fallback that parses the JSON by hand.
mkdir "$work/nojq-bin"
for tool in bash git sed grep cat cut find shasum head mkdir awk wc tail tr sort mktemp cp rm xargs ls; do
  ln -s "$(command -v "$tool")" "$work/nojq-bin/$tool"
done
# check <expected exit> <cwd> <command>; set NOJQ=1 to run the hook without jq
check() {
  local out got input
  input=$(jq -n --arg cwd "$2" --arg c "$3" --arg t "${TRANSCRIPT:-}" '{cwd:$cwd,tool_input:{command:$c}} + (if $t == "" then {} else {transcript_path:$t} end)')
  if [ "${NOJQ:-}" = 1 ]; then
    out=$(printf '%s' "$input" | PATH="$work/nojq-bin" bash "$hook" 2>/dev/null)
  else
    out=$(printf '%s' "$input" | "$hook" 2>/dev/null)
  fi
  got=$?
  if [ "$got" = "$1" ]; then echo "ok   ${NOJQ:+(no jq) }$3"; else echo "FAIL ${NOJQ:+(no jq) }$3 (expected $1, got $got) $out"; fail=1; fi
}
new_head() { commit "$1"; }

check 0 "$repo" 'ls -la'
check 0 "$repo" "git commit -m 'note git push hook'"
check 0 "$repo" 'grep "git push" f'
check 0 "$repo" 'git push --dry-run origin x'
check 0 "$repo" 'git push --delete origin x'
check 0 "$repo" 'git push origin :x'
check 0 "$repo" 'git push origin :x :y'
check 0 "$repo" "git push origin ':x'"
check 0 "$repo" 'git push --del origin x'
check 0 "$repo" 'git push -ud origin x'
check 2 "$repo" 'git push origin :x x'
check 2 "$repo" 'git push -od origin x'
check 0 "$repo" 'git push --tags'
check 2 "$repo" 'git push origin x'
check 0 "$repo" 'git push origin x'
new_head b
check 2 "$work" "git -C \"$repo\" push"
check 0 "$work" "git -C \"$repo\" push"
new_head c
check 2 "$work" "cd \"$repo\" && git push"
new_head d
check 2 "$repo" 'git push'
check 0 "$work" 'git push'
new_head e
CLAUDE_PLUGIN_DATA=/proc/nope/x check 0 "$repo" 'git push'
# Without CLAUDE_PLUGIN_DATA the record goes under CLAUDE_CONFIG_DIR.
new_head cfg
CLAUDE_PLUGIN_DATA='' CLAUDE_CONFIG_DIR=$work/config check 2 "$repo" 'git push'
if [ -n "$(ls "$work/config/plugins/data/code-guard/pre-push" 2>/dev/null)" ]; then echo "ok   record under CLAUDE_CONFIG_DIR"; else echo "FAIL record under CLAUDE_CONFIG_DIR"; fail=1; fi

# The exemptions look only at the push's own words.
check 0 "$repo" 'git push -d origin x'
check 0 "$repo" 'git push origin --tags'
check 2 "$repo" 'git push origin x && ls -d .'
new_head f
check 2 "$repo" 'git push origin main --tags'
new_head g
check 2 "$repo" 'git push -u origin x; echo -n done'

# Every push on the line is judged, not only the first.
new_head j
check 2 "$repo" 'git push --dry-run origin x; git push origin x'
new_head k
check 2 "$repo" 'git push origin --tags; git push origin x'
# A quoted separator does not start a new command.
new_head l
check 0 "$repo" 'git commit -m "a; git push origin x"'
check 0 "$repo" "echo 'x | git push'"
# A lone review thread reply only posts its body, so a line of it that names a push is not one.
check 0 "$repo" "gh api repos/o/r/pulls/1/comments/2/replies -f body='done.
git push is blocked'"
check 2 "$repo" "gh api repos/o/r/pulls/1/comments/2/replies -f body='x'; git push origin x"

# The same commit pushed in another way asks again; the same way goes through.
new_head m
check 2 "$repo" 'git push origin x'
check 2 "$repo" 'git push origin y'
check 0 "$repo" 'git push origin y'
check 0 "$repo" 'git push origin x'

# A cd that cannot be followed does not move the directory of the push.
new_head p
check 2 "$repo" '(cd /nonexist; true); git push origin x'
new_head q
check 2 "$repo" 'cd -P /nonexist && git push origin x'
new_head r
# shellcheck disable=SC2016 # the variable is for the hook to see, not for this shell
check 2 "$repo" 'cd "$NOWHERE" && git push origin x'

# Several pushes on one line: one retry of the line goes through.
new_head s
check 2 "$repo" 'git push origin a; git push origin b'
check 0 "$repo" 'git push origin a; git push origin b'

# Words inside quotes tell two pushes apart.
new_head t
check 2 "$repo" 'git push origin "a b"'
check 2 "$repo" 'git push origin "c d"'
check 0 "$repo" 'git push origin "c d"'

# Spacing and a line continuation do not change which push it is.
new_head u
check 2 "$repo" 'git push origin x'
check 0 "$repo" 'git  push   origin x'
new_head n
check 2 "$repo" 'git push origin x'
check 0 "$repo" 'git  push origin   x'
new_head o
check 0 "$repo" 'git push \
  --dry-run origin x'

# ~ in cd is the home directory; -C is read relative to a cd before it.
plain=$work/plain
git init -q "$plain"
git -C "$plain" -c user.name=t -c user.email=t@t commit -q --allow-empty -m a
HOME=$work check 2 "$work" 'cd ~/plain && git push origin x'
HOME=$work check 0 "$work" 'cd ~/plain && git push origin x'
git -C "$plain" -c user.name=t -c user.email=t@t commit -q --allow-empty -m b
check 2 "$work" 'cd plain && git -C . push origin x'
# The -C of another git command on the line is not the push's.
git -C "$plain" -c user.name=t -c user.email=t@t commit -q --allow-empty -m c
check 2 "$plain" "git -C \"$work\" status && git push origin x"

# Redirections are not arguments of the push; several -C and a quoted -c value are read.
new_head v
check 0 "$repo" 'git push --tags origin 2>&1'
check 2 "$work" "git -c \"a b=c\" -C \"$work\" -C \"my repo\" push origin x"

# With the transcript, the retry passes only after the review loop was run since the block.
transcript=$work/transcript.jsonl
printf '%s\n' '{"type":"user"}' '{"type":"assistant"}' >"$transcript"
new_head w
TRANSCRIPT=$transcript check 2 "$repo" 'git push origin x'
TRANSCRIPT=$transcript check 2 "$repo" 'git push origin x'
printf '%s\n' '{"name":"Bash","input":{"command":"echo \"skill\":\"code-guard:review-loop\""}}' >>"$transcript"
TRANSCRIPT=$transcript check 2 "$repo" 'git push origin x'
printf '%s\n' '{"type":"tool_use","name":"Skill","input":{"skill":"code-guard:review-loop"}}' >>"$transcript"
TRANSCRIPT=$transcript check 0 "$repo" 'git push origin x'
# A review before the block does not count; the user's slash command does.
new_head x
TRANSCRIPT=$transcript check 2 "$repo" 'git push origin x'
TRANSCRIPT=$transcript check 2 "$repo" 'git push origin x'
printf '%s\n' '{"type":"user","message":"<command-name>/code-guard:review-loop</command-name>"}' >>"$transcript"
TRANSCRIPT=$transcript check 0 "$repo" 'git push origin x'
# An unreadable transcript path falls back to "the retry goes through".
new_head y
TRANSCRIPT=$work/missing.jsonl check 2 "$repo" 'git push origin x'
TRANSCRIPT=$work/missing.jsonl check 0 "$repo" 'git push origin x'
# A transcript in an unknown format (no assistant messages) cannot be judged: the retry goes through.
new_head aa
printf '%s\n' '{"unknown":"format"}' >"$work/other.jsonl"
TRANSCRIPT=$work/other.jsonl check 2 "$repo" 'git push origin x'
TRANSCRIPT=$work/other.jsonl check 0 "$repo" 'git push origin x'
# The retry is judged on the transcript it comes from: another session's is read from its start.
new_head ab
printf '%s\n' '{"type":"user"}' '{"type":"assistant"}' '{"type":"user"}' '{"type":"assistant"}' '{"type":"user"}' >"$transcript"
TRANSCRIPT=$transcript check 2 "$repo" 'git push origin x'
printf '%s\n' '{"type":"assistant"}' >"$work/b.jsonl"
TRANSCRIPT=$work/b.jsonl check 2 "$repo" 'git push origin x'
printf '%s\n' '{"type":"assistant"}' '{"type":"tool_use","name":"Skill","input":{"skill":"code-guard:review-loop"}}' >"$work/b.jsonl"
TRANSCRIPT=$work/b.jsonl check 0 "$repo" 'git push origin x'

# The text of a command, or of a file Claude read, is not the review loop.
new_head ac
printf '%s\n' '{"type":"user"}' '{"type":"assistant"}' >"$transcript"
TRANSCRIPT=$transcript check 2 "$repo" 'git push origin x'
printf '%s\n' '{"type":"assistant","message":"git push origin x # <command-name>/code-guard:review-loop"}' >>"$transcript"
TRANSCRIPT=$transcript check 2 "$repo" 'git push origin x'
printf '%s\n' '{"type":"user","tool_use_id":"t1","content":"<command-name>/code-guard:review-loop</command-name>"}' >>"$transcript"
TRANSCRIPT=$transcript check 2 "$repo" 'git push origin x'
printf '%s\n' '{"type":"tool_use","name":"Skill","input":{"skill":"review-loop"}}' >>"$transcript"
TRANSCRIPT=$transcript check 0 "$repo" 'git push origin x'

# Commits on top of the blocked HEAD (the review loop's fixes) go through once after the review;
# the commit after that asks again.
review() { printf '%s\n' '{"type":"tool_use","name":"Skill","input":{"skill":"code-guard:review-loop"}}' >>"$transcript"; }
new_head ba
printf '%s\n' '{"type":"user"}' '{"type":"assistant"}' >"$transcript"
TRANSCRIPT=$transcript check 2 "$repo" 'git push origin x'
review
new_head bb
new_head bc
TRANSCRIPT=$transcript check 0 "$repo" 'git push origin x'
TRANSCRIPT=$transcript check 0 "$repo" 'git push origin x'
new_head bd
TRANSCRIPT=$transcript check 2 "$repo" 'git push origin x'
# Without the review after the block, the new commit is blocked.
new_head be
TRANSCRIPT=$transcript check 2 "$repo" 'git push origin x'
TRANSCRIPT=$transcript check 2 "$repo" 'git push origin x'
# A review spent on the retry of the blocked HEAD does not cover the next commit.
new_head bf
TRANSCRIPT=$transcript check 2 "$repo" 'git push origin x'
review
TRANSCRIPT=$transcript check 0 "$repo" 'git push origin x'
new_head bg
TRANSCRIPT=$transcript check 2 "$repo" 'git push origin x'
# A HEAD that does not descend from the blocked one (amend, rebase) is blocked.
review
git -C "$repo" reset -q --hard HEAD~1
new_head bh
TRANSCRIPT=$transcript check 2 "$repo" 'git push origin x'
# Another push of the descendant (other branch, other options) is not covered.
new_head bi
TRANSCRIPT=$transcript check 2 "$repo" 'git push origin x'
review
new_head bj
TRANSCRIPT=$transcript check 2 "$repo" 'git push origin y'
# Without a transcript the review cannot be seen, so the descendant is blocked.
new_head bk
check 2 "$repo" 'git push origin z'
new_head bl
check 2 "$repo" 'git push origin z'
# The review must be in the session that was blocked; another session's does not count.
new_head bm
TRANSCRIPT=$transcript check 2 "$repo" 'git push origin v'
printf '%s\n' '{"type":"assistant"}' '{"type":"tool_use","name":"Skill","input":{"skill":"code-guard:review-loop"}}' >"$work/c.jsonl"
new_head bn
TRANSCRIPT=$work/c.jsonl check 2 "$repo" 'git push origin v'
# Without jq the same holds.
new_head bo
NOJQ=1 TRANSCRIPT=$transcript check 2 "$repo" 'git push origin w'
review
new_head bp
NOJQ=1 TRANSCRIPT=$transcript check 0 "$repo" 'git push origin w'
# Several pushes on one line: each follows its own block.
new_head bq
TRANSCRIPT=$transcript check 2 "$repo" 'git push origin a1; git push origin b1'
review
new_head br
TRANSCRIPT=$transcript check 0 "$repo" 'git push origin a1; git push origin b1'

# A bare `git push` on another branch does not follow the block of this one.
branched=$work/branched
git init -q "$branched"
bcommit() { git -C "$branched" -c user.name=t -c user.email=t@t commit -q --allow-empty -m "$1"; }
bcommit a
TRANSCRIPT=$transcript check 2 "$branched" 'git push'
review
git -C "$branched" switch -q -c other
bcommit b
TRANSCRIPT=$transcript check 2 "$branched" 'git push'
# A blocked HEAD that upstream already has (pushed from a terminal) ends its block.
git init -q --bare "$work/remote.git"
git -C "$branched" remote add origin "$work/remote.git"
bcommit c
TRANSCRIPT=$transcript check 2 "$branched" 'git push'
review
git -C "$branched" push -q -u origin other 2>/dev/null
bcommit d
TRANSCRIPT=$transcript check 2 "$branched" 'git push'
# So does one pushed in another way, with no upstream set.
bcommit e
TRANSCRIPT=$transcript check 2 "$branched" 'git push origin y'
review
TRANSCRIPT=$transcript check 2 "$branched" 'git push origin HEAD:y'
review
TRANSCRIPT=$transcript check 0 "$branched" 'git push origin HEAD:y'
git -C "$branched" push -q origin HEAD:y 2>/dev/null
bcommit f
TRANSCRIPT=$transcript check 2 "$branched" 'git push origin y'

# The target of a redirection is not an argument of the push.
new_head ad
check 0 "$repo" 'git push --tags origin > out.log'

# A directory named with spaces or the word push is one word of -C.
spaced=$work/my\ push\ dir
git init -q "$spaced"
git -C "$spaced" -c user.name=t -c user.email=t@t commit -q --allow-empty -m a
check 2 "$work" "git -C \"$spaced\" push origin x"
named=$work/push
git init -q "$named"
git -C "$named" -c user.name=t -c user.email=t@t commit -q --allow-empty -m a
check 2 "$work" 'git -C push push origin x'

# The transcript path is read without jq too.
new_head z
printf '%s\n' '{"type":"user"}' '{"type":"assistant"}' >"$transcript"
NOJQ=1 TRANSCRIPT=$transcript check 2 "$repo" 'git push origin x'
NOJQ=1 TRANSCRIPT=$transcript check 2 "$repo" 'git push origin x'
printf '%s\n' '{"type":"tool_use","name":"Skill","input":{"skill":"code-guard:review-loop"}}' >>"$transcript"
NOJQ=1 TRANSCRIPT=$transcript check 0 "$repo" 'git push origin x'

# The option pre_push_review turns the hook off (false, 0, no, off, any case); on or unset it asks.
new_head pr1
CLAUDE_PLUGIN_OPTION_PRE_PUSH_REVIEW=false check 0 "$repo" 'git push origin x'
CLAUDE_PLUGIN_OPTION_PRE_PUSH_REVIEW=OFF check 0 "$repo" 'git push origin x'
CLAUDE_PLUGIN_OPTION_PRE_PUSH_REVIEW=0 check 0 "$repo" 'git push origin x'
CLAUDE_PLUGIN_OPTION_PRE_PUSH_REVIEW=no check 0 "$repo" 'git push origin x'
CLAUDE_PLUGIN_OPTION_PRE_PUSH_REVIEW=true check 2 "$repo" 'git push origin x'
new_head pr1b
CLAUDE_PLUGIN_OPTION_PRE_PUSH_REVIEW=garbage check 2 "$repo" 'git push origin x'
new_head pr2
CLAUDE_PLUGIN_OPTION_PRE_PUSH_REVIEW='' check 2 "$repo" 'git push origin x'

# Without jq the hook still reads the command out of the JSON.
new_head h
NOJQ=1 check 2 "$repo" 'git push origin x'
NOJQ=1 check 0 "$repo" 'git push origin x'
new_head i
NOJQ=1 check 2 "$work" "git -C \"$repo\" push"
NOJQ=1 check 0 "$repo" "git commit -m 'note git push hook'"

# The block's message says when .claude/verify.sh is missing, and says nothing about it when it exists.
block_text() { jq -n --arg cwd "$repo" --arg c 'git push origin v' '{cwd:$cwd,tool_input:{command:$c}}' | { "$hook" >/dev/null; } 2>&1; }
new_head v1
if block_text | grep -q 'no .claude/verify.sh'; then echo "ok   missing verify.sh is mentioned"; else echo "FAIL missing verify.sh is mentioned"; fail=1; fi
mkdir -p "$repo/.claude" && : >"$repo/.claude/verify.sh"
new_head v2
if block_text | grep -q 'verify.sh'; then echo "FAIL verify.sh present, message mentions it"; fail=1; else echo "ok   present verify.sh adds nothing"; fi

# The text of a heredoc is not a command: a script or a note that mentions `git push` is not a push.
new_head h1
check 0 "$repo" $'python3 - <<\'E\'\nprint("git push origin x")\nE'
check 0 "$repo" $'cat <<EOF\ngit push origin x\nEOF'
check 0 "$repo" $'cat <<-EOF\n\tgit push\n\tEOF'
check 0 "$repo" $'cat > notes.md <<"EOT"\n$ git push\nEOT\necho done'
check 0 "$repo" $'cat <<A <<B\ngit push\nA\ngit push\nB'
# A push after the heredoc is still judged (and an unterminated heredoc hides the rest, like the shell reads it)
check 2 "$repo" $'cat <<EOF\ngit push\nEOF\ngit push origin h2'
check 2 "$repo" $'echo a <<<x; git push origin h3'
# A << inside quotes is not a heredoc: the push on the next line is still judged
check 2 "$repo" $'git commit -m "mention <<EOF here"\ngit push origin h4'
check 2 "$repo" $'echo \'<<EOF\'\ngit push origin h5'
# << in shell arithmetic is a shift, not a heredoc
check 2 "$repo" $'n=3; echo $((1<<n))\ngit push origin h6'
check 2 "$repo" $'(( x = 1<<n ))\ngit push origin h7'
# A string that spans lines: a << on its inner line is still inside the string
check 2 "$repo" $'echo "\n<<X\n"; git push origin h8'

# The record lives under $CLAUDE_PLUGIN_DATA/pre-push; the 30-day cleanup must not touch the verify loop's records next to it.
mkdir -p "$work/data/verify"
: >"$work/data/verify/old.count"
touch -t 202001010000 "$work/data/verify/old.count"
new_head w1
check 2 "$repo" 'git push origin w'
if [ -e "$work/data/verify/old.count" ]; then echo "ok   cleanup leaves the verify loop's records"; else echo "FAIL cleanup deleted a verify record"; fail=1; fi
if [ -n "$(ls "$work/data/pre-push" 2>/dev/null)" ]; then echo "ok   record under CLAUDE_PLUGIN_DATA/pre-push"; else echo "FAIL record not under pre-push"; fail=1; fi
# The block message names this plugin's skills only.
if block_text | grep -q 'code-loops'; then echo "FAIL message mentions code-loops"; fail=1; else echo "ok   message has no code-loops"; fi

# A push of another branch than the checked-out one is judged although upstream already has HEAD.
others=$work/others
git init -q -b main "$others"
ocommit() { git -C "$others" -c user.name=t -c user.email=t@t commit -q --allow-empty -m "$1"; }
ocommit a
git init -q --bare "$work/others.git"
git -C "$others" remote add origin "$work/others.git"
git -C "$others" push -q -u origin main 2>/dev/null
git -C "$others" branch pushed
git -C "$others" switch -q -c feat
ocommit b
git -C "$others" switch -q main
check 0 "$others" 'git push'
check 0 "$others" 'git push origin pushed'
check 2 "$others" 'git push origin feat'
check 0 "$others" 'git push origin feat'
check 2 "$others" 'git push origin "feat:other"'
check 2 "$others" 'git push origin +refs/heads/feat'
check 2 "$others" 'git push --all origin'
check 0 "$others" 'git push --all origin'
# A new commit on that branch asks again although HEAD did not move.
git -C "$others" switch -q feat
ocommit c
git -C "$others" switch -q main
check 2 "$others" 'git push origin feat'
check 2 "$others" 'git push --all origin'
# A closing paren or backtick is not part of the ref; the same holds without jq.
check 2 "$others" '(git push origin feat)'
# shellcheck disable=SC2016 # the backticks are for the hook to see
check 2 "$others" 'echo `git push -q origin feat`'
NOJQ=1 check 2 "$others" 'git push -v origin feat'
# A redirection attached to the ref is not part of it; comments, option values and redirection targets are not refs.
check 2 "$others" 'git push origin feat>/dev/null'
check 0 "$others" 'git push origin main # later feat'
check 0 "$others" 'git push origin main -o "note about feat"'
check 0 "$others" 'git push origin main > feat'
check 2 "$others" 'git push "origin" feat "--no-progress"'
# The grace for fix commits does not cover another branch's commits that came after the block.
ocommit m1
printf '%s\n' '{"type":"user"}' '{"type":"assistant"}' >"$transcript"
TRANSCRIPT=$transcript check 2 "$others" 'git push --mirror origin2'
review
ocommit m2
git -C "$others" switch -q -c late
ocommit l1
git -C "$others" switch -q main
TRANSCRIPT=$transcript check 2 "$others" 'git push --mirror origin2'
# Digits at the end of a branch name are not the file descriptor of a redirection.
git -C "$others" push -q origin main 2>/dev/null
git -C "$others" branch v2 late
check 2 "$others" 'git push origin v2>/dev/null'
# A lone : (or +:) sends every branch that the remote has too; a branch only here is not sent.
matching=$work/matching
git init -q -b main "$matching"
mcommit() { git -C "$matching" -c user.name=t -c user.email=t@t commit -q --allow-empty -m "$1"; }
mcommit a
git init -q --bare "$work/matching.git"
git -C "$matching" remote add origin "$work/matching.git"
git -C "$matching" push -q -u origin main 2>/dev/null
git -C "$matching" switch -q -c localonly
mcommit b
git -C "$matching" switch -q main
check 0 "$matching" 'git push origin :'
git -C "$matching" switch -q -c feat main
git -C "$matching" push -q origin feat 2>/dev/null
mcommit c
git -C "$matching" switch -q main
check 2 "$matching" 'git push origin :'
check 2 "$matching" 'git push origin +:'
# The word after an option that takes a value is that value, not a ref.
check 0 "$matching" 'git push origin main -o feat'
check 0 "$matching" 'git push origin main -o "feat"'
check 0 "$matching" 'git push origin main -qo feat'
check 0 "$matching" 'git push origin main --push-option feat'
check 0 "$matching" 'git push --repo feat main'
check 2 "$matching" 'git push -o "a b" feat'
check 2 "$matching" 'git push origin -o "" feat'
check 2 "$matching" "git push origin -o '' feat"
check 2 "$matching" 'git push -ofoo feat'
check 2 "$matching" 'git push --push-option=x feat'
# A quoted # starts a branch name, not a comment.
git -C "$matching" branch '#hash' localonly
check 2 "$matching" "git push origin '#hash'"
check 2 "$matching" 'git push origin "#hash:other"'
check 0 "$matching" "git push origin main # '#hash'"
check 0 "$matching" 'git push origin main -o "#hash"'
# A review loop called before the first push records the HEAD: that commit goes through at once.
record=$(dirname "$hook")/record-review.sh
# review <cwd> <skill>: what the PostToolUse hook gets after a Skill call.
review() {
  local input
  input=$(jq -n --arg cwd "$1" --arg s "$2" '{cwd:$cwd,tool_name:"Skill",tool_input:{skill:$s}}')
  if [ "${NOJQ:-}" = 1 ]; then
    printf '%s' "$input" | PATH="$work/nojq-bin" bash "$record"
  else
    printf '%s' "$input" | bash "$record"
  fi
}
new_head rv1
review "$repo" code-guard:review-loop
check 0 "$repo" 'git push origin HEAD'
check 0 "$repo" 'git push -u origin HEAD 2>&1'
new_head rv2
check 2 "$repo" 'git push origin x'
new_head rv3
review "$repo" review-loop
check 0 "$work" "git -C \"$repo\" push"
# Another skill records nothing, nor does a call outside a repository.
new_head rv4
review "$repo" code-review
review "$work" code-guard:review-loop
check 2 "$repo" 'git push origin HEAD'
new_head rv5
NOJQ=1 review "$repo" code-guard:review-loop
NOJQ=1 check 0 "$repo" 'git push origin HEAD'
# The record is for one repository and one HEAD, and does not cover another branch's commits.
reviewed=$work/reviewed
git init -q -b main "$reviewed"
rcommit() {
  printf '%s\n' "$1" >>"$reviewed/content"
  git -C "$reviewed" add content
  git -C "$reviewed" -c user.name=t -c user.email=t@t commit -q -m "$1"
}
rcommit a
git -C "$reviewed" switch -q -c other
rcommit b
git -C "$reviewed" switch -q -c feat main
rcommit c
review "$reviewed" code-guard:review-loop
check 2 "$reviewed" 'git push origin feat other'
check 0 "$reviewed" 'git push origin feat'
git -C "$reviewed" switch -q other
check 2 "$reviewed" 'git push origin other'
# The record lets only a plain push through: nothing on the line may move HEAD or name other commits first.
git -C "$reviewed" switch -q feat
check 0 "$reviewed" 'git push'
check 0 "$reviewed" 'git push -u origin feat'
check 0 "$work" "cd \"$reviewed\" && git push origin feat"
check 2 "$reviewed" 'git commit -am wip && git push -v origin feat'
# Only words that the shell reads as the hook does. Each case has its own push words, so none is a retry.
check 2 "$reviewed" "cd \"$plain\"'' && git push -q -u origin feat"
check 2 "$reviewed" 'cd ~nobody && git push -v -u origin feat'
check 2 "$reviewed" "cd $work/plai[n] && git push -q -v origin feat"
check 2 "$reviewed" 'cd "~/plain" && git push --progress -q origin feat'
check 2 "$reviewed" $'git push "x\ny" HEAD:other'
check 2 "$reviewed" "cd \"$reviewed\"; git push --progress -v origin feat"
check 2 "$reviewed" 'git push>&1origin other'
check 2 "$reviewed" $'git push -u -v orig\\\nfeat'
check 2 "$reviewed" 'git push "--follow-tags"'
check 0 "$work" "cd '$reviewed' && git push -u origin HEAD"
check 0 "$work" "cd $reviewed &&"$'\n'"git push -q origin HEAD 2>&1"
check 0 "$reviewed" $'git push -v origin HEAD\ngit push --progress origin HEAD;'
# A cd in the background leaves the shell where it was, so the push is not from the recorded repository.
check 2 "$work" "cd \"$reviewed\" & git push origin feat"
check 0 "$work" "cd \"$reviewed\" && git push origin feat 2>&1"
check 2 "$work" "cd \"$reviewed\" &2>&1& git push -q origin feat"
check 2 "$reviewed" 'git push "x\"" HEAD; git switch other; git push "y\"" HEAD'
# A double quote inside single quotes must not hide what follows it from the check.
check 2 "$reviewed" "git push 'o\"' HEAD; git switch other; git push 'o\"' HEAD"
check 2 "$reviewed" 'git merge other; git push origin feat --progress'
check 2 "$reviewed" 'git switch other; git push'
# shellcheck disable=SC2016 # the variable is for the hook to see, not for this shell
check 2 "$reviewed" 'git push origin $b'
check 2 "$reviewed" 'git push --al origin'
check 2 "$reviewed" 'git push origin "other"'
check 2 "$reviewed" 'git -c push.default=matching push'
git -C "$reviewed" config push.default matching
check 2 "$reviewed" 'git push origin'
git -C "$reviewed" config --unset push.default
git -C "$reviewed" config remote.origin.push refs/heads/other
check 2 "$reviewed" 'git push --quiet origin'
git -C "$reviewed" config --unset remote.origin.push
# A record that lets a blocked push through also ends that block: a later commit asks again.
printf '%s\n' '{"type":"user"}' '{"type":"assistant"}' >"$transcript"
rcommit d
TRANSCRIPT=$transcript check 2 "$reviewed" 'git push origin feat'
printf '%s\n' '{"type":"tool_use","name":"Skill","input":{"skill":"code-guard:review-loop"}}' >>"$transcript"
review "$reviewed" code-guard:review-loop
TRANSCRIPT=$transcript check 0 "$reviewed" 'git push origin feat'
rcommit e
TRANSCRIPT=$transcript check 2 "$reviewed" 'git push origin feat'

# The content that was reviewed goes through once it is committed as it is.
content=$work/con\ tent
git init -q -b main "$content"
cgit() { git -C "$content" -c user.name=t -c user.email=t@t "$@"; }
printf 'a\n' >"$content/a"
cgit add . && cgit commit -q -m base
# fresh <branch>: a new branch from main with one uncommitted change to a tracked file.
fresh() {
  cgit reset -q --hard && cgit clean -qfd && cgit switch -q -c "$1" main
  printf '%s\n' "$1" >"$content/a"
}
finish='bash "/x/code guard/scripts/record-review.sh" done'

# loop: a review loop from its call to its end, with nothing changed in between.
loop() {
  review "$content" code-guard:review-loop
  check 0 "$content" "$finish"
}

fresh c1 # no findings: reviewed, committed, pushed
loop
cgit commit -q -am c1
check 0 "$content" 'git push -u origin c1'
cgit commit -q --allow-empty -m more
check 2 "$content" 'git push -u origin c1'

fresh c2 # the loop's fixes are covered by done
review "$content" code-guard:review-loop
echo fix >>"$content/a"
check 0 "$content" "$finish"
cgit commit -q -am c2
check 0 "$content" 'git push origin c2'

fresh c3 # a loop that did not end: what it was called with is not reviewed
review "$content" code-guard:review-loop
cgit commit -q -am c3
check 2 "$content" 'git push origin c3'

fresh c4 # a change after the loop
loop
echo later >>"$content/a"
cgit commit -q -am c4
check 2 "$content" 'git push origin c4'

fresh c5 # done without a call of the loop at this commit
cgit commit -q -am c5
echo x >>"$content/a"
check 0 "$content" "$finish"
cgit commit -q -am c5b
check 2 "$content" 'git push origin c5'

fresh c6 # two commits: the first may hold what the last no longer shows
loop
cp "$content/a" "$work/a.keep"
echo secret >>"$content/a"
cgit commit -q -am c6
cp "$work/a.keep" "$content/a"
cgit commit -q -am c6b
check 2 "$content" 'git push origin c6'

fresh c7 # a merge with the reviewed content
loop
tree=$(cgit stash create)^{tree}
side=$(cgit commit-tree -p main -m side 'main^{tree}')
cgit update-ref refs/heads/c7 "$(cgit commit-tree -p main -p "$side" -m merge "$tree")"
check 2 "$content" 'git push origin c7'

fresh c8 # an amend replaces the reviewed commit
cgit commit -q -am c8
echo x >>"$content/a"
loop
cgit commit -q -a --amend -m c8
check 2 "$content" 'git push origin c8'

# Untracked files: left out, committed (from a call in a subdirectory), committed in part.
# A replace ref shows other content (or another parent) than the commit that a push sends.
fresh c21
loop
tree=$(cgit stash create)^{tree}
echo unreviewed >>"$content/a"
cgit commit -q -am c21
cgit replace HEAD "$(cgit commit-tree -p main -m shown "$tree")"
check 2 "$content" 'git push origin c21'
fresh c22
loop
tree=$(cgit stash create)^{tree}
side=$(cgit commit-tree -p main -m side 'main^{tree}')
cgit update-ref refs/heads/c22 "$(cgit commit-tree -p "$side" -m c22 "$tree")"
cgit replace c22 "$(cgit commit-tree -p main -m shown "$tree")"
check 2 "$content" 'git push origin c22'

fresh c9
echo n >"$content/new"
loop
cgit commit -q -am c9
check 0 "$content" 'git push origin c9'
fresh c10
echo n >"$content/new"
mkdir "$content/sub"
echo n >"$content/sub/new 2"
review "$content/sub" code-guard:review-loop
check 0 "$content/sub" "$finish"
cgit add -A && cgit commit -q -m c10
check 0 "$content" 'git push origin c10'
fresh c11
echo n >"$content/new"
echo n >"$content/new2"
loop
cgit add new && cgit commit -q -am c11
check 2 "$content" 'git push origin c11'

fresh c12 # part of the change of a tracked file
echo x >>"$content/a"
cgit add a
echo y >>"$content/a"
loop
cgit commit -q -m c12
check 2 "$content" 'git push origin c12'

fresh c18 # the last end counts: the content of an earlier one is dropped
loop
cp "$content/a" "$work/a.keep"
echo x >>"$content/a"
loop
cp "$work/a.keep" "$content/a"
cgit commit -q -am c18
check 2 "$content" 'git push origin c18'

fresh c20 # a second loop that did not end takes the record of the first away
loop
review "$content" code-guard:review-loop
cgit commit -q -am c20
check 2 "$content" 'git push origin c20'

fresh c19 # an edit of the same size right after the index was written
loop
printf '%s\n' c91 >"$content/a"
check 0 "$content" "$finish"
cgit commit -q -am c19
check 0 "$content" 'git push origin c19'

fresh c13 # the other conditions of a plain push still hold
loop
cgit commit -q -am c13
check 2 "$content" 'git commit --allow-empty -m x && git push origin c13'
check 2 "$content" 'git push origin c13 c4'

# Only a lone done command counts. Each form is tried on a branch of its own.
i=0
while IFS= read -r form; do
  i=$((i + 1))
  fresh "form$i"
  review "$content" code-guard:review-loop
  check 0 "$content" "$form"
  cgit commit -q -am "form$i"
  check 2 "$content" "git push origin form$i"
done <<'EOF'
echo x >> a; bash /x/scripts/record-review.sh done
bash /x/scripts/record-review.sh done; echo x >> a
echo "bash /x/scripts/record-review.sh done"
bash "$X/record-review.sh" done
bash /x/scripts/record-review.sh done now
bash /x/scripts/record-review.sh
EOF

fresh c14
NOJQ=1 review "$content" code-guard:review-loop
echo fix >>"$content/a"
NOJQ=1 check 0 "$content" 'bash /x/scripts/record-review.sh done'
cgit commit -q -am c14
NOJQ=1 check 0 "$content" 'git push origin c14'

# Too many untracked files: only the content without them is recorded.
fresh c15
(cd "$content" && for n in $(seq 1001); do : >"many$n"; done)
loop
cgit add -A && cgit commit -q -m c15
check 2 "$content" 'git push origin c15'

# Recording leaves the repository alone: no object, the same index, nothing left in the temporary directory.
fresh c16
echo unignored >"$content/new"
mkdir "$work/tmp"
cgit config core.splitIndex true
cgit update-index --split-index
# What the repository can have git run: a hook file, a hook in the config (git 2.54 or later) and an fsmonitor.
for kind in file config fsmonitor; do
  printf '#!/bin/sh\n: >"%s"\n' "$work/ran-$kind" >"$work/run-$kind"
  chmod +x "$work/run-$kind"
done
cp "$work/run-file" "$content/.git/hooks/post-index-change"
cgit config hook.idx.event post-index-change
cgit config hook.idx.command "'$work/run-config'"
cgit config core.fsmonitor "$work/run-fsmonitor"
rm -f "$work"/ran-*
before=$(find "$content/.git" -type f | sort; shasum <"$content/.git/index")
mkdir "$work/tmp/code-guard-review.old" && touch -t 202001010000 "$work/tmp/code-guard-review.old"
review "$content" code-guard:review-loop
TMPDIR=$work/tmp check 0 "$content" "$finish"
after=$(find "$content/.git" -type f | sort; shasum <"$content/.git/index")
for kind in file config fsmonitor; do
  [ ! -e "$work/ran-$kind" ] || { echo "FAIL recording ran a program of the repository ($kind)"; fail=1; }
done
rm "$content/.git/hooks/post-index-change"
cgit config --remove-section hook.idx
cgit config --unset core.fsmonitor
cgit config --unset core.splitIndex
cgit update-index --no-split-index
if [ "$before" = "$after" ] && [ -z "$(ls -A "$work/tmp")" ]; then
  echo "ok   recording writes nothing to the repository"
else
  echo "FAIL recording wrote: $before -> $after"
  fail=1
fi
# Without a temporary directory the content is not recorded.
fresh c17
review "$content" code-guard:review-loop
TMPDIR=$work/none check 0 "$content" "$finish"
cgit commit -q -am c17
check 2 "$content" 'git push origin c17'
# The command itself does nothing and does not wait for input.
if bash "$record" done; then echo "ok   done exits 0"; else echo "FAIL done"; fail=1; fi
exit $fail
