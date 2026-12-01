package main

import (
	"bytes"
	"context"
	"crypto/ecdsa"
	"crypto/elliptic"
	"crypto/rand"
	"crypto/sha256"
	"crypto/x509"
	"crypto/x509/pkix"
	"encoding/hex"
	"encoding/pem"
	"errors"
	"io"
	"math/big"
	"os"
	"os/exec"
	"path/filepath"
	"strings"
	"testing"
	"time"

	"github.com/whalias/whalias/internal/ca"
)

func TestCommandsRejectAnythingButListOpenUninstall(t *testing.T) {
	for _, args := range [][]string{
		nil,
		{"doctor"},
		{"install"},
		{"update"},
		{"config"},
		{"version"},
		{"help"},
		{"ls", "extra"},
		{"open"},
		{"open", "web.wha.internal", "again"},
		{"uninstall", "--force"},
		{"ca", "extra"},
	} {
		var stdout, stderr bytes.Buffer
		code := runCLI(context.Background(), args, &stdout, &stderr, &fakeSys{root: true})
		if code != 2 {
			t.Fatalf("%v exit %d, want 2", args, code)
		}
		if stdout.Len() != 0 {
			t.Fatalf("%v wrote stdout %q", args, stdout.String())
		}
		if stderr.Len() == 0 {
			t.Fatalf("%v wrote no usage", args)
		}
	}
}

func TestCAPrintsThePublicCertificate(t *testing.T) {
	dir := t.TempDir()
	root, err := ca.LoadOrCreate(dir)
	if err != nil {
		t.Fatal(err)
	}
	pemBytes := root.CertificatePEM()
	sys := &fakeSys{files: map[string][]byte{caFile: pemBytes}}
	var stdout, stderr bytes.Buffer
	code := runCLI(context.Background(), []string{"ca"}, &stdout, &stderr, sys)
	if code != 0 {
		t.Fatalf("exit %d stderr %q", code, stderr.String())
	}
	if stdout.String() != string(pemBytes) {
		t.Fatalf("stdout %q", stdout.String())
	}
	if !strings.Contains(stdout.String(), "BEGIN CERTIFICATE") || strings.Contains(stdout.String(), "PRIVATE KEY") {
		t.Fatalf("stdout is not a public certificate: %q", stdout.String())
	}
	if !strings.Contains(stderr.String(), caFile) || !strings.Contains(stderr.String(), "container") {
		t.Fatalf("stderr %q", stderr.String())
	}
}

func TestCARejectsAFileThatIsNotTheWhaliasRoot(t *testing.T) {
	cases := []struct {
		name string
		sys  *fakeSys
	}{
		{name: "missing", sys: &fakeSys{}},
		{name: "symlink", sys: &fakeSys{links: map[string]struct{}{caFile: {}}}},
		{name: "directory", sys: &fakeSys{dirs: map[string]struct{}{caFile: {}}}},
		{name: "unconstrained", sys: &fakeSys{files: map[string][]byte{caFile: makeCert(t, "Whalias", "Whalias")}}},
		{name: "private key", sys: &fakeSys{files: map[string][]byte{caFile: append(makeCert(t, "Whalias", "Whalias"), []byte("-----BEGIN PRIVATE KEY-----\n")...)}}},
	}
	for _, tc := range cases {
		var stdout, stderr bytes.Buffer
		code := runCLI(context.Background(), []string{"ca"}, &stdout, &stderr, tc.sys)
		if code != 1 || stdout.Len() != 0 || stderr.Len() == 0 {
			t.Fatalf("%s exit %d stdout %q stderr %q", tc.name, code, stdout.String(), stderr.String())
		}
	}
}

func TestLSPassesControllerJSONThrough(t *testing.T) {
	body := `{"schemaVersion":1,"names":[{"name":"web.wha.internal","container":"web","source":"compose","running":true,"address":"10.254.253.1","dnat":"172.17.0.2","url":"https://web.wha.internal","certificate":"whalias"},{"name":"db.wha.internal","container":"db","source":"container","running":true,"address":"10.254.253.2","dnat":"172.17.0.3"}]}` + "\n"
	sys := &fakeSys{root: true}
	sys.runFn = func(name string, args []string) (string, string, error) {
		if name != "docker" || !sameArgs(args, []string{"exec", "whalias", "whalias", "ls", "--json"}) {
			t.Fatalf("docker call %s %q", name, args)
		}
		return body, "", nil
	}
	var stdout, stderr bytes.Buffer
	code := runCLI(context.Background(), []string{"ls", "--json"}, &stdout, &stderr, sys)
	if code != 0 || stderr.Len() != 0 {
		t.Fatalf("exit %d stderr %q", code, stderr.String())
	}
	if stdout.String() != body {
		t.Fatalf("stdout was rewritten:\n%s", stdout.String())
	}
	for _, arg := range joinedArgs(sys) {
		if arg == "-t" || arg == "-it" || arg == "--tty" || arg == "desktop-linux" {
			t.Fatalf("forbidden arg %s in %#v", arg, sys.calls)
		}
	}
}

func TestLSRejectsPlainHTTPAndPorts(t *testing.T) {
	cases := []string{
		`{"schemaVersion":1,"names":[{"name":"web.wha.internal","container":"web","source":"container","running":true,"address":"10.254.253.1","url":"http://web.wha.internal","certificate":"whalias"}]}`,
		`{"schemaVersion":1,"names":[{"name":"web.wha.internal","container":"web","source":"container","running":true,"address":"10.254.253.1","url":"https://web.wha.internal:3000","certificate":"whalias"}]}`,
		`{"schemaVersion":1,"names":[{"name":"web.wha.internal","container":"web","source":"container","running":true,"address":"10.254.253.1","url":"https://web.wha.internal","certificate":"other"}]}`,
		`{"schemaVersion":1,"names":[{"name":"web.wha.internal","container":"web","source":"container","running":true,"address":"10.254.253.1","url":"https://web.wha.internal"}]}`,
		`{"schemaVersion":1,"names":[{"name":"web.wha.internal","container":"web","source":"container","running":true,"address":"10.254.253.1","certificate":"whalias"}]}`,
		`{"schemaVersion":2,"names":[]}`,
		`{"schemaVersion":1,"names":null}`,
		`{"schemaVersion":1}`,
	}
	for _, body := range cases {
		sys := &fakeSys{root: true, runFn: func(string, []string) (string, string, error) {
			return body, "", nil
		}}
		var stdout, stderr bytes.Buffer
		code := runCLI(context.Background(), []string{"ls", "--json"}, &stdout, &stderr, sys)
		if code != 1 || stdout.Len() != 0 || stderr.Len() == 0 {
			t.Fatalf("body %s exit %d stdout %q stderr %q", body, code, stdout.String(), stderr.String())
		}
	}
}

