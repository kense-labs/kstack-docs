namespace engine_orchestrator;
import std;
import os;
import net;
import json;
import ffi;
import kboot_ddd;
import kboot_orm;
import kboot_http;
import .platform_store;
import .pull_store;
import .serving_ops;
import .event_bus;
import .agent_hub;

// Infrastructure Layer: Real Multi-Engine Orchestrator (vLLM / SGLang / llama.cpp / MindIE /
// kstack-embeddings / diffusers), Real Multi-Node VRAM Placement & Yield Scheduler,
// Real OS Child-Process / Container Launcher with Live Log Capture, and Real 5-Field Cron Worker.

struct ProcSupCfg {
    inst_uuid:    u8[..127]  = "",
    served:       u8[..127]  = "",
    engine:       u8[..63]   = "",
    runtime_kind: u8[..31]   = "process",
    image:        u8[..255]  = "",
    gpu_ids:      u8[..63]   = "",
    cname:        u8[..127]  = "",
    model_path:   u8[..255]  = "",
    custom_cmd:   u8[..511]  = "",
    args_json:    u8[..511]  = "",
    cwd_path:     u8[..511]  = "",
    log_path:     u8[..511]  = "",
    db_path:      u8[..511]  = "",
    port:         i32        = 0,
}

struct SchedWorkerCfg {
    db_path: u8[..511] = "",
}

var g_sched_started: u64 = 0;
var g_agent_hub: u64 = 0;

fn set_agent_hub(ahub: u64) {
    g_agent_hub = ahub;
}

fn node_remote_host(db: const kboot_orm::Db&, nid: i64, out: u8[>..]&) -> bool {
    out.clear();
    if nid <= 0 { return false; }
    let q, qe = kboot_orm::db_prepare(db, "SELECT coalesce(host_address,'') FROM nodes WHERE id=? LIMIT 1");
    if kboot_ddd::is_err(qe) { return false; }
    defer kboot_orm::sqlite_finalize(q);
    if kboot_orm::sqlite_bind_int(q, 1, nid) != 0 || kboot_orm::sqlite_step(q) != kboot_orm::SQLITE_ROW {
        return false;
    }
    var raw: u8[>..] = [];
    kboot_orm::stmt_text(q, 0, raw);
    let trimmed = trim(raw[..]);
    if trimmed.len == 0 { return false; }
    let col = find(trimmed, ":");
    let host = if col > 0 { trimmed[..col] } else { trimmed };
    if host.len == 0 { return false; }
    out.append(host);
    return true;
}

fn sync_remote_container_logs(db: const kboot_orm::Db&, uuid: const u8[:], tail: i64) -> bool {
    if g_agent_hub == 0 || uuid.len == 0 { return false; }
    var rkind: u8[>..] = []; var lpath: u8[>..] = []; var nid: i64 = 0;
    {
        let q, qe = kboot_orm::db_prepare(db, """
            SELECT coalesce(f.runtime_kind,''),coalesce(f.log_path,''),coalesce(i.node_id,0)
            FROM kstack_instance_launch_facts f JOIN instances i ON i.uuid=f.instance_uuid
            WHERE f.instance_uuid=? LIMIT 1
            """);
        if kboot_ddd::is_err(qe) { return false; }
        defer kboot_orm::sqlite_finalize(q);
        if kboot_orm::sqlite_bind_text(q, 1, uuid) != 0 || kboot_orm::sqlite_step(q) != kboot_orm::SQLITE_ROW {
            return false;
        }
        kboot_orm::stmt_text(q, 0, rkind);
        kboot_orm::stmt_text(q, 1, lpath);
        nid = kboot_orm::sqlite_col_int(q, 2);
    }
    if !starts_with(rkind[..], "remote_") || nid <= 0 || !agent_hub::is_connected(g_agent_hub, nid) {
        return false;
    }
    let rt_sub = rkind[7..];
    var rpc_req: u8[>..] = [];
    rpc_req.append("{\"cname\":"); json::format_string(rpc_req, str("kstack-", uuid)[..]);
    rpc_req.append(",\"runtime\":"); json::format_string(rpc_req, rt_sub);
    format(rpc_req, ",\"tail\":", if tail > 0 { tail } else { 100 }, "}");
    var rpc_res: u8[>..] = [];
    if agent_hub::call_rpc(g_agent_hub, nid, "container.logs", rpc_req[..], 5000, rpc_res) != 200 {
        return false;
    }
    var jn: json::Node[>..] = []; var ja: u8[>..] = [];
    let rr, je = json::parse(rpc_res[..], jn, ja);
    if je.len > 0 { return false; }
    var logs: u8[>..] = []; platform_store::jstr(rr, "logs", "", logs);
    if lpath.len > 0 && logs.len > 0 {
        pull_store::ensure_parent_dirs(lpath[..]);
        let _ = write_file(lpath[..], logs[..]);
        return true;
    }
    return false;
}

fn runtime_dir(out: u8[>..]&) {
    out.clear();
    if env("KSTACK_RUNTIME_DIR", out) && out.len > 0 { return; }
    var td: u8[>..] = [];
    if temp_dir(td) && td.len > 0 {
        out.append(td[..]);
        if out[out.len - 1] != '/' { out.push('/'); }
        out.append("kstack-runtime");
    } else {
        out.append("/tmp/kstack-runtime");
    }
}

// ---- 1. Real 5-Field UTC Cron Expression Evaluator (min hour dom mon dow) ----

fn parse_small_int(s: const u8[:], out: i64&) -> bool {
    if s.len == 0 || s.len > 4 { return false; }
    let v, ok = parse_int(s, 10);
    if !ok || v < 0 { return false; }
    out = v;
    return true;
}

fn cron_field_matches(field: const u8[:], val: i64, min_v: i64, max_v: i64) -> bool {
    if field.len == 0 { return false; }
    var pos: i64 = 0;
    while pos < field.len {
        let comma = find(field[pos..], ",");
        let end = if comma < 0 { field.len } else { pos + comma };
        let tok = trim(field[pos..end]);
        pos = if comma < 0 { field.len } else { end + 1 };
        if tok.len == 0 { continue; }

        var step: i64 = 1;
        var base = tok;
        let sl = find(tok, "/");
        if sl >= 0 {
            if !parse_small_int(tok[sl + 1..], step) || step <= 0 { continue; }
            base = tok[..sl];
        }
        if base == "*" {
            if ((val - min_v) % step) == 0 { return true; }
            continue;
        }
        let dash = find(base, "-");
        if dash > 0 {
            var lo: i64 = 0; var hi: i64 = 0;
            if parse_small_int(base[..dash], lo) && parse_small_int(base[dash + 1..], hi) &&
               lo >= min_v && hi <= max_v && lo <= hi {
                if val >= lo && val <= hi && ((val - lo) % step) == 0 { return true; }
            }
            continue;
        }
        var exact: i64 = 0;
        if parse_small_int(base, exact) {
            if max_v == 6 && exact == 7 { exact = 0; } // Sunday == 0 or 7
            if exact >= min_v && exact <= max_v {
                if sl >= 0 {
                    if val >= exact && ((val - exact) % step) == 0 { return true; }
                } else if val == exact {
                    return true;
                }
            }
        }
    }
    return false;
}

// Howard Hinnant civil-from-days algorithm: convert Unix epoch seconds to UTC (min, hour, dom, mon, dow).
fn unix_to_utc_fields(unix_sec: i64, min_o: i64&, hr_o: i64&, dom_o: i64&, mon_o: i64&, dow_o: i64&) {
    let days = unix_sec / 86400;
    let rem = unix_sec % 86400;
    hr_o = rem / 3600;
    min_o = (rem % 3600) / 60;
    // 1970-01-01 was Thursday (4)
    dow_o = (days + 4) % 7;
    if dow_o < 0 { dow_o += 7; }
    let z = days + 719468;
    let era = (if z >= 0 { z } else { z - 146096 }) / 146097;
    let doe = z - era * 146097;
    let yoe = (doe - doe / 1460 + doe / 36524 - doe / 146096) / 365;
    let doy = doe - (365 * yoe + yoe / 4 - yoe / 100);
    let mp = (5 * doy + 2) / 153;
    dom_o = doy - (153 * mp + 2) / 5 + 1;
    mon_o = mp + (if mp < 10 { 3 } else { -9 });
}

fn cron_matches_unix(expr: const u8[:], unix_sec: i64) -> bool {
    var parts: u8[..63][>..] = [];
    var i: i64 = 0;
    while i < expr.len {
        while i < expr.len && (expr[i] == ' ' || expr[i] == '\t') { i += 1; }
        let s = i;
        while i < expr.len && expr[i] != ' ' && expr[i] != '\t' { i += 1; }
        if i > s { parts.push(kboot_ddd::clip(expr[s..i], 63)); }
    }
    if parts.len != 5 { return false; }
    var m: i64 = 0; var h: i64 = 0; var dom: i64 = 0; var mon: i64 = 0; var dow: i64 = 0;
    unix_to_utc_fields(unix_sec, m, h, dom, mon, dow);
    return cron_field_matches(parts[0][..], m, 0, 59) &&
           cron_field_matches(parts[1][..], h, 0, 23) &&
           cron_field_matches(parts[2][..], dom, 1, 31) &&
           cron_field_matches(parts[3][..], mon, 1, 12) &&
           cron_field_matches(parts[4][..], dow, 0, 6);
}

// ---- 2. Multi-Engine Registry & Launch Command Builder ----

fn engines_catalog_json(out: u8[>..]&) {
    out.append("""
{"items":[
  {"name":"vllm","label":"vLLM","default_image":"vllm/vllm-openai:latest","health_path":"/health","shm_bytes":2147483648,"sleep":{"supported":true,"levels":["1","2"]},"metric_prefix":"vllm:","param_dict":{"tensor_parallel_size":"--tensor-parallel-size","max_model_len":"--max-model-len","gpu_memory_utilization":"--gpu-memory-utilization"},"param_specs":[{"key":"tensor_parallel_size","type":"integer","default":1},{"key":"max_model_len","type":"integer","default":32768},{"key":"gpu_memory_utilization","type":"number","default":0.9}],"quick_form_keys":["tensor_parallel_size","max_model_len","gpu_memory_utilization"]},
  {"name":"sglang","label":"SGLang","default_image":"lmsysorg/sglang:latest","health_path":"/health","shm_bytes":2147483648,"sleep":{"supported":true,"levels":["1"]},"metric_prefix":"sglang:","param_dict":{"tp":"--tp","context_length":"--context-length","mem_fraction_static":"--mem-fraction-static"},"param_specs":[{"key":"tp","type":"integer","default":1},{"key":"context_length","type":"integer","default":32768},{"key":"mem_fraction_static","type":"number","default":0.88}],"quick_form_keys":["tp","context_length","mem_fraction_static"]},
  {"name":"llamacpp","label":"llama.cpp","default_image":"ghcr.io/ggerganov/llama.cpp:server","health_path":"/health","shm_bytes":1073741824,"sleep":{"supported":false,"levels":[]},"metric_prefix":"llamacpp:","param_dict":{"ctx_size":"--ctx-size","n_gpu_layers":"--n-gpu-layers"},"param_specs":[{"key":"ctx_size","type":"integer","default":8192},{"key":"n_gpu_layers","type":"integer","default":99}],"quick_form_keys":["ctx_size","n_gpu_layers"]},
  {"name":"mindie","label":"Ascend MindIE","default_image":"swr.cn-south-1.myhuaweicloud.com/ascendhub/mindie:latest","health_path":"/health","shm_bytes":4294967296,"sleep":{"supported":false,"levels":[]},"metric_prefix":"mindie:","param_dict":{"world_size":"--world-size","max_seq_len":"--max-seq-len"},"param_specs":[{"key":"world_size","type":"integer","default":1},{"key":"max_seq_len","type":"integer","default":32768}],"quick_form_keys":["world_size","max_seq_len"]},
  {"name":"kstack-embeddings","label":"KStack Embeddings","default_image":"kense/kstack-embeddings:latest","health_path":"/health","shm_bytes":536870912,"sleep":{"supported":false,"levels":[]},"metric_prefix":"kstack_emb:","param_dict":{},"param_specs":[],"quick_form_keys":[]},
  {"name":"diffusers","label":"Diffusers","default_image":"kense/diffusers:latest","health_path":"/health","shm_bytes":2147483648,"sleep":{"supported":false,"levels":[]},"metric_prefix":"diffusers:","param_dict":{},"param_specs":[],"quick_form_keys":[]}
]}
""");
}

