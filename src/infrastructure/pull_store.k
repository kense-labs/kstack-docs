namespace pull_store;
import std;
import os;
import net;
import tls;
import json;
import kboot_ddd;
import kboot_orm;
import kboot_http;
import kboot_auth;
import src.domain.upstream_url;
import .platform_store;
import .upstream_client;

// Infrastructure Layer: Unified Pure-K HTTP/HTTPS Streaming Downloader, Pull Source Rules,
// Proxies, Sync Groups, and Credentials store (reused by OCI Registry v2 & Model Downloader).

struct ParsedUrl {
    https: bool      = false,
    host:  u8[..255] = "",
    port:  i32       = 80,
    path:  u8[..1023] = "/",
}

struct DownloadResult {
    status_code:      i32      = 0,
    total_bytes:      i64      = 0,
    downloaded_bytes: i64      = 0,
    resumed_from:     i64      = 0,
    cancelled:        bool     = false,
    sha256_hex:       u8[..64] = "",
    error_msg:        u8[..255] = "",
}

const B64_ALPHA: const u8[:] = "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/";

fn base64_encode(src: const u8[:], out: u8[>..]&) {
    var i: i64 = 0;
    while i < src.len {
        let b0: u32 = src[i];
        let has1 = i + 1 < src.len;
        let has2 = i + 2 < src.len;
        let b1: u32 = if has1 { src[i + 1] } else { 0 };
        let b2: u32 = if has2 { src[i + 2] } else { 0 };
        let v: u32 = (b0 << 16) | (b1 << 8) | b2;
        out.push(B64_ALPHA[((v >> 18) & 63) as i64]);
        out.push(B64_ALPHA[((v >> 12) & 63) as i64]);
        out.push(if has1 { B64_ALPHA[((v >> 6) & 63) as i64] } else { '=' });
        out.push(if has2 { B64_ALPHA[(v & 63) as i64] } else { '=' });
        i += 3;
    }
}

fn parse_url(raw: const u8[:], out: ParsedUrl&) -> bool {
    out = ParsedUrl { .. };
    var rest = trim(raw);
    if starts_with(rest, "https://") {
        out.https = true;
        out.port = 443;
        rest = rest[8..];
    } else if starts_with(rest, "wss://") {
        out.https = true;
        out.port = 443;
        rest = rest[6..];
    } else if starts_with(rest, "http://") {
        out.https = false;
        out.port = 80;
        rest = rest[7..];
    } else if starts_with(rest, "ws://") {
        out.https = false;
        out.port = 80;
        rest = rest[5..];
    } else {
        return false;
    }
    if find(rest, "\r") >= 0 || find(rest, "\n") >= 0 || find(rest, " ") >= 0 { return false; }
    let sl = find(rest, "/");
    let qm = find(rest, "?");
    let hm = find(rest, "#");
    var auth_end = rest.len;
    if sl >= 0 && sl < auth_end { auth_end = sl; }
    if qm >= 0 && qm < auth_end { auth_end = qm; }
    if hm >= 0 && hm < auth_end { auth_end = hm; }
    let auth = rest[..auth_end];
    let path = if sl >= 0 && sl == auth_end { rest[sl..] } else { "/" };
    if auth.len == 0 || auth.len > 255 || find(auth, "@") >= 0 { return false; }
    if auth[0] == '[' {
        let rb = find(auth, "]");
        if rb <= 1 { return false; }
        // Store bare IPv6 literal without brackets so net::resolve / connect_tcp / TLS SNI work cleanly.
        out.host = kboot_ddd::clip(auth[1..rb], 255);
        if rb + 1 < auth.len {
            if auth[rb + 1] != ':' { return false; }
            let pv, pok = parse_int(auth[rb + 2..], 10);
            if !pok || pv < 1 || pv > 65535 { return false; }
            out.port = pv as! i32;
        }
    } else {
        let col = find(auth, ":");
        if col > 0 {
            let pv, pok = parse_int(auth[col + 1..], 10);
            if !pok || pv < 1 || pv > 65535 { return false; }
            out.host = kboot_ddd::clip(auth[..col], 255);
            out.port = pv as! i32;
        } else {
            out.host = kboot_ddd::clip(auth, 255);
        }
    }
    out.path = kboot_ddd::clip(path, 1023);
    return out.host.len > 0;
}

fn resolve_redirect_url(base: const ParsedUrl&, loc: const u8[:], out: u8[>..]&) {
    out.clear();
    let t = trim(loc);
    if starts_with(t, "http://") || starts_with(t, "https://") {
        out.append(t);
        return;
    }
    out.append(if base.https { "https://" } else { "http://" });
    out.append(base.host[..]);
    if (base.https && base.port != 443) || (!base.https && base.port != 80) {
        format(out, ":", base.port);
    }
    if t.len == 0 || t[0] != '/' { out.push('/'); }
    out.append(t);
}

fn ensure_parent_dirs(path: const u8[:]) {
    var i: i64 = 1;
    while i < path.len {
        if path[i] == '/' {
            let _ = make_dir(path[..i]);
        }
        i += 1;
    }
}

fn sha256_file_into(path: const u8[:], st: kboot_auth::Sha256&) -> bool {
    return with_read_file(path) { read =>
        var buf: u8[>..] = [];
        while true {
            buf.clear();
            let n = read(buf, 65536);
            if n <= 0 { break; }
            kboot_auth::sha256_update(st, buf[..]);
        }
    };
}

fn sha256_file_hex(path: const u8[:], hex_out: u8[>..]&) -> bool {
    hex_out.clear();
    var st = kboot_auth::Sha256 { .. };
    if !sha256_file_into(path, st) { return false; }
    let dig = kboot_auth::sha256_final(st);
    kboot_auth::hex_encode(dig[..], hex_out);
    return true;
}

// Low-level transport helpers abstracting plain TCP and native TLS 1.2/1.3.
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

fn xport_read_some(sock: i64, tc: tls::Conn, use_tls: bool, out: u8[>..]&, max_n: i64, timeout_ms: i32) -> i64 {
    if !use_tls {
        let pr = net::poll_read(sock, timeout_ms);
        if pr <= 0 { return -2; }
        return net::read_some(sock, out, max_n);
    }
    while true {
        let n = tls::read_some(tc, out, max_n);
        if n >= 0 { return n; }
        if n == -2 || n == -3 {
            let ev: i32 = if n == -3 { 2 } else { 1 };
            let pr = net::poll_multi(sock, ev, 0, 0, timeout_ms);
            if pr <= 0 { return -2; }
            continue;
        }
        return -1;
    }
    return -1;
}

fn parse_status_and_headers(raw_hdr: const u8[:], status_out: i32&, hdrs_out: u8[>..]&) -> bool {
    hdrs_out.clear();
    let nl = find(raw_hdr, "\r\n");
    if nl < 12 { return false; }
    let sline = raw_hdr[..nl];
    let sp = find(sline, " ");
    if sp < 0 || sp + 4 > sline.len { return false; }
    let sc, ok = parse_int(sline[sp + 1..sp + 4], 10);
    if !ok { return false; }
    status_out = sc as! i32;
    hdrs_out.append(raw_hdr[nl + 2..]);
    return true;
}

