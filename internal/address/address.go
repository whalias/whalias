// Package address allocates one stable tunnel address per container identity
// and publishes only that address to DNS.
package address

import (
	"encoding/json"
	"errors"
	"fmt"
	"log"
	"net"
	"os"
	"path/filepath"
	"sort"
	"strings"
	"sync"
	"time"
)

const (
	// Subnet is the only prefix the Mac routes into the tunnel.
	Subnet = "10.254.253.0/24"
	// ReleaseAfter is how long an address stays reserved after its container
	// is removed. A recreate within that time gets the same address back.
	ReleaseAfter = 180 * 24 * time.Hour
	// Domain is the DNS zone for container names.
	Domain = "wha.internal"

	labelProject = "com.docker.compose.project"
	labelService = "com.docker.compose.service"
	labelNumber  = "com.docker.compose.container-number"

	// sourceContainer is the name taken from the container name.
	// sourceCompose is the name taken from Compose project and service labels.
	// Compose wins when both produce the same DNS name.
	sourceContainer = "container"
	sourceCompose   = "compose"

	// certificateContainer is the container's own certificate on TCP 443.
	// certificateWhalias is the Whalias certificate presented by the proxy.
	certificateContainer = "container"
	certificateWhalias   = "whalias"
)

// Identity is the compose project, service, and container number when those
// labels exist. Otherwise it is the container name. The same identity keeps
// its address across recreate.
func Identity(containerName string, labels map[string]string) string {
	project := labels[labelProject]
	service := labels[labelService]
	number := labels[labelNumber]
	if project != "" && service != "" && number != "" {
		return "compose:" + project + "/" + service + "/" + number
	}
	return "name:" + strings.TrimPrefix(containerName, "/")
}

// DNSNames returns the names published for a container and the source of each
// name. A container named web is web.wha.internal with source "container".
// Underscores become hyphens. Compose labels also add
// service.project.wha.internal with source "compose". When both forms are the
// same name, "compose" wins. Reserved names are omitted.
func DNSNames(containerName string, labels map[string]string) ([]string, map[string]string) {
	var names []string
	sources := map[string]string{}
	if host := sanitizeHost(strings.TrimPrefix(containerName, "/")); host != "" {
		fqdn := host + "." + Domain
		names = appendName(names, fqdn)
		if key := normalize(fqdn); contains(names, key) {
			sources[key] = sourceContainer
		}
	}
	project := sanitizeHost(labels[labelProject])
	service := sanitizeHost(labels[labelService])
	if project != "" && service != "" {
		fqdn := service + "." + project + "." + Domain
		names = appendName(names, fqdn)
		if key := normalize(fqdn); contains(names, key) {
			sources[key] = sourceCompose
		}
	}
	if len(sources) == 0 {
		return names, nil
	}
	return names, sources
}

// Preferred is the display name when a container has more than one. The
// compose name wins when both exist. The proxy certificate lists every name.
func Preferred(names []string) string {
	best := ""
	bestDots := -1
	for _, name := range names {
		dots := strings.Count(name, ".")
		if dots >= bestDots {
			best = name
			bestDots = dots
		}
	}
	return best
}

func appendName(names []string, fqdn string) []string {
	fqdn = normalize(fqdn)
	if fqdn == "" || reserved(fqdn) || contains(names, fqdn) {
		return names
	}
	return append(names, fqdn)
}

func reserved(fqdn string) bool {
	return fqdn == "wha.internal" || fqdn == "whalias.wha.internal"
}

func contains(names []string, name string) bool {
	for _, n := range names {
		if n == name {
			return true
		}
	}
	return false
}

func normalize(name string) string {
	return strings.TrimSuffix(strings.ToLower(strings.TrimSpace(name)), ".")
}

// sanitizeHost turns a container or label into lowercase DNS labels.
// Dots stay as separators. Anything else that is not a letter, digit, or
// hyphen becomes a hyphen.
func sanitizeHost(raw string) string {
	raw = strings.ToLower(strings.TrimSpace(raw))
	if raw == "" {
		return ""
	}
	var labels []string
	for _, part := range strings.Split(raw, ".") {
		label := cleanLabel(part)
		if label != "" {
			labels = append(labels, label)
		}
	}
	return strings.Join(labels, ".")
}

