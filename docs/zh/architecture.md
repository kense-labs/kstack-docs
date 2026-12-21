# 系统架构设计

KStack 采用 **100% 纯 K 语言** 实现，遵循严格的 **四层 DDD 分层架构**（`domain` -> `application` -> `infrastructure` -> `interfaces`），通过 AOT 静态编译产出三个零依赖原生二进制，无反射、无 GC STW 停顿。

![KStack 全景四层架构](../diagrams/svg/zh/kstack-architecture.svg)

## 1. 三二进制生产拓扑

| 二进制组件 | 核心职责 | 运行时特性 |
| :--- | :--- | :--- |
| **`stack-models`** | 控制面（402 条 `/api/v1/*` 路由）、OpenAI `/v1/*` 数据面网关（35 端点）、Agent Hub、调度器、OCI/模型分发、7 云与 K8s/Slurm 驱动、TSDB 与后台维护 | 事件驱动 HTTP/1.1 Keep-Alive Reactor + 16-Worker 独立 SSE 透传池 + SQLite WAL |
| **`kstack-agent`** | 部署于 GPU/NPU 节点的守护进程：WSS 双向多路复用隧道、7 厂商硬件探针、容器与镜像 RPC、POSIX PTY 终端、节点间 P2P 中继 | 单原生二进制、`KSTACK_TOKEN_FILE`、`realpath` 路径沙箱、`0700` PTY 桥 |
| **`kstack-web`** | 独立控制台 SPA 静态服务（52 路由，`@kense/ui`）、`/install.sh` 节点安装引导端点 | 极低内存开销的控制台与安装入口 |

## 2. 四层 DDD 模块划分

```text
adapters/kstack/
├── service.k                 # stack-models 入口、后台维护循环与优雅关闭
├── agent.k                   # kstack-agent 纯 K 节点守护进程（54 流/RPC、PTY、P2P）
├── web.k                     # kstack-web 独立控制台与安装服务
├── src/domain/               # 零 I/O 纯领域层（41 单测 + Z3 / TLA+ 数学验证）
│   ├── model_fit.k           # 显存 / KV 余量 / 张量并行度（TP）自动拟合
│   ├── scheduler_plan.k      # spread / pack / dedicated 放置与让位牺牲者选择
│   ├── route_selector.k      # round_robin / least_load / HRW prefix_cache / pd_disagg
│   ├── sleep_wake.k          # awake / sleeping / waking / stopping 状态机与 10 种让位策略
│   ├── upstream_url.k        # 严格 URL 解析、IPv4/IPv6/短 IP SSRF 私网分类
│   └── platform_token.k      # read < write < admin 权限格（kpt- 与 Go gwp_ 令牌）
├── src/application/          # 应用编排层与安全边界
│   ├── rest_api_v1.k         # /api/v1/* 总路由、fail-closed Admin RBAC、SSE/WS 派发
│   ├── v1_gateway.k          # OpenAI /v1/* 网关、16-Worker SSE 池、PD 分离、Batch、MCP
│   └── stack_platform.k      # Kense OS 项目级 /stack 动作桥接
├── src/infrastructure/       # 真实协议驱动、持久化与硬件 FFI
│   ├── http_runtime.k        # 自研 HTTP/1.1 Keep-Alive Reactor、(tid, fd) 分离与流式上传拦截
│   ├── upstream_client.k     # TLS 1.3 客户端、DNS 解析后全 IP SSRF 绑定、真 Chunked SSE
│   ├── engine_orchestrator.k # 6 引擎参数编译、Docker/Podman/K3s/KRun 与 Ray 多机编排
│   ├── agent_hub.k           # 双协议 WS Hub（agent_mux + Go yamux v0，MAX_AGENTS=256）
│   ├── accelerator_probe.k   # NVML v3 / Metal / ROCm / 昇腾 / 海光 / 昆仑 / PPU 驱动
│   ├── cloud_providers.k     # 7 大外部 GPU 云原生协议驱动
│   ├── hetero_clusters.k     # External K8s Secret+DaemonSet 与 Slurm HPC 纳管
│   ├── network_bench.k       # 物理 NIC / IB / RoCEv2 拓扑与全网状压测
│   ├── storage_ops.k         # O(1)-RAM 256 KiB 流式上传与 fseeko HTTP 206 Range
│   ├── oci_registry.k        # OCI v2 校验缓存、401 Bearer 续期与远程 image.pull
│   ├── model_downloader.k    # HF / ModelScope / URL / S3 断点续传与 P2P 同步
│   ├── observability_ops.k   # TSDB、精确 SQL 分位、Prometheus/OTLP、.tar.gz 诊断包
│   ├── terminal_ws.k         # Go proto/terminal.go 统一二进制 PTY WebSocket 转发
│   ├── ai_assistant.k        # 实时集群上下文流式 AI 诊断助手
│   └── plugin_host.k         # 环境变量隔离的子进程插件宿主与动态控制台清单
└── src/interfaces/           # 接入层（model_api.k、stack_web.k）
```

