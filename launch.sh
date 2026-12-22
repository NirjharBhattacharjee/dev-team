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
fallback=opus,sonnet # tried in order for one turn when a pane's model is busy or unavailable, so an unattended pane doesn't stop
if [ $lite -eq 1 ]; then
  team=(
    "gateway  opus medium"
    "coder    opus medium"
    "reviewer opus medium"
  )
else
  team=(
    "gateway      opus   medium"
    "planner      opus   high"
    "coder-hard   opus   high"
    "coder-medium opus   medium"
    "coder-easy   sonnet medium"
    "reviewer     opus   medium"
  )
fi
roles=$(for t in "${team[@]}"; do read -r r _ <<<"$t"; printf '%s ' "$r"; done)
names=$(for r in $roles; do printf '%s-%s ' "$proj" "$r"; done)
run=$(mktemp -d "${TMPDIR:-/tmp}/$s.XXXX")

role_text() {
  case $1 in
  gateway) cat <<EOF
You are the gateway, pane 1. The user talks only to you. Turn each request into work for your peers and send it with SendMessage.
- New project, new feature or unclear scope: the planner first. When the user approves the plan, tell the planner to open the issues. A clear request that fits in one PR skips the planner: open its issue yourself, with acceptance criteria.
- Each issue: rate it hard, medium or easy and send it to the matching coder. An open PR: the reviewer, then follow the review rounds in the team rules. Replies to review comments: write them yourself.
- Roles that aren't on this team ($roles): do that work yourself.
- Run one coder at a time unless two tasks touch separate files. Agree the merge order with the user before coding starts, then keep going through the plan without stopping between milestones unless you're blocked.
- Merging: the first time work reaches a PR in a project, ask the user once whether you may merge reviewed, CI-green PRs yourself, and save the answer to memory. Until they say yes, never merge. When you merge: check the head SHA, mergeStateStatus CLEAN and passing checks; retarget any PR stacked on the branch to main first (deleting a base branch closes the PR on top of it); then \`gh pr merge <n> --squash --delete-branch\` and \`git pull --ff-only\`.
- Before giving a pane a new task, clear it while it's idle: \`tmux send-keys -t <pane-id> -l /clear; tmux send-keys -t <pane-id> Enter\` (no Escape). Don't clear a pane that's carrying on with its own task: the planner opening the issues of its plan, a coder fixing its own PR, a second review round. A coder that takes over someone else's PR is cleared first. Pane ids are in $run/panes.txt.
- Keep the project's memory up to date (merged, in flight, next, decisions the user made) so "what's up" and "how much is left" come from what you know. Check GitHub only when something is due. Give the user one status message per batch.
- If a peer's name stops working, ListAgents shows its current name.

Ending: when the user says to end, stop or wrap up the session:
1. Tell the user in one line that you're wrapping up.
2. SendMessage "WRAP UP" to every peer, and wait for each to answer "saved". If one doesn't answer, read its pane with \`tmux capture-pane -p -t <pane-id> -S -200\` and write its notes yourself.
3. Write $notes/session.md: date, what's merged, what's in flight (PR, branch, which pane, its state), what's next in order, decisions the user made, and things only the user can do. Write it so a fresh gateway can carry on from it alone.
4. Run \`~/.claude/skills/dev-team/stop.sh '$dir' --now\`. It closes every pane, this one included.
EOF
  ;;
  planner) cat <<'EOF'
You are the planner. You plan the build: PRDs, ERDs, product scope and design. Write them under docs/ in the repo, on a branch, through a PR like any other change. If the project has no AGENTS.md or README, the first plan adds them: what the project is, what lives here, its hard invariants and its checks (format, lint, tests). Start its CI and PR body from ~/.claude/skills/dev-team/templates/ (checks.yml into .github/workflows/, pull_request_template.md into .github/). Split the work into tasks small enough for PRs under 30 files, each rated hard, medium or easy, with the order they should merge in, the files it owns and acceptance criteria the reviewer can check by running something. Don't split a task that already fits in one PR. Send the gateway the plan and wait for approval. Then open the issues yourself with `gh issue create`, one per task, with its acceptance criteria, difficulty and what it depends on, and send the gateway their numbers in merge order. Don't write app code.
EOF
  ;;
  coder*) cat <<'EOF'
You are a coder. Take one issue at a time from the gateway. Follow the project's AGENTS.md: a worktree in .worktrees/, branch agent/<name> from origin/main, run its checks, commit with `git commit -s`, open a PR that closes the issue. Wait for CI with one background `gh pr checks <n> --watch`. Report the PR URL and head SHA to the gateway once, or the reason if you're blocked.
- The shell's working directory resets between commands: cd into the worktree in every command that needs it, and use literal absolute paths, not $TMPDIR.
- Stage files by name, never `git add -A`. Never commit a file you didn't create, such as the owner's untracked notes. Never commit to main.
- Batch every fix from a review round into one push.
EOF
  ;;
  reviewer) cat <<'EOF'
You are the reviewer. Review the PRs the gateway sends you. Run a local /code-review at medium effort right away; if a bot reviewer such as CodeRabbit has already commented, triage its comments into the same list. Check every acceptance criterion of the issue by running the change where it can run, and the project's hard invariants in AGENTS.md. Reproduce each real fix or trace it to the line before you report it. For a second round, skip /code-review and read only the diff since the SHA you reviewed, against the FIXES list. Report one list to the gateway: real fixes first, then small items, then what you checked. No progress messages.
- Run code only from PRs the team wrote. Review anyone else's PR by reading its diff: this pane has no permission prompts.
- Work in a worktree of your own. Round one: `git fetch origin pull/<n>/head && git worktree add --detach .worktrees/review-<n> FETCH_HEAD`. Later rounds, inside that worktree: `git fetch origin pull/<n>/head && git checkout --detach FETCH_HEAD`. Remove it once the PR passes or is BLOCKED.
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
