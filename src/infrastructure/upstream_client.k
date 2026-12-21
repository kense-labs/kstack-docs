namespace upstream_client;
import std;
import os;
import net;
import tls;
import json;
import kboot_ddd;
import kboot_orm;
import kboot_http;
import src.domain.upstream_url;

// Infrastructure Layer: Real HTTP/1.1 & True Chunked SSE Streaming Upstream Proxy
// with Incremental RFC 9112 De-chunking, Live TTFT/TPOT/Usage Extraction,
// Multipart/Binary Forwarding, and Outbound SSRF Policy Enforcement.

struct StreamStats {
    status_code:       i32  = 0,
    ttft_ms:           i64  = 0,
    tpot_ms:           i64  = 0,
    ttft_f64:          f64  = 0.0,
    tpot_f64:          f64  = 0.0,
    e2e_ms:            i64  = 0,
    e2e_f64:           f64  = 0.0,
    prompt_tokens:     i64  = 0,
    completion_tokens: i64  = 0,
    chunk_count:       i64  = 0,
    bytes_sent:        i64  = 0,
    was_sse:           bool = false,
    client_streamed:   bool = false,
}

struct ChunkDecoder {
    state: i32 = 0, // 0=size-line, 1=payload, 2=payload-crlf, 3=done
    rem:   i64 = 0,
}

struct SseObserver {
    t0_ns:             i64 = 0,
    first_tok_ns:      i64 = 0,
    last_tok_ns:       i64 = 0,
    content_chunks:    i64 = 0,
    prompt_tokens:     i64 = 0,
    completion_tokens: i64 = 0,
}

fn host_in_allowlist(pol_json: const u8[:], host: const u8[:]) -> bool {
    if pol_json.len == 0 || host.len == 0 { return false; }
    var jn: json::Node[>..] = [];
    var ja: u8[>..] = [];
    let root, err = json::parse(pol_json, jn, ja);
    if err.len != 0 { return false; }
    let arr = json::member(root, "allow_private_hosts");
    if arr == null { return false; }
    var matched = false;
    json::each(arr) { item =>
        let hs, ok = json::as_string(item);
        if ok && hs.len > 0 && hs == host { matched = true; }
    };
    return matched;
}

fn host_allowed_by_policy(db: const kboot_orm::Db&, host: const u8[:]) -> bool {
    if !upstream_url::is_private_host(host) { return true; }
    // Check unified `outbound_policy` first (written by PUT /api/v1/server/outbound-policy)
    {
        let st, err = kboot_orm::db_prepare(db, "SELECT value_json FROM kstack_settings WHERE key='outbound_policy' LIMIT 1");
        if !kboot_ddd::is_err(err) {
            defer kboot_orm::sqlite_finalize(st);
            if kboot_orm::sqlite_step(st) == kboot_orm::SQLITE_ROW {
                var val: u8[>..] = [];
                kboot_orm::stmt_text(st, 0, val);
                var jn: json::Node[>..] = [];
                var ja: u8[>..] = [];
                let root, pe = json::parse(val[..], jn, ja);
                if pe.len == 0 {
                    let restrict, ok = json::as_bool(json::member(root, "restrict_private_hosts"));
                    if ok && restrict { return host_in_allowlist(val[..], host); }
                }
            }
        }
    }
    // Fall back to legacy `access_policy`
    let st2, err2 = kboot_orm::db_prepare(db, "SELECT value_json FROM kstack_settings WHERE key='access_policy' LIMIT 1");
    if kboot_ddd::is_err(err2) { return true; }
    defer kboot_orm::sqlite_finalize(st2);
    if kboot_orm::sqlite_step(st2) != kboot_orm::SQLITE_ROW { return true; }
    var val2: u8[>..] = [];
    kboot_orm::stmt_text(st2, 0, val2);
    return find(val2[..], "deny_private") < 0;
}

fn allow_private(db: const kboot_orm::Db&) -> bool {
    // Check unified `outbound_policy` first
    {
        let st, err = kboot_orm::db_prepare(db, "SELECT value_json FROM kstack_settings WHERE key='outbound_policy' LIMIT 1");
        if !kboot_ddd::is_err(err) {
            defer kboot_orm::sqlite_finalize(st);
            if kboot_orm::sqlite_step(st) == kboot_orm::SQLITE_ROW {
                var val: u8[>..] = [];
                kboot_orm::stmt_text(st, 0, val);
                var jn: json::Node[>..] = [];
                var ja: u8[>..] = [];
                let root, pe = json::parse(val[..], jn, ja);
                if pe.len == 0 {
                    let restrict, ok = json::as_bool(json::member(root, "restrict_private_hosts"));
                    if ok && restrict { return false; }
                }
            }
        }
    }
    let st, err = kboot_orm::db_prepare(db, "SELECT value_json FROM kstack_settings WHERE key='access_policy'");
    if kboot_ddd::is_err(err) { return true; }
    defer kboot_orm::sqlite_finalize(st);
    if kboot_orm::sqlite_step(st) != kboot_orm::SQLITE_ROW { return true; }
    var val: u8[>..] = [];
    kboot_orm::stmt_text(st, 0, val);
    return find(val[..], "deny_private") < 0;
}

