#!/usr/bin/env python3
"""Generate crisp bilingual (EN / 简体中文) KStack architecture SVGs matching KUI / KBoot palette."""
import html
import os

HERE = os.path.dirname(os.path.abspath(__file__))
SVG_EN = os.path.join(HERE, "svg")
SVG_ZH = os.path.join(HERE, "svg", "zh")

BG = "#F8F6F0"
CARD = "#FDFCF9"
BORDER = "#D4CDC0"
INK = "#141413"
MUTED = "#645F56"
ACCENT = "#394DF2"
LIGHT = "#FDFCF9"


def esc(s):
    return html.escape(s, quote=True)


def svg_wrap(w, h, title, desc, body):
    return (
        '<?xml version="1.0" encoding="UTF-8"?>\n'
        f'<svg xmlns="http://www.w3.org/2000/svg" width="{w}" height="{h}" viewBox="0 0 {w} {h}" '
        'role="img" aria-labelledby="title description">\n'
        f'  <title id="title">{esc(title)}</title>\n'
        f'  <desc id="description">{esc(desc)}</desc>\n'
        f'  <rect width="{w}" height="{h}" rx="14" fill="{BG}"/>\n'
        '  <g font-family="Menlo, SFMono-Regular, Consolas, -apple-system, PingFang SC, sans-serif">\n'
        f'{body}'
        '  </g>\n'
        '</svg>\n'
    )


def header(title, subtitle, w=1000):
    return (
        f'    <rect x="36" y="24" width="{w - 72}" height="42" rx="8" fill="{INK}" stroke="none"/>\n'
        f'    <text x="54" y="51" fill="{LIGHT}" font-size="18.5" text-anchor="start" font-weight="700">{esc(title)}</text>\n'
        f'    <text x="36" y="90" fill="{MUTED}" font-size="14" text-anchor="start">{esc(subtitle)}</text>\n'
    )


def footer_banner(y, text, w=1000):
    return (
        f'    <rect x="36" y="{y}" width="{w - 72}" height="38" rx="8" fill="{ACCENT}" stroke="none"/>\n'
        f'    <text x="{w / 2:.1f}" y="{y + 24}" fill="{LIGHT}" font-size="13.5" text-anchor="middle" font-weight="600">{esc(text)}</text>\n'
    )


def box(x, y, w, h, title, lines=(), fill=CARD, stroke=BORDER, title_fill=INK, sub_fill=MUTED, title_size=14.5):
    cx = x + w / 2.0
    n = 1 + len(lines)
    top = y + (h - (n * 20)) / 2.0 + 15
    parts = [
        '    <g>',
        f'      <rect x="{x}" y="{y}" width="{w}" height="{h}" rx="8" fill="{fill}" stroke="{stroke}" stroke-width="1.2"/>',
        f'      <text x="{cx:.1f}" y="{top:.1f}" fill="{title_fill}" font-size="{title_size}" text-anchor="middle" font-weight="700">{esc(title)}</text>',
    ]
    for i, ln in enumerate(lines):
        parts.append(
            f'      <text x="{cx:.1f}" y="{top + 21 * (i + 1):.1f}" fill="{sub_fill}" font-size="12" text-anchor="middle">{esc(ln)}</text>'
        )
    parts.append('    </g>')
    return "\n".join(parts) + "\n"


def arrow_v(x, y1, y2, color=INK, dashed=False):
    dash = ' stroke-dasharray="7 5"' if dashed else ""
    d = 1 if y2 > y1 else -1
    ay = y2 - 7 * d
    return (
        f'    <path d="M{x} {y1}V{y2}" fill="none" stroke="{color}" stroke-width="1.6" stroke-linecap="round"{dash}/>\n'
        f'    <polyline points="{x - 4},{ay} {x},{y2} {x + 4},{ay}" fill="none" stroke="{color}" stroke-width="1.5" stroke-linecap="round" stroke-linejoin="round"/>\n'
    )


def arrow_h(x1, x2, y, color=INK, dashed=False):
    dash = ' stroke-dasharray="7 5"' if dashed else ""
    d = 1 if x2 > x1 else -1
    ax = x2 - 7 * d
    return (
        f'    <path d="M{x1} {y}H{x2}" fill="none" stroke="{color}" stroke-width="1.6" stroke-linecap="round"{dash}/>\n'
        f'    <polyline points="{ax},{y - 4} {x2},{y} {ax},{y + 4}" fill="none" stroke="{color}" stroke-width="1.5" stroke-linecap="round" stroke-linejoin="round"/>\n'
    )


