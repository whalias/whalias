package proxy

import (
	"context"
	"errors"
	"net"
	"strconv"
	"strings"
	"time"
)

// Decision is the TCP probe result.
// HTTPS is true when bridgeIP:443 accepts. On its own, with Redirect false,
// that is pure DNAT pass-through and the proxy is not involved.
// Redirect is true when an HTTP port accepts and TCP 443 on the stable
// address is redirected to the proxy. A label other than 443 does this even
// when 443 also accepts. HTTPS and Redirect may both be true: Whalias names
// are terminated, and any other server name is spliced to the container's
// 443. HTTPPort is 0 unless Redirect is true.
// A zero Decision means nothing was chosen.
type Decision struct {
	HTTPS    bool
	Redirect bool
	HTTPPort int
}

// Ports Probe dials. Tests point them at unprivileged ports; production uses
// 443 and then 80, 8080, 3000, 5000, 8000.
var (
	probeHTTPSPort = 443
	probeHTTPPorts = []int{80, 8080, 3000, 5000, 8000}
)

// dialTimeout is how long each TCP connect waits when ctx has no sooner deadline.
const dialTimeout = 500 * time.Millisecond

// Probe decides whether TCP 443 on the stable address is redirected.
// When httpPortLabel is a port from 1 to 65535 other than 443, that port is
// tried first, even if bridgeIP:443 accepts. If it accepts, Redirect is set
// and Probe also records whether 443 accepts, so both flags may be true. If
// it does not accept, the result is zero: no redirect, no pass-through, and
// the default ports are not scanned. An empty label, a label that is not a
// port, or a label of 443 keeps the other order. A successful connect to 443
// is pure pass-through, with no redirect. A label of 443 after 443 refused
// is zero. Otherwise Probe tries 80, 8080, 3000, 5000, and 8000, in that
// order. Probe only tests TCP connects; it does not send HTTP or TLS.
func Probe(ctx context.Context, bridgeIP, httpPortLabel string) (Decision, error) {
	if err := ctx.Err(); err != nil {
		return Decision{}, err
	}
	bridgeIP = strings.TrimSpace(bridgeIP)
	if bridgeIP == "" {
		return Decision{}, errors.New("proxy: empty bridge address")
	}
	if !validBridgeIP(bridgeIP) {
		return Decision{}, errors.New("proxy: bridge address is not a valid unicast IP address")
	}

	// The container asked for a specific HTTP port. Do not let an open 443
	// hide it, and do not invent another target when it is closed.
	if port, ok := parsePort(httpPortLabel); ok && port != probeHTTPSPort {
		open, err := tcpAccepts(ctx, bridgeIP, port)
		if err != nil {
			return Decision{}, err
		}
		if !open {
			return Decision{}, nil
		}
		tlsOpen, err := tcpAccepts(ctx, bridgeIP, probeHTTPSPort)
		if err != nil {
			return Decision{}, err
		}
		return Decision{HTTPS: tlsOpen, Redirect: true, HTTPPort: port}, nil
	}

	open, err := tcpAccepts(ctx, bridgeIP, probeHTTPSPort)
	if err != nil {
		return Decision{}, err
	}
	if open {
		return Decision{HTTPS: true}, nil
	}
	// 443 is closed. Naming it again is not a pass-through and not a scan.
	if port, ok := parsePort(httpPortLabel); ok && port == probeHTTPSPort {
		return Decision{}, nil
	}

	ports := append([]int(nil), probeHTTPPorts...)
	for _, port := range ports {
		if port == probeHTTPSPort {
			continue
		}
		open, err = tcpAccepts(ctx, bridgeIP, port)
		if err != nil {
			return Decision{}, err
		}
		if open {
			return Decision{Redirect: true, HTTPPort: port}, nil
		}
	}
	return Decision{}, nil
}

func validBridgeIP(raw string) bool {
	ip := net.ParseIP(raw)
	return ip != nil && !ip.IsUnspecified() && !ip.IsMulticast()
}

func parsePort(label string) (int, bool) {
	label = strings.TrimSpace(label)
	if label == "" {
		return 0, false
	}
	n, err := strconv.Atoi(label)
	if err != nil || n < 1 || n > 65535 || strconv.Itoa(n) != label {
		return 0, false
	}
	return n, true
}

func tcpAccepts(ctx context.Context, host string, port int) (bool, error) {
	if err := ctx.Err(); err != nil {
		return false, err
	}
	dialCtx, cancel := context.WithTimeout(ctx, dialTimeout)
	defer cancel()
	var dialer net.Dialer
	conn, err := dialer.DialContext(dialCtx, "tcp", net.JoinHostPort(host, strconv.Itoa(port)))
	if err != nil {
		if ctx.Err() != nil {
			return false, ctx.Err()
		}
		return false, nil
	}
	_ = conn.Close()
	return true, nil
}
