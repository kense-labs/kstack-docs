# 推理策略、副本路由、PD 分离与弹性调度

KStack 将**副本级智能路由**、**Prefill-Decode（PD）分离推理**、**多节点显存放置与优先级让位**以及**休眠 / Wake-on-Request 按需单飞唤醒**融合为同一套经形式化验证的生产推理调度闭环。

![推理路由与 PD 分离流水线](../diagrams/svg/zh/inference-routing-pd.svg)

## 1. 副本级路由策略（`route_selector.k`）

每个部署均可独立配置 `routing_policy`，所有轮询计数与 `in_flight` 并发负载均由内存无锁原子表维护（`serving_ops.k`），彻底消除 SQLite 写放大与进程崩溃导致的并发计数泄漏：

| 路由策略 | 核心算法 | 最佳适用场景 | 核心收益 |
| :--- | :--- | :--- | :--- |
| **`round_robin`** | 无锁原子递增 `fetch_add(1) % N` | 长度均匀的短对话、Embedding、图像生成 | 零锁 O(1) 均匀分发 |
| **`least_load`** | 优先挑选实时 `in_flight` 最小的健康副本 | 输出长度差异极大的推理模型与长文本生成 | 消除长输出任务导致的队头阻塞 |
| **`prefix_cache`** | **4096B Rendezvous（HRW）一致性哈希**（支持 `X-KStack-Affinity-Key` / `X-GPUWorks-Affinity-Key`） | 多轮对话、长 System Prompt RAG、Coding Agent、vLLM APC / SGLang RadixAttention | 最大化 KV Cache 命中率，扩缩容时最小化缓存抖动 |
| **`pd_disagg`** | 拆分独立 Prefill 池与 Decode 候选池（最多 16 候选） | 高并发长上下文 LLM 与深度推理模型 | 彻底消除长 Prompt Prefill 抢占 Decode TPOT 延迟 |

### 亲和键与安全发包前容错

- 客户端可通过 `X-KStack-Affinity-Key`（兼容 Go `X-GPUWorks-Affinity-Key`）显式指定会话或代码库亲和键。
- **仅在发包前自动故障转移**：`v1_gateway.k` 仅在建连/TLS 握手失败（`-2`）或幂等 `GET` 读错时标记实例 `unhealthy` 并切换下一个健康副本；对已发送请求体的非幂等 `POST` **绝不盲目重试**（受 `ReplicaHealthRecovery.tla` 守护）。
- **可观测响应头**：每次转发均注入 `X-KStack-Routing`、`X-KStack-Instance`（PD 模式附带 `X-KStack-PD-Prefill`）。

<a id="pd-disaggregation"></a>

## 2. Prefill-Decode（PD）分离推理

大模型推理中，Prefill 阶段属于计算密集型（Compute-Bound），而 Decode 阶段属于显存带宽密集型（Memory-Bandwidth-Bound）。混跑会导致高并发下 TPOT 严重抖动。KStack 在 `v1_gateway.k` 中原生支持**两种主流 PD 分离协议**：

### 模式 A：vLLM 两阶段顺序 KV 移交（Sequential KV Handoff）
1. 请求入口先由 `strip_top_level_json_keys()` 剥离客户端可能伪造的 `kv_transfer_params`、`bootstrap_*`、`priority` 顶层键，防止越权注入或 Prefill 请求体产生重复键。
2. 网关向健康 **Prefill 副本** 发起 `max_tokens: 1`、`stream: false` 与 `kv_transfer_params: {"do_remote_decode": true, "do_remote_prefill": false}` 的首阶段计算。
3. 若 Prefill 返回 `4xx` 客户端错误，原样透传状态码与错误体，不误吞为 502。
4. 提取 Prefill 返回的 `kv_transfer_params` 注入请求体，转发至健康 **Decode 副本** 开启真 Chunked SSE 逐 Token 流式输出。

