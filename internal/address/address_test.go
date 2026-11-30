package address

import (
	"net"
	"os"
	"path/filepath"
	"testing"
	"time"
)

func TestIdentityComposeAndName(t *testing.T) {
	labels := map[string]string{
		labelProject: "demo",
		labelService: "web",
		labelNumber:  "1",
	}
	if got := Identity("/demo-web-1", labels); got != "compose:demo/web/1" {
		t.Fatalf("identity %s", got)
	}
	partial := map[string]string{labelProject: "demo", labelService: "web"}
	if got := Identity("/web", partial); got != "name:web" {
		t.Fatalf("fallback identity %s", got)
	}
	if got := Identity("plain", nil); got != "name:plain" {
		t.Fatalf("plain identity %s", got)
	}
}

func TestDNSNames(t *testing.T) {
	labels := map[string]string{labelProject: "my_app", labelService: "web"}
	names, sources := DNSNames("/wizardly_banzai", labels)
	want := []string{"wizardly-banzai.wha.internal", "web.my-app.wha.internal"}
	if len(names) != len(want) {
		t.Fatalf("names %#v", names)
	}
	for i := range want {
		if names[i] != want[i] {
			t.Fatalf("name %d = %s, want %s", i, names[i], want[i])
		}
	}
	if sources[want[0]] != sourceContainer || sources[want[1]] != sourceCompose {
		t.Fatalf("sources %#v", sources)
	}
	dotted, dottedSrc := DNSNames("web.myproject", nil)
	if len(dotted) != 1 || dotted[0] != "web.myproject.wha.internal" || dottedSrc[dotted[0]] != sourceContainer {
		t.Fatalf("dotted %#v sources %#v", dotted, dottedSrc)
	}
	reserved, reservedSrc := DNSNames("whalias", nil)
	if len(reserved) != 0 || len(reservedSrc) != 0 {
		t.Fatalf("reserved name published: %#v %#v", reserved, reservedSrc)
	}
	if got := Preferred(names); got != "web.my-app.wha.internal" {
		t.Fatalf("preferred %s", got)
	}
	// A container literally named web.myproject collides with Compose service
	// web in project myproject. Compose outranks the container name.
	collision, collisionSrc := DNSNames("web.myproject", map[string]string{
		labelProject: "myproject",
		labelService: "web",
	})
	if len(collision) != 1 || collision[0] != "web.myproject.wha.internal" {
		t.Fatalf("collision names %#v", collision)
	}
	if collisionSrc[collision[0]] != sourceCompose {
		t.Fatalf("collision source %q", collisionSrc[collision[0]])
	}
}