func TestLSTextIsTheControllerText(t *testing.T) {
	text := "NAME  ADDRESS\nweb.wha.internal  10.254.253.1\n"
	sys := &fakeSys{root: true, runFn: func(name string, args []string) (string, string, error) {
		if !sameArgs(args, []string{"exec", "whalias", "whalias", "ls"}) {
			t.Fatalf("args %q", args)
		}
		return text, "", nil
	}}
	var stdout, stderr bytes.Buffer
	if code := runCLI(context.Background(), []string{"ls"}, &stdout, &stderr, sys); code != 0 || stdout.String() != text {
		t.Fatalf("exit %d stdout %q stderr %q", code, stdout.String(), stderr.String())
	}
}

func TestOpenUsesControllerHTTPSURL(t *testing.T) {
	body := `{"schemaVersion":1,"names":[{"name":"web.wha.internal","container":"web","source":"container","running":true,"address":"10.254.253.1","url":"https://web.wha.internal","certificate":"container"},{"name":"db.wha.internal","container":"db","source":"container","running":false,"address":"10.254.253.2"}]}` + "\n"
	sys := &fakeSys{root: true, runFn: func(name string, args []string) (string, string, error) {
		if name == "docker" {
			return body, "", nil
		}
		if name == "/usr/bin/open" {
			return "", "", nil
		}
		t.Fatalf("unexpected %s %q", name, args)
		return "", "", errors.New("unexpected")
	}}
	var stdout, stderr bytes.Buffer
	code := runCLI(context.Background(), []string{"open", "web.wha.internal"}, &stdout, &stderr, sys)
	if code != 0 || strings.TrimSpace(stdout.String()) != "https://web.wha.internal" {
		t.Fatalf("exit %d stdout %q stderr %q", code, stdout.String(), stderr.String())
	}
	opened := false
	for _, call := range sys.calls {
		if call.name == "/usr/bin/open" {
			opened = true
			if !sameArgs(call.args, []string{"https://web.wha.internal"}) {
				t.Fatalf("open args %q", call.args)
			}
		}
		for _, arg := range call.args {
			if strings.Contains(arg, "http://") {
				t.Fatalf("http URL in %s %q", call.name, call.args)
			}
		}
	}
	if !opened {
		t.Fatal("open was not called")
	}

	sys.calls = nil
	stdout.Reset()
	stderr.Reset()
	code = runCLI(context.Background(), []string{"open", "db.wha.internal"}, &stdout, &stderr, sys)
	if code != 1 {
		t.Fatalf("missing url exit %d", code)
	}
	for _, call := range sys.calls {
		if call.name == "/usr/bin/open" {
			t.Fatal("opened a name with no url")
		}
	}
}

func TestUninstallWhenDockerIsDownLeavesItsObjects(t *testing.T) {
	sys := newUninstallFake(t, false)
	var stdout, stderr bytes.Buffer
	code := runCLI(context.Background(), []string{"uninstall"}, &stdout, &stderr, sys)
	if code != 0 {
		t.Fatalf("exit %d stderr %q", code, stderr.String())
	}
	if !strings.Contains(stdout.String(), dockerLeft) {
		t.Fatalf("stdout %q", stdout.String())
	}
	for _, call := range sys.calls {
		if call.name != "docker" {
			continue
		}
		for _, arg := range call.args {
			if arg == "rm" || arg == "prune" {
				t.Fatalf("docker was changed while down: %q", call.args)
			}
		}
	}
	assertHostCleanup(t, sys)
}

func TestUninstallRemovesOnlyWhaliasDockerObjects(t *testing.T) {
	sys := newUninstallFake(t, true)
	sys.attached = "postgres\n/web\nwhalias\n"
	var stdout, stderr bytes.Buffer
	code := runCLI(context.Background(), []string{"uninstall"}, &stdout, &stderr, sys)
	if code != 0 {
		t.Fatalf("exit %d stderr %q stdout %q", code, stderr.String(), stdout.String())
	}
	if strings.Contains(stdout.String(), "did not answer") {
		t.Fatalf("stdout %q", stdout.String())
	}
	var removedContainers []string
	disconnected := map[string]bool{}
	var removedNetworks, removedVolumes []string
	for _, call := range sys.calls {
		if call.name != "docker" {
			continue
		}
		for _, arg := range call.args {
			if arg == "desktop-linux" || strings.Contains(arg, "Docker.app") || strings.Contains(arg, "context") {
				t.Fatalf("docker discovery %q", call.args)
			}
		}
		switch {
		case hasSubcommand(call.args, "rm") && !hasSubcommand(call.args, "network") && !hasSubcommand(call.args, "volume"):
			removedContainers = append(removedContainers, call.args[len(call.args)-1])
			if !sameArgs(call.args[len(call.args)-3:], []string{"rm", "-f", "whalias"}) {
				t.Fatalf("container rm %q", call.args)
			}
		case hasSubcommand(call.args, "network") && hasSubcommand(call.args, "disconnect"):
			disconnected[call.args[len(call.args)-1]] = true
			if call.args[len(call.args)-2] != "whalias" {
				t.Fatalf("disconnect network %q", call.args)
			}
		case hasSubcommand(call.args, "network") && hasSubcommand(call.args, "rm"):
			removedNetworks = append(removedNetworks, call.args[len(call.args)-1])
		case hasSubcommand(call.args, "volume") && hasSubcommand(call.args, "rm"):
			removedVolumes = append(removedVolumes, call.args[len(call.args)-1])
		}
	}
	if !sameArgs(removedContainers, []string{"whalias"}) {
		t.Fatalf("containers removed %#v", removedContainers)
	}
	if removedNetworks[0] != "whalias" || len(removedNetworks) != 1 {
		t.Fatalf("networks %#v", removedNetworks)
	}
	if removedVolumes[0] != "whalias-data" || len(removedVolumes) != 1 {
		t.Fatalf("volumes %#v", removedVolumes)
	}
	if !disconnected["postgres"] || !disconnected["web"] || disconnected["whalias"] {
		t.Fatalf("disconnected %#v", disconnected)
	}
	assertHostCleanup(t, sys)
	assertTrustBeforeDelete(t, sys)
}

