# Relay sandbox: an isolated Linux desktop with one shared Chromium.
# The agent drives the browser through Playwright MCP (over Chromium's
# debugging port); the user watches or takes over through noVNC on
# 127.0.0.1 only. The project is mounted at /workspace; nothing else from
# the Mac is visible inside.
FROM mirror.gcr.io/library/node:24-bookworm-slim

RUN apt-get update \
 && apt-get install -y --no-install-recommends \
      chromium xvfb x11vnc fluxbox novnc websockify \
      git ca-certificates curl tini procps fonts-noto-color-emoji fonts-dejavu-core \
 && rm -rf /var/lib/apt/lists/*

# Agent CLIs and the browser toolkit, pinned to their npm "latest" at build time.
RUN npm install -g @playwright/mcp @anthropic-ai/claude-code @openai/codex \
 && npm cache clean --force

RUN useradd --create-home --shell /bin/bash agent
COPY entrypoint.sh /usr/local/bin/relay-sandbox
COPY agent-notes.md /home/agent/RELAY_SANDBOX.md
RUN chmod 0755 /usr/local/bin/relay-sandbox && chown agent:agent /home/agent/RELAY_SANDBOX.md

USER agent
WORKDIR /workspace
ENV DISPLAY=:99 HOME=/home/agent
# Claude Code: the browser tools, connected to the shared Chromium.
RUN claude mcp add --scope user browser -- npx @playwright/mcp --cdp-endpoint http://127.0.0.1:9222 || true

EXPOSE 6080
ENTRYPOINT ["/usr/bin/tini", "--", "/usr/local/bin/relay-sandbox"]
