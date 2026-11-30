package proxy

import (
	"bufio"
	"context"
	"crypto/ecdsa"
	"crypto/elliptic"
	"crypto/rand"
	"crypto/tls"
	"crypto/x509"
	"crypto/x509/pkix"
	"encoding/pem"
	"errors"
	"io"
	"math/big"
	"net"
	"net/http"
	"net/http/httptest"
	"net/url"
	"reflect"
	"strconv"
	"sync"
	"testing"
	"time"

	"github.com/whalias/whalias/internal/ca"
)

func TestProbeDefaultPorts(t *testing.T) {
	if probeHTTPSPort != 443 {
		t.Fatalf("https port %d", probeHTTPSPort)
	}
	want := []int{80, 8080, 3000, 5000, 8000}
	if !reflect.DeepEqual(probeHTTPPorts, want) {
		t.Fatalf("http ports %v", probeHTTPPorts)
	}
}

func TestProbeRedirectsOnlyWhen443ClosedAndHTTPAccepts(t *testing.T) {
	// 443 and 80 cannot be bound without root. Probe's real TCP connects run
	// against free ports standing in for that decision order. TestProbeDefaultPorts
	// locks the production ports.
	https := listenLocal(t)
	first := listenLocal(t)
	second := listenLocal(t)
	labeled := listenLocal(t)
	defer https.ln.Close()
	defer first.ln.Close()
	defer second.ln.Close()
	defer labeled.ln.Close()

	oldHTTPS := probeHTTPSPort
	oldHTTP := probeHTTPPorts
	probeHTTPSPort = https.port
	probeHTTPPorts = []int{first.port, second.port, closedPort(t)}
	t.Cleanup(func() {
		probeHTTPSPort = oldHTTPS
		probeHTTPPorts = oldHTTP
	})

	ctx := context.Background()
	label := strconv.Itoa(labeled.port)

	// 443 is open and the labeled HTTP port accepts. Redirect anyway, and
	// remember that 443 accepted so a non-Whalias name can be spliced.
	got := mustProbe(t, ctx, label)
	if !got.HTTPS || !got.Redirect || got.HTTPPort != labeled.port {
		t.Fatalf("443 open, labeled port accepts: %+v", got)
	}
	got = mustProbe(t, ctx, "")
	if !got.HTTPS || got.Redirect || got.HTTPPort != 0 {
		t.Fatalf("443 open, empty label: %+v", got)
	}
	got = mustProbe(t, ctx, "nope")
	if !got.HTTPS || got.Redirect || got.HTTPPort != 0 {
		t.Fatalf("443 open, label is not a port: %+v", got)
	}
	got = mustProbe(t, ctx, strconv.Itoa(https.port))
	if !got.HTTPS || got.Redirect || got.HTTPPort != 0 {
		t.Fatalf("443 open, label is 443: %+v", got)
	}
	closedLabel := closedPort(t)
	got = mustProbe(t, ctx, strconv.Itoa(closedLabel))
	if got.HTTPS || got.Redirect || got.HTTPPort != 0 {
		t.Fatalf("443 open, labeled port closed: %+v", got)
	}

	https.ln.Close()
	got = mustProbe(t, ctx, "nope")
	if got.HTTPS || !got.Redirect || got.HTTPPort != first.port {
		t.Fatalf("443 closed, first HTTP open: %+v", got)
	}
	if got, err := Probe(ctx, "localhost", ""); err == nil || got != (Decision{}) {
		t.Fatalf("host name probed as a bridge address: %+v %v", got, err)
	}
	for _, badIP := range []string{"0.0.0.0", "::", "224.0.0.1"} {
		if got, err := Probe(ctx, badIP, ""); err == nil || got != (Decision{}) {
			t.Fatalf("%s probed as a bridge address: %+v %v", badIP, got, err)
		}
	}
	got = mustProbe(t, ctx, strconv.Itoa(https.port))
	if got.HTTPS || got.Redirect || got.HTTPPort != 0 {
		t.Fatalf("http port label equal to HTTPS port: %+v", got)
	}

	first.ln.Close()
	got = mustProbe(t, ctx, "")
	if got.HTTPS || !got.Redirect || got.HTTPPort != second.port {
		t.Fatalf("first HTTP closed, second open: %+v", got)
	}

	got = mustProbe(t, ctx, label)
	if got.HTTPS || !got.Redirect || got.HTTPPort != labeled.port {
		t.Fatalf("label port: %+v", got)
	}
	labeled.ln.Close()
	got = mustProbe(t, ctx, label)
	if got.HTTPS || got.Redirect || got.HTTPPort != 0 {
		t.Fatalf("label closed while a later fallback is open: %+v", got)
	}

	second.ln.Close()
	got = mustProbe(t, ctx, "")
	if got.HTTPS || got.Redirect || got.HTTPPort != 0 {
		t.Fatalf("nothing accepts: %+v", got)
	}

	canceled, cancel := context.WithCancel(ctx)
	cancel()
	if _, err := Probe(canceled, "127.0.0.1", ""); !errors.Is(err, context.Canceled) {
		t.Fatalf("canceled probe: %v", err)
	}
	if _, err := Probe(ctx, "  ", ""); err == nil {
		t.Fatal("empty bridge address was accepted")
	}
}