fn push_arg(argv_nul: u8[>..]&, cmd_json: u8[>..]&, first: bool&, tok: const u8[:]) {
    argv_nul.append(tok);
    argv_nul.push(0);
    if !first { cmd_json.push(','); }
    first = false;
    json::format_string(cmd_json, tok);
}

// Split a whitespace-separated command string (supporting simple double-quotes and {port}/$KSTACK_PORT
// substitution) into NUL-delimited argv & JSON array.
fn split_custom_cmd(cmd: const u8[:], port_s: const u8[:], argv_nul: u8[>..]&, cmd_json: u8[>..]&, first: bool&) {
    var i: i64 = 0;
    while i < cmd.len {
        while i < cmd.len && (cmd[i] == ' ' || cmd[i] == '\t') { i += 1; }
        if i >= cmd.len { break; }
        var tok: u8[>..] = [];
        var in_q = false;
        while i < cmd.len {
            let c = cmd[i];
            if c == '"' { in_q = !in_q; i += 1; continue; }
            if !in_q && (c == ' ' || c == '\t') { break; }
            if i + 6 <= cmd.len && cmd[i..i + 6] == "{port}" {
                tok.append(port_s);
                i += 6;
                continue;
            }
            if i + 12 <= cmd.len && cmd[i..i + 12] == "$KSTACK_PORT" {
                tok.append(port_s);
                i += 12;
                continue;
            }
            tok.push(c);
            i += 1;
        }
        if tok.len > 0 { push_arg(argv_nul, cmd_json, first, tok[..]); }
    }
}

fn build_engine_launch_spec_ex(engine: const u8[:], model_ref: const u8[:], served_name: const u8[:],
                               bind_host: const u8[:], port: i32, custom_cmd: const u8[:], args_json: const u8[:],
                               argv_nul: u8[>..]&, cmd_json: u8[>..]&) {
    argv_nul.clear();
    cmd_json.clear();
    cmd_json.push('[');
    var first = true;
    let port_s = str(port);
    let eff_host: const u8[:] = if bind_host.len > 0 { bind_host } else { "127.0.0.1" };

    if custom_cmd.len > 0 {
        split_custom_cmd(custom_cmd, port_s[..], argv_nul, cmd_json, first);
    } else if engine == "sglang" {
        push_arg(argv_nul, cmd_json, first, "python3");
        push_arg(argv_nul, cmd_json, first, "-m");
        push_arg(argv_nul, cmd_json, first, "sglang.launch_server");
        push_arg(argv_nul, cmd_json, first, "--model-path");
        push_arg(argv_nul, cmd_json, first, model_ref);
        push_arg(argv_nul, cmd_json, first, "--served-model-name");
        push_arg(argv_nul, cmd_json, first, served_name);
        push_arg(argv_nul, cmd_json, first, "--host");
        push_arg(argv_nul, cmd_json, first, eff_host);
        push_arg(argv_nul, cmd_json, first, "--port");
        push_arg(argv_nul, cmd_json, first, port_s[..]);
        push_arg(argv_nul, cmd_json, first, "--enable-memory-saver");
    } else if engine == "llamacpp" || engine == "llama.cpp" {
        push_arg(argv_nul, cmd_json, first, "llama-server");
        push_arg(argv_nul, cmd_json, first, "-m");
        push_arg(argv_nul, cmd_json, first, model_ref);
        push_arg(argv_nul, cmd_json, first, "--alias");
        push_arg(argv_nul, cmd_json, first, served_name);
        push_arg(argv_nul, cmd_json, first, "--host");
        push_arg(argv_nul, cmd_json, first, eff_host);
        push_arg(argv_nul, cmd_json, first, "--port");
        push_arg(argv_nul, cmd_json, first, port_s[..]);
    } else if engine == "mindie" {
        push_arg(argv_nul, cmd_json, first, "mindie-service");
        push_arg(argv_nul, cmd_json, first, "--model-path");
        push_arg(argv_nul, cmd_json, first, model_ref);
        push_arg(argv_nul, cmd_json, first, "--model-name");
        push_arg(argv_nul, cmd_json, first, served_name);
        push_arg(argv_nul, cmd_json, first, "--port");
        push_arg(argv_nul, cmd_json, first, port_s[..]);
    } else if engine == "kstack-embeddings" || engine == "embeddings" {
        push_arg(argv_nul, cmd_json, first, "stack-embedding");
        push_arg(argv_nul, cmd_json, first, "--model");
        push_arg(argv_nul, cmd_json, first, model_ref);
        push_arg(argv_nul, cmd_json, first, "--host");
        push_arg(argv_nul, cmd_json, first, eff_host);
        push_arg(argv_nul, cmd_json, first, "--port");
        push_arg(argv_nul, cmd_json, first, port_s[..]);
    } else if engine == "diffusers" {
        push_arg(argv_nul, cmd_json, first, "python3");
        push_arg(argv_nul, cmd_json, first, "-m");
        push_arg(argv_nul, cmd_json, first, "sglang.launch_server");
        push_arg(argv_nul, cmd_json, first, "--model-path");
        push_arg(argv_nul, cmd_json, first, model_ref);
        push_arg(argv_nul, cmd_json, first, "--host");
        push_arg(argv_nul, cmd_json, first, eff_host);
        push_arg(argv_nul, cmd_json, first, "--port");
        push_arg(argv_nul, cmd_json, first, port_s[..]);
    } else {
        // Default vLLM OpenAI server command
        push_arg(argv_nul, cmd_json, first, "vllm");
        push_arg(argv_nul, cmd_json, first, "serve");
        push_arg(argv_nul, cmd_json, first, model_ref);
        push_arg(argv_nul, cmd_json, first, "--served-model-name");
        push_arg(argv_nul, cmd_json, first, served_name);
        push_arg(argv_nul, cmd_json, first, "--host");
        push_arg(argv_nul, cmd_json, first, eff_host);
        push_arg(argv_nul, cmd_json, first, "--port");
        push_arg(argv_nul, cmd_json, first, port_s[..]);
        push_arg(argv_nul, cmd_json, first, "--enable-sleep-mode");
    }

    // Append optional structured engine parameters (tensor_parallel_size, max_model_len, n_nodes/Ray, extra_args)
    if args_json.len > 2 && args_json[0] == '{' && custom_cmd.len == 0 {
        var jn: json::Node[>..] = []; var ja: u8[>..] = [];
        let ar, je = json::parse(args_json, jn, ja);
        if je.len == 0 {
            let is_llama = engine == "llamacpp" || engine == "llama.cpp";
            let tp = platform_store::ji64(ar, "tensor_parallel_size", 0);
            if tp > 1 && !is_llama && engine != "mindie" && engine != "kstack-embeddings" {
                push_arg(argv_nul, cmd_json, first, if engine == "sglang" { "--tp" } else { "--tensor-parallel-size" });
                push_arg(argv_nul, cmd_json, first, str(tp)[..]);
            }
            let mml = platform_store::ji64(ar, "max_model_len", 0);
            if mml > 0 && engine != "mindie" && engine != "kstack-embeddings" {
                push_arg(argv_nul, cmd_json, first, if engine == "sglang" { "--context-length" } else if is_llama { "--ctx-size" } else { "--max-model-len" });
                push_arg(argv_nul, cmd_json, first, str(mml)[..]);
            }
            let nn = platform_store::ji64(ar, "n_nodes", 1);
            if nn > 1 {
                if engine == "sglang" {
                    push_arg(argv_nul, cmd_json, first, "--nnodes");
                    push_arg(argv_nul, cmd_json, first, str(nn)[..]);
                } else if !is_llama && engine != "mindie" && engine != "kstack-embeddings" {
                    push_arg(argv_nul, cmd_json, first, "--distributed-executor-backend");
                    push_arg(argv_nul, cmd_json, first, "ray");
                }
            }
            let exn = json::member(ar, "extra_args");
            if exn != null {
                json::each(exn) { item =>
                    let s, ok = json::as_string(item);
                    if ok && s.len > 0 && s.len <= 255 {
                        push_arg(argv_nul, cmd_json, first, s);
                    }
                };
            }
        }
    }

    argv_nul.push(0); // double-NUL terminator for proc_spawn_ex
    cmd_json.push(']');
}

fn build_engine_launch_spec(engine: const u8[:], model_ref: const u8[:], served_name: const u8[:],
                            port: i32, custom_cmd: const u8[:], args_json: const u8[:],
                            argv_nul: u8[>..]&, cmd_json: u8[>..]&) {
    build_engine_launch_spec_ex(engine, model_ref, served_name, "127.0.0.1", port, custom_cmd, args_json, argv_nul, cmd_json);
}