func TestAllocateReusePersistAndDNS(t *testing.T) {
	path := filepath.Join(t.TempDir(), "addresses.json")
	book, err := Open(path)
	if err != nil {
		t.Fatal(err)
	}
	labels := map[string]string{labelProject: "demo", labelService: "web", labelNumber: "1"}
	names, sources := DNSNames("demo-web-1", labels)
	ip, err := book.Upsert(Identity("demo-web-1", labels), names, sources)
	if err != nil {
		t.Fatal(err)
	}
	if ip.String() != "10.254.253.1" {
		t.Fatalf("first address %s", ip)
	}
	if _, ipnet, err := net.ParseCIDR(Subnet); err != nil || !ipnet.Contains(ip) {
		t.Fatalf("address outside %s", Subnet)
	}
	again, err := book.Upsert(Identity("demo-web-1", labels), names, sources)
	if err != nil {
		t.Fatal(err)
	}
	if !again.Equal(ip) {
		t.Fatalf("recreate changed address to %s", again)
	}
	otherLabels := map[string]string{labelProject: "demo", labelService: "web", labelNumber: "2"}
	otherNames, otherSources := DNSNames("demo-web-2", otherLabels)
	ip2, err := book.Upsert(Identity("demo-web-2", otherLabels), otherNames, otherSources)
	if err != nil {
		t.Fatal(err)
	}
	if ip2.String() != "10.254.253.2" {
		t.Fatalf("second address %s", ip2)
	}
	id := Identity("demo-web-1", labels)
	if err := book.SetRuntime(id, Runtime{
		Container: "demo-web-1",
		Running:   true,
		Bridge:    "172.18.0.3",
		HTTPPort:  80,
	}); err != nil {
		t.Fatal(err)
	}
	got, ok := book.Records("Web.Demo.wha.internal.")
	if !ok || len(got) != 2 {
		t.Fatalf("service records %#v ok=%v", got, ok)
	}
	if got[0].String() != "10.254.253.1" || got[1].String() != "10.254.253.2" {
		t.Fatalf("records %v", got)
	}
	for _, rec := range got {
		if rec.String() == "172.18.0.3" {
			t.Fatal("DNS published the bridge address")
		}
	}
	one, ok := book.Records("demo-web-1.wha.internal")
	if !ok || len(one) != 1 || one[0].String() != "10.254.253.1" {
		t.Fatalf("container record %#v", one)
	}
	gotNames, bridge, port, _, _, ok := book.Lookup(ip)
	if !ok || bridge != "172.18.0.3" || port != 80 || !sameNames(gotNames, names) {
		t.Fatalf("lookup names %#v bridge %s port %d ok %v", gotNames, bridge, port, ok)
	}
	info, err := os.Stat(path)
	if err != nil {
		t.Fatal(err)
	}
	if info.Mode().Perm() != 0o600 {
		t.Fatalf("address file mode %o", info.Mode().Perm())
	}

	reloaded, err := Open(path)
	if err != nil {
		t.Fatal(err)
	}
	kept, ok := reloaded.Records("web.demo.wha.internal")
	if !ok || len(kept) != 2 {
		t.Fatal("reload dropped DNS records")
	}
	reloadedNames, bridge, _, _, _, ok := reloaded.Lookup(net.ParseIP("10.254.253.1"))
	if !ok || bridge != "172.18.0.3" || !sameNames(reloadedNames, names) {
		t.Fatalf("reload lookup names %#v bridge %s ok=%v", reloadedNames, bridge, ok)
	}
	if _, ok := reloaded.Records("missing.wha.internal"); ok {
		t.Fatal("unknown name returned a record")
	}
	rows := reloaded.ListedNames()
	if len(rows) < 2 {
		t.Fatalf("listed %#v", rows)
	}
	var sawContainer, sawCompose bool
	for _, row := range rows {
		if row.Address != "10.254.253.1" {
			continue
		}
		if row.Container != "demo-web-1" || !row.Running || row.DNAT != "172.18.0.3" {
			t.Fatalf("row %#v", row)
		}
		if row.URL != "https://"+row.Name || row.Certificate != certificateWhalias {
			t.Fatalf("proxied row %#v", row)
		}
		switch row.Source {
		case sourceContainer:
			sawContainer = row.Name == "demo-web-1.wha.internal"
		case sourceCompose:
			sawCompose = row.Name == "web.demo.wha.internal"
		}
	}
	if !sawContainer || !sawCompose {
		t.Fatalf("reload dropped a name source: %#v", rows)
	}

	if err := book.SetRuntime(id, Runtime{
		Container: "demo-web-1",
		Running:   true,
		Bridge:    "172.18.0.3",
		HTTPS:     true,
		HTTPPort:  3000,
	}); err != nil {
		t.Fatal(err)
	}
	_, bridge, port, passThrough, _, ok := book.Lookup(ip)
	if !ok || !passThrough || bridge != "172.18.0.3" || port != 3000 {
		t.Fatalf("labeled port with open 443 lookup bridge %s port %d pass %v ok %v", bridge, port, passThrough, ok)
	}
	httpsRows := book.ListedNames()
	for _, row := range httpsRows {
		if row.Address != "10.254.253.1" {
			continue
		}
		if row.URL != "https://"+row.Name || row.Certificate != certificateWhalias || row.DNAT != "172.18.0.3" {
			t.Fatalf("labeled row %#v", row)
		}
	}
	againLoaded, err := Open(path)
	if err != nil {
		t.Fatal(err)
	}
	for _, row := range againLoaded.ListedNames() {
		if row.Address == "10.254.253.1" && row.Certificate != certificateWhalias {
			t.Fatalf("reload lost the Whalias certificate: %#v", row)
		}
	}
}