def diagram_architecture(zh):
    t = "KSTACK · 纯 K 四层 DDD 全景架构与三二进制拓扑" if zh else "KSTACK · PURE-K 4-LAYER DDD ARCHITECTURE & 3-BINARY TOPOLOGY"
    sub = "stack-models 控制/数据面 + kstack-agent 节点守护 + kstack-web 控制台 · 505 真实接口零 Stub" if zh else "stack-models control/data plane + kstack-agent node daemon + kstack-web console · 505 REAL endpoints"
    body = header(t, sub)

    body += box(36, 112, 300, 74,
                "OpenAI / Anthropic / MCP 客户端" if zh else "OpenAI / Anthropic / MCP Clients",
                ("/v1/chat · /v1/responses · /v1/messages", "/v1/realtime (WSS) · /v1/batches · /v1/mcp"), stroke=ACCENT)
    body += box(350, 112, 300, 74,
                "kstack-web · 控制台与安装端点" if zh else "kstack-web · Console UI & Installer",
                ("52 路由 SPA · /install.sh · KAuth SSO", "KPolicy RBAC · KBill 计费凭证") if zh else ("52-route SPA · /install.sh · KAuth SSO", "KPolicy RBAC · KBill billing receipts"))
    body += box(664, 112, 300, 74,
                "运维工具与外部观测生态" if zh else "Ops, CLI & External Observability",
                ("Prometheus /metrics · OTLP Push", "WebSocket POSIX PTY · 插件沙箱") if zh else ("Prometheus /metrics · OTLP Push", "WebSocket POSIX PTY · Plugin Host"))

    body += arrow_v(186, 186, 214, ACCENT)
    body += arrow_v(500, 186, 214)
    body += arrow_v(814, 186, 214, MUTED, dashed=True)

    body += box(36, 214, 928, 86,
                "stack-models · 纯 K 控制面 + 推理数据面单二进制（HTTP Reactor + 16-Worker SSE 池）" if zh else "stack-models · Pure-K Control & Data Plane Binary (HTTP Reactor + 16-Worker SSE Pool)",
                ("Interfaces: model_api.k · rest_api_v1.k (402 路由) · v1_gateway.k (35 端点) · event_bus.k SSE",
                 "Domain: model_fit · scheduler_plan · route_selector · sleep_wake · upstream_url · platform_token") if zh else
                ("Interfaces: model_api.k · rest_api_v1.k (402 routes) · v1_gateway.k (35 endpoints) · event_bus.k SSE",
                 "Domain: model_fit · scheduler_plan · route_selector · sleep_wake · upstream_url · platform_token"),
                fill=INK, stroke=INK, title_fill=LIGHT, sub_fill="#D4CDC0")

    body += arrow_v(186, 300, 328)
    body += arrow_v(500, 300, 328, ACCENT)
    body += arrow_v(814, 300, 328)

    body += box(36, 328, 300, 102,
                "编排与分发内核" if zh else "Orchestration & Distribution",
                ("engine_orchestrator.k (6 引擎)", "oci_registry.k (OCI v2 校验缓存)", "model_downloader.k · storage_ops.k (O(1))") if zh else
                ("engine_orchestrator.k (6 engines)", "oci_registry.k (OCI v2 verified cache)", "model_downloader.k · storage_ops.k (O(1))"))
    body += box(350, 328, 300, 102,
                "Agent Hub · 双协议复用隧道" if zh else "Agent Hub · Dual-Protocol Tunnel",
                ("/api/v1/agent/connect (MAX 256)", "agent_mux (KM) + Go yamux v0 自动识别", "54 流/RPC · P2P 中继 · 灰度升级") if zh else
                ("/api/v1/agent/connect (MAX 256)", "Auto-detect agent_mux (KM) & Go yamux v0", "54 streams/RPCs · P2P relay · Canary"),
                stroke=ACCENT)
    body += box(664, 328, 300, 102,
                "持久化、云集群与可观测" if zh else "Storage, Clouds & Telemetry",
                ("SQLite WAL (0 动态 SQL · 100 并发)", "7 大云厂商 + K8s / Slurm 异构纳管", "TSDB · 诊断包 · AI 助手 · AEAD 加密") if zh else
                ("SQLite WAL (0 dynamic SQL · 100-way)", "7 Cloud APIs + K8s / Slurm enrollment", "TSDB · Diag bundle · AI · AEAD secrets"))

    body += arrow_v(186, 430, 458)
    body += arrow_v(500, 430, 458, ACCENT)
    body += arrow_v(814, 430, 458)

    body += box(36, 458, 300, 82,
                "6 大推理引擎运行时" if zh else "6 Inference Engine Runtimes",
                ("vLLM · SGLang · llama.cpp · MindIE", "kstack-embeddings · Diffusers (K3s/Docker)") if zh else
                ("vLLM · SGLang · llama.cpp · MindIE", "kstack-embeddings · Diffusers (K3s/Docker)"))
    body += box(350, 458, 300, 82,
                "kstack-agent · 7 厂商加速卡" if zh else "kstack-agent · 7 Accelerator Vendors",
                ("NVML v3 · Apple Metal · AMD ROCm", "昇腾 NPU · 海光 DCU · 昆仑 XPU · PPU") if zh else
                ("NVML v3 · Apple Metal · AMD ROCm", "Ascend NPU · Hygon DCU · Kunlun · PPU"), stroke=INK)
    body += box(664, 458, 300, 82,
                "多云与异构算力底座" if zh else "Multi-Cloud & HPC Compute Fabric",
                ("Aliyun · AutoDL · CompShare · DO", "RunPod · Vast · ZStack · K8s · Slurm"))

    body += footer_banner(560, "零反射 · 零 GC 停顿 · 34.7 MB 稳态 RSS · 86 套 TLA+ 形式化验证 · 与 Go 版 KStack 零停机无缝替换" if zh else "Zero reflection · Zero GC pauses · 34.7 MB steady RSS · 86 TLA+ specs · Drop-in replacement for Go KStack")
    return svg_wrap(1000, 620, t, sub, body)