func TestUninstallDoesNotDestroyAnotherUtun(t *testing.T) {
	sys := newUninstallFake(t, false)
	sys.files[ifaceFile] = []byte("utun9\n")
	sys.ifconfig = map[string]string{
		"utun9": "utun9: flags=8051<UP,POINTOPOINT,RUNNING,MULTICAST> mtu 1500\n\tinet 10.1.1.1 --> 10.1.1.2 netmask 0xffffffff\n",
	}
	var stdout, stderr bytes.Buffer
	if code := runCLI(context.Background(), []string{"uninstall"}, &stdout, &stderr, sys); code != 0 {
		t.Fatalf("exit %d", code)
	}
	for _, call := range sys.calls {
		if call.name == "/sbin/ifconfig" && len(call.args) > 1 && call.args[1] == "destroy" {
			t.Fatalf("destroyed %q", call.args)
		}
		if call.op == "remove" && strings.Contains(call.name, "wireguard") {
			t.Fatalf("removed socket %s", call.name)
		}
	}
}

func TestUninstallElevatesOnceWhenNotRoot(t *testing.T) {
	sys := &fakeSys{root: false, elevateCode: 0}
	var stdout, stderr bytes.Buffer
	code := runCLI(context.Background(), []string{"uninstall"}, &stdout, &stderr, sys)
	if code != 0 {
		t.Fatalf("exit %d stderr %q", code, stderr.String())
	}
	if len(sys.elevated) != 1 || !sameArgs(sys.elevated[0], []string{"uninstall"}) {
		t.Fatalf("elevate %#v", sys.elevated)
	}
	if len(sys.calls) != 0 {
		t.Fatalf("user process ran %+v", sys.calls)
	}
}

func TestHostsBlockRemovalLeavesOtherLines(t *testing.T) {
	in := "127.0.0.1 localhost\n# BEGIN Whalias\n10.254.253.1 web.wha.internal\n# END Whalias\n# keep me\n"
	next, changed, ok := stripHostsBlock(in)
	if !ok || !changed {
		t.Fatalf("changed %v ok %v", changed, ok)
	}
	if next != "127.0.0.1 localhost\n# keep me\n" {
		t.Fatalf("next %q", next)
	}
	same, changed, ok := stripHostsBlock("127.0.0.1 localhost\n")
	if !ok || changed || same != "127.0.0.1 localhost\n" {
		t.Fatalf("unchanged %q %v %v", same, changed, ok)
	}
	broken := "127.0.0.1 localhost\n# BEGIN Whalias\n10.254.253.1 web.wha.internal\n"
	kept, changed, ok := stripHostsBlock(broken)
	if ok || changed || kept != broken {
		t.Fatalf("malformed was rewritten %q ok %v", kept, ok)
	}
}

func TestCertificateSubjectGate(t *testing.T) {
	good := makeCert(t, "Whalias", "Whalias")
	if _, err := parseWhaliasCert(good); err != nil {
		t.Fatal(err)
	}
	other := makeCert(t, "Whalias", "Other")
	if _, err := parseWhaliasCert(other); err == nil {
		t.Fatal("accepted a different organization")
	}
	withKey := append([]byte{}, good...)
	withKey = append(withKey, []byte("-----BEGIN PRIVATE KEY-----\n")...)
	if _, err := parseWhaliasCert(withKey); err == nil {
		t.Fatal("accepted a private key")
	}
}

func TestUninstallRunsDockerAsTheLoggedInUser(t *testing.T) {
	sys := newUninstallFake(t, true)
	var stdout, stderr bytes.Buffer
	if code := runCLI(context.Background(), []string{"uninstall"}, &stdout, &stderr, sys); code != 0 {
		t.Fatalf("exit %d", code)
	}
	dockerCalls := 0
	for _, call := range sys.calls {
		if call.name != "docker" {
			continue
		}
		dockerCalls++
		if call.asUser != "#501" {
			t.Fatalf("docker ran as root: %+v", call)
		}
		if !sameArgs(call.args[:2], []string{"--host", "unix:///Users/person/.orbstack/run/docker.sock"}) {
			t.Fatalf("docker did not use the recorded socket: %q", call.args)
		}
	}
	if dockerCalls == 0 {
		t.Fatal("docker was not called")
	}
}

func TestUninstallWithoutLoggedInUserLeavesDockerObjects(t *testing.T) {
	sys := newUninstallFake(t, true)
	sys.noUser = true
	var stdout, stderr bytes.Buffer
	if code := runCLI(context.Background(), []string{"uninstall"}, &stdout, &stderr, sys); code != 0 {
		t.Fatalf("exit %d", code)
	}
	if !strings.Contains(stdout.String(), dockerNoUser) {
		t.Fatalf("stdout %q", stdout.String())
	}
	for _, call := range sys.calls {
		if call.name == "docker" || call.name == "/usr/bin/sudo" {
			t.Fatalf("docker was called without a user: %+v", call)
		}
	}
	assertHostCleanup(t, sys)
}

