namespace v1_gateway;
import std;
import json;
import kboot_ddd;
import kboot_orm;
import kboot_http;
import src.domain.api_key;
import src.infrastructure.model_reader;
import src.infrastructure.platform_store;
import src.infrastructure.serving_store;
import src.infrastructure.serving_ops;
import src.infrastructure.batch_worker;
import src.infrastructure.parity_ops;
import src.infrastructure.upstream_client;
import src.infrastructure.http_runtime;
import src.infrastructure.ws_frame;
import src.infrastructure.pull_store;
import src.infrastructure.argon2id;
import src.domain.upstream_url;
import net;
import ffi;
import os;

// Application Layer: OpenAI-Compatible `/v1/*` Data-Plane Inference Gateway.
// Zero-stub production proxy:
// - Authenticates via `Authorization: Bearer sk-kstack-...`, enforces revocation, scope, and priority ceiling
// - True chunked SSE token-by-token streaming passthrough with real TTFT/TPOT/usage measurement
// - Real replica-level routing (per-instance endpoints, live in-flight load, prefix/KV affinity, PD disaggregation, failover)
// - Real wake-on-request (trigger + hold until engine health ready or timeout)
// - Real async background batch queue + OpenAI multipart/form-data files upload
// - Zero static mock fallbacks: returns exact 404/503/502 OpenAI errors when no live backend exists

fn lookup_key(db: const kboot_orm::Db&, prefix: const u8[:], rec: api_key::KeyRecord&) -> bool {
    let st, err = kboot_orm::db_prepare(db, """
        SELECT k.prefix,k.secret_hash,k.scope,k.priority_class,coalesce(p.weight,50),k.revoked,k.restricted,
               coalesce(k.legacy_argon2_hash,'')
        FROM kstack_api_keys k
        LEFT JOIN kstack_priority_classes p ON p.name=k.priority_class
        WHERE k.prefix=?
        """);
    if kboot_ddd::is_err(err) { return false; }
    defer kboot_orm::sqlite_finalize(st);
    if kboot_orm::sqlite_bind_text(st, 1, prefix) != 0 || kboot_orm::sqlite_step(st) != kboot_orm::SQLITE_ROW {
        return false;
    }
    var pfx: u8[>..] = []; var hsh: u8[>..] = []; var scp: u8[>..] = []; var pc: u8[>..] = []; var arg2: u8[>..] = [];
    kboot_orm::stmt_text(st, 0, pfx);
    kboot_orm::stmt_text(st, 1, hsh);
    kboot_orm::stmt_text(st, 2, scp);
    kboot_orm::stmt_text(st, 3, pc);
    kboot_orm::stmt_text(st, 7, arg2);
    rec.prefix = kboot_ddd::clip(pfx[..], 23);
    rec.secret_hash = kboot_ddd::clip(hsh[..], 64);
    rec.legacy_argon2_hash = kboot_ddd::clip(arg2[..], 255);
    rec.scope = kboot_ddd::clip(scp[..], 127);
    rec.priority_class = kboot_ddd::clip(pc[..], 31);
    rec.priority_weight = kboot_orm::sqlite_col_int(st, 4) as! i32;
    rec.revoked = kboot_orm::sqlite_col_int(st, 5) != 0;
    rec.restricted = kboot_orm::sqlite_col_int(st, 6) != 0;
    return true;
}

fn deployment_allowed(db: const kboot_orm::Db&, prefix: const u8[:], dep_name: const u8[:]) -> bool {
    if dep_name.len == 0 { return true; }
    let st, err = kboot_orm::db_prepare(db,
        "SELECT 1 FROM kstack_api_key_deployments WHERE prefix=? AND deployment_name=?");
    if kboot_ddd::is_err(err) { return false; }
    defer kboot_orm::sqlite_finalize(st);
    return kboot_orm::sqlite_bind_text(st, 1, prefix) == 0 &&
           kboot_orm::sqlite_bind_text(st, 2, dep_name) == 0 &&
           kboot_orm::sqlite_step(st) == kboot_orm::SQLITE_ROW;
}

fn priority_weight_of(db: const kboot_orm::Db&, name: const u8[:]) -> i32 {
    if name.len == 0 { return -1; }
    let st, err = kboot_orm::db_prepare(db, "SELECT weight FROM kstack_priority_classes WHERE name=?");
    if kboot_ddd::is_err(err) { return -1; }
    defer kboot_orm::sqlite_finalize(st);
    if kboot_orm::sqlite_bind_text(st, 1, name) != 0 || kboot_orm::sqlite_step(st) != kboot_orm::SQLITE_ROW {
        return -1;
    }
    return kboot_orm::sqlite_col_int(st, 0) as! i32;
}

fn touch_key(db: const kboot_orm::Db&, prefix: const u8[:]) {
    let st, err = kboot_orm::db_prepare(db, "UPDATE kstack_api_keys SET last_used_ms=? WHERE prefix=?");
    if kboot_ddd::is_err(err) { return; }
    defer kboot_orm::sqlite_finalize(st);
    let _ = kboot_orm::sqlite_bind_int(st, 1, kboot_ddd::now_ms());
    let _ = kboot_orm::sqlite_bind_text(st, 2, prefix);
    let _ = kboot_orm::sqlite_step(st);
}

fn query_param(query: const u8[:], key: const u8[:], out: u8[>..]&) -> bool {
    out.clear();
    var pos: i64 = 0;
    while pos < query.len {
        let amp = find(query[pos..], "&");
        let end = if amp < 0 { query.len } else { pos + amp };
        let part = query[pos..end];
        let eq = find(part, "=");
        if eq == key.len && part[..eq] == key {
            out.append(part[eq + 1..]);
            return true;
        }
        pos = if amp < 0 { query.len } else { end + 1 };
    }
    return false;
}

// Parse OpenAI multipart/form-data body to extract field `model` or `file` (filename + raw content).
fn parse_multipart_field(ct: const u8[:], body: const u8[:], want_name: const u8[:],
                         filename_out: u8[>..]&, val_out: u8[>..]&) -> bool {
    filename_out.clear(); val_out.clear();
    let bidx = kboot_http::find_fold(ct, "boundary=");
    if bidx < 0 { return false; }
    var boundary = trim(ct[bidx + 9..]);
    let semi = find(boundary, ";");
    if semi >= 0 { boundary = trim(boundary[..semi]); }
    if boundary.len >= 2 && boundary[0] == '"' && boundary[boundary.len - 1] == '"' {
        boundary = boundary[1..boundary.len - 1];
    }
    if boundary.len == 0 { return false; }
    let sep = str("--", boundary);
    var pos = find(body, sep[..]);
    if pos < 0 { return false; }
    while pos >= 0 && pos < body.len {
        pos += sep.len;
        if pos + 2 <= body.len && body[pos] == '-' && body[pos + 1] == '-' { break; }
        if pos + 2 <= body.len && body[pos] == '\r' && body[pos + 1] == '\n' { pos += 2; }
        let next_sep = find(body[pos..], sep[..]);
        let part_end = if next_sep < 0 { body.len } else { pos + next_sep };
        let part = body[pos..part_end];
        let hdr_end = find(part, "\r\n\r\n");
        if hdr_end > 0 {
            let hdrs = part[..hdr_end];
            var pval = part[hdr_end + 4..];
            if pval.len >= 2 && pval[pval.len - 2] == '\r' && pval[pval.len - 1] == '\n' {
                pval = pval[..pval.len - 2];
            }
            let needle = str("name=\"", want_name, "\"");
            if find(hdrs, needle[..]) >= 0 {
                let fn_idx = find(hdrs, "filename=\"");
                if fn_idx >= 0 {
                    let rest_fn = hdrs[fn_idx + 10..];
                    let fn_end = find(rest_fn, "\"");
                    if fn_end > 0 { filename_out.append(rest_fn[..fn_end]); }
                }
                val_out.append(pval);
                return true;
            }
        }
        if next_sep < 0 { break; }
        pos = part_end;
    }
    return false;
}