def diagram_routing_pd(zh):
    t = "推理数据面 · 副本级智能路由、HRW 前缀缓存与 PD 分离流水线" if zh else "INFERENCE DATA PLANE · REPLICA ROUTING, HRW PREFIX CACHE & PD DISAGGREGATION"
    sub = "真 Chunked SSE 逐 Token 透传 · 独立 16-Worker 池零 Reactor 阻塞 · vLLM / SGLang 双模式 PD 分离" if zh else "True chunked SSE token streaming · Detached 16-worker pool · vLLM & SGLang PD disaggregation"
    body = header(t, sub)

    body += box(36, 114, 180, 90,
                "1. 请求接入与鉴权" if zh else "1. Ingress & Auth",
                ("API Key / Argon2id", "Priority & Restricted", "剥离伪造 kv_transfer") if zh else
                ("API Key / Argon2id", "Priority & Restricted", "Strip spoofed KV keys"), stroke=INK)
    body += arrow_h(216, 244, 159)
    body += box(244, 114, 210, 90,
                "2. Wake-on-Request" if zh else "2. Wake-on-Request",
                ("休眠态单飞唤醒", "等待就绪 (默认 120s)", "Waiter-Safe 超时防回退") if zh else
                ("Single-flight wake", "Wait ready (120s def)", "Waiter-safe revert"), stroke=ACCENT)
    body += arrow_h(454, 482, 159, ACCENT)
    body += box(482, 114, 224, 90,
                "3. 副本路由决策引擎" if zh else "3. Route Selector",
                ("round_robin (原子无锁)", "least_load (实时 in_flight)", "prefix_cache (HRW 4096B)") if zh else
                ("round_robin (atomic)", "least_load (in_flight)", "prefix_cache (HRW 4KB)"), stroke=INK)
    body += arrow_h(706, 734, 159)
    body += box(734, 114, 230, 90,
                "4. DNS SSRF 二次防线" if zh else "4. Post-DNS SSRF Guard",
                ("全解析 IP 策略校验", "connect_ip 绑定直连", "TLS 1.3 + Pre-send 容错") if zh else
                ("Validate all resolved IPs", "Pin net::connect_ip", "TLS 1.3 + Pre-send failover"))

    body += arrow_v(594, 204, 236, ACCENT)

    body += box(36, 236, 444, 128,
                "模式 A · vLLM 两阶段 PD 分离 (Sequential KV Handoff)" if zh else "Mode A · vLLM 2-Stage PD Disaggregation (KV Handoff)",
                ("① Prefill 节点：强制 max_tokens=1 + kv_transfer_params.do_remote_decode=true",
                 "② 提取响应 kv_transfer_params（4xx 透传不误吞）",
                 "③ Decode 节点：注入 kv_transfer_params 零冗余计算直出 SSE 流") if zh else
                ("1. Prefill: max_tokens=1 + kv_transfer_params.do_remote_decode=true",
                 "2. Extract response kv_transfer_params (propagate 4xx cleanly)",
                 "3. Decode: inject kv_transfer_params and stream SSE tokens"), stroke=ACCENT)

    body += box(520, 236, 444, 128,
                "模式 B · SGLang 并发 PD 分离 (Bootstrap Room)" if zh else "Mode B · SGLang Concurrent PD Disaggregation (Bootstrap Room)",
                ("① 生成全局唯一 bootstrap_room + Prefill bootstrap_host/port",
                 "② 后台线程 sglang_prefill_worker 并发触发 Prefill",
                 "③ 主流同步发送 Decode 经 RDMA/Mooncake/Nixl 直拉 KV Cache") if zh else
                ("1. Generate unique bootstrap_room + prefill bootstrap_host/port",
                 "2. Concurrent sglang_prefill_worker triggers Prefill in parallel",
                 "3. Decode streams SSE while pulling KV via RDMA/Mooncake/Nixl"), stroke=INK)

    body += arrow_v(258, 364, 396)
    body += arrow_v(742, 364, 396)

    body += box(36, 396, 928, 92,
                "5. 独立 16-Worker SSE 透传池 · 实时观测与计费闭环" if zh else "5. Detached 16-Worker SSE Passthrough · Live Telemetry & Metering",
                ("增量 RFC 9112 Chunked 解码 · 2 MiB 行上限 · 自动注入 stream_options.include_usage",
                 "支持 /v1/chat/completions · /v1/responses · /v1/messages · 实时采集 TTFT / TPOT / Token 用量 -> TSDB & KBill") if zh else
                ("Incremental RFC 9112 chunked decoder · 2 MiB line cap · auto stream_options.include_usage",
                 "Parses /v1/chat/completions · /v1/responses · /v1/messages · records TTFT / TPOT / tokens -> TSDB & KBill"),
                fill=INK, stroke=INK, title_fill=LIGHT, sub_fill="#D4CDC0")

    body += footer_banner(510, "实测 SSE 首包转发开销 1.5 ms · 24 路并发 + 8 路中途中止 TCP RST 零泄漏 · 非幂等 POST 绝不发包后误重试" if zh else "1.5 ms SSE overhead · 24 concurrent streams + 8 mid-stream TCP RSTs with 0 leaks · Never replays non-idempotent POST")
    return svg_wrap(1000, 570, t, sub, body)