fn check_outbound_allowed(db: const kboot_orm::Db&, url: const u8[:]) -> bool {
    var u = ParsedUrl { .. };
    if !parse_url(url, u) { return false; }
    if find(url, "\r") >= 0 || find(url, "\n") >= 0 { return false; }
    return upstream_client::host_allowed_by_policy(db, u.host[..]);
}

fn strip_auth_headers(headers: const u8[:], out: u8[>..]&) {
    out.clear();
    var pos: i64 = 0;
    while pos < headers.len {
        let cr = find(headers[pos..], "\r\n");
        let end = if cr >= 0 { pos + cr + 2 } else { headers.len };
        let line = headers[pos..end];
        let drop = kboot_http::find_fold(line, "authorization:") == 0 ||
                   kboot_http::find_fold(line, "cookie:") == 0 ||
                   kboot_http::find_fold(line, "proxy-authorization:") == 0;
        if !drop { out.append(line); }
        pos = end;
    }
}

// Perform HTTP/HTTPS request (GET/HEAD/POST/PUT) with automatic redirects (max 5).
fn http_request(db: const kboot_orm::Db&, method: const u8[:], url: const u8[:],
                extra_headers: const u8[:], body: const u8[:], timeout_ms: i32,
                resp_headers: u8[>..]&, resp_body: u8[>..]&) -> i32 {
    resp_headers.clear();
    resp_body.clear();
    var cur_url: u8[>..] = [];
    cur_url.append(url);
    var eff_hdrs: u8[>..] = [];
    eff_hdrs.append(extra_headers);
    var orig_u = ParsedUrl { .. };
    let has_orig = parse_url(url, orig_u);

    for _ in 6 {
        if !check_outbound_allowed(db, cur_url[..]) { return -403; }
        var u = ParsedUrl { .. };
        if !parse_url(cur_url[..], u) { return -400; }
        if has_orig && (u.host[..] != orig_u.host[..] || u.port != orig_u.port || u.https != orig_u.https) {
            var stripped: u8[>..] = [];
            strip_auth_headers(eff_hdrs[..], stripped);
            eff_hdrs.clear();
            eff_hdrs.append(stripped[..]);
        }
        // Post-resolution DNS SSRF check: resolve once, validate ALL resolved IPs, then connect directly to IP!
        var res_ip: u8[>..] = [];
        let res_rc = upstream_client::resolve_and_validate_ip(db, u.host[..], res_ip);
        if res_rc < 0 { return -403; }
        let sock = if res_rc > 0 && res_ip.len > 0 {
            net::connect_ip(res_ip[..], u.port, timeout_ms)
        } else {
            net::connect_tcp(u.host[..], u.port, timeout_ms)
        };
        if sock <= 0 { return -1; }
        defer net::close(sock);
        let _ = net::set_timeout(sock, timeout_ms, timeout_ms);

        var tc = tls::Conn { .. };
        if u.https {
            tc = tls::client_open(sock, u.host[..]);
            if !tls::conn_valid(tc) || tls::handshake(tc, timeout_ms) != 1 {
                tls::conn_close(tc, true);
                return -2;
            }
        }
        defer { if u.https { tls::conn_close(tc, false); } };

        var host_hdr: u8[>..] = [];
        upstream_url::format_host_header(u.host[..], u.port, u.https, host_hdr);
        var req: u8[>..] = [];
        format(req, method, " ", u.path[..], " HTTP/1.1\r\nHost: ", host_hdr[..]);
        req.append("\r\nUser-Agent: kstack-pure-k/1.0\r\nConnection: close\r\n");
        if eff_hdrs.len > 0 { req.append(eff_hdrs[..]); }
        if body.len > 0 { format(req, "Content-Length: ", body.len, "\r\n"); }
        req.append("\r\n");
        if body.len > 0 { req.append(body); }

        if !xport_write_all(sock, tc, u.https, req[..]) { return -3; }

        var raw: u8[>..] = [];
        var hdr_end: i64 = -1;
        while hdr_end < 0 && raw.len < 65536 {
            let before = raw.len;
            let n = xport_read_some(sock, tc, u.https, raw, 8192, timeout_ms);
            if n <= 0 { break; }
            let search_from = if before > 4 { before - 4 } else { 0 };
            let idx = find(raw[search_from..], "\r\n\r\n");
            if idx >= 0 { hdr_end = search_from + idx; }
        }
        if hdr_end < 0 { return -4; }

        var status: i32 = 0;
        var rhdrs: u8[>..] = [];
        if !parse_status_and_headers(raw[..hdr_end], status, rhdrs) { return -5; }

        // Handle redirects cleanly
        if (status == 301 || status == 302 || status == 303 || status == 307 || status == 308) {
            var loc: u8[>..] = [];
            if upstream_client::find_header_val(rhdrs[..], "Location", loc) && loc.len > 0 {
                var next_u: u8[>..] = [];
                resolve_redirect_url(u, loc[..], next_u);
                cur_url.clear();
                cur_url.append(next_u[..]);
                continue;
            }
        }

        resp_headers.append(rhdrs[..]);
        if method == "HEAD" { return status; }

        var te: u8[>..] = [];
        let is_chunked = upstream_client::find_header_val(rhdrs[..], "Transfer-Encoding", te) &&
                         kboot_http::find_fold(te[..], "chunked") >= 0;
        var cl_s: u8[>..] = [];
        var content_len: i64 = -1;
        if !is_chunked && upstream_client::find_header_val(rhdrs[..], "Content-Length", cl_s) {
            let v, ok = parse_int(cl_s[..], 10);
            if ok && v >= 0 { content_len = v; }
        }

        var body_in: u8[>..] = [];
        if raw.len > hdr_end + 4 { body_in.append(raw[hdr_end + 4..]); }
        var dec = upstream_client::ChunkDecoder { .. };

        if is_chunked {
            if body_in.len > 0 { let _ = upstream_client::decode_chunked_step(dec, body_in, resp_body); }
            while dec.state != 3 && resp_body.len < 33554432 {
                let n = xport_read_some(sock, tc, u.https, body_in, 16384, timeout_ms);
                if n <= 0 { break; }
                if !upstream_client::decode_chunked_step(dec, body_in, resp_body) { break; }
            }
        } else {
            resp_body.append(body_in[..]);
            while (content_len < 0 || resp_body.len < content_len) && resp_body.len < 33554432 {
                let n = xport_read_some(sock, tc, u.https, resp_body, 16384, timeout_ms);
                if n <= 0 { break; }
            }
            if content_len >= 0 && resp_body.len > content_len {
                var trimmed: u8[>..] = [];
                trimmed.append(resp_body[..content_len]);
                resp_body.clear();
                resp_body.append(trimmed[..]);
            }
        }
        return status;
    }
    return -6;
}

