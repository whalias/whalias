#!/bin/sh
# Exercises the release helper's WireGuard version picker and the Engine JSON
# formatter. Installs nothing, does not run the helper, and does not talk to Docker.
set -u

PATH=/usr/bin:/bin:/usr/sbin:/sbin
export PATH

here=$(CDPATH= cd -- "$(/usr/bin/dirname "$0")" && pwd)
HELPER="$here/helper.sh"
PLIST="$here/dev.whalias.tunnel.plist"
nfail=0

ok() { printf 'ok   %s\n' "$*"; }
bad() {
	printf 'FAIL %s\n' "$*"
	nfail=$((nfail + 1))
}

extract() {
	file=$1
	shift
	for fn in "$@"; do
		/usr/bin/awk -v fn="$fn" '
			$0 == fn "() {" { p = 1 }
			p { print }
			p && $0 == "}" { exit }
		' "$file"
	done
}

code=$(/usr/bin/grep -hv '^[[:space:]]*#' "$HELPER")
absent() {
	if printf '%s\n' "$code" | /usr/bin/grep -Eq -- "$1"; then
		return 1
	fi
	return 0
}

printf '%s\n' '--- syntax and plist'
if /bin/sh -n "$HELPER"; then ok "sh -n helper.sh"; else bad "sh -n helper.sh"; fi
if /bin/sh -n "$0"; then ok "sh -n wgselect_test.sh"; else bad "sh -n wgselect_test.sh"; fi
if /usr/bin/plutil -lint -s "$PLIST"; then ok "plutil -lint plist"; else bad "plutil -lint plist"; fi

pv() { /usr/libexec/PlistBuddy -c "Print :$1" "$PLIST" 2>/dev/null; }
if [ "$(pv Label)" = "dev.whalias.tunnel" ]; then ok "Label"; else bad "Label $(pv Label)"; fi
if [ "$(pv KeepAlive)" = "false" ]; then ok "KeepAlive false"; else bad "KeepAlive"; fi
if [ "$(pv RunAtLoad)" = "true" ]; then ok "RunAtLoad true"; else bad "RunAtLoad"; fi
if [ "$(pv AbandonProcessGroup)" = "false" ]; then ok "AbandonProcessGroup false"; else bad "AbandonProcessGroup"; fi
if [ "$(pv ProgramArguments:0) $(pv ProgramArguments:1)" = "/bin/sh /usr/local/libexec/whalias/helper.sh" ]; then
	ok "ProgramArguments"
else
	bad "ProgramArguments"
fi
if [ "$(pv AssociatedBundleIdentifiers:0)" = "dev.whalias.app" ]; then
	ok "AssociatedBundleIdentifiers"
else
	bad "AssociatedBundleIdentifiers"
fi
if pv UserName >/dev/null 2>&1; then bad "UserName is set"; else ok "no UserName"; fi
if pv GroupName >/dev/null 2>&1; then bad "GroupName is set"; else ok "no GroupName"; fi

printf '%s\n' '--- source'
if absent '(^|[^[:alnum:]_-])(kill|killall|pkill)([^[:alnum:]_-]|$)'; then ok "no kill"; else bad "kill present"; fi
if absent 'Docker\.app|desktop-linux|context inspect'; then ok "no Docker.app or desktop-linux inspect"; else bad "docker desktop path present"; fi
if absent 'command -v |which |type docker|type wg'; then ok "no PATH lookup"; else bad "PATH lookup present"; fi
if /usr/bin/grep -Fq 'WG_SEARCH_DIRS="/opt/homebrew/bin /usr/local/bin /usr/local/libexec/whalias"' "$HELPER"; then
	ok "candidate order"
else
	bad "candidate order"
fi
if /usr/bin/grep -Fq 'WGGO_SNAPSHOT_FLOOR=20250522' "$HELPER" && /usr/bin/grep -Fq 'WG_SNAPSHOT_FLOOR=20260223' "$HELPER"; then
	ok "snapshot floors"
else
	bad "snapshot floors"
fi
if /usr/bin/grep -Fq 'STABLE_NET="10.254.253.0/24"' "$HELPER" && /usr/bin/grep -Fq '/sbin/route -n add -net "$STABLE_NET" -interface "$iface"' "$HELPER"; then
	ok "stable route"
else
	bad "stable route"
fi
if /usr/bin/grep -Fq '"$WGGO_BIN" -f utun' "$HELPER" && /usr/bin/grep -Eq '^[[:space:]]*export WG_TUN_NAME_FILE$' "$HELPER"; then
	ok "wireguard-go -f utun"
else
	bad "wireguard-go invocation"
fi
if /usr/bin/grep -Fq '/bin/rm -f "/var/run/wireguard/${name}.sock"' "$HELPER"; then
	ok "socket unlink teardown"
