# Quick Start & Zero-Downtime Go Cutover

KStack can be launched in three ways: **local full-stack development via KAct**, **standalone offline production bundle**, or **zero-downtime rolling cutover replacing an existing Go KStack cluster**.

## 1. Local Full-Stack Development (`kact`)

Inside the Kense OS monorepo, start KStack together with KAuth SSO, KPolicy RBAC, KBill metering, K3s, and the live console UI:

```bash
kact up -f kact.kstack.kcl
# Console UI:  http://127.0.0.1:18080/kstack/
# OpenAI API:  http://127.0.0.1:18080/v1/models
```

## 2. Build Offline Reproducible Release Bundle

Build all three production binaries (`stack-models`, `kstack-agent`, `kstack-web`), the embedded console UI, systemd units, environment templates, `kstack-migrate.sh`, and `SHA256SUMS` (never bundling dev-only `stack-bootstrap`):

```bash
make package-kstack
sha256sum -c .build/dist/kstack-<os>-<arch>.tar.gz.sha256
tar -xzf .build/dist/kstack-<os>-<arch>.tar.gz
cd kstack-<os>-<arch> && sha256sum -c SHA256SUMS
```

| Artifact | Purpose |
| :--- | :--- |
| `bin/stack-models` | Pure-K control plane (402 routes), OpenAI `/v1/*` gateway (35 endpoints), Agent Hub, scheduler & TSDB |
| `bin/kstack-agent` | Pure-K node daemon (`wss://` tunnel, 54 RPC/streams, POSIX PTY, P2P relay, 7-vendor hardware probe) |
| `bin/kstack-web` | Standalone static console server & `/install.sh` node bootstrapper |
| `bin/kstack-migrate.sh` | Turnkey `shadow-verify`, `cutover`, `verify-live`, and 30-second `rollback` tool |
| `systemd/kstack-*.service` | Hardened units (`SupplementaryGroups=docker`, `KSTACK_TOKEN_FILE`, zero CLI token exposure) |

## 3. Standalone Production Start (No External SSO Required)

To run Pure-K KStack standalone with local SQLite user management and Argon2id passwords:

```bash
export KSTACK_AUTH_MODE=standalone
export KSTACK_ENCRYPTION_KEY="$(openssl rand -hex 32)"
export KSTACK_DATABASE=/var/lib/kstack/kstack.db
export KSTACK_MODELS_PORT=14188
./bin/stack-models
```

Enroll a GPU node with `kstack-agent` using a `0600` token file (never passing secrets on the process command line):

```bash
install -m 0600 /dev/null /etc/kstack/agent.token
printf '%s' "$NODE_TOKEN" > /etc/kstack/agent.token
KSTACK_TOKEN_FILE=/etc/kstack/agent.token \
  ./bin/kstack-agent --server https://kstack.example.com --node-uuid "$NODE_UUID" --state-dir /var/lib/kstack-agent
```

## 4. Zero-Downtime Rolling Cutover from Go KStack

Pure-K KStack is wire- and schema-compatible with legacy Go KStack:

- **Existing `gw-...` Argon2id API keys** continue authenticating on `/v1/*` without reissuance (transparently upgraded to O(1) SHA-256 on first auth).
- **Encrypted `enc:v1:` secrets** from Go KStack are decrypted natively via Pure-K AES-256-GCM and re-sealed with dedicated `KSTACK_ENCRYPTION_KEY` (`enc:k1:`).
- **Live GPU containers stay untouched**; Pure-K takes over traffic immediately via migrated `kstack_instance_endpoints`.
- **Mixed-fleet agents**: `stack-models` automatically detects both legacy Go agents (`yamux` v0 + `internal/proto`) and Pure-K `kstack-agent` (`agent_mux`) on `/api/v1/agent/connect`, allowing node-by-node agent rollout.

```bash
# Step 1: Read-only shadow verification (zero impact on live Go KStack)
./bin/kstack-migrate.sh shadow-verify \
  --go-db /opt/gpuworks/server/data/gpuworks.db \
  --stack-bin ./bin/stack-models

# Step 2: Stop legacy Go server only (keep GPU containers & agents running) and adopt DB
systemctl stop gpuworks-server
./bin/kstack-migrate.sh cutover \
  --go-db /opt/gpuworks/server/data/gpuworks.db \
  --backup-dir /var/backups/kstack-cutover \
  --stack-bin ./bin/stack-models

# Step 3: Start Pure-K control plane & run live acceptance check
systemctl enable --now kstack-server
./bin/kstack-migrate.sh verify-live \
  --url http://127.0.0.1:14188 \
  --account-key "$KSTACK_ACCOUNT_KEY" \
  --expect-online-nodes 1 --expect-models 1
```

### Verified 30-Second Rollback

```bash
systemctl stop kstack-server
./bin/kstack-migrate.sh rollback \
  --go-db /opt/gpuworks/server/data/gpuworks.db \
  --backup-dir /var/backups/kstack-cutover
systemctl start gpuworks-server
```

See also the full operator checklist in [packaging/DEPLOY.md](../packaging/DEPLOY.md).
