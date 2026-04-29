# goated on Railway

This directory contains everything needed to run
[goated](https://github.com/Endgame-Labs/goated) on Railway with persistent
state and a Honcho-backed long-term memory for the embedded Claude Code
runtime.

> **Heads up.** Upstream goated is designed for a long-lived Linux VPS and
> explicitly recommends *not* running in a container. This deployment is the
> against-the-grain path: it works, but `workspace/`, `logs/`, `goated.json`,
> `goated.db` and `~/.claude` all have to live on a Railway persistent volume
> or every redeploy will amnesiate your agent.

---

## What you get

- **Runtime:** Claude Code in TUI mode, driven inside tmux by the goated daemon.
- **Gateways:** Telegram (long-polling) and Slack (Socket Mode) running side-by-side.
- **Memory:** the [Honcho](https://honcho.dev) Claude Code plugin mounted into
  the Claude session via MCP, so every turn has access to long-term memory.
- **Agent self:** `workspace/self` is backed by your private
  `foxyblocks/kronk` repo, hourly-synced by goated's built-in
  `sync_self_to_github` cron.

---

## Required environment variables

Set these on the Railway service:

| Variable                | Required | What it's for                                                                                             |
| ----------------------- | -------- | --------------------------------------------------------------------------------------------------------- |
| `WORKSPACE_SELF_REPO`   | yes      | Clone URL for the agent-self repo. For kronk: `https://github.com/foxyblocks/kronk.git`.                  |
| `HONCHO_API_KEY`        | yes      | Honcho API key. The Claude Code honcho plugin reads it from the environment.                             |
| `GIT_AUTHOR_NAME`       | rec.     | Used by the hourly self-sync cron for commits.                                                            |
| `GIT_AUTHOR_EMAIL`      | rec.     | Same.                                                                                                     |
| `GIT_COMMITTER_NAME`    | rec.     | Same.                                                                                                     |
| `GIT_COMMITTER_EMAIL`   | rec.     | Same.                                                                                                     |
| `ANTHROPIC_API_KEY`     | no       | Only set if you're *not* using Claude Max OAuth. Mutually exclusive with `claude login`.                  |

> Telegram and Slack tokens are **not** set via env vars — goated stores them
> in `workspace/creds/*.txt` and the bbolt DB after the interactive
> `./bootstrap.sh` wizard. See below.

---

## Persistent volume

Add a Railway volume to the service and mount it at **`/data`**. A few GB is
plenty; the bbolt DB stays under 20 MB and the biggest consumer is logs.

Everything mutable is symlinked into `/data` by `entrypoint.sh`:

```
/data/
├── goated.json              -> /app/goated.json
├── goated.db                -> /app/goated.db
├── logs/                    -> /app/logs/
├── workspace/               -> /app/workspace/
│   ├── creds/               # Telegram + Slack tokens (file-backed)
│   └── self/                # clone of foxyblocks/kronk
└── home/
    ├── .claude/             -> $HOME/.claude/    # Claude Max OAuth tokens + plugins
    └── .config/             -> $HOME/.config/    # gh auth, etc.
```

---

## One-time setup (the only manual step)

The first deploy will boot into **idle mode** (`sleep infinity`) because there
is no `goated.json` on the volume yet. Finish setup like this:

### 1. Provision the service and deploy

```sh
# From inside the foxyblocks/goated fork, on the deploy/railway branch:
railway login
railway init        # create a new project
railway up          # first deploy — will land in idle mode
```

Add the persistent volume via the Railway UI, mount at `/data`, then set the
environment variables above.

### 2. Shell into the running container

```sh
railway shell
```

You should land inside `/app` with the volume already mounted at `/data`.

### 3. Run the goated bootstrap wizard

```sh
cd /app
./bootstrap.sh
```

This rebuilds the binaries (fast, no-op in the container) and drops you into
the interactive `goated bootstrap` flow. Work through it:

- **Timezone:** whatever you prefer.
- **Agent runtime:** `claude_tui`.
- **Channel type:** pick `telegram` first, then re-run `goated channel add`
  for `slack` so you have both.
- **Telegram prompts:** paste your BotFather token and the allowed chat IDs.
  Use `polling` mode (no public URL required on Railway).
- **Slack prompts:** the wizard will *print a Slack app manifest for you* —
  paste it into <https://api.slack.com/apps> → Create New App → From a
  manifest, install to your workspace, then come back and paste the bot
  token (`xoxb-…`), app-level token (`xapp-…`, `connections:write` scope) and
  a DM channel ID.

When it finishes you'll have `goated.json`, `goated.db`, and populated
`workspace/creds/*.txt` — all on the persistent volume.

### 4. Log in to Claude Max

Still inside `railway shell`:

```sh
claude login
```

Follow the OAuth URL on your laptop, paste the callback code back into the
shell. Tokens are written to `~/.claude`, which is symlinked to
`/data/home/.claude`, so the login survives redeploys.

### 5. Install the Honcho plugin inside Claude Code

Still inside `railway shell`, start Claude Code once so it can accept
plugin commands:

```sh
claude
```

Inside the Claude TUI, run:

```
/plugin marketplace add plastic-labs/claude-honcho
/plugin install honcho@honcho
/honcho:setup
```

`/honcho:setup` will validate `HONCHO_API_KEY` and write the plugin config
into `~/.claude/`, which is on the persistent volume. Exit Claude (`/exit`).

> You only need to do this once. The plugin's MCP server is launched
> automatically every time goated spawns a Claude turn, and it reads
> `HONCHO_API_KEY` from the process environment set by Railway.

### 6. Clone `workspace/self` (kronk)

The entrypoint clones `WORKSPACE_SELF_REPO` automatically on boot if
`workspace/self/.git` doesn't exist. If the repo is private, you'll need a
gh-auth'd volume. Still inside `railway shell`:

```sh
gh auth login --hostname github.com --web
# accept defaults; stores creds in ~/.config/gh which is on the volume
git -C /data/workspace clone "$WORKSPACE_SELF_REPO" self
```

### 7. Restart PID 1 so the daemon takes over

```sh
exit                     # leave railway shell
railway redeploy         # or just kill the idle `sleep` process from inside
```

On the next boot the entrypoint sees `/data/goated.json`, skips idle mode, and
execs `goated daemon run`. Send a `/start` to your Telegram bot — you should
get a round-trip response driven by a Claude Max session with Honcho memory
available as an MCP tool.

---

## How the pieces fit together

```
┌──────────┐     ┌──────────────┐  paste  ┌─────────────────────────┐
│ Telegram │───▶│ Gateway       │────────▶│ Claude Code (TUI)       │
│  + Slack │    │ (goated daemon)│         │ running in tmux in     │
└──────────┘    └──────────────┘  ./goat   │ the Railway container  │
                        │         send     └───────────┬────────────┘
                        │                              │
                        │                              │ MCP tool call
                        │                              ▼
                        │                   ┌──────────────────────┐
                        │                   │ Honcho plugin MCP    │
                        │                   │ server (bun runtime) │
                        │                   └──────────┬───────────┘
                        │                              │
                        │                              ▼
                        │                     api.honcho.dev
                        │
                        │ cron: sync_self_to_github (hourly)
                        ▼
             github.com/foxyblocks/kronk
```

- **Claude runtime memory** flows through Honcho: the plugin exposes memory
  read/write MCP tools; the Claude session calls them organically.
- **Agent-self files** (IDENTITY.md, MEMORY.md, SOUL.md, prompts, etc.) flow
  through the `workspace/self` git repo, committed hourly by the built-in
  `sync_self_to_github` cron.
- **File-backed tokens** (Telegram, Slack, any creds saved via `goat creds`)
  live in `workspace/creds/`, which is on the volume.

---

## Operational notes

- **Redeploys:** any image rebuild is safe. The entrypoint only copies
  template files into `/data/workspace` if `.seeded` is missing, so operator
  edits are never clobbered.
- **Claude Max session expiry:** if the daemon logs start showing
  authentication errors, shell in and re-run `claude login`. This is the
  expected failure mode for OAuth in a container and is the main reason
  the README recommends an `ANTHROPIC_API_KEY` fallback.
- **Tmux server persistence:** the tmux server dies when the container
  restarts, which is fine — goated creates the Claude TUI session on demand
  via `tmux new-session -d`.
- **Upgrading goated:** `git fetch upstream && git merge upstream/main` on
  the fork, push, Railway rebuilds the image. No volume changes required.