else
	bad "socket unlink teardown"
fi
if /usr/bin/grep -Fq 'APP_PATH_FILE="/var/lib/whalias/app.path"' "$HELPER"; then
	ok "app path file"
else
	bad "app path file"
fi
if /usr/bin/grep -Fxq 'PATH=/usr/bin:/bin:/usr/sbin:/sbin' "$HELPER" && /usr/bin/grep -Fxq 'LC_ALL=C' "$HELPER" && \
   /usr/bin/grep -Fxq 'TMPDIR=/tmp' "$HELPER" && /usr/bin/grep -Fxq 'export PATH LC_ALL TMPDIR' "$HELPER"; then
	ok "PATH, LC_ALL, and TMPDIR pinned"
else
	bad "PATH, LC_ALL, or TMPDIR not pinned"
fi
if absent '"\$\{(tmp|out)\}\.|"\$(tmp|out)\.'; then
	ok "no temp names derived from a /tmp file"
else
	bad "a temp name is derived from a /tmp file"
fi
if /usr/bin/grep -Fxq 'ENGINE_CODE=000' "$HELPER"; then ok "ENGINE_CODE initialized"; else bad "ENGINE_CODE not initialized"; fi
if absent 'app_bundle_present'; then ok "no two-state bundle check"; else bad "app_bundle_present still used"; fi
if /usr/bin/grep -Fq 'gone) uninstall_self ;;' "$HELPER" && absent '\*\) uninstall_self'; then
	ok "uninstall requires explicit gone state"
else
	bad "uninstall triggers on wildcard state"
fi

printf '%s\n' '--- version picker'
tmp=$(/usr/bin/mktemp -d "${TMPDIR:-/tmp}/whalias-wgselect.XXXXXX")
homebrew="$tmp/opt/homebrew/bin"
usrlocal="$tmp/usr/local/bin"
libexec="$tmp/libexec/whalias"

write_go() {
	dir=$1
	ver=$2
	rc=$3
	/bin/mkdir -p "$dir"
	/bin/cat >"$dir/wireguard-go" <<EOF
#!/bin/sh
printf '%s\n' '$ver'
printf '\n'
printf '%s\n' 'Userspace WireGuard daemon for darwin-arm64.'
exit $rc
EOF
	/bin/chmod 755 "$dir/wireguard-go"
}

write_wg() {
	dir=$1
	ver=$2
	rc=$3
	/bin/mkdir -p "$dir"
	/bin/cat >"$dir/wg" <<EOF
#!/bin/sh
printf '%s\n' '$ver'
exit $rc
EOF
	/bin/chmod 755 "$dir/wg"
}

