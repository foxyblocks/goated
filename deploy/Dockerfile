# syntax=docker/dockerfile:1.7

# ---------- builder ----------
FROM golang:1.25-bookworm AS builder

WORKDIR /src
COPY go.mod go.sum ./
RUN go mod download

COPY . .
RUN ./build.sh

# ---------- runtime ----------
FROM debian:bookworm-slim

ENV DEBIAN_FRONTEND=noninteractive \
    LANG=C.UTF-8 \
    LC_ALL=C.UTF-8 \
    TERM=xterm-256color \
    NODE_MAJOR=20 \
    GOATED_DATA=/data \
    GOATED_ROOT=/app

# Core OS deps mirror scripts/setup_machine.sh install-system, plus Node (for
# the Claude Code CLI) and gosu (for the entrypoint to drop into a non-root
# shell on demand without breaking the tmux server the daemon spawns).
RUN apt-get update && apt-get install -y --no-install-recommends \
        bash \
        ca-certificates \
        cron \
        curl \
        git \
        gnupg \
        locales \
        openssh-client \
        procps \
        tar \
        tmux \
        xz-utils \
    && mkdir -p /etc/apt/keyrings \
    && curl -fsSL https://cli.github.com/packages/githubcli-archive-keyring.gpg \
        -o /etc/apt/keyrings/githubcli-archive-keyring.gpg \
    && chmod 644 /etc/apt/keyrings/githubcli-archive-keyring.gpg \
    && ARCH="$(dpkg --print-architecture)" \
    && echo "deb [arch=${ARCH} signed-by=/etc/apt/keyrings/githubcli-archive-keyring.gpg] https://cli.github.com/packages stable main" \
        > /etc/apt/sources.list.d/github-cli.list \
    && curl -fsSL https://deb.nodesource.com/setup_${NODE_MAJOR}.x | bash - \
    && apt-get update \
    && apt-get install -y --no-install-recommends gh nodejs \
    && npm install -g @anthropic-ai/claude-code \
    && apt-get clean \
    && rm -rf /var/lib/apt/lists/*

WORKDIR ${GOATED_ROOT}

# Copy the freshly built binaries and the committed workspace template. We
# intentionally do NOT copy goated.json / goated.db / logs — those are runtime
# state and live on the Railway volume at /data.
COPY --from=builder /src/goated                  ${GOATED_ROOT}/goated
COPY --from=builder /src/workspace/goat          ${GOATED_ROOT}/workspace/goat
COPY --from=builder /src/workspace               ${GOATED_ROOT}/workspace.template
COPY --from=builder /src/scripts                 ${GOATED_ROOT}/scripts
COPY --from=builder /src/bootstrap.sh            ${GOATED_ROOT}/bootstrap.sh
COPY --from=builder /src/build.sh                ${GOATED_ROOT}/build.sh
COPY --from=builder /src/goated.json.example     ${GOATED_ROOT}/goated.json.example
COPY --from=builder /src/VERSION                 ${GOATED_ROOT}/VERSION

# Deploy-local files
COPY deploy/entrypoint.sh                        ${GOATED_ROOT}/deploy/entrypoint.sh
RUN chmod +x ${GOATED_ROOT}/deploy/entrypoint.sh \
              ${GOATED_ROOT}/goated \
              ${GOATED_ROOT}/workspace/goat \
              ${GOATED_ROOT}/bootstrap.sh

# Claude Code writes credentials to ~/.claude; we persist this on the volume.
ENV HOME=/root \
    PATH=${GOATED_ROOT}:${GOATED_ROOT}/workspace:${PATH}

# Railway mounts the persistent volume at /data via the platform's volume
# system. We deliberately do NOT declare a docker VOLUME here — Railway's
# builder rejects that directive and expects the mount to be managed
# externally via `railway volume add --mount-path /data`.

ENTRYPOINT ["/app/deploy/entrypoint.sh"]
CMD ["daemon"]