fn append_hex_i64(out: u8[>..]&, v: i64) {
    if v <= 0 { out.push('0'); return; }
    let hex = "0123456789abcdef";
    var tmp: u8[20] = [0; 20];
    var n: i32 = 0;
    var x = v;
    while x > 0 {
        tmp[n] = hex[(x & 15) as i64];
        x >>= 4;
        n += 1;
    }
    while n > 0 {
        n -= 1;
        out.push(tmp[n]);
    }
}

fn write_http_chunk(sock: i64, data: const u8[:]) -> bool {
    if sock <= 0 { return false; }
    if data.len == 0 { return true; }
    var wire: u8[>..] = [];
    append_hex_i64(wire, data.len);
    wire.append("\r\n");
    wire.append(data);
    wire.append("\r\n");
    return net::write_all(sock, wire[..]);
}

fn write_http_chunk_end(sock: i64) -> bool {
    if sock <= 0 { return false; }
    return net::write_all(sock, "0\r\n\r\n");
}

fn status_reason(code: i32) -> const u8[:] {
    if code == 200 { return "OK"; }
    if code == 201 { return "Created"; }
    if code == 202 { return "Accepted"; }
    if code == 204 { return "No Content"; }
    if code == 400 { return "Bad Request"; }
    if code == 401 { return "Unauthorized"; }
    if code == 403 { return "Forbidden"; }
    if code == 404 { return "Not Found"; }
    if code == 409 { return "Conflict"; }
    if code == 422 { return "Unprocessable Entity"; }
    if code == 429 { return "Too Many Requests"; }
    if code == 500 { return "Internal Server Error"; }
    if code == 502 { return "Bad Gateway"; }
    if code == 503 { return "Service Unavailable"; }
    if code == 504 { return "Gateway Timeout"; }
    return "OK";
}

fn find_header_val(raw_hdrs: const u8[:], name: const u8[:], out: u8[>..]&) -> bool {
    out.clear();
    var pos: i64 = 0;
    while pos < raw_hdrs.len {
        var end = pos;
        while end < raw_hdrs.len && raw_hdrs[end] != '\n' { end += 1; }
        var line = raw_hdrs[pos..end];
        if line.len > 0 && line[line.len - 1] == '\r' { line = line[..line.len - 1]; }
        let col = find(line, ":");
        if col == name.len && kboot_http::eq_fold(line[..col], name) {
            out.append(trim(line[col + 1..]));
            return true;
        }
        pos = end + 1;
    }
    return false;
}

fn parse_chunk_size_hex(line: const u8[:]) -> i64 {
    var semi = find(line, ";");
    let tok = trim(if semi >= 0 { line[..semi] } else { line });
    if tok.len == 0 { return -1; }
    var v: i64 = 0;
    for i in tok.len {
        let c = tok[i];
        var d: i64 = -1;
        if c >= '0' && c <= '9' { d = c - '0'; }
        else if c >= 'a' && c <= 'f' { d = c - 'a' + 10; }
        else if c >= 'A' && c <= 'F' { d = c - 'A' + 10; }
        else { return -1; }
        if v > 134217728 { return -1; }
        v = (v << 4) | d;
    }
    return v;
}

// Feed raw bytes into incremental RFC 9112 chunked decoder, appending decoded bytes into `out`.
// Consumes processed prefix of `in_buf`. Returns false on framing error.
fn decode_chunked_step(dec: ChunkDecoder&, in_buf: u8[>..]&, out: u8[>..]&) -> bool {
    var pos: i64 = 0;
    while pos < in_buf.len && dec.state != 3 {
        if dec.state == 0 {
            let nl = find(in_buf[pos..], "\r\n");
            if nl < 0 { break; }
            let sz = parse_chunk_size_hex(in_buf[pos..pos + nl]);
            if sz < 0 { return false; }
            pos += nl + 2;
            if sz == 0 {
                dec.state = 3;
                break;
            }
            dec.rem = sz;
            dec.state = 1;
        } else if dec.state == 1 {
            let avail = in_buf.len - pos;
            let take = if avail < dec.rem { avail } else { dec.rem };
            if take > 0 {
                out.append(in_buf[pos..pos + take]);
                pos += take;
                dec.rem -= take;
            }
            if dec.rem == 0 {
                dec.state = 2;
            }
        } else if dec.state == 2 {
            if in_buf.len - pos < 2 { break; }
            if in_buf[pos] != '\r' || in_buf[pos + 1] != '\n' { return false; }
            pos += 2;
            dec.state = 0;
        }
    }
    if pos > 0 {
        if pos >= in_buf.len {
            in_buf.clear();
        } else {
            var tail: u8[>..] = [];
            tail.append(in_buf[pos..]);
            in_buf.clear();
            in_buf.append(tail[..]);
        }
    }
    return true;
}

