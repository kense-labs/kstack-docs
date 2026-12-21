"""Full-stack GPU compute & AI inference landing page generator for KStack (KUI monochrome craft + FLIP scroll-morphing spotlight)."""
import html
import re


def _t(zh, zh_text, en_text):
    return zh_text if zh else en_text


_K_KEYWORDS = {
    "import", "namespace", "struct", "enum", "type", "fn", "export", "let",
    "var", "const", "if", "else", "while", "for", "in", "loop", "match",
    "return", "break", "continue", "as", "from", "defer", "errdefer", "using",
    "async", "await", "root", "inline", "checkfree", "decorator", "test", "pub",
    "thread_fn", "recursive",
}
_K_TYPES = {
    "bool", "varint", "i8", "i16", "i32", "i64", "u8", "u16", "u32", "u64",
    "f32", "f64", "void",
}
_K_CONSTS = {"true", "false", "null", "self"}

_K_TOKEN_RE = re.compile(
    r"(?P<co>//[^\n]*|/\*[\s\S]*?\*/)"
    r"|(?P<st>\"(?:\\.|[^\"\\])*\"|'(?:\\.|[^'\\])*')"
    r"|(?P<at>@[A-Za-z_][A-Za-z0-9_]*)"
    r"|(?P<dv>\b0[xX][0-9a-fA-F]+\b|\b[0-9]+(?:\.[0-9]+)?\b)"
    r"|(?P<id>\b[A-Za-z_][A-Za-z0-9_]*\b)"
    r"|(?P<op>::|->|=>|\.\.|[+\-*/%=&|^!<>~?:;,.])"
)

_KCL_KEYWORDS = {
    "package", "dependencies", "service", "route", "env", "proxy", "dev",
    "workspace", "target", "build", "server", "database", "cluster",
}
_KCL_TOKEN_RE = re.compile(
    r"(?P<co>#[^\n]*|//[^\n]*)"
    r"|(?P<st>\"(?:\\.|[^\"\\])*\")"
    r"|(?P<dv>\b[0-9]+(?:\.[0-9]+)?\b)"
    r"|(?P<at>\b[A-Za-z_][A-Za-z0-9_.-]*(?=\s*=))"
    r"|(?P<id>\b[A-Za-z_][A-Za-z0-9_]*\b)"
    r"|(?P<op>[=:,])"
)


def _highlight_line(line, lang="k"):
    if lang == "kcl":
        out = []
        pos = 0
        for m in _KCL_TOKEN_RE.finditer(line):
            if m.start() > pos:
                out.append(html.escape(line[pos:m.start()]))
            kind = m.lastgroup
            tok = m.group(0)
            esc = html.escape(tok)
            if kind == "id":
                if tok in _KCL_KEYWORDS:
                    out.append(f'<span class="kw">{esc}</span>')
                elif tok in ("true", "false", "null"):
                    out.append(f'<span class="cn">{esc}</span>')
                else:
                    out.append(esc)
            else:
                out.append(f'<span class="{kind}">{esc}</span>')
            pos = m.end()
        if pos < len(line):
            out.append(html.escape(line[pos:]))
        return "".join(out)

    out = []
    pos = 0
    n = len(line)
    for m in _K_TOKEN_RE.finditer(line):
        if m.start() > pos:
            out.append(html.escape(line[pos:m.start()]))
        kind = m.lastgroup
        tok = m.group(0)
        esc = html.escape(tok)
        if kind == "id":
            if tok in _K_KEYWORDS:
                out.append(f'<span class="kw">{esc}</span>')
            elif tok in _K_TYPES:
                out.append(f'<span class="dt">{esc}</span>')
            elif tok in _K_CONSTS:
                out.append(f'<span class="cn">{esc}</span>')
            else:
                j = m.end()
                while j < n and line[j] == " ":
                    j += 1
                if j < n and line[j] == "(":
                    out.append(f'<span class="fu">{esc}</span>')
                elif tok[0].isupper():
                    out.append(f'<span class="dt">{esc}</span>')
                else:
                    out.append(esc)
        else:
            out.append(f'<span class="{kind}">{esc}</span>')
        pos = m.end()
    if pos < n:
        out.append(html.escape(line[pos:]))
    return "".join(out)


def _render_code_rows(code, lang="k", focus_lines=None, added_lines=None, callouts=None):
    lines = code.strip("\n").split("\n")
    focus_set = set(focus_lines or [])
    added_set = set(added_lines or [])
    callout_map = callouts or {}
    ann_index = {ln_no: i + 1 for i, ln_no in enumerate(sorted(callout_map.keys()))}
    has_focus = len(focus_set) > 0
    has_added = len(added_set) > 0
    rows = []
    for idx, ln in enumerate(lines, 1):
        hl = _highlight_line(ln, lang) if ln else " "
        cls_parts = ["kb-cl"]
        if has_focus:
            cls_parts.append("is-focus" if idx in focus_set else "is-dim")
        if idx in added_set:
            cls_parts.append("is-added")
        ann_attr = ""
        pin_html = ""
        if idx in ann_index:
            ann_no = ann_index[idx]
            c_tag = callout_map[idx][0]
            cls_parts.append("has-ann")
            ann_attr = f' data-ann-id="{ann_no}"'
            pin_html = (
                f'<button type="button" class="kb-ann-pin" data-ann-ref="{ann_no}" '
                f'aria-label="{html.escape(c_tag)}">{ann_no}</button>'
            )
        if has_added:
            gutter = (
                '<em class="kb-diff-mark" aria-hidden="true">+</em>'
                if idx in added_set
                else '<em class="kb-diff-mark is-empty" aria-hidden="true"></em>'
            )
        else:
            gutter = ""
        rows.append(
            f'<span class="{" ".join(cls_parts)}" data-ln="{idx}"{ann_attr}>'
            f'<i>{idx}</i>{gutter}<code>{hl}</code>{pin_html}</span>'
        )
    return "\n".join(rows)


def _render_margin_notes(callouts, zh=False):
    if not callouts:
        return ""
    ordered = sorted(callouts.items(), key=lambda kv: kv[0])
    cards = []
    for ann_no, (ln_no, (c_tag, c_text)) in enumerate(ordered, 1):
        esc_tag = html.escape(c_tag)
        cards.append(
            f'<article class="kb-margin-card" data-ann-id="{ann_no}" data-for-line="{ln_no}" tabindex="0">'
            f'<div class="kb-margin-card-top">'
            f'<span class="kb-margin-num" aria-hidden="true">{ann_no}</span>'
            f'<code class="kb-margin-tag" title="{esc_tag}">{esc_tag}</code>'
            f'<span class="kb-margin-ln">L{ln_no}</span>'
            f'</div>'
            f'<p class="kb-margin-msg">{html.escape(c_text)}</p>'
            f'</article>'
        )
    head_lbl = _t(zh, "批注", "Notes")
    return (
        f'<aside class="kb-margin-notes" aria-label="{head_lbl}">'
        f'<div class="kb-margin-head">'
        f'<span class="kb-margin-head-label">{head_lbl}</span>'
        f'<span class="kb-margin-count">{len(ordered):02d}</span>'
        f'</div>'
        f'<div class="kb-margin-list" data-margin-list>{"".join(cards)}</div>'
        f'</aside>'
    )


def _format_focus_range(focus_lines):
    if not focus_lines:
        return ""
    lo, hi = min(focus_lines), max(focus_lines)
    return f"L{lo}" if lo == hi else f"L{lo}–L{hi}"