func TestServeProxiesPlainHTTP(t *testing.T) {
	var mu sync.Mutex
	var sawHost, sawProto string
	var sawTLS bool
	var sawMajor int
	backend := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		mu.Lock()
		sawHost = r.Host
		sawProto = r.Header.Get("X-Forwarded-Proto")
		sawTLS = r.TLS != nil
		sawMajor = r.ProtoMajor
		mu.Unlock()
		_, _ = w.Write([]byte("HTTP-BACKEND"))
	}))
	defer backend.Close()
	backendURL, err := url.Parse(backend.URL)
	if err != nil {
		t.Fatal(err)
	}
	bridge, portStr, err := net.SplitHostPort(backendURL.Host)
	if err != nil {
		t.Fatal(err)
	}
	httpPort, err := strconv.Atoi(portStr)
	if err != nil {
		t.Fatal(err)
	}

	authority, err := ca.LoadOrCreate(t.TempDir())
	if err != nil {
		t.Fatal(err)
	}
	stable := net.ParseIP("10.254.253.10")
	const name = "web.myproject.wha.internal"
	const secondary = "demo-web-1.wha.internal"
	setOriginalDst(func(net.Conn) (net.IP, error) {
		return stable, nil
	})
	t.Cleanup(func() { setOriginalDst(readOriginalDestination) })

	ctx, cancel := context.WithCancel(context.Background())
	defer cancel()
	addr := freeAddr(t)
	errCh := make(chan error, 1)
	go func() {
		errCh <- Serve(ctx, addr, authority, func(dst net.IP) ([]string, string, int, bool, bool, bool) {
			if !dst.Equal(stable) {
				return nil, "", 0, false, false, false
			}
			return []string{name, secondary}, bridge, httpPort, false, false, true
		})
	}()

	conn := dialUntil(t, addr)
	pool := x509.NewCertPool()
	pool.AddCert(parseCertPEM(t, authority.CertificatePEM()))
	tlsConn := tls.Client(conn, &tls.Config{RootCAs: pool, ServerName: name})
	if err := tlsConn.Handshake(); err != nil {
		t.Fatal(err)
	}
	peer := tlsConn.ConnectionState().PeerCertificates
	if len(peer) == 0 || !hasDNSName(peer[0].DNSNames, name) || !hasDNSName(peer[0].DNSNames, secondary) {
		t.Fatalf("peer names %#v", peer)
	}
	req, err := http.NewRequest(http.MethodGet, "https://"+name+"/", nil)
	if err != nil {
		t.Fatal(err)
	}
	req.Close = true
	if err := req.Write(tlsConn); err != nil {
		t.Fatal(err)
	}
	resp, err := http.ReadResponse(bufio.NewReader(tlsConn), req)
	if err != nil {
		t.Fatal(err)
	}
	body, err := io.ReadAll(resp.Body)
	_ = resp.Body.Close()
	_ = tlsConn.Close()
	if err != nil {
		t.Fatal(err)
	}
	if resp.StatusCode != http.StatusOK || string(body) != "HTTP-BACKEND" {
		t.Fatalf("status %d body %q", resp.StatusCode, body)
	}
	mu.Lock()
	host, proto, usedTLS, major := sawHost, sawProto, sawTLS, sawMajor
	mu.Unlock()
	if host != name || proto != "https" || usedTLS || major != 1 {
		t.Fatalf("backend host %q proto %q tls %v major %d", host, proto, usedTLS, major)
	}

	// The secondary container name is on the same certificate, so opening it
	// does not fail name verification.
	secondaryConn := dialUntil(t, addr)
	secondaryTLS := tls.Client(secondaryConn, &tls.Config{RootCAs: pool, ServerName: secondary})
	if err := secondaryTLS.Handshake(); err != nil {
		t.Fatal(err)
	}
	secondaryPeer := secondaryTLS.ConnectionState().PeerCertificates
	_ = secondaryTLS.Close()
	if len(secondaryPeer) == 0 || !hasDNSName(secondaryPeer[0].DNSNames, secondary) {
		t.Fatalf("secondary peer names %#v", secondaryPeer)
	}

	pc, err := net.ListenPacket("udp", addr)
	if err != nil {
		t.Fatalf("UDP listen failed; proxy should not bind UDP: %v", err)
	}
	_ = pc.Close()

	// HTTP/2 clients (browsers, curl, Go http.Client) must work over ALPN h2,
	// and an ambient HTTP_PROXY must not hijack local bridge forwarding.
	t.Setenv("HTTP_PROXY", "http://127.0.0.1:1")
	t.Setenv("http_proxy", "http://127.0.0.1:1")
	h2Client := &http.Client{
		Transport: &http.Transport{
			ForceAttemptHTTP2: true,
			TLSClientConfig:   &tls.Config{RootCAs: pool, ServerName: name},
			DialContext: func(ctx context.Context, network, _ string) (net.Conn, error) {
				var d net.Dialer
				return d.DialContext(ctx, "tcp", addr)
			},
		},
	}
	defer h2Client.CloseIdleConnections()
	h2Resp, err := h2Client.Get("https://" + name + "/h2")
	if err != nil {
		t.Fatalf("HTTP/2 request failed: %v", err)
	}
	h2Body, err := io.ReadAll(h2Resp.Body)
	_ = h2Resp.Body.Close()
	if err != nil {
		t.Fatal(err)
	}
	if h2Resp.StatusCode != http.StatusOK || h2Resp.ProtoMajor != 2 || string(h2Body) != "HTTP-BACKEND" {
		t.Fatalf("HTTP/2: status %d proto %s body %q", h2Resp.StatusCode, h2Resp.Proto, h2Body)
	}
	mu.Lock()
	major = sawMajor
	mu.Unlock()
	if major != 1 {
		t.Fatalf("unlabeled backend saw HTTP/%d", major)
	}

	cancel()
	select {
	case err := <-errCh:
		if err != nil {
			t.Fatal(err)
		}
	case <-time.After(3 * time.Second):
		t.Fatal("Serve did not return after cancel")
	}
}