def diagram_scheduling_wake(zh):
    t = "调度引擎 · 显存拟合、多节点放置、让位抢占与休眠唤醒状态机" if zh else "SCHEDULER · VRAM FIT, PLACEMENT, YIELD PREEMPTION & SLEEP/WAKE FSM"
    sub = "model_fit.k 自动估算 TP 与显存余量 · spread/pack/dedicated · 10 种 yield_policy · TLA+ 验证单飞唤醒" if zh else "model_fit.k VRAM/TP planner · spread/pack/dedicated · 10 yield policies · TLA+ proved single-flight wake"
    body = header(t, sub)

    body += box(36, 114, 290, 114,
                "1. 显存与并行拟合 (model_fit.k)" if zh else "1. VRAM & TP Fit (model_fit.k)",
                ("输入权重大小 / 精度 / 上下文长度", "计算 required_gb + KV 开销 + 余量", "自动推导 TP 度数与单卡显存需求") if zh else
                ("Inputs: weights / dtype / context", "Computes required_gb + KV headroom", "Derives TP degree & per-GPU VRAM"), stroke=INK)
    body += arrow_h(326, 355, 171)
    body += box(355, 114, 290, 114,
                "2. 多节点放置 (scheduler_plan.k)" if zh else "2. Placement (scheduler_plan.k)",
                ("spread：优先最空闲节点均衡分散", "pack：紧凑装箱减少集群显存碎片", "dedicated：独享节点防邻居噪声") if zh else
                ("spread: balance across freest nodes", "pack: bin-pack to minimize fragments", "dedicated: exclusive node isolation"), stroke=ACCENT)
    body += arrow_h(645, 674, 171, ACCENT)
    body += box(674, 114, 290, 114,
                "3. 让位与抢占 (yield_policy)" if zh else "3. Yield & Preemption",
                ("优先级排序 + 显存缺口最小牺牲者", "支持 evict/sleep/preempt/yield_on_demand", "严禁驱逐 yield_policy=none/never") if zh else
                ("Priority order + min-deficit victim", "evict / sleep / preempt / yield_on_demand", "Never evicts yield_policy=none/never"))

    body += arrow_v(500, 228, 260)

    body += box(36, 260, 210, 108,
                "AWAKE（在线运行）" if zh else "AWAKE (Serving)",
                ("健康探针正常", "接管 /v1/* 流量", "支持 Cron 定时休眠") if zh else
                ("Health probe OK", "Serving /v1/* traffic", "Cron sleep enabled"), fill=INK, stroke=INK, title_fill=LIGHT, sub_fill="#D4CDC0")
    body += arrow_h(246, 286, 300)
    body += box(286, 260, 210, 108,
                "SLEEPING（休眠省显存）" if zh else "SLEEPING (Offloaded)",
                ("调用引擎 /sleep 卸载", "显存释放供高优任务", "零常驻算力浪费") if zh else
                ("Engine /sleep offload", "VRAM freed for priority", "Zero idle GPU waste"), stroke=BORDER)
    body += arrow_h(496, 536, 300, ACCENT)
    body += box(536, 260, 214, 108,
                "WAKING（单飞唤醒中）" if zh else "WAKING (Single-Flight)",
                ("首请求原子置位 waking", "并发请求挂起共享等待", "250ms 退避探针轮询") if zh else
                ("First req sets waking", "Concurrent waiters join", "250ms backoff probe"), stroke=ACCENT)
    body += arrow_h(750, 790, 300, ACCENT)
    body += box(790, 260, 174, 108,
                "RECOVERING" if zh else "RECOVERING",
                ("崩溃自动重建副本", "镜像变更滚动替换", "starting 自动探活") if zh else
                ("Auto-recover crash", "Rolling image update", "Probe starting->ok"))

    body += box(36, 396, 928, 86,
                "Waiter-Safe 形式化不变式（WakeSingleFlightWaiters.tla & ReplicaHealthRecovery.tla）" if zh else "Waiter-Safe Formal Invariants (WakeSingleFlightWaiters.tla & ReplicaHealthRecovery.tla)",
                ("• 同一部署并发到达 N 个请求时，仅触发 1 次底层 /wake_up；超时仅在 active_waiters == 0 时才回退 sleeping",
                 "• 后台协调循环自动扫描 starting / unhealthy / stopped / stale-image 实例，确保声明期望态与实际容器态最终一致") if zh else
                ("• Under N concurrent requests, exactly 1 /wake_up fires; timeout reverts to sleeping ONLY when active_waiters == 0",
                 "• Background reconciler repairs starting / unhealthy / stopped / stale-image replicas until desired state converges"))

    body += footer_banner(504, "调度 · 放置 · 让位 · 休眠唤醒全链路由 8 套调度/生命周期 TLA+ 规格与 Z3 显存守恒定理联合守护" if zh else "Scheduling, placement, yield & wake-on-request verified by 8 lifecycle TLA+ specs + Z3 VRAM conservation proofs")
    return svg_wrap(1000, 564, t, sub, body)