def render_scrolly_walkthrough(root, zh, embedded=False):
    """Render the KUI FLIP scroll-morphing code spotlight walking through KStack's inference stack."""
    doc_base = f"{root}docs/zh/" if zh else f"{root}docs/"
    arch_href = f"{doc_base}architecture.html"

    # Progressive 6-step code evolution: shared lines intentionally persist across adjacent steps
    # so the FLIP Magic-Move engine glides them cleanly while new `+` lines morph in!
    scrolly_steps = [
        (
            "fit",
            "01",
            _t(zh, "显存自动拟合与张量并行（TP）规划", "Automatic VRAM Fit & Tensor-Parallel Planning"),
            _t(zh, "在部署任何大模型前，model_fit.k 根据权重字节、精度、上下文 KV 开销与安全余量，数学精确推导最小可用 TP 度数与单卡显存门槛，并在 Z3 中证明无溢出。", "Before launching any model, model_fit.k computes required VRAM, KV headroom, and minimum tensor-parallel degree — mathematically proven bounded in Z3."),
            [
                _t(zh, "覆盖 BF16 / FP8 / AWQ / GPTQ / GGUF 全量化体量估算", "Covers BF16, FP8, AWQ, GPTQ & GGUF weight/KV sizing"),
                _t(zh, "自动避开外部进程占卡（foreign GPU）与致命 XID 故障卡", "Excludes externally occupied GPUs and fatal-XID quarantined cards"),
            ],
            "src/application/serve_pipeline.k",
            "Domain · VRAM Fit",
            "k",
            f"{doc_base}models.html",
            f"{doc_base}strategies.html",
            _t(zh, "第 1 步 · 显存与 TP 度数自动规划", "Step 1 · VRAM & Tensor-Parallel Fit"),
            _t(zh, "Qwen2.5-32B (64 GB) -> 2x H100 (tp=2, headroom=16 GB) OK", "Qwen2.5-32B (64 GB) -> 2x H100 (tp=2, headroom=16 GB) OK"),
            [8, 9, 10, 11, 12, 13, 14, 15, 16, 17],
            [9, 10, 11, 15, 16],
            {
                11: (_t(zh, "model_fit::plan_fit", "model_fit::plan_fit"), _t(zh, "纯领域函数无 I/O，同时驱动控制台显存拟合徽章与调度器准入校验", "Pure domain logic driving both console VRAM fit badges and scheduler admission")),
                15: (_t(zh, "plan.tp_degree", "plan.tp_degree"), _t(zh, "自动对齐 1/2/4/8 张量并行度，并注入 vLLM --tensor-parallel-size 或 SGLang --tp", "Aligns to 1/2/4/8 TP degree and maps to vLLM --tensor-parallel-size or SGLang --tp")),
            },
            """import kstack.prelude;
import src.domain.model_fit;

fn deploy_and_serve(
    db: const kboot_orm::Db&, dep: const Deployment&,
    nodes: const scheduler_plan::NodeCand[:],
) -> i32 {
    // 1. Automatic VRAM & Tensor-Parallel (TP) fit (Z3-proven bounded)
    let required_gb = dep.weight_gb + dep.ctx_kv_gb + 2;
    var plan = model_fit::FitPlan { .. };
    if !model_fit::plan_fit(required_gb, dep.per_gpu_gb, dep.gpus, plan) {
        return 422;
    }
    // plan.tp_degree in {1, 2, 4, 8}, plan.headroom_gb >= 0
    if plan.tp_degree > dep.gpus || plan.headroom_gb < 0 {
        return 422;
    }
    return 200;
}""",
        ),
        (
            "schedule",
            "02",
            _t(zh, "多节点放置策略（spread / pack / dedicated）与让位抢占", "Multi-Node Placement (spread / pack / dedicated) & Yield"),
            _t(zh, "scheduler_plan.k 根据集群节点显存水位执行 spread 均衡分散、pack 紧凑装箱或 dedicated 独享放置；显存不足时按 yield_policy 选择最小缺口牺牲者，严禁驱逐 none/never 保护任务。", "scheduler_plan.k places workloads using spread, pack, or dedicated policies. When VRAM is tight, select_yield_victim picks the minimal-deficit preemptible deployment while protecting yield_policy=none/never."),
            [
                _t(zh, "支持 10 种 yield_policy（evict / sleep / preempt / yield_on_demand 等）", "Supports 10 unified yield policies (evict, sleep, preempt, yield_on_demand...)"),
                _t(zh, "受 Z3 显存守恒定理与多节点配额 TLA+ 规约守护", "Verified by Z3 VRAM conservation and multi-node scheduling TLA+ specs"),
            ],
            "src/application/serve_pipeline.k",
            "Domain · Scheduler",
            "k",
            f"{doc_base}strategies.html",
            f"{doc_base}architecture.html",
            _t(zh, "第 2 步 · 放置决策与优先级让位", "Step 2 · Placement & Priority Yield"),
            _t(zh, "placement=pack -> node-h100-02 (free 48 GB) · yield_victim=none", "placement=pack -> node-h100-02 (free 48 GB) · yield_victim=none"),
            [3, 14, 15, 16, 17, 18, 19],
            [3, 15, 16, 17, 18],
            {
                15: (_t(zh, "scheduler_plan::pick_node", "scheduler_plan::pick_node"), _t(zh, "spread 选剩余显存最多节点，pack 选紧凑贴合节点，dedicated 要求独占无共享", "spread picks freest node, pack bin-packs tightest fit, dedicated requires exclusive host")),
                17: (_t(zh, "select_yield_victim", "select_yield_victim"), _t(zh, "仅从允许让位的低优部署中挑选最小显存缺口，保证高优核心推理零中断", "Evicts or sleeps only lower-priority yieldable workloads with minimal VRAM waste")),
            },
            """import kstack.prelude;
import src.domain.model_fit;
import src.domain.scheduler_plan;

fn deploy_and_serve(
    db: const kboot_orm::Db&, dep: const Deployment&,
    nodes: const scheduler_plan::NodeCand[:],
) -> i32 {
    let required_gb = dep.weight_gb + dep.ctx_kv_gb + 2;
    var plan = model_fit::FitPlan { .. };
    if !model_fit::plan_fit(required_gb, dep.per_gpu_gb, dep.gpus, plan) {
        return 422;
    }
    // 2. Multi-node placement (spread / pack / dedicated) & yield
    var target = scheduler_plan::pick_node(dep.placement, required_gb, nodes);
    if target < 0 {
        target = scheduler_plan::select_yield_victim(required_gb, dep.yields);
        if target < 0 { return 503; }
    }
    return 200;
}""",
        ),
        (
            "engine",
            "03",
            _t(zh, "6 大推理引擎统一编排与异构设备自动挂载", "6-Engine Orchestration & Vendor-Aware Device Mounting"),
            _t(zh, "engine_orchestrator.k 统一编排 vLLM、SGLang、llama.cpp、华为昇腾 MindIE、kstack-embeddings 与 Diffusers，自动翻译并行/上下文参数、支持 Ray 多节点并按加速卡厂商注入设备挂载。", "engine_orchestrator.k orchestrates vLLM, SGLang, llama.cpp, Huawei MindIE, kstack-embeddings, and Diffusers — translating TP/context flags cleanly, emitting Ray multi-node args, and mounting NVIDIA/ROCm/Hygon/Ascend devices."),
            [
                _t(zh, "绝不向 llama.cpp / MindIE 泄漏 vLLM 专有参数", "Never leaks vLLM-only flags into llama.cpp or MindIE launchers"),
                _t(zh, "新启动实例标记 starting，由后台探活收敛为 healthy 并支持镜像滚动更新", "New replicas boot as starting and converge via health probe & stale-image rolling update"),
            ],
            "src/infrastructure/engine_orchestrator.k",
            "Infra · 6 Engines",
            "k",
            f"{doc_base}engines.html",
            f"{doc_base}hardware-and-clouds.html",
            _t(zh, "第 3 步 · 引擎参数编译与异构设备挂载", "Step 3 · Engine CLI & Device Mounts"),
            _t(zh, "engine=sglang -> --tp 2 --context-length 65536 (K3s hostPath /models)", "engine=sglang -> --tp 2 --context-length 65536 (K3s hostPath /models)"),
            [3, 12, 13, 14, 15, 16, 17, 18, 19, 20, 21],
            [3, 13, 14, 15, 16, 17, 19, 21],
            {
                13: (_t(zh, "6 大引擎统一映射", "6-Engine Flag Mapping"), _t(zh, "vLLM (--tensor-parallel-size)、SGLang (--tp)、llama.cpp (--ctx-size)、MindIE 各自独立安全翻译", "Translates vLLM, SGLang, llama.cpp, MindIE, kstack-embeddings & Diffusers safely")),
                17: (_t(zh, "mount_devices(...)", "mount_devices(...)"), _t(zh, "自动挂载 NVIDIA --gpus、AMD/海光 /dev/kfd+/dev/dri、昇腾 /dev/davinci0 及 K3s 模型 hostPath", "Mounts NVIDIA --gpus, AMD/Hygon /dev/kfd+/dev/dri, Ascend /dev/davinci0 & K3s hostPath")),
                21: (_t(zh, "launch_replica(...)", "launch_replica(...)"), _t(zh, "新实例以 starting 态启动，由探活收敛为 healthy 并支持镜像滚动更新", "Boots replica as starting, converges via health probe & stale-image rolling update")),
            },
            """import kstack.prelude;
import src.domain.scheduler_plan;
import src.infrastructure.engine_orchestrator;
import src.infrastructure.serving_ops;

fn deploy_and_serve(
    db: const kboot_orm::Db&, dep: const Deployment&,
    nodes: const scheduler_plan::NodeCand[:],
) -> i32 {
    var target = scheduler_plan::pick_node(dep.placement, required_gb, nodes);
    if target < 0 { return 503; }
    // 3. Clean 6-engine flag mapping (vLLM / SGLang / llama.cpp / MindIE)
    let tp_flag = if dep.engine == "sglang" { "--tp" } else { "--tensor-parallel-size" };
    let ctx_flag = if dep.engine == "sglang" { "--context-length" }
        else if dep.engine == "llama_cpp" { "--ctx-size" } else { "--max-model-len" };
    if dep.vendor == "amd" || dep.vendor == "rocm" || dep.vendor == "hygon" {
        engine_orchestrator::mount_devices("/dev/kfd", "/dev/dri");
    } else if dep.vendor == "ascend" || dep.engine == "mindie" {
        engine_orchestrator::mount_devices("/dev/davinci0", "/dev/davinci_manager");
    }
    let sc = engine_orchestrator::launch_replica(db, target, tp_flag, ctx_flag);
    return sc;
}""",
        ),
        (
            "routing",
            "04",
            _t(zh, "副本级智能路由：HRW 前缀缓存亲和与双模式 PD 分离", "Replica Routing: HRW Prefix-Cache & Dual-Mode PD Disaggregation"),
            _t(zh, "route_selector.k + v1_gateway.k 实现无锁原子 Round-Robin、实时 in_flight Least-Load、4096B Rendezvous（HRW）一致性前缀哈希，以及 vLLM 两阶段与 SGLang 并发 PD 分离推理。", "route_selector.k and v1_gateway.k deliver lock-free atomic round-robin, live in_flight least-load, 4096B Rendezvous (HRW) prefix-cache routing, plus both vLLM sequential and SGLang concurrent PD disaggregation."),
            [
                _t(zh, "严格剥离客户端伪造的 kv_transfer_params / bootstrap_* 键防越权注入", "Strips client-spoofed kv_transfer_params and bootstrap_* keys before dispatch"),
                _t(zh, "独立 16-Worker SSE 透传池，1.5 ms 代理开销，零 Reactor 阻塞", "Detached 16-worker SSE pool with 1.5 ms overhead and zero reactor blocking"),
            ],
            "src/application/v1_gateway.k",
            "Gateway · HRW & PD",
            "k",
            f"{doc_base}strategies.html",
            f"{doc_base}gateway.html",
            _t(zh, "第 4 步 · 前缀亲和路由与 vLLM / SGLang PD 分离", "Step 4 · Prefix-Cache Routing & PD Disaggregation"),
            _t(zh, "policy=pd_disagg -> Prefill(p-01) -> kv_transfer_params -> Decode(d-02) -> SSE", "policy=pd_disagg -> Prefill(p-01) -> kv_transfer_params -> Decode(d-02) -> SSE"),
            [2, 4, 10, 11, 12, 13, 14, 15, 16, 17, 18, 19, 20],
            [2, 4, 12, 13, 14, 16, 19],
            {
                12: (_t(zh, "strip_top_level_json_keys", "strip_top_level_json_keys"), _t(zh, "剥离外部伪造的 KV 传输与优先级键，消除 Prefill 请求体重复键", "Prevents client spoofing of kv_transfer_params / bootstrap_room / priority")),
                13: (_t(zh, "serving_ops::select_route", "serving_ops::select_route"), _t(zh, "prefix_cache 用 Rendezvous 一致性哈希最大化 KV 命中率；pd_disagg 自动拆分 Prefill/Decode 候选池", "HRW maximizes KV-cache hits across replica scaling; pd_disagg splits Prefill & Decode pools")),
                19: (_t(zh, "proxy_stream_to_client", "proxy_stream_to_client"), _t(zh, "仅在发包前连接失败(-2)时故障转移，绝不对非幂等 POST 发包后盲目重试", "Fails over only on pre-send connect/TLS failure (-2); never replays post-send POST")),
            },
            """import kstack.prelude;
import src.domain.route_selector;
import src.infrastructure.serving_ops;
import src.infrastructure.upstream_client;

fn forward_inference(
    db: const kboot_orm::Db&, dep_id: i64,
    policy: const u8[:], raw_body: const u8[:], client_sock: i64,
) -> i32 {
    // 4. Strip spoofed KV/bootstrap keys & select HRW / PD route
    var clean_body: u8[>..] = [];
    strip_top_level_json_keys(raw_body, clean_body);
    let route = serving_ops::select_route(db, dep_id, policy, clean_body);
    if route.is_pd && route.prefill_url.len > 0 {
        // vLLM 2-stage kv_transfer_params OR SGLang concurrent bootstrap_room
        dispatch_pd_prefill(db, route, clean_body);
    }
    serving_ops::instance_inflight_inc(db, route.decode_url);
    let sc = upstream_client::proxy_stream_to_client(db, route, clean_body, client_sock);
    serving_ops::instance_inflight_dec(db, route.decode_url);
    return sc;
}""",
        ),
        (
            "wake",
            "05",
            _t(zh, "休眠省卡、Cron 定时计划与 Wake-on-Request 单飞唤醒", "Sleep Offload, Cron Schedules & Single-Flight Wake-on-Request"),
            _t(zh, "闲置模型可手动或按 5 字段 Cron 定时进入 sleeping 状态释放显存；首个推理请求到达时触发单飞唤醒（waking），其余并发请求挂起共享等待，仅在活跃等待者归零后超时回退。", "Idle deployments offload VRAM into sleeping via API or 5-field Cron. On the first incoming request, single-flight Wake-on-Request wakes all sleeping replicas while concurrent waiters share the probe; timeouts revert only when active waiters reach 0."),
            [
                _t(zh, "默认 120s（最高 600s）就绪等待，250ms 指数退避健康探针", "120s default (600s max) ready wait with 250ms backoff health polling"),
                _t(zh, "WakeSingleFlightWaiters.tla 形式化证明零重复唤醒与零误回退", "Formally proved in WakeSingleFlightWaiters.tla (zero double-wake or waiter race)"),
            ],
            "src/application/v1_gateway.k",
            "Lifecycle · Wake-on-Req",
            "k",
            f"{doc_base}strategies.html",
            f"{doc_base}verification.html",
            _t(zh, "第 5 步 · 单飞唤醒与 Waiter-Safe 超时守卫", "Step 5 · Single-Flight Wake & Waiter Safety"),
            _t(zh, "sleeping -> waking (1x /wake_up, 8 waiters joined) -> awake (200 OK)", "sleeping -> waking (1x /wake_up, 8 waiters joined) -> awake (200 OK)"),
            [2, 10, 11, 12, 13, 14, 15, 16, 17, 18, 19],
            [2, 11, 12, 14, 15, 16, 18],
            {
                11: (_t(zh, "claim_single_flight_wake", "claim_single_flight_wake"), _t(zh, "CAS 原子置位 waking 并并发唤醒全部休眠副本，避免雪崩式重复触发 /wake_up", "Atomic waking transition wakes replicas once without thundering herd")),
                15: (_t(zh, "release_waiter_and_count == 0", "release_waiter_and_count == 0"), _t(zh, "仅当无其他活跃等待请求时才回退 sleeping，彻底杜绝并发超时互相踩踏", "Reverts waking -> sleeping ONLY when no other active waiter remains")),
            },
            """import kstack.prelude;
import src.domain.sleep_wake;
import src.domain.route_selector;
import src.infrastructure.serving_ops;

fn forward_inference(
    db: const kboot_orm::Db&, dep_id: i64,
    policy: const u8[:], raw_body: const u8[:], client_sock: i64,
) -> i32 {
    // 5. Single-flight Wake-on-Request (WakeSingleFlightWaiters.tla)
    if sleep_wake::claim_single_flight_wake(dep_id) {
        serving_ops::wake_all_sleeping_replicas(db, dep_id);
    }
    if !serving_ops::poll_until_healthy(db, dep_id, 120000, 250) {
        if sleep_wake::release_waiter_and_count(dep_id) == 0 {
            serving_ops::revert_waking_to_sleeping(db, dep_id);
        }
        return 503;
    }
    strip_top_level_json_keys(raw_body, clean_body);
    let route = serving_ops::select_route(db, dep_id, policy, clean_body);
    let sc = upstream_client::proxy_stream_to_client(db, route, clean_body, client_sock);
    return sc;
}""",
        ),
        (
            "verify",
            "06",
            _t(zh, "双协议 Agent 隧道、7 厂商硬件探针与 86 套 TLA+ 形式化守护", "Dual-Protocol Agent Tunnel, 7-Vendor Probe & 86 TLA+ Proofs"),
            _t(zh, "kstack-agent 通过单条 WSS 隧道与控制面双向复用 54 路 RPC/流（原生兼容 Go yamux v0），实时采集 7 厂商加速卡与 dmesg XID 故障，全链路受 86 套 TLA+ 规约与 48 项 Z3 定理守护。", "kstack-agent multiplexes 54 RPCs & streams over one WSS tunnel (auto-interoperable with Go yamux v0), streams 7-vendor accelerator telemetry + dmesg XID errors, and is guarded by 86 TLA+ specs and 48 Z3 proofs."),
            [
                _t(zh, "零动态 SQL（185 文件静态扫描）、O(1) 256 KiB 流式上传与 AEAD 密钥加密", "Zero dynamic SQL (185 files scanned), O(1) streaming upload & AEAD sealed secrets"),
                _t(zh, "52 路由 + 133 组件实时 Chromium E2E 100% 绿灯，支持 30 秒回滚切流", "52 routes & 133 components 100% live Chromium E2E with verified 30s rollback"),
            ],
            "src/application/v1_gateway.k · TLA+",
            "TLA+ · 86 Specs · 48 Z3",
            "k",
            f"{doc_base}verification.html",
            f"{doc_base}hardware-and-clouds.html",
            _t(zh, "第 6 步 · 86 套 TLA+ 不变式 + 48 项 Z3 边界证明", "Step 6 · 86 TLA+ Invariants + 48 Z3 Proofs"),
            _t(zh, "TLC: 86/86 KStack specs PASS (400 invs, 351 counterexamples) · Z3: 48/48 PASS", "TLC: 86/86 KStack specs PASS (400 invs, 351 counterexamples) · Z3: 48/48 PASS"),
            [2, 6, 7, 8, 13, 14, 15],
            [2, 6, 7, 8, 13, 14],
            {
                7: (_t(zh, "EffectiveAdmin(mode, role)", "EffectiveAdmin(mode, role)"), _t(zh, "源码锚定 rest_api_v1.k：仅单用户 Kense 原生开发态放行，多用户/Go 迁移/standalone 严格 Fail-Closed", "Source-anchored to rest_api_v1.k: fail-closed across Go-migrated, multi-user & standalone DBs")),
                13: (_t(zh, "satisfies_scope (NoTokenScopeBypass)", "satisfies_scope (NoTokenScopeBypass)"), _t(zh, "联合 Z3 #46 证明 platform_token 权限格 read < write < admin 严格单调不可越权", "Paired with Z3 #46 proving read < write < admin token scope monotonicity")),
            },
            """import kstack.prelude;
import src.domain.platform_token;
import src.domain.sleep_wake;
import src.infrastructure.serving_ops;

// 6. Fail-closed RBAC & Token Lattice (KStackRbacAdminBoundary.tla + Z3 #46)
// EffectiveAdmin(mode, role) == (role = "admin") \\/ (mode = "native_single")
// TokenSatisfies(scope, kind) == (scope = "admin") \\/ (scope = "write" /\\ kind /= "admin")
fn forward_inference(
    db: const kboot_orm::Db&, dep_id: i64,
    policy: const u8[:], raw_body: const u8[:], client_sock: i64,
) -> i32 {
    if !platform_token::satisfies_scope(req_scope, "write") {
        return 403; // NoTokenScopeBypass: read < write < admin
    }
    if sleep_wake::claim_single_flight_wake(dep_id) {
        serving_ops::wake_all_sleeping_replicas(db, dep_id);
    }
    strip_top_level_json_keys(raw_body, clean_body);
    let route = serving_ops::select_route(db, dep_id, policy, clean_body);
    let sc = upstream_client::proxy_stream_to_client(db, route, clean_body, client_sock);
    return sc;
}""",
        ),
    ]

    scrolly_steps_html = []
    scrolly_frames_html = []
    scrolly_dots_html = []
    for idx, step in enumerate(scrolly_steps):
        (
            sid, num, title, desc, bullets, fname, pkg_badge, lang,
            doc_link, ch_link, caption, status_line, focus_lines, added_lines,
            callouts, code,
        ) = step
        active_cls = " is-active" if idx == 0 else ""
        bullets_html = "".join(f"<li>{html.escape(b)}</li>" for b in bullets)
        focus_lbl = _format_focus_range(focus_lines)
        scrolly_steps_html.append(
            f'<article class="kb-scrolly-step{active_cls}" data-scrolly-step="{idx}" data-scrolly-id="{sid}" tabindex="0">'
            f'<div class="kb-scrolly-step-meta">'
            f'<span class="kb-scrolly-num">{num}</span>'
            f'<span class="kb-chip-tag">{html.escape(pkg_badge)}</span>'
            f'</div>'
            f'<h3>{html.escape(title)}</h3>'
            f'<p>{html.escape(desc)}</p>'
            f'<ul class="kb-check-list">{bullets_html}</ul>'
            f'<div class="kb-tour-links">'
            f'<a class="kb-inline-link" href="{doc_link}">{_t(zh, "专题文档", "Deep dive")} <span aria-hidden="true">→</span></a>'
            f'<a class="kb-inline-link kb-inline-link--muted" href="{ch_link}">{_t(zh, "相关架构", "Related guide")}</a>'
            f'</div></article>'
        )

        rows_html = _render_code_rows(
            code, lang=lang, focus_lines=focus_lines, added_lines=added_lines, callouts=callouts
        )
        notes_html = _render_margin_notes(callouts, zh=zh)
        scrolly_frames_html.append(
            f'<div class="kb-scrolly-frame{active_cls}" data-scrolly-frame="{idx}" '
            f'data-filename="{html.escape(fname)}" data-badge="{html.escape(pkg_badge)}" '
            f'data-caption="{html.escape(caption)}" data-focus-range="{html.escape(focus_lbl)}" '
            f'data-status="{html.escape(status_line)}" data-raw="{html.escape(code.strip())}"'
            f'{"" if idx == 0 else " hidden"}>'
            f'<div class="kb-scrolly-stage-split">'
            f'<div class="kb-scrolly-code-col">'
            f'<pre class="kb-code-pre kb-scrolly-pre"><code class="kb-code-lines" data-lang="{lang}">{rows_html}</code></pre>'
            f'</div>'
            f'<svg class="kb-ann-svg" aria-hidden="true"></svg>'
            f'{notes_html}'
            f'</div>'
            f'</div>'
        )

        scrolly_dots_html.append(
            f'<button type="button" class="kb-scrolly-dot{active_cls}" data-scrolly-jump="{idx}" '
            f'aria-label="{num} {html.escape(title)}" title="{num} {html.escape(title)}">{num}</button>'
        )

    first = scrolly_steps[0]
    first_focus = _format_focus_range(first[12])
    sec_cls = "kb-scrolly kb-scrolly--embedded" if embedded else "k-section k-bounds kb-scrolly"
    head_link = "" if embedded else f'<a class="k-more-link" href="{arch_href}">{_t(zh, "深入全景架构设计", "Read full architecture")} <span aria-hidden="true">→</span></a>'
    return f"""<section class="{sec_cls}" data-kb-scrolly aria-label="{_t(zh, "推理栈滚动交互导览", "Interactive inference stack walkthrough")}">
    <div class="k-section-head">
      <div>
        <h2>{_t(zh, "向下滚动，代码随推理与调度架构逐行流畅变幻", "Scroll through the stack — code morphs line-by-line")}</h2>
        <p class="k-section-note">{_t(zh, "对齐 KBoot / klang 的 Spotlight 聚光灯与 FLIP 逐行变形动效：滚动或点击左侧步骤卡片，公共代码行平滑滑移至新位置，新增 + 行柔亮展开；右侧文档批注栏以引导线精准锚定关键代码行，保持代码区纯净连续。", "Aligned with KBoot & klang's Spotlight and FLIP line-morphing choreography: scroll or click any step on the left to glide shared lines into place and animate + additions, while right-side margin comments anchor cleanly to key lines with leader connectors so the code stays uninterrupted.")}</p>
      </div>
      {head_link}
    </div>

    <div class="kb-scrolly-layout">
      <div class="kb-scrolly-steps">
        {"".join(scrolly_steps_html)}
      </div>

      <div class="kb-scrolly-stage-col">
        <div class="kb-scrolly-sticky">
          <div class="kb-code-window kb-scrolly-window">
            <div class="kb-code-head">
              <div class="kb-code-file">
                <span class="kb-code-dots" aria-hidden="true"><i></i><i></i><i></i></span>
                <span data-scrolly-filename>{html.escape(first[5])}</span>
              </div>
              <div class="kb-code-actions">
                <span class="kb-code-badge" data-scrolly-badge>{html.escape(first[6])}</span>
                <button type="button" class="kb-code-copy" data-scrolly-copy data-kb-copy="{html.escape(first[15].strip())}" data-en="Copy" data-zh="复制">{_t(zh, "复制", "Copy")}</button>
              </div>
            </div>
            <div class="kb-scrolly-context">
              <span class="kb-scrolly-caption" data-scrolly-caption>{html.escape(first[10])}</span>
              <span class="kb-scrolly-focus-pill" data-scrolly-focus>{html.escape(first_focus)}</span>
            </div>
            <div class="kb-scrolly-progress" aria-hidden="true">
              <div class="kb-scrolly-progress-bar" data-scrolly-progress></div>
            </div>
            <div class="kb-scrolly-dots" role="tablist" aria-label="{_t(zh, "步骤快速跳转", "Step quick jump")}">
              {"".join(scrolly_dots_html)}
            </div>
            <div class="kb-scrolly-frames">
              <div class="kb-scrolly-live" data-scrolly-live></div>
              {"".join(scrolly_frames_html)}
            </div>
            <div class="kb-scrolly-status">
              <span class="kb-scrolly-led" aria-hidden="true"></span>
              <code data-scrolly-status>{html.escape(first[11])}</code>
            </div>
          </div>
        </div>
      </div>
    </div>
  </section>"""