func TestH2CUpstreamCarriesTrailers(t *testing.T) {
	const name = "rpc.wha.internal"
	var mu sync.Mutex
	var sawMajor int
	var sawTLS bool
	ln, err := net.Listen("tcp", "127.0.0.1:0")
	if err != nil {
		t.Fatal(err)
	}
	protocols := new(http.Protocols)
	protocols.SetUnencryptedHTTP2(true)
	protocols.SetHTTP1(false)
	backend := &http.Server{
		Handler: http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
			mu.Lock()
			sawMajor = r.ProtoMajor
			sawTLS = r.TLS != nil
			mu.Unlock()
			w.Header().Set("Trailer", "Grpc-Status")
			w.WriteHeader(http.StatusOK)
			_, _ = w.Write([]byte("pong"))
			w.Header().Set("Grpc-Status", "0")
		}),
		Protocols: protocols,
	}
	go func() { _ = backend.Serve(ln) }()
	t.Cleanup(func() { _ = backend.Close() })
	bridge, portStr, err := net.SplitHostPort(ln.Addr().String())
	if err != nil {
		t.Fatal(err)
	}
	httpPort, err := strconv.Atoi(portStr)
	if err != nil {
		t.Fatal(err)
	}

	authority, err := ca.LoadOrCreate(t.TempDir())
	if err != nil {
		t.Fatal(err)
	}
	stable := net.ParseIP("10.254.253.11")
	setOriginalDst(func(net.Conn) (net.IP, error) { return stable, nil })
	t.Cleanup(func() { setOriginalDst(readOriginalDestination) })
	ctx, cancel := context.WithCancel(context.Background())
	defer cancel()
	addr := freeAddr(t)
	go func() {
		_ = Serve(ctx, addr, authority, func(dst net.IP) ([]string, string, int, bool, bool, bool) {
			if !dst.Equal(stable) {
				return nil, "", 0, false, false, false
			}
			return []string{name}, bridge, httpPort, false, true, true
		})
	}()

	pool := x509.NewCertPool()
	pool.AddCert(parseCertPEM(t, authority.CertificatePEM()))
	client := &http.Client{Transport: &http.Transport{
		ForceAttemptHTTP2: true,
		TLSClientConfig:   &tls.Config{RootCAs: pool, ServerName: name},
		DialContext: func(ctx context.Context, network, _ string) (net.Conn, error) {
			var d net.Dialer
			return d.DialContext(ctx, "tcp", addr)
		},
	}}
	defer client.CloseIdleConnections()
	_ = dialUntil(t, addr).Close()
	resp, err := client.Get("https://" + name + "/")
	if err != nil {
		t.Fatal(err)
	}
	body, err := io.ReadAll(resp.Body)
	_ = resp.Body.Close()
	if err != nil {
		t.Fatal(err)
	}
	mu.Lock()
	major, usedTLS := sawMajor, sawTLS
	mu.Unlock()
	if resp.ProtoMajor != 2 || resp.StatusCode != http.StatusOK || string(body) != "pong" {
		t.Fatalf("client status %d proto %s body %q", resp.StatusCode, resp.Proto, body)
	}
	if resp.Trailer.Get("Grpc-Status") != "0" {
		t.Fatalf("client trailers %#v", resp.Trailer)
	}
	if major != 2 || usedTLS {
		t.Fatalf("h2c backend major %d tls %v", major, usedTLS)
	}
}