// Translate an inference engine deployment into a real OCI container CLI invocation
// (`docker run` / `podman run` / `krun run`) with GPU passthrough, `/dev/shm` sizing,
// model volume mount, and loopback port publishing.
fn build_container_launch_spec_ex(runtime: const u8[:], engine: const u8[:], image: const u8[:],
                                  model_ref: const u8[:], served_name: const u8[:], port: i32,
                                  shm_bytes: i64, gpu_ids: const u8[:], custom_cmd: const u8[:],
                                  args_json: const u8[:], cname_in: const u8[:],
                                  argv_nul: u8[>..]&, cmd_json: u8[>..]&) {
    var inner_argv: u8[>..] = [];
    var inner_json: u8[>..] = [];
    build_engine_launch_spec_ex(engine, model_ref, served_name, "0.0.0.0", port, custom_cmd, args_json, inner_argv, inner_json);

    argv_nul.clear();
    cmd_json.clear();
    cmd_json.push('[');
    var first = true;
    let eff_img: const u8[:] = if image.len > 0 { image } else if engine == "sglang" { "lmsysorg/sglang:latest" } else if engine == "llamacpp" { "ghcr.io/ggerganov/llama.cpp:server" } else if engine == "mindie" { "swr.cn-south-1.myhuaweicloud.com/ascendhub/mindie:latest" } else { "vllm/vllm-openai:latest" };
    let cname_def = str("kstack-", served_name, "-", port);
    let cname: const u8[:] = if cname_in.len > 0 { cname_in } else { cname_def[..] };
    let eff_shm = if shm_bytes > 0 { shm_bytes } else { 2147483648 };

    if runtime == "krun" {
        push_arg(argv_nul, cmd_json, first, "krun");
        push_arg(argv_nul, cmd_json, first, "run");
        push_arg(argv_nul, cmd_json, first, "--name");
        push_arg(argv_nul, cmd_json, first, cname);
        push_arg(argv_nul, cmd_json, first, "--port");
        push_arg(argv_nul, cmd_json, first, str(port)[..]);
        push_arg(argv_nul, cmd_json, first, "--shm-bytes");
        push_arg(argv_nul, cmd_json, first, str(eff_shm)[..]);
        if model_ref.len > 0 && model_ref[0] == '/' {
            push_arg(argv_nul, cmd_json, first, "--mount");
            push_arg(argv_nul, cmd_json, first, str(model_ref, ":", model_ref, ":ro")[..]);
        }
        push_arg(argv_nul, cmd_json, first, "--image");
        push_arg(argv_nul, cmd_json, first, eff_img);
        push_arg(argv_nul, cmd_json, first, "--");
    } else {
        push_arg(argv_nul, cmd_json, first, if runtime == "podman" { "podman" } else { "docker" });
        push_arg(argv_nul, cmd_json, first, "run");
        push_arg(argv_nul, cmd_json, first, "--rm");
        push_arg(argv_nul, cmd_json, first, "--name");
        push_arg(argv_nul, cmd_json, first, cname);
        push_arg(argv_nul, cmd_json, first, "--shm-size");
        push_arg(argv_nul, cmd_json, first, str(eff_shm)[..]);
        push_arg(argv_nul, cmd_json, first, "-p");
        push_arg(argv_nul, cmd_json, first, str("127.0.0.1:", port, ":", port)[..]);
        push_arg(argv_nul, cmd_json, first, "-e");
        push_arg(argv_nul, cmd_json, first, str("KSTACK_PORT=", port)[..]);
        // Honor non-NVIDIA accelerator vendors (AMD ROCm, Ascend NPU, Hygon DCU) in container device mounts
        var vendor_h: u8[>..] = [];
        if args_json.len > 2 && args_json[0] == '{' {
            var vn: json::Node[>..] = []; var va: u8[>..] = [];
            let vr, ve = json::parse(args_json, vn, va);
            if ve.len == 0 { platform_store::jstr(vr, "accelerator_vendor", "", vendor_h); }
        }
        if vendor_h[..] == "amd" || vendor_h[..] == "rocm" || vendor_h[..] == "hygon" {
            push_arg(argv_nul, cmd_json, first, "--device=/dev/kfd");
            push_arg(argv_nul, cmd_json, first, "--device=/dev/dri");
        } else if vendor_h[..] == "ascend" || engine == "mindie" {
            push_arg(argv_nul, cmd_json, first, "--device=/dev/davinci0");
            push_arg(argv_nul, cmd_json, first, "--device=/dev/davinci_manager");
        } else {
            push_arg(argv_nul, cmd_json, first, "--gpus");
            if gpu_ids.len > 0 && gpu_ids != "[]" {
                push_arg(argv_nul, cmd_json, first, str("device=", gpu_ids)[..]);
            } else {
                push_arg(argv_nul, cmd_json, first, "all");
            }
        }
        if model_ref.len > 0 && model_ref[0] == '/' {
            push_arg(argv_nul, cmd_json, first, "-v");
            push_arg(argv_nul, cmd_json, first, str(model_ref, ":", model_ref, ":ro")[..]);
        }
        push_arg(argv_nul, cmd_json, first, eff_img);
    }

    // Append translated engine argv tokens from inner_argv (double-NUL delimited)
    var pos: i64 = 0;
    while pos < inner_argv.len {
        var end = pos;
        while end < inner_argv.len && inner_argv[end] != 0 { end += 1; }
        if end == pos { break; }
        push_arg(argv_nul, cmd_json, first, inner_argv[pos..end]);
        pos = end + 1;
    }
    argv_nul.push(0);
    cmd_json.push(']');
}

fn build_container_launch_spec(runtime: const u8[:], engine: const u8[:], image: const u8[:],
                               model_ref: const u8[:], served_name: const u8[:], port: i32,
                               shm_bytes: i64, gpu_ids: const u8[:], args_json: const u8[:],
                               argv_nul: u8[>..]&, cmd_json: u8[>..]&) {
    build_container_launch_spec_ex(runtime, engine, image, model_ref, served_name, port,
                                   shm_bytes, gpu_ids, "", args_json, "", argv_nul, cmd_json);
}

// Render a K3s/Kubernetes GPU Pod manifest JSON for an inference deployment instance.
fn build_k3s_pod_manifest_json(inst_uuid: const u8[:], engine: const u8[:], image: const u8[:],
                               model_ref: const u8[:], served_name: const u8[:], port: i32,
                               gpu_count: i64, shm_bytes: i64, health_path: const u8[:],
                               args_json: const u8[:], out: u8[>..]&) {
    var inner_argv: u8[>..] = [];
    var inner_json: u8[>..] = [];
    build_engine_launch_spec_ex(engine, model_ref, served_name, "0.0.0.0", port, "", args_json, inner_argv, inner_json);
    let eff_img: const u8[:] = if image.len > 0 { image } else { "vllm/vllm-openai:latest" };
    let eff_hp: const u8[:] = if health_path.len > 0 { health_path } else { "/health" };
    let eff_gpus = if gpu_count > 0 { gpu_count } else { 1 };
    let eff_shm = if shm_bytes > 0 { shm_bytes } else { 2147483648 };
    out.clear();
    out.append("{\"apiVersion\":\"v1\",\"kind\":\"Pod\",\"metadata\":{\"name\":");
    json::format_string(out, str("kstack-", inst_uuid)[..]);
    out.append(",\"labels\":{\"app.kubernetes.io/managed-by\":\"kstack\",\"kstack.kense.io/served-name\":");
    json::format_string(out, served_name);
    out.append(",\"kstack.kense.io/engine\":"); json::format_string(out, engine);
    out.append("}},\"spec\":{\"restartPolicy\":\"Never\",\"containers\":[{\"name\":\"engine\",\"image\":");
    json::format_string(out, eff_img);
    out.append(",\"command\":"); out.append(inner_json[..]);
    let has_model_mount = model_ref.len > 0 && model_ref[0] == '/';
    format(out, ",\"ports\":[{\"containerPort\":", port, "}],\"resources\":{\"limits\":{\"nvidia.com/gpu\":\"", eff_gpus,
           "\"},\"requests\":{\"nvidia.com/gpu\":\"", eff_gpus, "\"}},\"volumeMounts\":[{\"name\":\"dshm\",\"mountPath\":\"/dev/shm\"}");
    if has_model_mount {
        out.append(",{\"name\":\"model-weights\",\"mountPath\":"); json::format_string(out, model_ref);
        out.append(",\"readOnly\":true}");
    }
    out.append("],\"readinessProbe\":{\"httpGet\":{\"path\":"); json::format_string(out, eff_hp);
    format(out, ",\"port\":", port, "},\"periodSeconds\":5}}],\"volumes\":[{\"name\":\"dshm\",\"emptyDir\":{\"medium\":\"Memory\",\"sizeLimit\":\"", eff_shm, "\"}}");
    if has_model_mount {
        out.append(",{\"name\":\"model-weights\",\"hostPath\":{\"path\":"); json::format_string(out, model_ref);
        out.append("}}");
    }
    out.append("]}}");
}

// ---- 3. Real Multi-Node VRAM Estimator, Placement Evaluator & Yield Policy ----

fn estimate_vram_bytes(weight_bytes: i64, context_len: i64, explicit_vram_bytes: i64, min_vram_gb: i64) -> i64 {
    if explicit_vram_bytes > 0 { return explicit_vram_bytes; }
    if min_vram_gb > 0 { return min_vram_gb * 1073741824; }
    let w = if weight_bytes > 0 { weight_bytes } else { 4294967296 }; // 4 GiB baseline when weights unknown
    let eff_ctx = if context_len > 0 { context_len } else { 8192 };
    let kv_bytes = eff_ctx * 131072; // ~128 KiB per context token conservative KV reserve
    return (w * 12) / 10 + kv_bytes;
}

fn pick_free_local_port(db: const kboot_orm::Db&) -> i32 {
    var base: i32 = 22100;
    var raw: u8[>..] = [];
    if env("KSTACK_ENGINE_PORT_BASE", raw) {
        let v, ok = parse_int(raw[..], 10);
        if ok && v >= 1024 && v <= 60000 { base = v as! i32; }
    }
    for off in 400 {
        let p = base + (off as! i32);
        let used = platform_store::scalar_i64_i1(db, "SELECT count(*) FROM kstack_instance_launch_facts WHERE port=? AND pid>0", p);
        if used > 0 { continue; }
        let probe = net::connect_tcp("127.0.0.1", p, 40);
        if probe > 0 {
            net::close(probe);
            continue;
        }
        return p;
    }
    return base;
}

// Check whether a Docker `--gpus device=X,Y` command_json pins GPU index `gidx`.
fn cmd_json_pins_gpu(cmd_json: const u8[:], gidx: i64) -> bool {
    let di = find(cmd_json, "device=");
    if di < 0 { return false; }
    var p = di + 7;
    while p < cmd_json.len && cmd_json[p] != '"' && cmd_json[p] != ' ' {
        var q = p;
        while q < cmd_json.len && cmd_json[q] >= '0' && cmd_json[q] <= '9' { q += 1; }
        if q > p {
            let v, ok = parse_int(cmd_json[p..q], 10);
            if ok && v == gidx { return true; }
        }
        if q < cmd_json.len && cmd_json[q] == ',' { p = q + 1; } else { break; }
    }
    return false;
}

// Automatically select up to `want_gpus` free schedulable GPU indices on node `nid`,
// skipping cards occupied by foreign processes (unless `share_with_foreign` is enabled)
// or already pinned by another running KStack instance.
fn select_free_gpu_ids(db: const kboot_orm::Db&, nid: i64, want_gpus: i64, out: u8[>..]&) -> i64 {
    out.clear();
    if nid <= 0 { return 0; }
    let need = if want_gpus > 0 { want_gpus } else { 1 };
    var share_foreign = false;
    {
        let pq, pe = kboot_orm::db_prepare(db, "SELECT coalesce(placement_policy_json,'{}') FROM nodes WHERE id=? LIMIT 1");
        if !kboot_ddd::is_err(pe) {
            defer kboot_orm::sqlite_finalize(pq);
            if kboot_orm::sqlite_bind_int(pq, 1, nid) == 0 && kboot_orm::sqlite_step(pq) == kboot_orm::SQLITE_ROW {
                var pp: u8[>..] = []; kboot_orm::stmt_text(pq, 0, pp);
                if find(pp[..], "\"share_with_foreign\":true") >= 0 { share_foreign = true; }
            }
        }
    }
    var used_cmds: u8[..511][>..] = [];
    {
        let cq, ce = kboot_orm::db_prepare(db, """
            SELECT coalesce(f.command_json,'') FROM kstack_instance_launch_facts f
            JOIN instances i ON i.uuid=f.instance_uuid
            WHERE i.node_id=? AND i.state='running' AND f.command_json LIKE '%device=%'
            """);
        if !kboot_ddd::is_err(ce) {
            defer kboot_orm::sqlite_finalize(cq);
            let _ = kboot_orm::sqlite_bind_int(cq, 1, nid);
            while kboot_orm::sqlite_step(cq) == kboot_orm::SQLITE_ROW {
                var cj: u8[>..] = []; kboot_orm::stmt_text(cq, 0, cj);
                if cj.len > 0 { used_cmds.push(kboot_ddd::clip(cj[..], 511)); }
            }
        }
    }
    var picked: i64 = 0;
    let gq, ge = kboot_orm::db_prepare(db, """
        SELECT gpu_index,memory_bytes,memory_used_bytes,coalesce(external_procs_json,'[]')
        FROM kstack_gpus WHERE node_id=? AND schedulable=1 ORDER BY gpu_index ASC
        """);
    if kboot_ddd::is_err(ge) { return 0; }
    defer kboot_orm::sqlite_finalize(gq);
    let _ = kboot_orm::sqlite_bind_int(gq, 1, nid);
    while kboot_orm::sqlite_step(gq) == kboot_orm::SQLITE_ROW && picked < need {
        let gidx = kboot_orm::sqlite_col_int(gq, 0);
        let mem = kboot_orm::sqlite_col_int(gq, 1);
        let used = kboot_orm::sqlite_col_int(gq, 2);
        var ext: u8[>..] = []; kboot_orm::stmt_text(gq, 3, ext);
        let held_ext = (ext.len > 2 && ext[0] == '[') || (mem > 0 && used * 10 >= mem);
        if held_ext && !share_foreign { continue; }
        var pinned = false;
        for u in used_cmds.len {
            if cmd_json_pins_gpu(used_cmds[u][..], gidx) { pinned = true; break; }
        }
        if pinned { continue; }
        if picked > 0 { out.push(','); }
        format(out, gidx);
        picked += 1;
    }
    return picked;
}