(
	eval "$(extract "$HELPER" log parse_wggo_snapshot parse_wg_snapshot read_version_line root_binary_ok mode_is_gw_writable select_wireguard_pair fallback_wg_bin)"
	WGGO_SNAPSHOT_FLOOR=20250522
	WG_SNAPSHOT_FLOOR=20260223
	WG_LIBEXEC_DIR=/usr/local/libexec/whalias
	: >"$tmp/result"

	snap=$(parse_wggo_snapshot "wireguard-go v0.0.20250522") || snap=""
	[ "$snap" = "20250522" ] || { printf 'FAIL parse equal wireguard-go\n'; exit 1; }
	snap=$(parse_wg_snapshot "wireguard-tools v1.0.20260223 - https://git.zx2c4.com/wireguard-tools/") || snap=""
	[ "$snap" = "20260223" ] || { printf 'FAIL parse equal wg\n'; exit 1; }
	if parse_wggo_snapshot "wireguard-go v0.0.202505221" >/dev/null 2>&1; then
		printf 'FAIL nine-digit snapshot parsed\n'
		exit 1
	fi
	if parse_wggo_snapshot "wireguard-tools v1.0.20260223 - https://git.zx2c4.com/wireguard-tools/" >/dev/null 2>&1; then
		printf 'FAIL wg line parsed as wireguard-go\n'
		exit 1
	fi
	multiline=$(printf 'wireguard-go v0.0.20250522\nwireguard-go v0.0.20250523')
	if parse_wggo_snapshot "$multiline" >/dev/null 2>&1; then
		printf 'FAIL multiline snapshot parsed\n'
		exit 1
	fi

	# Older Homebrew pair, no /usr/local pair, floor pair in the libexec slot.
	write_go "$homebrew" "wireguard-go v0.0.20250521" 0
	write_wg "$homebrew" "wireguard-tools v1.0.20260222 - https://git.zx2c4.com/wireguard-tools/" 0
	write_go "$usrlocal" "wireguard-go v0.0.20250522" 0
	write_go "$libexec" "wireguard-go v0.0.20250522" 0
	write_wg "$libexec" "wireguard-tools v1.0.20260223 - https://git.zx2c4.com/wireguard-tools/" 0
	WG_SEARCH_DIRS="$homebrew $usrlocal $libexec"
	WGGO_BIN=""
	WG_BIN=""
	if select_wireguard_pair; then
		[ "$WGGO_BIN" = "$libexec/wireguard-go" ] && [ "$WG_BIN" = "$libexec/wg" ] || {
			printf 'FAIL older pair did not fall through to libexec slot: %s %s\n' "$WGGO_BIN" "$WG_BIN"
			exit 1
		}
	else
		printf 'FAIL libexec-slot pair was rejected\n'
		exit 1
	fi

	# Equal pair in the first directory wins over a newer later pair.
	write_go "$homebrew" "wireguard-go v0.0.20250522" 0
	write_wg "$homebrew" "wireguard-tools v1.0.20260223 - https://git.zx2c4.com/wireguard-tools/" 0
	write_wg "$usrlocal" "wireguard-tools v1.0.20260301 - https://git.zx2c4.com/wireguard-tools/" 0
	write_go "$libexec" "wireguard-go v0.0.20260101" 0
	write_wg "$libexec" "wireguard-tools v1.0.20260301 - https://git.zx2c4.com/wireguard-tools/" 0
	WGGO_BIN=""
	WG_BIN=""
	if select_wireguard_pair; then
		[ "$WGGO_BIN" = "$homebrew/wireguard-go" ] && [ "$WG_BIN" = "$homebrew/wg" ] || {
			printf 'FAIL equal pair was not chosen: %s %s\n' "$WGGO_BIN" "$WG_BIN"
			exit 1
		}
	else
		printf 'FAIL equal pair was rejected\n'
		exit 1
	fi

	# Newer pair in the first directory is accepted.
	write_go "$homebrew" "wireguard-go v0.0.20260101" 0
	write_wg "$homebrew" "wireguard-tools v1.0.20260301 - https://git.zx2c4.com/wireguard-tools/" 0
	WGGO_BIN=""
	WG_BIN=""
	if select_wireguard_pair; then
		[ "$WGGO_BIN" = "$homebrew/wireguard-go" ] || {
			printf 'FAIL newer pair was not chosen: %s\n' "$WGGO_BIN"
			exit 1
		}
	else
		printf 'FAIL newer pair was rejected\n'
		exit 1
	fi

	# Mismatched first pair, failing second pair, floor pair in the libexec slot.
	write_go "$homebrew" "wireguard-go v0.0.20260101" 0
	write_wg "$homebrew" "wireguard-tools v1.0.20260222 - https://git.zx2c4.com/wireguard-tools/" 0
	write_go "$usrlocal" "not a version" 0
	write_wg "$usrlocal" "wireguard-tools v1.0.20260301 - https://git.zx2c4.com/wireguard-tools/" 1
	write_go "$libexec" "wireguard-go v0.0.20250522" 0
	write_wg "$libexec" "wireguard-tools v1.0.20260223 - https://git.zx2c4.com/wireguard-tools/" 0
	WGGO_BIN=""
	WG_BIN=""
	if select_wireguard_pair; then
		[ "$WGGO_BIN" = "$libexec/wireguard-go" ] || {
			printf 'FAIL mismatched pair did not fall through: %s\n' "$WGGO_BIN"
			exit 1
		}
	else
		printf 'FAIL fallthrough pair was rejected\n'
		exit 1
	fi

	# A directory named wg in an earlier search dir must be skipped by fallback_wg_bin.
	dirtrap="$tmp/dirtrap"
	/bin/mkdir -p "$dirtrap/wg" "$dirtrap/wireguard-go"
	WG_SEARCH_DIRS="$dirtrap $libexec"
	WG_BIN=""
	if fallback_wg_bin; then
		[ "$WG_BIN" = "$libexec/wg" ] || {
			printf 'FAIL fallback_wg_bin selected directory or wrong wg: %s\n' "$WG_BIN"
			exit 1
		}
	else
		printf 'FAIL fallback_wg_bin did not fall through past directory\n'
		exit 1
	fi
	printf 'ok   version picker\n'
)

picker_rc=$?
if [ "$picker_rc" -ne 0 ]; then
	bad "version picker"
else
	ok "version picker"
fi

printf '%s\n' '--- inspect formatter'
js="$tmp/inspect.js"
/usr/bin/awk '
	index($0, "<<'\''END_INSPECT_JS'\''") { p = 1; next }
	$0 == "END_INSPECT_JS" && p { exit }
	p { print }
' "$HELPER" >"$js"
if [ ! -s "$js" ]; then
	bad "could not extract inspect formatter"