func TestUpstreamTransportProtocols(t *testing.T) {
	plain := newUpstreamTransport(false)
	if p := plain.Protocols; p != nil && (!p.HTTP1() || p.UnencryptedHTTP2()) {
		t.Fatalf("shared transport protocols %v", p)
	}
	h2c := newUpstreamTransport(true)
	if p := h2c.Protocols; p == nil || !p.UnencryptedHTTP2() || p.HTTP1() || p.HTTP2() {
		t.Fatalf("h2c transport protocols %v", p)
	}
	if plain == h2c {
		t.Fatal("h2c shares the plain transport")
	}
}

func TestH2CUpstreamDoesNotFallBackToHTTP1(t *testing.T) {
	const name = "rpc.wha.internal"
	reached := make(chan string, 1)
	backend := httptest.NewUnstartedServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		// An HTTP/1 server hands the h2c preface to the handler as PRI.
		if r.Method != "PRI" {
			select {
			case reached <- r.Method + " " + r.Proto:
			default:
			}
		}
		_, _ = w.Write([]byte("HTTP1-ONLY"))
	}))
	// The default server also accepts prior-knowledge h2c.
	http1Only := new(http.Protocols)
	http1Only.SetHTTP1(true)
	backend.Config.Protocols = http1Only
	backend.Start()
	defer backend.Close()
	backendURL, err := url.Parse(backend.URL)
	if err != nil {
		t.Fatal(err)
	}
	bridge, portStr, err := net.SplitHostPort(backendURL.Host)
	if err != nil {
		t.Fatal(err)
	}
	httpPort, err := strconv.Atoi(portStr)
	if err != nil {
		t.Fatal(err)
	}

	authority, err := ca.LoadOrCreate(t.TempDir())
	if err != nil {
		t.Fatal(err)
	}
	stable := net.ParseIP("10.254.253.12")
	setOriginalDst(func(net.Conn) (net.IP, error) { return stable, nil })
	t.Cleanup(func() { setOriginalDst(readOriginalDestination) })
	ctx, cancel := context.WithCancel(context.Background())
	defer cancel()
	addr := freeAddr(t)
	go func() {
		_ = Serve(ctx, addr, authority, func(dst net.IP) ([]string, string, int, bool, bool, bool) {
			if !dst.Equal(stable) {
				return nil, "", 0, false, false, false
			}
			return []string{name}, bridge, httpPort, false, true, true
		})
	}()

	pool := x509.NewCertPool()
	pool.AddCert(parseCertPEM(t, authority.CertificatePEM()))
	client := &http.Client{Transport: &http.Transport{
		TLSClientConfig: &tls.Config{RootCAs: pool, ServerName: name},
		DialContext: func(ctx context.Context, network, _ string) (net.Conn, error) {
			var d net.Dialer
			return d.DialContext(ctx, "tcp", addr)
		},
	}}
	defer client.CloseIdleConnections()
	_ = dialUntil(t, addr).Close()
	resp, err := client.Get("https://" + name + "/")
	if err != nil {
		t.Fatal(err)
	}
	body, _ := io.ReadAll(resp.Body)
	_ = resp.Body.Close()
	if resp.StatusCode != http.StatusBadGateway || string(body) == "HTTP1-ONLY" {
		t.Fatalf("h2c to an HTTP/1.1-only backend: status %d body %q", resp.StatusCode, body)
	}
	select {
	case got := <-reached:
		t.Fatalf("h2c fell back: backend served %s", got)
	default:
	}
}