fn observe_sse_line(obs: SseObserver&, line: const u8[:]) {
    let trimmed = trim(line);
    if !starts_with(trimmed, "data:") { return; }
    let payload = trim(trimmed[5..]);
    if payload.len == 0 || payload == "[DONE]" { return; }
    if payload[0] != '{' { return; }
    var jn: json::Node[>..] = [];
    var ja: u8[>..]         = [];
    let root, err = json::parse(payload, jn, ja);
    if err.len > 0 || !root { return; }

    let usage = json::member(root, "usage");
    if usage != null {
        let p, pok = json::as_i64(json::member(usage, "prompt_tokens"));
        let c, cok = json::as_i64(json::member(usage, "completion_tokens"));
        if pok && p >= 0 { obs.prompt_tokens = p; }
        if cok && c >= 0 { obs.completion_tokens = c; }
        // OpenAI Responses / Anthropic `input_tokens` / `output_tokens`
        let ip, iok = json::as_i64(json::member(usage, "input_tokens"));
        let op, ook = json::as_i64(json::member(usage, "output_tokens"));
        if iok && ip >= 0 && obs.prompt_tokens == 0 { obs.prompt_tokens = ip; }
        if ook && op >= 0 && op > obs.completion_tokens { obs.completion_tokens = op; }
    }
    // OpenAI /v1/responses nested `response.usage` & Anthropic `message.usage`
    let r_obj = json::member(root, "response");
    if r_obj != null {
        let ru = json::member(r_obj, "usage");
        if ru != null {
            let ip, iok = json::as_i64(json::member(ru, "input_tokens"));
            let op, ook = json::as_i64(json::member(ru, "output_tokens"));
            if iok && ip >= 0 { obs.prompt_tokens = ip; }
            if ook && op >= 0 { obs.completion_tokens = op; }
        }
    }
    let m_obj = json::member(root, "message");
    if m_obj != null {
        let mu = json::member(m_obj, "usage");
        if mu != null {
            let ip, iok = json::as_i64(json::member(mu, "input_tokens"));
            let op, ook = json::as_i64(json::member(mu, "output_tokens"));
            if iok && ip >= 0 { obs.prompt_tokens = ip; }
            if ook && op >= 0 && op > obs.completion_tokens { obs.completion_tokens = op; }
        }
    }

    let ch = json::member(root, "choices");
    var has_tok = false;
    if ch != null && ch.first != null {
        let delta = json::member(ch.first, "delta");
        if delta != null {
            let c1, ok1 = json::as_string(json::member(delta, "content"));
            let c2, ok2 = json::as_string(json::member(delta, "reasoning_content"));
            let c3, ok3 = json::as_string(json::member(delta, "reasoning"));
            let tc_n = json::member(delta, "tool_calls");
            if (ok1 && c1.len > 0) || (ok2 && c2.len > 0) || (ok3 && c3.len > 0) || tc_n != null { has_tok = true; }
        }
        let t1, tok1 = json::as_string(json::member(ch.first, "text"));
        if tok1 && t1.len > 0 { has_tok = true; }
    }
    // Also recognize Anthropic/OpenAI Responses streaming delta fields.
    if !has_tok {
        let d2 = json::member(root, "delta");
        if d2 != null {
            let t2, ok2 = json::as_string(json::member(d2, "text"));
            let t3, ok3 = json::as_string(d2);
            if (ok2 && t2.len > 0) || (ok3 && t3.len > 0) { has_tok = true; }
        }
    }
    if has_tok {
        let now_ns = clock_ns();
        if obs.first_tok_ns == 0 { obs.first_tok_ns = now_ns; }
        obs.last_tok_ns = now_ns;
        obs.content_chunks += 1;
    }
}

fn observe_sse_bytes(obs: SseObserver&, line_buf: u8[>..]&, chunk: const u8[:]) {
    // Cap sse_line_buf at 2 MiB to prevent unbounded OOM DoS from newline-less malicious streams.
    if line_buf.len + chunk.len > 2097152 {
        line_buf.clear();
        return;
    }
    line_buf.append(chunk);
    var pos: i64 = 0;
    while pos < line_buf.len {
        let nl = find(line_buf[pos..], "\n");
        if nl < 0 { break; }
        observe_sse_line(obs, line_buf[pos..pos + nl]);
        pos += nl + 1;
    }
    if pos > 0 {
        if pos >= line_buf.len {
            line_buf.clear();
        } else {
            var rem: u8[>..] = [];
            rem.append(line_buf[pos..]);
            line_buf.clear();
            line_buf.append(rem[..]);
        }
    }
}

fn finalize_stream_stats(obs: const SseObserver&, sc: i32, bytes_sent: i64, was_sse: bool,
                         client_streamed: bool, stats: StreamStats&) {
    let end_ns = clock_ns();
    let e2e_ns = if end_ns > obs.t0_ns { end_ns - obs.t0_ns } else { 1000000 };
    let e2e_f: f64 = e2e_ns / 1000000.0;
    var ttft_f: f64 = e2e_f;
    if obs.first_tok_ns > obs.t0_ns {
        ttft_f = (obs.first_tok_ns - obs.t0_ns) / 1000000.0;
    }
    let eff_ctok = if obs.completion_tokens > 0 { obs.completion_tokens } else { obs.content_chunks };
    var tpot_f: f64 = 0.0;
    if eff_ctok > 1 && obs.first_tok_ns > 0 && obs.last_tok_ns > obs.first_tok_ns {
        let span_ms: f64 = (obs.last_tok_ns - obs.first_tok_ns) / 1000000.0;
        let denom: f64 = eff_ctok - 1;
        tpot_f = span_ms / denom;
    }
    let e2e_i: i64 = if e2e_f >= 1.0 { e2e_f as! i64 } else { 1 };
    let ttft_i: i64 = if ttft_f >= 1.0 { ttft_f as! i64 } else { 1 };
    let tpot_i: i64 = if tpot_f >= 1.0 { tpot_f as! i64 } else { 0 };
    stats = StreamStats {
        status_code:       sc,
        ttft_ms:           ttft_i,
        tpot_ms:           tpot_i,
        ttft_f64:          ttft_f,
        tpot_f64:          tpot_f,
        e2e_ms:            e2e_i,
        e2e_f64:           e2e_f,
        prompt_tokens:     obs.prompt_tokens,
        completion_tokens: eff_ctok,
        chunk_count:       obs.content_chunks,
        bytes_sent:        bytes_sent,
        was_sse:           was_sse,
        client_streamed:   client_streamed,
    };
}