else
	/bin/cat >"$tmp/inspect.json" <<'EOF'
{
  "Id": "612fa0d10259a7c83317241d6eca2e0f33bad01a6fdeac1ea232d2181280e1bd",
  "Name": "/whalias",
  "State": {"Running": true},
  "Mounts": [
    {"Type": "bind", "Source": "/private/var/lib/whalias/keys", "Destination": "/keys"}
  ],
  "NetworkSettings": {
    "Ports": {
      "51820/udp": [{"HostIp": "127.0.0.1", "HostPort": "54321"}, {"HostIp": "0.0.0.0", "HostPort": "9"}],
      "5387/udp": null
    }
  }
}
EOF
	state=$(/usr/bin/osascript -l JavaScript "$js" "$tmp/inspect.json" state "")
	mounts=$(/usr/bin/osascript -l JavaScript "$js" "$tmp/inspect.json" mounts "")
	port=$(/usr/bin/osascript -l JavaScript "$js" "$tmp/inspect.json" port "51820/udp")
	want_id="612fa0d10259a7c83317241d6eca2e0f33bad01a6fdeac1ea232d2181280e1bd true /whalias"
	if [ "$state" = "$want_id" ]; then ok "inspect state"; else bad "inspect state [$state]"; fi
	if printf '%s\n' "$mounts" | /usr/bin/grep -Fxq '/keys	bind	/private/var/lib/whalias/keys'; then
		ok "inspect mounts"
	else
		bad "inspect mounts"
	fi
	if printf '%s\n' "$port" | /usr/bin/grep -Fxq '127.0.0.1:54321'; then
		ok "inspect port"
	else
		bad "inspect port"
	fi
	/bin/cat >"$tmp/nullport.json" <<'EOF'
{
  "Id": "612fa0d10259a7c83317241d6eca2e0f33bad01a6fdeac1ea232d2181280e1bd",
  "Name": "/whalias",
  "State": {"Running": false},
  "NetworkSettings": {"Ports": {"51820/udp": null}}
}
EOF
	nullport=$(/usr/bin/osascript -l JavaScript "$js" "$tmp/nullport.json" port "51820/udp")
	want_down="612fa0d10259a7c83317241d6eca2e0f33bad01a6fdeac1ea232d2181280e1bd false /whalias"
	if [ "$nullport" = "$want_down" ]; then ok "null port"; else bad "null port [$nullport]"; fi
	/bin/cat >"$tmp/role.json" <<'EOF'
{
  "Config": {"Labels": {"dev.whalias.role": "controller"}},
  "Driver": "bridge",
  "Internal": false
}
EOF
	role=$(/usr/bin/osascript -l JavaScript "$js" "$tmp/role.json" role "")
	network=$(/usr/bin/osascript -l JavaScript "$js" "$tmp/role.json" network "")
	tab=$(printf '\t')
	if [ "$role" = controller ]; then ok "inspect role"; else bad "inspect role [$role]"; fi
	if [ "$network" = "bridge${tab}false" ]; then ok "inspect network"; else bad "inspect network [$network]"; fi
	/bin/cat >"$tmp/norole.json" <<'EOF'
{"Config": {"Labels": {}}, "Driver": "overlay", "Internal": true}
EOF
	norole=$(/usr/bin/osascript -l JavaScript "$js" "$tmp/norole.json" role "")
	overlay=$(/usr/bin/osascript -l JavaScript "$js" "$tmp/norole.json" network "")
	if [ -z "$norole" ]; then ok "missing role"; else bad "missing role [$norole]"; fi
	if [ "$overlay" = "overlay${tab}true" ]; then ok "internal network"; else bad "internal network [$overlay]"; fi
fi

# Each group below runs helper functions in a subshell, because they assign
# globals such as tmp. A group prints its own lines and exits 1 on any failure.
group() {
	if [ "$1" -eq 0 ]; then ok "$2"; else bad "$2"; fi
}

printf '%s\n' '--- version reader temp files'
(
	eval "$(extract "$HELPER" read_version_line)"
	vt="$tmp/vtmp"
	/bin/mkdir -p "$vt"
	TMPDIR=$vt
	f=0
	write_wg "$tmp/vbin" "wireguard-tools v1.0.20260223 - https://git.zx2c4.com/wireguard-tools/" 0
	line=$(read_version_line "$tmp/vbin/wg") || line=""
	if [ "$line" = "wireguard-tools v1.0.20260223 - https://git.zx2c4.com/wireguard-tools/" ]; then
		printf 'ok   version line read\n'
	else
		printf 'FAIL version line [%s]\n' "$line"
		f=1
	fi
	left=$(/bin/ls -A "$vt")
	if [ -z "$left" ]; then
		printf 'ok   version reader left nothing in TMPDIR\n'
	else
		printf 'FAIL version reader left %s\n' "$left"
		f=1
	fi
	exit "$f"
)
group $? "version reader temp files"