def diagram_engines_models(zh):
    t = "全模态模型生态与 6 大推理引擎统一编排矩阵" if zh else "MULTI-MODAL MODEL CATALOG & 6-ENGINE ORCHESTRATION MATRIX"
    sub = "文本 · 深度推理 · 视觉 · 向量/重排 · 语音 · 图像/视频 -> 自动参数映射与异构设备挂载" if zh else "LLM · Reasoning · VLM · Embedding/Rerank · Audio · Image/Video -> Unified CLI & Device Mounting"
    body = header(t, sub)

    # Row 1: Model Families
    body += box(36, 112, 224, 96,
                "LLM & 深度推理模型" if zh else "LLM & Reasoning",
                ("Qwen2.5 / QwQ · DeepSeek-R1/V3", "Llama 3.x · Mistral · Gemma", "BF16 / FP8 / AWQ / GPTQ / GGUF") if zh else
                ("Qwen2.5 / QwQ · DeepSeek-R1/V3", "Llama 3.x · Mistral · Gemma", "BF16 / FP8 / AWQ / GPTQ / GGUF"), stroke=ACCENT)
    body += box(274, 112, 224, 96,
                "多模态 VLM 与视觉" if zh else "Vision-Language (VLM)",
                ("Qwen2.5-VL · InternVL · LLaVA", "图文理解 / 文档 OCR / 工具调用", "/v1/chat · /v1/responses") if zh else
                ("Qwen2.5-VL · InternVL · LLaVA", "Image+Text / OCR / Tool Use", "/v1/chat · /v1/responses"))
    body += box(512, 112, 224, 96,
                "Embedding & Rerank" if zh else "Embedding & Rerank",
                ("BAAI/bge-m3 · bge-reranker-v2", "jina / e5 / gte 稠密与稀疏向量", "/v1/embeddings · /v1/rerank") if zh else
                ("BAAI/bge-m3 · bge-reranker-v2", "Dense / hybrid retrieval & rank", "/v1/embeddings · /v1/rerank"))
    body += box(750, 112, 214, 96,
                "语音 · 图像 · 视频生成" if zh else "Audio · Image · Video",
                ("Whisper Large V3 · CosyVoice", "FLUX.1-dev / schnell · SDXL", "/v1/audio/* · /v1/images · /v1/videos") if zh else
                ("Whisper Large V3 · CosyVoice", "FLUX.1-dev / schnell · SDXL", "/v1/audio/* · /v1/images · /v1/videos"))

    body += arrow_v(148, 208, 238, ACCENT)
    body += arrow_v(386, 208, 238)
    body += arrow_v(624, 208, 238)
    body += arrow_v(857, 208, 238)

    # Row 2: 6 Engines
    body += box(36, 238, 300, 102,
                "vLLM（通用高吞吐主力）" if zh else "vLLM (General High-Throughput)",
                ("PagedAttention · 连续批处理 · FP8", "TP/PP + Ray 多节点 · 两阶段 PD 分离", "--tensor-parallel-size · --max-model-len") if zh else
                ("PagedAttention · Continuous batch", "TP/PP + Ray multi-node · 2-stage PD", "--tensor-parallel-size · --max-model-len"), stroke=INK)
    body += box(350, 238, 300, 102,
                "SGLang（RadixAttention & 并发 PD）" if zh else "SGLang (RadixAttention & PD)",
                ("前缀 KV 复用 · 结构化输出加速", "Bootstrap Room 并发 PD 分离", "--tp · --context-length · Whisper/LLM") if zh else
                ("Prefix KV sharing · Constrained gen", "Bootstrap Room concurrent PD", "--tp · --context-length · Whisper/LLM"), stroke=ACCENT)
    body += box(664, 238, 300, 102,
                "llama.cpp（GGUF 边缘与混合算力）" if zh else "llama.cpp (GGUF Edge & Hybrid)",
                ("Q4_K_M / Q8_0 极低显存部署", "Apple Metal / CPU / NVIDIA 通用", "--ctx-size · 零 Python 极速冷启") if zh else
                ("Q4_K_M / Q8_0 low-VRAM serving", "Apple Metal / CPU / NVIDIA portable", "--ctx-size · ultra-fast cold start"))

    body += box(36, 354, 300, 96,
                "华为昇腾 MindIE" if zh else "Huawei Ascend MindIE",
                ("原生适配昇腾 910B/910C NPU", "自动挂载 /dev/davinci0 & CANN", "无 vLLM 参数污染的独立启动器") if zh else
                ("Native Ascend 910B/910C NPU engine", "Auto-mounts /dev/davinci0 & CANN", "Clean MindIE launcher flags"))
    body += box(350, 354, 300, 96,
                "kstack-embeddings" if zh else "kstack-embeddings",
                ("纯 K / 轻量向量与重排专用引擎", "极低内存占用，支持 CPU/GPU/Metal", "原生兼容 /v1/embeddings & /v1/rerank") if zh else
                ("Lightweight embedding & rerank runtime", "Low-RAM CPU/GPU/Metal serving", "Native /v1/embeddings & /v1/rerank"))
    body += box(664, 354, 300, 96,
                "Diffusers（文生图与视频）" if zh else "Diffusers (Image & Video Gen)",
                ("FLUX.1 / SD3 / 视频扩散管线", "对接 /v1/images/generations & edits", "与 /v1/videos 生命周期跟踪协同") if zh else
                ("FLUX.1 / SD3 / video diffusion", "/v1/images/generations & edits", "Integrated /v1/videos lifecycle"))

    body += arrow_v(500, 450, 476)
    body += box(36, 476, 928, 66,
                "统一容器编排层：Docker · Podman · K3s (hostPath 模型卷) · KRun · 远程 Agent RPC" if zh else "Unified Runtime Layer: Docker · Podman · K3s (hostPath model volume) · KRun · Remote Agent RPC",
                ("自动按节点加速卡厂商注入设备挂载（NVIDIA --gpus · AMD/Hygon /dev/kfd+/dev/dri · Ascend /dev/davinci）" if zh else
                 "Vendor-aware device mounts (NVIDIA --gpus · AMD/Hygon /dev/kfd+/dev/dri · Ascend /dev/davinci)"),
                fill=INK, stroke=INK, title_fill=LIGHT, sub_fill="#D4CDC0")

    body += footer_banner(562, "从 4 GB 轻量 Embedding 到千亿参数多机 Ray/PD 集群，一套声明式模板统一编排" if zh else "From 4 GB embeddings to multi-node Ray/PD clusters — one declarative deployment lifecycle")
    return svg_wrap(1000, 622, t, sub, body)