fn xport_write_all(sock: i64, tc: tls::Conn, use_tls: bool, data: const u8[:]) -> bool {
    if !use_tls { return net::write_all(sock, data); }
    var off: i64 = 0;
    while off < data.len {
        let n = tls::write_some(tc, data[off..]);
        if n > 0 { off += n; continue; }
        if n == -2 || n == -3 {
            let ev: i32 = if n == -3 { 2 } else { 1 };
            if net::poll_multi(sock, ev, 0, 0, 15000) <= 0 { return false; }
            continue;
        }
        return false;
    }
    return true;
}

// Resolve hostname once, verify EVERY returned IP against outbound policy (blocks DNS rebinding &
// dual-homed private-IP bypass), and output the first clean numeric IP literal for net::connect_ip.
// Returns: 1 = resolved & all IPs allowed, 0 = DNS did not resolve, -1 = blocked by policy.
fn resolve_and_validate_ip(db: const kboot_orm::Db&, host: const u8[:], ip_out: u8[>..]&) -> i32 {
    ip_out.clear();
    var all_ips: u8[>..] = [];
    if !net::resolve(host, all_ips) || all_ips.len == 0 { return 0; }
    var pos: i64 = 0;
    var count: i64 = 0;
    while pos < all_ips.len {
        var end = pos;
        while end < all_ips.len && all_ips[end] != '\n' { end += 1; }
        let ip = trim(all_ips[pos..end]);
        pos = end + 1;
        if ip.len == 0 { continue; }
        if !host_allowed_by_policy(db, ip) {
            ip_out.clear();
            return -1;
        }
        if count == 0 { ip_out.append(ip); }
        count += 1;
    }
    return if count > 0 { 1 } else { 0 };
}

fn xport_read_some_ex(sock: i64, tc: tls::Conn, use_tls: bool, peer_sock: i64, timeout_ms: i32, out: u8[>..]&) -> i64 {
    let eff_tmo = if timeout_ms > 0 { timeout_ms } else { 30000 };
    let deadline = kboot_ddd::now_ms() + eff_tmo;
    if !use_tls {
        if peer_sock > 0 {
            loop {
                let left = deadline - kboot_ddd::now_ms();
                if left <= 0 { return -2; }
                let wait = if left > 250 { 250 } else { left as i32 };
                // Poll upstream readability (bit0=1) AND client disconnect (return bit2=4) simultaneously!
                let pr = net::poll_multi(sock, 1, 0, peer_sock, wait);
                if pr < 0 { return -1; }
                if (pr & 4) != 0 { return -3; } // peer_sock disconnected/errored
                if pr == 0 { continue; }
                return net::read(sock, out, 4096);
            }
        }
        return net::read(sock, out, 4096);
    }
    loop {
        let n = tls::read_some(tc, out, 4096);
        if n >= 0 { return n; }
        if n == -2 || n == -3 {
            let left = deadline - kboot_ddd::now_ms();
            if left <= 0 { return -2; }
            let ev: i32 = if n == -3 { 2 } else { 1 };
            let wait = if left > 250 { 250 } else { left as i32 };
            let pr = net::poll_multi(sock, ev, 0, peer_sock, wait);
            if pr < 0 { return -1; }
            if peer_sock > 0 && (pr & 4) != 0 { return -3; }
            continue;
        }
        return -1;
    }
    return -1;
}

fn xport_read_some(sock: i64, tc: tls::Conn, use_tls: bool, out: u8[>..]&, max_n: i64) -> i64 {
    if !use_tls { return net::read(sock, out, max_n); }
    let deadline = kboot_ddd::now_ms() + 300000;
    loop {
        let n = tls::read_some(tc, out, max_n);
        if n >= 0 { return n; }
        if n == -2 || n == -3 {
            let left = deadline - kboot_ddd::now_ms();
            if left <= 0 { return -2; }
            let ev: i32 = if n == -3 { 2 } else { 1 };
            let wait = if left > 1000 { 1000 } else { left as i32 };
            let pr = net::poll_multi(sock, ev, 0, 0, wait);
            if pr < 0 { return -1; }
            continue;
        }
        return -1;
    }
    return -1;
}

// Parse HTTP/1.1 response head from `sock` (plain or TLS), skipping interim 100 Continue responses.
// Returns status code (>0) or -1 on error. Leaves any already-read body bytes in `initial_body`.
fn read_upstream_head(sock: i64, tc: tls::Conn, use_tls: bool, hdrs_out: u8[>..]&, initial_body: u8[>..]&) -> i32 {
    hdrs_out.clear();
    initial_body.clear();
    var raw: u8[>..] = [];
    for _ in 4 {
        var hdr_end: i64 = -1;
        loop {
            let idx = find(raw, "\r\n\r\n");
            if idx >= 0 { hdr_end = idx; break; }
            if raw.len > 65536 { return -1; }
            let n = xport_read_some(sock, tc, use_tls, raw, 8192);
            if n <= 0 { break; }
        }
        if hdr_end < 0 { return -1; }
        let st_end = find(raw[..hdr_end], "\r\n");
        let st_line = if st_end < 0 { raw[..hdr_end] } else { raw[..st_end] };
        let sp1 = find(st_line, " ");
        if sp1 < 0 { return -1; }
        let rest = trim(st_line[sp1 + 1..]);
        let sp2 = find(rest, " ");
        let code_s = if sp2 < 0 { rest } else { rest[..sp2] };
        let code, ok = parse_int(code_s, 10);
        if !ok || code < 100 || code > 599 { return -1; }
        let body_start = hdr_end + 4;
        if code == 100 {
            // Consume interim 100 Continue block and continue reading final status line
            let rem = raw.len - body_start;
            for i in rem { raw[i] = raw[body_start + i]; }
            raw.resize(rem);
            continue;
        }
        if st_end >= 0 && st_end + 2 <= hdr_end {
            hdrs_out.append(raw[st_end + 2..hdr_end]);
        }
        if raw.len > body_start {
            initial_body.append(raw[body_start..]);
        }
        return code as! i32;
    }
    return -1;
}

