namespace upstream_url;
import std;
import kboot_ddd;

// Pure-K HTTP upstream URL parser & SSRF outbound policy verifier.

struct Target {
    host:      u8[..127] = "",
    port:      i32       = 80,
    https:     bool      = false,
    base_path: u8[..127] = "",
}

fn is_all_digits(s: const u8[:]) -> bool {
    if s.len == 0 { return false; }
    for b in s {
        if b < '0' || b > '9' { return false; }
    }
    return true;
}

fn has_octal_or_hex_octet(host: const u8[:]) -> bool {
    if starts_with(host, "0x") { return true; }
    if is_all_digits(host) { return true; }
    // Check dotted IPv4-like forms: 2-part/3-part short IPv4 (e.g. 127.1, 10.0.1)
    // or leading-zero octal / 0x hex octets.
    var dots: i64 = 0;
    var seg_start: i64 = 0;
    var all_num = true;
    var suspicious = false;
    for i in host.len + 1 {
        if i == host.len || host[i] == '.' {
            let seg = host[seg_start..i];
            if i < host.len { dots += 1; }
            if seg.len == 0 { all_num = false; }
            else if starts_with(seg, "0x") { suspicious = true; }
            else if seg.len > 1 && seg[0] == '0' && is_all_digits(seg) { suspicious = true; }
            else if !is_all_digits(seg) { all_num = false; }
            seg_start = i + 1;
        }
    }
    if dots >= 1 && dots <= 2 && all_num { return true; }
    return dots >= 1 && dots <= 3 && (suspicious && all_num || (suspicious && starts_with(host, "0x")));
}

fn is_ipv6_loopback_or_unspec(host: const u8[:]) -> bool {
    // Matches ::, ::1, 0::1, 0000:0:0::1, ::0:0:1, etc.
    var seg_start: i64 = 0;
    var seen_one = false;
    for i in host.len + 1 {
        if i == host.len || host[i] == ':' {
            let seg = host[seg_start..i];
            if seg.len > 0 {
                if seen_one { return false; }
                var all_zero = true;
                var is_one = false;
                for j in seg.len {
                    let c = seg[j];
                    if c != '0' {
                        all_zero = false;
                        if j == seg.len - 1 && c == '1' { is_one = true; }
                        else { return false; }
                    }
                }
                if is_one {
                    if i < host.len { return false; }
                    seen_one = true;
                } else if !all_zero {
                    return false;
                }
            }
            seg_start = i + 1;
        }
    }
    return true;
}

fn is_private_host(raw_host: const u8[:]) -> bool {
    var lh: u8[>..] = [];
    for b in raw_host {
        if b >= 'A' && b <= 'Z' { lh.push(b + 32); } else { lh.push(b); }
    }
    var host: const u8[:] = lh[..];
    if host.len >= 2 && host[0] == '[' && host[host.len - 1] == ']' {
        host = host[1..host.len - 1];
    }
    while host.len > 0 && host[host.len - 1] == '.' {
        host = host[..host.len - 1];
    }
    if host.len == 0 { return true; }
    if host == "localhost" || ends_with(host, ".localhost") || host == "::1" || host == "::" || host == "0.0.0.0" { return true; }
    // IPv6 loopback, unspecified, link-local (fe80::/10), ULA (fc00::/7), and ANY IPv4-mapped form (::ffff:..., 0::ffff:..., 0:0::ffff:...)
    if find(host, ":") >= 0 {
        if is_ipv6_loopback_or_unspec(host) { return true; }
        let ffff = find(host, ":ffff:");
        if ffff >= 0 {
            let tail = host[ffff + 6..];
            // Check prefix before :ffff: only contains 0 and ':'
            var pref_zero = true;
            for k in ffff {
                if host[k] != '0' && host[k] != ':' { pref_zero = false; break; }
            }
            if pref_zero {
                host = tail;
                if find(host, ":") >= 0 { return true; }
            }
        }
        if find(host, ":") >= 0 {
            if starts_with(host, "fe8") || starts_with(host, "fe9") || starts_with(host, "fea") || starts_with(host, "feb") ||
               starts_with(host, "fc") || starts_with(host, "fd") || starts_with(host, "0:0:0:0:") || starts_with(host, "0000:") {
                return true;
            }
        }
    }
    // Reject non-canonical integer / octal / hex IP representations that bypass textual prefix checks
    if has_octal_or_hex_octet(host) { return true; }
    if starts_with(host, "0.") || starts_with(host, "127.") || starts_with(host, "10.") || starts_with(host, "169.254.") { return true; }
    if starts_with(host, "192.168.") { return true; }
    if starts_with(host, "172.") && host.len >= 6 {
        let dot = find(host[4..], ".");
        if dot > 0 {
            let oct, ok = parse_int(host[4..4 + dot], 10);
            if ok && oct >= 16 && oct <= 31 { return true; }
        }
    }
    if starts_with(host, "100.") && host.len >= 6 {
        let dot = find(host[4..], ".");
        if dot > 0 {
            let oct, ok = parse_int(host[4..4 + dot], 10);
            if ok && oct >= 64 && oct <= 127 { return true; }
        }
    }
    return false;
}