func TestOpenRejectsAddressesOutsideStableSubnet(t *testing.T) {
	cases := map[string]string{
		"bridge":    `{"allocations":[{"identity":"name:web","ip":"172.18.0.3","names":["web.wha.internal"]}]}`,
		"tunnel":    `{"allocations":[{"identity":"name:web","ip":"10.254.254.2","names":["web.wha.internal"]}]}`,
		"network":   `{"allocations":[{"identity":"name:web","ip":"10.254.253.0","names":["web.wha.internal"]}]}`,
		"broadcast": `{"allocations":[{"identity":"name:web","ip":"10.254.253.255","names":["web.wha.internal"]}]}`,
		"duplicate ip": `{"allocations":[` +
			`{"identity":"name:a","ip":"10.254.253.1","names":["a.wha.internal"]},` +
			`{"identity":"name:b","ip":"10.254.253.1","names":["b.wha.internal"]}]}`,
		"duplicate identity": `{"allocations":[` +
			`{"identity":"name:a","ip":"10.254.253.1","names":["a.wha.internal"]},` +
			`{"identity":"name:a","ip":"10.254.253.2","names":["a.wha.internal"]}]}`,
	}
	for name, body := range cases {
		path := filepath.Join(t.TempDir(), "addresses.json")
		if err := os.WriteFile(path, []byte(body), 0o600); err != nil {
			t.Fatal(err)
		}
		if _, err := Open(path); err == nil {
			t.Fatalf("%s: opened an invalid table", name)
		}
	}
}

func TestOpenDropsInvalidStoredBridge(t *testing.T) {
	path := filepath.Join(t.TempDir(), "addresses.json")
	body := `{"allocations":[{"identity":"name:web","ip":"10.254.253.1","names":["web.wha.internal"],"primary":"web.wha.internal","bridge":"10.254.253.9","httpPort":80,"https":true,"container":"web","running":true}]}`
	if err := os.WriteFile(path, []byte(body), 0o600); err != nil {
		t.Fatal(err)
	}
	book, err := Open(path)
	if err != nil {
		t.Fatal(err)
	}
	if _, _, _, _, _, ok := book.Lookup(net.ParseIP("10.254.253.1")); ok {
		t.Fatal("proxy lookup used a bridge inside the stable subnet")
	}
	got, ok := book.Records("web.wha.internal")
	if !ok || len(got) != 1 || got[0].String() != "10.254.253.1" {
		t.Fatalf("records %v ok=%v", got, ok)
	}
	entries := book.Entries()
	if len(entries) != 1 || entries[0].Bridge != "" || entries[0].HTTPS || entries[0].HTTPPort != 0 {
		t.Fatalf("invalid bridge left a probe target: %#v", entries)
	}
	rows := book.ListedNames()
	if len(rows) != 1 || rows[0].URL != "" || rows[0].Certificate != "" || rows[0].DNAT != "" {
		t.Fatalf("invalid bridge still has a link: %#v", rows)
	}
}

func TestOpenWithoutContainerIsStickyDNSOnly(t *testing.T) {
	path := filepath.Join(t.TempDir(), "addresses.json")
	body := `{"allocations":[{"identity":"name:web","ip":"10.254.253.1","names":["web.wha.internal"],"bridge":"172.18.0.3","httpPort":80,"https":true,"running":true}]}`
	if err := os.WriteFile(path, []byte(body), 0o600); err != nil {
		t.Fatal(err)
	}
	book, err := Open(path)
	if err != nil {
		t.Fatal(err)
	}
	if rows := book.ListedNames(); len(rows) != 0 {
		t.Fatalf("tombstone listed: %#v", rows)
	}
	if _, _, _, _, _, ok := book.Lookup(net.ParseIP("10.254.253.1")); ok {
		t.Fatal("tombstone was offered to the proxy")
	}
	got, ok := book.Records("web.wha.internal")
	if !ok || len(got) != 1 || got[0].String() != "10.254.253.1" {
		t.Fatalf("records %v ok=%v", got, ok)
	}
}

