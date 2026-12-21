# Pure-K KStack Production Cutover, Packaging & Rollback Guide

## 1. Build Release Bundle (Offline, Reproducible)

Run on the target OS/arch (Linux `x86_64` / `aarch64` or macOS `arm64`):

```bash
make package-kstack
```

Produces `.build/dist/kstack-<os>-<arch>.tar.gz` and `.build/dist/kstack-<os>-<arch>.tar.gz.sha256` containing:
- `bin/stack-models` — Pure-K control plane, OpenAI `/v1/*` gateway, Agent Hub, scheduler & TSDB
- `bin/kstack-agent` — Pure-K node daemon (WS multiplexed tunnel, PTY, P2P relay, 7-vendor accelerator probe)
- `bin/kstack-web` — Static console server + installer endpoint
- `bin/kstack-migrate.sh` — Turnkey zero-downtime Go -> Pure-K shadow verifier, cutover, post-cutover `verify-live` gate & verified rollback tool
- `etc/server.env.example`, `etc/agent.env.example` — Production environment templates
- `systemd/kstack-server.service`, `systemd/kstack-agent.service`
- `SHA256SUMS` — Per-file SHA-256 verification manifest

## 2. Verify Integrity Before Install

```bash
sha256sum -c kstack-<os>-<arch>.tar.gz.sha256   # macOS: shasum -a 256 -c
tar -xzf kstack-<os>-<arch>.tar.gz
cd kstack-<os>-<arch> && sha256sum -c SHA256SUMS
```

## 3. Turnkey Zero-Downtime Cutover (Replacing Go KStack)

> **Zero-Downtime Rolling Cutover Supported**:
> - Existing Go `gw-...` Argon2id API keys work natively on `/v1/*` without reissuance (transparently upgraded to O(1) SHA-256 on first auth).
> - Running GPU inference containers stay untouched; Pure-K immediately takes over traffic via migrated `kstack_instance_endpoints`.
> - Pure-K `stack-models` natively auto-detects and serves **both** legacy Go agents (`yamux` v0 + `internal/proto`) and Pure-K `kstack-agent` (`agent_mux`) simultaneously on `/api/v1/agent/connect`, allowing node-by-node agent rollout.

1. **Step 1 — Read-only shadow pre-flight (zero impact on live Go server)**:
   ```bash
   ./bin/kstack-migrate.sh shadow-verify \
     --go-db /opt/gpuworks/server/data/gpuworks.db \
     --stack-bin ./bin/stack-models
   ```
   Takes a strictly read-only SQLite online backup, runs `stack-models adopt-go`, boots an isolated shadow Pure-K control plane, verifies all 16 `/api/v1/*` endpoints match production counts, and confirms 2nd-boot idempotency.

2. **Step 2 — Stop legacy Go server only (leave running GPU containers & agents untouched), snapshot & adopt DB**:
   ```bash
   systemctl stop gpuworks-server   # or your legacy Go KStack unit
   ./bin/kstack-migrate.sh cutover \
     --go-db /opt/gpuworks/server/data/gpuworks.db \
     --backup-dir /var/backups/kstack-cutover \
     --stack-bin ./bin/stack-models
   ```
   Writes a SHA-256 verified SQLite online backup (`LATEST_BACKUP`) and runs `stack-models adopt-go` non-destructively (Go tables are never modified or dropped).

3. **Step 3 — Provision system user/dirs, install binaries & start Pure-K control plane on the same port/DB**:
   ```bash
   id -u kstack >/dev/null 2>&1 || useradd -r -s /sbin/nologin -d /var/lib/kstack kstack
   install -d -m 0750 -o kstack -g kstack /var/lib/kstack /var/log/kstack /var/lib/kstack/ssh-keys /var/lib/kstack/upgrades
   install -d -m 0700 /var/lib/kstack-agent /usr/local/share/kstack/ui
   install -m 0755 bin/stack-models bin/kstack-agent bin/kstack-web bin/kstack-migrate.sh /usr/local/bin/
   cp -R share/ui/. /usr/local/share/kstack/ui/
   install -m 0644 systemd/kstack-server.service /etc/systemd/system/
   install -d -m 0750 -o root -g kstack /etc/kstack && cp -n etc/server.env.example /etc/kstack/server.env
   # Edit /etc/kstack/server.env to replace REPLACE_WITH_* with real 64-hex secrets (`openssl rand -hex 32`)
   chmod 0640 /etc/kstack/server.env && chown root:kstack /etc/kstack/server.env
   systemctl daemon-reload && systemctl enable --now kstack-server
   kstack-migrate.sh verify-live \
     --url http://127.0.0.1:${KSTACK_MODELS_PORT:-14188} \
     --account-key "${KSTACK_ACCOUNT_KEY}" \
     --expect-online-nodes 1 --expect-models 1
   ```
   Existing Go agents reconnect automatically using Go's original `nodes.token_hash`.

4. **Step 4 — Rolling node-by-node `kstack-agent` replacement**:
   Install `systemd/kstack-agent.service` + `/etc/kstack/agent.env` per GPU node, verify `agent_connected: true`, `/api/v1/nodes/{uuid}/doctor`, live GPU telemetry in `/api/v1/gpus`, and live `net.topology`.

## 4. Verified 30-Second Rollback Procedure

```bash
systemctl stop kstack-server
kstack-migrate.sh rollback \
  --go-db /opt/gpuworks/server/data/gpuworks.db \
  --backup-dir /var/backups/kstack-cutover
systemctl start gpuworks-server  # restores previous Go KStack server with zero GPU container interruption
```