func TestUninstallRemovesTheDaemonLast(t *testing.T) {
	sys := newUninstallFake(t, true)
	sys.files[caUntrusted] = []byte{}
	var stdout, stderr bytes.Buffer
	if code := runCLI(context.Background(), []string{"uninstall"}, &stdout, &stderr, sys); code != 0 {
		t.Fatalf("exit %d", code)
	}
	if _, ok := sys.files[caUntrusted]; ok {
		t.Fatal("left ca.untrusted")
	}
	plistAt, helperAt, bootoutAt, lastOtherFile := -1, -1, -1, -1
	for i, call := range sys.calls {
		switch {
		case call.op == "remove" && call.name == launchdPlist:
			plistAt = i
		case call.op == "remove" && call.name == libexecDir+"/helper.sh":
			helperAt = i
		case call.op == "run" && call.name == "/bin/launchctl":
			if bootoutAt >= 0 {
				t.Fatalf("launchctl ran twice: %+v", sys.calls)
			}
			bootoutAt = i
		case (call.op == "remove" || call.op == "removeall" || call.op == "replace") && !strings.HasPrefix(call.name, libexecDir) && call.name != launchdPlist:
			lastOtherFile = i
		}
	}
	if !(lastOtherFile < plistAt && plistAt < helperAt && helperAt < bootoutAt) {
		t.Fatalf("other files %d, plist %d, helper %d, bootout %d", lastOtherFile, plistAt, helperAt, bootoutAt)
	}
	if bootoutAt != len(sys.calls)-1 {
		t.Fatalf("bootout is not the last step: %+v", sys.calls[bootoutAt:])
	}
}

func TestUninstallReadsTheRouteBeforeDeletingIt(t *testing.T) {
	sys := newUninstallFake(t, false)
	delete(sys.files, ifaceFile)
	delete(sys.files, tunNameFile)
	sys.routeGet = stableRouteGet("utun5")
	sys.ifconfig = map[string]string{
		"utun5": "utun5: flags=8051<UP,POINTOPOINT,RUNNING,MULTICAST> mtu 1280\n\tinet 10.254.254.1 --> 10.254.254.2 netmask 0xffffffff\n",
		"utun7": "utun7: flags=8051<UP,POINTOPOINT,RUNNING,MULTICAST> mtu 1400\n\tinet 10.8.0.2 --> 10.8.0.1 netmask 0xffffffff\n",
	}
	var stdout, stderr bytes.Buffer
	if code := runCLI(context.Background(), []string{"uninstall"}, &stdout, &stderr, sys); code != 0 {
		t.Fatalf("exit %d", code)
	}
	if !sawRun(sys, "/sbin/ifconfig", []string{"utun5", "destroy"}) {
		t.Fatalf("the routed Whalias utun was left: %+v", sys.calls)
	}
	if sawRun(sys, "/sbin/ifconfig", []string{"utun7", "destroy"}) {
		t.Fatal("destroyed the VPN utun")
	}
}

func TestUninstallWritesTheCAOnlyInsideAPrivateDirectory(t *testing.T) {
	sys := newUninstallFake(t, false)
	var stdout, stderr bytes.Buffer
	if code := runCLI(context.Background(), []string{"uninstall"}, &stdout, &stderr, sys); code != 0 {
		t.Fatalf("exit %d", code)
	}
	dir := ""
	writes := 0
	for _, call := range sys.calls {
		switch call.op {
		case "mkdirtemp":
			dir = call.name
		case "write":
			writes++
			if dir == "" || !strings.HasPrefix(call.name, dir+"/") {
				t.Fatalf("wrote %s outside the private directory %q", call.name, dir)
			}
		}
	}
	if writes == 0 {
		t.Fatal("no certificate file was written")
	}
	if !sawRemoveAll(sys, dir) {
		t.Fatalf("did not remove %s", dir)
	}
}

func TestUninstallLeavesHostsWhenTheRewriteFails(t *testing.T) {
	sys := newUninstallFake(t, false)
	before := string(sys.files[hostsFile])
	sys.replaceErr = errors.New("chmod failed")
	var stdout, stderr bytes.Buffer
	if code := runCLI(context.Background(), []string{"uninstall"}, &stdout, &stderr, sys); code != 0 {
		t.Fatalf("exit %d", code)
	}
	if string(sys.files[hostsFile]) != before {
		t.Fatalf("hosts changed to %q", sys.files[hostsFile])
	}
	if !strings.Contains(stdout.String(), "/etc/hosts was left unchanged") {
		t.Fatalf("stdout %q", stdout.String())
	}
	for _, call := range sys.calls {
		if call.op == "write" && call.name == hostsFile {
			t.Fatal("wrote /etc/hosts in place")
		}
	}
}

func TestUninstallLeavesARootWithTheWhaliasSubjectFromAnotherIssuer(t *testing.T) {
	sys := newUninstallFake(t, false)
	impostor := makeCertSignedBy(t, pkix.Name{CommonName: "Whalias", Organization: []string{"Whalias"}}, pkix.Name{CommonName: "Example Root", Organization: []string{"Example"}})
	sys.files[caFile] = impostor
	sys.keychainPEM = string(impostor)
	var stdout, stderr bytes.Buffer
	if code := runCLI(context.Background(), []string{"uninstall"}, &stdout, &stderr, sys); code != 0 {
		t.Fatalf("exit %d", code)
	}
	for _, call := range sys.calls {
		if call.name == "/usr/bin/security" && len(call.args) > 0 && (call.args[0] == "delete-certificate" || call.args[0] == "remove-trusted-cert") {
			t.Fatalf("touched a certificate from another issuer: %q", call.args)
		}
	}
}

func TestCertificateNameMustBeExactlyTheWhaliasRoot(t *testing.T) {
	whalias := pkix.Name{CommonName: "Whalias", Organization: []string{"Whalias"}}
	cases := map[string][]byte{
		"other issuer": makeCertSignedBy(t, whalias, pkix.Name{CommonName: "Whalias", Organization: []string{"Other"}}),
		"extra OU":     makeCertNamed(t, pkix.Name{CommonName: "Whalias", Organization: []string{"Whalias"}, OrganizationalUnit: []string{"x"}}),
		"extra email": makeCertNamed(t, pkix.Name{CommonName: "Whalias", Organization: []string{"Whalias"},
			ExtraNames: []pkix.AttributeTypeAndValue{{Type: []int{1, 2, 840, 113549, 1, 9, 1}, Value: "a@wha.internal"}}}),
		"CN only":  makeCertNamed(t, pkix.Name{CommonName: "Whalias"}),
		"two orgs": makeCertNamed(t, pkix.Name{CommonName: "Whalias", Organization: []string{"Whalias", "Whalias"}}),
	}
	for name, pemBytes := range cases {
		if _, err := parseWhaliasCert(pemBytes); err == nil {
			t.Fatalf("%s was accepted", name)
		}
	}
	if _, err := parseWhaliasCert(makeCertNamed(t, whalias)); err != nil {
		t.Fatal(err)
	}
}

