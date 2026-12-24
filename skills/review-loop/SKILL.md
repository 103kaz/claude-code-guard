---
name: review-loop
description: Review and fix the current branch's diff before a push or pull request - verify, review, fix, repeat until a lap finds nothing or needs only minor fixes. Use when asked to review-loop, or before opening a pull request.
---

# review-loop

Run the develop loop over the current branch: verify, review the diff, fix, and repeat until a lap finds nothing or its fixes are all minor. The scope is the diff only, not the whole codebase. If the user passes a range as an argument (for example `abc123..HEAD`), the scope is that range only, from the first lap. This skill does not push or open a pull request; those stay with the user.

## Verification

Run `.claude/verify.sh` through the plugin, not directly: `bash "${CLAUDE_PLUGIN_ROOT}/scripts/verify-loop.sh" run`. It runs the script only while the user has approved its content, so it does not skip the approval. Exit 0: it passed. Exit 1: it failed; the output is shown, so fix that first. Exit 3: it was not run, and stderr says why. Missing: point to `/code-guard:setup-verify`. Not approved: give the user the command it prints to approve the script in a terminal (do not run it yourself). Then go on without verification and say so in the report.

## Steps

1. On the first lap, if a range was passed, check it first (see step 2), before verifying anything: if it does not resolve or has no diff, report that and stop, without verifying and without fixing anything. Then verify (see above). If it fails, fix that first.
2. Decide the diff. Later laps: only what you changed in the previous lap. First lap, by whether a range was passed as an argument:
   - No range: the branch against its base (`git diff origin/HEAD...HEAD`, plus `git diff HEAD` for uncommitted changes, plus the untracked files from `git status --short --untracked-files=all`, which you read directly). If `origin/HEAD` is not set, try `origin/main` or `origin/master`; if neither exists, ask the user for the base. If the diff is empty (for example you are on the base branch itself), report that there is nothing to review and stop. If uncommitted changes look unrelated to the branch's work, do not fix them; mention them in the report.
   - A range (for example `abc123..HEAD`): review only `git diff <range>`, even if the whole branch is larger. Do not add uncommitted changes or untracked files to the diff; if there are any, say in the report that they are outside the range. First check that both ends resolve (`git rev-parse --verify <end>^{commit}` for each end); if one does not (a commit that does not exist, a malformed range), report which one and stop, without falling back to the whole branch. If the range has no diff, report that there is nothing to review in it and stop.
   Below, "the diff" means the diff decided here: the range when one was passed, otherwise the branch.
3. Review the diff.
   - If it changes code, use the `code-review` skill at medium effort. If that skill is not available, read the diff yourself for bugs: wrong results, missing error paths, and callers the change breaks.
   - If it changes only documentation (`.md` and similar), use `/code-guard:doc-code-consistency` on the diff instead.
4. Fix the findings. Do not commit; leave that to the user. A finding you decide not to fix gets a one-line reason. If the lap found nothing to fix, go on to step 5. Otherwise, by the lap's fixes taken together:
   - Minor: verify only, do not review the fixes again, and go on to step 5. If the verification fails, fix that and verify again; that fix counts as part of the lap, so decide again whether the lap is still minor.
   - Not minor: go back to step 1.
   The fixes are minor only when all of these hold; if in doubt, they are not:
   - They are about 10 changed lines or fewer in total.
   - They do not change what the code does at run time (comments, wording, names, formatting, removing unused code), or each stays in one place and does not affect its callers.
   - They touch none of the risky areas: decision logic (guards, parsers, regular expressions), deleting or overwriting data, authentication or secrets, writes to an external service.
   If three laps in a row still turn up findings (a `verify.sh` failure counts), stop and report what remains instead of going on.
5. If the diff changed code that the documentation describes, run `/code-guard:doc-code-consistency` on the diff once at the end and fix what it finds. When a range was passed, that skill reads the working tree, not the end of the range: say so in the report, and report a mismatch caused by a change outside the range separately, without fixing it.
6. Decide whether an independent review is worth running. It costs a subagent, so it is not the default. This is the only place that decides it: an adversarial review that the user's instructions ask for before a push or pull request is this one, so do not ask for it or run it a second time.
   - If the user said whether to run it on this diff, in this conversation or in their instructions (`CLAUDE.md`, for example), follow that, whatever the diff touches. What they said in the conversation comes first. Instructions that only say to ask are followed by asking here.
   - Skip it without asking when the diff touches none of the risky areas listed in step 4, whatever its size, or changes only documentation. If in doubt whether it touches one, it does.
   - Skip it without asking when one that covered all of this diff already ran on this branch, as far as this conversation shows, and what changed since then is only the fixes of its findings or touches no risky area.
   - Otherwise ask once (AskUserQuestion) whether to run it. Put "Run it (Recommended)" first, with a one-line reason (which risky area, size).
   - When you skip it, say so in the report, in one line, with the reason.
   - If the answer is yes, start a subagent that sees only the diff, not how it was built. If the user's instructions name a skill for this review (an adversarial review, for example), have the subagent follow that skill, with an agent type that can load it. Otherwise use a read-only agent type if one exists (for example `Explore`), and have it look for the inputs, states and orderings that break the change, and report each with file:line evidence; if `.claude/review/checklist.md` exists, have it check against that too. In both cases tell it not to edit files. Fix what it finds, then treat those fixes as in step 4: verify only if they are minor, otherwise run steps 1 and 3 on those fixes only. If subagents are not available, skip this step and say so in the report.
7. When the loop is finished, look at `git status --short --untracked-files=all` and `git diff HEAD --stat` once more: everything there has to be what you reviewed or your own fixes. If so, run `bash "${CLAUDE_PLUGIN_ROOT}/scripts/record-review.sh" done` as a command on its own, after the last fix. It prints nothing. The pre-push hook then lets one commit of exactly this content (every change in the working tree) be pushed without asking for the review again. Do not change files after it. Do not run it when the loop stopped early (three laps with findings, nothing reviewed), or when something in the working tree was not reviewed (someone else edited a file during the loop, or a range was passed and there are uncommitted changes or untracked files outside it).
8. Report in a few lines. The first line is the verification status, in one of these forms: "Verification: done" (`.claude/verify.sh` passed), "Verification: not done (no .claude/verify.sh; create it with /code-guard:setup-verify)", or "Verification: not done (verify.sh is not approved; the user approves it with the command above)". Then, when a range was passed, a line naming it. Then "Result: no findings" (the last lap found nothing), "Result: findings fixed" (the last lap ended with minor fixes), or "Result: findings kept" with each finding and its reason. Then how many laps it took, whether the review of the last fixes was skipped as minor (one line, with the reason), and whether an independent review ran (or why it was skipped).

Keep each lap quiet: read the diff, not the repository, and do not repeat the findings of an earlier lap.