func TestSetRuntimeRefusesReservedBridgeAndClears(t *testing.T) {
	book, err := Open(filepath.Join(t.TempDir(), "addresses.json"))
	if err != nil {
		t.Fatal(err)
	}
	ip, err := book.Upsert("name:web", []string{"web.wha.internal"}, nil)
	if err != nil {
		t.Fatal(err)
	}
	for _, bridge := range []string{"10.254.253.7", "10.254.254.1", "127.0.0.1", "0.0.0.0", "nope"} {
		if err := book.SetRuntime("name:web", Runtime{Container: "web", Bridge: bridge, HTTPPort: 80}); err == nil {
			t.Fatalf("accepted bridge %s", bridge)
		}
	}
	if err := book.SetRuntime("name:web", Runtime{Container: "web", Running: true, Bridge: "172.18.0.3"}); err != nil {
		t.Fatal(err)
	}
	if _, _, _, _, _, ok := book.Lookup(ip); ok {
		t.Fatal("proxy lookup succeeded with httpPort 0")
	}
	plain := book.ListedNames()
	if len(plain) != 1 || plain[0].URL != "" || plain[0].Certificate != "" || plain[0].DNAT != "172.18.0.3" {
		t.Fatalf("no HTTP port still published a link: %#v", plain)
	}
	if err := book.SetRuntime("name:web", Runtime{Container: "web", Running: true, Bridge: "172.18.0.3", HTTPS: true}); err != nil {
		t.Fatal(err)
	}
	if _, _, _, _, _, ok := book.Lookup(ip); ok {
		t.Fatal("pure pass-through was offered to the proxy")
	}
	passed := book.ListedNames()
	if len(passed) != 1 || passed[0].URL != "https://web.wha.internal" || passed[0].Certificate != certificateContainer {
		t.Fatalf("pass-through %#v", passed)
	}
	if err := book.SetRuntime("name:web", Runtime{Container: "web", Running: true, Bridge: "172.18.0.3", HTTPS: true, HTTPPort: 80}); err != nil {
		t.Fatal(err)
	}
	if _, _, gotPort, pass, _, ok := book.Lookup(ip); !ok || !pass || gotPort != 80 {
		t.Fatalf("labeled port with open 443 lookup port %d pass %v ok %v", gotPort, pass, ok)
	}
	both := book.ListedNames()
	if len(both) != 1 || both[0].URL != "https://web.wha.internal" || both[0].Certificate != certificateWhalias {
		t.Fatalf("labeled port certificate %#v", both)
	}
	if err := book.SetRuntime("name:web", Runtime{Container: "web", Running: true, Bridge: "172.18.0.3", HTTPPort: 3000}); err != nil {
		t.Fatal(err)
	}
	gotNames, bridge, port, pass, h2c, ok := book.Lookup(ip)
	if !ok || pass || h2c || bridge != "172.18.0.3" || port != 3000 || len(gotNames) != 1 || gotNames[0] != "web.wha.internal" {
		t.Fatalf("lookup %#v %s %d h2c %v %v", gotNames, bridge, port, h2c, ok)
	}
	if err := book.SetRuntime("name:web", Runtime{Container: "web", Running: true, Bridge: "172.18.0.3", HTTPPort: 3000, H2C: true}); err != nil {
		t.Fatal(err)
	}
	if _, _, _, _, h2c, ok = book.Lookup(ip); !ok || !h2c {
		t.Fatalf("h2c lookup ok %v h2c %v", ok, h2c)
	}
	reloadedH2C, err := Open(book.path)
	if err != nil {
		t.Fatal(err)
	}
	if _, _, _, _, h2c, ok = reloadedH2C.Lookup(ip); !ok || !h2c {
		t.Fatalf("reloaded h2c ok %v h2c %v", ok, h2c)
	}
	proxied := book.ListedNames()
	if len(proxied) != 1 || proxied[0].URL != "https://web.wha.internal" || proxied[0].Certificate != certificateWhalias {
		t.Fatalf("proxied %#v", proxied)
	}
	entries := book.Entries()
	if len(entries) != 1 || entries[0].Identity != "name:web" || entries[0].IP != ip.String() || entries[0].Bridge != "172.18.0.3" || entries[0].Container != "web" || !entries[0].Running || !entries[0].H2C {
		t.Fatalf("entries %#v", entries)
	}
	if err := book.SetRuntime("name:web", Runtime{Container: "web", HTTPS: true, HTTPPort: 80}); err != nil {
		t.Fatal(err)
	}
	if _, _, _, _, _, ok := book.Lookup(ip); ok {
		t.Fatal("proxy still forwards to a cleared bridge")
	}
	stopped := book.Entries()
	if len(stopped) != 1 || stopped[0].Container != "web" || stopped[0].Running || stopped[0].Bridge != "" || stopped[0].HTTPS || stopped[0].HTTPPort != 0 || stopped[0].H2C {
		t.Fatalf("stop did not keep the container and clear the probe: %#v", stopped)
	}
	stoppedRows := book.ListedNames()
	if len(stoppedRows) != 1 || stoppedRows[0].URL != "" || stoppedRows[0].Certificate != "" || stoppedRows[0].DNAT != "" || stoppedRows[0].Running {
		t.Fatalf("stopped row %#v", stoppedRows)
	}
	if err := book.SetRuntime("name:web", Runtime{}); err != nil {
		t.Fatal(err)
	}
	if rows := book.ListedNames(); len(rows) != 0 {
		t.Fatalf("removed container still listed: %#v", rows)
	}
	removed := book.Entries()
	if len(removed) != 1 || removed[0].Container != "" || removed[0].Bridge != "" || removed[0].Running {
		t.Fatalf("remove did not clear runtime: %#v", removed)
	}
	got, ok := book.Records("web.wha.internal")
	if !ok || len(got) != 1 || !got[0].Equal(ip) {
		t.Fatalf("clearing the bridge dropped the DNS record: %v %v", got, ok)
	}
}

