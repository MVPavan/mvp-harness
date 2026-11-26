# Clean-room image for the harness plugin's Tier-1 suite.
# Installs only what a fresh machine needs (git, PyYAML for doctor's pointer check,
# beads), copies the plugin, and runs the suite as an unprivileged user (root
# ignores file modes, which the suite's permission cases rely on). No Claude Code
# account required.
#   docker build -f plugins/mvp-plugin/test/Dockerfile -t mvp-plugin-test plugins/mvp-plugin
#   docker run --rm mvp-plugin-test
FROM node:22-bookworm

RUN apt-get update -qq \
 && apt-get install -y -qq git ca-certificates python3-yaml >/dev/null \
 && rm -rf /var/lib/apt/lists/*

# Beads — the one external tool /mvp-plugin:adopt needs (≥ 1.1: the SessionStart
# hook uses `bd prime --hook-json`). codex CLI is intentionally omitted: doctor
# only WARNs for it.
RUN npm install -g @beads/bd >/dev/null 2>&1

ENV BD_NON_INTERACTIVE=1 \
    PLUGIN_DIR=/opt/mvp-plugin \
    FIXTURE_DIR=/tmp/harness-fixture

COPY . /opt/mvp-plugin
# A working tree's files can be mode 600 (the publisher writes through mktemp);
# a clone would give 644, so make the copy readable as a clone would be.
RUN chmod -R a+rX /opt/mvp-plugin && useradd -m tester
USER tester
WORKDIR /tmp
ENTRYPOINT ["bash", "/opt/mvp-plugin/test/run-tests.sh"]
