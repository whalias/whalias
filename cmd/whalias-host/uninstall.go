package main

import (
	"context"
	"fmt"
	"io"
	"path/filepath"
	"regexp"
	"strconv"
	"strings"
)

func cmdUninstall(ctx context.Context, args []string, stdout, stderr io.Writer, sys System) int {
	if len(args) != 0 {
		fmt.Fprint(stderr, "usage: whalias uninstall\n")
		return 2
	}
	if !sys.Root() {
		code, err := sys.Elevate(ctx, []string{"uninstall"}, stdout, stderr)
		if err != nil {
			fmt.Fprintf(stderr, "whalias uninstall: %v\n", err)
			return 1
		}
		return code
	}
	return uninstall(ctx, stdout, stderr, sys)
}

// uninstall removes Whalias from this Mac. Another container is never removed.
// When Docker does not answer, the whalias container, bridge, and volume stay
// and that is said on stdout. Trust is removed before delete-certificate.
// The LaunchDaemon and the helper go last, so an interrupted uninstall leaves
// the helper to finish the job at its next start.
func uninstall(ctx context.Context, stdout, stderr io.Writer, sys System) int {
	tearDownTunnel(ctx, sys)
	removeDocker(ctx, stdout, sys)
	forgetCA(ctx, sys)
	if err := removeHostsBlock(sys); err != nil {
		fmt.Fprintf(stdout, "%s was left unchanged: %v\n", hostsFile, err)
	}
	removeOwnedFiles(sys)
	removeDaemon(ctx, sys)
	fmt.Fprintln(stdout, "Whalias removed the LaunchDaemon, helper, resolver, route, utun, CA trust, config, and /usr/local/bin/whalias.")
	return 0
}

var utunName = regexp.MustCompile(`^utun[0-9]+$`)

// tearDownTunnel deletes the Whalias route and an utun only when that utun
// carries 10.254.254.1. wireguard-go is stopped by unlinking its socket. The
// route is read before it is deleted; afterwards the lookup would name
// whatever interface the default route uses.
func tearDownTunnel(ctx context.Context, sys System) {
	routeOut, _, _ := sys.Run(ctx, "/sbin/route", "-n", "get", "10.254.253.1")
	_, _, _ = sys.Run(ctx, "/sbin/route", "-n", "delete", "-net", stableNet)
	seen := map[string]bool{}
	var names []string
	add := func(name string) {
		name = strings.TrimSpace(name)
		if !utunName.MatchString(name) || seen[name] {
			return
		}
		seen[name] = true
		names = append(names, name)
	}
	if state, err := sys.Lstat(ifaceFile); err == nil && !state.Symlink && !state.Dir {
		if data, err := sys.ReadFile(ifaceFile); err == nil {
			add(firstLine(data))
		}
	}
	if state, err := sys.Lstat(tunNameFile); err == nil && !state.Symlink && !state.Dir {
		if data, err := sys.ReadFile(tunNameFile); err == nil {
			add(firstLine(data))
		}
	}
	add(routeInterface(routeOut))
	for _, name := range names {
		ifconfig, _, err := sys.Run(ctx, "/sbin/ifconfig", name)
		if err != nil || !ownedTunnel(ifconfig) {
			continue
		}
		_ = sys.Remove("/var/run/wireguard/" + name + ".sock")
		_, _, _ = sys.Run(ctx, "/sbin/ifconfig", name, "destroy")
	}
}

// routeInterface reads `route -n get` output. It names the interface only
// when the matched route is the stable subnet itself.
func routeInterface(out string) string {
	var dest, mask, nic string
	for _, line := range strings.Split(out, "\n") {
		fields := strings.Fields(line)
		if len(fields) != 2 {
			continue
		}
		switch fields[0] {
		case "destination:":
			dest = fields[1]
		case "mask:":
			mask = fields[1]
		case "interface:":
			nic = fields[1]
		}
	}
	if dest == "10.254.253.0" && mask == "255.255.255.0" {
		return nic
	}
	return ""
}

func ownedTunnel(ifconfig string) bool {
	for _, line := range strings.Split(ifconfig, "\n") {
		fields := strings.Fields(line)
		if len(fields) >= 2 && fields[0] == "inet" && fields[1] == tunnelAddress {
			return true
		}
	}
	return false
}

func firstLine(data []byte) string {
	text := string(data)
	if i := strings.IndexByte(text, '\n'); i >= 0 {
		text = text[:i]
	}
	return text
}

