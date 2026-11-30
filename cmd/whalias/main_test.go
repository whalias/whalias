package main

import (
	"bytes"
	"context"
	"encoding/json"
	"errors"
	"net"
	"os"
	"path/filepath"
	"strings"
	"testing"

	"github.com/whalias/whalias/internal/address"
	"github.com/whalias/whalias/internal/ca"
	"github.com/whalias/whalias/internal/docker"
	"github.com/whalias/whalias/internal/join"
	"github.com/whalias/whalias/internal/proxy"
	"github.com/whalias/whalias/internal/wg"
)

func TestProxyListensOnTunnelAddress(t *testing.T) {
	host, port, err := net.SplitHostPort(proxyAddr)
	if err != nil {
		t.Fatal(err)
	}
	if want := strings.TrimSuffix(wg.Address, "/32"); host != want {
		t.Fatalf("proxy host %s, want wg0 address %s", host, want)
	}
	if port != "8443" {
		t.Fatalf("proxy port %s", port)
	}
}

func TestBridgeIPUsesJoinedProjectNetworksOnly(t *testing.T) {
	ctr := docker.Container{Networks: map[string]docker.Endpoint{
		"a_unjoined": {NetworkID: "u", IP: "172.30.0.5"},
		"b_stable":   {NetworkID: "s", IP: "10.254.253.9"},
		"c_zero":     {NetworkID: "z", IP: "0.0.0.0"},
		"d_mcast":    {NetworkID: "m", IP: "224.0.0.1"},
		"bridge":     {NetworkID: "d", IP: "172.17.0.2"},
		"whalias":    {NetworkID: "w", IP: "172.19.0.3"},
		"z_project":  {NetworkID: "p", IP: "172.20.0.4"},
	}}
	joined := map[string]bool{"s": true, "z": true, "m": true, "d": true, "w": true, "p": true}
	if got := bridgeIP(ctr, func(id string) bool { return joined[id] }); got != "172.20.0.4" {
		t.Fatalf("bridge %q", got)
	}
	ctr.State = "exited"
	if got := bridgeIP(ctr, func(id string) bool { return joined[id] }); got != "" {
		t.Fatalf("bridge %q for exited container", got)
	}
	ctr.State = "running"
	delete(joined, "p")
	if got := bridgeIP(ctr, func(id string) bool { return joined[id] }); got != "" {
		t.Fatalf("bridge %q without a joined project network", got)
	}
}

func TestDestroyClearsNATAndProxyKeepsDNS(t *testing.T) {
	ctx := context.Background()
	dir := t.TempDir()
	book, err := address.Open(filepath.Join(dir, "addresses.json"))
	if err != nil {
		t.Fatal(err)
	}
	joinRun := &fakeJoinRunner{}
	conn := &fakeConnector{}
	mgr, err := join.New("self-id", filepath.Join(dir, "left.json"), conn, joinRun)
	if err != nil {
		t.Fatal(err)
	}
	if err := mgr.CaptureHome(ctx, "172.19.0.1", "172.19.0.2"); err != nil {
		t.Fatal(err)
	}
	api := &fakeDocker{
		self: docker.Container{
			ID:   "self-id",
			Name: "whalias",
			Networks: map[string]docker.Endpoint{
				"whalias": {NetworkID: "net-home", IP: "172.19.0.2", Gateway: "172.19.0.1"},
				"proj":    {NetworkID: "net-proj", IP: "172.20.0.2"},
			},
		},
		networks: []docker.Network{
			{ID: "net-home", Name: "whalias", Driver: "bridge", Subnet: "172.19.0.0/16", Gateway: "172.19.0.1"},
			{ID: "net-proj", Name: "proj", Driver: "bridge", Subnet: "172.20.0.0/16"},
		},
		containers: map[string]docker.Container{
			"web-1": {
				ID:    "web-1",
				Name:  "web",
				State: "running",
				Networks: map[string]docker.Endpoint{
					"proj": {NetworkID: "net-proj", IP: "172.20.0.5"},
				},
			},
		},
	}
	natRun := &fakeNATRunner{}
	ctrl := &controller{
		book:   book,
		cli:    api,
		natRun: natRun,
		join:   mgr,
		selfID: "self-id",
		probe: func(context.Context, string, string) (proxy.Decision, error) {
			return proxy.Decision{Redirect: true, HTTPPort: 80}, nil
		},
	}

	ctrl.reconcile(ctx)
	ips, ok := book.Records("web.wha.internal")
	if !ok || len(ips) != 1 || ips[0].String() != "10.254.253.1" {
		t.Fatalf("records %v ok=%v", ips, ok)
	}
	if _, bridge, port, _, _, ok := book.Lookup(ips[0]); !ok || bridge != "172.20.0.5" || port != 80 {
		t.Fatalf("lookup bridge=%q port=%d ok=%v", bridge, port, ok)
	}

	// Simulate docker rm -f web: container disappears and destroy event arrives.
	delete(api.containers, "web-1")
	natRun.listOut = "Chain PREROUTING (policy ACCEPT)\n" +
		"num  target     prot opt source               destination\n" +
		"1    REDIRECT   tcp  --  0.0.0.0/0            10.254.253.1         tcp dpt:443 redir ports 8443\n" +
		"2    DNAT       all  --  0.0.0.0/0            10.254.253.1         to:172.20.0.5\n"
	natRun.calls = nil
	ctrl.handle(ctx, docker.Event{Type: "container", Action: "destroy", ID: "web-1"})

	if _, _, _, _, _, ok := book.Lookup(ips[0]); ok {
		t.Fatal("proxy target remained set after container destroy")
	}
	if kept, ok := book.Records("web.wha.internal"); !ok || len(kept) != 1 || kept[0].String() != "10.254.253.1" {
		t.Fatalf("DNS record did not survive destroy: %v ok=%v", kept, ok)
	}
	if !natRun.has("iptables -t nat -D PREROUTING 2") || !natRun.has("iptables -t nat -D PREROUTING 1") {
		t.Fatalf("NAT rules were not deleted by line number: %#v", natRun.calls)
	}
}