// Strip client-supplied internal routing/PD/priority keys from a top-level JSON object so clients
// can never spoof kv_transfer_params / bootstrap_* / priority, and Prefill bodies never emit duplicate keys.
fn strip_top_level_json_keys(orig_body: const u8[:], drop_prefill_keys: bool, out: u8[>..]&) -> bool {
    out.clear();
    var i: i64 = 0;
    let n = orig_body.len;
    while i < n && (orig_body[i] == ' ' || orig_body[i] == '\t' || orig_body[i] == '\r' || orig_body[i] == '\n') { i += 1; }
    if i >= n || orig_body[i] != '{' {
        out.append(orig_body);
        return false;
    }
    i += 1;
    out.push('{');
    var emitted: i64 = 0;
    while i < n {
        while i < n && (orig_body[i] == ' ' || orig_body[i] == '\t' || orig_body[i] == '\r' || orig_body[i] == '\n' || orig_body[i] == ',') { i += 1; }
        if i >= n || orig_body[i] == '}' { break; }
        if orig_body[i] != '"' {
            out.clear(); out.append(orig_body); return false;
        }
        let ks_q = i;
        let ks = i + 1;
        i += 1;
        var esc = false;
        while i < n {
            let c = orig_body[i];
            if esc { esc = false; }
            else if c == '\\' { esc = true; }
            else if c == '"' { break; }
            i += 1;
        }
        if i >= n { out.clear(); out.append(orig_body); return false; }
        let ke = i;
        let key = orig_body[ks..ke];
        i += 1;
        while i < n && (orig_body[i] == ' ' || orig_body[i] == '\t' || orig_body[i] == '\r' || orig_body[i] == '\n') { i += 1; }
        if i >= n || orig_body[i] != ':' { out.clear(); out.append(orig_body); return false; }
        i += 1;
        while i < n && (orig_body[i] == ' ' || orig_body[i] == '\t' || orig_body[i] == '\r' || orig_body[i] == '\n') { i += 1; }
        if i >= n { out.clear(); out.append(orig_body); return false; }
        // Scan JSON value end
        var depth: i32 = 0;
        var in_s = false;
        var vesc = false;
        let vc0 = orig_body[i];
        if vc0 == '"' {
            in_s = true; i += 1;
            while i < n && in_s {
                let c = orig_body[i];
                if vesc { vesc = false; } else if c == '\\' { vesc = true; } else if c == '"' { in_s = false; }
                i += 1;
            }
        } else if vc0 == '{' || vc0 == '[' {
            depth = 1; i += 1;
            while i < n && depth > 0 {
                let c = orig_body[i];
                if in_s {
                    if vesc { vesc = false; } else if c == '\\' { vesc = true; } else if c == '"' { in_s = false; }
                } else {
                    if c == '"' { in_s = true; }
                    else if c == '{' || c == '[' { depth += 1; }
                    else if c == '}' || c == ']' { depth -= 1; }
                }
                i += 1;
            }
        } else {
            while i < n && orig_body[i] != ',' && orig_body[i] != '}' && orig_body[i] != ' ' && orig_body[i] != '\t' && orig_body[i] != '\r' && orig_body[i] != '\n' {
                i += 1;
            }
        }
        let ve = i;
        var drop = key == "kv_transfer_params" || key == "bootstrap_host" || key == "bootstrap_port" ||
                   key == "bootstrap_room" || key == "priority";
        if drop_prefill_keys && (key == "stream" || key == "max_tokens" || key == "max_completion_tokens" || key == "stream_options") {
            drop = true;
        }
        if !drop {
            if emitted > 0 { out.push(','); }
            out.append(orig_body[ks_q..ve]);
            emitted += 1;
        }
    }
    out.push('}');
    return true;
}

// Build a Prefill-stage JSON body from a chat/completions request (sets max_tokens=1, stream=false,
// and vLLM Nixl/Mooncake kv_transfer_params without duplicate keys).
fn build_prefill_body(orig_body: const u8[:], out: u8[>..]&) {
    var clean: u8[>..] = [];
    if !strip_top_level_json_keys(orig_body, true, clean) || clean.len < 2 || clean[clean.len - 1] != '}' {
        out.clear();
        out.append(orig_body);
        return;
    }
    out.clear();
    out.append(clean[..clean.len - 1]);
    if clean.len > 2 { out.push(','); }
    out.append("\"stream\":false,\"max_tokens\":1,\"kv_transfer_params\":{\"do_remote_decode\":true,\"do_remote_prefill\":false}}");
}

fn inject_json_tail(orig_obj: const u8[:], suffix_fields: const u8[:], out: u8[>..]&) -> bool {
    var end = orig_obj.len;
    while end > 0 && (orig_obj[end - 1] == ' ' || orig_obj[end - 1] == '\n' || orig_obj[end - 1] == '\r' || orig_obj[end - 1] == '\t') {
        end -= 1;
    }
    if end < 2 || orig_obj[0] != '{' || orig_obj[end - 1] != '}' { return false; }
    out.clear();
    out.append(orig_obj[..end - 1]);
    if end > 2 { out.push(','); }
    out.append(suffix_fields);
    out.push('}');
    return true;
}

struct SglangPrefillArgs {
    db_path:     u8[..511] = "",
    prefill_url: u8[..255] = "",
    eff_path:    u8[..255] = "",
    req_ct:      u8[..127] = "application/json",
    body_ptr:    u64       = 0,
    body_len:    i64       = 0,
}

thread_fn sglang_prefill_worker(a: SglangPrefillArgs) {
    var body: u8[>..] = [];
    if a.body_ptr != 0 {
        defer ffi::free(a.body_ptr);
        for i in a.body_len { body.push(ffi::load_u8(a.body_ptr + (i as u64))); }
    }
    let db, derr = kboot_orm::db_open_sqlite(a.db_path[..]);
    if kboot_ddd::is_err(derr) { return; }
    defer kboot_orm::db_close(db);
    var st = upstream_client::StreamStats { .. };
    var ct: u8[>..] = []; var rb: u8[>..] = [];
    let _ = upstream_client::proxy_stream_to_client(db, a.prefill_url[..], "POST", a.eff_path[..],
        a.req_ct[..], "X-KStack-PD-Stage: prefill\r\n", body[..], -1, "", 60000, false, st, ct, rb);
}

// Extract `"kv_transfer_params":{...}` or `"bootstrap_room":...` from prefill JSON response
// and inject it into the decode request body for real PD KV handoff (vLLM / SGLang).
fn build_decode_body(orig_body: const u8[:], prefill_resp: const u8[:], out: u8[>..]&) -> bool {
    if orig_body.len < 2 || orig_body[0] != '{' || prefill_resp.len < 2 { return false; }
    var kv_slice: u8[>..] = [];
    let kidx = find(prefill_resp, "\"kv_transfer_params\"");
    if kidx >= 0 {
        let col = find(prefill_resp[kidx + 20..], ":");
        if col >= 0 {
            var p = kidx + 20 + col + 1;
            while p < prefill_resp.len && (prefill_resp[p] == ' ' || prefill_resp[p] == '\t' || prefill_resp[p] == '\r' || prefill_resp[p] == '\n') { p += 1; }
            if p < prefill_resp.len && prefill_resp[p] == '{' {
                var depth: i64 = 0; var in_str = false; var esc = false; var q = p;
                while q < prefill_resp.len {
                    let c = prefill_resp[q];
                    if in_str {
                        if esc { esc = false; } else if c == '\\' { esc = true; } else if c == '"' { in_str = false; }
                    } else if c == '"' { in_str = true; }
                    else if c == '{' { depth += 1; }
                    else if c == '}' {
                        depth -= 1;
                        if depth == 0 { kv_slice.append(prefill_resp[p..q + 1]); break; }
                    }
                    q += 1;
                }
            }
        }
    }
    var room_val: u8[>..] = [];
    if kv_slice.len == 0 {
        let ridx = find(prefill_resp, "\"bootstrap_room\"");
        if ridx >= 0 {
            let col = find(prefill_resp[ridx + 16..], ":");
            if col >= 0 {
                var p = ridx + 16 + col + 1;
                while p < prefill_resp.len && (prefill_resp[p] == ' ' || prefill_resp[p] == '\t') { p += 1; }
                var q = p;
                while q < prefill_resp.len && prefill_resp[q] != ',' && prefill_resp[q] != '}' && prefill_resp[q] != ' ' { q += 1; }
                if q > p { room_val.append(prefill_resp[p..q]); }
            }
        }
    }
    if kv_slice.len == 0 && room_val.len == 0 { return false; }
    var end = orig_body.len;
    while end > 0 && (orig_body[end - 1] == ' ' || orig_body[end - 1] == '\n' || orig_body[end - 1] == '\r' || orig_body[end - 1] == '\t') {
        end -= 1;
    }
    if end <= 1 || orig_body[end - 1] != '}' { return false; }
    out.clear();
    out.append(orig_body[..end - 1]);
    if kv_slice.len > 0 {
        out.append(",\"kv_transfer_params\":");
        out.append(kv_slice[..]);
    } else {
        out.append(",\"bootstrap_room\":");
        out.append(room_val[..]);
    }
    out.push('}');
    return true;
}

fn infer_timeout_ms() -> i32 {
    var raw: u8[>..] = [];
    if env("KSTACK_INFER_TIMEOUT_MS", raw) {
        let v, ok = parse_int(raw[..], 10);
        if ok && v >= 5000 && v <= 900000 { return v as! i32; }
    }
    return 300000;
}

fn inference_open_access_enabled(db: const kboot_orm::Db&) -> bool {
    let q, qe = kboot_orm::db_prepare(db, "SELECT value_json FROM kstack_settings WHERE key='security_settings' LIMIT 1");
    if kboot_ddd::is_err(qe) { return false; }
    defer kboot_orm::sqlite_finalize(q);
    if kboot_orm::sqlite_step(q) != kboot_orm::SQLITE_ROW { return false; }
    var raw: u8[>..] = [];
    kboot_orm::stmt_text(q, 0, raw);
    var jn: json::Node[>..] = []; var ja: u8[>..] = [];
    let r, je = json::parse(raw[..], jn, ja);
    if je.len != 0 { return false; }
    return platform_store::jbool(r, "inference_open_access", false);
}

struct SseInferTask {
    client_sock: i64       = -1,
    db_path:     u8[..511] = "",
    method:      u8[..15]  = "POST",
    eff_model:   u8[..127] = "",
    eff_path:    u8[..127] = "",
    eff_prio:    u8[..31]  = "interactive",
    key_prefix:  u8[..31]  = "",
    aff_hdr:     u8[..127] = "",
    req_ct:      u8[..127] = "application/json",
    body_ptr:    u64       = 0,
    body_len:    i64       = 0,
}