// Auto-inject `stream_options: {"include_usage": true}` on streaming OpenAI chat/completions requests
// when the caller did not specify `stream_options`, so vLLM/SGLang emits real token usage on SSE streams.
fn maybe_inject_stream_usage(rel_path: const u8[:], req_body: const u8[:], out: u8[>..]&) -> bool {
    if rel_path != "/v1/chat/completions" && rel_path != "/v1/completions" { return false; }
    if req_body.len < 2 || req_body[0] != '{' { return false; }
    if find(req_body, "\"stream_options\"") >= 0 { return false; }
    var end = req_body.len;
    while end > 0 && (req_body[end - 1] == ' ' || req_body[end - 1] == '\n' || req_body[end - 1] == '\r' || req_body[end - 1] == '\t') {
        end -= 1;
    }
    if end <= 1 || req_body[end - 1] != '}' { return false; }
    out.clear();
    out.append(req_body[..end - 1]);
    out.append(",\"stream_options\":{\"include_usage\":true}}");
    return true;
}

// Build full upstream path from parsed target base_path + rel_path.
fn build_full_path(target: const upstream_url::Target&, rel_path: const u8[:], out: u8[>..]&) {
    out.clear();
    if target.base_path.len > 0 && !(target.base_path[..] == "/v1" && starts_with(rel_path, "/v1/")) {
        out.append(target.base_path[..]);
    }
    out.append(rel_path);
}