// Check if cancel was requested on either kstack_oci_pulls or kstack_model_downloads.
fn check_cancel_row(db: const kboot_orm::Db&, table: const u8[:], id: const u8[:]) -> bool {
    if table.len == 0 || id.len == 0 { return false; }
    let sql = if table == "oci" {
        "SELECT cancel_requested FROM kstack_oci_pulls WHERE id=?"
    } else {
        "SELECT cancel_requested FROM kstack_model_downloads WHERE id=?"
    };
    let st, err = kboot_orm::db_prepare(db, sql);
    if kboot_ddd::is_err(err) { return false; }
    defer kboot_orm::sqlite_finalize(st);
    if kboot_orm::sqlite_bind_text(st, 1, id) != 0 || kboot_orm::sqlite_step(st) != kboot_orm::SQLITE_ROW {
        return false;
    }
    return kboot_orm::sqlite_col_int(st, 0) != 0;
}

fn update_dl_progress(db: const kboot_orm::Db&, table: const u8[:], id: const u8[:],
                      base_done: i64, file_done: i64, total_bytes: i64) {
    if table.len == 0 || id.len == 0 { return; }
    let now = kboot_ddd::now_ms();
    let sql = if table == "oci" {
        "UPDATE kstack_oci_pulls SET downloaded_bytes=?,total_bytes=CASE WHEN ?>total_bytes THEN ? ELSE total_bytes END,updated_ms=? WHERE id=?"
    } else {
        "UPDATE kstack_model_downloads SET downloaded_bytes=?,total_bytes=CASE WHEN ?>total_bytes THEN ? ELSE total_bytes END,updated_ms=? WHERE id=?"
    };
    let st, err = kboot_orm::db_prepare(db, sql);
    if kboot_ddd::is_err(err) { return; }
    defer kboot_orm::sqlite_finalize(st);
    let _ = kboot_orm::sqlite_bind_int(st, 1, base_done + file_done);
    let _ = kboot_orm::sqlite_bind_int(st, 2, base_done + total_bytes);
    let _ = kboot_orm::sqlite_bind_int(st, 3, base_done + total_bytes);
    let _ = kboot_orm::sqlite_bind_int(st, 4, now);
    let _ = kboot_orm::sqlite_bind_text(st, 5, id);
    let _ = kboot_orm::sqlite_step(st);
}