func TestServeClosesWhenLookupIsNotOK(t *testing.T) {
	setOriginalDst(func(net.Conn) (net.IP, error) {
		return net.ParseIP("10.254.253.99"), nil
	})
	t.Cleanup(func() { setOriginalDst(readOriginalDestination) })

	authority, err := ca.LoadOrCreate(t.TempDir())
	if err != nil {
		t.Fatal(err)
	}
	ctx, cancel := context.WithCancel(context.Background())
	defer cancel()
	addr := freeAddr(t)
	go func() {
		_ = Serve(ctx, addr, authority, func(net.IP) ([]string, string, int, bool, bool, bool) {
			return nil, "", 0, false, false, false
		})
	}()
	assertClosed(t, dialUntil(t, addr))
}

func TestServeClosesWhenLookupIsUnsafe(t *testing.T) {
	setOriginalDst(func(net.Conn) (net.IP, error) {
		return net.ParseIP("10.254.253.10"), nil
	})
	t.Cleanup(func() { setOriginalDst(readOriginalDestination) })

	authority, err := ca.LoadOrCreate(t.TempDir())
	if err != nil {
		t.Fatal(err)
	}
	backend := listenLocal(t)
	defer backend.ln.Close()
	for _, tc := range []struct {
		label  string
		name   string
		bridge string
		port   int
	}{
		{"name outside zone", "evil.example.com", "127.0.0.1", backend.port},
		{"empty name", "", "127.0.0.1", backend.port},
		{"bridge host name", "web.wha.internal", "localhost", backend.port},
		{"unspecified ipv4 bridge", "web.wha.internal", "0.0.0.0", backend.port},
		{"unspecified ipv6 bridge", "web.wha.internal", "::", backend.port},
		{"multicast bridge", "web.wha.internal", "224.0.0.1", backend.port},
		{"zero port", "web.wha.internal", "127.0.0.1", 0},
		{"port too high", "web.wha.internal", "127.0.0.1", 65536},
	} {
		t.Run(tc.label, func(t *testing.T) {
			ctx, cancel := context.WithCancel(context.Background())
			defer cancel()
			addr := freeAddr(t)
			go func() {
				_ = Serve(ctx, addr, authority, func(net.IP) ([]string, string, int, bool, bool, bool) {
					return []string{tc.name}, tc.bridge, tc.port, false, false, true
				})
			}()
			assertClosed(t, dialUntil(t, addr))
		})
	}
}

func TestServeClosesWithoutOriginalDestination(t *testing.T) {
	setOriginalDst(readOriginalDestination)
	t.Cleanup(func() { setOriginalDst(readOriginalDestination) })

	authority, err := ca.LoadOrCreate(t.TempDir())
	if err != nil {
		t.Fatal(err)
	}
	ctx, cancel := context.WithCancel(context.Background())
	defer cancel()
	addr := freeAddr(t)
	go func() {
		_ = Serve(ctx, addr, authority, func(net.IP) ([]string, string, int, bool, bool, bool) {
			t.Error("lookup called without an original destination")
			return []string{"web.wha.internal"}, "127.0.0.1", 80, false, false, true
		})
	}()
	assertClosed(t, dialUntil(t, addr))
}

