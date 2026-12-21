# 平台功能全景：OCI、流式存储、观测、终端与插件

除核心推理网关与调度外，KStack 完整覆盖 **52 个控制台页面**与 **402 条控制面 REST / SSE / WebSocket 接口**，提供开箱即用的生产级 GPU 集群运维体验。

![Agent 双协议隧道、P2P 与 O(1) 流式存储](../diagrams/svg/zh/agent-tunnel-p2p.svg)

## 1. OCI v2 镜像分发与拉取代理（`oci_registry.k`）

- **真实 OCI v2 校验缓存**：原生 TLS 1.3 拉取 Manifest 与 Blob 层，执行真实 **SHA-256 Digest 校验**（绝无全零伪造摘要），自动处理 **401 Bearer Token 续期**，镜像源凭证统一 AEAD 加密存储。
- **拉取代理与跨节点同步**：支持拉取源规则、镜像代理池、同步组、归档包预览，并通过 Agent Hub 向远端节点下发真实 `image.pull` / `image.inspect` / `image.remove` RPC。

## 2. O(1)-RAM 大文件流式存储与安全文件浏览（`storage_ops.k`）

- **>1 MiB O(1) 内存流式上传**：`http_runtime.k` 自动拦截超过 1 MiB 的 `PUT /api/v1/storages/{id}/files/upload`，在执行完整鉴权与 Admin RBAC 后支持 `Expect: 100-continue`，以固定 **256 KiB** 缓冲区边落盘边计算实时 SHA-256，彻底突破 64 MiB HTTP 缓冲上限。
- **O(1) `fseeko` HTTP 206 Range 下载**：通过跨平台 POSIX stdio FFI（`libSystem.B.dylib` / `libc.so.6` / `libc.so`）实现常数时间随机偏移读取、后缀 Range（`bytes=-N`）及 `416 Range Not Satisfiable`（**Z3 定理 #15、#45**），异步下载池有界限制 `MAX_STORAGE_DL=16`。
- **路径沙箱与容量守卫**：严格 `realpath` + `valid_root` 约束彻底防符号链接逃逸（**Z3 定理 #11、#30**）；`storage_reserve_free_bytes` 在磁盘写满前以 `507` 拦截（**Z3 定理 #35**）；`DELETE /api/v1/storages/{id}/cache` 真实删除磁盘 `.part`/`.tmp`/`.cache` 文件并返回精确释放字节数。

## 3. 实时可观测性、事件总线与诊断包（`observability_ops.k`、`event_bus.k`）

- **持久化事件总线（`/api/v1/events`）**：真正的长连接 SSE 事件推送，支持 `Last-Event-ID` 断点补发、单调递增序列号与 **200 ms 单客户端写超时**（防慢客户端阻塞广播，受 `EventBusReserveSlot.tla` 守护）。
- **实时容器 / Pod 日志流（`/api/v1/instances/{uuid}/logs`）**：支持本地运行时与远端 Agent `logtail` 流式实时跟踪（并发上限 `MAX_LOG_FOLLOW=64`）。
- **精确 SQL 统计与 TSDB 维护**：采用 `COUNT(*) + LIMIT 1 OFFSET k` 精确分位数查询（突破 2000 行截断，**Z3 定理 #42**）与 DESC 子查询防图表冻结；后台维护线程每 30s 采集本地 GPU 指标、按 `data_retention` 清理 `kstack_sched_events` / `kstack_requests` 并执行 `PRAGMA incremental_vacuum` 与 `wal_checkpoint(TRUNCATE)`。
- **Prometheus、OTLP 与诊断包**：原生暴露 `/metrics`，支持自定义密钥头隔离的周期 OTLP 推送，支持一键打包下载真实 `.tar.gz` 集群诊断归档。

## 4. WebSocket POSIX PTY 宿主机与容器终端（`terminal_ws.k` & `agent.k`）

- 基于真实内核 POSIX PTY（`openpty` + `TIOCSWINSZ` 窗口缩放），同时支持**宿主机 Shell**与**容器内 `exec -it <container> <shell>`**。
- 统一采用 **Go `proto/terminal.go` 二进制帧协议**（`[type:1B][len:u16be][payload]`），叠加防 CSWSH `Origin` 校验、Admin RBAC、单节点/全局会话配额（**Z3 定理 #33**）、空闲超时、`0700` PTY 桥权限与 `SIGKILL`/`waitpid` 僵尸回收。

## 5. 流式 AI 运维诊断助手（`ai_assistant.k`）

- 实时读取集群节点状态、GPU 显存水位与部署异常作为真实诊断上下文；
- 支持多轮 `history` 对话透传、原生 TLS 1.3 SSE 流式回答（60s 上游超时）、结构化异常洞察与显存匹配建议。

## 6. 环境隔离插件托管平台（`plugin_host.k`）

- 完整支持 16 条插件生命周期路由（目录、安装、启停、重启、升级、回滚、日志、覆写、Prometheus 指标与动态 `/console/manifest`）；
- 插件运行于**剥离服务端密钥环境变量的隔离子进程**中，严格拒绝插件 ID 路径穿越与 Shell 注入。