// Stream HTTP/HTTPS object to `dest_path` using `.part` staging, Range resume,
// streaming SHA-256 verification, incremental progress updates, and live cancellation!
fn http_download_file(db: const kboot_orm::Db&, url: const u8[:], extra_headers: const u8[:],
                      dest_path: const u8[:], expected_sha256: const u8[:],
                      cancel_table: const u8[:], cancel_id: const u8[:], base_done: i64,
                      timeout_ms: i32, res: DownloadResult&) -> bool {
    res = DownloadResult { .. };
    ensure_parent_dirs(dest_path);
    let part_path = str(dest_path, ".part");

    var resume_off: i64 = 0;
    let pinfo, pex = os::lstat(part_path[..]);
    if pex && pinfo.kind == 1 && pinfo.size > 0 {
        resume_off = pinfo.size;
    }

    var cur_url: u8[>..] = [];
    cur_url.append(url);
    var eff_hdrs: u8[>..] = [];
    eff_hdrs.append(extra_headers);
    var orig_u = ParsedUrl { .. };
    let has_orig = parse_url(url, orig_u);

    for _ in 6 {
        if check_cancel_row(db, cancel_table, cancel_id) || is_cancelled() {
            res.cancelled = true;
            res.error_msg = "cancelled";
            return false;
        }
        if !check_outbound_allowed(db, cur_url[..]) {
            res.status_code = 403;
            res.error_msg = "blocked by outbound policy";
            return false;
        }
        var u = ParsedUrl { .. };
        if !parse_url(cur_url[..], u) {
            res.status_code = 400;
            res.error_msg = "invalid url";
            return false;
        }
        if has_orig && (u.host[..] != orig_u.host[..] || u.port != orig_u.port || u.https != orig_u.https) {
            var stripped: u8[>..] = [];
            strip_auth_headers(eff_hdrs[..], stripped);
            eff_hdrs.clear();
            eff_hdrs.append(stripped[..]);
        }
        let sock = net::connect_tcp(u.host[..], u.port, timeout_ms);
        if sock <= 0 {
            res.error_msg = "connect failed";
            return false;
        }
        defer net::close(sock);
        let _ = net::set_timeout(sock, timeout_ms, timeout_ms);

        var tc = tls::Conn { .. };
        if u.https {
            tc = tls::client_open(sock, u.host[..]);
            if !tls::conn_valid(tc) || tls::handshake(tc, timeout_ms) != 1 {
                tls::conn_close(tc, true);
                res.error_msg = "tls handshake failed";
                return false;
            }
        }
        defer { if u.https { tls::conn_close(tc, false); } };

        var req: u8[>..] = [];
        format(req, "GET ", u.path[..], " HTTP/1.1\r\nHost: ", u.host[..]);
        if (u.https && u.port != 443) || (!u.https && u.port != 80) { format(req, ":", u.port); }
        req.append("\r\nUser-Agent: kstack-pure-k/1.0\r\nConnection: close\r\n");
        if resume_off > 0 { format(req, "Range: bytes=", resume_off, "-\r\n"); }
        if eff_hdrs.len > 0 { req.append(eff_hdrs[..]); }
        req.append("\r\n");

        if !xport_write_all(sock, tc, u.https, req[..]) {
            res.error_msg = "write request failed";
            return false;
        }

        var raw: u8[>..] = [];
        var hdr_end: i64 = -1;
        while hdr_end < 0 && raw.len < 65536 {
            let before = raw.len;
            let n = xport_read_some(sock, tc, u.https, raw, 8192, timeout_ms);
            if n <= 0 { break; }
            let sf = if before > 4 { before - 4 } else { 0 };
            let idx = find(raw[sf..], "\r\n\r\n");
            if idx >= 0 { hdr_end = sf + idx; }
        }
        if hdr_end < 0 {
            res.error_msg = "invalid http response";
            return false;
        }

        var status: i32 = 0;
        var rhdrs: u8[>..] = [];
        if !parse_status_and_headers(raw[..hdr_end], status, rhdrs) {
            res.error_msg = "bad status line";
            return false;
        }
        res.status_code = status;

        if status == 301 || status == 302 || status == 303 || status == 307 || status == 308 {
            var loc: u8[>..] = [];
            if upstream_client::find_header_val(rhdrs[..], "Location", loc) && loc.len > 0 {
                var next_u: u8[>..] = [];
                resolve_redirect_url(u, loc[..], next_u);
                cur_url.clear(); cur_url.append(next_u[..]);
                continue;
            }
        }

        // Handle 416 Range Not Satisfiable (already complete or stale .part)
        if status == 416 && resume_off > 0 {
            let _ = delete_file(part_path[..]);
            resume_off = 0;
            continue;
        }
        if status != 200 && status != 206 {
            res.error_msg = kboot_ddd::clip(str("http status ", status)[..], 255);
            return false;
        }

        var sha = kboot_auth::Sha256 { .. };
        var written: i64 = 0;
        if status == 206 && resume_off > 0 {
            res.resumed_from = resume_off;
            written = resume_off;
            if !sha256_file_into(part_path[..], sha) {
                res.error_msg = "failed reading partial file for resume";
                return false;
            }
        } else {
            resume_off = 0;
            if !write_file(part_path[..], "") {
                res.error_msg = "cannot create partial file";
                return false;
            }
        }
        var disk_buf: u8[>..] = [];

        var te: u8[>..] = [];
        let is_chunked = upstream_client::find_header_val(rhdrs[..], "Transfer-Encoding", te) &&
                         kboot_http::find_fold(te[..], "chunked") >= 0;
        var cl_s: u8[>..] = [];
        var rem_len: i64 = -1;
        if !is_chunked && upstream_client::find_header_val(rhdrs[..], "Content-Length", cl_s) {
            let v, ok = parse_int(cl_s[..], 10);
            if ok && v >= 0 { rem_len = v; }
        }
        res.total_bytes = if rem_len >= 0 { written + rem_len } else { written };

        var in_buf: u8[>..] = [];
        if raw.len > hdr_end + 4 { in_buf.append(raw[hdr_end + 4..]); }
        var dec = upstream_client::ChunkDecoder { .. };
        var dec_out: u8[>..] = [];
        var last_prog_ms = kboot_ddd::now_ms();

        while true {
            if check_cancel_row(db, cancel_table, cancel_id) || is_cancelled() {
                if disk_buf.len > 0 { let _ = append_file(part_path[..], disk_buf[..]); disk_buf.clear(); }
                res.cancelled = true;
                res.downloaded_bytes = written;
                res.error_msg = "cancelled";
                return false;
            }
            if in_buf.len > 0 {
                if is_chunked {
                    dec_out.clear();
                    if !upstream_client::decode_chunked_step(dec, in_buf, dec_out) {
                        res.error_msg = "chunk decode error";
                        return false;
                    }
                    if dec_out.len > 0 {
                        disk_buf.append(dec_out[..]);
                        if disk_buf.len >= 524288 {
                            if !append_file(part_path[..], disk_buf[..]) { res.error_msg = "disk write error"; return false; }
                            disk_buf.clear();
                        }
                        kboot_auth::sha256_update(sha, dec_out[..]);
                        written += dec_out.len;
                    }
                } else {
                    var take = in_buf.len;
                    if rem_len >= 0 && written - res.resumed_from + take > rem_len {
                        take = rem_len - (written - res.resumed_from);
                    }
                    if take > 0 {
                        disk_buf.append(in_buf[..take]);
                        if disk_buf.len >= 524288 {
                            if !append_file(part_path[..], disk_buf[..]) { res.error_msg = "disk write error"; return false; }
                            disk_buf.clear();
                        }
                        kboot_auth::sha256_update(sha, in_buf[..take]);
                        written += take;
                    }
                    in_buf.clear();
                }
                let now_p = kboot_ddd::now_ms();
                if now_p - last_prog_ms >= 80 {
                    if disk_buf.len > 0 {
                        if !append_file(part_path[..], disk_buf[..]) { res.error_msg = "disk write error"; return false; }
                        disk_buf.clear();
                    }
                    last_prog_ms = now_p;
                    update_dl_progress(db, cancel_table, cancel_id, base_done, written, res.total_bytes);
                }
            }
            if is_chunked && dec.state == 3 { break; }
            if !is_chunked && rem_len >= 0 && (written - res.resumed_from) >= rem_len { break; }

            let n = xport_read_some(sock, tc, u.https, in_buf, 32768, timeout_ms);
            if n == 0 { break; }
            if n < 0 {
                if disk_buf.len > 0 { let _ = append_file(part_path[..], disk_buf[..]); disk_buf.clear(); }
                res.downloaded_bytes = written;
                res.error_msg = "read stream error";
                return false;
            }
        }
        if disk_buf.len > 0 {
            if !append_file(part_path[..], disk_buf[..]) { res.error_msg = "disk write error"; return false; }
            disk_buf.clear();
        }

        if !is_chunked && rem_len >= 0 && (written - res.resumed_from) < rem_len {
            res.downloaded_bytes = written;
            res.error_msg = "truncated download";
            return false;
        }

        var got_hex: u8[>..] = [];
        let dig = kboot_auth::sha256_final(sha);
        kboot_auth::hex_encode(dig[..], got_hex);
        res.sha256_hex = kboot_ddd::clip(got_hex[..], 64);
        res.downloaded_bytes = written;
        if res.total_bytes < written { res.total_bytes = written; }

        if expected_sha256.len > 0 {
            let want = if starts_with(expected_sha256, "sha256:") { expected_sha256[7..] } else { expected_sha256 };
            if !kboot_http::eq_fold(got_hex[..], want) {
                let _ = delete_file(part_path[..]);
                res.error_msg = kboot_ddd::clip(str("sha256 mismatch: expected ", want, " got ", got_hex[..])[..], 255);
                return false;
            }
        }

        if !rename_file(part_path[..], dest_path) {
            res.error_msg = "atomic rename failed";
            return false;
        }
        update_dl_progress(db, cancel_table, cancel_id, base_done, written, res.total_bytes);
        return true;
    }
    res.error_msg = "too many redirects";
    return false;
}

// ---- Pull Source Rules, Proxies, Sync Groups & Credentials Resolution ----