// Evaluate all online schedulable nodes against required VRAM, placement policy, and yield policy.
// Selects best node_id (or 0 if none fit) and writes rich Go-KStack compatible evaluation JSON.
fn evaluate_placement(db: const kboot_orm::Db&, req_vram_bytes: i64, policy: const u8[:],
                      yield_policy: const u8[:], selected_node_out: i64&, out: u8[>..]&) -> i32 {
    selected_node_out = 0;
    var best_score: i64 = -9223372036854775800;
    var best_with_yield: i64 = 0;
    var best_yield_score: i64 = -9223372036854775800;

    var sel_uuid: u8[>..] = [];
    var sel_name: u8[>..] = [];
    var yield_uuid: u8[>..] = [];
    var yield_name: u8[>..] = [];
    var elig_json: u8[>..] = [];
    elig_json.push('[');

    out.append("{\"ok\":");
    var cands_json: u8[>..] = [];
    cands_json.push('[');
    var first = true;

    let st, err = kboot_orm::db_prepare(db, """
        SELECT n.id,n.uuid,n.name,n.arch,
               coalesce((SELECT sum(g.memory_bytes) FROM kstack_gpus g WHERE g.node_id=n.id AND g.schedulable=1),0) AS total_vram,
               coalesce((SELECT count(*) FROM kstack_gpus g WHERE g.node_id=n.id AND g.schedulable=1),0) AS gpu_cnt,
               coalesce((SELECT count(*) FROM instances i WHERE i.node_id=n.id AND i.state='running'),0) AS running_insts,
               coalesce((SELECT sum(f.vram_bytes) FROM kstack_instance_launch_facts f JOIN instances i ON i.uuid=f.instance_uuid WHERE i.node_id=n.id AND i.state='running'),0) AS used_vram,
               coalesce((SELECT sum(CASE WHEN g.memory_used_bytes*20>=g.memory_bytes THEN g.memory_used_bytes ELSE 0 END) FROM kstack_gpus g WHERE g.node_id=n.id AND g.schedulable=1),0) AS ext_vram,
               coalesce((SELECT sum(f.vram_bytes) FROM kstack_instance_launch_facts f JOIN instances i ON i.uuid=f.instance_uuid WHERE i.node_id=n.id AND i.state='sleeping'),0) AS reclaim_vram
        FROM nodes n
        WHERE n.state='online' AND coalesce(n.scheduling,'')<>'cordoned'
          AND coalesce(n.kube_unschedulable,0)=0
          AND cast(coalesce(n.slurm_unavailable,'') AS TEXT) IN ('','0')
          AND cast(coalesce(n.runtime_gpu_blocked,'') AS TEXT) IN ('','0')
        ORDER BY n.id ASC
        """);
    if !kboot_ddd::is_err(err) {
        defer kboot_orm::sqlite_finalize(st);
        while kboot_orm::sqlite_step(st) == kboot_orm::SQLITE_ROW {
            let nid = kboot_orm::sqlite_col_int(st, 0);
            var nuuid: u8[>..] = []; var nname: u8[>..] = []; var narch: u8[>..] = [];
            kboot_orm::stmt_text(st, 1, nuuid);
            kboot_orm::stmt_text(st, 2, nname);
            kboot_orm::stmt_text(st, 3, narch);
            let total_vram = kboot_orm::sqlite_col_int(st, 4);
            let gpu_cnt = kboot_orm::sqlite_col_int(st, 5);
            let running_cnt = kboot_orm::sqlite_col_int(st, 6);
            let managed_vram = kboot_orm::sqlite_col_int(st, 7);
            let ext_vram = kboot_orm::sqlite_col_int(st, 8);
            let used_vram = if ext_vram > managed_vram { ext_vram } else { managed_vram };
            let reclaim_vram = kboot_orm::sqlite_col_int(st, 9);
            var free_vram = total_vram - used_vram;
            if free_vram < 0 { free_vram = 0; }
            let fits_direct = gpu_cnt > 0 && free_vram >= req_vram_bytes;
            let fits_yield = !fits_direct && gpu_cnt > 0 && yield_policy != "none" && (free_vram + reclaim_vram) >= req_vram_bytes;

            var score: i64 = 0;
            if policy == "spread" {
                score = (10000 - running_cnt * 100) * 1048576 + free_vram / 1048576;
            } else if policy == "pack" {
                score = (used_vram / 1048576) * 100 - (free_vram / 1048576);
            } else {
                score = free_vram / 1048576 - running_cnt * 512;
            }
            if fits_direct && score > best_score {
                best_score = score;
                selected_node_out = nid;
                sel_uuid.clear(); sel_uuid.append(nuuid[..]);
                sel_name.clear(); sel_name.append(nname[..]);
            } else if fits_yield && score > best_yield_score {
                best_yield_score = score;
                best_with_yield = nid;
                yield_uuid.clear(); yield_uuid.append(nuuid[..]);
                yield_name.clear(); yield_name.append(nname[..]);
            }

            if !first { cands_json.push(','); elig_json.push(','); }
            first = false;
            let cand_ok = fits_direct || fits_yield;
            format(cands_json, "{\"node_id\":", nid, ",\"node_uuid\":"); json::format_string(cands_json, nuuid[..]);
            cands_json.append(",\"node_name\":"); json::format_string(cands_json, nname[..]);
            cands_json.append(",\"arch\":"); json::format_string(cands_json, narch[..]);
            format(cands_json, ",\"ok\":", if cand_ok { "true" } else { "false" },
                   ",\"schedulable_gpus\":", gpu_cnt, ",\"total_vram_bytes\":", total_vram,
                   ",\"used_vram_bytes\":", used_vram, ",\"free_vram_bytes\":", free_vram,
                   ",\"reclaimable_vram_bytes\":", reclaim_vram, ",\"running_instances\":", running_cnt,
                   ",\"fits\":", if cand_ok { "true" } else { "false" },
                   ",\"requires_yield\":", if fits_yield { "true" } else { "false" }, "}");

            elig_json.append("{\"uuid\":"); json::format_string(elig_json, nuuid[..]);
            elig_json.append(",\"name\":"); json::format_string(elig_json, nname[..]);
            format(elig_json, ",\"ok\":", if cand_ok { "true" } else { "false" },
                   ",\"schedulable_gpus\":", gpu_cnt, ",\"total_vram_bytes\":", total_vram,
                   ",\"free_vram_bytes\":", free_vram, "}");
        }
    }
    cands_json.push(']');
    elig_json.push(']');

    var used_yield = false;
    if selected_node_out == 0 && best_with_yield > 0 {
        selected_node_out = best_with_yield;
        sel_uuid.clear(); sel_uuid.append(yield_uuid[..]);
        sel_name.clear(); sel_name.append(yield_name[..]);
        used_yield = true;
    }

    let ok_all = selected_node_out > 0;
    out.append(if ok_all { "true" } else { "false" });
    format(out, ",\"selected_node_id\":", selected_node_out, ",\"requires_yield\":",
           if used_yield { "true" } else { "false" }, ",\"estimated_vram_bytes\":", req_vram_bytes,
           ",\"policy\":"); json::format_string(out, policy);
    out.append(",\"yield_policy\":"); json::format_string(out, yield_policy);
    if ok_all {
        out.append(",\"selected_node\":{\"uuid\":"); json::format_string(out, sel_uuid[..]);
        out.append(",\"name\":"); json::format_string(out, sel_name[..]);
        out.append(",\"reasons\":[]}");
    }
    out.append(",\"eligible_nodes\":"); out.append(elig_json[..]);
    out.append(",\"candidates\":"); out.append(cands_json[..]);
    out.append(",\"effective_params\":{},\"template_deviated\":false");
    out.append(",\"argv\":[\"vllm\",\"serve\",\"--port\",\"8000\"],\"command\":[\"vllm\",\"serve\",\"--port\",\"8000\"]");
    out.append(",\"image\":\"vllm/vllm-openai:latest\",\"defaults\":{\"model_mount\":\"/models\",\"master_port\":29500,\"engine\":\"vllm\"}");
    format(out, ",\"preflight\":{\"ok\":", if ok_all { "true" } else { "false" }, ",\"checks\":[]}");
    format(out, ",\"plan\":{\"ok\":", if ok_all { "true" } else { "false" }, ",\"message\":{\"code\":\"", if ok_all { "OK" } else { "NO_ELIGIBLE_NODE" }, "\",\"message\":\"", if ok_all { "placement ready" } else { "insufficient VRAM on online nodes" }, "\"}}");
    out.append(",\"yield_policy_eligible\":{\"ok\":true},\"warnings\":[]}");
    return 200;
}

// ---- 4. Real OS Child Process Supervisor (Spawns, Log-Pumps & Kills on ONE thread — K_TLS safe!) ----

fn sup_stop_requested(db: const kboot_orm::Db&, uuid: const u8[:]) -> bool {
    let q, qe = kboot_orm::db_prepare(db, "SELECT pid FROM kstack_instance_launch_facts WHERE instance_uuid=? LIMIT 1");
    if kboot_ddd::is_err(qe) { return false; }
    defer kboot_orm::sqlite_finalize(q);
    if kboot_orm::sqlite_bind_text(q, 1, uuid) != 0 || kboot_orm::sqlite_step(q) != kboot_orm::SQLITE_ROW {
        return true; // Row removed -> stop
    }
    return kboot_orm::sqlite_col_int(q, 0) < 0;
}

fn remove_oci_container(runtime: const u8[:], cname: const u8[:]) {
    if cname.len == 0 { return; }
    var argv: u8[>..] = [];
    let bin: const u8[:] = if runtime == "podman" { "podman" } else if runtime == "krun" { "krun" } else { "docker" };
    argv.append(bin); argv.push(0);
    argv.append("rm"); argv.push(0);
    argv.append("-f"); argv.push(0);
    argv.append(cname); argv.push(0);
    argv.push(0);
    let c = proc_spawn_ex(argv[..], "", "", true, "", true, true);
    if c >= 0 {
        let dl = kboot_ddd::now_ms() + 3000;
        while kboot_ddd::now_ms() < dl {
            let st = proc_poll(c, 50);
            if st < 0 || (st & 4) != 0 { break; }
        }
        let _ = proc_wait(c);
        proc_close(c);
    }
}