func cleanLabel(s string) string {
	var b strings.Builder
	prevHyphen := false
	for _, r := range s {
		ok := (r >= 'a' && r <= 'z') || (r >= '0' && r <= '9') || r == '-'
		if !ok {
			r = '-'
		}
		if r == '-' {
			if b.Len() == 0 || prevHyphen {
				continue
			}
			prevHyphen = true
		} else {
			prevHyphen = false
		}
		b.WriteRune(r)
	}
	out := strings.Trim(b.String(), "-")
	if len(out) > 63 {
		out = strings.TrimRight(out[:63], "-")
	}
	return out
}

// Entry is a snapshot of one allocated identity.
type Entry struct {
	Identity  string
	IP        string
	Bridge    string
	Container string
	Running   bool
	HTTPS     bool
	HTTPPort  int
	H2C       bool
}

// Runtime is the container's current attachment and probe result.
// An empty Container marks a destroyed container. Its stable address and DNS
// names stay until Release drops them. Running is true only while Docker
// reports the container running.
// HTTPS is true when TCP 443 on the bridge accepted. HTTPPort is the plain
// HTTP port Whalias names are proxied to. Both may be set. HTTPPort 0 with
// HTTPS set is pure DNAT pass-through; the proxy is not on that path.
// H2C is true only when that proxy hop should speak cleartext HTTP/2.
// The TLS splice to the container's own 443 does not use it.
type Runtime struct {
	Container string
	Running   bool
	Bridge    string
	HTTPS     bool
	HTTPPort  int
	H2C       bool
}

// ListedName is one *.wha.internal name the controller can show.
// URL and Certificate are empty when the probe has no target. URL is
// https://<name> with no port. Certificate is "whalias" when an HTTP port is
// proxied, including when 443 also accepts, and "container" only for pure
// pass-through.
type ListedName struct {
	Name        string
	Container   string
	Source      string
	Running     bool
	Address     string
	DNAT        string
	URL         string
	Certificate string
}

type allocation struct {
	Identity  string            `json:"identity"`
	IP        string            `json:"ip"`
	Names     []string          `json:"names"`
	Primary   string            `json:"primary,omitempty"`
	Sources   map[string]string `json:"sources,omitempty"`
	Container string            `json:"container,omitempty"`
	Running   bool              `json:"running,omitempty"`
	Bridge    string            `json:"bridge,omitempty"`
	HTTPS     bool              `json:"https,omitempty"`
	HTTPPort  int               `json:"httpPort,omitempty"`
	H2C       bool              `json:"h2c,omitempty"`
	// GoneSince is when the container was last seen removed. It is nil while
	// a container exists for the identity.
	GoneSince *time.Time `json:"goneSince,omitempty"`
}

type fileState struct {
	Allocations []allocation `json:"allocations"`
}

// Book is the sticky address table. DNS records survive container destroy so
// a recreate is not cached as NXDOMAIN, until Release drops them after
// ReleaseAfter. Records never include the bridge address.
type Book struct {
	mu    sync.RWMutex
	path  string
	items map[string]*allocation
	byIP  map[string]string
	now   func() time.Time
}

