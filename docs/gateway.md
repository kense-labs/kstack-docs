# OpenAI `/v1/*` Data Plane Gateway

KStack exposes **35 real OpenAI-, Anthropic-, Realtime-, Batch-, and MCP-compatible endpoints** under `/v1/*` inside [`v1_gateway.k`](../src/application/v1_gateway.k) and [`upstream_client.k`](../src/infrastructure/upstream_client.k), with **zero static mock fallbacks** (returning exact `404` / `503` / `502` OpenAI error envelopes if no healthy backend exists).

## 1. Full `/v1/*` Endpoint Matrix (35/35 REAL)

| Group | Endpoints | Streaming & Protocol Notes |
| :--- | :--- | :--- |
| **Core & Discovery** | `GET /v1/healthz`, `GET /v1/openapi.json`, `GET /v1/models` | API-key scoped model visibility + OpenAPI 3.0.3 schema |
| **Chat, Text & Reasoning** | `POST /v1/chat/completions`, `POST /v1/completions`, `POST /v1/responses`, `POST /v1/messages` | True chunked SSE passthrough, auto `stream_options.include_usage`, `/v1/responses` & Anthropic `/v1/messages` SSE usage parsing, 2 MiB line cap |
| **Retrieval & Tokenization** | `POST /v1/embeddings`, `POST /v1/rerank`, `POST /v1/tokenize`, `POST /v1/detokenize` | Tokenize/detokenize gated by deployment `tokenize_enabled` flag |
| **Audio (ASR & TTS)** | `POST /v1/audio/speech`, `POST /v1/audio/transcriptions`, `GET /v1/audio/voices` | Multipart model field extraction, binary streaming proxy, `?model=` routing param stripped before forwarding |
| **Images & Videos** | `POST /v1/images/generations`, `POST /v1/images/edits`, `POST/GET/DELETE /v1/videos`, `GET /v1/videos/{id}/content`, `POST /v1/videos/sync` | Multipart edits, persistent video lifecycle table + binary content streaming + JSON-escaped DELETE |
| **Realtime Audio/Multimodal** | `GET /v1/realtime` | Native RFC 6455 WebSocket upgrade & detached bidirectional relay supporting both `ws://` and TLS `wss://` (`MAX_REALTIME_WS=64`) |
| **Async Files & Batches** | `GET/POST/DELETE /v1/files`, `GET /v1/files/{id}/content`, `GET/POST /v1/batches`, `POST /v1/batches/{id}/cancel` | OpenAI multipart/JSON JSONL upload + checkpointed async `batch_worker.k` |
| **Agent & MCP** | `POST /v1/mcp`, `POST /v1/systemone`, `POST /v1/agent/heartbeat` | Read-only MCP JSON-RPC 2.0 gated by `mcp_enabled`; authenticated per-node `X-Agent-Token` heartbeat |

## 2. True Chunked SSE & Telemetry Pipeline

- **Zero-Buffering Token Streaming**: `upstream_client.k` incrementally decodes upstream RFC 9112 chunked transfer encoding and writes each SSE frame directly to `client_sock` inside the detached 16-worker SSE pool (`KSTACK_SSE_WORKERS`), detecting client TCP disconnects immediately via `net::poll_multi`.
- **Real Metrics & Billing**: Captures exact `ttft_ms`, `tpot_ms`, `e2e_ms`, `prompt_tokens`, and `completion_tokens` across OpenAI, `/v1/responses`, and Anthropic `/v1/messages` streams, recording to TSDB (`kstack_requests`) and emitting KBill usage receipts when running inside Kense OS.
- **Header & Query Forwarding**: Preserves `anthropic-version`, `OpenAI-Beta`, and `Content-Encoding` headers plus non-routing upstream query parameters.

## 3. Data-Plane Security Guards

1. **API Key Auth & Scoping**: Supports both O(1) SHA-256 KStack keys and legacy Go `gw-...` Argon2id keys (`security_settings.inference_open_access` toggle supported). Restricted API keys are strictly blocked (`403`) from unscoped endpoints (`/v1/mcp`, `/v1/files`, `/v1/batches`, `/v1/videos`) and unauthorized models.
2. **Post-DNS Multi-IP SSRF Protection**: `upstream_client::resolve_and_validate_ip()` resolves hostnames once, validates **every** `\n`-delimited IPv4/IPv6/short-IP/IPv4-mapped IPv6 (`0::ffff:...`) against the fail-closed conjunction of `outbound_policy` + `access_policy`, and pins the socket via `net::connect_ip()` to defeat DNS rebinding.