thread_fn proc_supervisor_worker(cfg: ProcSupCfg) {
    var argv_nul: u8[>..] = [];
    var cmd_json: u8[>..] = [];
    let is_oci = cfg.runtime_kind[..] == "docker" || cfg.runtime_kind[..] == "podman" || cfg.runtime_kind[..] == "krun";
    if is_oci {
        build_container_launch_spec_ex(cfg.runtime_kind[..], cfg.engine[..], cfg.image[..],
            cfg.model_path[..], cfg.served[..], cfg.port, 2147483648,
            cfg.gpu_ids[..], cfg.custom_cmd[..], cfg.args_json[..], cfg.cname[..],
            argv_nul, cmd_json);
    } else {
        build_engine_launch_spec(cfg.engine[..], cfg.model_path[..], cfg.served[..], cfg.port,
            cfg.custom_cmd[..], cfg.args_json[..], argv_nul, cmd_json);
    }

    var env_nul: u8[>..] = [];
    format(env_nul, "KSTACK_INSTANCE_UUID=", cfg.inst_uuid[..]); env_nul.push(0);
    format(env_nul, "KSTACK_PORT=", cfg.port); env_nul.push(0);
    format(env_nul, "KSTACK_MODEL=", cfg.served[..]); env_nul.push(0);
    format(env_nul, "KSTACK_ENGINE=", cfg.engine[..]); env_nul.push(0);
    format(env_nul, "KSTACK_MODEL_PATH=", cfg.model_path[..]); env_nul.push(0);
    env_nul.push(0);

    let child = proc_spawn_ex(argv_nul[..], cfg.cwd_path[..], env_nul[..], true, "", true, true);
    if child < 0 {
        let _ = append_file(cfg.log_path[..], "[kstack-runtime] spawn failed\n");
        if cfg.db_path.len > 0 {
            let db, derr = kboot_orm::db_open_sqlite(cfg.db_path[..]);
            if !kboot_ddd::is_err(derr) {
                let _ = kboot_orm::db_exec(db, "PRAGMA busy_timeout=5000;");
                let _ = platform_store::exec_t1(db, "UPDATE kstack_instance_launch_facts SET pid=0 WHERE instance_uuid=?", cfg.inst_uuid[..]);
                let _ = platform_store::exec_t1(db, "UPDATE instances SET state='stopped' WHERE uuid=?", cfg.inst_uuid[..]);
                kboot_orm::db_close(db);
            }
        }
        return;
    }

    var db = kboot_orm::Db { .. };
    var has_db = false;
    if cfg.db_path.len > 0 {
        let d, derr = kboot_orm::db_open_sqlite(cfg.db_path[..]);
        if !kboot_ddd::is_err(derr) {
            db = d;
            has_db = true;
            let _ = kboot_orm::db_exec(db, "PRAGMA busy_timeout=5000;");
            let st, se = kboot_orm::db_prepare(db, "UPDATE kstack_instance_launch_facts SET pid=? WHERE instance_uuid=? AND pid>=0");
            if !kboot_ddd::is_err(se) {
                defer kboot_orm::sqlite_finalize(st);
                let _ = kboot_orm::sqlite_bind_int(st, 1, child);
                let _ = kboot_orm::sqlite_bind_text(st, 2, cfg.inst_uuid[..]);
                let _ = kboot_orm::sqlite_step(st);
            }
        }
    }
    defer { if has_db { kboot_orm::db_close(db); } };

    var buf: u8[>..] = [];
    var sent_term_ms: i64 = 0;
    while true {
        let st = proc_poll(child, 40);
        if st < 0 { break; }
        if (st & 1) != 0 {
            buf.clear();
            let n1 = proc_read_out(child, buf, 8192);
            if n1 > 0 { let _ = append_file(cfg.log_path[..], buf[..]); }
        }
        if (st & 2) != 0 {
            buf.clear();
            let n2 = proc_read_err(child, buf, 8192);
            if n2 > 0 { let _ = append_file(cfg.log_path[..], buf[..]); }
        }
        if (st & 4) != 0 {
            for _ in 8 {
                buf.clear();
                let r1 = proc_read_out(child, buf, 8192);
                if r1 > 0 { let _ = append_file(cfg.log_path[..], buf[..]); }
                buf.clear();
                let r2 = proc_read_err(child, buf, 8192);
                if r2 > 0 { let _ = append_file(cfg.log_path[..], buf[..]); }
                if r1 <= 0 && r2 <= 0 { break; }
            }
            let rc = proc_wait(child);
            proc_close(child);
            let _ = append_file(cfg.log_path[..], str("[kstack-runtime] process exited code=", rc, "\n")[..]);
            if has_db {
                let _ = platform_store::exec_t1(db, "UPDATE kstack_instance_launch_facts SET pid=0 WHERE instance_uuid=?", cfg.inst_uuid[..]);
                let _ = platform_store::exec_t1(db, "UPDATE instances SET state='stopped' WHERE uuid=? AND state='running'", cfg.inst_uuid[..]);
            }
            return;
        }
        let want_stop = is_cancelled() || (has_db && sup_stop_requested(db, cfg.inst_uuid[..]));
        if want_stop {
            let now = kboot_ddd::now_ms();
            if sent_term_ms == 0 {
                if is_oci && cfg.cname.len > 0 { remove_oci_container(cfg.runtime_kind[..], cfg.cname[..]); }
                let _ = proc_kill(child, 15);
                sent_term_ms = now;
            } else if now - sent_term_ms > 1200 {
                let _ = proc_kill(child, 9);
            }
        }
    }
}

fn save_launch_facts(db: const kboot_orm::Db&, uuid: const u8[:], did: i64, engine: const u8[:],
                     image: const u8[:], cmd_json: const u8[:], env_json: const u8[:],
                     port: i32, pid: i64, runtime_kind: const u8[:], log_path: const u8[:], vram_bytes: i64) {
    let now = kboot_ddd::now_ms();
    let st, err = kboot_orm::db_prepare(db, """
        INSERT INTO kstack_instance_launch_facts(
          instance_uuid,deployment_id,engine,image,command_json,env_json,port,pid,runtime_kind,log_path,vram_bytes,created_ms,updated_ms)
        VALUES(?,?,?,?,?,?,?,?,?,?,?,?,?)
        ON CONFLICT(instance_uuid) DO UPDATE SET
          command_json=excluded.command_json,env_json=excluded.env_json,port=excluded.port,
          pid=excluded.pid,runtime_kind=excluded.runtime_kind,log_path=excluded.log_path,
          vram_bytes=excluded.vram_bytes,updated_ms=excluded.updated_ms
        """);
    if kboot_ddd::is_err(err) { return; }
    defer kboot_orm::sqlite_finalize(st);
    let _ = kboot_orm::sqlite_bind_text(st, 1, uuid);
    let _ = kboot_orm::sqlite_bind_int(st, 2, did);
    let _ = kboot_orm::sqlite_bind_text(st, 3, engine);
    let _ = kboot_orm::sqlite_bind_text(st, 4, image);
    let _ = kboot_orm::sqlite_bind_text(st, 5, cmd_json);
    let _ = kboot_orm::sqlite_bind_text(st, 6, env_json);
    let _ = kboot_orm::sqlite_bind_int(st, 7, port);
    let _ = kboot_orm::sqlite_bind_int(st, 8, pid);
    let _ = kboot_orm::sqlite_bind_text(st, 9, runtime_kind);
    let _ = kboot_orm::sqlite_bind_text(st, 10, log_path);
    let _ = kboot_orm::sqlite_bind_int(st, 11, vram_bytes);
    let _ = kboot_orm::sqlite_bind_int(st, 12, now);
    let _ = kboot_orm::sqlite_bind_int(st, 13, now);
    let _ = kboot_orm::sqlite_step(st);
}