func TestSelfDisconnectClearsContainerNATAndFailedSelfInspectSkipsReconcile(t *testing.T) {
	ctx := context.Background()
	dir := t.TempDir()
	book, err := address.Open(filepath.Join(dir, "addresses.json"))
	if err != nil {
		t.Fatal(err)
	}
	joinRun := &fakeJoinRunner{}
	conn := &fakeConnector{}
	mgr, err := join.New("self-id", filepath.Join(dir, "left.json"), conn, joinRun)
	if err != nil {
		t.Fatal(err)
	}
	if err := mgr.CaptureHome(ctx, "172.19.0.1", "172.19.0.2"); err != nil {
		t.Fatal(err)
	}
	api := &fakeDocker{
		self: docker.Container{
			ID:   "self-id",
			Name: "whalias",
			Networks: map[string]docker.Endpoint{
				"whalias": {NetworkID: "net-home", IP: "172.19.0.2", Gateway: "172.19.0.1"},
				"proj":    {NetworkID: "net-proj", IP: "172.20.0.2"},
			},
		},
		networks: []docker.Network{
			{ID: "net-home", Name: "whalias", Driver: "bridge", Subnet: "172.19.0.0/16", Gateway: "172.19.0.1"},
			{ID: "net-proj", Name: "proj", Driver: "bridge", Subnet: "172.20.0.0/16"},
			{ID: "net-new", Name: "proj2", Driver: "bridge", Subnet: "172.21.0.0/16"},
		},
		containers: map[string]docker.Container{
			"web-1": {
				ID:    "web-1",
				Name:  "web",
				State: "running",
				Networks: map[string]docker.Endpoint{
					"proj": {NetworkID: "net-proj", IP: "172.20.0.5"},
				},
			},
		},
	}
	natRun := &fakeNATRunner{}
	ctrl := &controller{
		book:   book,
		cli:    api,
		natRun: natRun,
		join:   mgr,
		selfID: "self-id",
		probe: func(context.Context, string, string) (proxy.Decision, error) {
			return proxy.Decision{Redirect: true, HTTPPort: 80}, nil
		},
	}

	// When inspecting self fails on reconcile, join nothing and leave containers untouched.
	api.selfErr = errors.New("docker inspect failed")
	ctrl.reconcile(ctx)
	if len(conn.connects) != 0 {
		t.Fatalf("joined networks after failed self inspect: %#v", conn.connects)
	}
	if len(book.Entries()) != 0 {
		t.Fatalf("synced containers after failed self inspect: %#v", book.Entries())
	}

	// Succeed reconcile, then simulate user disconnecting whalias from net-proj.
	api.selfErr = nil
	ctrl.reconcile(ctx)
	ips, ok := book.Records("web.wha.internal")
	if !ok || len(ips) != 1 {
		t.Fatalf("records %v ok=%v", ips, ok)
	}
	if _, _, _, _, _, ok := book.Lookup(ips[0]); !ok {
		t.Fatal("proxy target missing before disconnect")
	}

	natRun.listOut = "Chain PREROUTING (policy ACCEPT)\n" +
		"num  target     prot opt source               destination\n" +
		"1    DNAT       all  --  0.0.0.0/0            10.254.253.1         to:172.20.0.5\n"
	natRun.calls = nil
	ctrl.handle(ctx, docker.Event{
		Type:       "network",
		Action:     "disconnect",
		ID:         "net-proj",
		Attributes: map[string]string{"container": "self-id"},
	})
	if _, _, _, _, _, ok := book.Lookup(ips[0]); ok {
		t.Fatal("proxy target remained set after controller disconnected from proj")
	}
	if !natRun.has("iptables -t nat -D PREROUTING 1") {
		t.Fatalf("NAT rule was not removed on self disconnect: %#v", natRun.calls)
	}
	if kept, ok := book.Records("web.wha.internal"); !ok || len(kept) != 1 {
		t.Fatalf("DNS record dropped on self disconnect: %v ok=%v", kept, ok)
	}
	t.Setenv("WHALIAS_DATA", dir)
	doc := mustLS(t)
	row, ok := doc.byName("web.wha.internal")
	if !ok || !row.Running || row.DNAT != nil || row.URL != nil || row.Certificate != nil || row.Container != "web" {
		t.Fatalf("disconnect row %#v ok=%v", row, ok)
	}
}