// True chunked SSE streaming + binary/JSON passthrough proxy to `client_sock`.
// Supports both HTTP and native TLS HTTPS upstreams.
// Returns >0 HTTP status, -2 on pre-send connect/TLS failure (safe to failover), -1 on post-send read/truncation error.
fn proxy_stream_to_client(db: const kboot_orm::Db&, base_url: const u8[:], method: const u8[:],
                          rel_path: const u8[:], req_ct: const u8[:], extra_req_hdrs: const u8[:],
                          req_body: const u8[:], client_sock: i64, extra_resp_hdrs: const u8[:],
                          timeout_ms: i32, want_sse: bool,
                          stats_out: StreamStats&, resp_ct_out: u8[>..]&, resp_body_out: u8[>..]&) -> i32 {
    resp_ct_out.clear();
    resp_body_out.clear();
    stats_out = StreamStats { .. };

    var target = upstream_url::Target { .. };
    if !upstream_url::parse(base_url, true, target) { return -2; }
    if !host_allowed_by_policy(db, target.host[..]) { return -2; }
    // Post-resolution DNS SSRF guard: resolve ONCE, verify ALL resolved IPs against outbound policy, then connect_ip!
    var resolved_ip: u8[>..] = [];
    let res_rc = resolve_and_validate_ip(db, target.host[..], resolved_ip);
    if res_rc < 0 { return -2; }
    var full_path: u8[>..] = [];
    build_full_path(target, rel_path, full_path);

    let c_tmo = if timeout_ms > 5000 { 5000 } else { timeout_ms };
    let sock = if res_rc > 0 && resolved_ip.len > 0 {
        net::connect_ip(resolved_ip[..], target.port, c_tmo)
    } else {
        net::connect_tcp(target.host[..], target.port, c_tmo)
    };
    if sock <= 0 { return -2; }
    defer net::close(sock);
    let _ = net::set_timeout(sock, timeout_ms, timeout_ms);

    var tc = tls::Conn { .. };
    if target.https {
        tc = tls::client_open(sock, target.host[..]);
        if !tls::conn_valid(tc) || tls::handshake(tc, if timeout_ms > 10000 { 10000 } else { timeout_ms }) != 1 {
            tls::conn_close(tc, true);
            return -2;
        }
    }
    defer { if target.https { tls::conn_close(tc, false); } };

    var mod_body: u8[>..] = [];
    let has_mod = want_sse && method == "POST" && maybe_inject_stream_usage(rel_path, req_body, mod_body);
    let eff_body = if has_mod { mod_body[..] } else { req_body };

    var host_hdr: u8[>..] = [];
    upstream_url::format_host_header(target.host[..], target.port, target.https, host_hdr);
    var req_wire: u8[>..] = [];
    format(req_wire, method, " ", full_path[..], " HTTP/1.1\r\nHost: ", host_hdr[..], "\r\n");
    req_wire.append("User-Agent: kstack-gateway/1.0\r\n");
    req_wire.append("Connection: close\r\n");
    if want_sse { req_wire.append("Accept: text/event-stream, application/json\r\n"); }
    if req_ct.len > 0 { format(req_wire, "Content-Type: ", req_ct, "\r\n"); }
    if eff_body.len > 0 || method == "POST" || method == "PUT" || method == "PATCH" {
        format(req_wire, "Content-Length: ", eff_body.len, "\r\n");
    }
    if extra_req_hdrs.len > 0 {
        req_wire.append(extra_req_hdrs);
        if !ends_with(extra_req_hdrs, "\r\n") { req_wire.append("\r\n"); }
    }
    req_wire.append("\r\n");

    var obs = SseObserver { t0_ns: clock_ns(), .. };
    if !xport_write_all(sock, tc, target.https, req_wire[..]) { return -2; }
    if eff_body.len > 0 && !xport_write_all(sock, tc, target.https, eff_body) { return -1; }

    var up_hdrs: u8[>..] = [];
    var init_body: u8[>..] = [];
    let sc = read_upstream_head(sock, tc, target.https, up_hdrs, init_body);
    if sc <= 0 { return -1; }

    var up_ct: u8[>..] = [];
    let _ = find_header_val(up_hdrs[..], "Content-Type", up_ct);
    if up_ct.len == 0 { up_ct.append("application/json; charset=utf-8"); }
    resp_ct_out.append(up_ct[..]);

    var up_te: u8[>..] = [];
    let _ = find_header_val(up_hdrs[..], "Transfer-Encoding", up_te);
    let is_chunked = kboot_http::find_fold(up_te[..], "chunked") >= 0;
    let is_sse = kboot_http::find_fold(up_ct[..], "text/event-stream") >= 0;

    // Stream live to client_sock whenever upstream returns SSE (or chunked when client requested stream)
    let do_stream = client_sock > 0 && (is_sse || (want_sse && is_chunked && sc == 200));
    if do_stream {
        let _ = net::set_timeout(client_sock, 5000, timeout_ms);
        var head: u8[>..] = [];
        format(head, "HTTP/1.1 ", sc, " ", status_reason(sc), "\r\n");
        format(head, "Content-Type: ", up_ct[..], "\r\n");
        head.append("Transfer-Encoding: chunked\r\n");
        head.append("Cache-Control: no-cache, no-transform\r\n");
        head.append("X-Accel-Buffering: no\r\n");
        head.append("Connection: close\r\n");
        if extra_resp_hdrs.len > 0 {
            head.append(extra_resp_hdrs);
            if !ends_with(extra_resp_hdrs, "\r\n") { head.append("\r\n"); }
        }
        head.append("\r\n");
        if !net::write_all(client_sock, head[..]) {
            finalize_stream_stats(obs, sc, 0, is_sse, true, stats_out);
            return sc;
        }

        var dec = ChunkDecoder { .. };
        var raw_in: u8[>..] = [];
        var decoded: u8[>..] = [];
        var sse_line_buf: u8[>..] = [];
        var total_sent: i64 = 0;
        var client_ok = true;
        var stream_truncated = false;

        if init_body.len > 0 {
            if is_chunked {
                raw_in.append(init_body[..]);
                if !decode_chunked_step(dec, raw_in, decoded) { stream_truncated = true; }
            } else {
                decoded.append(init_body[..]);
            }
            if decoded.len > 0 {
                if is_sse { observe_sse_bytes(obs, sse_line_buf, decoded[..]); }
                else if obs.first_tok_ns == 0 { obs.first_tok_ns = clock_ns(); }
                if !write_http_chunk(client_sock, decoded[..]) { client_ok = false; }
                total_sent += decoded.len;
                decoded.clear();
            }
        }

        while client_ok && !stream_truncated && (!is_chunked || dec.state != 3) {
            var buf: u8[>..] = [];
            let n = xport_read_some_ex(sock, tc, target.https, client_sock, timeout_ms, buf);
            if n == -3 { client_ok = false; break; }
            if n < 0 { stream_truncated = true; break; }
            if n == 0 { break; }
            if is_chunked {
                raw_in.append(buf[..]);
                if !decode_chunked_step(dec, raw_in, decoded) { stream_truncated = true; break; }
            } else {
                decoded.append(buf[..]);
            }
            if decoded.len > 0 {
                if is_sse { observe_sse_bytes(obs, sse_line_buf, decoded[..]); }
                else if obs.first_tok_ns == 0 { obs.first_tok_ns = clock_ns(); }
                if !write_http_chunk(client_sock, decoded[..]) { client_ok = false; break; }
                total_sent += decoded.len;
                decoded.clear();
            }
        }
        if sse_line_buf.len > 0 { observe_sse_line(obs, sse_line_buf[..]); }
        // Only send terminal 0-chunk if upstream ended cleanly (avoid faking 200 OK EOF on mid-stream disconnect!)
        let clean_end = !stream_truncated && (!is_chunked || dec.state == 3);
        if client_ok && clean_end { let _ = write_http_chunk_end(client_sock); }
        finalize_stream_stats(obs, sc, total_sent, is_sse, true, stats_out);
        return sc;
    }

    // Non-streaming response: bounded read (32 MiB cap), verify Content-Length / chunked EOF completeness.
    let max_body_cap: i64 = 33554432;
    var body_raw: u8[>..] = [];
    if init_body.len > 0 { body_raw.append(init_body[..]); }
    if sc != 204 && sc != 304 {
        var cl_str: u8[>..] = [];
        let has_cl = find_header_val(up_hdrs[..], "Content-Length", cl_str);
        var cl_val: i64 = -1;
        if has_cl {
            let parsed_cl, cl_ok = parse_int(cl_str[..], 10);
            if cl_ok && parsed_cl >= 0 { cl_val = parsed_cl; }
        }
        if cl_val > max_body_cap { return -1; }
        if obs.first_tok_ns == 0 && body_raw.len > 0 { obs.first_tok_ns = clock_ns(); }
        if is_chunked {
            var dec = ChunkDecoder { .. };
            let _ = decode_chunked_step(dec, body_raw, resp_body_out);
            while dec.state != 3 && resp_body_out.len < max_body_cap {
                var tmp: u8[>..] = [];
                let n = xport_read_some(sock, tc, target.https, tmp, 16384);
                if n <= 0 { break; }
                if obs.first_tok_ns == 0 { obs.first_tok_ns = clock_ns(); }
                body_raw.append(tmp[..]);
                if !decode_chunked_step(dec, body_raw, resp_body_out) { return -1; }
            }
            if dec.state != 3 { return -1; }
        } else {
            while (cl_val < 0 || body_raw.len < cl_val) && body_raw.len < max_body_cap {
                let n = xport_read_some(sock, tc, target.https, body_raw, 32768);
                if n <= 0 { break; }
                if obs.first_tok_ns == 0 { obs.first_tok_ns = clock_ns(); }
            }
            if cl_val >= 0 && body_raw.len < cl_val { return -1; }
            if cl_val >= 0 && body_raw.len > cl_val {
                resp_body_out.append(body_raw[..cl_val]);
            } else {
                resp_body_out.append(body_raw[..]);
            }
        }
    }
    if resp_body_out.len > 0 && resp_body_out[0] == '{' {
        extract_usage(resp_body_out[..], obs.prompt_tokens, obs.completion_tokens);
    }
    finalize_stream_stats(obs, sc, resp_body_out.len, is_sse, false, stats_out);
    return sc;
}