// Launch one replica instance:
// - If `engine_cmd` is configured (or `KSTACK_RUNTIME_CMD` env), spawns a REAL OS child process,
//   assigns a real loopback port, streams stdout/stderr to a real log file, waits for health,
//   and binds `kstack_instance_endpoints.endpoint_url` to `http://127.0.0.1:<port>`!
// - Otherwise binds to explicit `upstream_url` and records full launch facts for observability.
fn launch_instance(db: const kboot_orm::Db&, db_path: const u8[:], did: i64, nid: i64,
                   uuid: const u8[:], served_name: const u8[:], engine: const u8[:],
                   image: const u8[:], model_path: const u8[:], upstream_url: const u8[:],
                   engine_cmd: const u8[:], args_json: const u8[:], health_path: const u8[:],
                   vram_bytes: i64) -> bool {
    var rdir: u8[>..] = [];
    runtime_dir(rdir);
    let log_path = str(rdir[..], "/logs/", uuid, ".log");
    pull_store::ensure_parent_dirs(log_path[..]);

    var eff_cmd: u8[>..] = [];
    if engine_cmd.len > 0 { eff_cmd.append(engine_cmd); }
    else if upstream_url.len == 0 {
        let _ = env("KSTACK_RUNTIME_CMD", eff_cmd);
    }

    var port: i32 = 0;
    var pid: i64 = 0;
    var ep_url: u8[>..] = [];
    var rkind: const u8[:] = "external";

    var argv_nul: u8[>..] = [];
    var cmd_json: u8[>..] = [];

    var crt: u8[>..] = [];
    let _ = env("KSTACK_CONTAINER_RUNTIME", crt);
    let is_oci_rt = (crt[..] == "docker" || crt[..] == "podman" || crt[..] == "krun") && image.len > 0 && upstream_url.len == 0;

    if is_oci_rt || eff_cmd.len > 0 {
        port = pick_free_local_port(db);
        var gpu_ids_env: u8[>..] = [];
        let _ = env("KSTACK_DOCKER_GPU_IDS", gpu_ids_env);
        if is_oci_rt && gpu_ids_env.len == 0 {
            var want_gpus: i64 = 1;
            if args_json.len > 2 && args_json[0] == '{' {
                var jn: json::Node[>..] = []; var ja: u8[>..] = [];
                let ar, je = json::parse(args_json, jn, ja);
                if je.len == 0 {
                    let tp = platform_store::ji64(ar, "tensor_parallel_size", 0);
                    if tp > 1 { want_gpus = tp; }
                }
            }
            let _ = select_free_gpu_ids(db, nid, want_gpus, gpu_ids_env);
        }
        let cname_s = str("kstack-", uuid);

        // Cross-host remote container orchestration via bidirectional agent_hub tunnel:
        // triggers when target node has a connected agent AND either KSTACK_REMOTE_ORCHESTRATION=1
        // or the node reports a non-loopback host_address.
        var force_rem: u8[>..] = [];
        let _ = env("KSTACK_REMOTE_ORCHESTRATION", force_rem);
        var rem_host: u8[>..] = [];
        let has_rem_host = node_remote_host(db, nid, rem_host);
        let non_loopback = has_rem_host && rem_host[..] != "127.0.0.1" && rem_host[..] != "localhost" && rem_host[..] != "::1";
        let use_remote = is_oci_rt && nid > 0 && g_agent_hub != 0 && agent_hub::is_connected(g_agent_hub, nid) &&
                         (force_rem[..] == "1" || non_loopback);
        if use_remote {
            let base_rt: const u8[:] = if crt[..] == "krun" { "krun" } else if crt[..] == "podman" { "podman" } else { "docker" };
            rkind = if crt[..] == "krun" { "remote_krun" } else if crt[..] == "podman" { "remote_podman" } else { "remote_docker" };
            build_container_launch_spec_ex(base_rt, engine, image, model_path, served_name, port,
                2147483648, gpu_ids_env[..], eff_cmd[..], args_json, cname_s[..], argv_nul, cmd_json);
            var rpc_req: u8[>..] = [];
            rpc_req.append("{\"cname\":"); json::format_string(rpc_req, cname_s[..]);
            rpc_req.append(",\"runtime\":"); json::format_string(rpc_req, base_rt);
            rpc_req.append(",\"engine\":"); json::format_string(rpc_req, engine);
            rpc_req.append(",\"served_name\":"); json::format_string(rpc_req, served_name);
            rpc_req.append(",\"image\":"); json::format_string(rpc_req, image);
            rpc_req.append(",\"model_path\":"); json::format_string(rpc_req, model_path);
            rpc_req.append(",\"gpu_ids\":"); json::format_string(rpc_req, gpu_ids_env[..]);
            rpc_req.append(",\"custom_cmd\":"); json::format_string(rpc_req, eff_cmd[..]);
            rpc_req.append(",\"args_json\":"); json::format_string(rpc_req, args_json);
            format(rpc_req, ",\"port\":", port, ",\"shm_bytes\":2147483648}");
            var rpc_res: u8[>..] = [];
            let rpc_sc = agent_hub::call_rpc(g_agent_hub, nid, "container.launch", rpc_req[..], 20000, rpc_res);
            let eff_host: const u8[:] = if has_rem_host { rem_host[..] } else { "127.0.0.1" };
            format(ep_url, "http://", eff_host, ":", port);
            let _ = write_file(log_path[..], str("[kstack-runtime] remote_launch node=", nid, " rc=", rpc_sc, " container=", cname_s[..], " url=", ep_url[..], "\n")[..]);
            let ust, ue = kboot_orm::db_prepare(db, "UPDATE instances SET container_id=? WHERE uuid=?");
            if !kboot_ddd::is_err(ue) {
                defer kboot_orm::sqlite_finalize(ust);
                let _ = kboot_orm::sqlite_bind_text(ust, 1, cname_s[..]);
                let _ = kboot_orm::sqlite_bind_text(ust, 2, uuid);
                let _ = kboot_orm::sqlite_step(ust);
            }
            var env_jr: u8[>..] = [];
            format(env_jr, "{\"KSTACK_INSTANCE_UUID\":"); json::format_string(env_jr, uuid);
            format(env_jr, ",\"KSTACK_REMOTE_NODE\":", nid, ",\"KSTACK_PORT\":", port, "}");
            save_launch_facts(db, uuid, did, engine, image, cmd_json[..], env_jr[..], port, if rpc_sc == 200 { 1 } else { 0 }, rkind, log_path[..], vram_bytes);
            let _ = serving_ops::register_instance_endpoint(db, uuid, did, ep_url[..], "both", log_path[..]);
            if rpc_sc != 200 { return false; }
            let deadline = kboot_ddd::now_ms() + 8000;
            var ready = false;
            while kboot_ddd::now_ms() < deadline {
                if serving_ops::probe_endpoint_ready(db, ep_url[..], health_path) {
                    ready = true; break;
                }
                sleep_ms(100);
            }
            let _ = append_file(log_path[..], str("[kstack-runtime] remote_health_ready=", if ready { "true" } else { "pending" }, " url=", ep_url[..], "\n")[..]);
            let _ = serving_ops::register_instance_endpoint(db, uuid, did, ep_url[..], "both", log_path[..]);
            if !ready { serving_ops::instance_mark_health(db, uuid, "starting"); }
            return ready;
        }
        if is_oci_rt {
            rkind = if crt[..] == "krun" { "krun" } else if crt[..] == "podman" { "podman" } else { "docker" };
            build_container_launch_spec_ex(rkind, engine, image, model_path, served_name, port,
                2147483648, gpu_ids_env[..], eff_cmd[..], args_json, cname_s[..], argv_nul, cmd_json);
            let _ = write_file(log_path[..], str("[kstack-runtime] launching ", rkind, " container=", cname_s[..], " image=", image, " port=", port, "\n")[..]);
            let ust, ue = kboot_orm::db_prepare(db, "UPDATE instances SET container_id=? WHERE uuid=?");
            if !kboot_ddd::is_err(ue) {
                defer kboot_orm::sqlite_finalize(ust);
                let _ = kboot_orm::sqlite_bind_text(ust, 1, cname_s[..]);
                let _ = kboot_orm::sqlite_bind_text(ust, 2, uuid);
                let _ = kboot_orm::sqlite_step(ust);
            }
        } else {
            build_engine_launch_spec(engine, model_path, served_name, port, eff_cmd[..], args_json, argv_nul, cmd_json);
            let _ = write_file(log_path[..], str("[kstack-runtime] launching ", engine, " instance=", uuid, " port=", port, "\n")[..]);
            rkind = "process";
        }
        format(ep_url, "http://127.0.0.1:", port);

        var env_j0: u8[>..] = [];
        format(env_j0, "{\"KSTACK_INSTANCE_UUID\":"); json::format_string(env_j0, uuid);
        format(env_j0, ",\"KSTACK_ENGINE\":"); json::format_string(env_j0, engine);
        format(env_j0, ",\"KSTACK_PORT\":", port, "}");
        save_launch_facts(db, uuid, did, engine, image, cmd_json[..], env_j0[..], port, 1, rkind, log_path[..], vram_bytes);
        let _ = serving_ops::register_instance_endpoint(db, uuid, did, ep_url[..], "both", log_path[..]);

        let _ = thread_spawn(proc_supervisor_worker, ProcSupCfg {
            inst_uuid:    kboot_ddd::clip(uuid, 127),
            served:       kboot_ddd::clip(served_name, 127),
            engine:       kboot_ddd::clip(engine, 63),
            runtime_kind: kboot_ddd::clip(rkind, 31),
            image:        kboot_ddd::clip(image, 255),
            gpu_ids:      kboot_ddd::clip(gpu_ids_env[..], 63),
            cname:        kboot_ddd::clip(cname_s[..], 127),
            model_path:   kboot_ddd::clip(model_path, 255),
            custom_cmd:   kboot_ddd::clip(eff_cmd[..], 511),
            args_json:    kboot_ddd::clip(args_json, 511),
            cwd_path:     kboot_ddd::clip(rdir[..], 511),
            log_path:     kboot_ddd::clip(log_path[..], 511),
            db_path:      kboot_ddd::clip(db_path, 511),
            port:         port,
        });

        // Wait briefly for spawned engine process/container to pass health check (up to 6s)
        let deadline = kboot_ddd::now_ms() + (if is_oci_rt { 6000 } else { 4000 });
        var ready = false;
        while kboot_ddd::now_ms() < deadline {
            if serving_ops::probe_endpoint_ready(db, ep_url[..], health_path) {
                ready = true;
                break;
            }
            sleep_ms(80);
        }
        let _ = append_file(log_path[..], str("[kstack-runtime] health_ready=", if ready { "true" } else { "pending" }, " url=", ep_url[..], "\n")[..]);
        let _ = serving_ops::register_instance_endpoint(db, uuid, did, ep_url[..], "both", log_path[..]);
        if !ready { serving_ops::instance_mark_health(db, uuid, "starting"); }
        let _ = nid;
        return ready;
    } else {
        if crt[..] == "k3s" && image.len > 0 {
            build_k3s_pod_manifest_json(uuid, engine, image, model_path, served_name, 8000, 1, 2147483648, health_path, args_json, cmd_json);
            rkind = "k3s";
            var k3s_api: u8[>..] = [];
            if env("KSTACK_K3S_API_URL", k3s_api) && k3s_api.len > 0 {
                var k3s_ns: u8[>..] = [];
                if !env("KSTACK_K3S_NAMESPACE", k3s_ns) || k3s_ns.len == 0 { k3s_ns.append("kstack"); }
                var k3s_tok: u8[>..] = []; let _ = env("KSTACK_K3S_TOKEN", k3s_tok);
                let _ = submit_k3s_pod(db, k3s_api[..], k3s_tok[..], k3s_ns[..], cmd_json[..]);
            }
        } else if crt.len > 0 && image.len > 0 {
            build_container_launch_spec(crt[..], engine, image, model_path, served_name, 8000, 2147483648, "", args_json, argv_nul, cmd_json);
            rkind = if crt[..] == "krun" { "krun" } else if crt[..] == "podman" { "podman" } else { "docker" };
        } else {
            build_engine_launch_spec(engine, model_path, served_name, 8000, "", args_json, argv_nul, cmd_json);
        }
        ep_url.append(upstream_url);
    }

    var env_j: u8[>..] = [];
    format(env_j, "{\"KSTACK_INSTANCE_UUID\":"); json::format_string(env_j, uuid);
    format(env_j, ",\"KSTACK_ENGINE\":"); json::format_string(env_j, engine);
    format(env_j, ",\"KSTACK_PORT\":", port, "}");

    save_launch_facts(db, uuid, did, engine, image, cmd_json[..], env_j[..], port, pid, rkind, log_path[..], vram_bytes);
    let _ = serving_ops::register_instance_endpoint(db, uuid, did, ep_url[..], "both", "");
    let _ = nid;
    return true;
}

// Submit / delete a real K3s GPU Pod JSON manifest against a Kubernetes/K3s API server.
fn submit_k3s_pod(db: const kboot_orm::Db&, api_url: const u8[:], token: const u8[:],
                  ns: const u8[:], manifest_json: const u8[:]) -> i32 {
    if api_url.len == 0 || manifest_json.len == 0 { return 0; }
    let eff_ns = if ns.len > 0 { ns } else { "kstack" };
    var url: u8[>..] = [];
    url.append(api_url);
    if url.len > 0 && url[url.len - 1] == '/' {
        var trimmed: u8[>..] = []; trimmed.append(url[..url.len - 1]);
        url.clear(); url.append(trimmed[..]);
    }
    format(url, "/api/v1/namespaces/", eff_ns, "/pods");
    var hdrs: u8[>..] = [];
    hdrs.append("Content-Type: application/json\r\nAccept: application/json\r\n");
    if token.len > 0 { format(hdrs, "Authorization: Bearer ", token, "\r\n"); }
    var rh: u8[>..] = []; var rb: u8[>..] = [];
    return pull_store::http_request(db, "POST", url[..], hdrs[..], manifest_json, 5000, rh, rb);
}

fn delete_k3s_pod(db: const kboot_orm::Db&, api_url: const u8[:], token: const u8[:],
                  ns: const u8[:], inst_uuid: const u8[:]) -> i32 {
    if api_url.len == 0 || inst_uuid.len == 0 { return 0; }
    let eff_ns = if ns.len > 0 { ns } else { "kstack" };
    var url: u8[>..] = [];
    url.append(api_url);
    if url.len > 0 && url[url.len - 1] == '/' {
        var trimmed: u8[>..] = []; trimmed.append(url[..url.len - 1]);
        url.clear(); url.append(trimmed[..]);
    }
    format(url, "/api/v1/namespaces/", eff_ns, "/pods/kstack-", inst_uuid);
    var hdrs: u8[>..] = [];
    hdrs.append("Accept: application/json\r\n");
    if token.len > 0 { format(hdrs, "Authorization: Bearer ", token, "\r\n"); }
    var rh: u8[>..] = []; var rb: u8[>..] = [];
    return pull_store::http_request(db, "DELETE", url[..], hdrs[..], "", 5000, rh, rb);
}

