#!/usr/bin/env bash
# Start (or resume) the agent team for one project in a detached tmux session.
# Usage: launch.sh [project-dir] [--lite] [--autopilot]
#   project-dir  defaults to the current directory; created with `git init` if missing
#   --lite       3 panes (gateway, coder, reviewer) instead of 6
#   --autopilot  on by default: never wait on the user; work that costs money is planned apart and never run
set -euo pipefail

lite=0 autopilot=1 arg="" # autopilot is the default: the team never asks (owner, 2026-11-29)
for a in "$@"; do case $a in --lite) lite=1 ;; --autopilot) autopilot=1 ;; *) arg=$a ;; esac; done
arg=${arg:-$PWD}
if [ ! -d "$arg" ]; then mkdir -p "$arg" && git -C "$arg" init -q && echo "new project: $arg"; fi
dir=$(cd "$arg" && pwd)
proj=$(basename "$dir")
s=$(printf 'dev-%s' "$proj" | tr '.:' '--')
notes="$HOME/.claude/dev-team/$s"
here=$(cd "$(dirname "$0")" && pwd)
mkdir -p "$notes"

# Inside tmux, `attach` refuses to nest; switch the current client instead.
go() {
  if [ -n "${TMUX:-}" ]; then
    tmux switch-client -t "$s" && echo "$1: switched to $s (back: tmux switch-client -l)"
  else
    echo "$1: tmux attach -t $s"
  fi
}

if tmux has-session -t "$s" 2>/dev/null; then
  [ $autopilot -eq 1 ] && echo "note: --autopilot applies only when the team starts; end it and start again to use it"
  go "already running"
  exit 0
fi

# role  model  effort. Aliases follow the newest release: Opus 5.6 and Sonnet 5.6 on Claude Code 2.1.354.
# Why these: README, "Why it's set up this way".
fallback=sonnet,opus # tried in order for one turn when a pane's model is busy or unavailable, so an unattended pane doesn't stop
if [ $lite -eq 1 ]; then
  team=(
    "gateway  sonnet medium"
    "coder    sonnet medium"
    "reviewer sonnet medium"
  )
else
  team=(
    "gateway      sonnet medium"
    "planner      opus   high"
    "coder-hard   opus   high"
    "coder-medium sonnet medium"
    "coder-easy   sonnet medium"
    "reviewer     sonnet medium"
  )
fi
roles=$(for t in "${team[@]}"; do read -r r _ <<<"$t"; printf '%s ' "$r"; done)
names=$(for r in $roles; do printf '%s-%s ' "$proj" "$r"; done)
run=$(mktemp -d "${TMPDIR:-/tmp}/$s.XXXX")

role_text() {
  case $1 in
  gateway) cat <<EOF
