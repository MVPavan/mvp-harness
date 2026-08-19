# Clean-room image for the harness plugin's Tier-1 suite.
# Installs only what a fresh machine needs (git + beads), copies the plugin, and
# runs the suite. No Claude Code account required.
#   docker build -f plugins/mvp-plugin/test/Dockerfile -t mvp-plugin-test plugins/mvp-plugin
#   docker run --rm mvp-plugin-test
FROM node:22-bookworm

RUN apt-get update -qq \
 && apt-get install -y -qq git ca-certificates >/dev/null \
 && rm -rf /var/lib/apt/lists/*

# Beads — the one external tool /mvp-plugin:adopt needs (≥ 1.1: the SessionStart
# hook uses `bd prime --hook-json`). codex CLI is intentionally omitted: doctor
# only WARNs for it.
RUN npm install -g @beads/bd >/dev/null 2>&1

ENV BD_NON_INTERACTIVE=1 \
    PLUGIN_DIR=/opt/mvp-plugin \
    FIXTURE_DIR=/tmp/harness-fixture

COPY . /opt/mvp-plugin
WORKDIR /tmp
ENTRYPOINT ["bash", "/opt/mvp-plugin/test/run-tests.sh"]