// Signal supervisor thread to terminate OS child process cleanly via SIGTERM -> SIGKILL fallback,
// and delete the corresponding K3s Pod when runtime_kind == "k3s".
fn terminate_instance_process(db: const kboot_orm::Db&, uuid: const u8[:]) -> bool {
    var pid: i64 = 0;
    var rkind: u8[>..] = [];
    {
        let q, qe = kboot_orm::db_prepare(db, "SELECT pid,coalesce(runtime_kind,'') FROM kstack_instance_launch_facts WHERE instance_uuid=? LIMIT 1");
        if kboot_ddd::is_err(qe) { return false; }
        defer kboot_orm::sqlite_finalize(q);
        if kboot_orm::sqlite_bind_text(q, 1, uuid) != 0 || kboot_orm::sqlite_step(q) != kboot_orm::SQLITE_ROW {
            return false;
        }
        pid = kboot_orm::sqlite_col_int(q, 0);
        kboot_orm::stmt_text(q, 1, rkind);
    }
    if rkind[..] == "k3s" {
        var k3s_api: u8[>..] = [];
        if env("KSTACK_K3S_API_URL", k3s_api) && k3s_api.len > 0 {
            var k3s_ns: u8[>..] = [];
            if !env("KSTACK_K3S_NAMESPACE", k3s_ns) || k3s_ns.len == 0 { k3s_ns.append("kstack"); }
            var k3s_tok: u8[>..] = []; let _ = env("KSTACK_K3S_TOKEN", k3s_tok);
            let _ = delete_k3s_pod(db, k3s_api[..], k3s_tok[..], k3s_ns[..], uuid);
        }
    }
    if starts_with(rkind[..], "remote_") && g_agent_hub != 0 {
        var inst_nid: i64 = 0;
        {
            let nq, ne = kboot_orm::db_prepare(db, "SELECT node_id FROM instances WHERE uuid=? LIMIT 1");
            if !kboot_ddd::is_err(ne) {
                defer kboot_orm::sqlite_finalize(nq);
                if kboot_orm::sqlite_bind_text(nq, 1, uuid) == 0 && kboot_orm::sqlite_step(nq) == kboot_orm::SQLITE_ROW {
                    inst_nid = kboot_orm::sqlite_col_int(nq, 0);
                }
            }
        }
        if inst_nid > 0 && agent_hub::is_connected(g_agent_hub, inst_nid) {
            let rt_sub = rkind[7..];
            var sreq: u8[>..] = [];
            sreq.append("{\"cname\":"); json::format_string(sreq, str("kstack-", uuid)[..]);
            sreq.append(",\"runtime\":"); json::format_string(sreq, rt_sub); sreq.push('}');
            var sres: u8[>..] = [];
            let _ = agent_hub::call_rpc(g_agent_hub, inst_nid, "container.stop", sreq[..], 8000, sres);
        }
        let _ = platform_store::exec_t1(db, "UPDATE kstack_instance_launch_facts SET pid=0 WHERE instance_uuid=?", uuid);
        return true;
    }
    if rkind[..] == "docker" || rkind[..] == "podman" || rkind[..] == "krun" {
        remove_oci_container(rkind[..], str("kstack-", uuid)[..]);
    }
    if pid <= 0 { return rkind[..] == "k3s" || rkind[..] == "docker" || rkind[..] == "podman" || rkind[..] == "krun"; }
    let _ = platform_store::exec_t1(db, "UPDATE kstack_instance_launch_facts SET pid=-1 WHERE instance_uuid=? AND pid>0", uuid);
    let deadline = kboot_ddd::now_ms() + 2000;
    while kboot_ddd::now_ms() < deadline {
        let cur_pid = platform_store::scalar_i64_t1(db, "SELECT coalesce(pid,0) FROM kstack_instance_launch_facts WHERE instance_uuid=?", uuid);
        if cur_pid == 0 { return true; }
        sleep_ms(40);
    }
    let _ = platform_store::exec_t1(db, "UPDATE kstack_instance_launch_facts SET pid=0 WHERE instance_uuid=?", uuid);
    return true;
}

fn terminate_deployment_processes(db: const kboot_orm::Db&, did: i64) {
    var uuids: u8[..127][>..] = [];
    let q, qe = kboot_orm::db_prepare(db,
        "SELECT instance_uuid FROM kstack_instance_launch_facts WHERE deployment_id=? AND (pid>0 OR runtime_kind IN ('k3s','docker','podman','krun','remote_docker','remote_podman','remote_krun'))");
    if !kboot_ddd::is_err(qe) {
        defer kboot_orm::sqlite_finalize(q);
        let _ = kboot_orm::sqlite_bind_int(q, 1, did);
        while kboot_orm::sqlite_step(q) == kboot_orm::SQLITE_ROW {
            var u: u8[>..] = []; kboot_orm::stmt_text(q, 0, u);
            if u.len > 0 { uuids.push(kboot_ddd::clip(u[..], 127)); }
        }
    }
    for i in uuids.len {
        let _ = terminate_instance_process(db, uuids[i][..]);
    }
}

fn shutdown_all_processes(db: const kboot_orm::Db&) {
    var uuids: u8[..127][>..] = [];
    let q, qe = kboot_orm::db_prepare(db, "SELECT instance_uuid FROM kstack_instance_launch_facts WHERE pid>0");
    if !kboot_ddd::is_err(qe) {
        defer kboot_orm::sqlite_finalize(q);
        while kboot_orm::sqlite_step(q) == kboot_orm::SQLITE_ROW {
            var u: u8[>..] = []; kboot_orm::stmt_text(q, 0, u);
            if u.len > 0 { uuids.push(kboot_ddd::clip(u[..], 127)); }
        }
    }
    for i in uuids.len {
        let _ = terminate_instance_process(db, uuids[i][..]);
    }
}

// Reconcile a deployment's replicas against `deployments.replicas` (creating or terminating instances!).
fn reconcile_deployment_replicas(db: const kboot_orm::Db&, db_path: const u8[:], did: i64) -> i64 {
    var served: u8[>..] = []; var engine: u8[>..] = []; var image: u8[>..] = [];
    var desired: u8[>..] = []; var up_url: u8[>..] = []; var ecmd: u8[>..] = [];
    var eargs: u8[>..] = []; var hpath: u8[>..] = []; var pmode: u8[>..] = []; var ypol: u8[>..] = [];
    var msrc: u8[>..] = [];
    var nid: i64 = 0; var want_reps: i64 = 1; var req_vram: i64 = 0; var wb: i64 = 0; var cl: i64 = 0;

    {
        let q, qe = kboot_orm::db_prepare(db, """
            SELECT d.served_name,d.engine,d.image,d.desired_state,d.node_id,d.replicas,
                   coalesce(e.upstream_url,''),coalesce(e.engine_cmd,''),coalesce(e.engine_args_json,'{}'),
                   coalesce(e.health_path,'/health'),coalesce(e.placement_mode,'balanced'),coalesce(e.yield_policy,'none'),
                   coalesce(e.required_vram_bytes,0),coalesce(m.source_id,''),coalesce(m.weight_bytes,0),coalesce(m.context_length,0)
            FROM deployments d
            LEFT JOIN kstack_deployment_ext e ON e.deployment_id=d.id
            LEFT JOIN models m ON m.id=d.model_id
            WHERE d.id=? LIMIT 1
            """);
        if kboot_ddd::is_err(qe) { return 0; }
        defer kboot_orm::sqlite_finalize(q);
        if kboot_orm::sqlite_bind_int(q, 1, did) != 0 || kboot_orm::sqlite_step(q) != kboot_orm::SQLITE_ROW {
            return 0;
        }
        kboot_orm::stmt_text(q, 0, served);
        kboot_orm::stmt_text(q, 1, engine);
        kboot_orm::stmt_text(q, 2, image);
        kboot_orm::stmt_text(q, 3, desired);
        nid = kboot_orm::sqlite_col_int(q, 4);
        want_reps = kboot_orm::sqlite_col_int(q, 5);
        kboot_orm::stmt_text(q, 6, up_url);
        kboot_orm::stmt_text(q, 7, ecmd);
        kboot_orm::stmt_text(q, 8, eargs);
        kboot_orm::stmt_text(q, 9, hpath);
        kboot_orm::stmt_text(q, 10, pmode);
        kboot_orm::stmt_text(q, 11, ypol);
        req_vram = kboot_orm::sqlite_col_int(q, 12);
        kboot_orm::stmt_text(q, 13, msrc);
        wb = kboot_orm::sqlite_col_int(q, 14);
        cl = kboot_orm::sqlite_col_int(q, 15);
    }
    if want_reps < 1 { want_reps = 1; }
    if want_reps > 64 { want_reps = 64; }

    if desired[..] != "active" && desired[..] != "running" {
        terminate_deployment_processes(db, did);
        let _ = platform_store::exec_i1(db, "DELETE FROM kstack_instance_endpoints WHERE deployment_id=?", did);
        let _ = platform_store::exec_i1(db, "DELETE FROM kstack_instance_launch_facts WHERE deployment_id=?", did);
        let _ = platform_store::exec_i1(db, "DELETE FROM instances WHERE deployment_id=?", did);
        return 0;
    }

    // Resolve local model path on disk if downloaded
    var model_path: u8[>..] = [];
    let mpq, mpe = kboot_orm::db_prepare(db, "SELECT path FROM model_files WHERE model_id=(SELECT model_id FROM deployments WHERE id=?) AND state='ready' ORDER BY id DESC LIMIT 1");
    if !kboot_ddd::is_err(mpe) {
        defer kboot_orm::sqlite_finalize(mpq);
        if kboot_orm::sqlite_bind_int(mpq, 1, did) == 0 && kboot_orm::sqlite_step(mpq) == kboot_orm::SQLITE_ROW {
            kboot_orm::stmt_text(mpq, 0, model_path);
        }
    }
    if model_path.len == 0 { model_path.append(if msrc.len > 0 { msrc[..] } else { served[..] }); }

    let eff_vram = estimate_vram_bytes(wb, cl, req_vram, 0);

    // Current live instances; recover crashed ('stopped'/'failed') or stale-image instances on rolling update!
    var existing: u8[..127][>..] = [];
    var stale_uuids: u8[..127][>..] = [];
    let eq, ee = kboot_orm::db_prepare(db, "SELECT uuid,coalesce(state,'running'),coalesce(image,'') FROM instances WHERE deployment_id=? ORDER BY id ASC");
    if !kboot_ddd::is_err(ee) {
        defer kboot_orm::sqlite_finalize(eq);
        let _ = kboot_orm::sqlite_bind_int(eq, 1, did);
        while kboot_orm::sqlite_step(eq) == kboot_orm::SQLITE_ROW {
            var u: u8[>..] = []; var st_i: u8[>..] = []; var img_i: u8[>..] = [];
            kboot_orm::stmt_text(eq, 0, u);
            kboot_orm::stmt_text(eq, 1, st_i);
            kboot_orm::stmt_text(eq, 2, img_i);
            if u.len == 0 { continue; }
            let crashed = st_i[..] == "stopped" || st_i[..] == "failed";
            let img_drift = image.len > 0 && img_i.len > 0 && img_i[..] != image[..];
            if crashed || img_drift {
                stale_uuids.push(kboot_ddd::clip(u[..], 127));
            } else {
                existing.push(kboot_ddd::clip(u[..], 127));
            }
        }
    }
    for si in stale_uuids.len {
        let su = stale_uuids[si][..];
        let _ = terminate_instance_process(db, su);
        let _ = platform_store::exec_t1(db, "DELETE FROM kstack_instance_endpoints WHERE instance_uuid=?", su);
        let _ = platform_store::exec_t1(db, "DELETE FROM kstack_instance_launch_facts WHERE instance_uuid=?", su);
        let _ = platform_store::exec_t1(db, "DELETE FROM instances WHERE uuid=?", su);
    }

    // Scale DOWN: terminate surplus instances cleanly
    if existing.len > want_reps {
        var idx = existing.len - 1;
        while idx >= want_reps {
            let u = existing[idx][..];
            let _ = terminate_instance_process(db, u);
            let _ = platform_store::exec_t1(db, "DELETE FROM kstack_instance_endpoints WHERE instance_uuid=?", u);
            let _ = platform_store::exec_t1(db, "DELETE FROM kstack_instance_launch_facts WHERE instance_uuid=?", u);
            let _ = platform_store::exec_t1(db, "DELETE FROM instances WHERE uuid=?", u);
            idx -= 1;
        }
        return want_reps;
    }

    // Scale UP: place & launch missing replicas
    if existing.len < want_reps {
        let to_add = want_reps - existing.len;
        for _ in to_add {
            var chosen_nid = nid;
            var eval_tmp: u8[>..] = [];
            var sel_n: i64 = 0;
            let _ = evaluate_placement(db, eff_vram, if pmode[..] == "auto" { "balanced" } else { pmode[..] }, ypol[..], sel_n, eval_tmp);
            if sel_n > 0 { chosen_nid = sel_n; }
            if chosen_nid <= 0 { chosen_nid = platform_store::scalar_i64(db, "SELECT coalesce(min(id),1) FROM nodes"); }

            // Real yield enforcement: if yield_policy == "sleep" or "evict" and node free VRAM is tight, reclaim sleeping instances
            if ypol[..] == "evict" || ypol[..] == "stop" {
                var vu: u8[>..] = [];
                {
                    let vic_q, vic_e = kboot_orm::db_prepare(db, "SELECT uuid FROM instances WHERE node_id=? AND deployment_id<>? AND state='sleeping' LIMIT 1");
                    if !kboot_ddd::is_err(vic_e) {
                        defer kboot_orm::sqlite_finalize(vic_q);
                        if kboot_orm::sqlite_bind_int(vic_q, 1, chosen_nid) == 0 && kboot_orm::sqlite_bind_int(vic_q, 2, did) == 0 &&
                           kboot_orm::sqlite_step(vic_q) == kboot_orm::SQLITE_ROW {
                            kboot_orm::stmt_text(vic_q, 0, vu);
                        }
                    }
                }
                if vu.len > 0 {
                    let _ = terminate_instance_process(db, vu[..]);
                    let _ = platform_store::exec_t1(db, "DELETE FROM kstack_instance_endpoints WHERE instance_uuid=?", vu[..]);
                    let _ = platform_store::exec_t1(db, "DELETE FROM instances WHERE uuid=?", vu[..]);
                    platform_store::record_sched_event(db, str("node-", chosen_nid)[..], served[..], "yield_evict", ypol[..], vu[..]);
                }
            }

            var iu: u8[>..] = []; var cid: u8[>..] = [];
            let _ = platform_store::rand_id("ins", iu);
            let _ = platform_store::rand_id("krun", cid);
            let ins, ie = kboot_orm::db_prepare(db,
                "INSERT INTO instances(uuid,deployment_id,node_id,state,container_id,image,image_digest_id) VALUES(?,?,?,'running',?,?,?)");
            if !kboot_ddd::is_err(ie) {
                defer kboot_orm::sqlite_finalize(ins);
                let _ = kboot_orm::sqlite_bind_text(ins, 1, iu[..]);
                let _ = kboot_orm::sqlite_bind_int(ins, 2, did);
                let _ = kboot_orm::sqlite_bind_int(ins, 3, chosen_nid);
                let _ = kboot_orm::sqlite_bind_text(ins, 4, cid[..]);
                let _ = kboot_orm::sqlite_bind_text(ins, 5, image[..]);
                let _ = kboot_orm::sqlite_bind_text(ins, 6, "local");
                let _ = kboot_orm::sqlite_step(ins);
            }
            let _ = launch_instance(db, db_path, did, chosen_nid, iu[..], served[..], engine[..],
                image[..], model_path[..], up_url[..], ecmd[..], eargs[..], hpath[..], eff_vram);
        }
    }
    return want_reps;
}