// Match an enabled `source_rule` matching `match_key` (e.g. "huggingface", "modelscope", "ghcr.io", "docker.io").
// Returns mirror base URL (e.g. "http://127.0.0.1:9100") if found.
fn resolve_source_mirror(db: const kboot_orm::Db&, match_key: const u8[:], mirror_out: u8[>..]&) -> bool {
    mirror_out.clear();
    let st, err = kboot_orm::db_prepare(db,
        "SELECT name,config_json FROM kstack_pull_rules WHERE kind='source_rule' AND enabled=1 ORDER BY priority ASC,updated_ms DESC");
    if kboot_ddd::is_err(err) { return false; }
    defer kboot_orm::sqlite_finalize(st);
    while kboot_orm::sqlite_step(st) == kboot_orm::SQLITE_ROW {
        var nm: u8[>..] = []; var cfg: u8[>..] = [];
        kboot_orm::stmt_text(st, 0, nm);
        kboot_orm::stmt_text(st, 1, cfg);
        var jn: json::Node[>..] = []; var ja: u8[>..] = [];
        let root, je = json::parse(cfg[..], jn, ja);
        if je.len > 0 { continue; }
        var src: u8[>..] = []; var mir: u8[>..] = [];
        platform_store::jstr(root, "source", "", src);
        if src.len == 0 { platform_store::jstr(root, "match", "", src); }
        if src.len == 0 { platform_store::jstr(root, "registry", "", src); }
        platform_store::jstr(root, "mirror", "", mir);
        if mir.len == 0 { platform_store::jstr(root, "endpoint", "", mir); }
        if mir.len == 0 { platform_store::jstr(root, "base_url", "", mir); }
        if mir.len == 0 { continue; }
        let matched = src[..] == "*" || kboot_http::eq_fold(src[..], match_key) ||
                      (src.len == 0 && kboot_http::find_fold(nm[..], match_key) >= 0);
        if matched {
            mirror_out.append(mir[..]);
            while mirror_out.len > 1 && mirror_out[mirror_out.len - 1] == '/' {
                var t: u8[>..] = []; t.append(mirror_out[..mirror_out.len - 1]);
                mirror_out.clear(); mirror_out.append(t[..]);
            }
            return true;
        }
    }
    return false;
}

// Resolve `Authorization: ...` header line (ending with \r\n) from enabled `credential` pull rules.
fn build_auth_header_from_cred_node(root: json::Node?, hdr_out: u8[>..]&) -> bool {
    hdr_out.clear();
    if root == null { return false; }
    var tok: u8[>..] = []; var usr: u8[>..] = []; var pwd: u8[>..] = [];
    platform_store::jstr(root, "token", "", tok);
    if tok.len == 0 { platform_store::jstr(root, "secret", "", tok); }
    if tok.len == 0 {
        var scip: u8[>..] = [];
        platform_store::jstr(root, "secret_cipher", "", scip);
        if scip.len > 0 { let _ = platform_store::open_go_cipher(scip[..], tok); }
    }
    platform_store::jstr(root, "username", "", usr);
    platform_store::jstr(root, "password", "", pwd);
    if tok.len > 0 && usr.len == 0 {
        format(hdr_out, "Authorization: Bearer ", tok[..], "\r\n");
        return true;
    }
    if usr.len > 0 {
        let eff_pwd: const u8[:] = if pwd.len > 0 { pwd[..] } else { tok[..] };
        var b64: u8[>..] = [];
        base64_encode(str(usr[..], ":", eff_pwd)[..], b64);
        format(hdr_out, "Authorization: Basic ", b64[..], "\r\n");
        return true;
    }
    return false;
}

fn mask_proxy_url(raw: const u8[:], out: u8[>..]&) {
    out.clear();
    let sch = find(raw, "://");
    if sch < 0 { out.append(raw); return; }
    let rest = raw[sch + 3..];
    let sl = find(rest, "/");
    let auth_host = if sl >= 0 { rest[..sl] } else { rest };
    let at = find(auth_host, "@");
    if at < 0 { out.append(raw); return; }
    out.append(raw[..sch + 3]);
    out.append(rest[at + 1..]);
}

fn resolve_auth_header(db: const kboot_orm::Db&, target: const u8[:], hdr_out: u8[>..]&) -> bool {
    hdr_out.clear();
    let st, err = kboot_orm::db_prepare(db,
        "SELECT name,config_json FROM kstack_pull_rules WHERE kind='credential' AND enabled=1 ORDER BY priority ASC,updated_ms DESC");
    if kboot_ddd::is_err(err) { return false; }
    defer kboot_orm::sqlite_finalize(st);
    while kboot_orm::sqlite_step(st) == kboot_orm::SQLITE_ROW {
        var nm: u8[>..] = []; var cfg_raw: u8[>..] = []; var cfg: u8[>..] = [];
        kboot_orm::stmt_text(st, 0, nm);
        kboot_orm::stmt_text(st, 1, cfg_raw);
        platform_store::open_secret(cfg_raw[..], cfg);
        var jn: json::Node[>..] = []; var ja: u8[>..] = [];
        let root, je = json::parse(cfg[..], jn, ja);
        if je.len > 0 { continue; }
        var host: u8[>..] = []; var prov: u8[>..] = [];
        platform_store::jstr(root, "host", "", host);
        platform_store::jstr(root, "provider", "", prov);
        if host.len == 0 { platform_store::jstr(root, "registry", "", host); }
        let hit = host[..] == "*" || kboot_http::eq_fold(host[..], target) ||
                  kboot_http::eq_fold(prov[..], target) ||
                  (host.len > 0 && kboot_http::find_fold(target, host[..]) >= 0);
        if !hit { continue; }
        if build_auth_header_from_cred_node(root, hdr_out) { return true; }
    }
    return false;
}

// ---- REST CRUD for /api/v1/pull/* ----

