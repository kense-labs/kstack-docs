# OpenAI `/v1/*` 数据面网关

KStack 在 [`v1_gateway.k`](../../src/application/v1_gateway.k) 与 [`upstream_client.k`](../../src/infrastructure/upstream_client.k) 中实现了 **35 个真实数据面端点**，全面兼容 OpenAI、Anthropic、Realtime WebSocket、异步 Batch 与 MCP JSON-RPC 2.0 生态；**零静态 Mock 降级**（无健康上游时严格返回 `404` / `503` / `502` 标准 OpenAI 错误体）。

## 1. 全量 35 个 `/v1/*` 端点矩阵

| 类别 | 端点列表 | 流式与协议细节 |
| :--- | :--- | :--- |
| **基础与发现** | `GET /v1/healthz`、`GET /v1/openapi.json`、`GET /v1/models` | 按 API Key 授权范围过滤可见模型，提供 OpenAPI 3.0.3 规范 |
| **对话、补全与推理** | `POST /v1/chat/completions`、`POST /v1/completions`、`POST /v1/responses`、`POST /v1/messages` | 真 Chunked SSE 逐 Token 透传、自动注入 `stream_options.include_usage`、解析 `/v1/responses` 与 Anthropic `/v1/messages` Token 用量、2 MiB 单行防 OOM 上限 |
| **检索与分词** | `POST /v1/embeddings`、`POST /v1/rerank`、`POST /v1/tokenize`、`POST /v1/detokenize` | 分词端点受部署级 `tokenize_enabled` 开关保护 |
| **语音（ASR & TTS）** | `POST /v1/audio/speech`、`POST /v1/audio/transcriptions`、`GET /v1/audio/voices` | Multipart 表单提取 `model` 字段、二进制音频流透传、转发前自动剥离路由参数 `?model=` |
| **图像与视频** | `POST /v1/images/generations`、`POST /v1/images/edits`、`POST/GET/DELETE /v1/videos`、`GET /v1/videos/{id}/content`、`POST /v1/videos/sync` | 支持 Multipart 图像编辑、持久化视频任务状态追踪与二进制流式下载 |
| **实时多模态语音** | `GET /v1/realtime` | 原生 RFC 6455 WebSocket 升级与双向分离转发，支持 `ws://` 与 TLS `wss://` 上游（`MAX_REALTIME_WS=64`） |
| **异步文件与批处理** | `GET/POST/DELETE /v1/files`、`GET /v1/files/{id}/content`、`GET/POST /v1/batches`、`POST /v1/batches/{id}/cancel` | 支持 Multipart/JSON 上传 JSONL 与逐行 Checkpoint 幂等异步批处理 |
| **MCP 与心跳** | `POST /v1/mcp`、`POST /v1/systemone`、`POST /v1/agent/heartbeat` | 只读 MCP JSON-RPC 2.0（受 `mcp_enabled` 控制）；节点 `X-Agent-Token` 认证心跳 |

## 2. 真流式 Chunked SSE 与实时观测

- **零缓冲逐 Token 透传**：`upstream_client.k` 增量解码上游 RFC 9112 Chunked 响应，并在 16-Worker 独立 SSE 池内即时写回 `client_sock`；通过 `net::poll_multi` 实时感知客户端 TCP 断开并立即终止上游推理，避免无效算力消耗。
- **真实延迟与计费采集**：精准统计 `ttft_ms`、`tpot_ms`、`e2e_ms`、`prompt_tokens` 与 `completion_tokens`，写入 TSDB（`kstack_requests`）并在 Kense OS 内签发 KBill 计费凭证。
- **透传协议头与查询参数**：原生透传 `anthropic-version`、`OpenAI-Beta`、`Content-Encoding` 以及除 `model=` 外的其余上游查询参数。

## 3. 数据面纵深安全防护

1. **API Key 鉴权与范围隔离**：同时兼容 KStack O(1) SHA-256 密钥与旧版 Go `gw-...` Argon2id 密钥（支持 `security_settings.inference_open_access` 策略）。受限 API Key（`restricted: true`）严格拒绝访问无模型范围约束的 `/v1/mcp`、`/v1/files`、`/v1/batches`、`/v1/videos`（返回 `403`）。
2. **DNS 解析后全 IP 二次校验防 SSRF**：`upstream_client::resolve_and_validate_ip()` 解析域名后，逐条校验全部 `\n` 分隔的 IPv4 / IPv6 / 短 IP / IPv4 映射 IPv6（`0::ffff:...`）是否通过 `outbound_policy` 与 `access_policy` 联合策略，随后直接通过 `net::connect_ip()` 绑定连接，彻底免疫 DNS Rebinding 攻击。