fn write_raw_http_resp(sock: i64, status: i32, ct: const u8[:], extra_hdrs: const u8[:], body: const u8[:]) {
    if sock <= 0 { return; }
    var wire: u8[>..] = [];
    format(wire, "HTTP/1.1 ", status, " ", upstream_client::status_reason(status), "\r\n");
    format(wire, "Content-Type: ", if ct.len > 0 { ct } else { "application/json" }, "\r\n");
    format(wire, "Content-Length: ", body.len, "\r\nConnection: close\r\n");
    if extra_hdrs.len > 0 { wire.append(extra_hdrs); }
    wire.append("\r\n");
    if body.len > 0 { wire.append(body); }
    let _ = net::write_all(sock, wire[..]);
}

// Core inference dispatcher usable both inline and from detached SSE streaming threads.
fn forward_inference_core(db: const kboot_orm::Db&, db_path: const u8[:], method: const u8[:], req_ct_hdr: const u8[:],
                          aff_hdr: const u8[:], passthrough_hdrs: const u8[:], req_body: const u8[:], client_sock: i64,
                          eff_model: const u8[:], eff_path: const u8[:], eff_prio: const u8[:],
                          key_prefix: const u8[:], want_sse: bool,
                          detached_mode: bool, resp: kboot_http::Response&) {
    if eff_model.len == 0 {
        let msg = "{\"error\":{\"message\":\"model is required\",\"type\":\"invalid_request_error\",\"code\":\"MODEL_REQUIRED\"}}";
        if detached_mode { write_raw_http_resp(client_sock, 400, "application/json", "", msg); }
        else { kboot_http::resp_json(resp, 400, msg); }
        return;
    }

    // 1. Real Wake-On-Request (returns 404 if model unknown, 503 if stopped/wake-timeout, 200 when ready)
    var wake_url: u8[>..] = [];
    let wake_sc = serving_ops::ensure_awake_for_request(db, eff_model, wake_url);
    if wake_sc == 404 {
        var req_id: u8[>..] = []; var trc: u8[>..] = [];
        platform_store::record_request(db, eff_model, eff_path, eff_prio, key_prefix, 404, 0, 0, 1, 0, 0, "model_not_found", req_id, trc);
        let msg = "{\"error\":{\"message\":\"model not found\",\"type\":\"invalid_request_error\",\"code\":\"MODEL_NOT_FOUND\"}}";
        if detached_mode { write_raw_http_resp(client_sock, 404, "application/json", "", msg); }
        else { kboot_http::resp_json(resp, 404, msg); }
        return;
    }
    if wake_sc != 200 {
        var req_id: u8[>..] = []; var trc: u8[>..] = [];
        platform_store::record_request(db, eff_model, eff_path, eff_prio, key_prefix, 503, 0, 0, 1, 0, 0, "stopped_or_wake_timeout", req_id, trc);
        let msg = "{\"error\":{\"message\":\"deployment is stopped, retiring, or timed out waking\",\"type\":\"service_unavailable\",\"code\":\"MODEL_UNAVAILABLE\"}}";
        if detached_mode { write_raw_http_resp(client_sock, 503, "application/json", "Retry-After: 2\r\n", msg); }
        else { kboot_http::resp_set_header(resp, "Retry-After", "2"); kboot_http::resp_json(resp, 503, msg); }
        return;
    }

    // 2. Resolve healthy replica route (prefix/KV affinity, live in-flight load, PD disaggregation)
    var route = serving_ops::ReplicaRoute { .. };
    let _ = serving_ops::resolve_replica_route(db, eff_model, aff_hdr, req_body, route);

    // Auxiliary tokenize/detokenize gate
    if (eff_path == "/tokenize" || eff_path == "/detokenize") && !route.tokenize_enabled {
        let msg = "{\"error\":{\"message\":\"tokenize endpoint disabled for this deployment\",\"type\":\"not_found_error\",\"code\":\"TOKENIZE_DISABLED\"}}";
        if detached_mode { write_raw_http_resp(client_sock, 404, "application/json", "", msg); }
        else { kboot_http::resp_json(resp, 404, msg); }
        return;
    }

    if route.cand_count == 0 && wake_url.len == 0 {
        var req_id: u8[>..] = []; var trc: u8[>..] = [];
        platform_store::record_request(db, eff_model, eff_path, eff_prio, key_prefix, 503, 0, 0, 1, 0, 0, "no_healthy_instance", req_id, trc);
        let msg = "{\"error\":{\"message\":\"no healthy inference backend available for model\",\"type\":\"service_unavailable\",\"code\":\"NO_HEALTHY_INSTANCE\"}}";
        if detached_mode { write_raw_http_resp(client_sock, 503, "application/json", "", msg); }
        else { kboot_http::resp_json(resp, 503, msg); }
        return;
    }

    let eff_req_ct = if req_ct_hdr.len > 0 { req_ct_hdr } else { "application/json" };

    // Strip client-spoofed PD / priority keys before forwarding to upstream engines.
    var sanitized_body: u8[>..] = [];
    let is_json_req = req_body.len >= 2 && req_body[0] == '{' && kboot_http::find_fold(eff_req_ct, "multipart/form-data") < 0;
    if is_json_req {
        let _ = strip_top_level_json_keys(req_body, false, sanitized_body);
    } else {
        sanitized_body.append(req_body);
    }
    let clean_body = sanitized_body[..];

    var extra_req_hdrs: u8[>..] = [];
    if passthrough_hdrs.len > 0 { extra_req_hdrs.append(passthrough_hdrs); }
    var extra_resp_hdrs: u8[>..] = [];
    var pd_prefill_used: u8[>..] = [];
    var decode_body_buf: u8[>..] = [];
    var has_decode_body = false;

    // 3. PD Disaggregation Stage 1 (Prefill) when separate prefill + decode replicas are configured
    if route.prefill_url.len > 0 && route.decode_url.len > 0 && method == "POST" {
        if route.pd_mode[..] == "sglang" && is_json_req && db_path.len > 0 {
            // SGLang concurrent bootstrap-room PD: spawn Prefill concurrently while Decode connects!
            var pu = pull_store::ParsedUrl { .. };
            let _ = pull_store::parse_url(route.prefill_url[..], pu);
            let b_host = if pu.host.len > 0 { pu.host[..] } else { "127.0.0.1" };
            let b_port: i32 = 8998;
            let room_id = (kboot_ddd::now_ms() & 2147483647) ^ 104729;
            var sgl_fields: u8[>..] = [];
            sgl_fields.append("\"bootstrap_host\":"); json::format_string(sgl_fields, b_host);
            format(sgl_fields, ",\"bootstrap_port\":", b_port, ",\"bootstrap_room\":", room_id);
            var pre_body: u8[>..] = [];
            var pre_base: u8[>..] = [];
            let _ = strip_top_level_json_keys(clean_body, true, pre_base);
            let _ = inject_json_tail(pre_base[..], str("\"stream\":false,\"max_tokens\":1,", sgl_fields[..])[..], pre_body);
            has_decode_body = inject_json_tail(clean_body, sgl_fields[..], decode_body_buf);
            let bp = ffi::alloc(if pre_body.len > 0 { pre_body.len } else { 1 });
            if bp != 0 {
                for bi in pre_body.len { ffi::store_u8(bp + (bi as u64), pre_body[bi]); }
                let _ = thread_spawn(sglang_prefill_worker, SglangPrefillArgs {
                    db_path: kboot_ddd::clip(db_path, 511),
                    prefill_url: kboot_ddd::clip(route.prefill_url[..], 255),
                    eff_path: kboot_ddd::clip(eff_path, 255),
                    req_ct: kboot_ddd::clip(eff_req_ct, 127),
                    body_ptr: bp,
                    body_len: pre_body.len,
                });
            }
            pd_prefill_used.append(route.prefill_uuid[..]);
            format(extra_req_hdrs, "X-KStack-PD-Stage: decode\r\nX-KStack-PD-Prefill-Instance: ", route.prefill_uuid[..], "\r\n");
            format(extra_resp_hdrs, "X-KStack-PD-Prefill: ", route.prefill_uuid[..], "\r\n");
        } else {
            serving_ops::instance_inflight_inc(db, route.prefill_uuid[..]);
            defer serving_ops::instance_inflight_dec(db, route.prefill_uuid[..]);
            var pre_body: u8[>..] = [];
            build_prefill_body(clean_body, pre_body);
            var pre_stats = upstream_client::StreamStats { .. };
            var pre_ct: u8[>..] = []; var pre_resp: u8[>..] = [];
            let pre_sc = upstream_client::proxy_stream_to_client(db, route.prefill_url[..], "POST", eff_path,
                eff_req_ct, "X-KStack-PD-Stage: prefill\r\n", pre_body[..], -1, "", 30000, false,
                pre_stats, pre_ct, pre_resp);
            if pre_sc >= 400 && pre_sc < 500 {
                var req_id: u8[>..] = []; var trc: u8[>..] = [];
                platform_store::record_request(db, eff_model, eff_path, eff_prio, key_prefix, pre_sc, pre_stats.e2e_ms, 0, pre_stats.e2e_ms, 0, 0, "pd_prefill_client_error", req_id, trc);
                let emsg = if pre_resp.len > 0 { pre_resp[..] } else { "{\"error\":{\"message\":\"PD prefill rejected request\",\"type\":\"invalid_request_error\"}}" };
                if detached_mode { write_raw_http_resp(client_sock, pre_sc, if pre_ct.len > 0 { pre_ct[..] } else { "application/json" }, "", emsg); }
                else { kboot_http::resp_json(resp, pre_sc, emsg); }
                return;
            }
            if pre_sc <= 0 || pre_sc >= 500 {
                var req_id: u8[>..] = []; var trc: u8[>..] = [];
                platform_store::record_request(db, eff_model, eff_path, eff_prio, key_prefix, 502, pre_stats.e2e_ms, 0, pre_stats.e2e_ms, 0, 0, "pd_prefill_error", req_id, trc);
                let msg = "{\"error\":{\"message\":\"PD prefill stage failed\",\"type\":\"upstream_error\",\"code\":\"PD_PREFILL_ERROR\"}}";
                if detached_mode { write_raw_http_resp(client_sock, 502, "application/json", "", msg); }
                else { kboot_http::resp_json(resp, 502, msg); }
                return;
            }
            has_decode_body = build_decode_body(clean_body, pre_resp[..], decode_body_buf);
            pd_prefill_used.append(route.prefill_uuid[..]);
            format(extra_req_hdrs, "X-KStack-PD-Stage: decode\r\nX-KStack-PD-Prefill-Instance: ", route.prefill_uuid[..], "\r\n");
            format(extra_resp_hdrs, "X-KStack-PD-Prefill: ", route.prefill_uuid[..], "\r\n");
        }
    }

    let eff_send_body = if has_decode_body { decode_body_buf[..] } else { clean_body };
    let tmo_ms = infer_timeout_ms();

    // 4. Replica-level dispatch with pre-send automatic failover (never blindly retries non-idempotent POST after send!)
    let attempts = if route.cand_count > 0 { route.cand_count } else { 1 };
    var stats = upstream_client::StreamStats { .. };
    var resp_ct: u8[>..] = [];
    var resp_body: u8[>..] = [];
    var chosen_inst: u8[>..] = [];
    var final_sc: i32 = -1;

    for a in (attempts as i64) {
        let ep_url = if route.cand_count > 0 { route.cand_urls[a][..] } else { wake_url[..] };
        let inst_u = if route.cand_count > 0 { route.cand_uuids[a][..] } else { "primary" };
        if ep_url.len == 0 { continue; }

        var r_hdrs: u8[>..] = [];
        format(r_hdrs, "X-KStack-Routing: ", route.policy[..], "\r\nX-KStack-Instance: ", inst_u, "\r\n");
        if extra_resp_hdrs.len > 0 { r_hdrs.append(extra_resp_hdrs[..]); }

        serving_ops::instance_inflight_inc(db, inst_u);
        let sc = upstream_client::proxy_stream_to_client(db, ep_url, method, eff_path,
            eff_req_ct, extra_req_hdrs[..], eff_send_body, client_sock, r_hdrs[..], tmo_ms, want_sse,
            stats, resp_ct, resp_body);
        serving_ops::instance_inflight_dec(db, inst_u);

        chosen_inst.clear(); chosen_inst.append(inst_u);
        final_sc = sc;
        if sc > 0 || stats.client_streamed {
            break;
        }
        // Only mark unhealthy & failover on pre-send connect/TLS failure (-2), OR safe GET read errors.
        if sc == -2 {
            serving_ops::instance_mark_health(db, inst_u, "unhealthy");
        } else if method != "GET" {
            break;
        }
    }

    var req_id: u8[>..] = []; var trc: u8[>..] = [];
    if final_sc <= 0 && !stats.client_streamed {
        platform_store::record_request(db, eff_model, eff_path, eff_prio, key_prefix, 502, stats.e2e_ms, 0, stats.e2e_ms, 0, 0, "upstream_error", req_id, trc);
        platform_store::append_log(db, "error", "v1_gateway", "upstream", eff_model, str("upstream unreachable for ", eff_model)[..]);
        let msg = "{\"error\":{\"message\":\"upstream inference engine unreachable or blocked by outbound policy\",\"type\":\"upstream_error\",\"code\":\"UPSTREAM_UNREACHABLE\"}}";
        if detached_mode { write_raw_http_resp(client_sock, 502, "application/json", "", msg); }
        else { kboot_http::resp_json(resp, 502, msg); }
        return;
    }

    let outcome: const u8[:] = if final_sc >= 200 && final_sc < 300 { "ok" } else { "upstream_http_error" };
    platform_store::record_request(db, eff_model, eff_path, eff_prio, key_prefix,
        final_sc, stats.ttft_ms, stats.tpot_ms, stats.e2e_ms,
        stats.prompt_tokens, stats.completion_tokens, outcome, req_id, trc);
    platform_store::append_log(db, "info", "v1_gateway", "upstream", chosen_inst[..],
        str(eff_path, " status=", final_sc, " ttft=", stats.ttft_ms, "ms tpot=", stats.tpot_ms, "ms e2e=", stats.e2e_ms,
            "ms inst=", chosen_inst[..], " tokens=", stats.prompt_tokens + stats.completion_tokens)[..]);

    if stats.client_streamed {
        if !detached_mode {
            resp.streamed = true;
            resp.handled = true;
        }
        return;
    }

    if detached_mode {
        var eh: u8[>..] = [];
        format(eh, "X-KStack-Routing: ", route.policy[..], "\r\nX-KStack-Instance: ", chosen_inst[..], "\r\nX-Request-Id: ", req_id[..], "\r\n");
        if pd_prefill_used.len > 0 { format(eh, "X-KStack-PD-Prefill: ", pd_prefill_used[..], "\r\n"); }
        let ct = if resp_ct.len > 0 { resp_ct[..] } else { "application/json" };
        let b = if resp_body.len > 0 { resp_body[..] } else { "{}" };
        write_raw_http_resp(client_sock, final_sc, ct, eh[..], b);
        return;
    }

    kboot_http::resp_set_header(resp, "X-KStack-Routing", route.policy[..]);
    kboot_http::resp_set_header(resp, "X-KStack-Instance", chosen_inst[..]);
    if pd_prefill_used.len > 0 {
        kboot_http::resp_set_header(resp, "X-KStack-PD-Prefill", pd_prefill_used[..]);
    }
    kboot_http::resp_set_header(resp, "X-Request-Id", req_id[..]);
    if resp_ct.len > 0 && kboot_http::find_fold(resp_ct[..], "application/json") < 0 {
        kboot_http::resp_bytes(resp, final_sc, resp_ct[..], resp_body[..]);
    } else {
        kboot_http::resp_json(resp, final_sc, if resp_body.len > 0 { resp_body[..] } else { "{}" });
    }
}

