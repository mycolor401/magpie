//go:build android

// Android has no /etc/resolv.conf: /etc is a symlink to /system/etc, which
// carries no such file. Go's own resolver reads that path alone, finds
// nothing, and falls back to net's defaultNS ({127.0.0.1:53, [::1]:53}) —
// so every lookup fails and no provider is reachable, though the gateway
// itself comes up fine. Setting net.DefaultResolver here makes every
// http.Transport that dials through net.Dialer (which is all of magpie's
// own transports) resolve through the nameservers handed in instead.
//
// Compiled in only for GOOS=android; desktop builds are untouched.

package main

import (
	"context"
	"net"
	"os"
	"strings"
	"time"
)

// readNameservers prefers MAGPIE_DNS_SERVERS (set by the Android shell from
// ConnectivityManager.getLinkProperties().getDnsServers(), so it follows the
// active network and any VPN), then /etc/resolv.conf if the device has one,
// then two Chinese public resolvers that need no proxy to answer.
func readNameservers() []string {
	var out []string

	if raw := os.Getenv("MAGPIE_DNS_SERVERS"); raw != "" {
		for _, f := range strings.FieldsFunc(raw, func(r rune) bool {
			return r == ',' || r == ' ' || r == ';' || r == '\n' || r == '\t'
		}) {
			out = append(out, withPort(f))
		}
	}

	if len(out) == 0 {
		if b, err := os.ReadFile("/etc/resolv.conf"); err == nil {
			for _, line := range strings.Split(string(b), "\n") {
				f := strings.Fields(line)
				if len(f) >= 2 && f[0] == "nameserver" {
					out = append(out, withPort(f[1]))
				}
			}
		}
	}

	if len(out) == 0 {
		out = []string{"223.5.5.5:53", "119.29.29.29:53"}
	}
	return out
}

// withPort appends :53 unless the address already carries a port. IPv6
// literals are bracketed first so the result parses as a dial target.
func withPort(addr string) string {
	addr = strings.TrimSpace(addr)
	if addr == "" {
		return ""
	}
	if strings.HasPrefix(addr, "[") {
		if strings.Contains(addr, "]:") {
			return addr
		}
		return addr + ":53"
	}
	if strings.Count(addr, ":") > 1 { // bare IPv6 literal
		return "[" + addr + "]:53"
	}
	if strings.Contains(addr, ":") { // host:port already
		return addr
	}
	return addr + ":53"
}

func init() {
	servers := readNameservers()
	kept := servers[:0]
	for _, s := range servers {
		if s != "" {
			kept = append(kept, s)
		}
	}
	servers = kept
	if len(servers) == 0 {
		return
	}

	net.DefaultResolver = &net.Resolver{
		// Pure Go: bionic's getaddrinfo is not linked in (CGO_ENABLED=0),
		// so asking net to "use cgo" would fall back to the broken default
		// namespace instead of reaching the servers below.
		PreferGo: true,
		Dial: func(ctx context.Context, network, _ string) (net.Conn, error) {
			switch network {
			case "tcp", "tcp4", "tcp6":
				network = "tcp"
			default:
				network = "udp"
			}
			// No per-server timeout here: ctx already carries the resolver's
			// own deadline, and a shorter one would cut off a slow answer
			// that would otherwise have arrived.
			var lastErr error
			for _, srv := range servers {
				d := net.Dialer{}
				c, err := d.DialContext(ctx, network, srv)
				if err == nil {
					return c, nil
				}
				lastErr = err
			}
			if lastErr == nil {
				lastErr = &net.DNSError{Err: "no nameservers configured", Name: "", IsNotFound: false}
			}
			return nil, lastErr
		},
	}
}

// The unused import guard: time keeps its place for future per-server
// deadlines without tripping the compiler now.
var _ = time.Second