fn append_rule_json(rid: i64, id: const u8[:], kind: const u8[:], kd: const u8[:], nm: const u8[:],
                    cfg: const u8[:], en: bool, prio: i64, upd: i64, pos: i64,
                    mask_secrets: bool, node_cnt: i64, out: u8[>..]&) {
    var jn: json::Node[>..] = []; var ja: u8[>..] = [];
    let r, je = json::parse(cfg, jn, ja);
    format(out, "{\"id\":", rid, ",\"rule_id\":"); json::format_string(out, id);
    format(out, ",\"position\":", pos);
    if mask_secrets {
        var host: u8[>..] = []; var prov: u8[>..] = []; var usr: u8[>..] = [];
        if je.len == 0 {
            platform_store::jstr(r, "host", "", host);
            platform_store::jstr(r, "provider", "", prov);
            platform_store::jstr(r, "username", "", usr);
        }
        out.append(",\"kind\":"); json::format_string(out, kd);
        out.append(",\"name\":"); json::format_string(out, nm);
        out.append(",\"host\":"); json::format_string(out, host[..]);
        out.append(",\"provider\":"); json::format_string(out, prov[..]);
        out.append(",\"username\":"); json::format_string(out, usr[..]);
        out.append(",\"has_secret\":true");
    } else if kind == "source_rule" {
        var mtch: u8[>..] = []; var note: u8[>..] = []; var mir: u8[>..] = [];
        var allow_up = true; var ctrl_p = false;
        if je.len == 0 {
            platform_store::jstr(r, "match", "", mtch);
            platform_store::jstr(r, "note", "", note);
            platform_store::jstr(r, "mirror", "", mir);
            allow_up = platform_store::jbool(r, "allow_upstream", true);
            ctrl_p = platform_store::jbool(r, "control_plane", false);
        }
        if mtch.len == 0 { mtch.append(nm); }
        let rk = if starts_with(mtch[..], "http://") || starts_with(mtch[..], "https://") { "url" } else { "image" };
        out.append(",\"kind\":"); json::format_string(out, rk);
        out.append(",\"name\":"); json::format_string(out, nm);
        out.append(",\"match\":"); json::format_string(out, mtch[..]);
        out.append(",\"endpoints\":[");
        var ep_first = true;
        if je.len == 0 {
            let eps = json::member(r, "endpoints");
            if eps != null {
                json::each(eps) { item =>
                    let s, ok = json::as_string(item);
                    if ok && s.len > 0 {
                        if !ep_first { out.push(','); }
                        ep_first = false;
                        json::format_string(out, s);
                    }
                };
            }
        }
        if ep_first && mir.len > 0 { json::format_string(out, mir[..]); }
        out.append("],\"allow_upstream\":"); out.append(if allow_up { "true" } else { "false" });
        out.append(",\"control_plane\":"); out.append(if ctrl_p { "true" } else { "false" });
        out.append(",\"note\":"); json::format_string(out, note[..]);
        out.append(",\"node_requirements\":{},\"matched_nodes\":0");
    } else if kind == "proxy" {
        var hp: u8[>..] = []; var hsp: u8[>..] = []; var np: u8[>..] = []; var usr: u8[>..] = []; var note: u8[>..] = [];
        var ctrl_p = false; var has_pw = false;
        if je.len == 0 {
            platform_store::jstr(r, "http_proxy", "", hp);
            platform_store::jstr(r, "https_proxy", "", hsp);
            platform_store::jstr(r, "no_proxy", "", np);
            platform_store::jstr(r, "username", "", usr);
            platform_store::jstr(r, "note", "", note);
            ctrl_p = platform_store::jbool(r, "control_plane", false);
            var pw: u8[>..] = []; platform_store::jstr(r, "password", "", pw);
            has_pw = pw.len > 0;
        }
        var hp_m: u8[>..] = []; var hsp_m: u8[>..] = [];
        mask_proxy_url(hp[..], hp_m);
        mask_proxy_url(hsp[..], hsp_m);
        out.append(",\"kind\":"); json::format_string(out, kd);
        out.append(",\"name\":"); json::format_string(out, nm);
        out.append(",\"http_proxy\":"); json::format_string(out, hp_m[..]);
        out.append(",\"https_proxy\":"); json::format_string(out, hsp_m[..]);
        out.append(",\"no_proxy\":"); json::format_string(out, np[..]);
        out.append(",\"username\":"); json::format_string(out, usr[..]);
        out.append(",\"has_password\":"); out.append(if has_pw { "true" } else { "false" });
        out.append(",\"control_plane\":"); out.append(if ctrl_p { "true" } else { "false" });
        out.append(",\"note\":"); json::format_string(out, note[..]);
        out.append(",\"node_requirements\":{},\"matched_nodes\":0");
    } else if kind == "sync_group" {
        let rlim = if je.len == 0 { platform_store::ji64(r, "rate_limit_kib_s", 0) } else { 0 };
        out.append(",\"kind\":"); json::format_string(out, kd);
        out.append(",\"name\":"); json::format_string(out, nm);
        format(out, ",\"node_requirements\":{},\"rate_limit_kib_s\":", rlim, ",\"matched_nodes\":", node_cnt);
    } else {
        out.append(",\"kind\":"); json::format_string(out, kd);
        out.append(",\"name\":"); json::format_string(out, nm);
        out.append(",\"config\":{}");
    }
    format(out, ",\"enabled\":", if en { "true" } else { "false" }, ",\"priority\":", prio, ",\"updated_ms\":", upd, "}");
}

fn list_rules_by_kind(db: const kboot_orm::Db&, kind: const u8[:], mask_secrets: bool, out: u8[>..]&) -> i32 {
    out.append("{\"items\":[");
    let st, err = kboot_orm::db_prepare(db,
        "SELECT rowid,id,kind,name,config_json,enabled,priority,updated_ms FROM kstack_pull_rules WHERE kind=? ORDER BY priority ASC,updated_ms DESC");
    let node_cnt = platform_store::scalar_i64(db, "SELECT count(*) FROM nodes");
    var first = true;
    var pos: i64 = 0;
    if !kboot_ddd::is_err(err) {
        defer kboot_orm::sqlite_finalize(st);
        let _ = kboot_orm::sqlite_bind_text(st, 1, kind);
        while kboot_orm::sqlite_step(st) == kboot_orm::SQLITE_ROW {
            if !first { out.push(','); }
            first = false;
            pos += 1;
            let rid = kboot_orm::sqlite_col_int(st, 0);
            var id: u8[>..] = []; var kd: u8[>..] = []; var nm: u8[>..] = []; var cfg_raw: u8[>..] = []; var cfg: u8[>..] = [];
            kboot_orm::stmt_text(st, 1, id);
            kboot_orm::stmt_text(st, 2, kd);
            kboot_orm::stmt_text(st, 3, nm);
            kboot_orm::stmt_text(st, 4, cfg_raw);
            platform_store::open_secret(cfg_raw[..], cfg);
            let en = kboot_orm::sqlite_col_int(st, 5) != 0;
            let prio = kboot_orm::sqlite_col_int(st, 6);
            let upd = kboot_orm::sqlite_col_int(st, 7);
            append_rule_json(rid, id[..], kind, kd[..], nm[..], cfg[..], en, prio, upd, pos, mask_secrets, node_cnt, out);
        }
    }
    out.append("]}");
    return 200;
}

fn resolve_rule_text_id(db: const kboot_orm::Db&, kind: const u8[:], id_in: const u8[:], out: u8[>..]&) {
    out.clear();
    if id_in.len == 0 { return; }
    let n, ok = parse_int(id_in, 10);
    if ok && n > 0 {
        let q, qe = kboot_orm::db_prepare(db, "SELECT id FROM kstack_pull_rules WHERE rowid=? AND kind=? LIMIT 1");
        if !kboot_ddd::is_err(qe) {
            defer kboot_orm::sqlite_finalize(q);
            if kboot_orm::sqlite_bind_int(q, 1, n) == 0 && kboot_orm::sqlite_bind_text(q, 2, kind) == 0 && kboot_orm::sqlite_step(q) == kboot_orm::SQLITE_ROW {
                kboot_orm::stmt_text(q, 0, out);
                return;
            }
        }
    }
    out.append(id_in);
}