// Heap-allocated shared SSE worker pool (0 TLS globals; safe across all threads).
// Layout: [0]=mutex(u64), [8]=head(i64), [16]=tail(i64), [24]=cnt(i64),
//         [32]=workers(i64), [40]=busy(i64), [64 + slot*8]=task_blob_ptr(u64) (128 slots).
fn sse_blob_put_str(p: u64, off: i64&, s: const u8[:]) {
    ffi::store_i64(p + (off as u64), s.len);
    off += 8;
    for i in s.len { ffi::store_u8(p + ((off + i) as u64), s[i]); }
    off += s.len;
}

fn sse_blob_get_str(p: u64, off: i64&, out: u8[>..]&) {
    out.clear();
    let n = ffi::load_i64(p + (off as u64));
    off += 8;
    for i in n { out.push(ffi::load_u8(p + ((off + i) as u64))); }
    off += n;
}

fn sse_pack_task(client_sock: i64, db_path: const u8[:], method: const u8[:], eff_model: const u8[:],
                 eff_path: const u8[:], eff_prio: const u8[:], key_prefix: const u8[:],
                 aff_hdr: const u8[:], passthrough_hdrs: const u8[:], req_ct: const u8[:], body: const u8[:]) -> u64 {
    let total = 8 + (10 * 8) + db_path.len + method.len + eff_model.len + eff_path.len +
                eff_prio.len + key_prefix.len + aff_hdr.len + passthrough_hdrs.len + req_ct.len + body.len;
    let p = ffi::alloc(total);
    if p == 0 { return 0; }
    ffi::store_i64(p, client_sock);
    var off: i64 = 8;
    sse_blob_put_str(p, off, db_path);
    sse_blob_put_str(p, off, method);
    sse_blob_put_str(p, off, eff_model);
    sse_blob_put_str(p, off, eff_path);
    sse_blob_put_str(p, off, eff_prio);
    sse_blob_put_str(p, off, key_prefix);
    sse_blob_put_str(p, off, aff_hdr);
    sse_blob_put_str(p, off, passthrough_hdrs);
    sse_blob_put_str(p, off, req_ct);
    sse_blob_put_str(p, off, body);
    return p;
}