// Open reads the table at path. A missing file is an empty table. A corrupt
// file is an error, so a restart cannot forget addresses and hand them out again.
func Open(path string) (*Book, error) {
	b := &Book{
		path:  path,
		items: map[string]*allocation{},
		byIP:  map[string]string{},
		now:   time.Now,
	}
	data, err := os.ReadFile(path)
	if err != nil {
		if errors.Is(err, os.ErrNotExist) {
			return b, nil
		}
		return nil, fmt.Errorf("read addresses: %w", err)
	}
	var state fileState
	if err := json.Unmarshal(data, &state); err != nil {
		return nil, fmt.Errorf("parse addresses: %w", err)
	}
	for i := range state.Allocations {
		item := state.Allocations[i]
		ip := net.ParseIP(item.IP).To4()
		if item.Identity == "" || !stableHost(ip) {
			return nil, fmt.Errorf("addresses: invalid entry %q ip %q", item.Identity, item.IP)
		}
		if _, dup := b.items[item.Identity]; dup {
			return nil, fmt.Errorf("addresses: duplicate identity %q", item.Identity)
		}
		if other, dup := b.byIP[ip.String()]; dup {
			return nil, fmt.Errorf("addresses: %s assigned to %q and %q", ip, other, item.Identity)
		}
		item.IP = ip.String()
		item.Names = normalizeAll(item.Names)
		if item.Primary != "" {
			item.Primary = normalize(item.Primary)
		}
		item.Container = strings.TrimPrefix(strings.TrimSpace(item.Container), "/")
		if item.Bridge != "" {
			if !validBridge(item.Bridge) {
				item.Bridge = ""
			} else {
				item.Bridge = net.ParseIP(item.Bridge).To4().String()
			}
		}
		normalizeRuntime(&item)
		if item.Container != "" {
			item.GoneSince = nil
		}
		item.Sources = normalizeSources(item.Names, item.Sources)
		copied := item
		b.items[item.Identity] = &copied
		b.byIP[item.IP] = item.Identity
	}
	return b, nil
}

// Upsert allocates a stable address for identity if needed, publishes names to
// that address, and persists the table before it returns. The bridge address
// is not part of the DNS record.
func (b *Book) Upsert(identity string, names []string, sources map[string]string) (net.IP, error) {
	if identity == "" {
		return nil, errors.New("address: empty identity")
	}
	names = normalizeAll(names)
	sources = normalizeSources(names, sources)
	b.mu.Lock()
	defer b.mu.Unlock()

	item := b.items[identity]
	created := false
	var reclaimed *allocation
	if item == nil {
		ip, old, err := b.allocateLocked()
		if err != nil {
			return nil, err
		}
		reclaimed = old
		item = &allocation{Identity: identity, IP: ip.String()}
		b.items[identity] = item
		b.byIP[item.IP] = identity
		created = true
	}
	prevNames := append([]string(nil), item.Names...)
	prevPrimary := item.Primary
	prevSources := item.Sources
	prevGone := item.GoneSince
	item.Names = append([]string(nil), names...)
	item.Sources = sources
	item.GoneSince = nil
	if len(names) > 0 {
		item.Primary = Preferred(names)
	}
	if err := b.saveLocked(); err != nil {
		if created {
			delete(b.items, identity)
			delete(b.byIP, item.IP)
			if reclaimed != nil {
				b.items[reclaimed.Identity] = reclaimed
				b.byIP[reclaimed.IP] = reclaimed.Identity
			}
		} else {
			item.Names = prevNames
			item.Primary = prevPrimary
			item.Sources = prevSources
			item.GoneSince = prevGone
		}
		return nil, err
	}
	if reclaimed != nil {
		log.Printf("address %s moved from %s to %s: the block was full", item.IP, reclaimed.Identity, identity)
	}
	return net.ParseIP(item.IP).To4(), nil
}

