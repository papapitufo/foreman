# foreman

GitHub issues in, reviewed pull requests out. Runs on GitHub Actions with Claude Code.

```
issue opened ─► triage ──unclear──► needs-info ── author answers, or /proceed ──┐
                  │                                                             │
                  ▼ clear ◄─────────────────────────────────────────────────────┘
                plan (posted on the issue; size L waits for /approve)
                  │
                  ▼
                implement ─► PR on foreman/issue-N
                  │
                  ▼
                review ──changes──► fix ──► review   (max_fix_rounds, then needs-human)
                  │
                  ▼ approved
        auto-merge label + allowed by config + checks green?  ── yes ─► merge
                  │ no
                  ▼
             review request + @mention to you
```

## How it works

- **GitHub is the state.** A ticket's stage is a label (`foreman:*`, `needs-info`, `needs-human`). Change a label by hand to steer it.
- **Each stage is its own Actions run**, started with `workflow_dispatch`, so the Actions tab reads like the ticket's history.
- **Claude decides, scripts act.** Claude returns structured JSON (see `schemas/`). `scripts/post.sh` does every
  GitHub write: labels, comments, commits, PRs, merges. Claude never pushes, merges, or edits labels itself.
- **Checks are run by foreman, not trusted from the agent.** `scripts/verify.sh` runs the repo's `verify` list on the
  branch. A red check blocks approval no matter what the reviewer says.
- **The reviewer is a fresh session** that never saw the implementer's reasoning.
- **Only allowed authors count.** Issues and comments from anyone else are ignored (matters on public repos).
- **Config is read from the default branch** before any PR branch is checked out, so a PR can't change its own checks.
- **Conflicts are fixed, not left.** When a PR merges, every other open foreman PR that now conflicts is sent to
  the fixer. The fixer merges the base in, resolves the conflicts, and the PR goes through review again. A
  PR approved after its base moved gets the same treatment before you're asked to merge it. If conflict markers
  are still there afterwards, nothing is pushed and the PR is marked `needs-human`.

## Commands (comment on the issue or PR)

| Command | Where | Does |
|---|---|---|
| `/foreman` | issue | start (or restart) from triage |
| `/proceed [notes]` | issue | skip the questions; plan with what's there |
| `/approve [notes]` | issue | build a plan that is waiting for approval |
| `/auto-merge` | issue or PR | merge without asking once approved (if the repo allows it) |
| `/fix <what>` | PR | send the PR back to the implementer with your instructions |
| `/foreman`, or the `foreman` label | PR | pick the PR back up: if it conflicts with its base, merge the base in and resolve the conflicts, then review again; otherwise review again |
| `/review` | PR | run the reviewer again |
| `/stop` | either | foreman leaves it alone |

Adding the `foreman` label to an existing issue also starts it. Answering foreman's questions (comment or issue edit)
re-runs triage.

## Add a repo

You need admin on the repo, and the repo's Actions must run on GitHub-hosted `ubuntu-latest` (foreman uses its `yq`).

1. `scripts/bootstrap.sh owner/repo`: creates the labels and lets Actions open PRs.
2. A Claude credential as a repo secret, one of:
   - `CLAUDE_CODE_OAUTH_TOKEN` from `claude setup-token`: runs on your Claude plan and shares its usage limits.
   - `ANTHROPIC_API_KEY`: billed per use through the API.
3. Copy `templates/caller.yml` to `.github/workflows/foreman.yml` (keep that file name).
4. Write `.github/foreman.yml` on the default branch, starting from `templates/foreman.example.yml`.
   Put your GitHub username in `allowed_authors` and `notify`. Fill in `verify` with the commands that prove a
   change works: foreman trusts these, not the agent's word.
5. Open an issue.

Private packages: if the build pulls from GitHub Packages in another repo, add a `GPR_TOKEN` secret (a classic
token with `read:packages`). Build steps see it as `GITHUB_TOKEN`.

### Versions

The template pins `@v1`. `v1` moves to each compatible release; breaking changes get `v2`. To pin exactly, use a
release tag like `@v1.0.0` or a commit SHA. `@main` gets every change as soon as it is pushed.

### Before you turn it on

- **It writes code and pushes branches in your repo.** It never pushes to your base branch and only merges when the
  ticket asks and your config allows it, but read its PRs like any other contributor's.
- **On a public repo, keep `allowed_authors` tight.** Anyone else's issues and comments are ignored, and so are
  tickets they wrote even when you label them `foreman` or comment `/foreman`: foreman posts a note and leaves them,
  so Claude only reads text your allowed authors wrote. Restate a request you want done as your own issue. PR
  commands (`/foreman`, `/fix`, `/review`) only act on foreman's own PRs, never on a fork's.
- **Cost:** every stage is a Claude Code session plus an Actions job. Private repos use your Actions minutes;
  builds in `verify` count too.

## Layout

```
.github/workflows/pipeline.yml   reusable workflow: route events, run one stage
scripts/setup.sh                 freezes the repo config, reads which toolchains it wants
scripts/route.sh                 event -> which stage to dispatch (no model)
scripts/prep.sh                  per stage: checks, branch checkout, prompt + Claude args
scripts/post.sh                  per stage: act on Claude's result, dispatch the next stage
scripts/verify.sh                run the repo's checks, write a Markdown summary
prompts/*.md                     what each agent is told
schemas/*.json                   what each agent must return
gradle/exclude-tests.gradle      lets a repo skip tests that need production env
```

## License

MIT. See `LICENSE`.