func TestDNSNamesClampLongLabels(t *testing.T) {
	long := "a"
	for len(long) < 80 {
		long += "b"
	}
	names, _ := DNSNames(long, nil)
	if len(names) != 1 {
		t.Fatalf("names %#v", names)
	}
	label := names[0][:len(names[0])-len("."+Domain)]
	if len(label) != 63 {
		t.Fatalf("label length %d, want 63", len(label))
	}
}

func TestBlockFull(t *testing.T) {
	book, err := Open(filepath.Join(t.TempDir(), "full.json"))
	if err != nil {
		t.Fatal(err)
	}
	for i := 0; i < 254; i++ {
		id := "name:" + string(rune('a'+(i%26))) + "-" + itoa(i)
		if _, err := book.Upsert(id, []string{id + ".wha.internal"}, nil); err != nil {
			t.Fatalf("allocate %d: %v", i, err)
		}
	}
	if _, err := book.Upsert("name:overflow", []string{"overflow.wha.internal"}, nil); err == nil {
		t.Fatal("expected a full block")
	}
}

func TestReleaseAfterContainerGone(t *testing.T) {
	path := filepath.Join(t.TempDir(), "addresses.json")
	book, err := Open(path)
	if err != nil {
		t.Fatal(err)
	}
	clock := time.Date(2026, 1, 1, 0, 0, 0, 0, time.UTC)
	book.now = func() time.Time { return clock }
	ip, err := book.Upsert("name:web", []string{"web.wha.internal"}, nil)
	if err != nil {
		t.Fatal(err)
	}
	if err := book.SetRuntime("name:web", Runtime{Container: "web", Running: true}); err != nil {
		t.Fatal(err)
	}
	clock = clock.Add(365 * 24 * time.Hour)
	if released, err := book.Release(); err != nil || len(released) != 0 {
		t.Fatalf("released a live container: %v %v", released, err)
	}
	if err := book.SetRuntime("name:web", Runtime{}); err != nil {
		t.Fatal(err)
	}
	clock = clock.Add(ReleaseAfter - time.Hour)
	if released, err := book.Release(); err != nil || len(released) != 0 {
		t.Fatalf("released early: %v %v", released, err)
	}
	if _, ok := book.Records("web.wha.internal"); !ok {
		t.Fatal("name stopped resolving before ReleaseAfter")
	}
	clock = clock.Add(time.Hour)
	released, err := book.Release()
	if err != nil || len(released) != 1 || released[0] != ip.String() {
		t.Fatalf("release %v %v", released, err)
	}
	if _, ok := book.Records("web.wha.internal"); ok {
		t.Fatal("released name still resolves")
	}
	reloaded, err := Open(path)
	if err != nil {
		t.Fatal(err)
	}
	if entries := reloaded.Entries(); len(entries) != 0 {
		t.Fatalf("release was not saved: %#v", entries)
	}
	next, err := book.Upsert("name:api", []string{"api.wha.internal"}, nil)
	if err != nil || !next.Equal(ip) {
		t.Fatalf("released address not reused: %v %v", next, err)
	}
}