func TestLSExportsHTTPSAndOmitsAMissingTarget(t *testing.T) {
	ctx := context.Background()
	dir := t.TempDir()
	t.Setenv("WHALIAS_DATA", dir)
	book, err := address.Open(filepath.Join(dir, "addresses.json"))
	if err != nil {
		t.Fatal(err)
	}
	joinRun := &fakeJoinRunner{}
	conn := &fakeConnector{}
	mgr, err := join.New("self-id", filepath.Join(dir, "left.json"), conn, joinRun)
	if err != nil {
		t.Fatal(err)
	}
	if err := mgr.CaptureHome(ctx, "172.19.0.1", "172.19.0.2"); err != nil {
		t.Fatal(err)
	}
	api := &fakeDocker{
		self: docker.Container{
			ID:   "self-id",
			Name: "whalias",
			Networks: map[string]docker.Endpoint{
				"whalias": {NetworkID: "net-home", IP: "172.19.0.2", Gateway: "172.19.0.1"},
				"proj":    {NetworkID: "net-proj", IP: "172.20.0.2"},
			},
		},
		networks: []docker.Network{
			{ID: "net-home", Name: "whalias", Driver: "bridge", Subnet: "172.19.0.0/16", Gateway: "172.19.0.1"},
			{ID: "net-proj", Name: "proj", Driver: "bridge", Subnet: "172.20.0.0/16"},
		},
		containers: map[string]docker.Container{
			"tls-1": {
				ID:    "tls-1",
				Name:  "tls",
				State: "running",
				Networks: map[string]docker.Endpoint{
					"proj": {NetworkID: "net-proj", IP: "172.20.0.5"},
				},
			},
			"web-1": {
				ID:    "web-1",
				Name:  "demo-web-1",
				State: "running",
				Labels: map[string]string{
					"com.docker.compose.project":          "demo",
					"com.docker.compose.service":          "web",
					"com.docker.compose.container-number": "1",
				},
				Networks: map[string]docker.Endpoint{
					"proj": {NetworkID: "net-proj", IP: "172.20.0.6"},
				},
			},
			"db-1": {
				ID:    "db-1",
				Name:  "db",
				State: "running",
				Networks: map[string]docker.Endpoint{
					"proj": {NetworkID: "net-proj", IP: "172.20.0.7"},
				},
			},
		},
	}
	ctrl := &controller{
		book:   book,
		cli:    api,
		natRun: &fakeNATRunner{},
		join:   mgr,
		selfID: "self-id",
		probe: func(_ context.Context, bridge, _ string) (proxy.Decision, error) {
			switch bridge {
			case "172.20.0.5":
				return proxy.Decision{HTTPS: true}, nil
			case "172.20.0.6":
				return proxy.Decision{Redirect: true, HTTPPort: 3000}, nil
			default:
				return proxy.Decision{}, nil
			}
		},
	}
	ctrl.reconcile(ctx)

	doc := mustLS(t)
	if doc.SchemaVersion != 1 {
		t.Fatalf("schemaVersion %d", doc.SchemaVersion)
	}
	if strings.Contains(doc.raw, `"url":""`) || strings.Contains(doc.raw, `"certificate":""`) || strings.Contains(doc.raw, "http://") {
		t.Fatalf("empty or plain-HTTP link in %s", doc.raw)
	}
	tlsRow, ok := doc.byName("tls.wha.internal")
	if !ok || !tlsRow.Running || tlsRow.Container != "tls" || tlsRow.Source != "container" {
		t.Fatalf("tls row %#v", tlsRow)
	}
	if tlsRow.DNAT == nil || *tlsRow.DNAT != "172.20.0.5" || tlsRow.URL == nil || *tlsRow.URL != "https://tls.wha.internal" || tlsRow.Certificate == nil || *tlsRow.Certificate != "container" {
		t.Fatalf("tls link %#v", tlsRow)
	}
	webContainer, ok := doc.byName("demo-web-1.wha.internal")
	webCompose, composeOK := doc.byName("web.demo.wha.internal")
	if !ok || !composeOK {
		t.Fatalf("compose names missing: %s", doc.raw)
	}
	if webContainer.Source != "container" || webCompose.Source != "compose" || webContainer.Container != "demo-web-1" || webCompose.Container != "demo-web-1" {
		t.Fatalf("sources %#v %#v", webContainer, webCompose)
	}
	if webContainer.Address != webCompose.Address || webContainer.Address == "" {
		t.Fatalf("compose addresses %#v %#v", webContainer, webCompose)
	}
	for _, row := range []lsName{webContainer, webCompose} {
		if row.URL == nil || row.Certificate == nil || *row.Certificate != "whalias" || !row.Running {
			t.Fatalf("proxied row %#v", row)
		}
		if *row.URL != "https://"+row.Name || strings.Contains(*row.URL, ":3000") {
			t.Fatalf("proxied url %q", *row.URL)
		}
		if row.DNAT == nil || *row.DNAT != "172.20.0.6" {
			t.Fatalf("proxied dnat %#v", row)
		}
	}
	dbRow, ok := doc.byName("db.wha.internal")
	if !ok || !dbRow.Running || dbRow.URL != nil || dbRow.Certificate != nil || dbRow.DNAT == nil || *dbRow.DNAT != "172.20.0.7" {
		t.Fatalf("db row %#v", dbRow)
	}
	if _, _, _, _, _, ok := book.Lookup(net.ParseIP(dbRow.Address)); ok {
		t.Fatal("db with no HTTP port was offered to the proxy")
	}
	webNames, webBridge, webPort, _, _, ok := book.Lookup(net.ParseIP(webContainer.Address))
	if !ok || webBridge != "172.20.0.6" || webPort != 3000 || !containsAll(webNames, "demo-web-1.wha.internal", "web.demo.wha.internal") {
		t.Fatalf("proxy names %#v %s %d %v", webNames, webBridge, webPort, ok)
	}
	if _, _, _, _, _, ok := book.Lookup(net.ParseIP(tlsRow.Address)); ok {
		t.Fatal("TCP 443 pass-through was offered to the proxy")
	}

	var textOut, textErr bytes.Buffer
	if code := runCLI(ctx, []string{"ls"}, &textOut, &textErr); code != 0 || textErr.Len() != 0 {
		t.Fatalf("ls text code %d err %q", code, textErr.String())
	}
	text := textOut.String()
	for _, link := range []string{"https://tls.wha.internal", "https://demo-web-1.wha.internal", "https://web.demo.wha.internal"} {
		if !strings.Contains(text, link) {
			t.Fatalf("human listing missing %s:\n%s", link, text)
		}
	}
	for _, line := range strings.Split(text, "\n") {
		if strings.Contains(line, "db.wha.internal") && strings.Contains(line, "https://") {
			t.Fatalf("human listing showed a URL for db: %s", line)
		}
	}

	db := api.containers["db-1"]
	db.State = "exited"
	api.containers["db-1"] = db
	ctrl.reconcile(ctx)
	stopped := mustLS(t)
	dbRow, ok = stopped.byName("db.wha.internal")
	if !ok || dbRow.Running || dbRow.DNAT != nil || dbRow.URL != nil || dbRow.Certificate != nil || dbRow.Container != "db" {
		t.Fatalf("stopped db %#v", dbRow)
	}
	if kept, ok := book.Records("db.wha.internal"); !ok || len(kept) != 1 || kept[0].String() != dbRow.Address {
		t.Fatalf("stop dropped DNS: %v %v", kept, ok)
	}

	delete(api.containers, "db-1")
	ctrl.reconcile(ctx)
	removed := mustLS(t)
	if _, ok := removed.byName("db.wha.internal"); ok {
		t.Fatalf("removed db still listed: %s", removed.raw)
	}
	if kept, ok := book.Records("db.wha.internal"); !ok || len(kept) != 1 {
		t.Fatalf("destroy dropped DNS: %v %v", kept, ok)
	}
	if _, ok := removed.byName("tls.wha.internal"); !ok {
		t.Fatal("tls disappeared with db")
	}
}