// SetRuntime records the container, whether it is running, and the probe
// result. It does not change the stable address or the DNS names. An empty
// bridge clears HTTPS and HTTPPort. HTTPS and HTTPPort may both be set: the
// proxy terminates Whalias names and splices any other server name to the
// bridge's 443. HTTPS alone is pure pass-through and is not proxied. An empty
// Container is a removed container: it forces Running false and clears the
// bridge. A bridge inside the stable subnet, the tunnel, or loopback is
// refused and leaves the previous runtime in place.
func (b *Book) SetRuntime(identity string, rt Runtime) error {
	next := allocation{
		Container: strings.TrimPrefix(strings.TrimSpace(rt.Container), "/"),
		Running:   rt.Running,
		HTTPS:     rt.HTTPS,
		HTTPPort:  rt.HTTPPort,
		H2C:       rt.H2C,
	}
	if bridge := strings.TrimSpace(rt.Bridge); bridge != "" {
		if !validBridge(bridge) {
			return fmt.Errorf("address: %q is not a bridge address", bridge)
		}
		next.Bridge = net.ParseIP(bridge).To4().String()
	}
	normalizeRuntime(&next)

	b.mu.Lock()
	defer b.mu.Unlock()
	item := b.items[identity]
	if item == nil {
		return fmt.Errorf("address: unknown identity %s", identity)
	}
	prevContainer, prevRunning := item.Container, item.Running
	prevBridge, prevHTTPS, prevPort, prevH2C := item.Bridge, item.HTTPS, item.HTTPPort, item.H2C
	prevGone := item.GoneSince
	item.Container = next.Container
	item.Running = next.Running
	item.Bridge = next.Bridge
	item.HTTPS = next.HTTPS
	item.HTTPPort = next.HTTPPort
	item.H2C = next.H2C
	if item.Container != "" {
		item.GoneSince = nil
	} else if item.GoneSince == nil {
		now := b.now().UTC()
		item.GoneSince = &now
	}
	if err := b.saveLocked(); err != nil {
		item.Container, item.Running = prevContainer, prevRunning
		item.Bridge, item.HTTPS, item.HTTPPort, item.H2C = prevBridge, prevHTTPS, prevPort, prevH2C
		item.GoneSince = prevGone
		return err
	}
	return nil
}

// Release drops identities whose container has been gone for ReleaseAfter.
// Their names stop resolving and their addresses can be handed out again.
// An identity with no container and no recorded time starts its clock now,
// so a table written before GoneSince existed is not released at once.
// It returns the released addresses.
func (b *Book) Release() ([]string, error) {
	b.mu.Lock()
	defer b.mu.Unlock()
	now := b.now().UTC()
	var released []*allocation
	var started []*allocation
	for _, item := range b.items {
		if item.Container != "" {
			continue
		}
		if item.GoneSince == nil {
			started = append(started, item)
			continue
		}
		if now.Sub(*item.GoneSince) >= ReleaseAfter {
			released = append(released, item)
		}
	}
	if len(released) == 0 && len(started) == 0 {
		return nil, nil
	}
	for _, item := range started {
		t := now
		item.GoneSince = &t
	}
	for _, item := range released {
		delete(b.items, item.Identity)
		delete(b.byIP, item.IP)
	}
	if err := b.saveLocked(); err != nil {
		for _, item := range started {
			item.GoneSince = nil
		}
		for _, item := range released {
			b.items[item.Identity] = item
			b.byIP[item.IP] = item.Identity
		}
		return nil, err
	}
	ips := make([]string, 0, len(released))
	for _, item := range released {
		ips = append(ips, item.IP)
	}
	sort.Strings(ips)
	return ips, nil
}

// Records is the DNS callback. It returns stable addresses only.
func (b *Book) Records(name string) ([]net.IP, bool) {
	key := normalize(name)
	b.mu.RLock()
	defer b.mu.RUnlock()
	var ips []net.IP
	seen := map[string]struct{}{}
	for _, item := range b.items {
		if !contains(item.Names, key) {
			continue
		}
		if _, ok := seen[item.IP]; ok {
			continue
		}
		seen[item.IP] = struct{}{}
		ip := net.ParseIP(item.IP).To4()
		if !stableHost(ip) || ip.String() == item.Bridge {
			continue
		}
		ips = append(ips, append(net.IP(nil), ip...))
	}
	if len(ips) == 0 {
		return nil, false
	}
	sortIPs(ips)
	return ips, true
}

// Entries returns a snapshot of all allocated identities.
func (b *Book) Entries() []Entry {
	b.mu.RLock()
	defer b.mu.RUnlock()
	out := make([]Entry, 0, len(b.items))
	for _, item := range b.items {
		out = append(out, Entry{
			Identity:  item.Identity,
			IP:        item.IP,
			Bridge:    item.Bridge,
			Container: item.Container,
			Running:   item.Running,
			HTTPS:     item.HTTPS,
			HTTPPort:  item.HTTPPort,
			H2C:       item.H2C,
		})
	}
	for i := 1; i < len(out); i++ {
		j := i
		for j > 0 && out[j-1].Identity > out[j].Identity {
			out[j-1], out[j] = out[j], out[j-1]
			j--
		}
	}
	return out
}