func TestWhaliasNameTerminatesAndOtherNamePassesThrough(t *testing.T) {
	const name = "web.wha.internal"
	const foreign = "other.example"
	backend := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		_, _ = w.Write([]byte("FROM-LABELED-PORT"))
	}))
	defer backend.Close()
	backendURL, err := url.Parse(backend.URL)
	if err != nil {
		t.Fatal(err)
	}
	bridge, portStr, err := net.SplitHostPort(backendURL.Host)
	if err != nil {
		t.Fatal(err)
	}
	httpPort, err := strconv.Atoi(portStr)
	if err != nil {
		t.Fatal(err)
	}
	leaf, containerCert := selfSigned(t, foreign)
	tlsLn, err := tls.Listen("tcp", net.JoinHostPort(bridge, "0"), &tls.Config{
		Certificates: []tls.Certificate{leaf},
	})
	if err != nil {
		t.Fatal(err)
	}
	defer tlsLn.Close()
	oldHTTPS := probeHTTPSPort
	probeHTTPSPort = tlsLn.Addr().(*net.TCPAddr).Port
	t.Cleanup(func() { probeHTTPSPort = oldHTTPS })
	go func() {
		for {
			c, err := tlsLn.Accept()
			if err != nil {
				return
			}
			go func(c net.Conn) {
				defer c.Close()
				_, _ = io.Copy(io.Discard, c)
			}(c)
		}
	}()

	authority, err := ca.LoadOrCreate(t.TempDir())
	if err != nil {
		t.Fatal(err)
	}
	stable := net.ParseIP("10.254.253.10")
	setOriginalDst(func(net.Conn) (net.IP, error) { return stable, nil })
	t.Cleanup(func() { setOriginalDst(readOriginalDestination) })
	ctx, cancel := context.WithCancel(context.Background())
	defer cancel()
	addr := freeAddr(t)
	go func() {
		_ = Serve(ctx, addr, authority, func(dst net.IP) ([]string, string, int, bool, bool, bool) {
			if !dst.Equal(stable) {
				return nil, "", 0, false, false, false
			}
			return []string{name}, bridge, httpPort, true, false, true
		})
	}()

	pool := x509.NewCertPool()
	pool.AddCert(parseCertPEM(t, authority.CertificatePEM()))
	client := &http.Client{Transport: &http.Transport{
		TLSClientConfig: &tls.Config{RootCAs: pool, ServerName: name},
		DialContext: func(ctx context.Context, network, _ string) (net.Conn, error) {
			var d net.Dialer
			return d.DialContext(ctx, "tcp", addr)
		},
	}}
	defer client.CloseIdleConnections()
	resp, err := client.Get("https://" + name + "/")
	if err != nil {
		t.Fatal(err)
	}
	gotBody, err := io.ReadAll(resp.Body)
	_ = resp.Body.Close()
	if err != nil {
		t.Fatal(err)
	}
	if resp.TLS == nil || len(resp.TLS.PeerCertificates) == 0 || !hasDNSName(resp.TLS.PeerCertificates[0].DNSNames, name) {
		t.Fatalf("whalias peer %#v", resp.TLS)
	}
	if resp.StatusCode != http.StatusOK || string(gotBody) != "FROM-LABELED-PORT" {
		t.Fatalf("whalias response status %d body %q", resp.StatusCode, gotBody)
	}

	containerPool := x509.NewCertPool()
	containerPool.AddCert(containerCert)
	other := tls.Client(dialUntil(t, addr), &tls.Config{RootCAs: containerPool, ServerName: foreign})
	if err := other.Handshake(); err != nil {
		t.Fatal(err)
	}
	peer := other.ConnectionState().PeerCertificates
	_ = other.Close()
	if len(peer) == 0 || !peer[0].Equal(containerCert) || hasDNSName(peer[0].DNSNames, name) {
		t.Fatalf("foreign name saw %#v", peer)
	}

	// A ClientHello with no server name is pass-through when 443 accepted.
	bare := tls.Client(dialUntil(t, addr), &tls.Config{InsecureSkipVerify: true})
	if err := bare.Handshake(); err != nil {
		t.Fatal(err)
	}
	barePeer := bare.ConnectionState().PeerCertificates
	_ = bare.Close()
	if len(barePeer) == 0 || !barePeer[0].Equal(containerCert) {
		t.Fatalf("missing server name saw %#v", barePeer)
	}
}

