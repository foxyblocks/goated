# goated on Railway — first-boot setup checklist

This is the manual setup that has to happen *inside* the running Railway
container the first time you deploy. Everything below is one-time.

Pre-reqs (do these on your laptop):

```sh
cd /Users/christian/code/personal/goated
railway link --project foxops          # already done if you've been following along
railway service goated                  # ditto

# Set the Honcho API key on the service. Do this BEFORE shelling in so the
# honcho MCP plugin can read it from the environment when Claude spawns it.
railway variables --set "HONCHO_API_KEY=<paste-your-honcho-key>"
```

Then open an interactive shell in the running container:

```sh
railway ssh
```

You'll land in `/app` with `/data` mounted. Run these in order:

### 1. Authenticate gh on the volume so the kronk clone can succeed

```sh
gh auth login --hostname github.com --git-protocol https --web
# follow the device-code prompt; pick HTTPS; gh stores creds in ~/.config/gh
# which is symlinked to /data/home/.config so they survive redeploys.
```

### 2. Clone kronk into workspace/self now that gh is authed

```sh
git clone https://github.com/foxyblocks/kronk.git /data/workspace/self
```

### 3. Run the goated bootstrap wizard

```sh
cd /app
./bootstrap.sh
```

When it asks:

- **Default timezone:** `America/Los_Angeles` (or whatever you prefer)
- **Agent runtime:** `claude_tui`
- **Channel name:** something like `telegram-main`
- **Channel type:** `telegram`
- **Bot token:** paste your BotFather token
- **Allowed chat IDs:** the chat ID(s) you want the bot to respond to (your
  personal chat ID at minimum — find it with `@RawDataBot` on Telegram, or
  let the bot fail once and grep `logs/goated_daemon.log` for the rejected
  chat_id line).
- **Mode:** `polling`

Bootstrap will finish, write `/app/goated.json` (which is symlinked to
`/data/goated.json`), populate `/app/workspace/creds/<channel>.txt`, and
seed `/app/goated.db`. You can re-run `goated channel add` later to add a
Slack channel.

### 4. Log into Claude Max

```sh
claude login
```

This prints an OAuth URL. Open it on your laptop, sign in to your Max
account, paste the resulting code back into the SSH session. Tokens land in
`~/.claude` → `/data/home/.claude`, persisting across redeploys.

### 5. Install the Honcho plugin inside Claude Code

```sh
claude
```

Inside the Claude TUI:

```
/plugin marketplace add plastic-labs/claude-honcho
/plugin install honcho@honcho
/honcho:setup
```

`/honcho:setup` validates `HONCHO_API_KEY` (which is on the service env from
the pre-reqs step), writes the plugin's runtime config, and confirms the
MCP server can reach api.honcho.dev. Type `/exit` when done.

### 6. Restart the container so the daemon takes over

```sh
exit                    # leave the SSH session
railway redeploy        # from your laptop
```

Watch the new logs with `railway logs` — you should see `goated daemon run`
booting, the gateway connecting to Telegram, and the cron runner starting.

### 7. Smoke test

Send `/start` to your Telegram bot. You should get a typed response from a
Claude Max session inside the container, with Honcho MCP tools available
for memory.

If anything misbehaves, `railway ssh` back in and inspect:

- `tail -f /app/logs/goated_daemon.log`
- `tail -f /app/logs/cron/runs.jsonl`
- `tmux ls` (the daemon spawns a tmux session called `goated-claude` for the
  TUI runtime; you can attach with `tmux a -t goated-claude` to watch the
  Claude session live)