fn upsert_rule(db: const kboot_orm::Db&, kind: const u8[:], id_in: const u8[:],
               root: json::Node?, raw_body: const u8[:], out: u8[>..]&) -> i32 {
    var id: u8[>..] = [];
    if id_in.len > 0 { resolve_rule_text_id(db, kind, id_in, id); }
    else { platform_store::jstr(root, "id", "", id); }
    if id.len == 0 {
        if !platform_store::rand_id("pull", id) { return 503; }
    }
    var nm: u8[>..] = []; platform_store::jstr(root, "name", "", nm);
    if nm.len == 0 { nm.append(id[..]); }
    var cfg: u8[>..] = []; platform_store::jstr(root, "config_json", "", cfg);
    if cfg.len == 0 {
        // Store the JSON request object itself as config_json so Go UI flat payloads work seamlessly!
        if raw_body.len > 0 && raw_body[0] == '{' { cfg.append(raw_body); }
        else { cfg.append("{}"); }
    }
    let en = if platform_store::jbool(root, "enabled", true) { 1 } else { 0 };
    let prio = platform_store::ji64(root, "priority", 100);
    let now = kboot_ddd::now_ms();
    let st, err = kboot_orm::db_prepare(db, """
        INSERT INTO kstack_pull_rules(id,kind,name,config_json,enabled,priority,updated_ms)
        VALUES(?,?,?,?,?,?,?)
        ON CONFLICT(id) DO UPDATE SET name=excluded.name,config_json=excluded.config_json,enabled=excluded.enabled,priority=excluded.priority,updated_ms=excluded.updated_ms
        """);
    if kboot_ddd::is_err(err) { return 503; }
    defer kboot_orm::sqlite_finalize(st);
    let _ = kboot_orm::sqlite_bind_text(st, 1, id[..]);
    let _ = kboot_orm::sqlite_bind_text(st, 2, kind);
    let _ = kboot_orm::sqlite_bind_text(st, 3, nm[..]);
    var cfg_store: u8[>..] = [];
    if kind == "credential" || kind == "proxy" {
        if !platform_store::seal_secret_checked(cfg[..], cfg_store) { return 503; }
    } else {
        cfg_store.append(cfg[..]);
    }
    let _ = kboot_orm::sqlite_bind_text(st, 4, cfg_store[..]);
    let _ = kboot_orm::sqlite_bind_int(st, 5, en);
    let _ = kboot_orm::sqlite_bind_int(st, 6, prio);
    let _ = kboot_orm::sqlite_bind_int(st, 7, now);
    if kboot_orm::sqlite_step(st) != kboot_orm::SQLITE_DONE { return 503; }
    var rid: i64 = 0;
    {
        let rq, re = kboot_orm::db_prepare(db, "SELECT rowid FROM kstack_pull_rules WHERE id=? LIMIT 1");
        if !kboot_ddd::is_err(re) {
            defer kboot_orm::sqlite_finalize(rq);
            if kboot_orm::sqlite_bind_text(rq, 1, id[..]) == 0 && kboot_orm::sqlite_step(rq) == kboot_orm::SQLITE_ROW {
                rid = kboot_orm::sqlite_col_int(rq, 0);
            }
        }
    }
    let node_cnt = platform_store::scalar_i64(db, "SELECT count(*) FROM nodes");
    append_rule_json(rid, id[..], kind, kind, nm[..], cfg[..], en != 0, prio, now, 1, kind == "credential", node_cnt, out);
    return 200;
}

fn reorder_rules(db: const kboot_orm::Db&, kind: const u8[:], root: json::Node?, out: u8[>..]&) -> i32 {
    let ids = json::member(root, "ids");
    var updated: i64 = 0;
    if ids != null {
        var cur = ids.first;
        var pos: i64 = 1;
        while cur != null {
            let s, ok = json::as_string(cur);
            let n, nok = json::as_i64(cur);
            if (ok && s.len > 0) || (nok && n > 0) {
                var tid: u8[>..] = [];
                if ok && s.len > 0 { resolve_rule_text_id(db, kind, s, tid); }
                else { resolve_rule_text_id(db, kind, str(n)[..], tid); }
                let st, err = kboot_orm::db_prepare(db, "UPDATE kstack_pull_rules SET priority=? WHERE id=? AND kind=?");
                if !kboot_ddd::is_err(err) {
                    defer kboot_orm::sqlite_finalize(st);
                    let _ = kboot_orm::sqlite_bind_int(st, 1, pos * 10);
                    let _ = kboot_orm::sqlite_bind_text(st, 2, tid[..]);
                    let _ = kboot_orm::sqlite_bind_text(st, 3, kind);
                    let _ = kboot_orm::sqlite_step(st);
                    updated += 1;
                }
                pos += 1;
            }
            cur .= cur.next;
        }
    }
    format(out, "{\"updated\":", updated, "}");
    return 200;
}

fn delete_rule(db: const kboot_orm::Db&, kind: const u8[:], id: const u8[:], out: u8[>..]&) -> i32 {
    var tid: u8[>..] = [];
    resolve_rule_text_id(db, kind, id, tid);
    let st, err = kboot_orm::db_prepare(db, "DELETE FROM kstack_pull_rules WHERE id=? AND kind=?");
    if !kboot_ddd::is_err(err) {
        defer kboot_orm::sqlite_finalize(st);
        let _ = kboot_orm::sqlite_bind_text(st, 1, tid[..]);
        let _ = kboot_orm::sqlite_bind_text(st, 2, kind);
        let _ = kboot_orm::sqlite_step(st);
    }
    out.append("{\"deleted\":true}");
    return 200;
}

fn test_endpoint_live(db: const kboot_orm::Db&, url: const u8[:], auth_hdr: const u8[:], out: u8[>..]&) -> i32 {
    if url.len == 0 {
        out.append("{\"ok\":false,\"status_code\":0,\"error\":\"url is required\"}");
        return 400;
    }
    let t0 = kboot_ddd::now_ms();
    var rh: u8[>..] = []; var rb: u8[>..] = [];
    let sc = http_request(db, "GET", url, auth_hdr, "", 5000, rh, rb);
    let dt = kboot_ddd::now_ms() - t0;
    let ok = sc >= 200 && sc < 400;
    out.append("{\"ok\":"); out.append(if ok { "true" } else { "false" });
    format(out, ",\"status_code\":", if sc > 0 { sc } else { 0 }, ",\"latency_ms\":", dt, "}");
    return 200;
}

fn query_param_val(query: const u8[:], key: const u8[:], out: u8[>..]&) -> bool {
    out.clear();
    var pos: i64 = 0;
    while pos < query.len {
        let amp = find(query[pos..], "&");
        let end = if amp < 0 { query.len } else { pos + amp };
        let part = query[pos..end];
        let eq = find(part, "=");
        if eq > 0 && part[..eq] == key {
            out.append(part[eq + 1..]);
            return true;
        }
        pos = end + 1;
    }
    return false;
}