printf '%s\n' '--- app.path'
(
	eval "$(extract "$HELPER" parse_app_path read_app_bundle_path bundle_dir_state app_bundle_state mode_is_gw_writable)"
	f=0
	accept() {
		got=$(printf "$1" | parse_app_path) || got="<rejected>"
		if [ "$got" = "$2" ]; then
			printf 'ok   accept %s\n' "$3"
		else
			printf 'FAIL accept %s [%s]\n' "$3" "$got"
			f=1
		fi
	}
	reject() {
		if got=$(printf "$1" | parse_app_path); then
			printf 'FAIL reject %s [%s]\n' "$2" "$got"
			f=1
		else
			printf 'ok   reject %s\n' "$2"
		fi
	}
	accept '/Applications/Whalias.app\n' /Applications/Whalias.app "one line"
	accept '/Applications/Whalias.app' /Applications/Whalias.app "no final newline"
	accept '/Users/me/Applications/Whalias Beta.app\n' "/Users/me/Applications/Whalias Beta.app" "space in name"
	reject '' "empty file"
	reject '\n' "empty line"
	reject '/Applications/Whalias.app\n/tmp/Evil.app\n' "two paths"
	reject '/Applications/Whalias.app\n\n' "trailing blank line"
	reject 'Applications/Whalias.app\n' "relative path"
	reject ' /Applications/Whalias.app\n' "leading space"
	reject '/Applications/Whalias.app \n' "trailing space"
	reject '/Applications/Whalias.app/\n' "trailing slash"
	reject '/Applications/Whalias\n' "no .app"
	reject '/.app\n' "root dot-app"
	reject '/Applications/.app\n' "empty bundle name"
	reject '/Applications/../tmp/Whalias.app\n' "dot-dot component"
	reject '/Applications//Whalias.app\n' "empty component"
	reject '/Applications/./Whalias.app\n' "dot component"
	reject '/Applications/Whalias.app\r\n' "carriage return"
	reject '/Applica\ttions/Whalias.app\n' "tab"

	for m in 644 600 444 0644 755; do
		if mode_is_gw_writable "$m"; then printf 'FAIL mode %s treated as writable\n' "$m"; f=1; fi
	done
	for m in 664 646 666 0620 777 ''; do
		if ! mode_is_gw_writable "$m"; then printf 'FAIL mode [%s] treated as safe\n' "$m"; f=1; fi
	done
	[ "$f" -eq 0 ] && printf 'ok   app.path mode check\n'

	b="$tmp/bundles"
	/bin/mkdir -p "$b/Whalias.app" "$b/locked/Whalias.app"
	: >"$b/File.app"
	/bin/ln -s "$b/Whalias.app" "$b/LinkDir.app"
	/bin/ln -s "$b/File.app" "$b/LinkFile.app"
	/bin/ln -s "$b/Missing.app" "$b/Dangling.app"
	state() {
		got=$(bundle_dir_state "$1")
		if [ "$got" = "$2" ]; then
			printf 'ok   bundle %s is %s\n' "$3" "$2"
		else
			printf 'FAIL bundle %s is %s, want %s\n' "$3" "$got" "$2"
			f=1
		fi
	}
	state "$b/Whalias.app" present "directory"
	state "$b/LinkDir.app" present "symlink to directory"
	state "$b/Missing.app" gone "missing"
	state "$b/File.app" gone "plain file"
	state "$b/LinkFile.app" gone "symlink to file"
	state "$b/File.app/Whalias.app" gone "under a file"
	state "$b/Dangling.app" gone "dangling symlink"
	if [ "$(/usr/bin/id -u)" -ne 0 ]; then
		/bin/chmod 000 "$b/locked"
		state "$b/locked/Whalias.app" unknown "behind a refused lookup"
		/bin/chmod 700 "$b/locked"
		APP_PATH_FILE="$b/missing.app.path"
		[ "$(app_bundle_state)" = "gone" ] && printf 'ok   missing app.path is gone\n' || { printf 'FAIL missing app.path\n'; f=1; }
		printf '%s\n' "$b/Whalias.app" >"$b/user-owned.app.path"
		APP_PATH_FILE="$b/user-owned.app.path"
		[ "$(app_bundle_state)" = "gone" ] && printf 'ok   non-root app.path is gone\n' || { printf 'FAIL non-root app.path\n'; f=1; }
	fi
	exit "$f"
)
group $? "app.path"