fn run_one_sse_blob(blob: u64) {
    defer ffi::free(blob);
    let client_sock = ffi::load_i64(blob);
    defer net::close(client_sock);
    var off: i64 = 8;
    var db_path: u8[>..] = []; var method: u8[>..] = []; var eff_model: u8[>..] = [];
    var eff_path: u8[>..] = []; var eff_prio: u8[>..] = []; var key_prefix: u8[>..] = [];
    var aff_hdr: u8[>..] = []; var pt_hdrs: u8[>..] = []; var req_ct: u8[>..] = []; var body: u8[>..] = [];
    sse_blob_get_str(blob, off, db_path);
    sse_blob_get_str(blob, off, method);
    sse_blob_get_str(blob, off, eff_model);
    sse_blob_get_str(blob, off, eff_path);
    sse_blob_get_str(blob, off, eff_prio);
    sse_blob_get_str(blob, off, key_prefix);
    sse_blob_get_str(blob, off, aff_hdr);
    sse_blob_get_str(blob, off, pt_hdrs);
    sse_blob_get_str(blob, off, req_ct);
    sse_blob_get_str(blob, off, body);
    let db, derr = kboot_orm::db_open_sqlite(db_path[..]);
    if kboot_ddd::is_err(derr) {
        write_raw_http_resp(client_sock, 503, "application/json", "", "{\"error\":{\"message\":\"database unavailable\"}}");
        return;
    }
    defer kboot_orm::db_close(db);
    let _ = kboot_orm::db_exec(db, "PRAGMA busy_timeout=5000;");
    var dummy = kboot_http::Response { .. };
    forward_inference_core(db, db_path[..], method[..], req_ct[..], aff_hdr[..], pt_hdrs[..], body[..], client_sock,
        eff_model[..], eff_path[..], eff_prio[..], key_prefix[..], true, true, dummy);
}

thread_fn sse_pool_worker(pool_ptr: u64) {
    let mu = ffi::load_u64(pool_ptr);
    while !is_cancelled() && ffi::atomic_load_i64(pool_ptr + 48) == 0 {
        var blob: u64 = 0;
        ffi::mutex_lock(mu);
        let cnt = ffi::load_i64(pool_ptr + 24);
        if cnt > 0 {
            let head = ffi::load_i64(pool_ptr + 8);
            blob = ffi::load_u64(pool_ptr + 64 + ((head * 8) as u64));
            ffi::store_u64(pool_ptr + 64 + ((head * 8) as u64), 0);
            ffi::store_i64(pool_ptr + 8, (head + 1) % 128);
            ffi::store_i64(pool_ptr + 24, cnt - 1);
            ffi::store_i64(pool_ptr + 40, ffi::load_i64(pool_ptr + 40) + 1);
        }
        ffi::mutex_unlock(mu);
        if blob != 0 {
            run_one_sse_blob(blob);
            ffi::mutex_lock(mu);
            let b = ffi::load_i64(pool_ptr + 40);
            if b > 0 { ffi::store_i64(pool_ptr + 40, b - 1); }
            ffi::mutex_unlock(mu);
        } else {
            sleep_ms(2);
        }
    }
}

fn create_sse_pool() -> u64 {
    let p = ffi::alloc(64 + 128 * 8);
    if p == 0 { return 0; }
    for i in (64 + 128 * 8) { ffi::store_u8(p + (i as u64), 0); }
    let mu = ffi::mutex_new();
    ffi::store_u64(p, mu);
    // Fixed pre-spawned SSE worker pool (default 16; zero runtime thread spawns -> flat O(1) RSS).
    var n_workers: i64 = 16;
    var raw_w: u8[>..] = [];
    if env("KSTACK_SSE_WORKERS", raw_w) {
        let v, ok = parse_int(raw_w[..], 10);
        if ok && v >= 2 && v <= 64 { n_workers = v; }
    }
    ffi::store_i64(p + 32, n_workers);
    ffi::atomic_store_i64(p + 48, 0);
    for _ in n_workers {
        let _ = thread_spawn(sse_pool_worker, p);
    }
    return p;
}

fn shutdown_sse_pool(pool_ptr: u64) {
    if pool_ptr == 0 { return; }
    ffi::atomic_store_i64(pool_ptr + 48, 1);
    let mu = ffi::load_u64(pool_ptr);
    ffi::mutex_lock(mu);
    var cnt = ffi::load_i64(pool_ptr + 24);
    var head = ffi::load_i64(pool_ptr + 8);
    while cnt > 0 {
        let blob = ffi::load_u64(pool_ptr + 64 + ((head * 8) as u64));
        ffi::store_u64(pool_ptr + 64 + ((head * 8) as u64), 0);
        if blob != 0 {
            let cs = ffi::load_i64(blob);
            if cs > 0 { net::close(cs); }
            ffi::free(blob);
        }
        head = (head + 1) % 128;
        cnt -= 1;
    }
    ffi::store_i64(pool_ptr + 8, head);
    ffi::store_i64(pool_ptr + 24, 0);
    ffi::mutex_unlock(mu);
}

fn enqueue_sse_blob(pool_ptr: u64, blob: u64) -> bool {
    if pool_ptr == 0 || blob == 0 { return false; }
    let mu = ffi::load_u64(pool_ptr);
    ffi::mutex_lock(mu);
    let cnt = ffi::load_i64(pool_ptr + 24);
    if cnt >= 128 {
        ffi::mutex_unlock(mu);
        return false;
    }
    let tail = ffi::load_i64(pool_ptr + 16);
    ffi::store_u64(pool_ptr + 64 + ((tail * 8) as u64), blob);
    ffi::store_i64(pool_ptr + 16, (tail + 1) % 128);
    ffi::store_i64(pool_ptr + 24, cnt + 1);
    ffi::mutex_unlock(mu);
    return true;
}

fn collect_passthrough_headers(req: const kboot_http::Request&, out: u8[>..]&) {
    out.clear();
    let av = trim(kboot_http::req_header(req, "anthropic-version"));
    if av.len > 0 && find(av, "\r") < 0 && find(av, "\n") < 0 {
        format(out, "anthropic-version: ", av, "\r\n");
    }
    let ob = trim(kboot_http::req_header(req, "OpenAI-Beta"));
    if ob.len > 0 && find(ob, "\r") < 0 && find(ob, "\n") < 0 {
        format(out, "OpenAI-Beta: ", ob, "\r\n");
    }
    let ce = trim(kboot_http::req_header(req, "Content-Encoding"));
    if ce.len > 0 && find(ce, "\r") < 0 && find(ce, "\n") < 0 {
        format(out, "Content-Encoding: ", ce, "\r\n");
    }
}

// Dispatch an inference request: detaches streaming SSE sockets onto the shared persistent SSE worker pool so
// concurrent streams NEVER block the HTTP reactor AND RSS stays strictly O(1)!
fn forward_inference_ex(db: const kboot_orm::Db&, db_path: const u8[:], sse_pool: u64,
                        req: const kboot_http::Request&, resp: kboot_http::Response&,
                        eff_model: const u8[:], eff_path: const u8[:], eff_prio: const u8[:],
                        key_prefix: const u8[:], want_sse: bool) {
    var aff_hdr = trim(kboot_http::req_header(req, "X-KStack-Affinity-Key"));
    if aff_hdr.len == 0 { aff_hdr = trim(kboot_http::req_header(req, "X-GPUWorks-Affinity-Key")); }
    let req_ct_hdr = kboot_http::req_header(req, "Content-Type");
    var pt_hdrs: u8[>..] = [];
    collect_passthrough_headers(req, pt_hdrs);
    var full_path: u8[>..] = [];
    full_path.append(eff_path);
    if req.query.len > 0 && find(eff_path, "?") < 0 {
        // Strip gateway routing param `model=` from query string while forwarding all other upstream query params.
        var fwd_q: u8[>..] = [];
        var qp: i64 = 0;
        let qraw = req.query[..];
        while qp < qraw.len {
            let amp = find(qraw[qp..], "&");
            let qe = if amp < 0 { qraw.len } else { qp + amp };
            let seg = qraw[qp..qe];
            if seg.len > 0 && !starts_with(seg, "model=") {
                if fwd_q.len > 0 { fwd_q.push('&'); }
                fwd_q.append(seg);
            }
            qp = if amp < 0 { qraw.len } else { qe + 1 };
        }
        if fwd_q.len > 0 { format(full_path, "?", fwd_q[..]); }
    }
    if want_sse && sse_pool != 0 && req.sock > 0 && db_path.len > 0 && req.body.len <= 16777216 && http_runtime::mark_detached(req.sock) {
        let blob = sse_pack_task(req.sock, db_path, req.method[..], eff_model, full_path[..], eff_prio,
                                 key_prefix, aff_hdr, pt_hdrs[..], req_ct_hdr, req.body[..]);
        if blob == 0 {
            let _ = http_runtime::take_detached(req.sock);
            kboot_http::resp_json(resp, 503, "{\"error\":{\"message\":\"out of memory\"}}");
            return;
        }
        if !enqueue_sse_blob(sse_pool, blob) {
            ffi::free(blob);
            let _ = http_runtime::take_detached(req.sock);
            kboot_http::resp_json(resp, 503, "{\"error\":{\"message\":\"streaming worker queue full\"}}");
            return;
        }
        resp.streamed = true;
        resp.handled = true;
        return;
    }
    forward_inference_core(db, db_path, req.method[..], req_ct_hdr, aff_hdr, pt_hdrs[..], req.body[..], req.sock,
        eff_model, full_path[..], eff_prio, key_prefix, want_sse, false, resp);
}

fn forward_inference(db: const kboot_orm::Db&, req: const kboot_http::Request&, resp: kboot_http::Response&,
                     eff_model: const u8[:], eff_path: const u8[:], eff_prio: const u8[:],
                     key_prefix: const u8[:], want_sse: bool) {
    forward_inference_ex(db, "", 0, req, resp, eff_model, eff_path, eff_prio, key_prefix, want_sse);
}

struct RealtimeProxyArgs {
    client_sock: i64       = -1,
    up_host:     u8[..127] = "",
    up_port:     i32       = 80,
    use_tls:     bool      = false,
    up_path:     u8[..255] = "/v1/realtime",
    active_ptr:  u64       = 0,
}