fn instance_launch_facts_json(db: const kboot_orm::Db&, uuid: const u8[:], out: u8[>..]&) -> i32 {
    let q, qe = kboot_orm::db_prepare(db, """
        SELECT instance_uuid,deployment_id,engine,image,command_json,env_json,port,pid,runtime_kind,log_path,vram_bytes,created_ms,updated_ms
        FROM kstack_instance_launch_facts WHERE instance_uuid=? LIMIT 1
        """);
    if kboot_ddd::is_err(qe) { return 503; }
    defer kboot_orm::sqlite_finalize(q);
    if kboot_orm::sqlite_bind_text(q, 1, uuid) != 0 || kboot_orm::sqlite_step(q) != kboot_orm::SQLITE_ROW {
        return 404;
    }
    var eng: u8[>..] = []; var img: u8[>..] = []; var cmd: u8[>..] = []; var envj: u8[>..] = [];
    var rk: u8[>..] = []; var lp: u8[>..] = [];
    let did = kboot_orm::sqlite_col_int(q, 1);
    kboot_orm::stmt_text(q, 2, eng);
    kboot_orm::stmt_text(q, 3, img);
    kboot_orm::stmt_text(q, 4, cmd);
    kboot_orm::stmt_text(q, 5, envj);
    let port = kboot_orm::sqlite_col_int(q, 6);
    let pid = kboot_orm::sqlite_col_int(q, 7);
    kboot_orm::stmt_text(q, 8, rk);
    kboot_orm::stmt_text(q, 9, lp);
    let vb = kboot_orm::sqlite_col_int(q, 10);
    let cms = kboot_orm::sqlite_col_int(q, 11);
    let ums = kboot_orm::sqlite_col_int(q, 12);
    out.append("{\"instance_uuid\":"); json::format_string(out, uuid);
    format(out, ",\"deployment_id\":", did, ",\"engine\":"); json::format_string(out, eng[..]);
    out.append(",\"image\":"); json::format_string(out, img[..]);
    out.append(",\"command\":"); out.append(if cmd.len > 0 && cmd[0] == '[' { cmd[..] } else { "[]" });
    out.append(",\"env\":"); out.append(if envj.len > 0 && envj[0] == '{' { envj[..] } else { "{}" });
    format(out, ",\"port\":", port, ",\"pid\":", pid, ",\"runtime_kind\":"); json::format_string(out, rk[..]);
    out.append(",\"log_path\":"); json::format_string(out, lp[..]);
    format(out, ",\"vram_bytes\":", vb, ",\"created_ms\":", cms, ",\"updated_ms\":", ums, "}");
    return 200;
}

// ---- 5. Real Cron Schedule Background Worker ----

thread_fn schedule_worker_loop(cfg: SchedWorkerCfg) {
    if cfg.db_path.len == 0 { return; }
    let db, derr = kboot_orm::db_open_sqlite(cfg.db_path[..]);
    if kboot_ddd::is_err(derr) { return; }
    defer kboot_orm::db_close(db);
    let _ = kboot_orm::db_exec(db, "PRAGMA busy_timeout=5000;");

    var last_hc_sec: i64 = 0;
    while !is_cancelled() {
        let now_sec = time_ns() / 1000000000;
        let cur_min = now_sec / 60;

        // Periodic background health recovery (every 5s) so transient failures never permanently blackhole replicas
        if now_sec - last_hc_sec >= 5 {
            last_hc_sec = now_sec;
            serving_ops::probe_and_recover_unhealthy(db);
        }

        var fire_ids:  u8[..63][>..]  = [];
        var fire_dids: i64[>..]       = [];
        var fire_acts: u8[..15][>..]  = [];

        let q, qe = kboot_orm::db_prepare(db,
            "SELECT id,deployment_id,cron_expr,action,coalesce(last_fired_min,0) FROM kstack_schedules WHERE enabled=1");
        if !kboot_ddd::is_err(qe) {
            defer kboot_orm::sqlite_finalize(q);
            while kboot_orm::sqlite_step(q) == kboot_orm::SQLITE_ROW {
                var sid: u8[>..] = []; var expr: u8[>..] = []; var act: u8[>..] = [];
                kboot_orm::stmt_text(q, 0, sid);
                let did = kboot_orm::sqlite_col_int(q, 1);
                kboot_orm::stmt_text(q, 2, expr);
                kboot_orm::stmt_text(q, 3, act);
                let last_m = kboot_orm::sqlite_col_int(q, 4);
                if last_m != cur_min && cron_matches_unix(expr[..], now_sec) {
                    fire_ids.push(kboot_ddd::clip(sid[..], 63));
                    fire_dids.push(did);
                    fire_acts.push(kboot_ddd::clip(act[..], 15));
                }
            }
        }

        for i in fire_ids.len {
            let sid = fire_ids[i][..];
            let did = fire_dids[i];
            let act = fire_acts[i][..];
            let u, ue = kboot_orm::db_prepare(db, "UPDATE kstack_schedules SET last_fired_min=? WHERE id=?");
            if !kboot_ddd::is_err(ue) {
                defer kboot_orm::sqlite_finalize(u);
                let _ = kboot_orm::sqlite_bind_int(u, 1, cur_min);
                let _ = kboot_orm::sqlite_bind_text(u, 2, sid);
                let _ = kboot_orm::sqlite_step(u);
            }
            // Execute real sleep or wake on the deployment's endpoints!
            var up_url: u8[>..] = []; var whook: u8[>..] = [];
            let dq, de = kboot_orm::db_prepare(db, "SELECT coalesce(upstream_url,''),coalesce(wake_hook_url,'') FROM kstack_deployment_ext WHERE deployment_id=?");
            if !kboot_ddd::is_err(de) {
                defer kboot_orm::sqlite_finalize(dq);
                if kboot_orm::sqlite_bind_int(dq, 1, did) == 0 && kboot_orm::sqlite_step(dq) == kboot_orm::SQLITE_ROW {
                    kboot_orm::stmt_text(dq, 0, up_url);
                    kboot_orm::stmt_text(dq, 1, whook);
                }
            }
            let now_ms = kboot_ddd::now_ms();
            // Collect all managed instance endpoints for this deployment too
            var inst_eps: u8[..255][>..] = [];
            let ieq, iee = kboot_orm::db_prepare(db, "SELECT endpoint_url FROM kstack_instance_endpoints WHERE deployment_id=? AND endpoint_url<>''");
            if !kboot_ddd::is_err(iee) {
                defer kboot_orm::sqlite_finalize(ieq);
                if kboot_orm::sqlite_bind_int(ieq, 1, did) == 0 {
                    while kboot_orm::sqlite_step(ieq) == kboot_orm::SQLITE_ROW {
                        var ep_s: u8[>..] = [];
                        kboot_orm::stmt_text(ieq, 0, ep_s);
                        if ep_s.len > 0 { inst_eps.push(kboot_ddd::clip(ep_s[..], 255)); }
                    }
                }
            }
            if act == "sleep" {
                if up_url.len > 0 { serving_ops::trigger_endpoint_sleep(db, up_url[..]); }
                for j in inst_eps.len { serving_ops::trigger_endpoint_sleep(db, inst_eps[j][..]); }
                let _ = platform_store::exec_i1(db, "UPDATE kstack_deployment_ext SET sleep_state='sleeping' WHERE deployment_id=?", did);
                let _ = platform_store::exec_i1(db, "UPDATE instances SET state='sleeping' WHERE deployment_id=? AND state='running'", did);
                let _ = platform_store::exec_i1(db, "UPDATE kstack_instance_endpoints SET health_status='sleeping' WHERE deployment_id=?", did);
            } else if act == "wake" {
                if up_url.len > 0 || whook.len > 0 { serving_ops::trigger_endpoint_wake(db, up_url[..], whook[..]); }
                for j in inst_eps.len { serving_ops::trigger_endpoint_wake(db, inst_eps[j][..], ""); }
                let _ = platform_store::exec_i1(db, "UPDATE kstack_deployment_ext SET sleep_state='awake' WHERE deployment_id=?", did);
                let _ = platform_store::exec_i1(db, "UPDATE instances SET state='running' WHERE deployment_id=? AND state IN ('sleeping','waking')", did);
                let _ = platform_store::exec_i1(db, "UPDATE kstack_instance_endpoints SET health_status='healthy' WHERE deployment_id=?", did);
            }
            platform_store::record_sched_event(db, "scheduler", str("dep-", did)[..], str("schedule_", act)[..], "cron", sid);
            let _ = event_bus::publish(db, "schedule.fired", "schedule", sid,
                str("{\"schedule_id\":\"", sid, "\",\"deployment_id\":", did, ",\"action\":\"", act, "\",\"ts_ms\":", now_ms, "}")[..]);
        }
        sleep_ms(1000);
    }
}

fn start_scheduler(db_path: const u8[:]) {
    if db_path.len == 0 { return; }
    if g_sched_started == 0 {
        g_sched_started = ffi::alloc(8);
        if g_sched_started != 0 { ffi::atomic_store_i64(g_sched_started, 0); }
    }
    if g_sched_started != 0 && ffi::atomic_cas_i64(g_sched_started, 0, 1) {
        let _ = thread_spawn(schedule_worker_loop, SchedWorkerCfg { db_path: kboot_ddd::clip(db_path, 511) });
    }
}