printf '%s\n' '--- CA match'
(
	eval "$(extract "$HELPER" single_pem_cert cert_is_whalias cert_sha256_hex split_pem_certs)"
	c="$tmp/certs"
	/bin/mkdir -p "$c"
	f=0
	mk() {
		/usr/bin/openssl req -x509 -newkey rsa:2048 -nodes -keyout "$c/$1.key" -out "$c/$1.pem" \
			-days 1 -subj "$2" >/dev/null 2>&1
	}
	mk ours "/O=Whalias/CN=Whalias"
	mk other_org "/O=Someone Else/CN=Whalias"
	mk dev "/O=Whalias/CN=Whalias Dev"
	mk other_ca "/O=Other CA/CN=Other Root"
	/usr/bin/openssl req -new -newkey rsa:2048 -nodes -keyout "$c/issued.key" -out "$c/issued.csr" \
		-subj "/O=Whalias/CN=Whalias" >/dev/null 2>&1
	/usr/bin/openssl x509 -req -in "$c/issued.csr" -CA "$c/other_ca.pem" -CAkey "$c/other_ca.key" \
		-CAcreateserial -out "$c/issued.pem" -days 1 >/dev/null 2>&1
	if cert_is_whalias "$c/ours.pem"; then printf 'ok   Whalias root matches\n'; else printf 'FAIL Whalias root not matched\n'; f=1; fi
	for n in other_org dev issued; do
		if cert_is_whalias "$c/$n.pem"; then printf 'FAIL %s matched\n' "$n"; f=1; else printf 'ok   %s left alone\n' "$n"; fi
	done
	hex=$(cert_sha256_hex "$c/ours.pem") || hex=""
	want=$(/usr/bin/openssl x509 -in "$c/ours.pem" -outform DER | /usr/bin/shasum -a 256 | /usr/bin/awk '{ print toupper($1) }')
	if [ -n "$hex" ] && [ "$hex" = "$want" ]; then printf 'ok   SHA-256 fingerprint\n'; else printf 'FAIL fingerprint [%s] want [%s]\n' "$hex" "$want"; f=1; fi
	/bin/cat "$c/other_org.pem" "$c/ours.pem" >"$c/all.pem"
	if single_pem_cert "$c/ours.pem"; then printf 'ok   single PEM cert accepted\n'; else printf 'FAIL single PEM cert rejected\n'; f=1; fi
	if single_pem_cert "$c/all.pem"; then printf 'FAIL multi-cert PEM bundle accepted\n'; f=1; else printf 'ok   multi-cert PEM bundle rejected\n'; fi
	/bin/mkdir -p "$c/split"
	split_pem_certs "$c/all.pem" "$c/split"
	if [ "$(/bin/ls "$c/split" | /usr/bin/tr '\n' ' ')" = "cert.1 cert.2 " ] && \
	   /usr/bin/cmp -s "$c/split/cert.1" "$c/other_org.pem" && /usr/bin/cmp -s "$c/split/cert.2" "$c/ours.pem"; then
		printf 'ok   split certificates stay in the given directory\n'
	else
		printf 'FAIL split certificates\n'
		f=1
	fi
	exit "$f"
)
group $? "CA match"

printf '%s\n' '--- hosts block'
(
	eval "$(extract "$HELPER" log remove_hosts_block)"
	HOSTS_BEGIN="# BEGIN Whalias"
	HOSTS_END="# END Whalias"
	h="$tmp/hosts"
	/bin/mkdir -p "$h"
	TMPDIR=$h
	f=0
	HOSTS_FILE="$h/paired"
	printf '127.0.0.1 localhost\n# BEGIN Whalias\n10.254.253.5 web.wha.internal\n# END Whalias\n::1 localhost\n' >"$HOSTS_FILE"
	/bin/chmod 0644 "$HOSTS_FILE"
	remove_hosts_block 2>/dev/null
	if [ "$(/bin/cat "$HOSTS_FILE")" = "$(printf '127.0.0.1 localhost\n::1 localhost')" ]; then
		printf 'ok   paired block removed, other lines kept\n'
	else
		printf 'FAIL paired block\n'
		f=1
	fi
	if [ "$(/usr/bin/stat -f '%Mp%Lp' "$HOSTS_FILE")" = "0644" ]; then
		printf 'ok   hosts file mode preserved\n'
	else
		printf 'FAIL hosts file mode changed to %s\n' "$(/usr/bin/stat -f '%Mp%Lp' "$HOSTS_FILE")"
		f=1
	fi
	HOSTS_FILE="$h/unpaired"
	printf '127.0.0.1 localhost\n# BEGIN Whalias\n10.254.253.5 web.wha.internal\n' >"$HOSTS_FILE"
	before=$(/bin/cat "$HOSTS_FILE")
	remove_hosts_block 2>/dev/null
	if [ "$(/bin/cat "$HOSTS_FILE")" = "$before" ]; then
		printf 'ok   unpaired block left unchanged\n'
	else
		printf 'FAIL unpaired block was rewritten\n'
		f=1
	fi
	HOSTS_FILE="$h/reversed"
	printf '127.0.0.1 localhost\n# END Whalias\n# BEGIN Whalias\n' >"$HOSTS_FILE"
	before=$(/bin/cat "$HOSTS_FILE")
	remove_hosts_block 2>/dev/null
	if [ "$(/bin/cat "$HOSTS_FILE")" = "$before" ]; then
		printf 'ok   reversed markers left unchanged\n'
	else
		printf 'FAIL reversed markers were rewritten\n'
		f=1
	fi
	HOSTS_FILE="$h/lookalike"
	printf '127.0.0.1 localhost\n# BEGIN Whalias extra\n10.0.0.1 keep.me\n# END Whalias\n' >"$HOSTS_FILE"
	before=$(/bin/cat "$HOSTS_FILE")
	remove_hosts_block 2>/dev/null
	if [ "$(/bin/cat "$HOSTS_FILE")" = "$before" ]; then
		printf 'ok   only the exact BEGIN line opens a block\n'
	else
		printf 'FAIL a lookalike BEGIN line opened a block\n'
		f=1
	fi
	stray=$(/bin/ls -A "$h" | /usr/bin/grep '^\.whalias-hosts\.' || true)
	if [ -z "$stray" ]; then
		printf 'ok   no hosts temp files left behind\n'
	else
		printf 'FAIL stray hosts temp files: %s\n' "$stray"
		f=1
	fi
	exit "$f"
)
group $? "hosts block"

