#!/usr/bin/env bash
# Railway entrypoint for goated.
#
# Goated's upstream design assumes a long-lived VPS with writable state in the
# repo root. Railway containers are ephemeral — the only thing that persists
# across deploys is /data (the mounted volume). This script bridges the two:
# it materialises every piece of mutable state (goated.json, goated.db, logs,
# workspace/self, ~/.claude, ~/.config/gh) onto /data and symlinks it into the
# places goated expects.
#
# Behaviour:
#   - First boot (no /data/goated.json yet): prints setup instructions and
#     sleeps. The operator shells in via `railway shell`, runs
#     `./bootstrap.sh` and `claude login` once, then redeploys. This is only
#     required because (a) goated's bootstrap wizard is interactive and (b)
#     Claude Max OAuth needs a one-time human-in-the-loop login.
#   - Subsequent boots (goated.json present): execs `goated daemon run` in the
#     foreground as PID 1 so Railway can watchdog it.
#
# The script is idempotent; re-running it on an existing volume is a no-op.

set -euo pipefail

GOATED_ROOT="${GOATED_ROOT:-/app}"
GOATED_DATA="${GOATED_DATA:-/data}"

cd "$GOATED_ROOT"

log() { printf '[entrypoint] %s\n' "$*"; }

# ---------------------------------------------------------------------------
# 1. Ensure the persistent volume skeleton exists.
# ---------------------------------------------------------------------------
mkdir -p \
    "$GOATED_DATA" \
    "$GOATED_DATA/logs" \
    "$GOATED_DATA/workspace" \
    "$GOATED_DATA/workspace/creds" \
    "$GOATED_DATA/home/.claude" \
    "$GOATED_DATA/home/.config"

# ---------------------------------------------------------------------------
# 2. Seed workspace/ from the image template on first boot. We deliberately
#    don't overwrite files that already exist on the volume — operator edits
#    win over the image's committed copy of GOATED.md etc.
# ---------------------------------------------------------------------------
if [[ ! -f "$GOATED_DATA/workspace/.seeded" ]]; then
    log "Seeding $GOATED_DATA/workspace from image template (first boot)"
    cp -an "$GOATED_ROOT/workspace.template/." "$GOATED_DATA/workspace/"
    touch "$GOATED_DATA/workspace/.seeded"
fi

# Always keep the goat binary up to date with the image build.
cp -f "$GOATED_ROOT/workspace/goat" "$GOATED_DATA/workspace/goat"
chmod +x "$GOATED_DATA/workspace/goat"

# ---------------------------------------------------------------------------
# 3. Clone the operator's agent-self repo into workspace/self if it's empty.
#    WORKSPACE_SELF_REPO is expected to be an https clone URL. Authentication
#    is handled out-of-band: either the repo is public, or the operator has
#    set up a gh-auth'd ~/.config on the volume during the one-time
#    `railway shell` setup.
# ---------------------------------------------------------------------------
SELF_DIR="$GOATED_DATA/workspace/self"
if [[ -n "${WORKSPACE_SELF_REPO:-}" ]] && [[ ! -d "$SELF_DIR/.git" ]]; then
    log "Cloning workspace/self from $WORKSPACE_SELF_REPO"
    rm -rf "$SELF_DIR"
    if ! git clone "$WORKSPACE_SELF_REPO" "$SELF_DIR"; then
        log "WARN: clone failed; workspace/self will be empty until you fix credentials"
        mkdir -p "$SELF_DIR"
    fi
fi

# ---------------------------------------------------------------------------
# 4. Symlink runtime state into the locations goated expects inside $GOATED_ROOT.
# ---------------------------------------------------------------------------
link() {
    local target="$1" linkpath="$2"
    if [[ -L "$linkpath" ]] && [[ "$(readlink "$linkpath")" == "$target" ]]; then
        return 0
    fi
    if [[ -e "$linkpath" ]] && [[ ! -L "$linkpath" ]]; then
        log "WARN: $linkpath exists and is not a symlink; moving aside"
        mv "$linkpath" "${linkpath}.image-copy.$(date +%s)"
    fi
    rm -f "$linkpath"
    ln -s "$target" "$linkpath"
}

# goated state lives under /data so redeploys don't wipe it.
link "$GOATED_DATA/logs"                "$GOATED_ROOT/logs"
link "$GOATED_DATA/workspace"           "$GOATED_ROOT/workspace"
link "$GOATED_DATA/goated.json"         "$GOATED_ROOT/goated.json"
link "$GOATED_DATA/goated.db"           "$GOATED_ROOT/goated.db"

# Persist the Claude Code OAuth tokens. Without this, every Railway redeploy
# would force a re-login via `claude login`.
mkdir -p "$HOME"
link "$GOATED_DATA/home/.claude"        "$HOME/.claude"
link "$GOATED_DATA/home/.config"        "$HOME/.config"

# ---------------------------------------------------------------------------
# 5. If there's no goated.json yet, we cannot start the daemon. Drop into
#    idle mode and print instructions. The operator finishes setup via
#    `railway shell`.
# ---------------------------------------------------------------------------
if [[ ! -e "$GOATED_DATA/goated.json" ]]; then
    cat <<'BANNER'

================================================================
  goated: first-boot setup required
================================================================

  No goated.json found on the persistent volume. Finish setup by
  running the following inside `railway shell` on this service:

      cd /app
      ./bootstrap.sh                 # interactive — sets up gateway + channel
      claude login                   # opens OAuth URL for Claude Max account

  After both commands succeed, redeploy the service (or kill PID 1)
  so the entrypoint re-runs and starts the daemon.

  The container will now sleep so you can shell in.

================================================================

BANNER
    # Keep PID 1 alive so Railway doesn't restart-loop us.
    exec sleep infinity
fi

# ---------------------------------------------------------------------------
# 6. Sanity-check Claude Max credentials before launching the daemon.
#    A missing ~/.claude/.credentials.json (or similar) means the operator
#    forgot to run `claude login` during first-boot setup.
# ---------------------------------------------------------------------------
if ! ls "$HOME/.claude"/*.json >/dev/null 2>&1 && [[ -z "${ANTHROPIC_API_KEY:-}" ]]; then
    log "WARN: no Claude credentials found in ~/.claude and no ANTHROPIC_API_KEY set."
    log "      The Claude TUI runtime will likely fail. Shell in and run 'claude login'."
fi

# ---------------------------------------------------------------------------
# 7. Hand off to the daemon. `goated daemon run` runs in the foreground and
#    supervises the gateway, cron runner, and TUI session.
# ---------------------------------------------------------------------------
case "${1:-daemon}" in
    daemon)
        log "Starting goated daemon run"
        exec ./goated daemon run
        ;;
    shell)
        exec bash
        ;;
    *)
        exec "$@"
        ;;
esac