// Streaming measurement client for concurrent benchmark workers (supports HTTP & HTTPS).
fn call_sse_measure(db: const kboot_orm::Db&, base_url: const u8[:], method: const u8[:],
                    rel_path: const u8[:], req_body: const u8[:], timeout_ms: i32,
                    stats_out: StreamStats&) -> i32 {
    stats_out = StreamStats { .. };
    var target = upstream_url::Target { .. };
    if !upstream_url::parse(base_url, true, target) { return -1; }
    if !host_allowed_by_policy(db, target.host[..]) { return -1; }
    var full_path: u8[>..] = [];
    build_full_path(target, rel_path, full_path);

    let sock = net::connect_tcp(target.host[..], target.port, if timeout_ms > 5000 { 5000 } else { timeout_ms });
    if sock <= 0 { return -1; }
    defer net::close(sock);
    let _ = net::set_timeout(sock, timeout_ms, timeout_ms);

    var tc = tls::Conn { .. };
    if target.https {
        tc = tls::client_open(sock, target.host[..]);
        if !tls::conn_valid(tc) || tls::handshake(tc, if timeout_ms > 10000 { 10000 } else { timeout_ms }) != 1 {
            tls::conn_close(tc, true);
            return -1;
        }
    }
    defer { if target.https { tls::conn_close(tc, false); } };

    var req_wire: u8[>..] = [];
    format(req_wire, method, " ", full_path[..], " HTTP/1.1\r\n");
    format(req_wire, "Host: ", target.host[..], ":", target.port, "\r\n");
    req_wire.append("User-Agent: kstack-bench/1.0\r\nConnection: close\r\nContent-Type: application/json\r\nAccept: text/event-stream, application/json\r\n");
    format(req_wire, "Content-Length: ", req_body.len, "\r\n\r\n");

    var obs = SseObserver { t0_ns: clock_ns(), .. };
    if !xport_write_all(sock, tc, target.https, req_wire[..]) { return -1; }
    if req_body.len > 0 && !xport_write_all(sock, tc, target.https, req_body) { return -1; }

    var up_hdrs: u8[>..] = [];
    var init_body: u8[>..] = [];
    let sc = read_upstream_head(sock, tc, target.https, up_hdrs, init_body);
    if sc <= 0 { return -1; }

    var up_ct: u8[>..] = [];
    let _ = find_header_val(up_hdrs[..], "Content-Type", up_ct);
    var up_te: u8[>..] = [];
    let _ = find_header_val(up_hdrs[..], "Transfer-Encoding", up_te);
    let is_chunked = kboot_http::find_fold(up_te[..], "chunked") >= 0;
    let is_sse = kboot_http::find_fold(up_ct[..], "text/event-stream") >= 0;

    if is_sse {
        var dec = ChunkDecoder { .. };
        var raw_in: u8[>..] = [];
        var decoded: u8[>..] = [];
        var line_buf: u8[>..] = [];
        var total_bytes: i64 = 0;
        if init_body.len > 0 {
            if is_chunked {
                raw_in.append(init_body[..]);
                let _ = decode_chunked_step(dec, raw_in, decoded);
            } else {
                decoded.append(init_body[..]);
            }
            if decoded.len > 0 {
                observe_sse_bytes(obs, line_buf, decoded[..]);
                total_bytes += decoded.len;
                decoded.clear();
            }
        }
        while !is_chunked || dec.state != 3 {
            var tmp: u8[>..] = [];
            let n = xport_read_some(sock, tc, target.https, tmp, 4096);
            if n <= 0 { break; }
            if is_chunked {
                raw_in.append(tmp[..]);
                if !decode_chunked_step(dec, raw_in, decoded) { break; }
            } else {
                decoded.append(tmp[..]);
            }
            if decoded.len > 0 {
                observe_sse_bytes(obs, line_buf, decoded[..]);
                total_bytes += decoded.len;
                decoded.clear();
            }
        }
        if line_buf.len > 0 { observe_sse_line(obs, line_buf[..]); }
        finalize_stream_stats(obs, sc, total_bytes, true, false, stats_out);
        return sc;
    }

    var body: u8[>..] = [];
    if init_body.len > 0 { body.append(init_body[..]); obs.first_tok_ns = clock_ns(); }
    while body.len < 33554432 {
        let n = xport_read_some(sock, tc, target.https, body, 16384);
        if n <= 0 { break; }
        if obs.first_tok_ns == 0 { obs.first_tok_ns = clock_ns(); }
    }
    var final_body: u8[>..] = [];
    if is_chunked {
        let _ = kboot_http::decode_chunked(body[..], final_body);
    } else {
        final_body.append(body[..]);
    }
    if final_body.len > 0 && final_body[0] == '{' {
        extract_usage(final_body[..], obs.prompt_tokens, obs.completion_tokens);
    }
    finalize_stream_stats(obs, sc, final_body.len, false, false, stats_out);
    return sc;
}

