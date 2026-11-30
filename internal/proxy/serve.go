// Package proxy terminates HTTPS for names whose target is not already
// speaking TLS. It listens for TCP only and does not intercept UDP.
package proxy

import (
	"context"
	"crypto/tls"
	"errors"
	"io"
	"net"
	"net/http"
	"net/http/httputil"
	"net/url"
	"strconv"
	"sync"
	"time"

	"github.com/whalias/whalias/internal/ca"
)

// readOriginalDst reads the pre-redirect destination of a TCP connection.
// Tests replace it. Production uses Linux SO_ORIGINAL_DST.
var (
	dstMu           sync.Mutex
	readOriginalDst = readOriginalDestination
)

func setOriginalDst(fn func(net.Conn) (net.IP, error)) {
	dstMu.Lock()
	readOriginalDst = fn
	dstMu.Unlock()
}

func originalDestination(conn net.Conn) (net.IP, error) {
	dstMu.Lock()
	fn := readOriginalDst
	dstMu.Unlock()
	return fn(conn)
}

// Lookup resolves a stable address to every DNS name on that container, the
// current bridge address, and the HTTP port Probe selected. passThrough is
// true when TCP 443 on that bridge also accepted. ok is false when the
// address is not proxied, including pure DNAT pass-through. h2c is true when
// the terminating hop to httpPort speaks cleartext HTTP/2. The splice to a
// container's own 443 does not use it.
type Lookup func(dst net.IP) (names []string, bridge string, httpPort int, passThrough bool, h2c bool, ok bool)

// Serve accepts TCP on listen until ctx is cancelled. The platform passes
// 10.254.254.2:8443, because iptables REDIRECT rewrites the destination to the
// wg0 address. Each accepted connection's original destination, from the
// platform's REDIRECT of TCP 443, is passed to lookup. When lookup is not ok,
// the connection is closed. Otherwise Serve reads the TLS ClientHello. A
// server name that belongs to this container is terminated with a Whalias
// certificate and reverse-proxied to bridge:httpPort. That hop is cleartext
// HTTP/1.1 unless h2c is set, which uses a separate transport that speaks
// only cleartext HTTP/2. Any other server name, including a handshake with no
// server name, is spliced to bridge:443 when passThrough is set, and closed
// when it is not. A cancelled context stops the listener and returns nil.
func Serve(ctx context.Context, listen string, authority *ca.CA, lookup Lookup) error {
	if authority == nil {
		return errors.New("proxy: nil CA")
	}
	if lookup == nil {
		return errors.New("proxy: nil lookup")
	}
	if err := ctx.Err(); err != nil {
		return err
	}
	ln, err := net.Listen("tcp", listen)
	if err != nil {
		return err
	}
	serveCtx, stop := context.WithCancel(ctx)
	defer stop()
	// Ordinary containers stay on this transport. Its protocol set is the
	// default, which is HTTP/1.1 for http:// URLs.
	plain := newUpstreamTransport(false)
	// h2c containers get a separate transport. UnencryptedHTTP2 without HTTP/1
	// uses cleartext HTTP/2 for http:// URLs and does not fall back.
	h2c := newUpstreamTransport(true)
	defer plain.CloseIdleConnections()
	defer h2c.CloseIdleConnections()
	go func() {
		<-serveCtx.Done()
		_ = ln.Close()
	}()

	for {
		conn, err := ln.Accept()
		if err != nil {
			if serveCtx.Err() != nil {
				return nil
			}
			return err
		}
		go handle(serveCtx, conn, authority, lookup, plain, h2c)
	}
}

func newUpstreamTransport(h2c bool) *http.Transport {
	tr := &http.Transport{
		Proxy: nil,
		DialContext: (&net.Dialer{
			Timeout:   10 * time.Second,
			KeepAlive: 30 * time.Second,
		}).DialContext,
		MaxIdleConns:          100,
		IdleConnTimeout:       90 * time.Second,
		TLSHandshakeTimeout:   10 * time.Second,
		ExpectContinueTimeout: 1 * time.Second,
	}
	if !h2c {
		return tr
	}
	protocols := new(http.Protocols)
	protocols.SetUnencryptedHTTP2(true)
	protocols.SetHTTP1(false)
	tr.Protocols = protocols
	return tr
}

func handle(ctx context.Context, conn net.Conn, authority *ca.CA, lookup Lookup, plain, h2c *http.Transport) {
	dst, err := originalDestination(conn)
	if err != nil || dst == nil || dst.IsUnspecified() {
		_ = conn.Close()
		return
	}
	serveConn(ctx, conn, authority, lookup, plain, h2c, dst)
}