### 模式 B：SGLang 并发 Bootstrap Room PD 分离
1. 为每次推理生成全局唯一 `bootstrap_room` 并绑定 Prefill 副本的 `bootstrap_host` 与 `bootstrap_port`。
2. 后台并发线程 `sglang_prefill_worker` 触发 Prefill 计算，主链路同步发起 Decode 请求。
3. Decode 副本通过 RDMA / Mooncake / NIXL 直接拉取 Prefill 产出的 KV Cache 并即时流式返回 Token。

## 3. 多节点放置调度与让位抢占

![调度放置、让位与休眠唤醒状态机](../diagrams/svg/zh/scheduling-sleep-wake.svg)

### 节点放置策略（`scheduler_plan.k`）

| 策略 | 调度语义 | 适用场景 |
| :--- | :--- | :--- |
| **`spread`** | 优先选择剩余可用显存最多的在线节点 | 多副本高可用生产服务，分散故障域 |
| **`pack`** | 紧凑装箱，优先填满最小满足显存需求的节点 | 小模型集中部署，为大参数 TP=8 模型留出整机空卡 |
| **`dedicated`** | 独占目标节点，拒绝与其他部署共享 GPU | 严格低延迟 SLA 或性能压测任务 |

### 让位与优先级抢占（`sleep_wake.k`）

当高优部署因集群显存缺口无法直接放置时，`scheduler_plan::select_yield_victim` 在可让位低优部署中挑选显存缺口最小的牺牲者：

- **可让位策略**：`evict`、`stop`、`sleep`、`preempt`、`yield_on_demand`、`idle`、`timeslice`、`anytime`。
- **受保护策略**：`none`、`never` — **绝对禁止**被驱逐或休眠抢占。
- **优先级分级**：支持在 `/api/v1/priority-classes` 配置优先级类别，按 API Key 绑定默认优先级（`PUT /api/v1/apikeys/{id}/priority`），或按请求通过 `X-KStack-Priority-Class` / `X-GPUWorks-Priority-Class` 指定。

## 4. 休眠卸载、Cron 计划与单飞 Wake-on-Request

兼顾集群显存利用率与业务随时可用性：

1. **手动 / Cron 定时休眠唤醒**：支持一键调用引擎 `/sleep` 卸载权重释放显存，或配置 5 字段 Cron 定时计划（`/api/v1/deployments/{id}/schedules`，由 **Z3 定理 #23** 证明 tick 幂等性）。
2. **单飞按需唤醒（`serving_ops.k::ensure_awake_for_request`）**：
   - 当首个推理请求命中 `sleeping` 部署时，原子置位 `waking` 并并发唤醒该部署下**全部**休眠副本；
   - 后续并发请求自动挂起汇入同一等待队列，绝不产生重复 `/wake_up` 风暴；
   - 以 **250 ms 退避轮询** 探活，默认等待 **120 秒**（最高支持 **600 秒**）；
   - **Waiter-Safe 超时防误回退**：单个请求超时仅在 `other_waiters == 0` 时才允许将状态回退为 `sleeping`，已由 [`WakeSingleFlightWaiters.tla`](../../specs/tla/WakeSingleFlightWaiters.tla) 形式化证明。

## 5. 幂等异步批处理与并发压测引擎

- **逐行 Checkpoint 异步批处理（`/v1/batches`，`batch_worker.k`）**：后台队列原样转发每行 JSONL 请求体（120s 上游超时），实时持久化已完成/失败进度与部分输出文件；服务重启或取消时自动按 `skip_done = completed + failed` 断点续跑，绝不重复计费执行（由 [`BatchCheckpointIdempotency.tla`](../../specs/tla/BatchCheckpointIdempotency.tla) 与 **Z3 定理 #48** 证明）。
- **真实并发压测引擎（`/api/v1/benchmarks`，`benchmark_worker.k`）**：从已导入真实数据集（`kstack_benchmark_assets`）加载 Prompt 发起真实并发 HTTP 压测，基于 `kstack_benchmark_requests` 精确统计 `avg/p50/p95/p99` TTFT、TPOT、E2E、真实 ISL/OSL、吞吐与错误数，零写死常量。