func TestForeignNameClosesWhen443IsClosed(t *testing.T) {
	leaf, containerCert := selfSigned(t, "other.example")
	tlsLn, err := tls.Listen("tcp", "127.0.0.1:0", &tls.Config{Certificates: []tls.Certificate{leaf}})
	if err != nil {
		t.Fatal(err)
	}
	defer tlsLn.Close()
	oldHTTPS := probeHTTPSPort
	probeHTTPSPort = tlsLn.Addr().(*net.TCPAddr).Port
	t.Cleanup(func() { probeHTTPSPort = oldHTTPS })
	accepted := make(chan struct{}, 1)
	go func() {
		c, err := tlsLn.Accept()
		if err != nil {
			return
		}
		accepted <- struct{}{}
		_ = c.Close()
	}()

	authority, err := ca.LoadOrCreate(t.TempDir())
	if err != nil {
		t.Fatal(err)
	}
	stable := net.ParseIP("10.254.253.10")
	setOriginalDst(func(net.Conn) (net.IP, error) { return stable, nil })
	t.Cleanup(func() { setOriginalDst(readOriginalDestination) })
	ctx, cancel := context.WithCancel(context.Background())
	defer cancel()
	addr := freeAddr(t)
	go func() {
		_ = Serve(ctx, addr, authority, func(net.IP) ([]string, string, int, bool, bool, bool) {
			return []string{"web.wha.internal"}, "127.0.0.1", 80, false, false, true
		})
	}()
	conn := dialUntil(t, addr)
	defer conn.Close()
	client := tls.Client(conn, &tls.Config{RootCAs: poolWith(containerCert), ServerName: "other.example"})
	if err := client.Handshake(); err == nil {
		t.Fatal("foreign name was proxied or passed through")
	}
	select {
	case <-accepted:
		t.Fatal("foreign name was spliced to 443")
	default:
	}
}

func TestSpliceKeepsBackendReplyAfterClientHalfClose(t *testing.T) {
	backendLn, err := net.Listen("tcp", "127.0.0.1:0")
	if err != nil {
		t.Fatal(err)
	}
	defer backendLn.Close()
	backendGot := make(chan string, 1)
	go func() {
		c, err := backendLn.Accept()
		if err != nil {
			return
		}
		defer c.Close()
		got, _ := io.ReadAll(c)
		backendGot <- string(got)
		_, _ = c.Write([]byte("REPLY-AFTER-EOF"))
	}()

	frontLn, err := net.Listen("tcp", "127.0.0.1:0")
	if err != nil {
		t.Fatal(err)
	}
	defer frontLn.Close()
	client, err := net.Dial("tcp", frontLn.Addr().String())
	if err != nil {
		t.Fatal(err)
	}
	defer client.Close()
	server, err := frontLn.Accept()
	if err != nil {
		t.Fatal(err)
	}
	ctx, cancel := context.WithCancel(context.Background())
	defer cancel()
	spliced := make(chan struct{})
	go func() {
		defer close(spliced)
		port := backendLn.Addr().(*net.TCPAddr).Port
		spliceTLS(ctx, server, []byte("HELLO"), "127.0.0.1", port)
	}()

	if _, err := client.Write([]byte("-REST")); err != nil {
		t.Fatal(err)
	}
	if err := client.(*net.TCPConn).CloseWrite(); err != nil {
		t.Fatal(err)
	}
	_ = client.SetReadDeadline(time.Now().Add(5 * time.Second))
	reply, err := io.ReadAll(client)
	if err != nil {
		t.Fatal(err)
	}
	if got := <-backendGot; got != "HELLO-REST" {
		t.Fatalf("backend got %q", got)
	}
	if string(reply) != "REPLY-AFTER-EOF" {
		t.Fatalf("client got %q after half-close", reply)
	}
	select {
	case <-spliced:
	case <-time.After(5 * time.Second):
		t.Fatal("splice did not return after both directions ended")
	}
}