func TestLSRejectsNamesThatAreNotLowercaseDNS(t *testing.T) {
	for _, name := range []string{"a#b.wha.internal", "Web.wha.internal", "a?b.wha.internal", "a..wha.internal", ".wha.internal", "a%40b.wha.internal", "-web.wha.internal", "web-.wha.internal", "a.-b.wha.internal"} {
		body := `{"schemaVersion":1,"names":[{"name":"` + name + `","container":"web","source":"container","running":true,"address":"10.254.253.1","url":"https://` + name + `","certificate":"whalias"}]}`
		sys := &fakeSys{root: true, runFn: func(string, []string) (string, string, error) { return body, "", nil }}
		var stdout, stderr bytes.Buffer
		if code := runCLI(context.Background(), []string{"ls", "--json"}, &stdout, &stderr, sys); code != 1 {
			t.Fatalf("ls --json %s exit %d", name, code)
		}
		sys.calls = nil
		stdout.Reset()
		stderr.Reset()
		wantOpenCode := 1
		if strings.HasPrefix(name, "-") {
			wantOpenCode = 2
		}
		if code := runCLI(context.Background(), []string{"open", name}, &stdout, &stderr, sys); code != wantOpenCode {
			t.Fatalf("open %s exit %d, want %d", name, code, wantOpenCode)
		}
		for _, call := range sys.calls {
			if call.name == "/usr/bin/open" {
				t.Fatalf("opened %q", call.args)
			}
		}
	}
}

func TestUninstallLeavesUnlabeledWhaliasContainer(t *testing.T) {
	sys := newUninstallFake(t, true)
	sys.controllerLabel = ""
	sys.attached = "postgres\n"
	var stdout, stderr bytes.Buffer
	if code := runCLI(context.Background(), []string{"uninstall"}, &stdout, &stderr, sys); code != 0 {
		t.Fatalf("exit %d stderr %q", code, stderr.String())
	}
	if !strings.Contains(stdout.String(), "without the dev.whalias.role=controller label") {
		t.Fatalf("stdout %q", stdout.String())
	}
	for _, call := range sys.calls {
		if call.name == "docker" && hasSubcommand(call.args, "rm") && !hasSubcommand(call.args, "network") && !hasSubcommand(call.args, "volume") {
			t.Fatalf("removed an unlabeled container: %q", call.args)
		}
	}
	assertHostCleanup(t, sys)
}

func TestUninstallFailsClosedOnContainerInspectError(t *testing.T) {
	sys := newUninstallFake(t, true)
	sys.controllerInspectErr = errors.New("permission denied")
	var stdout, stderr bytes.Buffer
	if code := runCLI(context.Background(), []string{"uninstall"}, &stdout, &stderr, sys); code != 0 {
		t.Fatalf("exit %d stderr %q", code, stderr.String())
	}
	if !strings.Contains(stdout.String(), "The whalias container was left.") {
		t.Fatalf("stdout %q", stdout.String())
	}
	for _, call := range sys.calls {
		if call.name == "docker" && hasSubcommand(call.args, "rm") && !hasSubcommand(call.args, "network") && !hasSubcommand(call.args, "volume") {
			t.Fatalf("removed container after inspect failure: %q", call.args)
		}
	}
}

func TestUninstallLeavesInternalOrNonBridgeWhaliasNetwork(t *testing.T) {
	for _, meta := range []string{"bridge\ttrue\n", "overlay\tfalse\n"} {
		sys := newUninstallFake(t, true)
		sys.networkMeta = meta
		sys.attached = "postgres\n"
		var stdout, stderr bytes.Buffer
		if code := runCLI(context.Background(), []string{"uninstall"}, &stdout, &stderr, sys); code != 0 {
			t.Fatalf("meta %q exit %d", meta, code)
		}
		if !strings.Contains(stdout.String(), "not an ordinary bridge") {
			t.Fatalf("meta %q stdout %q", meta, stdout.String())
		}
		for _, call := range sys.calls {
			if call.name == "docker" && hasSubcommand(call.args, "network") && (hasSubcommand(call.args, "rm") || hasSubcommand(call.args, "disconnect")) {
				t.Fatalf("meta %q touched non-bridge/internal network: %q", meta, call.args)
			}
		}
	}
}

func TestUninstallIgnoresUntrustedDockerHostFile(t *testing.T) {
	cases := map[string]FileState{
		"symlink":        {Mode: os.ModeSymlink | 0o777, UID: 0, Symlink: true},
		"non-root owner": {Mode: 0o600, UID: 501},
		"group-writable": {Mode: 0o660, UID: 0},
		"world-writable": {Mode: 0o646, UID: 0},
	}
	for name, state := range cases {
		sys := newUninstallFake(t, true)
		sys.fileStates = map[string]FileState{dockerHostFile: state}
		var stdout, stderr bytes.Buffer
		if code := runCLI(context.Background(), []string{"uninstall"}, &stdout, &stderr, sys); code != 0 {
			t.Fatalf("%s exit %d", name, code)
		}
		for _, call := range sys.calls {
			if call.name == "docker" && hasSubcommand(call.args, "--host") {
				t.Fatalf("%s used untrusted docker.host: %q", name, call.args)
			}
		}
	}
}

func TestParseWhaliasCertRejectsGarbageAroundPEM(t *testing.T) {
	good := makeCert(t, "Whalias", "Whalias")
	if _, err := parseWhaliasCert(append([]byte("junk\n"), good...)); err == nil {
		t.Fatal("accepted garbage prefix")
	}
	if _, err := parseWhaliasCert(append(append([]byte{}, good...), []byte("trailing\n")...)); err == nil {
		t.Fatal("accepted trailing garbage")
	}
}