var g_rt_active_mem: u64 = 0;

fn rt_active_ptr() -> u64 {
    if g_rt_active_mem == 0 {
        let p = ffi::alloc(8);
        if p != 0 { ffi::atomic_store_i64(p, 0); g_rt_active_mem = p; }
    }
    return g_rt_active_mem;
}

fn proxy_realtime_ws(db: const kboot_orm::Db&, req: const kboot_http::Request&,
                     query: const u8[:], model: const u8[:], resp: kboot_http::Response&) {
    if model.len == 0 {
        kboot_http::resp_json(resp, 400, "{\"error\":{\"message\":\"model query parameter is required\",\"type\":\"invalid_request_error\"}}");
        return;
    }
    let ap = rt_active_ptr();
    if ap != 0 && ffi::atomic_load_i64(ap) >= 64 {
        kboot_http::resp_json(resp, 503, "{\"error\":{\"message\":\"too many active realtime websocket sessions\",\"type\":\"service_unavailable\"}}");
        return;
    }
    var up_url: u8[>..] = [];
    let wake_sc = serving_ops::ensure_awake_for_request(db, model, up_url);
    if wake_sc != 200 || up_url.len == 0 {
        let err_sc: i32 = if wake_sc == 404 { 404 } else { 503 };
        kboot_http::resp_json(resp, err_sc, "{\"error\":{\"message\":\"realtime backend unavailable or model not found\",\"type\":\"service_unavailable\"}}");
        return;
    }
    var pu = pull_store::ParsedUrl { .. };
    if !pull_store::parse_url(up_url[..], pu) {
        kboot_http::resp_json(resp, 502, "{\"error\":{\"message\":\"invalid upstream realtime url\"}}");
        return;
    }
    if !upstream_client::allow_private(db) && upstream_url::is_private_host(pu.host[..]) {
        kboot_http::resp_json(resp, 403, "{\"error\":{\"message\":\"outbound private upstream blocked by policy\"}}");
        return;
    }
    if !http_runtime::mark_detached(req.sock) {
        kboot_http::resp_json(resp, 503, "{\"error\":{\"message\":\"too many active streaming connections\"}}");
        return;
    }
    if !ws_frame::upgrade_server(req, resp) {
        let _ = http_runtime::take_detached(req.sock);
        kboot_http::resp_json(resp, 400, "{\"error\":{\"message\":\"websocket upgrade headers required\"}}");
        return;
    }
    var up_path: u8[>..] = [];
    up_path.append("/v1/realtime");
    if query.len > 0 { format(up_path, "?", query); }
    if ap != 0 { let _ = ffi::atomic_add_i64(ap, 1); }
    let _ = thread_spawn(realtime_proxy_worker, RealtimeProxyArgs {
        client_sock: req.sock,
        up_host: kboot_ddd::clip(pu.host[..], 127),
        up_port: pu.port,
        use_tls: pu.https,
        up_path: kboot_ddd::clip(up_path[..], 255),
        active_ptr: ap,
    });
}

fn handle_videos(db: const kboot_orm::Db&, req: const kboot_http::Request&,
                 path: const u8[:], method: const u8[:], model: const u8[:],
                 has_json: bool, root: json::Node?, req_ct: const u8[:],
                 eff_prio: const u8[:], key_prefix: const u8[:], resp: kboot_http::Response&) -> bool {
    if path == "/v1/videos" && method == "GET" {
        var out: u8[>..] = [];
        out.append("{\"object\":\"list\",\"data\":");
        let _ = platform_store::query_rows(db, "SELECT id,'video' AS object,deployment_name AS model,prompt,status,created_ms FROM kstack_videos ORDER BY created_ms DESC LIMIT 50", out);
        out.push('}');
        kboot_http::resp_json(resp, 200, out[..]);
        return true;
    }
    if path == "/v1/videos" && method == "POST" {
        if model.len == 0 {
            kboot_http::resp_json(resp, 400, "{\"error\":{\"message\":\"model is required\",\"type\":\"invalid_request_error\"}}");
            return true;
        }
        var up_url: u8[>..] = [];
        let wake_sc = serving_ops::ensure_awake_for_request(db, model, up_url);
        if wake_sc != 200 || up_url.len == 0 {
            let err_sc: i32 = if wake_sc == 404 { 404 } else { 503 };
            kboot_http::resp_json(resp, err_sc, "{\"error\":{\"message\":\"video backend unavailable or model not found\",\"type\":\"service_unavailable\"}}");
            return true;
        }
        var prompt: u8[>..] = [];
        if has_json { platform_store::jstr(root, "prompt", "", prompt); }
        var stats = upstream_client::StreamStats { .. };
        var vct: u8[>..] = []; var vbody: u8[>..] = [];
        let sc = upstream_client::proxy_stream_to_client(db, up_url[..], "POST", path,
            if req_ct.len > 0 { req_ct } else { "application/json" }, "", req.body[..],
            -1, "", 60000, false, stats, vct, vbody);
        if sc <= 0 {
            kboot_http::resp_json(resp, 502, "{\"error\":{\"message\":\"upstream video engine unreachable\"}}");
            return true;
        }
        var vid: u8[>..] = [];
        if vbody.len > 0 && vbody[0] == '{' {
            var vn: json::Node[>..] = []; var va: u8[>..] = [];
            let vr, ve = json::parse(vbody[..], vn, va);
            if ve.len == 0 { platform_store::jstr(vr, "id", "", vid); }
        }
        if vid.len == 0 { let _ = platform_store::rand_id("vid", vid); }
        if sc >= 200 && sc < 300 {
            let st, err = kboot_orm::db_prepare(db, "INSERT OR REPLACE INTO kstack_videos(id,deployment_name,prompt,status,content_note,created_ms) VALUES(?,?,?,'completed',?,?)");
            if !kboot_ddd::is_err(err) {
                defer kboot_orm::sqlite_finalize(st);
                let _ = kboot_orm::sqlite_bind_text(st, 1, vid[..]);
                let _ = kboot_orm::sqlite_bind_text(st, 2, model);
                let _ = kboot_orm::sqlite_bind_text(st, 3, prompt[..]);
                let _ = kboot_orm::sqlite_bind_text(st, 4, vbody[..]);
                let _ = kboot_orm::sqlite_bind_int(st, 5, kboot_ddd::now_ms());
                let _ = kboot_orm::sqlite_step(st);
            }
        }
        var req_id: u8[>..] = []; var trc: u8[>..] = [];
        platform_store::record_request(db, model, path, eff_prio, key_prefix, sc, stats.ttft_ms, stats.tpot_ms, stats.e2e_ms, stats.prompt_tokens, stats.completion_tokens, if sc >= 200 && sc < 300 { "ok" } else { "upstream_error" }, req_id, trc);
        kboot_http::resp_json(resp, sc, if vbody.len > 0 { vbody[..] } else { "{}" });
        return true;
    }
    if starts_with(path, "/v1/videos/") && ends_with(path, "/content") && method == "GET" {
        let vid = path[11..path.len - 8];
        let st, err = kboot_orm::db_prepare(db, "SELECT deployment_name,content_note FROM kstack_videos WHERE id=?");
        if kboot_ddd::is_err(err) { kboot_http::resp_json(resp, 503, "{\"error\":{\"message\":\"db error\"}}"); return true; }
        defer kboot_orm::sqlite_finalize(st);
        if kboot_orm::sqlite_bind_text(st, 1, vid) != 0 || kboot_orm::sqlite_step(st) != kboot_orm::SQLITE_ROW {
            kboot_http::resp_json(resp, 404, "{\"error\":{\"message\":\"video not found\"}}");
            return true;
        }
        var vdep: u8[>..] = []; var vnote: u8[>..] = [];
        kboot_orm::stmt_text(st, 0, vdep);
        kboot_orm::stmt_text(st, 1, vnote);
        var up_url: u8[>..] = []; var des: u8[>..] = []; var slp: u8[>..] = []; var did: i64 = 0;
        if serving_ops::lookup_deployment_upstream(db, vdep[..], up_url, des, slp, did) && up_url.len > 0 {
            var stats = upstream_client::StreamStats { .. };
            var vct: u8[>..] = []; var vraw: u8[>..] = [];
            let sc = upstream_client::proxy_stream_to_client(db, up_url[..], "GET", path, "", "", "",
                req.sock, "", 30000, false, stats, vct, vraw);
            if stats.client_streamed { resp.streamed = true; resp.handled = true; return true; }
            if sc >= 200 && sc < 300 {
                kboot_http::resp_bytes(resp, sc, if vct.len > 0 { vct[..] } else { "application/octet-stream" }, vraw[..]);
                return true;
            }
        }
        kboot_http::resp_json(resp, 200, vnote[..]);
        return true;
    }
    if starts_with(path, "/v1/videos/") && method == "GET" {
        let vid = path[11..];
        var out: u8[>..] = [];
        let _ = platform_store::query_rows_t1(db, "SELECT id,'video' AS object,deployment_name AS model,prompt,status,created_ms FROM kstack_videos WHERE id=?", vid, out);
        if out[..] == "[]" {
            kboot_http::resp_json(resp, 404, "{\"error\":{\"message\":\"video not found\"}}");
        } else {
            kboot_http::resp_json(resp, 200, out[1..out.len - 1]);
        }
        return true;
    }
    if starts_with(path, "/v1/videos/") && method == "DELETE" {
        let vid = path[11..];
        let _ = platform_store::exec_t1(db, "DELETE FROM kstack_videos WHERE id=?", vid);
        var jout: u8[>..] = [];
        jout.append("{\"id\":"); json::format_string(jout, vid);
        jout.append(",\"object\":\"video\",\"deleted\":true}");
        kboot_http::resp_json(resp, 200, jout[..]);
        return true;
    }
    return false;
}