func TestLSCertificateFollowsHTTPPortLabel(t *testing.T) {
	// These are the three decisions Probe returns: a labeled HTTP port that
	// accepts even when 443 is open, a labeled port that is closed, and an
	// empty label when 443 accepts.
	ctx := context.Background()
	dir := t.TempDir()
	t.Setenv("WHALIAS_DATA", dir)
	book, err := address.Open(filepath.Join(dir, "addresses.json"))
	if err != nil {
		t.Fatal(err)
	}
	joinRun := &fakeJoinRunner{}
	mgr, err := join.New("self-id", filepath.Join(dir, "left.json"), &fakeConnector{}, joinRun)
	if err != nil {
		t.Fatal(err)
	}
	if err := mgr.CaptureHome(ctx, "172.19.0.1", "172.19.0.2"); err != nil {
		t.Fatal(err)
	}
	api := &fakeDocker{
		self: docker.Container{
			ID:   "self-id",
			Name: "whalias",
			Networks: map[string]docker.Endpoint{
				"whalias": {NetworkID: "net-home", IP: "172.19.0.2", Gateway: "172.19.0.1"},
				"proj":    {NetworkID: "net-proj", IP: "172.20.0.2"},
			},
		},
		networks: []docker.Network{
			{ID: "net-home", Name: "whalias", Driver: "bridge", Subnet: "172.19.0.0/16", Gateway: "172.19.0.1"},
			{ID: "net-proj", Name: "proj", Driver: "bridge", Subnet: "172.20.0.0/16"},
		},
		containers: map[string]docker.Container{
			"app": {
				ID: "app", Name: "app", State: "running",
				Labels:   map[string]string{"dev.whalias.http-port": "8080"},
				Networks: map[string]docker.Endpoint{"proj": {NetworkID: "net-proj", IP: "172.20.0.5"}},
			},
			"rpc": {
				ID: "rpc", Name: "rpc", State: "running",
				Labels: map[string]string{
					"dev.whalias.http-port": "8080",
					"dev.whalias.upstream":  "h2c",
				},
				Networks: map[string]docker.Endpoint{"proj": {NetworkID: "net-proj", IP: "172.20.0.8"}},
			},
			"other": {
				ID: "other", Name: "other", State: "running",
				Labels: map[string]string{
					"dev.whalias.http-port": "8080",
					"dev.whalias.upstream":  "HTTP/2",
				},
				Networks: map[string]docker.Endpoint{"proj": {NetworkID: "net-proj", IP: "172.20.0.9"}},
			},
			"upper": {
				ID: "upper", Name: "upper", State: "running",
				Labels: map[string]string{
					"dev.whalias.http-port": "8080",
					"dev.whalias.upstream":  "H2C",
				},
				Networks: map[string]docker.Endpoint{"proj": {NetworkID: "net-proj", IP: "172.20.0.10"}},
			},
			"closed": {
				ID: "closed", Name: "closed", State: "running",
				Labels: map[string]string{
					"dev.whalias.http-port": "3000",
					"dev.whalias.upstream":  "h2c",
				},
				Networks: map[string]docker.Endpoint{"proj": {NetworkID: "net-proj", IP: "172.20.0.6"}},
			},
			"plain": {
				ID: "plain", Name: "plain", State: "running",
				Networks: map[string]docker.Endpoint{"proj": {NetworkID: "net-proj", IP: "172.20.0.7"}},
			},
		},
	}
	natRun := &fakeNATRunner{}
	ctrl := &controller{
		book: book, cli: api, natRun: natRun, join: mgr, selfID: "self-id",
		probe: func(_ context.Context, bridge, label string) (proxy.Decision, error) {
			switch label {
			case "8080":
				return proxy.Decision{HTTPS: true, Redirect: true, HTTPPort: 8080}, nil
			case "3000":
				return proxy.Decision{}, nil
			case "":
				return proxy.Decision{HTTPS: true}, nil
			default:
				t.Fatalf("unexpected label %q", label)
				return proxy.Decision{}, nil
			}
		},
	}
	ctrl.reconcile(ctx)

	doc := mustLS(t)
	if strings.Contains(doc.raw, "http://") || strings.Contains(doc.raw, ":8080") || strings.Contains(doc.raw, ":3000") || strings.Contains(doc.raw, "h2c") || strings.Contains(doc.raw, "upstream") {
		t.Fatalf("url carried a port, plain HTTP, or an upstream field: %s", doc.raw)
	}
	app, ok := doc.byName("app.wha.internal")
	if !ok || app.URL == nil || *app.URL != "https://app.wha.internal" || app.Certificate == nil || *app.Certificate != "whalias" {
		t.Fatalf("labeled open port: %#v", app)
	}
	names, bridge, port, passThrough, h2c, ok := book.Lookup(net.ParseIP(app.Address))
	if !ok || !passThrough || h2c || bridge != "172.20.0.5" || port != 8080 || len(names) != 1 || names[0] != "app.wha.internal" {
		t.Fatalf("proxy was not offered the labeled name: %#v %s %d h2c %v %v", names, bridge, port, h2c, ok)
	}
	rpc, ok := doc.byName("rpc.wha.internal")
	if !ok || rpc.URL == nil || *rpc.URL != "https://rpc.wha.internal" || rpc.Certificate == nil || *rpc.Certificate != "whalias" {
		t.Fatalf("h2c name: %#v", rpc)
	}
	if _, _, _, _, h2c, ok = book.Lookup(net.ParseIP(rpc.Address)); !ok || !h2c {
		t.Fatalf("h2c label was not offered to the proxy: ok %v h2c %v", ok, h2c)
	}
	other, ok := doc.byName("other.wha.internal")
	if !ok || other.URL == nil || *other.URL != "https://other.wha.internal" || other.Certificate == nil || *other.Certificate != "whalias" {
		t.Fatalf("other upstream: %#v", other)
	}
	if _, _, _, _, h2c, ok = book.Lookup(net.ParseIP(other.Address)); !ok || h2c {
		t.Fatalf("non-h2c upstream label: ok %v h2c %v", ok, h2c)
	}
	upper, ok := doc.byName("upper.wha.internal")
	if !ok {
		t.Fatal("upper.wha.internal missing")
	}
	if _, _, _, _, h2c, ok = book.Lookup(net.ParseIP(upper.Address)); !ok || h2c {
		t.Fatalf("upstream label H2C is not exactly h2c: ok %v h2c %v", ok, h2c)
	}
	closed, ok := doc.byName("closed.wha.internal")
	if !ok || closed.URL != nil || closed.Certificate != nil || closed.DNAT == nil || *closed.DNAT != "172.20.0.6" {
		t.Fatalf("labeled closed port: %#v", closed)
	}
	if _, _, _, _, _, ok := book.Lookup(net.ParseIP(closed.Address)); ok {
		t.Fatal("closed label was offered to the proxy or passed through")
	}
	plain, ok := doc.byName("plain.wha.internal")
	if !ok || plain.URL == nil || *plain.URL != "https://plain.wha.internal" || plain.Certificate == nil || *plain.Certificate != "container" {
		t.Fatalf("empty label: %#v", plain)
	}
	if _, _, _, _, _, ok := book.Lookup(net.ParseIP(plain.Address)); ok {
		t.Fatal("pass-through was offered to the proxy")
	}
	for _, call := range natRun.calls {
		if strings.Contains(call, "--dport 80") || strings.Contains(call, "dpt:80") {
			t.Fatalf("port 80 was redirected: %s", call)
		}
	}
	if !natHas(natRun, app.Address, "REDIRECT") || !natHas(natRun, app.Address, "DNAT") {
		t.Fatalf("labeled port did not redirect 443: %#v", natRun.calls)
	}
	if natHas(natRun, closed.Address, "REDIRECT") || natHas(natRun, plain.Address, "REDIRECT") {
		t.Fatalf("443 redirect installed without a proxy: %#v", natRun.calls)
	}
}