func TestRealInternalCACertPassesParseAndBootstrapValidation(t *testing.T) {
	dir := t.TempDir()
	root, err := ca.LoadOrCreate(dir)
	if err != nil {
		t.Fatal(err)
	}
	pemBytes := root.CertificatePEM()
	if _, err := parseWhaliasCert(pemBytes); err != nil {
		t.Fatalf("parseWhaliasCert rejected real internal/ca root: %v", err)
	}
	certPath := filepath.Join(dir, "real-ca.pem")
	if err := os.WriteFile(certPath, pemBytes, 0o644); err != nil {
		t.Fatal(err)
	}
	script := filepath.Join("..", "..", "app", "macos", "scripts", "bootstrap.sh")
	check := `
set -eu
SCRIPT=$1
CERT=$2
extract() {
	for fn in "$@"; do
		/usr/bin/awk -v fn="$fn" '$0 == fn "() {" { p = 1 } p { print } p && $0 == "}" { exit }' "$SCRIPT"
	done
}
eval "$(extract single_pem_cert cert_is_whalias cert_is_constrained_root ca_file_ok)"
ca_file_ok "$CERT"
`
	cmd := exec.Command("/bin/sh", "-c", check, "--", script, certPath)
	out, err := cmd.CombinedOutput()
	if err != nil {
		t.Fatalf("bootstrap.sh ca_file_ok rejected real internal/ca root: %v\n%s", err, string(out))
	}
}

func TestReplaceFilePreservingKeepsModeAndLeavesNoTemporaryFile(t *testing.T) {
	dir := t.TempDir()
	path := dir + "/hosts"
	if err := os.WriteFile(path, []byte("old\n"), 0o644); err != nil {
		t.Fatal(err)
	}
	if err := os.Chmod(path, 0o644); err != nil {
		t.Fatal(err)
	}
	if err := replaceFilePreserving(path, []byte("new\n")); err != nil {
		t.Fatal(err)
	}
	info, err := os.Stat(path)
	if err != nil {
		t.Fatal(err)
	}
	if info.Mode().Perm() != 0o644 {
		t.Fatalf("mode %v", info.Mode())
	}
	data, _ := os.ReadFile(path)
	if string(data) != "new\n" {
		t.Fatalf("data %q", data)
	}
	entries, _ := os.ReadDir(dir)
	if len(entries) != 1 {
		t.Fatalf("left %d entries", len(entries))
	}
	link := dir + "/link"
	if err := os.Symlink(path, link); err != nil {
		t.Fatal(err)
	}
	if err := replaceFilePreserving(link, []byte("x")); err == nil {
		t.Fatal("replaced through a symlink")
	}
	if err := replaceFilePreserving(dir, []byte("x")); err == nil {
		t.Fatal("replaced a directory")
	}
	data, _ = os.ReadFile(path)
	if string(data) != "new\n" {
		t.Fatalf("symlink target changed to %q", data)
	}
}

func makeCertNamed(t *testing.T, name pkix.Name) []byte {
	t.Helper()
	key, err := ecdsa.GenerateKey(elliptic.P256(), rand.Reader)
	if err != nil {
		t.Fatal(err)
	}
	tmpl := &x509.Certificate{
		SerialNumber:          big.NewInt(2),
		Subject:               name,
		NotBefore:             time.Now().Add(-time.Hour),
		NotAfter:              time.Now().Add(time.Hour),
		IsCA:                  true,
		BasicConstraintsValid: true,
	}
	der, err := x509.CreateCertificate(rand.Reader, tmpl, tmpl, &key.PublicKey, key)
	if err != nil {
		t.Fatal(err)
	}
	return pem.EncodeToMemory(&pem.Block{Type: "CERTIFICATE", Bytes: der})
}

func makeCertSignedBy(t *testing.T, subject, issuer pkix.Name) []byte {
	t.Helper()
	issuerKey, err := ecdsa.GenerateKey(elliptic.P256(), rand.Reader)
	if err != nil {
		t.Fatal(err)
	}
	issuerTmpl := &x509.Certificate{
		SerialNumber:          big.NewInt(3),
		Subject:               issuer,
		NotBefore:             time.Now().Add(-time.Hour),
		NotAfter:              time.Now().Add(time.Hour),
		IsCA:                  true,
		BasicConstraintsValid: true,
		KeyUsage:              x509.KeyUsageCertSign,
	}
	issuerDER, err := x509.CreateCertificate(rand.Reader, issuerTmpl, issuerTmpl, &issuerKey.PublicKey, issuerKey)
	if err != nil {
		t.Fatal(err)
	}
	issuerCert, err := x509.ParseCertificate(issuerDER)
	if err != nil {
		t.Fatal(err)
	}
	key, err := ecdsa.GenerateKey(elliptic.P256(), rand.Reader)
	if err != nil {
		t.Fatal(err)
	}
	tmpl := &x509.Certificate{
		SerialNumber:          big.NewInt(4),
		Subject:               subject,
		NotBefore:             time.Now().Add(-time.Hour),
		NotAfter:              time.Now().Add(time.Hour),
		IsCA:                  true,
		BasicConstraintsValid: true,
	}
	der, err := x509.CreateCertificate(rand.Reader, tmpl, issuerCert, &key.PublicKey, issuerKey)
	if err != nil {
		t.Fatal(err)
	}
	return pem.EncodeToMemory(&pem.Block{Type: "CERTIFICATE", Bytes: der})
}

func newUninstallFake(t *testing.T, dockerUp bool) *fakeSys {
	t.Helper()
	good := makeCert(t, "Whalias", "Whalias")
	other := makeCert(t, "Example", "Example")
	sys := &fakeSys{
		root:            true,
		dockerUp:        dockerUp,
		controllerLabel: "controller",
		networkMeta:     "bridge\tfalse\n",
		files: map[string][]byte{
			dockerHostFile:            []byte("unix:///Users/person/.orbstack/run/docker.sock\n"),
			ifaceFile:                 []byte("utun4\n"),
			tunNameFile:               []byte("utun4\n"),
			caFile:                    good,
			configFile:                []byte("WHALIAS_IMAGE_SOURCE=dockerhub\n"),
			resolverFile:              []byte("nameserver 127.0.0.1\nport 5387\n"),
			cliPath:                   []byte("binary"),
			launchdPlist:              []byte("plist"),
			libexecDir + "/helper.sh": []byte("helper"),
			hostsFile:                 []byte("127.0.0.1 localhost\n# BEGIN Whalias\n10.254.253.1 web.wha.internal\n# END Whalias\n"),
		},
		dirs: map[string]struct{}{
			etcDir:     {},
			libexecDir: {},
			stateDir:   {},
			runDir:     {},
			logDir:     {},
		},
		ifconfig: map[string]string{
			"utun4": "utun4: flags=8051<UP,POINTOPOINT,RUNNING,MULTICAST> mtu 1280\n\tinet 10.254.254.1 --> 10.254.254.2 netmask 0xffffffff\n",
		},
		routeGet:    stableRouteGet("utun4"),
		keychainPEM: string(good) + string(other),
	}
	return sys
}