func poolWith(cert *x509.Certificate) *x509.CertPool {
	pool := x509.NewCertPool()
	pool.AddCert(cert)
	return pool
}

func selfSigned(t *testing.T, name string) (tls.Certificate, *x509.Certificate) {
	t.Helper()
	key, err := ecdsa.GenerateKey(elliptic.P256(), rand.Reader)
	if err != nil {
		t.Fatal(err)
	}
	tmpl := &x509.Certificate{
		SerialNumber: big.NewInt(1),
		Subject:      pkix.Name{CommonName: name},
		DNSNames:     []string{name},
		NotBefore:    time.Now().Add(-time.Hour),
		NotAfter:     time.Now().Add(time.Hour),
		KeyUsage:     x509.KeyUsageDigitalSignature,
		ExtKeyUsage:  []x509.ExtKeyUsage{x509.ExtKeyUsageServerAuth},
	}
	der, err := x509.CreateCertificate(rand.Reader, tmpl, tmpl, &key.PublicKey, key)
	if err != nil {
		t.Fatal(err)
	}
	parsed, err := x509.ParseCertificate(der)
	if err != nil {
		t.Fatal(err)
	}
	return tls.Certificate{Certificate: [][]byte{der}, PrivateKey: key}, parsed
}

func hasDNSName(names []string, want string) bool {
	for _, name := range names {
		if name == want {
			return true
		}
	}
	return false
}

func mustProbe(t *testing.T, ctx context.Context, label string) Decision {
	t.Helper()
	got, err := Probe(ctx, "127.0.0.1", label)
	if err != nil {
		t.Fatal(err)
	}
	return got
}

type localListener struct {
	ln   net.Listener
	port int
}

func listenLocal(t *testing.T) *localListener {
	t.Helper()
	ln, err := net.Listen("tcp", "127.0.0.1:0")
	if err != nil {
		t.Fatal(err)
	}
	go func() {
		for {
			conn, err := ln.Accept()
			if err != nil {
				return
			}
			_ = conn.Close()
		}
	}()
	return &localListener{ln: ln, port: ln.Addr().(*net.TCPAddr).Port}
}

func closedPort(t *testing.T) int {
	t.Helper()
	ln, err := net.Listen("tcp", "127.0.0.1:0")
	if err != nil {
		t.Fatal(err)
	}
	port := ln.Addr().(*net.TCPAddr).Port
	if err := ln.Close(); err != nil {
		t.Fatal(err)
	}
	return port
}

func freeAddr(t *testing.T) string {
	t.Helper()
	ln, err := net.Listen("tcp", "127.0.0.1:0")
	if err != nil {
		t.Fatal(err)
	}
	addr := ln.Addr().String()
	if err := ln.Close(); err != nil {
		t.Fatal(err)
	}
	return addr
}

func dialUntil(t *testing.T, addr string) net.Conn {
	t.Helper()
	deadline := time.Now().Add(3 * time.Second)
	var last error
	for time.Now().Before(deadline) {
		conn, err := net.DialTimeout("tcp", addr, 200*time.Millisecond)
		if err == nil {
			return conn
		}
		last = err
		time.Sleep(20 * time.Millisecond)
	}
	t.Fatalf("dial %s: %v", addr, last)
	return nil
}

func assertClosed(t *testing.T, conn net.Conn) {
	t.Helper()
	defer conn.Close()
	_ = conn.SetReadDeadline(time.Now().Add(2 * time.Second))
	buf := make([]byte, 8)
	n, err := conn.Read(buf)
	if n != 0 || !errors.Is(err, io.EOF) {
		t.Fatalf("closed connection: n=%d err=%v data=%q", n, err, buf[:n])
	}
}

func parseCertPEM(t *testing.T, certPEM []byte) *x509.Certificate {
	t.Helper()
	block, _ := pem.Decode(certPEM)
	if block == nil {
		t.Fatal("no PEM block")
	}
	cert, err := x509.ParseCertificate(block.Bytes)
	if err != nil {
		t.Fatal(err)
	}
	return cert
}