## 3. 高并发 Reactor 与线程模型

1. **HTTP/1.1 Keep-Alive Reactor（`http_runtime.k`）**：
   - 单连接支持 `MAX_KEEPALIVE_REQS = 1000` 次管线复用，内置 **30 秒 Slowloris 硬截止**与 **`MAX_PARKED_BYTES = 16 MiB`** 压缩缓冲区。
   - 所有长连接（`/v1/*` SSE、`/api/v1/events`、`/instances/{uuid}/logs`、WebSocket `/agent/connect`、`/terminal`、`/v1/realtime`）通过 `(tid, fd)` 二元组安全从 Reactor 剥离（由 `HttpDetachTidSafety.tla` 证明无跨线程误关 FD 与跨连接串话）。
   - 对 `PUT /api/v1/storages/{id}/files/upload` 且 `Content-Length > 1 MiB` 的大文件请求，Reactor 绕过 64 MiB 内存体缓冲，在执行完整鉴权与 Admin RBAC 后以固定 **256 KiB** O(1) 内存流式落盘并实时计算 SHA-256。
2. **独立 16-Worker SSE 透传池（`v1_gateway.k`）**：
   - 启动时预分配 16 个（可通过 `KSTACK_SSE_WORKERS` 调至最高 64）持久化 Worker 线程与 128 槽无锁环形队列，彻底避免运行时线程风暴，实现 **1.5 ms** 首包代理开销与平直 O(1) RSS。
3. **零动态 SQL 的 SQLite WAL 引擎**：
   - 全仓 **185 个 K 源码文件 0 处动态 SQL 拼接**（由静态门禁 `scripts/check-kstack-sql-safety.py` 强制校验）；核心大表查询 13/13 命中索引（`USING INDEX`），实测 **100 路并发 WAL 写入 0 次 `SQLITE_BUSY`**。
4. **双协议 Agent Hub（`agent_hub.k` + `ws_frame.k`）**：
   - 单一端点 `/api/v1/agent/connect`（`MAX_AGENTS = 256`、`MAX_UNAUTH_WS = 16` 防握手洪泛）根据首帧自动识别纯 K `agent_mux`（`KM`）与旧版 Go `yamux` v0（`0x00`），内置 256 KiB `TYPE_WINDOW_UPDATE` 流控与重连会话围栏（`AgentHubSessionFencing.tla`）。

## 4. Kense OS 原生集成与独立部署双模式

KStack 既可在 **Kense OS 全栈环境** 中与 KAuth SSO、KPolicy RBAC、KBill 计费凭证及 KAct 进程编排无缝协同（9 条 `KENSE_REPLACED` 兼容路由），也可通过 `KSTACK_AUTH_MODE=standalone` **完全独立部署**（使用本地 SQLite `users` + Argon2id + 平台令牌），一套代码与前端无缝切换。

<!-- KS_SCROLLY_WALKTHROUGH -->