func stableRouteGet(nic string) string {
	return "   route to: 10.254.253.1\ndestination: 10.254.253.0\n       mask: 255.255.255.0\n  interface: " + nic + "\n      flags: <UP,DONE,STATIC>\n"
}

// defaultRouteGet is what `route -n get 10.254.253.1` prints once the stable
// route is gone and a VPN owns the default route.
const defaultRouteGet = "   route to: 10.254.253.1\ndestination: default\n       mask: default\n    gateway: 10.8.0.1\n  interface: utun7\n"

func assertHostCleanup(t *testing.T, sys *fakeSys) {
	t.Helper()
	wantRuns := []struct {
		name string
		args []string
	}{
		{"/sbin/route", []string{"-n", "delete", "-net", "10.254.253.0/24"}},
		{"/bin/launchctl", []string{"bootout", "system/dev.whalias.tunnel"}},
		{"/sbin/ifconfig", []string{"utun4", "destroy"}},
	}
	for _, want := range wantRuns {
		if !sawRun(sys, want.name, want.args) {
			t.Fatalf("missing %s %q in %+v", want.name, want.args, sys.calls)
		}
	}
	for _, path := range []string{resolverFile, configFile, caFile, cliPath, launchdPlist, libexecDir + "/helper.sh"} {
		if _, ok := sys.files[path]; ok {
			t.Fatalf("left %s", path)
		}
	}
	for _, path := range []string{stateDir, runDir, logDir} {
		if !sawRemoveAll(sys, path) {
			t.Fatalf("did not remove %s", path)
		}
	}
	hosts := string(sys.files[hostsFile])
	if strings.Contains(hosts, "BEGIN Whalias") || !strings.Contains(hosts, "127.0.0.1 localhost") {
		t.Fatalf("hosts file %q", hosts)
	}
	for _, call := range sys.calls {
		if call.op == "remove" && call.name == hostsFile {
			t.Fatal("removed /etc/hosts")
		}
		if call.name == "kill" || call.name == "killall" || call.name == "pkill" || call.name == "nginx" {
			t.Fatalf("ran %s", call.name)
		}
	}
	if _, ok := sys.files["/var/run/wireguard/utun4.sock"]; ok {
		t.Fatal("socket file was created")
	}
	if !sawRemove(sys, "/var/run/wireguard/utun4.sock") {
		t.Fatal("did not unlink the wireguard socket")
	}
}

func assertTrustBeforeDelete(t *testing.T, sys *fakeSys) {
	t.Helper()
	end := strings.Index(sys.keychainPEM, "-----END CERTIFICATE-----") + len("-----END CERTIFICATE-----")
	cert, err := parseWhaliasCert([]byte(sys.keychainPEM[:end]))
	if err != nil {
		t.Fatal(err)
	}
	hash := certSHA256(cert)
	removedAt := -1
	deletedAt := -1
	for i, call := range sys.calls {
		if call.name != "/usr/bin/security" {
			continue
		}
		if len(call.args) >= 1 && call.args[0] == "remove-trusted-cert" && removedAt < 0 {
			removedAt = i
		}
		if len(call.args) >= 3 && call.args[0] == "delete-certificate" && call.args[1] == "-Z" {
			if call.args[2] != hash {
				t.Fatalf("deleted a different certificate %q", call.args)
			}
			if deletedAt < 0 {
				deletedAt = i
			}
		}
	}
	if removedAt < 0 || deletedAt < 0 || removedAt > deletedAt {
		t.Fatalf("trust removal %d deletion %d", removedAt, deletedAt)
	}
	sum := sha256.Sum256(cert.Raw)
	if hash != strings.ToUpper(hex.EncodeToString(sum[:])) {
		t.Fatal("fingerprint mismatch")
	}
}

func makeCert(t *testing.T, cn, org string) []byte {
	t.Helper()
	key, err := ecdsa.GenerateKey(elliptic.P256(), rand.Reader)
	if err != nil {
		t.Fatal(err)
	}
	tmpl := &x509.Certificate{
		SerialNumber:          big.NewInt(1),
		Subject:               pkix.Name{CommonName: cn, Organization: []string{org}},
		NotBefore:             time.Now().Add(-time.Hour),
		NotAfter:              time.Now().Add(time.Hour),
		IsCA:                  true,
		BasicConstraintsValid: true,
	}
	der, err := x509.CreateCertificate(rand.Reader, tmpl, tmpl, &key.PublicKey, key)
	if err != nil {
		t.Fatal(err)
	}
	return pem.EncodeToMemory(&pem.Block{Type: "CERTIFICATE", Bytes: der})
}

type recorded struct {
	op   string
	name string
	args []string
	data string
	// asUser is the sudo -u argument when the call went through sudo.
	asUser string
}

type fakeSys struct {
	root                 bool
	dockerUp             bool
	controllerLabel      string
	controllerInspectErr error
	networkMeta          string
	attached             string
	files                map[string][]byte
	fileStates           map[string]FileState
	dirs                 map[string]struct{}
	links                map[string]struct{}
	calls                []recorded
	ifconfig             map[string]string
	routeGet             string
	routeDeleted         bool
	keychainPEM          string
	runFn                func(name string, args []string) (string, string, error)
	elevated             [][]string
	elevateCode          int
	elevateError         error
	noUser               bool
	replaceErr           error
}

func (f *fakeSys) Root() bool { return f.root }

func (f *fakeSys) DockerUID() (int, error) {
	if f.noUser {
		return 0, errors.New("no console user")
	}
	return 501, nil
}

func (f *fakeSys) ReplaceFile(path string, data []byte) error {
	f.calls = append(f.calls, recorded{op: "replace", name: path, data: string(data)})
	if f.replaceErr != nil {
		return f.replaceErr
	}
	f.files[path] = append([]byte{}, data...)
	return nil
}