// Lookup is the proxy callback. names are every DNS name for the container,
// copied so the caller can sign a certificate that matches a secondary name
// as well as the primary. passThrough is true when TCP 443 on the bridge
// also accepted, so a server name that is not in names is spliced there.
// h2c is true when the terminating hop to httpPort should speak cleartext
// HTTP/2. ok is false when the container is not proxied, including pure
// pass-through where HTTPS is set and HTTPPort is 0.
func (b *Book) Lookup(dst net.IP) (names []string, bridge string, httpPort int, passThrough bool, h2c bool, ok bool) {
	ip := dst.To4()
	if ip == nil {
		return nil, "", 0, false, false, false
	}
	b.mu.RLock()
	defer b.mu.RUnlock()
	id := b.byIP[ip.String()]
	item := b.items[id]
	if item == nil || !validBridge(item.Bridge) || item.HTTPPort < 1 || item.HTTPPort > 65535 {
		return nil, "", 0, false, false, false
	}
	names = append([]string(nil), item.Names...)
	if len(names) == 0 && item.Primary != "" {
		names = []string{item.Primary}
	}
	if len(names) == 0 {
		return nil, "", 0, false, false, false
	}
	return names, item.Bridge, item.HTTPPort, item.HTTPS, item.H2C, true
}

// ListedNames returns one row per published name for containers that still
// exist. Destroyed containers stay in the table for DNS and are omitted here.
// Rows are ordered by name, then address, then container.
func (b *Book) ListedNames() []ListedName {
	b.mu.RLock()
	defer b.mu.RUnlock()
	var out []ListedName
	for _, item := range b.items {
		if item.Container == "" {
			continue
		}
		for _, name := range item.Names {
			src := sourceContainer
			if item.Sources[name] == sourceCompose {
				src = sourceCompose
			}
			link, cert := openTarget(name, item.Bridge, item.HTTPS, item.HTTPPort)
			out = append(out, ListedName{
				Name:        name,
				Container:   item.Container,
				Source:      src,
				Running:     item.Running,
				Address:     item.IP,
				DNAT:        item.Bridge,
				URL:         link,
				Certificate: cert,
			})
		}
	}
	sortListed(out)
	return out
}

var (
	stableNet = mustCIDR(Subnet)
	tunnelNet = mustCIDR("10.254.254.0/30")
)

func mustCIDR(s string) *net.IPNet {
	_, n, err := net.ParseCIDR(s)
	if err != nil {
		panic(err)
	}
	return n
}

func stableHost(ip net.IP) bool {
	ip = ip.To4()
	return ip != nil && stableNet.Contains(ip) && ip[3] != 0 && ip[3] != 255
}

func validBridge(s string) bool {
	ip := net.ParseIP(s).To4()
	return ip != nil && !stableNet.Contains(ip) && !tunnelNet.Contains(ip) &&
		!ip.IsLoopback() && !ip.IsUnspecified() && !ip.IsMulticast() && !ip.Equal(net.IPv4bcast)
}

// allocateLocked returns the lowest free address. When none is free it takes
// the address of the identity whose container has been gone the longest, and
// returns that identity so a failed save can put it back.
func (b *Book) allocateLocked() (net.IP, *allocation, error) {
	for host := 1; host <= 254; host++ {
		ip := net.IPv4(10, 254, 253, byte(host)).To4()
		if _, used := b.byIP[ip.String()]; used {
			continue
		}
		return ip, nil, nil
	}
	var oldest *allocation
	for _, item := range b.items {
		if item.Container != "" || item.GoneSince == nil {
			continue
		}
		if oldest == nil || item.GoneSince.Before(*oldest.GoneSince) ||
			(item.GoneSince.Equal(*oldest.GoneSince) && item.Identity < oldest.Identity) {
			oldest = item
		}
	}
	if oldest == nil {
		return nil, nil, errors.New("address block 10.254.253.0/24 is full")
	}
	delete(b.items, oldest.Identity)
	delete(b.byIP, oldest.IP)
	return net.ParseIP(oldest.IP).To4(), oldest, nil
}