def diagram_agent_tunnel(zh):
    t = "纯 K 节点 Agent · 双协议复用隧道、P2P 中继与 O(1) 流式存储" if zh else "PURE-K NODE AGENT · DUAL-PROTOCOL MUX TUNNEL, P2P RELAY & O(1) STORAGE"
    sub = "单条 WebSocket 复用控制 RPC、实时日志、POSIX PTY 与大文件 P2P 分发 · 自动兼容 Go yamux v0" if zh else "Single WebSocket multiplexing RPCs, live logs, POSIX PTY & P2P transfers · Auto-compatible with Go yamux v0"
    body = header(t, sub)

    body += box(36, 114, 300, 178,
                "stack-models · Agent Hub" if zh else "stack-models · Agent Hub",
                ("/api/v1/agent/connect (WSS/WS)",
                 "SHA-256 节点令牌认证 + 会话围栏",
                 "MAX_AGENTS=256 · MAX_UNAUTH_WS=16",
                 "自动识别 KM (agent_mux) / yamux v0",
                 "256 KiB 滑动流控窗口 (WINDOW_UPDATE)",
                 "state.sync 下发 Go 兼容 DesiredState") if zh else
                ("/api/v1/agent/connect (WSS/WS)",
                 "SHA-256 node auth + session fencing",
                 "MAX_AGENTS=256 · MAX_UNAUTH_WS=16",
                 "Auto-detect KM (agent_mux) / yamux v0",
                 "256 KiB flow-control WINDOW_UPDATE",
                 "state.sync pushes Go DesiredState"),
                fill=INK, stroke=INK, title_fill=LIGHT, sub_fill="#D4CDC0")

    body += arrow_h(336, 396, 172, ACCENT)
    body += arrow_h(396, 336, 224, INK)

    body += box(396, 114, 240, 178,
                "14 路二进制复用流 + 40 RPC" if zh else "14 Multiplexed Streams + 40 RPCs",
                ("ctrl · telemetry · logtail",
                 "terminal (Go proto/terminal.go)",
                 "tunnel (DNS SSRF 防护)",
                 "peer.relay.send / receive",
                 "model/image read & write",
                 "agent.upgrade (灰度升级)") if zh else
                ("ctrl · telemetry · logtail",
                 "terminal (Go proto/terminal.go)",
                 "tunnel (DNS SSRF guard)",
                 "peer.relay.send / receive",
                 "model/image read & write",
                 "agent.upgrade (canary rollout)"), stroke=ACCENT)

    body += arrow_h(636, 684, 172, ACCENT)
    body += arrow_h(684, 636, 224, INK)

    body += box(684, 114, 280, 178,
                "kstack-agent（纯 K 节点守护）" if zh else "kstack-agent (Pure-K Node Daemon)",
                ("KSTACK_TOKEN_FILE 零命令行泄密",
                 "realpath 路径沙箱 + 0700 PTY 桥",
                 "Docker / Podman / KRun 镜像与容器",
                 "断线自动清理 .part 残片",
                 "7 厂商加速卡实时探针 + dmesg XID",
                 "与旧 Go Agent 混合集群零停机共存") if zh else
                ("KSTACK_TOKEN_FILE (no CLI secret)",
                 "realpath sandbox + 0700 PTY bridge",
                 "Docker / Podman / KRun image & ctr",
                 "Auto-clean incomplete .part files",
                 "7-vendor accel probe + dmesg XID",
                 "Mixed-fleet coexistence with Go agent"), stroke=INK)

    body += arrow_v(186, 292, 326)
    body += arrow_v(516, 292, 326, ACCENT)
    body += arrow_v(824, 292, 326)

    body += box(36, 326, 300, 120,
                "OCI v2 镜像代理与校验缓存" if zh else "OCI v2 Registry & Verified Cache",
                ("401 Bearer 自动续期 · 凭证隔离", "真 SHA-256 Digest 校验零伪造", "Pull Proxy · 跨节点 image.pull RPC") if zh else
                ("401 Bearer refresh · sealed creds", "Real SHA-256 digest verification", "Pull proxy · remote image.pull RPC"))
    body += box(350, 326, 300, 120,
                "多源模型下载与节点 P2P 传输" if zh else "Multi-Source Models & P2P Sync",
                ("HF / ModelScope / URL / S3 断点续传", "跨源 3xx 自动剥离 Authorization", "节点间直连 / 隧道 P2P 权重同步") if zh else
                ("HF / ModelScope / URL / S3 resume", "Cross-origin 3xx Auth stripping", "Direct & relayed P2P weight sync"), stroke=ACCENT)
    body += box(664, 326, 300, 120,
                "O(1)-RAM 流式存储与 206 Range" if zh else "O(1)-RAM Storage & 206 Range",
                (">1 MiB 上传 256 KiB 固定缓冲直写", "fseeko O(1) 随机/后缀 Range + 416", "防 symlink 逃逸 + 507 预留空间守卫") if zh else
                (">1 MiB upload 256 KiB streaming", "fseeko O(1) Range/suffix + 416", "Anti-symlink escape + 507 reserve"))

    body += footer_banner(470, "支持先切换控制面、再按节点滚动替换 kstack-agent；全链路经 AgentHubSessionFencing.tla 形式化验证" if zh else "Upgrade control plane first, then roll kstack-agent node by node; verified by AgentHubSessionFencing.tla")
    return svg_wrap(1000, 530, t, sub, body)