func TestEmptyLSDoesNotCreateTheAddressFile(t *testing.T) {
	dir := t.TempDir()
	t.Setenv("WHALIAS_DATA", dir)
	doc := mustLS(t)
	if doc.SchemaVersion != 1 || doc.Names == nil || len(doc.Names) != 0 {
		t.Fatalf("empty listing %#v raw %s", doc.lsDoc, doc.raw)
	}
	if !strings.Contains(doc.raw, `"names":[]`) {
		t.Fatalf("names was not an empty array: %s", doc.raw)
	}
	if _, err := os.Stat(filepath.Join(dir, "addresses.json")); !os.IsNotExist(err) {
		t.Fatal("ls created addresses.json")
	}
}

func TestDaemonArgsStartController(t *testing.T) {
	orig := runDaemon
	starts := 0
	runDaemon = func(context.Context) error {
		starts++
		return nil
	}
	t.Cleanup(func() { runDaemon = orig })

	var out, errBuf bytes.Buffer
	if code := runCLI(context.Background(), nil, &out, &errBuf); code != 0 || starts != 1 || out.Len() != 0 {
		t.Fatalf("no-arg code %d starts %d out %q err %q", code, starts, out.String(), errBuf.String())
	}
	out.Reset()
	errBuf.Reset()
	if code := runCLI(context.Background(), []string{"controller"}, &out, &errBuf); code != 0 || starts != 2 || out.Len() != 0 {
		t.Fatalf("controller code %d starts %d out %q err %q", code, starts, out.String(), errBuf.String())
	}
	out.Reset()
	errBuf.Reset()
	if code := runCLI(context.Background(), []string{"controller", "extra"}, &out, &errBuf); code == 0 || out.Len() != 0 || starts != 2 {
		t.Fatalf("extra code %d starts %d out %q", code, starts, out.String())
	}
	out.Reset()
	errBuf.Reset()
	if code := runCLI(context.Background(), []string{"nope"}, &out, &errBuf); code == 0 || out.Len() != 0 || starts != 2 {
		t.Fatalf("unknown code %d out %q err %q", code, out.String(), errBuf.String())
	}
	out.Reset()
	errBuf.Reset()
	if code := runCLI(context.Background(), []string{"ls", "--bogus"}, &out, &errBuf); code == 0 || out.Len() != 0 {
		t.Fatalf("bad flag code %d out %q err %q", code, out.String(), errBuf.String())
	}

	runDaemon = func(context.Context) error { return errors.New("boom") }
	out.Reset()
	errBuf.Reset()
	if code := runCLI(context.Background(), nil, &out, &errBuf); code != 1 || out.Len() != 0 || !strings.Contains(errBuf.String(), "boom") {
		t.Fatalf("daemon error code %d out %q err %q", code, out.String(), errBuf.String())
	}
	runDaemon = func(context.Context) error { return context.Canceled }
	out.Reset()
	errBuf.Reset()
	if code := runCLI(context.Background(), []string{"controller"}, &out, &errBuf); code != 0 || out.Len() != 0 || errBuf.Len() != 0 {
		t.Fatalf("cancel code %d out %q err %q", code, out.String(), errBuf.String())
	}
}