// removeDocker runs as root, so the user's docker client is run as that user
// through sudo. The client can be writable by the user, and root does not
// execute it. Only a container carrying dev.whalias.role=controller and an
// ordinary bridge named whalias are removed.
func removeDocker(ctx context.Context, stdout io.Writer, sys System) {
	bin, err := sys.DockerBinary()
	if err != nil {
		fmt.Fprintln(stdout, dockerLeft)
		return
	}
	uid, err := sys.DockerUID()
	if err != nil || uid <= 0 {
		fmt.Fprintln(stdout, dockerNoUser)
		return
	}
	host := recordedDockerHost(sys)
	docker := func(args ...string) (string, string, error) {
		return sys.Run(ctx, "/usr/bin/sudo", asUser(uid, bin, dockerArgs(host, args...))...)
	}
	if _, _, err := docker("info"); err != nil {
		fmt.Fprintln(stdout, dockerLeft)
		return
	}
	controllerRemoved := false
	roleOut, roleErrText, roleErr := docker("container", "inspect", "--format", `{{index .Config.Labels "dev.whalias.role"}}`, controllerName)
	switch {
	case roleErr == nil && strings.TrimSpace(roleOut) == "controller":
		_, containerErrText, containerErr := docker("rm", "-f", controllerName)
		if containerErr != nil && !dockerMissing(containerErrText) {
			fmt.Fprintln(stdout, "The whalias container was left.")
		} else {
			controllerRemoved = true
		}
	case roleErr == nil:
		fmt.Fprintln(stdout, "A container named whalias exists without the dev.whalias.role=controller label and was left alone.")
	case dockerMissing(roleErrText):
		// Already gone.
	default:
		fmt.Fprintln(stdout, "The whalias container was left.")
	}

	netMeta, netMetaErrText, netMetaErr := docker("network", "inspect", bridgeName, "--format", "{{.Driver}}\t{{.Internal}}")
	switch {
	case netMetaErr == nil:
		driver, internal, ok := parseNetworkMeta(netMeta)
		if !ok || driver != "bridge" || internal != "false" {
			fmt.Fprintln(stdout, "The whalias network is not an ordinary bridge and was left alone.")
		} else {
			inspect, _, inspectErr := docker("network", "inspect", bridgeName, "--format", "{{range .Containers}}{{.Name}}\n{{end}}")
			if inspectErr == nil {
				for _, name := range containerNames(inspect) {
					if name == "" || strings.HasPrefix(name, "-") {
						continue
					}
					if controllerRemoved && name == controllerName {
						continue
					}
					// Disconnect only. The person's container keeps running.
					_, _, _ = docker("network", "disconnect", bridgeName, name)
				}
			}
			_, bridgeErrText, bridgeErr := docker("network", "rm", bridgeName)
			if bridgeErr != nil && !dockerMissing(bridgeErrText) {
				fmt.Fprintln(stdout, "The whalias bridge was left.")
			}
		}
	case dockerMissing(netMetaErrText):
		// Already gone.
	default:
		fmt.Fprintln(stdout, "The whalias bridge was left.")
	}

	_, volumeErrText, volumeErr := docker("volume", "rm", volumeName)
	if volumeErr != nil && !dockerMissing(volumeErrText) {
		fmt.Fprintln(stdout, "The whalias-data volume was left.")
	}
}

func parseNetworkMeta(out string) (driver, internal string, ok bool) {
	line := strings.TrimSpace(firstLine([]byte(out)))
	parts := strings.Split(line, "\t")
	if len(parts) != 2 {
		return "", "", false
	}
	return strings.TrimSpace(parts[0]), strings.TrimSpace(parts[1]), true
}

// asUser is the sudo argument list that runs bin as uid with that user's HOME.
func asUser(uid int, bin string, args []string) []string {
	out := []string{"-n", "-H", "-u", "#" + strconv.Itoa(uid), "--", bin}
	return append(out, args...)
}

func dockerArgs(host string, args ...string) []string {
	if host == "" {
		out := make([]string, len(args))
		copy(out, args)
		return out
	}
	out := make([]string, 0, len(args)+2)
	out = append(out, "--host", host)
	out = append(out, args...)
	return out
}

func recordedDockerHost(sys System) string {
	state, err := sys.Lstat(dockerHostFile)
	if err != nil || state.Symlink || state.Dir || state.UID != 0 || state.Mode.Perm()&0o022 != 0 {
		return ""
	}
	data, err := sys.ReadFile(dockerHostFile)
	if err != nil {
		return ""
	}
	text := string(data)
	if strings.Count(text, "\n") > 1 || strings.Count(strings.TrimSuffix(text, "\n"), "\n") > 0 {
		return ""
	}
	text = strings.TrimSuffix(text, "\n")
	if text != strings.TrimSpace(text) || !strings.HasPrefix(text, "unix:///") {
		return ""
	}
	if strings.ContainsAny(text, " \t\r") || strings.Contains(text, "..") || hasControl(text) {
		return ""
	}
	return text
}

func hasControl(text string) bool {
	for _, r := range text {
		if r < 0x20 || r == 0x7f {
			return true
		}
	}
	return false
}

func containerNames(inspect string) []string {
	var names []string
	for _, line := range strings.Split(inspect, "\n") {
		name := strings.TrimSpace(line)
		name = strings.TrimPrefix(name, "/")
		if name == "" {
			continue
		}
		names = append(names, name)
	}
	return names
}