def diagram_hardware_clouds(zh):
    t = "异构算力底座 · 7 厂商加速卡、7 外部 GPU 云与 K8s / Slurm 纳管" if zh else "HETEROGENEOUS COMPUTE · 7 ACCELERATORS, 7 CLOUDS & K8S / SLURM"
    sub = "统一硬件抽象层 + 真实云 API 协议 + IB/RoCEv2 拓扑发现与全网状带宽压测" if zh else "Unified accelerator abstraction + real cloud API protocols + IB/RoCEv2 topology & full-mesh network bench"
    body = header(t, sub)

    body += box(36, 112, 928, 116,
                "7 厂商硬件加速卡统一探测与健康巡检（accelerator_probe.k + gpu_probe.k）" if zh else "7-Vendor Hardware Accelerator Probe & Health (accelerator_probe.k + gpu_probe.k)",
                ("NVIDIA NVML v3 (32B 步长 · 利用率/显存/温度/功耗/NVLink/MIG/外部占卡/dmesg XID 隔离) · Apple Metal FFI",
                 "AMD ROCm (rocm-smi CSV + DRM sysfs) · 华为昇腾 (npu-smi) · 海光 DCU (hy-smi) · 百度昆仑 (xpu-smi XML) · 平头哥 PPU (ppu-smi)") if zh else
                ("NVIDIA NVML v3 (32B stride · util/VRAM/temp/power/NVLink/MIG/foreign procs/dmesg XID) · Apple Metal FFI",
                 "AMD ROCm (rocm-smi + DRM sysfs) · Huawei Ascend (npu-smi) · Hygon DCU · Baidu Kunlun XML · T-Head PPU"),
                fill=INK, stroke=INK, title_fill=LIGHT, sub_fill="#D4CDC0")

    body += arrow_v(186, 228, 258)
    body += arrow_v(500, 228, 258, ACCENT)
    body += arrow_v(814, 228, 258)

    body += box(36, 258, 300, 148,
                "7 大外部 GPU 云厂商原生对接" if zh else "7 External GPU Cloud Providers",
                ("Aliyun (KeepCharging) · AutoDL",
                 "CompShare · DigitalOcean (仅 GPU 过滤)",
                 "RunPod (SSH 端口解析) · Vast (offer_id)",
                 "ZStack (SHA-512 登录 + HTTP 202 轮询)",
                 "AEAD 落盘加密 + ext_id 防注入") if zh else
                ("Aliyun (KeepCharging) · AutoDL",
                 "CompShare · DigitalOcean (GPU filter)",
                 "RunPod (SSH port parse) · Vast (offer_id)",
                 "ZStack (SHA-512 + HTTP 202 polling)",
                 "AEAD secrets at rest + ext_id guard"))

    body += box(350, 258, 300, 148,
                "外部 K8s & Slurm HPC 异构纳管" if zh else "External K8s & Slurm HPC",
                ("K8s: 幂等创建 Namespace -> Secret",
                 "DaemonSet secretKeyRef (零明文 Token)",
                 "支持 /apply /remove 与节点池选择",
                 "Slurm: setup.sh / check.sh / enroll",
                 "认证 GPU 节点定时上报与不可用标记") if zh else
                ("K8s: idempotent Namespace -> Secret",
                 "DaemonSet secretKeyRef (no plaintext)",
                 "Live /apply /remove & node pools",
                 "Slurm: setup.sh / check.sh / enroll",
                 "Authenticated GPU node reporting"), stroke=ACCENT)

    body += box(664, 258, 300, 148,
                "网络拓扑发现与 RDMA 全网状压测" if zh else "Network Topology & RDMA Mesh Bench",
                ("自动过滤 lo/veth/docker/br 虚拟网卡",
                 "枚举全部 IB HCA 端口与 RoCEv2 GID",
                 "多节点全网状 0 <= i < j < N 实测",
                 "独立端口防冲突 + rdma.bench.stop 清理",
                 "严格 Fail-Closed，绝不伪造回环数据") if zh else
                ("Filters lo/veth/docker/br virtual NICs",
                 "Enumerates all IB HCA & RoCEv2 GIDs",
                 "Full multi-node mesh 0 <= i < j < N",
                 "Per-run port + rdma.bench.stop cleanup",
                 "Strict fail-closed, zero fake loopback"))

    body += footer_banner(430, "所有外部云/硬件均采用真实协议实现，在 CI 中通过独立协议 Mock Server 契约验证，生产代码零降级假数据" if zh else "Real protocol drivers verified against independent contract mock servers — zero production mock fallbacks")
    return svg_wrap(1000, 490, t, sub, body)