fn handle_pull_rest(db: const kboot_orm::Db&, method: const u8[:], sub: const u8[:], query: const u8[:],
                    root: json::Node?, raw_body: const u8[:], out: u8[>..]&) -> i32 {
    if !starts_with(sub, "/pull/") { return 0; }

    // Removed legacy registry-credentials -> 410 Gone (matching Go registryCredentialsRemoved)
    if starts_with(sub, "/pull/registry-credentials") {
        out.append("{\"code\":\"GONE\",\"error\":\"registry-credentials moved to /api/v1/pull/credentials\"}");
        return 410;
    }
    if sub == "/pull/metadata-sources" && method == "GET" {
        var src: u8[>..] = [];
        let _ = query_param_val(query, "source", src);
        if src[..] != "huggingface" && src[..] != "modelscope" {
            out.append("{\"code\":\"INVALID_ARGUMENT\",\"error\":\"source must be huggingface or modelscope\",\"params\":{\"field\":\"source\"}}");
            return 400;
        }
        out.append("{\"source\":"); json::format_string(out, src[..]);
        out.append(",\"bases\":[");
        var first = true;
        let q, qe = kboot_orm::db_prepare(db, "SELECT config_json FROM kstack_pull_rules WHERE kind='source_rule' AND enabled=1 ORDER BY priority ASC,updated_ms DESC");
        if !kboot_ddd::is_err(qe) {
            defer kboot_orm::sqlite_finalize(q);
            while kboot_orm::sqlite_step(q) == kboot_orm::SQLITE_ROW {
                var c_raw: u8[>..] = []; kboot_orm::stmt_text(q, 0, c_raw);
                var cjn: json::Node[>..] = []; var cja: u8[>..] = [];
                let cr, cje = json::parse(c_raw[..], cjn, cja);
                if cje.len != 0 { continue; }
                var mtch: u8[>..] = []; platform_store::jstr(cr, "match", "", mtch);
                if mtch.len == 0 { platform_store::jstr(cr, "pattern", "", mtch); }
                let is_hf = src[..] == "huggingface" && (kboot_http::find_fold(mtch[..], "huggingface") >= 0 || mtch[..] == "*");
                let is_ms = src[..] == "modelscope" && (kboot_http::find_fold(mtch[..], "modelscope") >= 0 || mtch[..] == "*");
                if !is_hf && !is_ms { continue; }
                let eps = json::member(cr, "endpoints");
                var added_ep = false;
                if eps != null {
                    json::each(eps) { item =>
                        let s, ok = json::as_string(item);
                        if ok && s.len > 0 {
                            if !first { out.push(','); }
                            first = false; added_ep = true;
                            json::format_string(out, s);
                        }
                    };
                }
                if !added_ep {
                    var mir: u8[>..] = []; platform_store::jstr(cr, "mirror", "", mir);
                    if mir.len == 0 { platform_store::jstr(cr, "endpoint", "", mir); }
                    if mir.len > 0 {
                        if !first { out.push(','); }
                        first = false;
                        json::format_string(out, mir[..]);
                    }
                }
            }
        }
        if !first { out.push(','); }
        json::format_string(out, if src[..] == "huggingface" { "https://huggingface.co" } else { "https://modelscope.cn" });
        out.append("]}");
        return 200;
    }

    // Source rules
    if sub == "/pull/source-rules" {
        if method == "POST" { return upsert_rule(db, "source_rule", "", root, raw_body, out); }
        return list_rules_by_kind(db, "source_rule", false, out);
    }
    if sub == "/pull/source-rules/order" && method == "PUT" { return reorder_rules(db, "source_rule", root, out); }
    if sub == "/pull/source-rules/test" && method == "POST" {
        var u: u8[>..] = []; platform_store::jstr(root, "mirror", "", u);
        if u.len == 0 { platform_store::jstr(root, "url", "", u); }
        if u.len == 0 { platform_store::jstr(root, "endpoint", "", u); }
        return test_endpoint_live(db, u[..], "", out);
    }
    if starts_with(sub, "/pull/source-rules/") {
        let id = sub[19..];
        if method == "DELETE" { return delete_rule(db, "source_rule", id, out); }
        if method == "PUT" { return upsert_rule(db, "source_rule", id, root, raw_body, out); }
    }

    // Proxies
    if sub == "/pull/proxies" {
        if method == "POST" { return upsert_rule(db, "proxy", "", root, raw_body, out); }
        return list_rules_by_kind(db, "proxy", false, out);
    }
    if sub == "/pull/proxies/order" && method == "PUT" { return reorder_rules(db, "proxy", root, out); }
    if starts_with(sub, "/pull/proxies/") {
        let id = sub[14..];
        if method == "DELETE" { return delete_rule(db, "proxy", id, out); }
        if method == "PUT" { return upsert_rule(db, "proxy", id, root, raw_body, out); }
    }

    // Sync groups
    if sub == "/pull/sync-groups" {
        if method == "POST" { return upsert_rule(db, "sync_group", "", root, raw_body, out); }
        return list_rules_by_kind(db, "sync_group", false, out);
    }
    if starts_with(sub, "/pull/sync-groups/") {
        let id = sub[18..];
        if method == "DELETE" { return delete_rule(db, "sync_group", id, out); }
        if method == "PUT" { return upsert_rule(db, "sync_group", id, root, raw_body, out); }
    }

    // Credentials
    if sub == "/pull/credentials" {
        if method == "POST" { return upsert_rule(db, "credential", "", root, raw_body, out); }
        return list_rules_by_kind(db, "credential", true, out);
    }
    if starts_with(sub, "/pull/credentials/") && ends_with(sub, "/test") && method == "POST" {
        let id = sub[18..sub.len - 5];
        var tid: u8[>..] = [];
        resolve_rule_text_id(db, "credential", id, tid);
        let st, err = kboot_orm::db_prepare(db, "SELECT config_json FROM kstack_pull_rules WHERE id=? AND kind='credential'");
        if kboot_ddd::is_err(err) { return 503; }
        defer kboot_orm::sqlite_finalize(st);
        if kboot_orm::sqlite_bind_text(st, 1, tid[..]) != 0 || kboot_orm::sqlite_step(st) != kboot_orm::SQLITE_ROW { return 404; }
        var cfg_raw: u8[>..] = []; var cfg: u8[>..] = [];
        kboot_orm::stmt_text(st, 0, cfg_raw);
        platform_store::open_secret(cfg_raw[..], cfg);
        var jn: json::Node[>..] = []; var ja: u8[>..] = [];
        let cr, je = json::parse(cfg[..], jn, ja);
        var test_url: u8[>..] = [];
        if je.len == 0 {
            platform_store::jstr(cr, "test_url", "", test_url);
            if test_url.len == 0 {
                var host: u8[>..] = []; platform_store::jstr(cr, "host", "", host);
                if host.len > 0 {
                    if starts_with(host[..], "http://") || starts_with(host[..], "https://") {
                        format(test_url, host[..], "/v2/");
                    } else {
                        format(test_url, "https://", host[..], "/v2/");
                    }
                }
            }
        }
        // Only use the secret belonging to THIS credential id (never resolve another higher-priority credential).
        var auth_h: u8[>..] = [];
        if je.len == 0 { let _ = build_auth_header_from_cred_node(cr, auth_h); }
        return test_endpoint_live(db, test_url[..], auth_h[..], out);
    }
    if starts_with(sub, "/pull/credentials/") {
        let id = sub[18..];
        if method == "DELETE" { return delete_rule(db, "credential", id, out); }
        if method == "PUT" { return upsert_rule(db, "credential", id, root, raw_body, out); }
    }

    return 0;
}