def _render_code_card(filename, badge, code, lang="k", zh=False):
    joined_rows = _render_code_rows(code, lang=lang)
    copy_lbl = _t(zh, "复制", "Copy")
    return (
        f'<div class="kb-code-window">'
        f'<div class="kb-code-head">'
        f'<div class="kb-code-file"><span class="kb-code-dots" aria-hidden="true"><i></i><i></i><i></i></span>'
        f'<span>{html.escape(filename)}</span></div>'
        f'<div class="kb-code-actions">'
        f'<span class="kb-code-badge">{html.escape(badge)}</span>'
        f'<button type="button" class="kb-code-copy" data-kb-copy="{html.escape(code.strip())}" '
        f'data-en="Copy" data-zh="复制">{copy_lbl}</button>'
        f'</div></div>'
        f'<pre class="kb-code-pre"><code class="kb-code-lines" data-lang="{lang}">{joined_rows}</code></pre>'
        f'</div>'
    )


def render_guide_bot(root, zh, is_home=True):
    return ""


def render_landing(root, zh):
    pkg_cmd = "make package-kstack && sha256sum -c .build/dist/kstack-*.sha256"
    dev_cmd = "kact up -f kact.kstack.kcl   # Open http://127.0.0.1:18080/kstack/"
    mig_cmd = "./bin/kstack-migrate.sh shadow-verify --go-db /opt/gpuworks/server/data/gpuworks.db --stack-bin ./bin/stack-models"
    ver_cmd = "bash scripts/model-check.sh && python3 -B scripts/check-kstack-full.py"

    doc_base = f"{root}docs/zh/" if zh else f"{root}docs/"
    docs_href = f"{doc_base}index.html"
    qs_href = f"{doc_base}quickstart.html"
    arch_href = f"{doc_base}architecture.html"
    models_href = f"{doc_base}models.html"
    engines_href = f"{doc_base}engines.html"
    strat_href = f"{doc_base}strategies.html"
    gw_href = f"{doc_base}gateway.html"
    hw_href = f"{doc_base}hardware-and-clouds.html"
    feat_href = f"{doc_base}features.html"
    diag_href = f"{doc_base}diagrams.html"
    ver_href = f"{doc_base}verification.html"
    parity_href = f"{root}PARITY_MATRIX.html"

    hero_code = """import src.domain.route_selector;
import src.infrastructure.serving_ops;
import src.infrastructure.upstream_client;

// OpenAI /v1/chat/completions · /v1/responses · /v1/messages
fn forward_inference(
    db: const kboot_orm::Db&, dep_id: i64,
    policy: const u8[:], req_body: const u8[:],
    client_sock: i64
) -> i32 {
    // 1. Single-flight Wake-on-Request if replicas are sleeping
    if !serving_ops::ensure_awake_for_request(db, dep_id, 120000) {
        return 503;
    }
    // 2. HRW Prefix-Cache / Least-Load / PD Disagg selection
    let route = serving_ops::select_route(db, dep_id, policy, req_body);
    if route.is_pd {
        // vLLM kv_transfer_params OR SGLang bootstrap_room
        dispatch_pd_prefill(db, route, req_body);
    }
    // 3. Post-DNS SSRF pinned connect + true Chunked SSE stream
    var stats = upstream_client::StreamStats { .. };
    return upstream_client::proxy_stream_to_client(
        db, route.decode_url, "POST", "/v1/chat/completions",
        req_body, client_sock, stats
    );
}"""

    scrolly_html = render_scrolly_walkthrough(root, zh, embedded=False)

    # --- 14 Filterable Capabilities & Subsystems ---
    modules = [
        ("models", "models", _t(zh, "全模态模型", "All Modalities"),
         _t(zh, "LLM（Qwen2.5/DeepSeek-R1/Llama3）、VLM、BGE Embedding/Rerank、Whisper ASR/TTS、FLUX 图像与视频生成，BF16/FP8/AWQ/GGUF 显存自动拟合。",
            "LLM (Qwen2.5/DeepSeek-R1/Llama3), VLM, BGE Embedding/Rerank, Whisper ASR/TTS, FLUX Image & Video with BF16/FP8/AWQ/GGUF VRAM fit."),
         "Qwen · DeepSeek · BGE · FLUX", models_href),
        ("engines", "models", _t(zh, "6 大引擎", "6 Engines"),
         _t(zh, "统一编排 vLLM、SGLang、llama.cpp、华为昇腾 MindIE、kstack-embeddings 与 Diffusers，支持 Docker/Podman/K3s/KRun 与 Ray 多节点。",
            "Unified orchestration for vLLM, SGLang, llama.cpp, Huawei MindIE, kstack-embeddings & Diffusers over Docker/Podman/K3s/KRun & Ray."),
         "vLLM · SGLang · llama.cpp · MindIE", engines_href),
        ("routing", "strategy", _t(zh, "副本路由", "Routing"),
         _t(zh, "无锁原子 Round-Robin、实时 in_flight Least-Load、4096B Rendezvous（HRW）前缀缓存亲和、自定义 Affinity-Key 与发包前自动容错。",
            "Lock-free atomic Round-Robin, live in_flight Least-Load, 4096B HRW prefix-cache affinity, Affinity-Key & pre-send failover."),
         "RR · Least-Load · HRW Prefix", strat_href),
        ("pd-disagg", "strategy", _t(zh, "PD 分离", "PD Disagg"),
         _t(zh, "原生支持 vLLM 两阶段 kv_transfer_params 透传与 SGLang bootstrap_room 并发 PD 分离，消除长文本 Prefill 对 Decode TPOT 的拖尾抖动。",
            "Native vLLM 2-stage kv_transfer_params and SGLang concurrent bootstrap_room PD disaggregation eliminating prefill-decode interference."),
         "vLLM 2-Stage · SGLang Concurrent", strat_href + "#pd-disaggregation"),
        ("scheduling", "strategy", _t(zh, "调度与让位", "Scheduling"),
         _t(zh, "spread / pack / dedicated 多节点放置、10 种 yield_policy 优先级抢占让位、Cron 定时休眠卸载与单飞 Wake-on-Request 唤醒。",
            "spread / pack / dedicated placement, 10 yield policies, Cron sleep/wake schedules, and single-flight Wake-on-Request."),
         "spread · pack · yield · Wake-on-Req", strat_href),
        ("gateway", "strategy", _t(zh, "OpenAI /v1/*", "OpenAI /v1/*"),
         _t(zh, "35 个数据面端点：真流式 SSE、/v1/responses、Anthropic /v1/messages、wss:// /v1/realtime、逐行 Checkpoint 异步 Batch、并发压测与 MCP。",
            "35 data-plane endpoints: true SSE, /v1/responses, Anthropic /v1/messages, wss:// /v1/realtime, checkpointed async Batch, Benchmarks & MCP."),
         "35 Endpoints · 16-Worker SSE Pool", gw_href),
        ("accelerators", "hardware", _t(zh, "7 厂商加速卡", "7 Vendors"),
         _t(zh, "NVIDIA NVML v3（温度/功耗/NVLink/MIG/外部占卡/XID 隔离）、Apple Metal、AMD ROCm、华为昇腾 NPU、海光 DCU、百度昆仑 XPU、平头哥 PPU。",
            "NVIDIA NVML v3 (util/VRAM/temp/power/NVLink/MIG/XID), Apple Metal, AMD ROCm, Huawei Ascend, Hygon DCU, Baidu Kunlun & T-Head PPU."),
         "NVML · Metal · ROCm · Ascend · DCU", hw_href),
        ("agent", "hardware", _t(zh, "节点 Agent", "Node Agent"),
         _t(zh, "纯 K kstack-agent 经单条 WSS 隧道复用 54 路流与 RPC，自动兼容 Go yamux v0 实现混合舰队，含 SSH 预检安装、Doctor、灰度升级与 PTY 终端。",
            "Pure-K kstack-agent multiplexing 54 streams/RPCs over WSS with Go yamux v0 interop, SSH precheck/install, Doctor, canary upgrade & POSIX PTY."),
         "agent_mux · yamux v0 · POSIX PTY", arch_href),
        ("network", "hardware", _t(zh, "RDMA & 网络", "RDMA & Net"),
         _t(zh, "自动过滤虚拟网卡，枚举全量 InfiniBand HCA 端口与 RoCEv2 GID，支持多节点全网状 TCP/RDMA 带宽与延迟实测（严禁伪造回环数据）。",
            "Filters virtual NICs, enumerates all IB HCA ports & RoCEv2 GIDs, and runs fail-closed multi-node full-mesh TCP/RDMA benchmarks."),
         "IB / RoCEv2 · Full-Mesh Bench", hw_href),
        ("clouds", "cloud", _t(zh, "7 大 GPU 云", "7 Clouds"),
         _t(zh, "真实协议对接阿里云、AutoDL、CompShare、DigitalOcean、RunPod、Vast.ai 与 ZStack，支持实例同步、开关机、扩缩容与 Agent 自动部署。",
            "Real protocol drivers for Aliyun, AutoDL, CompShare, DigitalOcean, RunPod, Vast.ai & ZStack with sync, power, resize & auto-agent install."),
         "Aliyun · RunPod · Vast · DO · ZStack", hw_href),
        ("hetero", "cloud", _t(zh, "K8s & Slurm", "K8s & Slurm"),
         _t(zh, "幂等下发外部 K8s Namespace/Secret/DaemonSet（零明文 Token），原生纳管 Slurm HPC 集群 GPU 节点上报与生命周期调度。",
            "Idempotent external K8s Namespace/Secret/DaemonSet (zero plaintext token) and Slurm HPC GPU node enrollment & reporting."),
         "K8s DaemonSet · Slurm HPC", hw_href),
        ("distribution", "cloud", _t(zh, "OCI 与存储", "OCI & Storage"),
         _t(zh, "OCI v2 校验缓存与 401 Bearer 续期、HF/ModelScope/S3 断点续传与节点 P2P 中继、O(1)-RAM 流式大文件上传与 fseeko HTTP 206 Range。",
            "Verified OCI v2 cache + 401 refresh, HF/ModelScope/S3 resumable downloads + P2P sync, O(1)-RAM streaming uploads & fseeko 206 Range."),
         "OCI v2 · P2P Relay · O(1) 256 KiB", feat_href),
        ("observability", "ops", _t(zh, "观测与 AI 助手", "Obs & AI Ops"),
         _t(zh, "SQLite TSDB 精确 SQL 分位数、长连接 /api/v1/events SSE、容器实时日志流、Prometheus/OTLP 导出、.tar.gz 诊断包与流式集群 AI 诊断助手。",
            "Exact SQL percentiles, persistent /api/v1/events SSE, live container logs, Prometheus/OTLP export, .tar.gz diag bundles & streaming AI ops."),
         "TSDB · OTLP · EventBus · AI Ops", feat_href),
        ("security", "ops", _t(zh, "安全与零停机迁移", "Security & Cutover"),
         _t(zh, "fail-closed RBAC、read<write<admin 令牌格、DNS 防重绑定 SSRF、AES-256-GCM/ChaCha20 加密、插件沙箱与 Go 版 KStack 30 秒可回滚平滑切流。",
            "Fail-closed RBAC, read<write<admin token lattice, post-DNS SSRF guard, AEAD encryption, plugin sandbox & verified 30s Go->K cutover."),
         "RBAC · SSRF · AEAD · kstack-migrate", ver_href),
    ]

    pkg_cards_html = "".join(
        f'<a class="kb-pkg-card" href="{href}" data-pkg-cat="{cat}">'
        f'<div class="kb-pkg-top"><strong>{html.escape(name)}</strong><span>{html.escape(layer)}</span></div>'
        f'<p>{html.escape(desc)}</p>'
        f'<code class="kb-pkg-api">{html.escape(api)}</code>'
        f'</a>'
        for name, cat, layer, desc, api, href in modules
    )

    # --- 5 Real-World Inference & Deployment Recipes ---
    recipes = [
        (
            _t(zh, "千亿推理模型 · SGLang 并发 PD 分离集群", "Reasoning LLM · SGLang Concurrent PD Cluster"),
            _t(zh, "部署 DeepSeek-R1 / Qwen2.5-32B，分离 Prefill 与 Decode 池并通过 bootstrap_room + RDMA 直拉 KV Cache，稳定高并发长上下文 TPOT。",
               "Serve DeepSeek-R1 / Qwen2.5-32B with dedicated Prefill & Decode pools linked via bootstrap_room + RDMA KV transfer for jitter-free TPOT."),
            ["SGLang", "pd_disagg", "RDMA / IB", "SSE Pool"],
            "POST /api/v1/deployments  {\"engine\":\"sglang\",\"routing_policy\":\"pd_disagg\"}",
            strat_href,
        ),
        (
            _t(zh, "高吞吐代码/对话 · vLLM + HRW 前缀缓存亲和", "High-Throughput Chat · vLLM + HRW Prefix-Cache"),
            _t(zh, "多副本 vLLM 开启自动前缀缓存并配置 routing_policy=prefix_cache，通过 4096B Rendezvous 一致性哈希最大化多轮对话 KV 命中率。",
               "Multi-replica vLLM with automatic prefix caching and 4096B Rendezvous (HRW) hashing to maximize multi-turn KV-cache hit ratio."),
            ["vLLM", "prefix_cache", "HRW Hash", "TTFT/TPOT"],
            "POST /v1/chat/completions  -H 'X-KStack-Affinity-Key: repo-ctx-42'",
            strat_href,
        ),
        (
            _t(zh, "低谷省显存 · 休眠卸载 + Wake-on-Request 弹性部署", "Cost-Optimized · Sleep Offload + Wake-on-Request"),
            _t(zh, "为低频或多模型共享集群配置 Cron 夜间休眠与 yield_policy=sleep，高优模型抢占显存，低频模型在首请求到达时单飞自动唤醒。",
               "Schedule off-peak Cron sleep + yield_policy=sleep on shared GPU nodes; priority jobs reclaim VRAM while idle models wake single-flight on demand."),
            ["sleep_wake", "yield_policy", "Cron", "TLA+"],
            "POST /api/v1/deployments/1/schedules  {\"cron\":\"0 22 * * *\",\"action\":\"sleep\"}",
            strat_href,
        ),
        (
            _t(zh, "国产异构与边缘 · 昇腾 MindIE + llama.cpp 混合纳管", "Domestic & Edge · Ascend MindIE + llama.cpp Fleet"),
            _t(zh, "同一控制面同时纳管昇腾 910B（MindIE 自动挂载 /dev/davinci）、海光 DCU / AMD ROCm 及 Apple Metal / GGUF 边缘节点。",
               "Unify Huawei Ascend 910B (MindIE /dev/davinci), Hygon DCU / AMD ROCm, and Apple Metal / llama.cpp GGUF edge hosts under one control plane."),
            ["MindIE", "llama.cpp", "7 Accelerators", "K3s / Docker"],
            "kstack-agent --server https://kstack.internal --token-file /etc/kstack/token",
            engines_href,
        ),
        (
            _t(zh, "Go 版 KStack 零停机平滑替换与 30 秒回滚", "Zero-Downtime Go-KStack Cutover & 30s Rollback"),
            _t(zh, "保留正在运行的推理容器与现有 Argon2id API Key，先影子只读核验、再切流接管并兼容旧 Go Agent（yamux v0），随时支持 30 秒回滚。",
               "Keep live inference containers & Go Argon2id API keys untouched: shadow-verify read-only, cut over with mixed yamux v0 interop, and retain 30s rollback."),
            ["adopt-go", "yamux v0", "Argon2id", "30s Rollback"],
            "./bin/kstack-migrate.sh cutover --go-db /opt/gpuworks/server/data/gpuworks.db",
            qs_href,
        ),
    ]

    projects_html = "".join(
        f'<article class="kb-proj-card">'
        f'<div class="kb-proj-head"><h3>{html.escape(title)}</h3>'
        f'<div class="kb-proj-tags">{"".join(f"<span>{html.escape(tag)}</span>" for tag in tags)}</div></div>'
        f'<p>{html.escape(desc)}</p>'
        f'<div class="kb-proj-cmd"><code>$ {html.escape(cmd)}</code></div>'
        f'<div class="kb-proj-links">'
        f'<a href="{href}">{_t(zh, "阅读完整方案", "Read full guide")} →</a>'
        f'<a href="{diag_href}">{_t(zh, "查看架构图解", "View architecture diagram")}</a>'
        f'</div></article>'
        for title, desc, tags, cmd, href in recipes
    )

    curriculum = [
        (
            _t(zh, "第一篇 · 架构与模型生态", "Part I · Architecture & Models"),
            _t(zh, "四层 DDD 内核、全模态模型与显存拟合", "4-Layer DDD, Multi-Modal Models & VRAM Fit"),
            _t(zh, "深入 stack-models / kstack-agent / kstack-web 三二进制协同、LLM/Reasoning/VLM/Embedding/Audio/Image 模型矩阵与量化显存估算。",
               "Master the 3-binary topology, full multi-modal model catalog (LLM/Reasoning/VLM/Embedding/Audio/Image/Video), and VRAM/TP fitting."),
            models_href,
        ),
        (
            _t(zh, "第二篇 · 推理引擎与智能策略", "Part II · Engines & Inference Strategies"),
            _t(zh, "6 大引擎编排、HRW 路由、PD 分离与唤醒调度", "6 Engines, HRW Routing, PD Disagg & Wake"),
            _t(zh, "掌握 vLLM / SGLang / llama.cpp / MindIE / Diffusers 参数映射、两阶段与并发 PD 分离、spread/pack/yield 调度与单飞 Wake-on-Request。",
               "Dive into vLLM/SGLang/llama.cpp/MindIE/Diffusers orchestration, sequential & concurrent PD disaggregation, placement/yield, and single-flight wake."),
            strat_href,
        ),
        (
            _t(zh, "第三篇 · 异构算力与形式化保障", "Part III · Compute Fabric & Formal Proofs"),
            _t(zh, "7 厂商加速卡、7 云、K8s/Slurm 与 86 套 TLA+", "7 Accelerators, 7 Clouds, K8s/Slurm & 86 TLA+"),
            _t(zh, "贯通 NVML/Metal/ROCm/Ascend/Hygon/Kunlun/PPU、外部云与 HPC 纳管、IB/RoCEv2 网状压测、86 套 TLA+ 与 48 项 Z3 生产验证。",
               "Explore 7 accelerator drivers, 7 cloud APIs, K8s/Slurm enrollment, IB/RoCEv2 mesh benchmarks, and 86 TLA+ + 48 Z3 proofs."),
            ver_href,
        ),
    ]

    curriculum_html = "".join(
        f'<a class="kb-stage-card" href="{href}">'
        f'<span class="kb-stage-kicker">{html.escape(kicker)}</span>'
        f'<h3>{html.escape(title)} <span aria-hidden="true">→</span></h3>'
        f'<p>{html.escape(desc)}</p></a>'
        for kicker, title, desc, href in curriculum
    )

    return f"""<div class="k-landing-page k-landing-clean kb-home">
  <!-- 1. Code-First Split Hero -->
  <section class="kb-hero k-bounds" aria-labelledby="kb-hero-title">
    <div class="kb-hero-grid">
      <div class="kb-hero-copy">
        <div class="kb-pill-note">
          <span class="kb-pill-dot" aria-hidden="true"></span>
          <span>{_t(zh, "100% 纯 K GPU 算力与 AI 推理平台 · 505 真实端点 · 6 推理引擎 · 7 加速卡 · 86 套 TLA+", "100% Pure-K GPU Compute & AI Inference Platform · 505 REAL Endpoints · 6 Engines · 7 Vendors · 86 TLA+")}</span>
        </div>
        <h1 id="kb-hero-title">{_t(zh, "为异构算力与大规模推理而生的纯 K 云原生平台", "Pure-K GPU compute & AI inference platform built for production")}</h1>
        <p class="kb-hero-lead">{_t(zh, "KStack 以三个原生 AOT 纯 K 二进制（stack-models / kstack-agent / kstack-web）统一 OpenAI 全模态推理网关、vLLM / SGLang / llama.cpp / MindIE 6 大引擎编排、HRW 前缀路由与 PD 分离、7 厂商加速卡与 7 大外部云纳管——零 GC 停顿、34.7 MB 稳态内存、86 套 TLA+ 与 48 项 Z3 证明守护，并支持零停机无缝替换 Go 版 KStack。", "KStack unifies an OpenAI-compatible multi-modal /v1/* gateway, 6 inference engines (vLLM, SGLang, llama.cpp, MindIE, kstack-embeddings, Diffusers), HRW prefix-cache & PD-disaggregated routing, 7 hardware accelerator vendors, and 7 external GPU clouds in three native Pure-K AOT binaries — zero GC pauses, 34.7 MB steady RSS, 86 TLA+ specs, 48 Z3 proofs, and verified zero-downtime Go-KStack replacement.")}</p>

        <div class="kb-hero-ctas">
          <a class="k-cover-btn k-cover-btn--primary" href="{qs_href}">{_t(zh, "快速部署与平滑迁移", "Quick Start & Cutover")} <span aria-hidden="true">→</span></a>
          <a class="k-cover-btn k-cover-btn--secondary" href="{docs_href}">{_t(zh, "浏览完整文档", "Browse Docs")}</a>
          <a class="kb-text-cta" href="{strat_href}">{_t(zh, "推理策略与 PD 分离", "Routing & PD Strategies")} <span aria-hidden="true">→</span></a>
        </div>

        <div class="k-cmd-dock kb-hero-dock" role="region" aria-label="{_t(zh, "快速命令", "Quick CLI commands")}">
          <div class="k-cmd-tabs" role="tablist">
            <button type="button" class="k-cmd-tab" aria-selected="true" data-cmd="{html.escape(pkg_cmd)}">{_t(zh, "离线打包", "Build Bundle")}</button>
            <button type="button" class="k-cmd-tab" aria-selected="false" data-cmd="{html.escape(dev_cmd)}">{_t(zh, "本地全栈启动", "Local Dev")}</button>
            <button type="button" class="k-cmd-tab" aria-selected="false" data-cmd="{html.escape(mig_cmd)}">{_t(zh, "Go 影子迁移", "Shadow Verify")}</button>
            <button type="button" class="k-cmd-tab" aria-selected="false" data-cmd="{html.escape(ver_cmd)}">{_t(zh, "TLA+ & 全量 E2E", "TLA+ & E2E")}</button>
          </div>
          <div class="k-cmd-bar">
            <span class="k-cmd-prompt" aria-hidden="true">$</span>
            <code class="k-cmd-code" id="k-hero-cmd">{html.escape(pkg_cmd)}</code>
            <button type="button" class="k-cmd-copy" id="k-hero-cmd-copy" data-en="Copy" data-zh="复制">{_t(zh, "复制", "Copy")}</button>
          </div>
        </div>
      </div>

      <div class="kb-hero-code">
        {_render_code_card("src/application/v1_gateway.k", "Pure-K · Chunked SSE · PD Disagg", hero_code, lang="k", zh=zh)}
      </div>
    </div>
  </section>

  <!-- 2. Scroll-Morphing Code Spotlight Walkthrough -->
  {scrolly_html}

  <!-- 3. Interactive 5-Dimension Pure-K KStack Telemetry & Parity Explorer -->
  <section class="k-section k-bounds kb-rust-bench" id="kb-rust-bench" aria-labelledby="kb-rust-bench-heading">
    <div class="k-section-head">
      <div>
        <h2 id="kb-rust-bench-heading">{_t(zh, "生产级实测全景：推理性能、体量开销、多引擎矩阵与形式化门禁", "Production telemetry across gateway latency, footprint, engines, hardware & proofs")}</h2>
        <p class="k-section-note">{_t(zh, "所有指标均来自仓库内可一键复现的真实集成套件（check-kstack-perf / chaos / soak / dual-track / full-matrix / prod-hardening / model-check.sh / check-kstack-full），零假数据、零降级 Mock。", "Every number is reproduced directly by in-repo real execution suites (perf, chaos, soak, dual-track, full-matrix, prod-hardening, TLC TLA+, Z3 & live Chromium E2E) — zero stubs, zero synthetic mocks.")}</p>
      </div>
      <a class="k-more-link" href="{ver_href}">{_t(zh, "查看完整验证与实测报告", "Full verification report")} <span aria-hidden="true">→</span></a>
    </div>

    <div class="k-metric-bento">
      <div class="k-metric-tile">
        <span class="k-serial">ZERO-STUB CONTRACT PARITY</span>
        <strong class="k-metric-big">505<span>/505</span></strong>
        <p>{_t(zh, "402 控制面 + 35 /v1/* + 54 Agent + 7 硬件 + 7 云全量 REAL", "402 CP + 35 /v1/* + 54 Agent + 7 HW + 7 Clouds — 0 STUB")}</p>
      </div>
      <div class="k-metric-tile">
        <span class="k-serial">SSE GATEWAY OVERHEAD</span>
        <strong class="k-metric-big">1.5<span>ms</span></strong>
        <p>{_t(zh, "16-Worker 独立 SSE 池透传，控制面 P50 0.5–5 ms", "Detached 16-worker SSE pool, control-plane P50 0.5–5 ms")}</p>
      </div>
      <div class="k-metric-tile">
        <span class="k-serial">60S CHAOS SOAK RSS</span>
        <strong class="k-metric-big">34.7<span>MB</span></strong>
        <p>{_t(zh, "16,430 ops 0 错误 0 FD 泄漏，全栈发布包仅 4.9 MB", "16,430 ops, 0 errors, 0 FD leaks; 4.9 MB release tarball")}</p>
      </div>
      <div class="k-metric-tile">
        <span class="k-serial">FORMAL &amp; BROWSER GATES</span>
        <strong class="k-metric-big">86<span>TLA+</span></strong>
        <p>{_t(zh, "400 不变式 · 351 反例 · 48 Z3 · 52 路由 / 133 组件 100% E2E", "400 invariants · 351 counterexamples · 48 Z3 · 100% Chromium E2E")}</p>
      </div>
    </div>

    <div class="k-bench-explorer">
      <div class="k-bench-bar-head">
        <div class="kb-rust-tabs" role="tablist" aria-label="{_t(zh, "切换能力与实测维度", "Select telemetry dimension")}">
          <button type="button" class="kb-rust-tab" data-rust-dim="gateway" aria-pressed="true">{_t(zh, "推理网关与并发 (5)", "Gateway & Concurrency (5)")}</button>
          <button type="button" class="kb-rust-tab" data-rust-dim="footprint" aria-pressed="false">{_t(zh, "体量、内存与流式 (5)", "Footprint & O(1) RAM (5)")}</button>
          <button type="button" class="kb-rust-tab" data-rust-dim="engines" aria-pressed="false">{_t(zh, "引擎与推理策略 (5)", "Engines & Strategies (5)")}</button>
          <button type="button" class="kb-rust-tab" data-rust-dim="hardware" aria-pressed="false">{_t(zh, "异构硬件与多云 (4)", "Hardware & Clouds (4)")}</button>
          <button type="button" class="kb-rust-tab" data-rust-dim="verification" aria-pressed="false">{_t(zh, "形式化与安全门禁 (5)", "Formal & Security (5)")}</button>
        </div>
        <span class="k-bench-legend"><i></i>{_t(zh, "对比基线为传统 Go 参考实现与人工巡检流程，所有 KStack 数据均经自动化脚本实测", "Compared against legacy Go reference & manual QA; all KStack metrics measured by automated suites")}</span>
      </div>
      <div class="kb-rust-rows" id="kb-rust-rows"></div>
      <div class="kb-rust-footnote">
        <span>{_t(zh, "完整 514 项协议契约（505 REAL + 9 Kense 原生承接白名单）与 Go vs Pure-K 双轨 Schema 零缺失报告持续维护于仓库根目录。", "The full 514-item parity ledger (505 REAL + 9 Kense-native integrations) and Go vs Pure-K dual-track contract report are maintained live in-repo.")}</span>
        <a class="kb-inline-link" href="{parity_href}">{_t(zh, "查阅 PARITY_MATRIX 全量对齐矩阵", "Inspect PARITY_MATRIX.md")} <span aria-hidden="true">→</span></a>
      </div>
    </div>
  </section>

  <!-- 4. Filterable 14 Capabilities & Subsystems -->
  <section class="k-section k-bounds kb-packages" id="kb-packages" aria-labelledby="kb-packages-heading">
    <div class="k-section-head">
      <div>
        <h2 id="kb-packages-heading">{_t(zh, "14 大核心能力域，覆盖从底层加速卡到上层推理策略", "14 core subsystems from silicon drivers to inference strategies")}</h2>
        <p class="k-section-note">{_t(zh, "按分层快速筛选模型生态、推理引擎、路由与调度策略、异构算力底座、云集群分发及生产可观测/安全模块。", "Filter across models & engines, routing & scheduling strategies, heterogeneous hardware, cloud/OCI distribution, and observability/security.")}</p>
      </div>
      <a class="k-more-link" href="{feat_href}">{_t(zh, "查看全量平台功能清单", "Full platform features")} <span aria-hidden="true">→</span></a>
    </div>

    <div class="kb-filter-bar" role="tablist" aria-label="{_t(zh, "按能力域筛选模块", "Filter capabilities by layer")}">
      <button type="button" class="kb-filter-btn" data-pkg-filter="all" aria-pressed="true">{_t(zh, "全部 14 模块", "All 14")}</button>
      <button type="button" class="kb-filter-btn" data-pkg-filter="models" aria-pressed="false">{_t(zh, "模型与推理引擎", "Models & Engines")}</button>
      <button type="button" class="kb-filter-btn" data-pkg-filter="strategy" aria-pressed="false">{_t(zh, "推理策略与网关", "Strategies & Gateway")}</button>
      <button type="button" class="kb-filter-btn" data-pkg-filter="hardware" aria-pressed="false">{_t(zh, "加速卡、Agent 与网络", "Hardware, Agent & Net")}</button>
      <button type="button" class="kb-filter-btn" data-pkg-filter="cloud" aria-pressed="false">{_t(zh, "外部云、集群与分发", "Clouds, K8s & Storage")}</button>
      <button type="button" class="kb-filter-btn" data-pkg-filter="ops" aria-pressed="false">{_t(zh, "观测、安全与迁移", "Obs, Security & Cutover")}</button>
    </div>

    <div class="kb-pkg-grid" id="kb-pkg-grid">
      {pkg_cards_html}
    </div>
  </section>

  <!-- 5. Production Inference Recipes & 3-Part Architecture Deep Dive -->
  <section class="k-section k-bounds kb-learn" id="kb-learn" aria-labelledby="kb-learn-heading">
    <div class="k-section-head">
      <div>
        <h2 id="kb-learn-heading">{_t(zh, "5 大生产推理场景实战 + 三篇体系化深度文档", "5 production inference recipes & 3-part architecture guide")}</h2>
        <p class="k-section-note">{_t(zh, "覆盖 PD 分离推理、HRW 前缀缓存、休眠按需唤醒、国产异构混部与 Go 版零停机切流等高频生产拓扑。", "Covering PD disaggregation, HRW prefix-cache routing, sleep/wake-on-request, domestic heterogeneous fleets, and zero-downtime Go cutover.")}</p>
      </div>
      <a class="k-more-link" href="{engines_href}">{_t(zh, "查阅推理引擎与模板手册", "Explore engines & templates")} <span aria-hidden="true">→</span></a>
    </div>

    <div class="kb-proj-grid">
      {projects_html}
    </div>

    <div class="kb-curriculum">
      {curriculum_html}
    </div>
  </section>

  <!-- 6. Production Guarantees, Diagrams & Verification Pillars -->
  <section class="k-section k-bounds kb-proofs" id="kb-proofs" aria-labelledby="kb-proofs-heading">
    <div class="k-section-head">
      <div>
        <h2 id="kb-proofs-heading">{_t(zh, "7 张高清架构图解、86 套 TLA+ 与全栈生产门禁", "7 vector architecture diagrams, 86 TLA+ specs & full E2E gates")}</h2>
        <p class="k-section-note">{_t(zh, "所有架构图解均支持明暗主题自动切换与点击放大检视；关键域源码与 TLA+ 规约均可在站内高亮直阅。", "Every SVG diagram ships with crisp light & dark variants and click-to-zoom lightbox; core Pure-K domain modules and TLA+ specs are syntax-highlighted in-site.")}</p>
      </div>
      <a class="k-more-link" href="{diag_href}">{_t(zh, "打开 7 张矢量图解集", "Open 7 vector diagrams")} <span aria-hidden="true">→</span></a>
    </div>

    <div class="k-clean-pillars">
      <article class="k-pillar-card">
        <h3><a href="{diag_href}">{_t(zh, "7 张高清双语矢量架构图解", "7 Bilingual Vector Diagrams")} <span aria-hidden="true">→</span></a></h3>
        <p>{_t(zh, "全景四层 DDD、推理路由与 PD 分离、显存调度与休眠唤醒、全模态模型与 6 引擎、Agent 双协议隧道、7 加速卡/7 云与验证矩阵。", "Full 4-layer DDD, routing & PD disaggregation, VRAM scheduling & wake FSM, 6-engine matrix, dual-protocol agent tunnel, 7 accelerators/clouds, and proof matrix.")}</p>
      </article>
      <article class="k-pillar-card">
        <h3><a href="{ver_href}">{_t(zh, "86 套 TLA+ · 48 项 Z3 · 29 项安全对抗", "86 TLA+ · 48 Z3 · 29 Hardening Checks")} <span aria-hidden="true">→</span></a></h3>
        <p>{_t(zh, "100% 源码溯源门禁、400 条不变式与 351 个负反例突变杀伤、185 个 K 文件零动态 SQL、52 路由 & 133 组件实时浏览器 E2E 全绿。", "100% traceability gate, 400 checked invariants, 351 negative counterexamples, 0 dynamic SQL across 185 K files, and 100% live Chromium E2E.")}</p>
      </article>
      <article class="k-pillar-card">
        <h3><a href="{qs_href}">{_t(zh, "零停机无缝替换 Go 版 KStack", "Zero-Downtime Go-KStack Cutover")} <span aria-hidden="true">→</span></a></h3>
        <p>{_t(zh, "兼容旧版 Argon2id API Key 与运行中 GPU 容器，同时服务 Go yamux v0 与纯 K kstack-agent，附带影子核验与 30 秒回滚脚本。", "Preserves live GPU containers and Go Argon2id API keys, auto-bridges Go yamux v0 and Pure-K agents, with turnkey shadow-verify and 30s rollback.")}</p>
      </article>
    </div>
  </section>
</div>"""