def diagram_verification(zh):
    t = "形式化验证与生产级质量门禁矩阵（零 Stub / 100% 溯源）" if zh else "FORMAL VERIFICATION & PRODUCTION QUALITY GATE MATRIX"
    sub = "86 套 KStack TLA+ 规约 · 48 项 Z3 SMT 证明 · 29 项对抗加固 · 52 路由 & 133 组件实时 Chromium E2E" if zh else "86 KStack TLA+ specs · 48 Z3 SMT proofs · 29 adversarial hardening checks · 52 routes / 133 components E2E"
    body = header(t, sub)

    body += box(36, 114, 224, 126,
                "TLA+ 模型检验" if zh else "TLA+ Model Checking",
                ("86 套 KStack 专属规约", "400 条安全性/活性不变式", "351 个负反例突变杀伤", "40 份源码精确行锚定") if zh else
                ("86 KStack TLA+ specs", "400 safety/liveness invs", "351 negative counterexamples", "40 source-anchored specs"), stroke=ACCENT)
    body += box(274, 114, 224, 126,
                "Z3 SMT 数学证明" if zh else "Z3 SMT Proofs",
                ("48 项运行时边界证明", "RBAC 权限格 & SSRF 围栏", "HTTP 206 Range / Arena", "Batch Checkpoint 守恒") if zh else
                ("48 runtime boundary proofs", "RBAC lattice & SSRF fence", "HTTP 206 Range / Arena", "Batch checkpoint safety"), stroke=INK)
    body += box(512, 114, 224, 126,
                "后端与双轨契约" if zh else "Backend & Dual-Track",
                ("505/505 REAL (0 STUB)", "Go vs K 双轨 0 键缺失", "41 单测 + Phase 1–5 (28)", "185 文件 0 动态 SQL") if zh else
                ("505/505 REAL (0 STUB)", "Go vs K 0 missing keys", "41 unit + Phase 1-5 (28)", "185 files 0 dynamic SQL"))
    body += box(750, 114, 214, 126,
                "安全、混沌与实机 E2E" if zh else "Hardening, Chaos & E2E",
                ("29/29 Tier 1–5 对抗测试", "60s 16,430 ops 0 错误", "Go 混合互通 + 活迁移 8/8", "52 路由 / 133 组件 100%") if zh else
                ("29/29 Tier 1-5 hardening", "60s 16,430 ops 0 errors", "Go interop + migration 8/8", "52 routes / 133 comps 100%"), stroke=ACCENT)

    body += arrow_v(148, 240, 272, ACCENT)
    body += arrow_v(386, 240, 272)
    body += arrow_v(624, 240, 272)
    body += arrow_v(857, 240, 272, ACCENT)

    body += box(36, 272, 928, 108,
                "关键核心状态机源码锚定验证闭环" if zh else "Source-Anchored Critical State Machine Proofs",
                ("• KStackRbacAdminBoundary.tla -> rest_api_v1.k + platform_token.k（严防非管理员越权与令牌提权）",
                 "• HttpDetachTidSafety.tla & HttpReactorDetachSafety.tla -> http_runtime.k（严防跨连接串话与双击关闭 FD）",
                 "• WakeSingleFlightWaiters.tla & ReplicaHealthRecovery.tla -> serving_ops.k（严防重复唤醒与活跃等待者被误回退）",
                 "• BatchCheckpointIdempotency.tla & AgentHubSessionFencing.tla -> batch_worker.k + agent_hub.k（防重复执行与旧会话误杀）") if zh else
                ("• KStackRbacAdminBoundary.tla -> rest_api_v1.k + platform_token.k (zero privilege/token escalation)",
                 "• HttpDetachTidSafety.tla & HttpReactorDetachSafety.tla -> http_runtime.k (zero cross-bleed / double-close)",
                 "• WakeSingleFlightWaiters.tla & ReplicaHealthRecovery.tla -> serving_ops.k (single-flight wake + waiter safety)",
                 "• BatchCheckpointIdempotency.tla & AgentHubSessionFencing.tla -> batch_worker.k + agent_hub.k"),
                fill=INK, stroke=INK, title_fill=LIGHT, sub_fill="#D4CDC0")

    body += footer_banner(404, "全仓 model-check.sh 359 模型 & 986 反例 + check-kstack-formal-traceability.py 100% 自动门禁守护" if zh else "Repo-wide model-check.sh (359 models, 986 counterexamples) + 100% automated traceability gate")
    return svg_wrap(1000, 464, t, sub, body)


DIAGRAMS = [
    ("kstack-architecture.svg", diagram_architecture),
    ("inference-routing-pd.svg", diagram_routing_pd),
    ("scheduling-sleep-wake.svg", diagram_scheduling_wake),
    ("engines-models-matrix.svg", diagram_engines_models),
    ("agent-tunnel-p2p.svg", diagram_agent_tunnel),
    ("hardware-clouds-hetero.svg", diagram_hardware_clouds),
    ("formal-verification-matrix.svg", diagram_verification),
]


def main():
    os.makedirs(SVG_EN, exist_ok=True)
    os.makedirs(SVG_ZH, exist_ok=True)
    for fname, fn in DIAGRAMS:
        with open(os.path.join(SVG_EN, fname), "w", encoding="utf-8", newline="\n") as f:
            f.write(fn(False))
        with open(os.path.join(SVG_ZH, fname), "w", encoding="utf-8", newline="\n") as f:
            f.write(fn(True))
    print(f"Generated {len(DIAGRAMS)} EN + {len(DIAGRAMS)} ZH KStack vector diagrams.")


if __name__ == "__main__":
    main()