func (f *fakeSys) MkdirTemp() (string, error) {
	dir := "/tmp/whalias-ca-test123"
	f.calls = append(f.calls, recorded{op: "mkdirtemp", name: dir})
	if f.dirs == nil {
		f.dirs = map[string]struct{}{}
	}
	f.dirs[dir] = struct{}{}
	return dir, nil
}

func (f *fakeSys) Elevate(_ context.Context, args []string, _, _ io.Writer) (int, error) {
	copied := append([]string{}, args...)
	f.elevated = append(f.elevated, copied)
	if f.elevateError != nil {
		return 1, f.elevateError
	}
	return f.elevateCode, nil
}

func (f *fakeSys) DockerBinary() (string, error) {
	return "docker", nil
}

func (f *fakeSys) Run(_ context.Context, name string, args ...string) (string, string, error) {
	copied := append([]string{}, args...)
	call := recorded{op: "run", name: name, args: copied}
	if name == "/usr/bin/sudo" {
		user := ""
		for i := 0; i < len(copied); i++ {
			if copied[i] == "-u" && i+1 < len(copied) {
				user = copied[i+1]
			}
			if copied[i] == "--" && i+1 < len(copied) {
				name = copied[i+1]
				copied = append([]string{}, copied[i+2:]...)
				break
			}
		}
		call = recorded{op: "run", name: name, args: copied, asUser: user}
	}
	f.calls = append(f.calls, call)
	if f.runFn != nil {
		return f.runFn(name, copied)
	}
	switch name {
	case "docker":
		if hasSubcommand(copied, "info") {
			if !f.dockerUp {
				return "", "Cannot connect to the Docker daemon", errors.New("docker info failed")
			}
			return "Server Version: test\n", "", nil
		}
		if hasSubcommand(copied, "container") && hasSubcommand(copied, "inspect") {
			if f.controllerInspectErr != nil {
				return "", f.controllerInspectErr.Error(), f.controllerInspectErr
			}
			return f.controllerLabel + "\n", "", nil
		}
		if hasSubcommand(copied, "network") && hasSubcommand(copied, "inspect") {
			if !f.dockerUp {
				return "", "no such network", errors.New("missing")
			}
			for _, arg := range copied {
				if strings.Contains(arg, ".Driver") {
					meta := f.networkMeta
					if meta == "" {
						meta = "bridge\tfalse\n"
					}
					return meta, "", nil
				}
			}
			return f.attached, "", nil
		}
		return "", "", nil
	case "/sbin/ifconfig":
		if len(copied) == 1 {
			text, ok := f.ifconfig[copied[0]]
			if !ok {
				return "", "does not exist", errors.New("missing")
			}
			return text, "", nil
		}
		return "", "", nil
	case "/sbin/route":
		if len(copied) >= 2 && copied[0] == "-n" && copied[1] == "get" {
			if f.routeDeleted {
				return defaultRouteGet, "", nil
			}
			return f.routeGet, "", nil
		}
		if len(copied) >= 2 && copied[0] == "-n" && copied[1] == "delete" {
			f.routeDeleted = true
		}
		return "", "", nil
	case "/usr/bin/security":
		if len(copied) > 0 && copied[0] == "find-certificate" {
			return f.keychainPEM, "", nil
		}
		return "", "", nil
	default:
		return "", "", nil
	}
}

func (f *fakeSys) ReadFile(path string) ([]byte, error) {
	data, ok := f.files[path]
	if !ok {
		return nil, os.ErrNotExist
	}
	return append([]byte{}, data...), nil
}

func (f *fakeSys) WriteFile(path string, data []byte, _ os.FileMode) error {
	if f.files == nil {
		f.files = map[string][]byte{}
	}
	f.files[path] = append([]byte{}, data...)
	f.calls = append(f.calls, recorded{op: "write", name: path, data: string(data)})
	return nil
}

func (f *fakeSys) Remove(path string) error {
	f.calls = append(f.calls, recorded{op: "remove", name: path})
	delete(f.files, path)
	if _, ok := f.dirs[path]; ok {
		prefix := path + "/"
		for name := range f.files {
			if strings.HasPrefix(name, prefix) {
				return errors.New("directory not empty")
			}
		}
		delete(f.dirs, path)
	}
	return nil
}

func (f *fakeSys) RemoveAll(path string) error {
	f.calls = append(f.calls, recorded{op: "removeall", name: path})
	delete(f.dirs, path)
	prefix := path + "/"
	for name := range f.files {
		if name == path || strings.HasPrefix(name, prefix) {
			delete(f.files, name)
		}
	}
	return nil
}

func (f *fakeSys) Lstat(path string) (FileState, error) {
	if state, ok := f.fileStates[path]; ok {
		return state, nil
	}
	if _, ok := f.links[path]; ok {
		return FileState{Mode: os.ModeSymlink | 0o777, Symlink: true}, nil
	}
	if _, ok := f.files[path]; ok {
		return FileState{Mode: 0o644}, nil
	}
	if _, ok := f.dirs[path]; ok {
		return FileState{Mode: os.ModeDir | 0o755, Dir: true}, nil
	}
	return FileState{}, os.ErrNotExist
}

func sameArgs(got, want []string) bool {
	if len(got) != len(want) {
		return false
	}
	for i := range got {
		if got[i] != want[i] {
			return false
		}
	}
	return true
}

func joinedArgs(sys *fakeSys) []string {
	var all []string
	for _, call := range sys.calls {
		all = append(all, call.args...)
	}
	return all
}

func sawRun(sys *fakeSys, name string, args []string) bool {
	for _, call := range sys.calls {
		if call.op == "run" && call.name == name && sameArgs(call.args, args) {
			return true
		}
	}
	return false
}

func sawRemove(sys *fakeSys, path string) bool {
	for _, call := range sys.calls {
		if call.op == "remove" && call.name == path {
			return true
		}
	}
	return false
}

func sawRemoveAll(sys *fakeSys, path string) bool {
	for _, call := range sys.calls {
		if call.op == "removeall" && call.name == path {
			return true
		}
	}
	return false
}

func hasSubcommand(args []string, name string) bool {
	for _, arg := range args {
		if arg == name {
			return true
		}
	}
	return false
}

// io is referenced by the Elevate signature through the method set.
var _ System = (*fakeSys)(nil)