func TestRecreateBeforeReleaseKeepsAddress(t *testing.T) {
	book, err := Open(filepath.Join(t.TempDir(), "addresses.json"))
	if err != nil {
		t.Fatal(err)
	}
	clock := time.Date(2026, 1, 1, 0, 0, 0, 0, time.UTC)
	book.now = func() time.Time { return clock }
	ip, err := book.Upsert("name:web", []string{"web.wha.internal"}, nil)
	if err != nil {
		t.Fatal(err)
	}
	if err := book.SetRuntime("name:web", Runtime{}); err != nil {
		t.Fatal(err)
	}
	clock = clock.Add(ReleaseAfter - 24*time.Hour)
	again, err := book.Upsert("name:web", []string{"web.wha.internal"}, nil)
	if err != nil || !again.Equal(ip) {
		t.Fatalf("recreate %v %v", again, err)
	}
	if err := book.SetRuntime("name:web", Runtime{Container: "web", Running: true}); err != nil {
		t.Fatal(err)
	}
	if err := book.SetRuntime("name:web", Runtime{}); err != nil {
		t.Fatal(err)
	}
	clock = clock.Add(ReleaseAfter - time.Hour)
	if released, err := book.Release(); err != nil || len(released) != 0 {
		t.Fatalf("recreate did not restart the clock: %v %v", released, err)
	}
}

func TestReleaseStartsClockForOlderTables(t *testing.T) {
	path := filepath.Join(t.TempDir(), "addresses.json")
	body := `{"allocations":[{"identity":"name:old","ip":"10.254.253.1","names":["old.wha.internal"]}]}`
	if err := os.WriteFile(path, []byte(body), 0o600); err != nil {
		t.Fatal(err)
	}
	book, err := Open(path)
	if err != nil {
		t.Fatal(err)
	}
	clock := time.Date(2026, 1, 1, 0, 0, 0, 0, time.UTC)
	book.now = func() time.Time { return clock }
	if released, err := book.Release(); err != nil || len(released) != 0 {
		t.Fatalf("released an entry with no recorded time: %v %v", released, err)
	}
	reloaded, err := Open(path)
	if err != nil {
		t.Fatal(err)
	}
	reloaded.now = func() time.Time { return clock.Add(ReleaseAfter) }
	released, err := reloaded.Release()
	if err != nil || len(released) != 1 || released[0] != "10.254.253.1" {
		t.Fatalf("started clock was not saved: %v %v", released, err)
	}
}

func TestFullBlockReusesLongestGone(t *testing.T) {
	path := filepath.Join(t.TempDir(), "addresses.json")
	book, err := Open(path)
	if err != nil {
		t.Fatal(err)
	}
	clock := time.Date(2026, 1, 1, 0, 0, 0, 0, time.UTC)
	book.now = func() time.Time { return clock }
	ids := make([]string, 254)
	for i := range ids {
		ids[i] = "name:c" + itoa(i)
		if _, err := book.Upsert(ids[i], []string{"c" + itoa(i) + ".wha.internal"}, nil); err != nil {
			t.Fatal(err)
		}
		if err := book.SetRuntime(ids[i], Runtime{Container: "c" + itoa(i), Running: true}); err != nil {
			t.Fatal(err)
		}
	}
	if _, err := book.Upsert("name:new", []string{"new.wha.internal"}, nil); err == nil {
		t.Fatal("took an address from a live container")
	}
	if err := book.SetRuntime(ids[20], Runtime{}); err != nil {
		t.Fatal(err)
	}
	clock = clock.Add(time.Hour)
	if err := book.SetRuntime(ids[10], Runtime{}); err != nil {
		t.Fatal(err)
	}
	ip, err := book.Upsert("name:new", []string{"new.wha.internal"}, nil)
	if err != nil {
		t.Fatal(err)
	}
	if ip.String() != "10.254.253.21" {
		t.Fatalf("reused %s, want the longest-gone 10.254.253.21", ip)
	}
	if _, ok := book.Records("c20.wha.internal"); ok {
		t.Fatal("reclaimed identity still resolves")
	}
	if _, ok := book.Records("c10.wha.internal"); !ok {
		t.Fatal("reclaimed the wrong identity")
	}
	reloaded, err := Open(path)
	if err != nil {
		t.Fatal(err)
	}
	if got, ok := reloaded.Records("new.wha.internal"); !ok || got[0].String() != "10.254.253.21" {
		t.Fatalf("reuse was not saved: %v %v", got, ok)
	}
}

func sameNames(got, want []string) bool {
	if len(got) != len(want) {
		return false
	}
	seen := map[string]int{}
	for _, name := range want {
		seen[name]++
	}
	for _, name := range got {
		seen[name]--
	}
	for _, n := range seen {
		if n != 0 {
			return false
		}
	}
	return true
}

func itoa(n int) string {
	if n == 0 {
		return "0"
	}
	var b [16]byte
	i := len(b)
	for n > 0 {
		i--
		b[i] = byte('0' + n%10)
		n /= 10
	}
	return string(b[i:])
}