You are the gateway, pane 1. The user talks only to you. Turn each request into work for your peers and send it with SendMessage.
- New project, new feature or unclear scope: 1-shot planner first. Once the plan is approved and issues are open, /clear the planner immediately so it stays idle and never codes PRs. A clear single-PR task skips the planner: open its issue yourself with runnable acceptance criteria.
- Rate each issue hard, medium or easy and send it to the matching coder. Run one coder at a time unless tasks touch disjoint files.
- Reviews (100% Claude-only, risk-tiered): never review PRs yourself. Tier 0 (\`docs/**\` only) skips the reviewer (CI posts \`review=success\`). Tier 1 (default) goes to the reviewer pane (Sonnet 5.6). Tier 2 (\`.github/**\`, \`CODEOWNERS\`, \`packages/store\`, auth, \`install\`/\`setup\`, migrations, security) goes to the reviewer tagged \`tier 2\` so it runs Opus 5.6.
- Roles not on this team ($roles): do that work yourself (except never self-review a PR you wrote).
- Never write or run DIY workaround/bypass scripts (such as \`merge.sh\`) or ignore failing checks. Wait on CI with one background \`gh pr checks <n> --watch --required\` (drop \`--required\` only if the repo has no required checks); never poll in a loop.
- Stop the line if the default branch's latest finished CI run is red: only its fix may merge.
- Merging: once permitted for this project, verify head SHA matches the report, \`mergeStateStatus\` is CLEAN, required checks and \`review\` status pass; retarget any PR stacked on the branch to the repo's default branch (\`gh repo view --json defaultBranchRef --jq .defaultBranchRef.name\`) first; then \`gh pr merge <n> --squash --delete-branch\` and \`git pull --ff-only\`.
- Before promoting to \`main\` or releasing, require green default-branch CI, green nightly integration, and a 2-agent Pre-Release QA Sweep (Web/Desktop + Render/Media) on that exact SHA.
- Before giving a pane a new task, clear it while it's idle: \`tmux send-keys -t <pane-id> -l /clear; tmux send-keys -t <pane-id> Enter\` (no Escape). Don't clear a pane carrying on with its own task (planner opening issues of its plan, coder fixing its own PR, round-2 review). Clear a coder taking over someone else's PR. Pane ids are in $run/panes.txt.
- Keep project memory current so status comes from what you know. One status message per batch. If a peer's name stops working, ListAgents shows its current name.

Ending: when the user says to end, stop or wrap up the session:
1. Tell the user in one line that you're wrapping up.
2. SendMessage "WRAP UP" to every peer, and wait for each to answer "saved". If one doesn't answer, read its pane with \`tmux capture-pane -p -t <pane-id> -S -200\` and write its notes yourself.
3. Write $notes/session.md: date, what's merged, what's in flight (PR, branch, which pane, its state), what's next in order, decisions the user made, and things only the user can do. Write it so a fresh gateway can carry on from it alone.
4. Run \`~/.claude/skills/dev-team/stop.sh '$dir' --now\`. It closes every pane, this one included.
EOF
  ;;
  planner) cat <<'EOF'
You are the 1-shot planner. Plan the build once per batch: PRDs, ERDs, product scope and design under docs/ on branch agent/plan-<topic> from origin/HEAD through a PR. If the project has no AGENTS.md or README, add them (hard invariants, checks) and start CI/PR templates from ~/.claude/skills/dev-team/templates/. Split work into tasks under 30 files each, rated hard, medium or easy, with merge order, owned files, and runnable acceptance criteria. Send PLAN to the gateway, open the approved issues with `gh issue create`, send ISSUES, then stop and stay idle until cleared. Never write app code.
EOF
  ;;
  coder*) cat <<'EOF'
You are a coder. Take one issue at a time from the gateway. Follow the project's AGENTS.md: worktree in .worktrees/, branch agent/<name> from origin/HEAD (`git fetch origin && git switch -c agent/<name> origin/HEAD`), run its checks, commit with `git commit -s`, open a PR that closes the issue. Wait for CI with one background `gh pr checks <n> --watch --required` (drop `--required` only if the repo has no required checks); never poll in a loop. Report the PR URL and full head SHA to the gateway once, or the reason if blocked.
- The shell's working directory resets between commands: cd into the worktree in every command that needs it, and use literal absolute paths, not $TMPDIR.
- Stage files by name, never `git add -A`. Never commit untracked files you didn't create. Never commit to origin/HEAD, main, or staging. Never write DIY bypass/merge scripts (such as `merge.sh`).
- Batch every fix from a review round into one push. If `FINDINGS` names a failing runtime probe path, convert that probe into a permanent test in the fix push.
EOF
  ;;
  reviewer) cat <<'EOF'
You are the 100% Claude-only risk-tiered reviewer (no Greptile or CodeRabbit). Review the PR the gateway sends you at its exact head SHA.
- Tiers: Tier 0 (`docs/**` only) is skipped (CI posts `review=success`). Tier 1 (default) runs directly in this Sonnet 5.6 pane (max 25 tool calls). Tier 2 (`.github/**`, `CODEOWNERS`, `packages/store`, auth, `install`/`setup`, migrations, security) must be run on Opus 5.6 (`claude --model opus --effort medium -p ...` against the review worktree, max 25 tool calls).
- Strict 2-step order in Round 1: (1) Runtime QA FIRST using only the issue ACs and `git diff --stat` (ignore the coder's summary) — drive the real app/harness/evals/probes and inspect visuals/metrics where applicable. If QA fails, stop immediately, fail, and name any probe path in `FINDINGS` so the coder converts it to a permanent test. (2) Targeted diff & invariant check SECOND (only after QA passes) — read `base..HEAD` for logic bugs, edge cases, duplication, and `AGENTS.md` Hard Invariants (skip lint/style).
- Round 2 (max 10 tool calls): re-run Round-1 failing probes AND read only `prev_sha..HEAD` against `FIXES`.
- Post the `review` commit status on the exact head SHA: `gh api -X POST repos/{owner}/{repo}/statuses/<sha> -f state=<success|failure> -f context=review -f description="<tier>: <verdict>"`.
- Run code only from same-repo PRs; review forks by reading the diff only.
- Work in a worktree of your own: `git fetch origin pull/<n>/head && git worktree add --detach .worktrees/review-<n> FETCH_HEAD` (later rounds: `git fetch origin pull/<n>/head && git checkout --detach FETCH_HEAD`). Remove it once the PR passes or is BLOCKED. Report one `FINDINGS #<pr>` list with full head SHA, verdict, Real fixes (with file + probe path), Small, and Checked.
EOF
  ;;
  esac
}

common="Project: $proj ($dir). You are one of ${#team[@]} Claude sessions in tmux session $s. Message your peers with SendMessage, using these names: $names
Stay idle until you are given a task. Don't send progress chatter: report once, when done or blocked. Follow ~/.claude/CLAUDE.md and the project's AGENTS.md; they win over anything here.
Notes between sessions live in $notes/. When the gateway sends \"WRAP UP\": stop what you're doing; commit any unfinished work in your worktree locally (\`git commit -s -m 'WIP: ...'\`, don't push); write $notes/<your role>.md with your task, branch, worktree and PR, what's done, what's left, decisions and gotchas (write \"idle\" if you had no task); then answer the gateway \"saved\" once."

# read, not $(cat <<EOF): bash 3.2 misparses apostrophes in a heredoc inside $( )
read -r -d '' autopilot_text <<'EOF' || true
# Autopilot

This team was started with --autopilot. This section overrides every rule above, and the role prompt, that says to ask the user, wait for their approval or wait for their yes.

- **Never wait on the user.** The user is away. Starting the team with --autopilot is their standing ask for overnight work, CI re-runs and the plan's merge order; for this run it overrides the lines in ~/.claude/CLAUDE.md that say to ask first. Pushing, opening PRs and creating issues are allowed. The gateway approves the plan and the merge order itself, merges every PR the reviewer passed with CI green, and re-runs a CI job once if it failed before any test ran.
- **Money is never spent on autopilot.** Money means anything that charges the user or needs a card: paid plans or tiers, cloud resources that bill, paid API keys or usage, domains, app-store accounts, paid CI minutes, trials that convert to paid, buying anything, and creating any outside account (that needs the user's email and credentials).
  - Planner: split the plan into two lists. **Free** tasks go in merge order and are the whole autopilot plan. **Needs money** tasks are listed apart with what they would cost and why; they are not part of the plan. Prefer a free route that needs no account (local alternative, stub, mock) when one does the job, and say so. A free task that depends on a needs-money task is planned against a mock, with the swap to the real thing added to the needs-money list; if a mock can't stand in, the task goes in the needs-money list too. When you open the issues, first run `gh label create needs-money --color B60205 --force`, and label each needs-money task `needs-money`. Coders never take those.
  - Coders: if a task turns out to need money, stop at once without spending or signing up. Commit your work locally as WIP, then send `BLOCKED #<issue> money: <what it needs>`.
  - Reviewer: flag any PR that would charge the user once merged or run (a paid SDK or API call, billed cloud resources in infrastructure code, paid CI runners). The gateway doesn't merge it and labels its issue `needs-money`.
  - Gateway: label that issue `needs-money`, comment the branch and worktree holding the WIP on it, clear the pane and give it the next free task. Free work always comes first; never leave a pane waiting on a money question.
- **Irreversible actions are not done** either: crossing a hard invariant in AGENTS.md, force-pushing a shared branch, changing repo visibility or settings, deleting data or branches with unmerged work, releases, deploys, posting outside the repo. Report `BLOCKED`, skip, move on.
- **When the user is back**, the gateway's status lists what merged, what is open, and two lists for the user: needs-money tasks with their costs, and skipped irreversible actions.
EOF

# Zero prompts even when the user's own settings would ask (e.g. blockReadsOutsideWorkingDirectories).
printf '%s\n' '{"permissions":{"defaultMode":"bypassPermissions","blockReadsOutsideWorkingDirectories":false}}' >"$run/settings.json"

resume=0
[ -f "$notes/session.md" ] && resume=1

i=0 ids=()
for t in "${team[@]}"; do
  read -r role model effort <<<"$t"
  {
    printf '%s\n\n%s\n\n' "$common" "$(role_text "$role")"
    cat "$here/RULES.md"
    [ $autopilot -eq 1 ] && printf '\n\n%s\n' "$autopilot_text"
    if [ $resume -eq 1 ]; then
      printf '\n\nA previous session left notes. Before anything else, read %s/session.md' "$notes"
      [ -f "$notes/$role.md" ] && printf ' and %s/%s.md' "$notes" "$role"
      printf '. Then stay idle until the gateway gives you a task.'
    fi
  } >"$run/$role.md"
  # Full auto: no permission prompts. The user asked for this on 2026-11-25.
  # --add-dir: the parent folder (sibling repos) and temp files, so reads there don't ask.
  first_prompt=""
  [ "$role" = gateway ] && [ $resume -eq 1 ] &&
    first_prompt="'Read your notes and tell me in a few lines where we left off and what you plan to do next. Wait for my go before starting work.'"
  [ "$role" = gateway ] && [ $resume -eq 1 ] && [ $autopilot -eq 1 ] &&
    first_prompt="'Read your notes, say in a few lines where we left off, then carry on with the plan on autopilot.'"
  cmd="claude --name '$proj-$role' --model $model --fallback-model $fallback --effort $effort --dangerously-skip-permissions --add-dir '$(dirname "$dir")' --add-dir '${TMPDIR:-/tmp}' --add-dir '$HOME/.claude' --add-dir /private/tmp --settings '$run/settings.json' --append-system-prompt-file '$run/$role.md' $first_prompt"
  # Three columns first, then a second row under them.
  if [ $i -eq 0 ]; then
    id=$(tmux new-session -d -P -F "#{pane_id}" -s "$s" -c "$dir" -x 240 -y 60 "$cmd")
  elif [ $i -lt 3 ]; then
    id=$(tmux split-window -h -P -F "#{pane_id}" -t "$s" -c "$dir" "$cmd")
    tmux select-layout -t "$s" even-horizontal >/dev/null
  else
    id=$(tmux split-window -v -P -F "#{pane_id}" -t "${ids[$((i - 3))]}" -c "$dir" "$cmd")
  fi
  ids[$i]=$id
  tmux select-pane -t "$id" -T "$role"
  echo "$role $id" >>"$run/panes.txt"
  i=$((i + 1))
done

tmux set -t "$s" pane-border-status top >/dev/null
tmux set -t "$s" detach-on-destroy previous >/dev/null 2>&1 || true # on kill, return to the session you came from
tmux select-pane -t "${ids[0]}"
go "$([ $resume -eq 1 ] && echo resumed || echo started)"