func dockerMissing(stderr string) bool {
	text := strings.ToLower(stderr)
	return strings.Contains(text, "no such") || strings.Contains(text, "not found")
}

// forgetCA removes the recorded ca.pem and every other Whalias root in the
// System keychain. The PEM security(1) reads is written into a fresh private
// directory, so no other user can plant a link at its name.
func forgetCA(ctx context.Context, sys System) {
	var blocks [][]byte
	if state, err := sys.Lstat(caFile); err == nil && !state.Symlink && !state.Dir {
		if data, err := sys.ReadFile(caFile); err == nil {
			blocks = append(blocks, data)
		}
	}
	out, _, _ := sys.Run(ctx, "/usr/bin/security", "find-certificate", "-a", "-c", "Whalias", "-p", systemKeychain)
	blocks = append(blocks, splitCertificates(out)...)
	if len(blocks) == 0 {
		return
	}
	dir, err := sys.MkdirTemp()
	if err != nil {
		return
	}
	defer sys.RemoveAll(dir)
	seen := map[string]bool{}
	for i, block := range blocks {
		forgetPEM(ctx, sys, filepath.Join(dir, fmt.Sprintf("cert.%d.pem", i)), block, seen)
	}
}

// forgetPEM removes trust and then deletes that certificate. A certificate
// whose subject or issuer is not the Whalias root is left in the keychain.
func forgetPEM(ctx context.Context, sys System, path string, data []byte, seen map[string]bool) {
	cert, err := parseWhaliasCert(data)
	if err != nil {
		return
	}
	hash := certSHA256(cert)
	if seen[hash] {
		return
	}
	seen[hash] = true
	if err := sys.WriteFile(path, canonicalCertPEM(cert), 0o600); err != nil {
		return
	}
	_, _, _ = sys.Run(ctx, "/usr/bin/security", "remove-trusted-cert", "-d", path)
	_, _, _ = sys.Run(ctx, "/usr/bin/security", "delete-certificate", "-Z", hash, systemKeychain)
}

func removeHostsBlock(sys System) error {
	state, err := sys.Lstat(hostsFile)
	if err != nil || state.Symlink || state.Dir {
		return nil
	}
	data, err := sys.ReadFile(hostsFile)
	if err != nil {
		return nil
	}
	next, changed, ok := stripHostsBlock(string(data))
	if !ok {
		return fmt.Errorf("the Whalias block is not paired")
	}
	if !changed {
		return nil
	}
	return sys.ReplaceFile(hostsFile, []byte(next))
}

func removeOwnedFiles(sys System) {
	files := []string{
		resolverFile,
		configFile,
		caFile,
		caUntrusted,
		cliPath,
	}
	for _, path := range files {
		removePlainFile(sys, path)
	}
	removeEmptyDir(sys, etcDir)
	removeRealDir(sys, stateDir)
	removeRealDir(sys, runDir)
	removeRealDir(sys, logDir)
}

// removeDaemon is the last step: the LaunchDaemon, then the libexec files
// with helper.sh after the others, then the job itself.
func removeDaemon(ctx context.Context, sys System) {
	removePlainFile(sys, launchdPlist)
	for _, path := range []string{
		filepath.Join(libexecDir, "wireguard-go"),
		filepath.Join(libexecDir, "wg"),
		filepath.Join(libexecDir, "wireguard-go.LICENSE"),
		filepath.Join(libexecDir, "wireguard-tools.COPYING"),
		filepath.Join(libexecDir, "wireguard-tools.MIT"),
		filepath.Join(libexecDir, "licenses", "wireguard-go.LICENSE"),
		filepath.Join(libexecDir, "licenses", "wireguard-tools.COPYING"),
		filepath.Join(libexecDir, "licenses", "wireguard-tools.MIT"),
		filepath.Join(libexecDir, "helper.sh"),
	} {
		removePlainFile(sys, path)
	}
	removeEmptyDir(sys, filepath.Join(libexecDir, "licenses"))
	removeEmptyDir(sys, libexecDir)
	_, _, _ = sys.Run(ctx, "/bin/launchctl", "bootout", "system/"+tunnelLabel)
}

func removePlainFile(sys System, path string) {
	state, err := sys.Lstat(path)
	if err != nil {
		return
	}
	if state.Dir && !state.Symlink {
		return
	}
	_ = sys.Remove(path)
}

func removeEmptyDir(sys System, path string) {
	state, err := sys.Lstat(path)
	if err != nil || state.Symlink || !state.Dir {
		return
	}
	_ = sys.Remove(path)
}

func removeRealDir(sys System, path string) {
	state, err := sys.Lstat(path)
	if err != nil || state.Symlink || !state.Dir {
		return
	}
	_ = sys.RemoveAll(path)
}