func serveConn(ctx context.Context, conn net.Conn, authority *ca.CA, lookup Lookup, plain, h2c *http.Transport, dst net.IP) {
	defer conn.Close()
	names, bridge, port, passThrough, useH2C, ok := lookup(dst)
	if !ok || len(names) == 0 || !validBridgeIP(bridge) || port < 1 || port > 65535 {
		return
	}
	// Sign before reading so a name the CA refuses closes immediately.
	// The leaf is used only when the server name is one of names. A foreign
	// name is never signed.
	certPEM, keyPEM, err := authority.Sign(names)
	if err != nil {
		return
	}
	leaf, err := tls.X509KeyPair(certPEM, keyPEM)
	if err != nil {
		return
	}
	_ = conn.SetDeadline(time.Now().Add(5 * time.Second))
	raw, sni, err := readClientHello(conn)
	_ = conn.SetDeadline(time.Time{})
	if err != nil {
		return
	}
	if serverNameMatches(sni, names) {
		upstream := plain
		if useH2C {
			upstream = h2c
		}
		terminate(ctx, &prefixConn{Conn: conn, rest: raw}, leaf, bridge, port, upstream)
		return
	}
	if !passThrough {
		return
	}
	spliceTLS(ctx, conn, raw, bridge, probeHTTPSPort)
}

func terminate(ctx context.Context, conn net.Conn, leaf tls.Certificate, bridge string, port int, transport *http.Transport) {
	ln := newOneShotListener(conn)
	defer ln.Close()
	target := &url.URL{
		Scheme: "http",
		Host:   net.JoinHostPort(bridge, strconv.Itoa(port)),
	}
	rp := &httputil.ReverseProxy{
		Transport: transport,
		Rewrite: func(pr *httputil.ProxyRequest) {
			pr.SetURL(target)
			pr.Out.Host = pr.In.Host
			pr.SetXForwarded()
		},
		ErrorHandler: func(w http.ResponseWriter, r *http.Request, err error) {
			http.Error(w, "bad gateway", http.StatusBadGateway)
		},
	}
	srvCtx, cancel := context.WithCancel(ctx)
	defer cancel()
	srv := &http.Server{
		Handler: rp,
		BaseContext: func(net.Listener) context.Context {
			return srvCtx
		},
		TLSConfig: &tls.Config{
			Certificates: []tls.Certificate{leaf},
			MinVersion:   tls.VersionTLS12,
		},
		ReadHeaderTimeout: 30 * time.Second,
		IdleTimeout:       2 * time.Minute,
	}
	stop, cancelStop := context.WithCancel(context.Background())
	defer cancelStop()
	go func() {
		select {
		case <-ctx.Done():
			_ = srv.Close()
		case <-stop.Done():
		}
	}()
	_ = srv.ServeTLS(ln, "", "")
}

// spliceTLS writes the already-read ClientHello to bridge:port and then
// copies bytes in both directions. The proxy does not terminate TLS. A
// half-close in one direction is forwarded, and the other direction keeps
// running until it ends too or ctx is cancelled.
func spliceTLS(ctx context.Context, client net.Conn, hello []byte, bridge string, port int) {
	dialer := net.Dialer{Timeout: 10 * time.Second}
	backend, err := dialer.DialContext(ctx, "tcp", net.JoinHostPort(bridge, strconv.Itoa(port)))
	if err != nil {
		return
	}
	defer backend.Close()
	if _, err := backend.Write(hello); err != nil {
		return
	}
	done := make(chan struct{}, 2)
	go func() {
		_, _ = io.Copy(backend, client)
		closeWrite(backend)
		done <- struct{}{}
	}()
	go func() {
		_, _ = io.Copy(client, backend)
		closeWrite(client)
		done <- struct{}{}
	}()
	pending := 2
	for pending > 0 {
		select {
		case <-ctx.Done():
			_ = backend.Close()
			_ = client.Close()
			for ; pending > 0; pending-- {
				<-done
			}
			return
		case <-done:
			pending--
		}
	}
	_ = backend.Close()
	_ = client.Close()
}

func closeWrite(conn net.Conn) {
	type closeWriter interface{ CloseWrite() error }
	if cw, ok := conn.(closeWriter); ok {
		_ = cw.CloseWrite()
	}
}

type prefixConn struct {
	net.Conn
	rest []byte
}

func (c *prefixConn) Read(p []byte) (int, error) {
	if len(c.rest) > 0 {
		n := copy(p, c.rest)
		c.rest = c.rest[n:]
		return n, nil
	}
	return c.Conn.Read(p)
}

type oneShotListener struct {
	ch   chan net.Conn
	addr net.Addr
	once sync.Once
}

func newOneShotListener(conn net.Conn) *oneShotListener {
	l := &oneShotListener{
		ch:   make(chan net.Conn, 1),
		addr: conn.LocalAddr(),
	}
	l.ch <- conn
	return l
}

func (l *oneShotListener) Accept() (net.Conn, error) {
	conn, ok := <-l.ch
	if !ok {
		return nil, net.ErrClosed
	}
	return &notifyCloseConn{Conn: conn, after: l.Close}, nil
}

func (l *oneShotListener) Close() error {
	l.once.Do(func() { close(l.ch) })
	return nil
}

func (l *oneShotListener) Addr() net.Addr { return l.addr }

type notifyCloseConn struct {
	net.Conn
	once  sync.Once
	after func() error
}

func (c *notifyCloseConn) Close() error {
	err := c.Conn.Close()
	c.once.Do(func() { _ = c.after() })
	return err
}
