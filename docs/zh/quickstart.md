# 快速部署与 Go 版零停机平滑迁移

KStack 支持三种部署形态：**本地 KAct 全栈开发**、**独立离线生产包部署**，以及**对现有 Go 版 KStack 集群的零停机滚动替换**。

## 1. 本地 KAct 全栈启动

在 Kense OS 仓库根目录执行以下命令，一键拉起 KStack、KAuth SSO、KPolicy RBAC、KBill 计费、K3s 及实时控制台 UI：

```bash
kact up -f kact.kstack.kcl
# 控制台入口:  http://127.0.0.1:18080/kstack/
# OpenAI 网关: http://127.0.0.1:18080/v1/models
```

## 2. 构建离线可复现发布包

`make package-kstack` 会构建三个生产二进制（`stack-models`、`kstack-agent`、`kstack-web`），打包控制台 SPA、systemd 单元、环境模板、`kstack-migrate.sh` 与 `SHA256SUMS`（严格排除开发期 `stack-bootstrap`）：

```bash
make package-kstack
sha256sum -c .build/dist/kstack-<os>-<arch>.tar.gz.sha256
tar -xzf .build/dist/kstack-<os>-<arch>.tar.gz
cd kstack-<os>-<arch> && sha256sum -c SHA256SUMS
```

| 产物 | 职责说明 |
| :--- | :--- |
| `bin/stack-models` | 纯 K 控制面（402 路由）、OpenAI `/v1/*` 推理数据面（35 端点）、Agent Hub、调度器与 TSDB |
| `bin/kstack-agent` | 纯 K 节点守护进程（`wss://` 隧道、54 路 RPC/流、POSIX PTY、P2P 中继、7 厂商加速卡探针） |
| `bin/kstack-web` | 独立控制台静态服务与 `/install.sh` 节点一键安装脚本端点 |
| `bin/kstack-migrate.sh` | 一键 `shadow-verify` 影子校验、`cutover` 切流、`verify-live` 活体验收与 30 秒 `rollback` 回滚 |
| `systemd/kstack-*.service` | 加固 systemd 单元（`SupplementaryGroups=docker`、`KSTACK_TOKEN_FILE` 防命令行泄密） |

## 3. 独立模式部署（Standalone，不依赖 KPolicy/KAuth）

如需在独立服务器或私有集群中直接运行纯 K KStack，开启 `KSTACK_AUTH_MODE=standalone` 即可直接使用本地 SQLite `users` 表与 Argon2id 认证：

```bash
export KSTACK_AUTH_MODE=standalone
export KSTACK_ENCRYPTION_KEY="$(openssl rand -hex 32)"
export KSTACK_DATABASE=/var/lib/kstack/kstack.db
export KSTACK_MODELS_PORT=14188
./bin/stack-models
```

在 GPU 节点部署 `kstack-agent`（推荐使用 `0600` 权限的 `KSTACK_TOKEN_FILE`，避免命令行 `ps` 暴露令牌）：

```bash
install -m 0600 /dev/null /etc/kstack/agent.token
printf '%s' "$NODE_TOKEN" > /etc/kstack/agent.token
KSTACK_TOKEN_FILE=/etc/kstack/agent.token \
  ./bin/kstack-agent --server https://kstack.example.com --node-uuid "$NODE_UUID" --state-dir /var/lib/kstack-agent
```

## 4. 从 Go 版 KStack 零停机平滑替换

纯 K KStack 在数据库 Schema、凭证格式与 Agent 线协议上与 Go 版保持完整向后兼容：

- **存量 `gw-...` Argon2id API Key 无需重签**：首次鉴权透明通过并无缝升级为 O(1) SHA-256 哈希；同时支持 Go `gwp_` 前缀的平台令牌。
- **Go 加密密文自动解密**：内置纯 K AES-256-GCM 解密 Go `enc:v1:` 凭证，并支持使用专用 `KSTACK_ENCRYPTION_KEY`（`enc:k1:`）重加密落盘。
- **运行中 GPU 容器零中断**：切换控制面时不重启现有推理容器，纯 K 立即通过迁移后的 `kstack_instance_endpoints` 接管流量。
- **混合舰队双协议共存**：`/api/v1/agent/connect` 自动识别旧版 Go Agent（`yamux` v0 + `internal/proto`）与纯 K `kstack-agent`（`agent_mux`），支持先切控制面、再逐节点滚动升级 Agent。

```bash
# 第一步：只读影子校验（对线上 Go 服务零影响）
./bin/kstack-migrate.sh shadow-verify \
  --go-db /opt/gpuworks/server/data/gpuworks.db \
  --stack-bin ./bin/stack-models

# 第二步：仅停止 Go 控制面（保留全部推理容器与节点 Agent），备份并无损接管数据库
systemctl stop gpuworks-server
./bin/kstack-migrate.sh cutover \
  --go-db /opt/gpuworks/server/data/gpuworks.db \
  --backup-dir /var/backups/kstack-cutover \
  --stack-bin ./bin/stack-models

# 第三步：启动纯 K 控制面并执行线上验收门禁
systemctl enable --now kstack-server
./bin/kstack-migrate.sh verify-live \
  --url http://127.0.0.1:14188 \
  --account-key "$KSTACK_ACCOUNT_KEY" \
  --expect-online-nodes 1 --expect-models 1
```

### 30 秒验证回滚流程

```bash
systemctl stop kstack-server
./bin/kstack-migrate.sh rollback \
  --go-db /opt/gpuworks/server/data/gpuworks.db \
  --backup-dir /var/backups/kstack-cutover
systemctl start gpuworks-server
```

更多运维细节请参阅完整手册 [packaging/DEPLOY.md](../../packaging/DEPLOY.md)。