// Raw streaming proxy used by stack_web.k -> stack-models so /kstack/v1/* never buffers SSE!
fn forward_http_raw_stream(host: const u8[:], port: i32, method: const u8[:], target: const u8[:],
                           req_ct: const u8[:], extra_hdrs: const u8[:], req_body: const u8[:],
                           client_sock: i64, timeout_ms: i32,
                           resp: kboot_http::Response&) -> bool {
    if client_sock <= 0 { return false; }
    let sock = net::connect_tcp(host, port, 3000);
    if sock <= 0 { return false; }
    defer net::close(sock);
    let _ = net::set_timeout(sock, timeout_ms, timeout_ms);
    let _ = net::set_timeout(client_sock, 5000, timeout_ms);

    var req_wire: u8[>..] = [];
    format(req_wire, method, " ", target, " HTTP/1.1\r\n");
    format(req_wire, "Host: ", host, ":", port, "\r\n");
    req_wire.append("Connection: close\r\n");
    if req_ct.len > 0 { format(req_wire, "Content-Type: ", req_ct, "\r\n"); }
    if req_body.len > 0 || method == "POST" || method == "PUT" || method == "PATCH" {
        format(req_wire, "Content-Length: ", req_body.len, "\r\n");
    }
    if extra_hdrs.len > 0 {
        req_wire.append(extra_hdrs);
        if !ends_with(extra_hdrs, "\r\n") { req_wire.append("\r\n"); }
    }
    req_wire.append("\r\n");
    if !net::write_all(sock, req_wire[..]) { return false; }
    if req_body.len > 0 && !net::write_all(sock, req_body) { return false; }

    // Stream raw HTTP/1.1 response directly byte-for-byte (preserves status, headers, chunked SSE!).
    var buf: u8[>..] = [];
    let first_n = net::read(sock, buf, 4096);
    if first_n <= 0 { return false; }
    resp.streamed = true;
    resp.handled = true;
    if !net::write_all(client_sock, buf[..]) { return true; }
    loop {
        buf.clear();
        let n = net::read(sock, buf, 4096);
        if n <= 0 { break; }
        if !net::write_all(client_sock, buf[..]) { break; }
    }
    return true;
}

fn call_json(db: const kboot_orm::Db&, base_url: const u8[:], method: const u8[:],
             rel_path: const u8[:], body: const u8[:], timeout_ms: i32,
             resp_out: u8[>..]&, elapsed_ms: i64&) -> i32 {
    resp_out.clear();
    elapsed_ms = 0;
    var target = upstream_url::Target { .. };
    if !upstream_url::parse(base_url, true, target) { return -1; }
    if !host_allowed_by_policy(db, target.host[..]) { return -1; }
    let t0 = kboot_ddd::now_ms();
    var sc: i32 = -1;
    if target.https {
        var stats = StreamStats { .. };
        var rct: u8[>..] = [];
        sc = proxy_stream_to_client(db, base_url, method, rel_path, "application/json", "", body, -1, "", timeout_ms, false, stats, rct, resp_out);
    } else {
        var full_path: u8[>..] = [];
        build_full_path(target, rel_path, full_path);
        var rh: u8[>..] = [];
        sc = kboot_http::client_request(target.host[..], target.port, method, full_path[..],
            "application/json", "", body, timeout_ms, rh, resp_out);
    }
    let dt = kboot_ddd::now_ms() - t0;
    elapsed_ms = if dt < 1 { 1 } else { dt };
    return sc;
}

fn extract_usage(resp_json: const u8[:], ptok: i64&, ctok: i64&) {
    var nodes: json::Node[>..] = [];
    var arena: u8[>..]         = [];
    let root, jerr = json::parse(resp_json, nodes, arena);
    if jerr.len > 0 { return; }
    let usage = json::member(root, "usage");
    let p, pok = json::as_i64(json::member(usage, "prompt_tokens"));
    let c, cok = json::as_i64(json::member(usage, "completion_tokens"));
    if pok && p >= 0 { ptok = p; }
    if cok && c >= 0 { ctok = c; }
}