func TestCAAndVersion(t *testing.T) {
	dir := t.TempDir()
	t.Setenv("WHALIAS_DATA", dir)
	var out, errBuf bytes.Buffer
	if code := runCLI(context.Background(), []string{"ca"}, &out, &errBuf); code == 0 || out.Len() != 0 {
		t.Fatalf("missing ca code %d out %q err %q", code, out.String(), errBuf.String())
	}
	if _, err := os.Stat(filepath.Join(dir, "ca.crt")); !os.IsNotExist(err) {
		t.Fatal("ca created a certificate")
	}
	if _, err := os.Stat(filepath.Join(dir, "ca.key")); !os.IsNotExist(err) {
		t.Fatal("ca created a key")
	}

	authority, err := ca.LoadOrCreate(dir)
	if err != nil {
		t.Fatal(err)
	}
	keyBefore, err := os.ReadFile(filepath.Join(dir, "ca.key"))
	if err != nil {
		t.Fatal(err)
	}
	out.Reset()
	errBuf.Reset()
	if code := runCLI(context.Background(), []string{"ca"}, &out, &errBuf); code != 0 || errBuf.Len() != 0 {
		t.Fatalf("ca code %d err %q", code, errBuf.String())
	}
	if !bytes.Equal(out.Bytes(), authority.CertificatePEM()) {
		t.Fatal("ca did not print the public PEM")
	}
	if bytes.Contains(out.Bytes(), []byte("PRIVATE KEY")) {
		t.Fatal("ca printed a private key")
	}
	keyAfter, err := os.ReadFile(filepath.Join(dir, "ca.key"))
	if err != nil {
		t.Fatal(err)
	}
	if !bytes.Equal(keyBefore, keyAfter) {
		t.Fatal("ca changed the private key")
	}

	out.Reset()
	errBuf.Reset()
	if code := runCLI(context.Background(), []string{"ca", "--json"}, &out, &errBuf); code != 0 || errBuf.Len() != 0 {
		t.Fatalf("ca --json code %d err %q", code, errBuf.String())
	}
	var caDoc struct {
		SchemaVersion int    `json:"schemaVersion"`
		Certificate   string `json:"certificate"`
	}
	if err := json.Unmarshal(out.Bytes(), &caDoc); err != nil {
		t.Fatal(err)
	}
	if caDoc.SchemaVersion != 1 || caDoc.Certificate != string(authority.CertificatePEM()) {
		t.Fatalf("ca json %#v", caDoc)
	}

	orig := version
	version = "9.9.9-test"
	t.Cleanup(func() { version = orig })
	out.Reset()
	errBuf.Reset()
	if code := runCLI(context.Background(), []string{"version"}, &out, &errBuf); code != 0 || out.String() != "9.9.9-test\n" || errBuf.Len() != 0 {
		t.Fatalf("version code %d out %q err %q", code, out.String(), errBuf.String())
	}
	out.Reset()
	if code := runCLI(context.Background(), []string{"version", "--json"}, &out, &errBuf); code != 0 {
		t.Fatalf("version --json code %d err %q", code, errBuf.String())
	}
	var verDoc struct {
		SchemaVersion int    `json:"schemaVersion"`
		Version       string `json:"version"`
	}
	if err := json.Unmarshal(out.Bytes(), &verDoc); err != nil {
		t.Fatal(err)
	}
	if verDoc.SchemaVersion != 1 || verDoc.Version != "9.9.9-test" {
		t.Fatalf("version json %#v", verDoc)
	}
	out.Reset()
	if code := runCLI(context.Background(), []string{"version", "extra"}, &out, &errBuf); code == 0 || out.Len() != 0 {
		t.Fatalf("version extra code %d out %q", code, out.String())
	}
}