def render_spec_open(zh):
    return '<section class="k-spec-section k-bounds" hidden aria-hidden="true">'


def render_spec_close():
    return "</section>"


def render_landing_footer(root, zh, source_rel):
    doc_base = f"{root}docs/zh/" if zh else f"{root}docs/"
    docs_home = f"{doc_base}index.html"
    qs = f"{doc_base}quickstart.html"
    arch = f"{doc_base}architecture.html"
    models = f"{doc_base}models.html"
    engines = f"{doc_base}engines.html"
    strat = f"{doc_base}strategies.html"
    gw = f"{doc_base}gateway.html"
    hw = f"{doc_base}hardware-and-clouds.html"
    feat = f"{doc_base}features.html"
    diag = f"{doc_base}diagrams.html"
    ver = f"{doc_base}verification.html"
    parity = f"{root}PARITY_MATRIX.html"
    return f"""<footer class="k-company-footer k-bounds">
  <div class="k-footer-card">
    <div class="k-footer-grid">
      <div class="k-footer-brand">
        <a class="k-footer-lockup" href="{root}{"README.zh-CN.html" if zh else "index.html"}">
          <svg width="22" height="22" viewBox="0 0 100 100" fill="none" aria-hidden="true">
            <defs>
              <clipPath id="kense-bars-footer">
                <path d="M42.2 12.8H48.4L62.2 31.1L56.7 36.3L38.1 16.9L41.4 13.4Z"/>
                <path d="M55.3 12.8H65.1L72.9 22.8L66.5 27.9L55.3 13.5Z"/>
                <path d="M71.8 12.8H84.1L76.5 18.9L71.8 12.8Z"/>
              </clipPath>
            </defs>
            <path fill="currentColor" d="M33.8 14.6V46.7L47.0 35.8L52.2 41.3L38.0 54.0H57.4L85.8 86.4H57.3L34.0 61.2V72.5L17.6 86.8H14.2V34.0Z"/>
            <g fill="currentColor">
              <path d="M42.2 12.8H48.4L62.2 31.1L56.7 36.3L38.1 16.9L41.4 13.4Z"/>
              <path d="M55.3 12.8H65.1L72.9 22.8L66.5 27.9L55.3 13.5Z"/>
              <path d="M71.8 12.8H84.1L76.5 18.9L71.8 12.8Z"/>
            </g>
            <path clip-path="url(#kense-bars-footer)" fill="#4D60FD" d="M36 11H86V14.2C83.2 14.2 81.8 14.8 79.8 14.5C77.5 14.1 76.2 13.0 74.0 15.2C71.8 17.4 69.2 17.0 66.8 15.7C64.2 14.4 62.2 16.2 60.0 20.1C57.6 24.0 54.4 16.4 50.8 17.2C47.5 17.9 45.2 21.2 41.8 21.1C39.2 21.0 37.2 18.2 36 16.5Z"/>
          </svg>
          <span>KStack</span>
        </a>
        <p>{_t(zh, "100% 纯 K GPU 算力调度、多引擎编排与全模态 AI 推理平台，经 86 套 TLA+ 与 48 项 Z3 形式化验证。", "100% Pure-K GPU compute orchestration and multi-modal AI inference platform, formally verified with 86 TLA+ specs and 48 Z3 proofs.")}</p>
      </div>
      <div class="k-footer-col">
        <h3>{_t(zh, "架构与入门", "Architecture & Start")}</h3>
        <ul>
          <li><a href="{docs_home}">{_t(zh, "文档总览", "Documentation Index")}</a></li>
          <li><a href="{qs}">{_t(zh, "快速部署与平滑迁移", "Quick Start & Cutover")}</a></li>
          <li><a href="{arch}">{_t(zh, "系统架构设计", "System Architecture")}</a></li>
          <li><a href="{diag}">{_t(zh, "7 张矢量架构图解", "7 Vector Diagrams")}</a></li>
        </ul>
      </div>
      <div class="k-footer-col">
        <h3>{_t(zh, "模型、引擎与策略", "Models, Engines & Routing")}</h3>
        <ul>
          <li><a href="{models}">{_t(zh, "全模态模型生态", "Model Ecosystem")}</a></li>
          <li><a href="{engines}">{_t(zh, "6 大推理引擎编排", "6 Inference Engines")}</a></li>
          <li><a href="{strat}">{_t(zh, "推理策略、路由与 PD 分离", "Routing, PD & Scheduling")}</a></li>
          <li><a href="{gw}">{_t(zh, "OpenAI /v1/* 数据面", "OpenAI /v1/* Data Plane")}</a></li>
        </ul>
      </div>
      <div class="k-footer-col">
        <h3>{_t(zh, "算力、能力与验证", "Compute, Ops & Proofs")}</h3>
        <ul>
          <li><a href="{hw}">{_t(zh, "7 加速卡 · 7 云 · K8s/Slurm", "7 Accelerators · 7 Clouds")}</a></li>
          <li><a href="{feat}">{_t(zh, "存储、观测、终端与插件", "Storage, Obs, PTY & Plugins")}</a></li>
          <li><a href="{ver}">{_t(zh, "86 TLA+ · 48 Z3 · 100% E2E", "Formal Proofs & Benchmarks")}</a></li>
          <li><a href="{parity}">{_t(zh, "514 项协议对齐矩阵", "514-Item Parity Matrix")}</a></li>
        </ul>
      </div>
    </div>
    <div class="k-footer-legal">
      <span>© KStack · Kense Labs</span>
      <a href="{docs_home}">{_t(zh, "KStack 官方文档", "KStack Documentation")}</a>
    </div>
  </div>
</footer>"""