printf '%s\n' '--- engine http and uninstall'
(
	eval "$(extract "$HELPER" log mode_is_gw_writable socket_url_ok read_docker_host engine_cleanup engine_http engine_open engine_remove_whalias)"
	f=0
	et="$tmp/etmp"
	/bin/mkdir -p "$et"
	TMPDIR=$et
	ENGINE_SOCK="$tmp/no-such-docker.sock"
	ENGINE_BODY=""
	ENGINE_CODE=200
	if engine_http GET /version; then
		printf 'FAIL engine_http succeeded on missing socket\n'
		f=1
	else
		if [ "$ENGINE_CODE" = 000 ] && [ -z "$ENGINE_BODY" ] && [ -z "$(/bin/ls -A "$et")" ]; then
			printf 'ok   failed engine_http resets code and cleans temp file\n'
		else
			printf 'FAIL failed engine_http code=%s body=%s left=%s\n' "$ENGINE_CODE" "$ENGINE_BODY" "$(/bin/ls -A "$et")"
			f=1
		fi
	fi

	# Stale ENGINE_CODE must reset to 000 even when mktemp fails before curl runs.
	TMPDIR="$tmp/no-such-tmpdir"
	ENGINE_CODE=200
	if engine_http DELETE /v1.45/volumes/whalias-data 2>/dev/null; then
		printf 'FAIL engine_http succeeded when mktemp failed\n'
		f=1
	elif [ "$ENGINE_CODE" = 000 ]; then
		printf 'ok   mktemp failure resets ENGINE_CODE to 000\n'
	else
		printf 'FAIL mktemp failure left stale ENGINE_CODE=%s\n' "$ENGINE_CODE"
		f=1
	fi

	# Uninstall without an engine reports all three objects as left without calling engine_http.
	TMPDIR=$et
	engine_http() {
		printf 'FAIL engine_http called with no recorded socket\n' >&2
		ENGINE_CODE=000
		return 1
	}
	HOSTFILE="$tmp/no-such-docker.host"
	CONTAINER=whalias
	VOLUME=whalias-data
	ENGINE_BODY=""
	ENGINE_CODE=000
	uninstalling=0
	msg=$(engine_remove_whalias 2>&1)
	rc=$?
	case "$rc:$msg" in
	*FAIL*) printf '%s\n' "$msg"; f=1 ;;
	0:*"Docker did not answer. The whalias container, bridge, and volume were left.") printf 'ok   unreachable engine reported as left\n' ;;
	*) printf 'FAIL unreachable engine [%s] rc=%s\n' "$msg" "$rc"; f=1 ;;
	esac
	exit "$f"
)
group $? "engine http and uninstall"