func (b *Book) saveLocked() error {
	state := fileState{Allocations: make([]allocation, 0, len(b.items))}
	for _, item := range b.items {
		state.Allocations = append(state.Allocations, *item)
	}
	sortAllocations(state.Allocations)
	data, err := json.MarshalIndent(state, "", "  ")
	if err != nil {
		return err
	}
	data = append(data, '\n')
	if err := os.MkdirAll(filepath.Dir(b.path), 0o700); err != nil {
		return err
	}
	f, err := os.CreateTemp(filepath.Dir(b.path), "."+filepath.Base(b.path)+".tmp-*")
	if err != nil {
		return err
	}
	tmp := f.Name()
	ok := false
	defer func() {
		if !ok {
			_ = os.Remove(tmp)
		}
	}()
	if err := f.Chmod(0o600); err != nil {
		_ = f.Close()
		return err
	}
	if _, err := f.Write(data); err != nil {
		_ = f.Close()
		return err
	}
	if err := f.Sync(); err != nil {
		_ = f.Close()
		return err
	}
	if err := f.Close(); err != nil {
		return err
	}
	if err := os.Rename(tmp, b.path); err != nil {
		return err
	}
	ok = true
	return nil
}

// normalizeRuntime makes a stored runtime consistent.
// An empty container is absent: it is not running and has no bridge.
// An empty bridge has no probe target. HTTPS and HTTPPort may both be set.
func normalizeRuntime(item *allocation) {
	if item.Container == "" {
		item.Running = false
		item.Bridge = ""
	}
	if item.Bridge == "" {
		item.HTTPS = false
		item.HTTPPort = 0
	}
	if item.HTTPPort < 1 || item.HTTPPort > 65535 {
		item.HTTPPort = 0
	}
	if item.HTTPPort == 0 {
		item.H2C = false
	}
}

func normalizeSources(names []string, sources map[string]string) map[string]string {
	if len(names) == 0 {
		return nil
	}
	folded := map[string]string{}
	for key, src := range sources {
		folded[normalize(key)] = src
	}
	out := make(map[string]string, len(names))
	for _, name := range names {
		src := sourceContainer
		if folded[name] == sourceCompose {
			src = sourceCompose
		}
		out[name] = src
	}
	return out
}

func openTarget(name, bridge string, https bool, httpPort int) (url, certificate string) {
	if bridge == "" || name == "" {
		return "", ""
	}
	if httpPort > 0 {
		return "https://" + name, certificateWhalias
	}
	if https {
		return "https://" + name, certificateContainer
	}
	return "", ""
}

func sortListed(rows []ListedName) {
	for i := 1; i < len(rows); i++ {
		j := i
		for j > 0 && listedBefore(rows[j], rows[j-1]) {
			rows[j-1], rows[j] = rows[j], rows[j-1]
			j--
		}
	}
}

func listedBefore(a, b ListedName) bool {
	if a.Name != b.Name {
		return a.Name < b.Name
	}
	if a.Address != b.Address {
		return a.Address < b.Address
	}
	return a.Container < b.Container
}

func normalizeAll(names []string) []string {
	var out []string
	for _, name := range names {
		name = normalize(name)
		if name != "" {
			out = appendName(out, name)
		}
	}
	return out
}

func sortIPs(ips []net.IP) {
	for i := 1; i < len(ips); i++ {
		j := i
		for j > 0 && ips[j-1].String() > ips[j].String() {
			ips[j-1], ips[j] = ips[j], ips[j-1]
			j--
		}
	}
}

func sortAllocations(items []allocation) {
	for i := 1; i < len(items); i++ {
		j := i
		for j > 0 && items[j-1].Identity > items[j].Identity {
			items[j-1], items[j] = items[j], items[j-1]
			j--
		}
	}
}