thread_fn realtime_proxy_worker(a: RealtimeProxyArgs) {
    defer {
        if a.active_ptr != 0 { let _ = ffi::atomic_add_i64(a.active_ptr, -1); }
        net::close(a.client_sock);
    };
    let _ = ws_frame::proxy_realtime_ex(a.client_sock, a.up_host[..], a.up_port, a.use_tls, a.up_path[..], "");
}

fn handle(sources: const model_reader::Source[:], sse_pool: u64, req: const kboot_http::Request&, resp: kboot_http::Response&) {
    let path = req.path[..];
    let method = req.method[..];
    if method == "GET" && path == "/v1/healthz" {
        kboot_http::resp_json(resp, 200, "{\"status\":\"ok\",\"engine\":\"kstack-pure-k\"}");
        return;
    }
    if method == "GET" && path == "/v1/openapi.json" {
        kboot_http::resp_json(resp, 200, """
            {"openapi":"3.0.3","info":{"title":"KStack Pure-K OpenAI-Compatible Gateway","version":"1.0.0"},
             "paths":{"/v1/healthz":{"get":{}},"/v1/models":{"get":{}},"/v1/chat/completions":{"post":{}},
                      "/v1/completions":{"post":{}},"/v1/embeddings":{"post":{}},"/v1/rerank":{"post":{}},
                      "/v1/tokenize":{"post":{}},"/v1/detokenize":{"post":{}},"/v1/audio/speech":{"post":{}},
                      "/v1/audio/transcriptions":{"post":{}},"/v1/audio/voices":{"get":{}},
                      "/v1/images/generations":{"post":{}},"/v1/images/edits":{"post":{}},
                      "/v1/videos":{"get":{},"post":{}},"/v1/files":{"get":{},"post":{}},
                      "/v1/batches":{"get":{},"post":{}},"/v1/systemone":{"post":{}},
                      "/v1/responses":{"post":{}},"/v1/messages":{"post":{}},
                      "/v1/mcp":{"post":{}},"/v1/agent/heartbeat":{"post":{}}}}
            """);
        return;
    }
    // Agent heartbeat / live GPU telemetry ingestion authenticated by per-node X-Agent-Token.
    if method == "POST" && path == "/v1/agent/heartbeat" {
        let tok = trim(kboot_http::req_header(req, "X-Agent-Token"));
        var an: json::Node[>..] = []; var aa: u8[>..] = [];
        let ar, ae = json::parse(if req.body.len > 0 { req.body[..] } else { "{}" }, an, aa);
        if tok.len < 8 || ae.len > 0 {
            kboot_http::resp_json(resp, 401, "{\"error\":{\"message\":\"invalid agent token\"}}");
            return;
        }
        let nid = platform_store::ji64(ar, "node_id", 0);
        for i in sources.len {
            var out: u8[>..] = [];
            let sc = parity_ops::agent_heartbeat(sources[i].writer, nid, tok, ar, out);
            if sc == 200 {
                kboot_http::resp_json(resp, 200, out[..]);
                return;
            }
        }
        kboot_http::resp_json(resp, 401, "{\"error\":{\"message\":\"unknown or invalid agent token\"}}");
        return;
    }

    var raw_key: u8[>..] = [];
    var prefix: u8[>..] = [];
    var src_idx: i64 = -1;
    var rec = api_key::KeyRecord { .. };
    var open_access = false;
    let has_bearer = api_key::parse_bearer(kboot_http::req_header(req, "Authorization"), raw_key);
    if !has_bearer {
        // Respect security_settings.inference_open_access when explicitly enabled by admin
        for i in sources.len {
            if inference_open_access_enabled(sources[i].db) {
                src_idx = i;
                open_access = true;
                rec.prefix = "open_access";
                rec.priority_class = "interactive";
                rec.priority_weight = 50;
                rec.restricted = false;
                break;
            }
        }
        if !open_access {
            kboot_http::resp_json(resp, 401, "{\"error\":{\"message\":\"missing or invalid bearer api key\",\"type\":\"authentication_error\"}}");
            return;
        }
    } else {
        if !api_key::extract_prefix(raw_key[..], prefix) {
            kboot_http::resp_json(resp, 401, "{\"error\":{\"message\":\"invalid api key format\",\"type\":\"authentication_error\"}}");
            return;
        }
        for i in sources.len {
            if lookup_key(sources[i].db, prefix[..], rec) {
                src_idx = i;
                break;
            }
        }
        if src_idx < 0 {
            kboot_http::resp_json(resp, 401, "{\"error\":{\"message\":\"unknown api key\",\"type\":\"authentication_error\"}}");
            return;
        }
    }

    let db = sources[src_idx].writer;
    let db_path = sources[src_idx].db_path[..];
    let req_ct = kboot_http::req_header(req, "Content-Type");

    // Parse optional JSON or multipart request body for model extraction.
    var nodes: json::Node[>..] = [];
    var arena: u8[>..]         = [];
    let is_json = req.body.len > 0 && (req.body[0] == '{' || req.body[0] == '[');
    let eff_body = if is_json { req.body[..] } else { "{}" };
    let root, jerr = json::parse(eff_body, nodes, arena);
    let has_json = is_json && jerr.len == 0;
    var model: u8[>..] = [];
    if has_json {
        platform_store::jstr(root, "model", "", model);
    } else if kboot_http::find_fold(req_ct, "multipart/form-data") >= 0 {
        var dummy_fn: u8[>..] = [];
        let _ = parse_multipart_field(req_ct, req.body[..], "model", dummy_fn, model);
    }
    if model.len == 0 && req.query.len > 0 {
        let _ = query_param(req.query[..], "model", model);
    }

    var req_prio = trim(kboot_http::req_header(req, "X-KStack-Priority"));
    if req_prio.len == 0 { req_prio = trim(kboot_http::req_header(req, "X-GPUWorks-Priority-Class")); }
    let req_weight_raw = priority_weight_of(db, req_prio);
    let req_weight = if req_weight_raw >= 0 { req_weight_raw } else { 0 };
    if !open_access {
        let dep_ok = if !rec.restricted || model.len == 0 { true } else { deployment_allowed(db, rec.prefix[..], model[..]) };
        // Seamless Go-KStack API key migration: verify migrated `$argon2id$` hashes once via RFC 9106
        // Pure-K Argon2id and transparently cache the SHA-256 secret_hash for O(1) subsequent requests.
        if !rec.revoked && rec.legacy_argon2_hash.len > 10 && starts_with(rec.legacy_argon2_hash[..], "$argon2id$") {
            if !argon2id::verify(raw_key[..], rec.legacy_argon2_hash[..]) {
                kboot_http::resp_json(resp, 401, "{\"error\":{\"message\":\"api key revoked or invalid\",\"type\":\"permission_error\"}}");
                return;
            }
            var upgraded: u8[>..] = [];
            api_key::hash_secret(raw_key[..], upgraded);
            rec.secret_hash = kboot_ddd::clip(upgraded[..], 64);
            rec.legacy_argon2_hash = "";
            let up, ue = kboot_orm::db_prepare(db, "UPDATE kstack_api_keys SET secret_hash=?,legacy_argon2_hash='' WHERE prefix=?");
            if !kboot_ddd::is_err(ue) {
                defer kboot_orm::sqlite_finalize(up);
                let _ = kboot_orm::sqlite_bind_text(up, 1, upgraded[..]);
                let _ = kboot_orm::sqlite_bind_text(up, 2, rec.prefix[..]);
                let _ = kboot_orm::sqlite_step(up);
            }
        }
        let auth_code = api_key::authorize(rec, raw_key[..], sources[src_idx].scope[..], dep_ok, req_weight);
        if auth_code != 200 {
            let msg = if auth_code == 401 { "api key revoked or invalid" } else { "deployment or priority outside api key scope" };
            kboot_http::resp_json(resp, auth_code, str("{\"error\":{\"message\":\"", msg, "\",\"type\":\"permission_error\"}}")[..]);
            return;
        }
        touch_key(db, rec.prefix[..]);
    }
    let eff_prio = if req_prio.len > 0 && req_weight_raw >= 0 { req_prio } else { rec.priority_class[..] };

    // ---- GET /v1/models ----
    if method == "GET" && path == "/v1/models" {
        var out: u8[>..] = [];
        out.append("{\"object\":\"list\",\"data\":");
        if rec.restricted {
            let _ = platform_store::query_rows_t1(db, """
                SELECT d.served_name AS id,'model' AS object,d.engine AS owned_by,d.desired_state AS status
                FROM deployments d
                JOIN kstack_api_key_deployments k ON k.deployment_name=d.served_name
                WHERE k.prefix=? AND d.desired_state<>'deleting' ORDER BY d.served_name
                """, rec.prefix[..], out);
        } else {
            let _ = platform_store::query_rows(db, """
                SELECT d.served_name AS id,'model' AS object,d.engine AS owned_by,d.desired_state AS status
                FROM deployments d WHERE d.desired_state<>'deleting' ORDER BY d.served_name
                """, out);
        }
        out.push('}');
        kboot_http::resp_json(resp, 200, out[..]);
        return;
    }

    // ---- Read-Only MCP JSON-RPC 2.0 Endpoint (/v1/mcp) ----
    if path == "/v1/mcp" && method == "POST" && has_json {
        if rec.restricted {
            kboot_http::resp_json(resp, 403, "{\"error\":{\"message\":\"restricted api key cannot access global mcp endpoint\",\"type\":\"permission_error\"}}");
            return;
        }
        var out: u8[>..] = [];
        let code = platform_store::mcp_handle(db, root, out);
        kboot_http::resp_json(resp, code, out[..]);
        return;
    }

    // ---- OpenAI Files API (/v1/files, /v1/files/{id}, /v1/files/{id}/content) ----
    if path == "/v1/files" || starts_with(path, "/v1/files/") {
        if rec.restricted {
            kboot_http::resp_json(resp, 403, "{\"error\":{\"message\":\"restricted api key cannot access global files endpoint\",\"type\":\"permission_error\"}}");
            return;
        }
    }
    if path == "/v1/files" && method == "GET" {
        var out: u8[>..] = [];
        out.append("{\"object\":\"list\",\"data\":");
        let _ = platform_store::query_rows(db, "SELECT id,'file' AS object,filename,purpose,bytes,created_ms AS created_at FROM kstack_batch_files ORDER BY created_ms DESC LIMIT 100", out);
        out.push('}');
        kboot_http::resp_json(resp, 200, out[..]);
        return;
    }
    if path == "/v1/files" && method == "POST" {
        var fname: u8[>..] = []; var content: u8[>..] = [];
        if kboot_http::find_fold(req_ct, "multipart/form-data") >= 0 {
            if !parse_multipart_field(req_ct, req.body[..], "file", fname, content) {
                kboot_http::resp_json(resp, 400, "{\"error\":{\"message\":\"missing multipart file field\"}}");
                return;
            }
            if fname.len == 0 { fname.append("batch.jsonl"); }
        } else if has_json {
            platform_store::jstr(root, "filename", "batch.jsonl", fname);
            platform_store::jstr(root, "content", "", content);
        } else {
            fname.append("batch.jsonl");
            content.append(req.body[..]);
        }
        var out: u8[>..] = [];
        let code = serving_store::batch_file_upload(db, fname[..], content[..], out);
        kboot_http::resp_json(resp, code, if out.len > 0 { out[..] } else { "{\"error\":{\"message\":\"invalid jsonl file\"}}" });
        return;
    }
    if starts_with(path, "/v1/files/") && ends_with(path, "/content") && method == "GET" {
        let fid = path[10..path.len - 8];
        var raw: u8[>..] = [];
        let code = serving_ops::batch_file_content(db, fid, raw);
        if code != 200 {
            kboot_http::resp_json(resp, code, "{\"error\":{\"message\":\"file not found\"}}");
        } else {
            kboot_http::resp_bytes(resp, 200, "application/jsonl; charset=utf-8", raw[..]);
        }
        return;
    }
    if starts_with(path, "/v1/files/") && method == "GET" {
        let fid = path[10..];
        var out: u8[>..] = [];
        let _ = platform_store::query_rows_t1(db, "SELECT id,'file' AS object,filename,purpose,bytes,line_count,created_ms AS created_at FROM kstack_batch_files WHERE id=?", fid, out);
        if out[..] == "[]" {
            kboot_http::resp_json(resp, 404, "{\"error\":{\"message\":\"file not found\"}}");
        } else {
            kboot_http::resp_json(resp, 200, out[1..out.len - 1]);
        }
        return;
    }
    if starts_with(path, "/v1/files/") && method == "DELETE" {
        let fid = path[10..];
        let _ = platform_store::exec_t1(db, "DELETE FROM kstack_batch_files WHERE id=?", fid);
        var jout: u8[>..] = [];
        jout.append("{\"id\":"); json::format_string(jout, fid);
        jout.append(",\"object\":\"file\",\"deleted\":true}");
        kboot_http::resp_json(resp, 200, jout[..]);
        return;
    }

    // ---- OpenAI Asynchronous Batches API (/v1/batches, /v1/batches/{id}, /v1/batches/{id}/cancel) ----
    if path == "/v1/batches" || starts_with(path, "/v1/batches/") {
        if rec.restricted {
            kboot_http::resp_json(resp, 403, "{\"error\":{\"message\":\"restricted api key cannot access global batches endpoint\",\"type\":\"permission_error\"}}");
            return;
        }
    }
    if path == "/v1/batches" && method == "GET" {
        var out: u8[>..] = [];
        out.append("{\"object\":\"list\",\"data\":");
        let _ = platform_store::query_rows(db, "SELECT id,'batch' AS object,endpoint,input_file_id,output_file_id,error_file_id,status,total_requests,completed_requests,failed_requests,created_ms,finished_ms FROM kstack_batches ORDER BY created_ms DESC LIMIT 50", out);
        out.push('}');
        kboot_http::resp_json(resp, 200, out[..]);
        return;
    }
    if path == "/v1/batches" && method == "POST" && has_json {
        var ep: u8[>..] = []; var fid: u8[>..] = [];
        platform_store::jstr(root, "endpoint", "/v1/chat/completions", ep);
        platform_store::jstr(root, "input_file_id", "", fid);
        var out: u8[>..] = [];
        let code = batch_worker::enqueue_batch(db, ep[..], fid[..], out);
        kboot_http::resp_json(resp, code, if out.len > 0 { out[..] } else { "{\"error\":{\"message\":\"invalid batch request\"}}" });
        return;
    }
    if starts_with(path, "/v1/batches/") && ends_with(path, "/cancel") && method == "POST" {
        let bid = path[12..path.len - 7];
        var out: u8[>..] = [];
        let code = serving_store::batch_cancel(db, bid, out);
        kboot_http::resp_json(resp, code, if out.len > 0 { out[..] } else { "{\"error\":{\"message\":\"cannot cancel batch\"}}" });
        return;
    }
    if starts_with(path, "/v1/batches/") && method == "GET" {
        let bid = path[12..];
        var out: u8[>..] = [];
        let _ = platform_store::query_rows_t1(db, "SELECT id,'batch' AS object,endpoint,input_file_id,output_file_id,error_file_id,status,total_requests,completed_requests,failed_requests,created_ms,finished_ms FROM kstack_batches WHERE id=?", bid, out);
        if out[..] == "[]" {
            kboot_http::resp_json(resp, 404, "{\"error\":{\"message\":\"batch not found\"}}");
        } else {
            kboot_http::resp_json(resp, 200, out[1..out.len - 1]);
        }
        return;
    }

    // ---- OpenAI Videos Lifecycle API (/v1/videos, /v1/videos/{id}, /v1/videos/{id}/content) ----
    if path == "/v1/videos" || starts_with(path, "/v1/videos/") {
        if rec.restricted && (path == "/v1/videos" && method == "GET" || model.len == 0) {
            kboot_http::resp_json(resp, 403, "{\"error\":{\"message\":\"restricted api key requires an authorized deployment model\",\"type\":\"permission_error\"}}");
            return;
        }
        if handle_videos(db, req, path, method, model[..], has_json, root, req_ct, eff_prio, rec.prefix[..], resp) {
            return;
        }
    }

    // ---- OpenAI Realtime WebSocket Proxy (GET /v1/realtime?model=...) ----
    if method == "GET" && path == "/v1/realtime" {
        proxy_realtime_ws(db, req, req.query[..], model[..], resp);
        return;
    }

    // ---- Audio Voices Discovery (real upstream proxy) ----
    if method == "GET" && path == "/v1/audio/voices" {
        forward_inference(db, req, resp, model[..], "/v1/audio/voices", eff_prio, rec.prefix[..], false);
        return;
    }

    // ---- Tokenize / Detokenize (real upstream auxiliary /tokenize & /detokenize) ----
    if method == "POST" && (path == "/v1/tokenize" || path == "/v1/detokenize") {
        let aux_path: const u8[:] = if path == "/v1/tokenize" { "/tokenize" } else { "/detokenize" };
        forward_inference(db, req, resp, model[..], aux_path, eff_prio, rec.prefix[..], false);
        return;
    }

    // ---- Real Inference Endpoints (Chat, Completions, Embeddings, Rerank, Audio, Image, Video Sync, SystemOne, Responses, Messages) ----
    if method == "POST" && (path == "/v1/chat/completions" || path == "/v1/completions" ||
       path == "/v1/embeddings" || path == "/v1/rerank" || path == "/v1/audio/speech" ||
       path == "/v1/audio/generate" || path == "/v1/audio/transcriptions" ||
       path == "/v1/images/generations" || path == "/v1/images/edits" ||
       path == "/v1/videos/sync" || path == "/v1/systemone" ||
       path == "/v1/responses" || path == "/v1/messages") {
        let want_sse = has_json && platform_store::jbool(root, "stream", false);
        forward_inference_ex(db, db_path, sse_pool, req, resp, model[..], path, eff_prio, rec.prefix[..], want_sse);
        return;
    }

    kboot_http::resp_json(resp, 404, "{\"error\":{\"message\":\"unknown v1 endpoint\",\"type\":\"invalid_request_error\",\"code\":\"ROUTE_NOT_FOUND\"}}");
}