printf '%s\n' '--- labelled uninstall'
(
	eval "$(extract "$HELPER" log engine_cleanup engine_remove_whalias)"
	eval "$(/usr/bin/awk '
		$0 == "format_inspect() {" { p = 1 }
		p { print }
		p && seen && $0 == "}" { exit }
		p && $0 == "END_INSPECT_JS" { seen = 1 }
	' "$HELPER")"
	f=0
	et="$tmp/etmp2"
	/bin/mkdir -p "$et"
	TMPDIR=$et
	calls="$tmp/engine-calls"
	CONTAINER=whalias
	VOLUME=whalias-data
	ENGINE_API=1.47
	ENGINE_BODY=""
	ENGINE_CODE=000
	uninstalling=0
	engine_open() { return 0; }
	engine_http() {
		printf '%s %s\n' "$1" "$2" >>"$calls"
		ENGINE_CODE=200
		engine_cleanup
		ENGINE_BODY=$(/usr/bin/mktemp "${TMPDIR:-/tmp}/whalias-engine.XXXXXX") || return 1
		case "$1 $2" in
		"GET /v${ENGINE_API}/containers/${CONTAINER}/json")
			printf '%s' "$CTR_JSON" >"$ENGINE_BODY"
			;;
		"GET /v${ENGINE_API}/networks/${CONTAINER}")
			if [ -n "$NET_JSON" ]; then
				printf '%s' "$NET_JSON" >"$ENGINE_BODY"
			else
				ENGINE_CODE=404
			fi
			;;
		*)
			ENGINE_CODE=204
			;;
		esac
		return 0
	}
	labelled='{"Id":"abc","Name":"/whalias","State":{"Running":true},"Config":{"Labels":{"dev.whalias.role":"controller"}}}'
	unlabelled='{"Id":"abc","Name":"/whalias","State":{"Running":true},"Config":{"Labels":{"dev.whalias.role":"web"}}}'
	bridge='{"Driver":"bridge","Internal":false,"Containers":{}}'
	overlay='{"Driver":"overlay","Internal":false,"Containers":{}}'

	: >"$calls"
	CTR_JSON=$unlabelled
	NET_JSON=
	msg=$(engine_remove_whalias 2>&1)
	if printf '%s\n' "$msg" | /usr/bin/grep -q 'without the dev.whalias.role=controller label' \
		&& ! /usr/bin/grep -q "DELETE /v${ENGINE_API}/containers/" "$calls"; then
		printf 'ok   unlabelled container was left\n'
	else
		printf 'FAIL unlabelled container [%s] calls:\n' "$msg"
		/bin/cat "$calls"
		f=1
	fi

	: >"$calls"
	CTR_JSON=$labelled
	NET_JSON=$bridge
	msg=$(engine_remove_whalias 2>&1)
	if /usr/bin/grep -q "DELETE /v${ENGINE_API}/containers/${CONTAINER}" "$calls" \
		&& /usr/bin/grep -q "DELETE /v${ENGINE_API}/networks/${CONTAINER}" "$calls" \
		&& /usr/bin/grep -q "DELETE /v${ENGINE_API}/volumes/${VOLUME}" "$calls"; then
		printf 'ok   labelled controller and bridge were removed\n'
	else
		printf 'FAIL labelled removal [%s] calls:\n' "$msg"
		/bin/cat "$calls"
		f=1
	fi

	: >"$calls"
	CTR_JSON=$labelled
	NET_JSON=$overlay
	msg=$(engine_remove_whalias 2>&1)
	if printf '%s\n' "$msg" | /usr/bin/grep -q 'not an ordinary bridge' \
		&& /usr/bin/grep -q "DELETE /v${ENGINE_API}/containers/${CONTAINER}" "$calls" \
		&& ! /usr/bin/grep -q "DELETE /v${ENGINE_API}/networks/" "$calls"; then
		printf 'ok   overlay network was left\n'
	else
		printf 'FAIL overlay network [%s] calls:\n' "$msg"
		/bin/cat "$calls"
		f=1
	fi
	exit "$f"
)
group $? "labelled uninstall"

printf '%s\n' '--- stable route lookup'
(
	eval "$(extract "$HELPER" parse_route_iface)"
	f=0
	net=$(printf '%s\n' 'destination: 10.254.253.0' 'mask: 255.255.255.0' 'interface: utun8' | parse_route_iface)
	host=$(printf '%s\n' 'destination: 10.254.253.1' 'interface: utun8' 'flags: <UP,HOST,DONE,WASCLONED,IFSCOPE,IFREF>' | parse_route_iface || true)
	def=$(printf '%s\n' 'destination: default' 'mask: default' 'interface: utun3' | parse_route_iface || true)
	if [ "$net" = utun8 ]; then printf 'ok   network route names its utun\n'; else printf 'FAIL network route [%s]\n' "$net"; f=1; fi
	if [ -z "$host" ]; then printf 'ok   cloned host route is not the subnet\n'; else printf 'FAIL cloned host route [%s]\n' "$host"; f=1; fi
	if [ -z "$def" ]; then printf 'ok   default route is not the subnet\n'; else printf 'FAIL default route [%s]\n' "$def"; f=1; fi
	if /usr/bin/grep -Fq 'route -n get -net 10.254.253.0/24' "$HELPER"; then
		printf 'ok   lookup asks for the network route\n'
	else
		printf 'FAIL lookup does not ask for the network route\n'
		f=1
	fi
	exit "$f"
)
group $? "stable route lookup"

/bin/rm -rf "$tmp"
if [ "$nfail" -ne 0 ]; then
	printf '%s\n' "FAILED $nfail"
	exit 1
fi
printf '%s\n' "passed"
