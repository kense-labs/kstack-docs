# 形式化验证、安全对抗与性能实测

KStack 将生产正确性固化为全自动 Fail-Closed 工程门禁——融合 **TLC TLA+ 模型检验**、**Z3 SMT 数学证明**、**Tier 1–5 安全对抗套件**、**Go vs 纯 K 双轨契约比对**、**60 秒混沌压测** 与 **100% 实时 Chromium 浏览器端到端验收**。

![形式化验证与全栈质量门禁矩阵](../diagrams/svg/zh/formal-verification-matrix.svg)

## 1. 形式化验证全景

| 验证层级 | 工具 / 门禁 | 实测覆盖度 |
| :--- | :--- | :--- |
| **TLA+ 模型检验** | `scripts/model-check.sh`（TLC 2.19） | **86 套 KStack 专属 TLA+ 规约**、**400 条不变式**、**351 个 KStack 负反例**（全仓 359 模型、986 反例，0 失败） |
| **Z3 SMT 数学证明** | `scripts/verify_stack_runtime.py` | **48 项 Z3 运行时边界证明**，覆盖显存拟合、SSRF IPv4/IPv6、RBAC 与令牌格、HTTP 206 Range、16 MiB Arena、Batch Checkpoint 守恒 |
| **形式化溯源门禁** | `scripts/check-kstack-formal-traceability.py` | **86/86 `.tla` + `.cfg`**、**40 份源码行锚定规约** — **100% 自动溯源通过** |

### 重点源码锚定 TLA+ 规约（支持站内高亮直阅）

- [`KStackRbacAdminBoundary.tla`](../../specs/tla/KStackRbacAdminBoundary.tla) — Fail-Closed RBAC 管理员边界与 `read < write < admin` 平台令牌权限格
- [`HttpDetachTidSafety.tla`](../../specs/tla/HttpDetachTidSafety.tla) & [`HttpReactorDetachSafety.tla`](../../specs/tla/HttpReactorDetachSafety.tla) — `(tid, fd)` 所有权分离防跨线程双击关闭与连接串话
- [`WakeSingleFlightWaiters.tla`](../../specs/tla/WakeSingleFlightWaiters.tla) & [`ReplicaHealthRecovery.tla`](../../specs/tla/ReplicaHealthRecovery.tla) — 单飞 Wake-on-Request、活跃等待者超时保护与发包后防重复 POST 重放
- [`BatchCheckpointIdempotency.tla`](../../specs/tla/BatchCheckpointIdempotency.tla) — 批处理崩溃恢复逐行 Checkpoint 幂等性与防虚假完成
- [`AgentHubSessionFencing.tla`](../../specs/tla/AgentHubSessionFencing.tla) & [`EventBusReserveSlot.tla`](../../specs/tla/EventBusReserveSlot.tla) — 重连会话围栏、256 KiB yamux 流控窗口与有界 SSE 订阅槽

## 2. 纵深安全与对抗门禁

| 门禁套件 | 执行命令 | 验证结果 |
| :--- | :--- | :--- |
| **静态零动态 SQL 门禁** | `python3 -B scripts/check-kstack-sql-safety.py` | **扫描 185 个 K 源文件，0 处动态 SQL 拼接** |
| **Tier 1–5 生产对抗加固** | `python3 -B scripts/check-kstack-prod-hardening.py` | **29/29 PASS**（RBAC、令牌格、配置白名单、SSRF DNS 防重绑定、AEAD 加密、O(1) 上传与 206/416、受限 API Key、云 ext_id 防注入、systemd 审计） |
| **安全边界模糊测试** | `python3 -B scripts/check-kstack-security-fuzz.py` | **5/5 套件（50+ 对抗向量）100% PASS** |

## 3. 全栈 E2E、双轨契约、混沌与性能实测

| 验证套件 | 覆盖范围 | 实测数据 |
| :--- | :--- | :--- |
| **实时 Chromium 100% E2E**（`check-kstack-full.py` + `check-kstack-e2e-100pct.py`） | 真实 KAuth + KPolicy + KStack + `kstack-agent` + PTY + SSE Playground | **52/52 路由（100%）**、**133/133 交互组件（100%）**、**77/77 DTO 校验**、827 次 API 响应、243 次真实 UI 点击、**0 错误** |
| **后端全矩阵 E2E**（`check-kstack-full-matrix.py`） | 全量控制面、数据面与 Agent 协议 | **402/402 CP + 35/35 `/v1/*` + 54/54 Agent（100%）PASS** |
| **Go vs 纯 K 双轨契约**（`check-kstack-dual-track.py`） | 与真实 Go 版 KStack 同输入逐字段比对 | **9/9 章节 PASS**（93 GET + 29 `/v1/*` + 21 列表 + 17 详情，0 Go 专属字段缺失） |
| **Go 混合互通与活迁移**（`check-kstack-go-agent-interop.py`、`check-kstack-live-migration.py`） | 混合 Go `yamux` v0 舰队 + 影子核验 + 切流 + 回滚 | **5/5 互通 PASS** · **8/8 活迁移与回滚 PASS** |
| **高规模性能与 100 路 WAL**（`check-kstack-perf.py`） | 50 节点 / 400 卡 / 80 部署 / 1 万请求 / 1 万日志 | **5/5 PASS**：13/13 `USING INDEX`，P50 **0.5–5.0 ms**，SSE 开销 **1.5 ms**，100 路 WAL **0 `SQLITE_BUSY`** |
| **混沌与 60s 混合压测**（`check-kstack-chaos.py`、`check-kstack-soak.py`） | 60s 持续压测、24 路 SSE + 8 路 TCP RST、4 节点 SIGKILL 重连 | **16,430 ops 0 错误 0 FD 泄漏**，稳态内存 **34.7 MB RSS** |

完整 514 项路由、端点、Agent RPC、加速卡与云厂商逐条核验记录请查阅 [PARITY_MATRIX.md](../../PARITY_MATRIX.md)。
