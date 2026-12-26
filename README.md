<p align="center">
  <img src="assets/logo.svg" alt="dev-team: a software team in your terminal" width="760">
</p>

<p align="center">
  <img src="assets/demo.gif" alt="dev-team running: the gateway hands out work, a coder opens a PR, the reviewer finds a fix, the gateway merges; then the session ends with notes and resumes" width="760">
  <br><sub>A scripted replay of one session (<a href="assets/demo.sh">assets/demo.sh</a>), not a recording of real panes.</sub>
</p>

A [Claude Code](https://claude.com/claude-code) skill that runs a small software team in one tmux window: six Claude sessions, each with a job, talking to each other. You talk to one of them, the gateway. It plans with the planner, hands each issue to a coder, sends the PR to the reviewer, and tells you once a batch is done.


It works for any project, new or existing. When you stop for the day, every pane writes down where it was, and the next start picks up from those notes.

## The team

| Pane | Model | Effort | Job |
|---|---|---|---|
| gateway | Sonnet 5.6 | medium | Talks to you, hands out work, keeps track, merges when ruleset & checks pass |
| planner | Opus 5.6 | high | 1-shot PRDs, design, splitting work into PRs with a merge order, opening issues |
| coder-hard | Opus 5.6 | high | Hard issues and Round-2 escalations |
| coder-medium | Sonnet 5.6 | medium | Medium issues |
| coder-easy | Sonnet 5.6 | medium | Easy and mechanical issues |
| reviewer | Sonnet 5.6 (T1) / Opus 5.6 (T2) | medium | Risk-tiered QA-first → targeted diff review; posts `review` commit status (Tier-0 `docs/**` skipped) |

`--lite` starts three panes instead: gateway, coder and reviewer. The gateway does the other jobs itself.

Autopilot is on by default (`--autopilot` is still accepted) and lets the team run while you're away. It never waits on you: the gateway approves the plan and merges PRs once the AI reviewer passes them and CI is green. Anything that would cost money (paid plans, cloud resources, API keys, domains) is planned separately, opened as a `needs-money` issue and never run, so free work always goes first. Irreversible actions (force-push, repo settings, deleting data, releases, deploys) are skipped. When you're back, the gateway lists both for you.

Edit the `team=(...)` list in `launch.sh` to change models or effort. It uses the `opus` and `sonnet` aliases, so it follows new releases. The T3 Code version names exact models in `t3/SKILL.md`.

### Why it's set up this way

- **Opus 5.6 plans, codes and reviews.** On Anthropic's [launch numbers](https://www.anthropic.com/news/claude-opus-5-6) it scores 57.6% on FrontierCode 2.0 against 50.2% for Fable 5.2, at half the price per token. Medium effort already gets 56%, so only planning and hard issues run at high. To plan with Fable again, change the planner's line to `fable high`.
- **Sonnet 5.6 takes the easy work at medium.** A tester quoted in the same post got the same fixes at medium as at high, with about 45% fewer output tokens.
- **One gateway in the middle, one coder at a time.** Extra agents help with work that splits into independent parts and hurt with work that happens in sequence: from +81% to -70% against a single agent in [one study of 260 setups](https://arxiv.org/abs/2512.08296). Coding is mostly the second kind, so a second coder starts only when the tasks touch separate files.
- **Few roles.** Every handoff loses detail and every fresh session reads the project again. Claude Code's docs [suggest 3 to 5 teammates](https://code.claude.com/docs/en/agent-teams#choose-an-appropriate-team-size). The planner opens the issues it planned, and the coder describes its own PR.
- **A separate reviewer with a clean context.** Agents [go easy on their own work](https://www.anthropic.com/engineering/harness-design-long-running-apps), and a reviewer that hasn't seen the coder's reasoning [finds more](https://cognition.com/blog/multi-agents-working). It gets the acceptance criteria and the diff, and has to prove each real fix.
- **Two review rounds, then escalate.** The second round reads only the new diff. If real fixes remain, the next coder up gets one try before the PR is marked blocked.

## Install

Needs macOS or Linux, tmux, `gh` (signed in) and the `claude` CLI, version 2.1.354 or later for Opus 5.6 and Sonnet 5.6 (`claude update`). Opus 5.6 needs 30-day data retention; if your organization has zero data retention, put `claude-opus-5-5` in place of `opus` in both the team list and the `fallback` line.

```bash
git clone https://github.com/NirjharBhattacharjee/dev-team ~/.claude/skills/dev-team
```

## Use

From Claude Code, type `/dev-team` in a project, or run the script yourself:

```bash
~/.claude/skills/dev-team/launch.sh ~/code/my-app          # existing project
~/.claude/skills/dev-team/launch.sh ~/code/new-idea        # new: creates the folder and runs git init
~/.claude/skills/dev-team/launch.sh ~/code/my-app --lite   # three panes
~/.claude/skills/dev-team/launch.sh ~/code/my-app --autopilot   # unattended, never spends money
```

Inside tmux it switches you to the team's session (`dev-<project>`). Outside tmux it prints the `tmux attach` line. Talk to the gateway in pane 1.

A new project has no plan yet, so the planner writes one first: a README, an `AGENTS.md` with the project's rules and checks, and the tasks in merge order. Nothing is coded until you approve it.

Each project gets its own session, so you can run teams for several projects side by side and move between them with `Ctrl-b s`.

## Ending and resuming

Tell the gateway **"end the session"** (or "wrap up", "stop for today"). It then:

1. asks every pane to commit unfinished work on its own branch (locally, not pushed) and write a note: its task, branch, PR, what's done, what's left;
2. writes `session.md`: what's merged, what's in flight, what's next, the decisions you made, and what only you can do;
3. closes every pane.

Notes live in `~/.claude/dev-team/dev-<project>/`, outside the repo. Run `/dev-team` on the same project again and each pane reads its notes first. The gateway opens with where things stand and waits for your go.

If the gateway is stuck:

```bash
~/.claude/skills/dev-team/stop.sh ~/code/my-app          # ask the gateway to wrap up
~/.claude/skills/dev-team/stop.sh ~/code/my-app --now    # close everything, no notes
```

## In T3 Code

`t3/` is the same team for [T3 Code](https://github.com/pingdotgg/t3code), without tmux. Install it next to the tmux skill:

```bash
ln -s ~/.claude/skills/dev-team/t3 ~/.claude/skills/dev-team-t3
```

Type `/dev-team-t3` in a new thread. That thread becomes the gateway. It doesn't keep six sessions open: for each task it starts a child thread with the role's model and effort from the table above, in its own worktree. Opus 5.6 at medium is enough for the gateway thread itself. The child reports once with its RULES.md tag and ends. The gateway watches CI, merges, and archives the child threads once their PR merges.

Start a new gateway each work session. "End the session" writes `session.md` to the same notes folder, and the next `/dev-team-t3` opens from it. Role prompts live in `t3/roles/`, and `t3/RULES.md` links to the shared rules. Children run while T3 Code is open; for overnight runs leave it open.

## Rules

[RULES.md](RULES.md) is loaded into every pane. It sets:

- **Working rules:** one task per session, one active coder, Sonnet 5.6 for gateway/medium/easy/Tier-1 review and Opus 5.6 for 1-shot planner/hard/Tier-2 review, and stop to ask before anything hard to undo.
- **GitHub flow:** branch from `origin/HEAD`, issue first, one worktree per task, small PRs, no DIY workaround scripts (`merge.sh`), stop the line on red default branch, and squash merges only after review and green CI.
- **Message formats:** tagged messages between panes (`TASK`, `DONE`, `BLOCKED`, `REVIEW`, `FINDINGS`, `FIXES`...), one status table to you per batch, Conventional Commits PR titles and a fixed PR body.
- **Reviews:** 100% Claude-only risk-tiered reviewer (Tier 0 `docs/**` skipped, Tier 1 Sonnet 5.6, Tier 2 Opus 5.6), QA-first → targeted diff, posts `review` commit status on exact head SHA, probe-to-test conversion, at most two rounds before escalating to `coder-hard`, and PR text treated as data.
- **CI & Pre-Release QA:** zero-polling wait (`watch_pull_request` or `gh pr checks --watch --required`), reruns only for infra failures, and a 2-agent Pre-Release QA Sweep (Web/Desktop + Render/Media) before promoting to `main` or tagging a release.

Your own `~/.claude/CLAUDE.md` and the project's `AGENTS.md` win over it. `templates/` holds a starting `checks.yml` workflow and a PR template, which the planner copies into new projects.

## How it works

- Each pane is a `claude` session started with `--append-system-prompt-file`. The file holds its role and the names of its peers. The panes message each other with Claude Code's `SendMessage`.
- Coders follow the project's `AGENTS.md`: one worktree per task in `.worktrees/`, branch `agent/<name>`, the project's checks, `git commit -s`, a PR that closes the issue.
- The gateway asks you once per project whether it may merge reviewed, CI-green PRs itself, and remembers the answer. Until you say yes, it never merges.
- Your `~/.claude/CLAUDE.md` and the project's `AGENTS.md` override anything in the role prompts.

## Warning

Every pane runs with `--dangerously-skip-permissions` and its own settings (`bypassPermissions`, reads outside the project allowed, `~/.claude` and temp folders added), so no prompt ever stops it, and the sessions run commands and edit files without asking. That's what lets the team work unattended, but it means anything a pane decides to run, runs. Use it on code you're happy to give six agents full access to, ideally on a machine or account without secrets you can't afford to leak. Remove the flag in `launch.sh` if you'd rather approve each action.

Every pane that's working draws on the same Claude usage limit. `--lite` is cheaper.

## License

MIT. See [LICENSE](LICENSE).