type lsName struct {
	Name        string  `json:"name"`
	Container   string  `json:"container"`
	Source      string  `json:"source"`
	Running     bool    `json:"running"`
	Address     string  `json:"address"`
	DNAT        *string `json:"dnat"`
	URL         *string `json:"url"`
	Certificate *string `json:"certificate"`
}

type lsResult struct {
	lsDoc
	raw string
}

type lsDoc struct {
	SchemaVersion int      `json:"schemaVersion"`
	Names         []lsName `json:"names"`
}

func (r lsResult) byName(name string) (lsName, bool) {
	for _, row := range r.Names {
		if row.Name == name {
			return row, true
		}
	}
	return lsName{}, false
}

func mustLS(t *testing.T) lsResult {
	t.Helper()
	var out, errBuf bytes.Buffer
	code := runCLI(context.Background(), []string{"ls", "--json"}, &out, &errBuf)
	if code != 0 || errBuf.Len() != 0 {
		t.Fatalf("ls --json code %d err %q out %s", code, errBuf.String(), out.String())
	}
	var doc lsDoc
	if err := json.Unmarshal(out.Bytes(), &doc); err != nil {
		t.Fatal(err)
	}
	return lsResult{lsDoc: doc, raw: out.String()}
}

func containsAll(got []string, want ...string) bool {
	seen := map[string]bool{}
	for _, name := range got {
		seen[name] = true
	}
	for _, name := range want {
		if !seen[name] {
			return false
		}
	}
	return len(got) == len(want)
}