fn parse(raw: const u8[:], allow_private: bool, out: Target&) -> bool {
    let t = trim(raw);
    let is_https = starts_with(t, "https://");
    if !is_https && !starts_with(t, "http://") { return false; }
    let rest = if is_https { t[8..] } else { t[7..] };
    if rest.len < 1 || t.len > 255 { return false; }
    if find(rest, "\r") >= 0 || find(rest, "\n") >= 0 || find(rest, " ") >= 0 || find(rest, "@") >= 0 {
        return false;
    }
    let slash = find(rest, "/");
    let authority = if slash >= 0 { rest[..slash] } else { rest };
    let bpath = if slash >= 0 { rest[slash..] } else { "" };
    if authority.len == 0 || authority.len > 127 || bpath.len > 127 { return false; }

    let is_br = authority[0] == '[';
    let rb = if is_br { find(authority, "]") } else { -1 };
    if is_br && rb <= 1 { return false; }
    let colon = if is_br { -1 } else { find(authority, ":") };
    let host = if is_br { authority[1..rb] } else if colon >= 0 { authority[..colon] } else { authority };
    var port: i32 = if is_https { 443 } else { 80 };
    if is_br {
        if rb + 1 < authority.len {
            if authority[rb + 1] != ':' { return false; }
            let p, ok = parse_int(authority[rb + 2..], 10);
            if !ok || p < 1 || p > 65535 { return false; }
            port = p as! i32;
        }
    } else if colon >= 0 {
        let p, ok = parse_int(authority[colon + 1..], 10);
        if !ok || p < 1 || p > 65535 { return false; }
        port = p as! i32;
    }
    if host.len == 0 { return false; }
    if !allow_private && is_private_host(host) { return false; }
    out.host = kboot_ddd::clip(host, 127);
    out.port = port;
    out.https = is_https;
    // Strip trailing slash from base_path so concatenating `/v1/...` never yields `//v1/...`.
    var bp = bpath;
    while bp.len > 0 && bp[bp.len - 1] == '/' { bp = bp[..bp.len - 1]; }
    out.base_path = kboot_ddd::clip(bp, 127);
    return true;
}

fn format_host_header(host: const u8[:], port: i32, is_https: bool, out: u8[>..]&) {
    let is_v6 = find(host, ":") >= 0 && !(host.len >= 2 && host[0] == '[');
    if is_v6 { format(out, "[", host, "]"); } else { out.append(host); }
    if (is_https && port != 443) || (!is_https && port != 80) {
        format(out, ":", port);
    }
}

fn is_private(t: const Target&) -> bool {
    return is_private_host(t.host[..]);
}

fn endpoint_path(t: const Target&, suffix: const u8[:], out: u8[>..]&) {
    out.clear();
    format(out, t.base_path[..], suffix);
}