type fakeDocker struct {
	self       docker.Container
	selfErr    error
	networks   []docker.Network
	containers map[string]docker.Container
}

func (f *fakeDocker) Events(ctx context.Context) (<-chan docker.Event, <-chan error) {
	return nil, nil
}

func (f *fakeDocker) ListContainers(ctx context.Context) ([]docker.Container, error) {
	out := make([]docker.Container, 0, len(f.containers))
	for _, c := range f.containers {
		out = append(out, c)
	}
	return out, nil
}

func (f *fakeDocker) InspectContainer(ctx context.Context, id string) (docker.Container, error) {
	if id == f.self.ID || id == homeNetwork {
		if f.selfErr != nil {
			return docker.Container{}, f.selfErr
		}
		return f.self, nil
	}
	c, ok := f.containers[id]
	if !ok {
		return docker.Container{}, errors.New("not found")
	}
	return c, nil
}

func (f *fakeDocker) ListNetworks(ctx context.Context) ([]docker.Network, error) {
	return append([]docker.Network(nil), f.networks...), nil
}

func (f *fakeDocker) InspectNetwork(ctx context.Context, id string) (docker.Network, error) {
	for _, n := range f.networks {
		if n.ID == id || n.Name == id {
			return n, nil
		}
	}
	return docker.Network{}, errors.New("not found")
}

type fakeConnector struct {
	connects []string
}

func (f *fakeConnector) Connect(ctx context.Context, networkID, containerID string) error {
	f.connects = append(f.connects, networkID)
	return nil
}

func (f *fakeConnector) Disconnect(ctx context.Context, networkID, containerID string) error {
	return nil
}

type fakeJoinRunner struct{}

func (*fakeJoinRunner) Run(ctx context.Context, name string, args ...string) (string, error) {
	line := strings.Join(append([]string{name}, args...), " ")
	if strings.Contains(line, "addr") {
		return "2: eth0    inet 172.19.0.2/16 brd 172.19.255.255 scope global eth0\n", nil
	}
	return "", nil
}

type fakeNATRunner struct {
	listOut string
	calls   []string
}

func (f *fakeNATRunner) Run(ctx context.Context, name string, args ...string) (string, error) {
	line := strings.Join(append([]string{name}, args...), " ")
	f.calls = append(f.calls, line)
	if strings.Contains(line, "-L PREROUTING") {
		return f.listOut, nil
	}
	return "", nil
}

func natHas(f *fakeNATRunner, ip, kind string) bool {
	for _, call := range f.calls {
		if strings.Contains(call, ip) && strings.Contains(call, kind) {
			return true
		}
	}
	return false
}

func (f *fakeNATRunner) has(want string) bool {
	for _, c := range f.calls {
		if c == want {
			return true
		}
	}
	return false
}
