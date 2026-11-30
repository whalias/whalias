#!/bin/sh
# Root helper for the macOS Whalias tunnel. launchd label dev.whalias.tunnel runs
# this after Whalias.app installs it. The kernel names the utun. WG_TUN_NAME_FILE
# receives that name. The only installed route is 10.254.253.0/24. This process
# stays running after it closes the WireGuard tunnel. It opens the tunnel again
# when the controller is back, or when the app asks. KeepAlive is false, so an
# exit leaves the job down, and only that exit needs an administrator password.
#
# WireGuard binaries are chosen, in order, from /opt/homebrew/bin, /usr/local/bin,
# and /usr/local/libexec/whalias. This script does not search PATH. A pair is used
# only when both commands run, both version lines parse, and each snapshot date is
# at least the shipped floor (wireguard-go 20250522, wireguard-tools 20260223).
#
# The Docker socket is the single line in /var/lib/whalias/docker.host. This script
# talks to that socket with /usr/bin/curl. It does not open a Docker Desktop
# application and it does not inspect a Docker context.
#
# On every start, including boot, if /var/lib/whalias/app.path is missing or
# untrusted, or the recorded bundle directory does not exist, this script runs
# uninstall and then removes its own files. `helper.sh down` never uninstalls.
# app.path is a root-owned file, not group- or world-writable, holding exactly one
# line: an absolute path ending in .app. When macOS refuses the lookup instead of
# reporting the path missing, uninstall is not run. The app writes app.path before
# it bootstraps this job. A hosts-file block,
# when present, is the lines between "# BEGIN Whalias" and "# END Whalias".
#
# wireguard-go is stopped by unlinking /var/run/wireguard/<utun>.sock. This script
# does not signal that process.
set -eu

PATH=/usr/bin:/bin:/usr/sbin:/sbin
LC_ALL=C
TMPDIR=/tmp
export PATH LC_ALL TMPDIR
unset DOCKER_HOST DOCKER_CONTEXT DOCKER_CERT_PATH DOCKER_TLS_VERIFY
unset http_proxy https_proxy HTTP_PROXY HTTPS_PROXY ALL_PROXY all_proxy NO_PROXY no_proxy

LABEL="dev.whalias.tunnel"
CONTAINER="whalias"
STABLE_NET="10.254.253.0/24"
TUN_MAC="10.254.254.1"
TUN_CTR="10.254.254.2"
ALLOWED="10.254.254.2/32,10.254.253.0/24"
WG_PORT="51820"
WGGO_SNAPSHOT_FLOOR=20250522
WG_SNAPSHOT_FLOOR=20260223
WG_SEARCH_DIRS="/opt/homebrew/bin /usr/local/bin /usr/local/libexec/whalias"
WG_LIBEXEC_DIR="/usr/local/libexec/whalias"
STATE="/var/lib/whalias"
KEYDIR="/var/lib/whalias/keys"
PRIVKEY="/var/lib/whalias/mac.key"
HOSTFILE="/var/lib/whalias/docker.host"
APP_PATH_FILE="/var/lib/whalias/app.path"
DOCKER_CONFIG="/var/lib/whalias/docker-config"
export DOCKER_CONFIG
RUNDIR="/var/run/whalias"
CTRL="/var/run/whalias/ctrl"
TUN_NAME_FILE="/var/run/whalias/tun.name"
IFACE_FILE="/var/run/whalias/iface"
LOG_DIR="/var/log/whalias"
WG_LOG="/var/log/whalias/wireguard-go.log"
PLIST="/Library/LaunchDaemons/dev.whalias.tunnel.plist"
RESOLVER="/etc/resolver/wha.internal"
HOSTS_FILE="/etc/hosts"
HOSTS_BEGIN="# BEGIN Whalias"
HOSTS_END="# END Whalias"
ETC_DIR="/etc/whalias"
CLI="/usr/local/bin/whalias"
SYSKEYCHAIN="/Library/Keychains/System.keychain"
VOLUME="whalias-data"

WG_BIN=""
WGGO_BIN=""
iface=""
pid=""
cid=""
stopping=0
want_tunnel=1
control_restart=0
wait_reason=""
wait_until=0
cpub=""
uport=""
DOCKER_HOST=""
ENGINE_SOCK=""
ENGINE_API=""
ENGINE_BODY=""
ENGINE_CODE=000
uninstalling=0

# Uninstall deletes /var/log/whalias, so its messages also go to the system log.
log() {
	printf '%s %s\n' "$(/bin/date '+%Y-%m-%dT%H:%M:%S')" "$*" >&2
	if [ "${uninstalling:-0}" = 1 ]; then
		/usr/bin/logger -t "$LABEL" -- "$*" 2>/dev/null || true
	fi
}

# First line of `wireguard-go --version`. The snapshot is the eight-digit date.
parse_wggo_snapshot() {
	snap=$(printf '%s\n' "$1" | /usr/bin/sed -n 's/^wireguard-go v[0-9][0-9]*\.[0-9][0-9]*\.\([12][0-9]\{7\}\)\([^0-9].*\)\{0,1\}$/\1/p')
	case "$snap" in
	[12][0-9][0-9][0-9][0-9][0-9][0-9][0-9]) ;;
	*) return 1 ;;
	esac
	printf '%s\n' "$snap"
}

# First line of `wg --version`. The snapshot is the eight-digit date.
parse_wg_snapshot() {
	snap=$(printf '%s\n' "$1" | /usr/bin/sed -n 's/^wireguard-tools v[0-9][0-9]*\.[0-9][0-9]*\.\([12][0-9]\{7\}\)\([^0-9].*\)\{0,1\}$/\1/p')
	case "$snap" in
	[12][0-9][0-9][0-9][0-9][0-9][0-9][0-9]) ;;
	*) return 1 ;;
	esac
	printf '%s\n' "$snap"
}

# Run bin --version and print the first line. A command that does not exit 0,
# prints nothing, or does not finish is not a usable binary. A stuck command is
# left for launchd to reap with the helper; this script does not signal it.
# Both files live in a private mktemp -d directory: a name derived from a /tmp
# file would let another user plant a symlink that root then writes through.
# A stuck command's directory is kept so that name cannot be reused under it.
read_version_line() {
	bin=$1
	work=$(/usr/bin/mktemp -d "${TMPDIR:-/tmp}/whalias-ver.XXXXXX") || return 1
	out="$work/out"
	rc="$work/rc"
	(
		trap - EXIT TERM INT HUP
		set +e
		"$bin" --version >"$out" 2>&1
		printf '%s\n' "$?" >"$rc"
	) </dev/null >/dev/null 2>&1 &
	n=0
	while [ ! -s "$rc" ]; do
		if [ "$n" -ge 25 ]; then
			return 1
		fi
		/bin/sleep 0.2
		n=$((n + 1))
	done
	status=$(/usr/bin/head -n 1 "$rc" | /usr/bin/tr -d '[:space:]')
	line=$(/usr/bin/head -n 1 "$out" | /usr/bin/tr -d '\r' | /usr/bin/sed 's/[[:space:]]*$//')
	/bin/rm -rf "$work"
	[ "$status" = 0 ] || return 1
	[ -n "$line" ] || return 1
	printf '%s\n' "$line"
}

# The copies under /usr/local/libexec/whalias must be root-owned files. Homebrew
# binaries are not: the product uses those when their snapshot dates qualify.
root_binary_ok() {
	[ -f "$1" ] && [ ! -L "$1" ] || return 1
	info=$(/usr/bin/stat -f '%u %Lp' "$1" 2>/dev/null) || return 1
	set -- $info
	[ "${1:-}" = 0 ] || return 1
	mode_is_gw_writable "${2:-}" && return 1
	return 0
}

# Sets WGGO_BIN and WG_BIN to the first directory whose pair runs and is new enough.
select_wireguard_pair() {
	for dir in $WG_SEARCH_DIRS; do
		go="${dir}/wireguard-go"
		wg="${dir}/wg"
		[ -f "$go" ] && [ -x "$go" ] && [ -f "$wg" ] && [ -x "$wg" ] || continue
		if [ "$dir" = "$WG_LIBEXEC_DIR" ]; then
			root_binary_ok "$go" && root_binary_ok "$wg" || continue
		fi
		goline=$(read_version_line "$go") || continue
		wgline=$(read_version_line "$wg") || continue
		gsnap=$(parse_wggo_snapshot "$goline") || continue
		wsnap=$(parse_wg_snapshot "$wgline") || continue
		[ "$gsnap" -ge "$WGGO_SNAPSHOT_FLOOR" ] || continue
		[ "$wsnap" -ge "$WG_SNAPSHOT_FLOOR" ] || continue
		WGGO_BIN=$go
		WG_BIN=$wg
		log "wireguard-go ${WGGO_BIN} ${goline}"
		log "wg ${WG_BIN} ${wgline}"
		return 0
	done
	return 1
}

# Last resort for teardown only. An older wg can still show a public key.
# It is not used to bring a tunnel up.
fallback_wg_bin() {
	for dir in $WG_SEARCH_DIRS; do
		wg="${dir}/wg"
		[ -f "$wg" ] && [ -x "$wg" ] || continue
		if [ "$dir" = "$WG_LIBEXEC_DIR" ]; then
			root_binary_ok "$wg" || continue
		fi
		WG_BIN=$wg
		return 0
	done
	WG_BIN=""
	return 1
}

valid_utun() {
	case "$1" in
	utun*) unit=${1#utun} ;;
	*) return 1 ;;
	esac
	case "$unit" in
	'' | *[!0-9]*) return 1 ;;
	esac
	return 0
}

valid_wg_key() {
	case "$1" in
	*[!A-Za-z0-9+/=]*) return 1 ;;
	esac
	printf '%s\n' "$1" | /usr/bin/grep -Eq '^[A-Za-z0-9+/]{42}[AEIMQUYcgkosw048]=$'
}

valid_cid() {
	case "$1" in
	*[!0-9a-f]*) return 1 ;;
	esac
	[ "${#1}" -eq 64 ]
}

# Reads `route -n get` output. Prints the interface only when the matched route is
# the stable subnet itself on a utun, so a default route's interface is never named.
# Callers ask for 10.254.253.0/24. A lookup of 10.254.253.1 returns a cloned host
# route with no mask once that address has been used.
parse_route_iface() {
	/usr/bin/awk '
		$1 == "destination:" { dest = $2 }
		$1 == "mask:" { mask = $2 }
		$1 == "interface:" { nic = $2 }
		END {
			if (dest == "10.254.253.0" && mask == "255.255.255.0" && nic ~ /^utun[0-9]+$/) print nic
		}
	'
}

iface_from_route() {
	/sbin/route -n get -net 10.254.253.0/24 2>/dev/null | parse_route_iface || true
}

# Reads `ifconfig <utun>` output. Succeeds when the Mac tunnel address is on it.
has_tunnel_addr() {
	/usr/bin/awk -v want="$TUN_MAC" '
		$1 == "inet" && $2 == want { found = 1 }
		END { exit found ? 0 : 1 }
	'
}

# A utun named by a leftover file may now belong to another VPN or to a wg-quick
# tunnel. Only one this helper started, one carrying 10.254.254.1, or one keyed with
# this Mac's private key is torn down.
owned_utun() {
	valid_utun "$1" || return 1
	if [ -n "$iface" ] && [ "$1" = "$iface" ]; then
		return 0
	fi
	if /sbin/ifconfig "$1" 2>/dev/null | has_tunnel_addr; then
		return 0
	fi
	if [ -f "$PRIVKEY" ] && [ ! -L "$PRIVKEY" ] && [ -s "$PRIVKEY" ] && [ -x "$WG_BIN" ]; then
		want=$("$WG_BIN" pubkey <"$PRIVKEY" 2>/dev/null || true)
		have=$("$WG_BIN" show "$1" public-key 2>/dev/null || true)
		if valid_wg_key "$want" && [ "$want" = "$have" ]; then
			return 0
		fi
	fi
	return 1
}

# Return the first owned Whalias utun among the active interface, state files, and
# the stable route. A stale state file naming another VPN's utun is logged and
# skipped so it neither destroys that VPN nor hides a real Whalias utun.
pick_owned_utun() {
	route_nic=$1
	if valid_utun "$iface" && owned_utun "$iface"; then
		printf '%s\n' "$iface"
		return 0
	fi
	for f in "$IFACE_FILE" "$TUN_NAME_FILE"; do
		if [ -f "$f" ] && [ ! -L "$f" ]; then
			cand=$(/usr/bin/head -n 1 "$f" | /usr/bin/tr -d '[:space:]')
			if valid_utun "$cand"; then
				if owned_utun "$cand"; then
					printf '%s\n' "$cand"
					return 0
				fi
				log "$cand is not a Whalias utun. It is left alone."
			fi
		fi
	done
	if valid_utun "$route_nic"; then
		if owned_utun "$route_nic"; then
			printf '%s\n' "$route_nic"
			return 0
		fi
		log "$route_nic is not a Whalias utun. It is left alone."
	fi
	return 0
}

# Delete the stable route, remove the userspace socket, and destroy the utun.
# This does not signal wireguard-go. Removing its socket is what stops it.
# Turns errexit off for the rest of this process. Callers are down and uninstall.
teardown_tunnel() {
	set +e
	engine_cleanup
	if [ -z "$WG_BIN" ]; then
		fallback_wg_bin || true
	fi
	route_nic=$(iface_from_route || true)
	name=$(pick_owned_utun "$route_nic")
	log "teardown ${name:-no utun}"
	/sbin/route -n delete -net "$STABLE_NET" >/dev/null 2>&1
	if [ -d "$RUNDIR" ] && [ ! -L "$RUNDIR" ]; then
		/bin/rm -f "$RUNDIR"/docker.* "$RUNDIR"/ctx.*
	fi
	if valid_utun "$name"; then
		/bin/rm -f "/var/run/wireguard/${name}.sock"
		n=0
		while [ "$n" -lt 10 ]; do
			if [ -z "$pid" ] || ! /bin/ps -p "$pid" >/dev/null 2>&1; then
				break
			fi
			/bin/sleep 0.2
			n=$((n + 1))
		done
		n=0
		while [ "$n" -lt 10 ]; do
			/sbin/ifconfig "$name" >/dev/null 2>&1 || break
			/sbin/ifconfig "$name" destroy >/dev/null 2>&1
			/bin/sleep 0.2
			n=$((n + 1))
		done
		if /sbin/ifconfig "$name" >/dev/null 2>&1; then
			log "$name is still present"
		else
			if [ -d "$RUNDIR" ] && [ ! -L "$RUNDIR" ]; then
				/bin/rm -f "$IFACE_FILE" "$TUN_NAME_FILE"
			fi
			log "$name is gone"
		fi
	else
		if [ -d "$RUNDIR" ] && [ ! -L "$RUNDIR" ]; then
			/bin/rm -f "$IFACE_FILE" "$TUN_NAME_FILE"
		fi
	fi
}

down() {
	if [ "$stopping" = 1 ]; then
		return 0
	fi
	stopping=1
	trap '' EXIT TERM INT HUP
	teardown_tunnel
	exit 0
}

# Close the WireGuard tunnel and keep this process. teardown_tunnel turns
# errexit off for its caller, so it runs in a subshell.
close_wireguard() {
	held=$pid
	(
		set +e
		teardown_tunnel
	)
	if [ -n "$held" ] && /bin/ps -p "$held" >/dev/null 2>&1; then
		log "wireguard-go did not stop"
		down
	fi
	pid=""
	iface=""
	cpub=""
	uport=""
}

tunnel_is_up() {
	[ -n "$pid" ] && [ -n "$iface" ] || return 1
	/bin/ps -p "$pid" >/dev/null 2>&1 || return 1
	/sbin/ifconfig "$iface" >/dev/null 2>&1 || return 1
	return 0
}

log_waiting() {
	now=$(/bin/date +%s)
	if [ "$1" = "$wait_reason" ] && [ "$now" -lt "${wait_until:-0}" ]; then
		return 0
	fi
	wait_reason=$1
	wait_until=$((now + 30))
	log "$1"
}

# One Engine API call on the recorded Unix socket. Sets ENGINE_CODE and ENGINE_BODY.
# curl --max-time bounds the wait. This script does not signal curl.
engine_http() {
	method=$1
	urlpath=$2
	datafile=${3:-}
	ENGINE_CODE=000
	engine_cleanup
	ENGINE_BODY=$(/usr/bin/mktemp "${TMPDIR:-/tmp}/whalias-engine.XXXXXX") || return 1
	if [ -n "$datafile" ]; then
		ENGINE_CODE=$(/usr/bin/curl --unix-socket "$ENGINE_SOCK" --noproxy '*' --silent --max-time 10 \
			--output "$ENGINE_BODY" --write-out '%{http_code}' \
			-X "$method" -H 'Content-Type: application/json' \
			--data-binary @"$datafile" \
			"http://localhost${urlpath}" 2>/dev/null) || ENGINE_CODE=000
	else
		ENGINE_CODE=$(/usr/bin/curl --unix-socket "$ENGINE_SOCK" --noproxy '*' --silent --max-time 10 \
			--output "$ENGINE_BODY" --write-out '%{http_code}' \
			-X "$method" \
			"http://localhost${urlpath}" 2>/dev/null) || ENGINE_CODE=000
	fi
	case "$ENGINE_CODE" in
	[0-9][0-9][0-9]) ;;
	*) ENGINE_CODE=000 ;;
	esac
	if [ "$ENGINE_CODE" = 000 ]; then
		engine_cleanup
		return 1
	fi
	return 0
}

engine_cleanup() {
	if [ -n "$ENGINE_BODY" ]; then
		/bin/rm -f "$ENGINE_BODY"
		ENGINE_BODY=""
	fi
}

# Turn a saved Engine JSON document into the text the shell parsers already expect.
format_inspect() {
	/usr/bin/osascript -l JavaScript - "$1" "$2" "${3:-}" <<'END_INSPECT_JS'
function run(argv) {
  ObjC.import('Foundation');
  var path = argv[0];
  var mode = argv[1];
  var extra = argv[2] || '';
  var ns = $.NSString.stringWithContentsOfFileEncodingError(path, $.NSUTF8StringEncoding, null);
  if (!ns || ns.isNil()) return '';
  var text = ns.js;
  var o;
  try { o = JSON.parse(text); } catch (e) { return ''; }
  if (mode === 'api') {
    if (!o || typeof o.ApiVersion !== 'string') return '';
    return o.ApiVersion;
  }
  if (mode === 'ids') {
    if (!o || !o.Containers) return '';
    var ids = [];
    for (var id in o.Containers) {
      if (Object.prototype.hasOwnProperty.call(o.Containers, id)) ids.push(id);
    }
    return ids.join('\n');
  }
  if (mode === 'role') {
    var labels = o && o.Config && o.Config.Labels;
    var role = labels && labels['dev.whalias.role'];
    if (typeof role !== 'string') return '';
    if (role.indexOf('\n') >= 0 || role.indexOf('\t') >= 0) return '';
    return role;
  }
  if (mode === 'network') {
    if (!o || typeof o.Driver !== 'string') return '';
    if (o.Driver.indexOf('\n') >= 0 || o.Driver.indexOf('\t') >= 0) return '';
    return o.Driver + '\t' + (o.Internal === true ? 'true' : 'false');
  }
  if (!o || typeof o.Id !== 'string' || typeof o.Name !== 'string' || !o.State) return '';
  var running = o.State.Running === true ? 'true' : 'false';
  var header = o.Id + ' ' + running + ' ' + o.Name;
  if (mode === 'state') return header;
  var i;
  if (mode === 'mounts') {
    var lines = [header];
    var mounts = o.Mounts || [];
    for (i = 0; i < mounts.length; i++) {
      var m = mounts[i] || {};
      var dest = m.Destination == null ? '' : String(m.Destination);
      var type = m.Type == null ? '' : String(m.Type);
      var source = m.Source == null ? '' : String(m.Source);
      if (dest.indexOf('\t') >= 0 || dest.indexOf('\n') >= 0 ||
          type.indexOf('\t') >= 0 || type.indexOf('\n') >= 0 ||
          source.indexOf('\t') >= 0 || source.indexOf('\n') >= 0) return '';
      lines.push(dest + '\t' + type + '\t' + source);
    }
    return lines.join('\n');
  }
  if (mode === 'port') {
    var lines = [header];
    var ports = o.NetworkSettings && o.NetworkSettings.Ports && o.NetworkSettings.Ports[extra];
    if (ports && ports.length) {
      for (i = 0; i < ports.length; i++) {
        var b = ports[i];
        if (!b || b.HostIp == null || b.HostPort == null) continue;
        lines.push(String(b.HostIp) + ':' + String(b.HostPort));
      }
    }
    return lines.join('\n');
  }
  return '';
}
END_INSPECT_JS
}

mode_is_gw_writable() {
	case "$1" in
	'' | *[!0-7]*) return 0 ;;
	esac
	p="000$1"
	perm=${p#"${p%???}"}
	case "$perm" in
	?[2367]? | ??[2367]) return 0 ;;
	esac
	return 1
}

# Reads `dscl . -read /Groups/daemon` output. Succeeds when the daemon group record
# is missing PrimaryGroupID 1, has any NestedGroups, or names any member other than root.
daemon_group_has_extra() {
	LC_ALL=C /usr/bin/awk '
		BEGIN { seen_gid = 0; bad = 0; key = "" }
		/^[A-Za-z0-9_]+:/ {
			key = $1
			sub(/:$/, "", key)
			val = $0
			sub(/^[A-Za-z0-9_]+:[[:space:]]*/, "", val)
		}
		/^[[:space:]]/ {
			val = $0
			sub(/^[[:space:]]+/, "", val)
		}
		!/^[A-Za-z0-9_]+:/ && !/^[[:space:]]/ {
			key = ""
			val = ""
			next
		}
		{
			n = split(val, tok, /[[:space:]]+/)
			if (key == "PrimaryGroupID") {
				if (n == 1 && tok[1] == "1") seen_gid = 1
				else if (n > 0) bad = 1
			} else if (key == "GroupMembership") {
				for (i = 1; i <= n; i++) {
					if (tok[i] != "" && tok[i] != "root") bad = 1
				}
			} else if (key == "GroupMembers") {
				for (i = 1; i <= n; i++) {
					if (tok[i] != "" && toupper(tok[i]) != "FFFFEEEE-DDDD-CCCC-BBBB-AAAA00000000") bad = 1
				}
			} else if (key == "NestedGroups") {
				for (i = 1; i <= n; i++) {
					if (tok[i] != "") bad = 1
				}
			}
		}
		END { exit (!seen_gid || bad) ? 0 : 1 }
	'
}

# Reads /etc/group. Succeeds when gid 1 is missing or lists any member other than root.
etc_group_daemon_has_users() {
	LC_ALL=C /usr/bin/awk -F: '
		/^[[:space:]]*#/ || /^[[:space:]]*$/ { next }
		$3 == "1" {
			seen = 1
			n = split($4, m, ",")
			for (i = 1; i <= n; i++) {
				if (m[i] != "" && m[i] != "root") bad = 1
			}
		}
		END { exit (!seen || bad) ? 0 : 1 }
	'
}

# Succeeds when any non-root user (ordinary login, hidden account, nested group,
# or console user) belongs to group daemon (gid 1), or when membership cannot be
# proven empty. Fails closed on empty/invalid directory output or tool errors.
daemon_has_users() {
	grp=$(/usr/bin/dscl . -read /Groups/daemon 2>/dev/null) || return 0
	if printf '%s\n' "$grp" | daemon_group_has_extra; then
		return 0
	fi
	glist=$(/usr/bin/dscl . -list /Groups PrimaryGroupID 2>/dev/null) || return 0
	if ! printf '%s\n' "$glist" | LC_ALL=C /usr/bin/awk '
		NF >= 2 {
			gid = $NF
			if (gid !~ /^-?[0-9]+$/) { bad = 1; next }
			if (gid == 1) {
				if ($0 ~ /^daemon[[:space:]]+1[[:space:]]*$/) seen = 1
				else bad = 1
			}
		}
		END { exit (seen && !bad) ? 0 : 1 }
	'; then
		return 0
	fi
	pglist=$(/usr/bin/dscl . -list /Users PrimaryGroupID 2>/dev/null) || return 0
	if ! printf '%s\n' "$pglist" | LC_ALL=C /usr/bin/awk '
		NF >= 2 {
			gid = $NF
			if (gid !~ /^-?[0-9]+$/) { bad = 1; next }
			if ($0 ~ /^root[[:space:]]+0[[:space:]]*$/) seen_root = 1
			if (gid == 1 && $0 !~ /^daemon[[:space:]]+1[[:space:]]*$/) bad = 1
		}
		END { exit (seen_root && !bad) ? 0 : 1 }
	'; then
		return 0
	fi
	if [ ! -r /etc/group ] || etc_group_daemon_has_users </etc/group; then
		return 0
	fi
	list=$(/usr/bin/dscl . -list /Users UniqueID 2>/dev/null) || return 0
	if ! printf '%s\n' "$list" | LC_ALL=C /usr/bin/awk '
		NF >= 2 {
			if ($NF !~ /^-?[0-9]+$/) bad = 1
			if ($0 ~ /^root[[:space:]]+0[[:space:]]*$/) seen_root = 1
		}
		END { exit (seen_root && !bad) ? 0 : 1 }
	'; then
		return 0
	fi
	uids=$(printf '%s\n' "$list" | LC_ALL=C /usr/bin/awk '$NF ~ /^[0-9]+$/ && $NF >= 500 { print $NF }')
	console=$(/usr/bin/stat -f '%u' /dev/console 2>/dev/null) || return 0
	case "$console" in
	'' | *[!0-9]*) return 0 ;;
	esac
	checked=0
	for u in $uids $console; do
		case "$u" in
		0) continue ;;
		'' | *[!0-9]*) return 0 ;;
		esac
		r=$(/usr/bin/dsmemberutil checkmembership -u "$u" -g 1 2>/dev/null) || return 0
		if [ "$r" != "user is not a member of the group" ]; then
			return 0
		fi
		checked=1
	done
	[ "$checked" -eq 1 ] || return 0
	return 1
}

# Arguments: directory, target directory, uid, gid, 4-digit octal mode (%Mp%Lp).
# Root-owned and not group- or world-writable. macOS ships /private/var/run as
# root:daemon 0775; that is accepted only as a parent of /private/var/run/whalias,
# never as the directory passed in, never with setuid/setgid/sticky bits, and only
# while no non-root user is in daemon.
chain_entry_ok() {
	if [ "$3" != 0 ]; then
		return 1
	fi
	if ! mode_is_gw_writable "$5"; then
		return 0
	fi
	[ "$1" = /private/var/run ] && [ "$2" = /private/var/run/whalias ] && [ "$4" = 1 ] && [ "$5" = 0775 ] && ! daemon_has_users
}

require_root_chain() {
	start=$(CDPATH= cd -- "$1" && pwd -P) || return 1
	target=${2:-$start}
	dir=$start
	while :; do
		info=$(/usr/bin/stat -f '%u %g %Mp%Lp' "$dir" 2>/dev/null) || return 1
		set -- $info
		chain_entry_ok "$dir" "$target" "${1:-}" "${2:-}" "${3:-}" || return 1
		if [ "$dir" = / ]; then
			break
		fi
		dir=$(/usr/bin/dirname "$dir")
	done
}

socket_url_ok() {
	case "$1" in
	unix:///*) [ -S "${1#unix://}" ] ;;
	*) return 1 ;;
	esac
}

# The app records the engine socket. This helper does not look up a Docker context.
read_docker_host() {
	[ -f "$HOSTFILE" ] && [ ! -L "$HOSTFILE" ] || return 1
	info=$(/usr/bin/stat -f '%u %Lp' "$HOSTFILE" 2>/dev/null || true)
	set -- $info
	[ "${1:-}" = 0 ] || return 1
	mode_is_gw_writable "${2:-}" && return 1
	found=$(/usr/bin/head -n 1 "$HOSTFILE" | /usr/bin/tr -d '\r' | /usr/bin/sed 's/^[[:space:]]*//; s/[[:space:]]*$//')
	socket_url_ok "$found" || return 1
	printf '%s\n' "$found"
}

# Learn the Engine API version from the recorded socket. Failure means Docker did not answer.
engine_open() {
	DOCKER_HOST=$(read_docker_host || true)
	socket_url_ok "$DOCKER_HOST" || return 1
	ENGINE_SOCK=${DOCKER_HOST#unix://}
	engine_http GET /version || return 1
	if [ "$ENGINE_CODE" != 200 ]; then
		engine_cleanup
		return 1
	fi
	ENGINE_API=$(format_inspect "$ENGINE_BODY" api) || {
		engine_cleanup
		return 1
	}
	engine_cleanup
	case "$ENGINE_API" in
	*[!0-9.]*) return 1 ;;
	esac
	printf '%s\n' "$ENGINE_API" | /usr/bin/grep -Eq '^[0-9]+\.[0-9]+$' || return 1
	return 0
}

# Prints "<container id> <running> <name>" for the named controller.
container_state() {
	engine_http GET "/v${ENGINE_API}/containers/${CONTAINER}/json" || return 1
	if [ "$ENGINE_CODE" != 200 ]; then
		engine_cleanup
		return 1
	fi
	raw=$(format_inspect "$ENGINE_BODY" state) || {
		engine_cleanup
		return 1
	}
	engine_cleanup
	[ -n "$raw" ] || return 1
	printf '%s\n' "$raw"
}

# The same container must still be running. A replaced container is a gone one.
check_container() {
	st=$(container_state || true)
	if ! valid_cid "$cid" || [ "$st" != "$cid true /${CONTAINER}" ]; then
		log "controller $CONTAINER is not running, was replaced, or Docker could not be inspected"
		down
	fi
}

# True when the recorded controller is still the running one. Absence is not fatal.
controller_is_current() {
	st=$(container_state || true)
	valid_cid "$cid" && [ "$st" = "$cid true /${CONTAINER}" ]
}

# Mount and key-directory checks for the current controller id. Does not tear down.
controller_passes_checks() {
	keydir_ok || return 1
	mounts_raw=$(inspect_mounts) || return 1
	key_mounts=$(printf '%s\n' "$mounts_raw" | parse_cid_mounts "$cid true /${CONTAINER}" keys) || return 1
	printf '%s\n' "$key_mounts" | key_mount_ok || return 1
	all_srcs=$(printf '%s\n' "$mounts_raw" | parse_cid_mounts "$cid true /${CONTAINER}" sources) || return 1
	resolved_srcs=$(printf '%s\n' "$all_srcs" | resolve_host_mount_sources) || return 1
	if printf '%s\n' "$resolved_srcs" | mount_exposes_privkey; then
		return 1
	fi
	if private_key_in_shared_dir; then
		return 1
	fi
	return 0
}

check_tunnel() {
	if ! /bin/ps -p "$pid" >/dev/null 2>&1 || ! /sbin/ifconfig "$iface" >/dev/null 2>&1; then
		log "wireguard-go or $iface is gone"
		return 1
	fi
}

# Verify header line matches $1 and print remaining lines.
strip_cid_header() {
	LC_ALL=C /usr/bin/awk -v want="$1" '
		NR == 1 {
			if ($0 != want) { bad = 1; exit 1 }
			seen = 1
			next
		}
		{ print }
		END { exit (seen && !bad) ? 0 : 1 }
	'
}

# Verify header line matches $1 and extract mount fields from "<dest>\t<type>\t<source>" lines.
parse_cid_mounts() {
	LC_ALL=C /usr/bin/awk -v want="$1" -v mode="$2" '
		NR == 1 {
			if ($0 != want) { bad = 1; exit 1 }
			seen = 1
			next
		}
		$0 == "" { next }
		{
			if (split($0, f, "\t") != 3) { bad = 1; exit 1 }
			if (mode == "keys") {
				if (f[1] == "/keys") print f[2] ":" f[3]
			} else if (mode == "sources") {
				print f[3]
			} else if (mode == "dests") {
				print f[1]
			}
		}
		END { exit (seen && !bad) ? 0 : 1 }
	'
}

# Reads "<HostIp>:<HostPort>" lines. Prints the 127.0.0.1 host port only.
parse_udp_port() {
	LC_ALL=C /usr/bin/awk -F: 'NF == 2 && $1 == "127.0.0.1" && $2 ~ /^[0-9]+$/ && $2 > 0 && $2 < 65536 { print $2; exit }'
}

published_udp_port() {
	engine_http GET "/v${ENGINE_API}/containers/${cid}/json" || return 1
	if [ "$ENGINE_CODE" != 200 ]; then
		engine_cleanup
		return 1
	fi
	raw=$(format_inspect "$ENGINE_BODY" port "${WG_PORT}/udp") || {
		engine_cleanup
		return 1
	}
	engine_cleanup
	lines=$(printf '%s\n' "$raw" | strip_cid_header "$cid true /${CONTAINER}") || return 1
	printf '%s\n' "$lines" | parse_udp_port
}

# Prints the controller id line and one "<dest>\t<type>\t<source>" line per mount.
inspect_mounts() {
	engine_http GET "/v${ENGINE_API}/containers/${cid}/json" || return 1
	if [ "$ENGINE_CODE" != 200 ]; then
		engine_cleanup
		return 1
	fi
	raw=$(format_inspect "$ENGINE_BODY" mounts) || {
		engine_cleanup
		return 1
	}
	engine_cleanup
	[ -n "$raw" ] || return 1
	printf '%s\n' "$raw"
}

# The container writes this file into a directory the desktop user owns, so it is
# read only as a plain file holding one WireGuard public key.
read_controller_key() {
	f="$KEYDIR/controller.pub"
	if [ ! -f "$f" ] || [ -L "$f" ]; then
		return 1
	fi
	key=$(/usr/bin/head -c 128 "$f" | /usr/bin/tr -d '[:space:]')
	valid_wg_key "$key" || return 1
	printf '%s\n' "$key"
}

key_mount_ok() {
	/usr/bin/awk '
		BEGIN { count = 0; ok = 1 }
		NF == 0 { next }
		{
			count++
			s = $0
			gsub(/\/+$/, "", s)
			if (s != "bind:/var/lib/whalias/keys" && s != "bind:/private/var/lib/whalias/keys" && \
			    s != "bind:/host_mnt/var/lib/whalias/keys" && s != "bind:/host_mnt/private/var/lib/whalias/keys") {
				ok = 0
			}
		}
		END { exit (count == 1 && ok) ? 0 : 1 }
	'
}

mount_exposes_privkey() {
	LC_ALL=C /usr/bin/awk '
		function norm(p) {
			gsub(/\/+/, "/", p)
			while (gsub(/\/\.\//, "/", p) > 0) {}
			while (p ~ /\/\.$/) {
				sub(/\/\.$/, "", p)
				if (p == "") p = "/"
			}
			while (length(p) > 1 && p ~ /\/$/) {
				sub(/\/$/, "", p)
			}
			while (p ~ /^\/host_mnt(\/|$)/ || p ~ /^\/system\/volumes\/data(\/|$)/) {
				if (p ~ /^\/host_mnt(\/|$)/) {
					sub(/^\/host_mnt/, "", p)
				} else {
					sub(/^\/system\/volumes\/data/, "", p)
				}
				if (p == "") p = "/"
			}
			return p
		}
		BEGIN { bad = 0 }
		{
			if ($0 == "") next
			# Reject non-ASCII and control bytes so APFS Unicode case-folding (e.g. U+017F, U+212A)
			# cannot slip past ASCII tolower().
			if ($0 ~ /[^ -~]/) { bad = 1; next }
			# APFS is case-insensitive by default, so /VAR/LIB/WHALIAS is the same directory.
			s = tolower($0)
			if (s ~ /(^|\/)\.\.(\/|$)/) { bad = 1; next }
			if (s ~ /(^|\/)mac\.key(\/|$)/) { bad = 1; next }
			p = norm(s)
			if (p !~ /^\//) { bad = 1; next }
			if (p == "/" || p == "/private" || p == "/var" || p == "/private/var" || \
			    p == "/var/lib" || p == "/private/var/lib" || \
			    p == "/var/lib/whalias" || p == "/private/var/lib/whalias" || \
			    p == "/system" || p == "/system/volumes" || p == "/volumes") {
				bad = 1; next
			}
			if ((p ~ /^\/var\/lib\/whalias\// || p ~ /^\/private\/var\/lib\/whalias\//) && \
			    p != "/var/lib/whalias/keys" && p != "/private/var/lib/whalias/keys") {
				bad = 1; next
			}
		}
		END { exit bad ? 0 : 1 }
	'
}

# Emit each mount source plus its resolved Mac host path when the path (or an
# existing ancestor) resolves through a symlink on the host.
resolve_host_mount_sources() {
	while IFS= read -r src || [ -n "$src" ]; do
		if [ -z "$src" ]; then
			continue
		fi
		printf '%s\n' "$src"
		hp=$src
		while :; do
			case "$hp" in
			/[Hh][Oo][Ss][Tt]_[Mm][Nn][Tt]) hp="/" ;;
			/[Hh][Oo][Ss][Tt]_[Mm][Nn][Tt]/*) hp="/${hp#/[Hh][Oo][Ss][Tt]_[Mm][Nn][Tt]/}" ;;
			*) break ;;
			esac
		done
		while :; do
			case "$hp" in
			/) break ;;
			*/) hp=${hp%/} ;;
			*) break ;;
			esac
		done
		case "$hp" in
		/*) ;;
		*) continue ;;
		esac
		if [ -e "$hp" ]; then
			real=$(/bin/realpath "$hp" 2>/dev/null) || return 1
			printf '%s\n' "$real"
			continue
		fi
		cur=$hp
		tail=""
		while [ ! -e "$cur" ] && [ ! -L "$cur" ] && [ "$cur" != / ]; do
			base=$(/usr/bin/basename "$cur")
			tail="/${base}${tail}"
			cur=$(/usr/bin/dirname "$cur")
		done
		hops=0
		while [ -L "$cur" ] && [ ! -e "$cur" ]; do
			if [ "$hops" -ge 16 ]; then
				return 1
			fi
			target=$(/usr/bin/readlink "$cur" 2>/dev/null) || return 1
			case "$target" in
			/*) cur=${target%/} ;;
			*)
				pdir=$(/usr/bin/dirname "$cur")
				if [ -e "$pdir" ] && rdir=$(/bin/realpath "$pdir" 2>/dev/null); then
					cur="${rdir%/}/${target}"
				else
					cur="${pdir%/}/${target}"
				fi
				;;
			esac
			printf '%s\n' "${cur}${tail}"
			hops=$((hops + 1))
		done
		if [ -e "$cur" ] && [ "$cur" != / ]; then
			real=$(/bin/realpath "$cur" 2>/dev/null) || return 1
			printf '%s\n' "${real%/}${tail}"
		fi
	done
}

keydir_ok() {
	if [ ! -d "$KEYDIR" ] || [ -L "$KEYDIR" ]; then
		return 1
	fi
	info=$(/usr/bin/stat -f '%u %Mp%Lp' "$KEYDIR" 2>/dev/null) || return 1
	set -- $info
	case "${1:-}" in
	'' | 0 | *[!0-9]*) return 1 ;;
	esac
	case "${2:-}" in
	0700 | 0750 | 0755) return 0 ;;
	*) return 1 ;;
	esac
}

private_key_in_shared_dir() {
	if [ ! -d "$KEYDIR" ] || [ -L "$KEYDIR" ]; then
		return 0
	fi
	if /usr/bin/find "$KEYDIR" -mindepth 1 ! -type f 2>/dev/null | /usr/bin/grep -q .; then
		return 0
	fi
	if /usr/bin/find "$KEYDIR" -mindepth 1 -maxdepth 1 -type f 2>/dev/null | /usr/bin/grep -Eiq '\.(key|priv|conf|pem)$'; then
		return 0
	fi
	if /usr/bin/find "$KEYDIR" -mindepth 1 -maxdepth 1 -type f -exec /usr/bin/grep -Eil 'private[[:space:]]*key' {} + 2>/dev/null | /usr/bin/grep -q .; then
		return 0
	fi
	if [ -f "$PRIVKEY" ] && [ ! -L "$PRIVKEY" ] && [ -s "$PRIVKEY" ]; then
		if /usr/bin/find "$KEYDIR" -mindepth 1 -maxdepth 1 -type f -exec /usr/bin/grep -Fl -f "$PRIVKEY" {} + 2>/dev/null | /usr/bin/grep -q .; then
			return 0
		fi
	fi
	return 1
}

ensure_dirs() {
	for d in "$STATE" "$DOCKER_CONFIG" "$RUNDIR" "$LOG_DIR"; do
		if [ -L "$d" ] || { [ -e "$d" ] && [ ! -d "$d" ]; }; then
			log "$d is not a plain directory"
			down
		fi
		if [ -d "$d" ]; then
			if ! require_root_chain "$d"; then
				log "$d or a parent directory is not root-only"
				down
			fi
		else
			p=$(/usr/bin/dirname "$d")
			while [ ! -e "$p" ] && [ "$p" != / ]; do
				p=$(/usr/bin/dirname "$p")
			done
			if [ "$d" = "$RUNDIR" ]; then
				rp=$(CDPATH= cd -- "$p" 2>/dev/null && pwd -P 2>/dev/null) || rp=""
				if [ "$rp" != /private/var/run ] || ! require_root_chain "$p" /private/var/run/whalias; then
					log "$d parent directory is not root-only"
					down
				fi
			elif ! require_root_chain "$p"; then
				log "$d parent directory is not root-only"
				down
			fi
		fi
	done
	/usr/bin/install -d -o root -g wheel -m 755 "$STATE"
	/usr/bin/install -d -o root -g wheel -m 700 "$DOCKER_CONFIG"
	/usr/bin/install -d -o root -g wheel -m 755 "$RUNDIR"
	/usr/bin/install -d -o root -g wheel -m 755 "$LOG_DIR"
	for d in "$STATE" "$DOCKER_CONFIG" "$RUNDIR" "$LOG_DIR"; do
		if ! require_root_chain "$d"; then
			log "$d or a parent directory is not root-only"
			down
		fi
	done
	if [ "$(CDPATH= cd -- "$STATE" && pwd -P)" != /private/var/lib/whalias ] || \
	   [ "$(CDPATH= cd -- "$DOCKER_CONFIG" && pwd -P)" != /private/var/lib/whalias/docker-config ] || \
	   [ "$(CDPATH= cd -- "$RUNDIR" && pwd -P)" != /private/var/run/whalias ] || \
	   [ "$(CDPATH= cd -- "$LOG_DIR" && pwd -P)" != /private/var/log/whalias ]; then
		log "state, run, or log directory resolved to an unexpected path"
		down
	fi
	if [ "$(/usr/bin/stat -f '%Su:%Sg %Mp%Lp' "$DOCKER_CONFIG")" != "root:wheel 0700" ]; then
		log "$DOCKER_CONFIG does not have mode root:wheel 0700"
		down
	fi
}

ensure_mac_key() {
	if [ -L "$PRIVKEY" ] || { [ -e "$PRIVKEY" ] && [ ! -f "$PRIVKEY" ]; }; then
		log "$PRIVKEY is not a plain file"
		down
	fi
	if [ ! -s "$PRIVKEY" ]; then
		tmp="${PRIVKEY}.tmp"
		if ! (umask 077 && "$WG_BIN" genkey >"$tmp"); then
			/bin/rm -f "$tmp"
			log "wg genkey failed"
			down
		fi
		/bin/chmod 600 "$tmp"
		/usr/sbin/chown root:wheel "$tmp"
		/bin/mv -f "$tmp" "$PRIVKEY"
	fi
	/bin/chmod 600 "$PRIVKEY"
	/usr/sbin/chown root:wheel "$PRIVKEY"
	if [ -L "$KEYDIR/mac.pub" ] || { [ -e "$KEYDIR/mac.pub" ] && [ ! -f "$KEYDIR/mac.pub" ]; }; then
		log "$KEYDIR/mac.pub is not a plain file"
		down
	fi
	tmp="${STATE}/mac.pub.tmp"
	if ! "$WG_BIN" pubkey <"$PRIVKEY" >"$tmp"; then
		/bin/rm -f "$tmp"
		log "wg pubkey failed"
		down
	fi
	/bin/chmod 644 "$tmp"
	/usr/sbin/chown root:wheel "$tmp"
	/bin/mv -h -f "$tmp" "$KEYDIR/mac.pub"
}

wait_for_utun() {
	i=0
	while [ "$i" -lt 40 ]; do
		if [ -s "$TUN_NAME_FILE" ]; then
			iface=$(/usr/bin/head -n 1 "$TUN_NAME_FILE" | /usr/bin/tr -d '[:space:]')
			if valid_utun "$iface" && /sbin/ifconfig "$iface" >/dev/null 2>&1; then
				return 0
			fi
			iface=""
		fi
		if [ -n "$pid" ] && ! /bin/ps -p "$pid" >/dev/null 2>&1; then
			log "wireguard-go exited before naming a utun"
			return 1
		fi
		/bin/sleep 0.25
		i=$((i + 1))
	done
	log "wireguard-go did not name a utun"
	return 1
}

set_peer() {
	"$WG_BIN" set "$iface" \
		private-key "$PRIVKEY" \
		peer "$cpub" \
		allowed-ips "$ALLOWED" \
		endpoint "127.0.0.1:${uport}" \
		persistent-keepalive 25
}

# The app writes one line, "<token> ping|start|stop|restart", to the request
# file. This process replies "<token> pong|ok|down|error" and leaves the
# launchd job running. The directory is world-writable so the logged-in user
# can ask; the command is one of those four words and is never executed.
ensure_control() {
	if [ -L "$CTRL" ] || { [ -e "$CTRL" ] && [ ! -d "$CTRL" ]; }; then
		log "$CTRL is not a directory"
		return 1
	fi
	/usr/bin/install -d -o root -g wheel -m 1777 "$CTRL" || return 1
	/bin/chmod 1777 "$CTRL" || return 1
	/usr/sbin/chown root:wheel "$CTRL" || return 1
}

control_reply() {
	token=$1
	msg=$2
	if [ -L "$CTRL/reply" ] || [ -e "$CTRL/reply" ]; then
		/bin/rm -f "$CTRL/reply"
	fi
	tmp=$(/usr/bin/mktemp "$CTRL/reply.XXXXXX") || return 0
	printf '%s %s\n' "$token" "$msg" >"$tmp" || {
		/bin/rm -f "$tmp"
		return 0
	}
	/bin/chmod 644 "$tmp" || true
	/bin/mv -f "$tmp" "$CTRL/reply" || true
	return 0
}

# Returns 0 when a command was taken. The caller applies stop and restart.
handle_control() {
	[ -e "$CTRL/request" ] || return 1
	if [ -d "$CTRL/request" ] && [ ! -L "$CTRL/request" ]; then
		/bin/rmdir "$CTRL/request" 2>/dev/null || true
		return 1
	fi
	if [ -L "$CTRL/request" ] || [ ! -f "$CTRL/request" ]; then
		/bin/rm -f "$CTRL/request" || true
		return 1
	fi
	line=$(/usr/bin/head -n 1 "$CTRL/request" | /usr/bin/tr -cd 'A-Za-z0-9 ' || true)
	/bin/rm -f "$CTRL/request"
	token=${line%% *}
	cmd=${line#* }
	case "$token" in
	""|*" "*) control_reply error error; return 0 ;;
	esac
	case "$cmd" in
	ping)
		control_reply "$token" pong
		;;
	start)
		want_tunnel=1
		log "control start"
		control_reply "$token" ok
		;;
	stop)
		want_tunnel=0
		log "control stop"
		control_reply "$token" down
		;;
	restart)
		want_tunnel=1
		control_restart=1
		log "control restart"
		control_reply "$token" ok
		;;
	*)
		control_reply "$token" error
		;;
	esac
	return 0
}

pause_for_control() {
	n=0
	while [ "$n" -lt 8 ]; do
		if handle_control; then
			return 0
		fi
		/bin/sleep 0.25
		n=$((n + 1))
	done
}

# Open the tunnel. Returns 1 and leaves this process running when the
# controller, Docker, or WireGuard is not ready yet.
open_tunnel() {
	if ! select_wireguard_pair; then
		log_waiting "no wireguard-go and wg pair is new enough"
		return 1
	fi
	if ! engine_open; then
		log_waiting "Docker could not be inspected; the tunnel service stays up"
		return 1
	fi
	st=$(container_state || true)
	case "$st" in
	[0-9a-f]*" true /${CONTAINER}") cid=${st%" true /${CONTAINER}"} ;;
	*)
		log_waiting "controller $CONTAINER is not running; the tunnel service stays up"
		return 1
		;;
	esac
	if ! valid_cid "$cid"; then
		log_waiting "controller $CONTAINER returned an unexpected id"
		return 1
	fi
	if ! controller_passes_checks; then
		log_waiting "controller $CONTAINER failed its checks; the tunnel stays closed"
		cid=""
		return 1
	fi
	ensure_mac_key
	if [ -L "$WG_LOG" ] || { [ -e "$WG_LOG" ] && [ ! -f "$WG_LOG" ]; }; then
		log_waiting "$WG_LOG is not a plain file"
		return 1
	fi
	/bin/rm -f "$TUN_NAME_FILE" "$IFACE_FILE"
	printf '%s wireguard-go -f utun\n' "$(/bin/date '+%Y-%m-%dT%H:%M:%S')" >>"$WG_LOG"
	WG_TUN_NAME_FILE="$TUN_NAME_FILE"
	export WG_TUN_NAME_FILE
	"$WGGO_BIN" -f utun >>"$WG_LOG" 2>&1 &
	pid=$!
	if ! wait_for_utun; then
		close_wireguard
		return 1
	fi
	printf '%s\n' "$iface" >"$IFACE_FILE"
	log "utun is $iface"
	if ! /sbin/ifconfig "$iface" inet "$TUN_MAC" "$TUN_CTR" mtu 1280 up; then
		close_wireguard
		return 1
	fi
	cpub=""
	uport=""
	i=0
	while [ "$i" -lt 90 ]; do
		handle_control || true
		if [ "$want_tunnel" = 0 ] || [ "$control_restart" = 1 ]; then
			close_wireguard
			return 1
		fi
		if ! controller_is_current; then
			log "controller $CONTAINER went away while the tunnel was starting"
			close_wireguard
			return 1
		fi
		if ! tunnel_is_up; then
			log "wireguard-go or $iface went away while the tunnel was starting"
			close_wireguard
			return 1
		fi
		if [ -z "$cpub" ]; then
			cpub=$(read_controller_key || true)
		fi
		if [ -z "$uport" ]; then
			uport=$(published_udp_port || true)
		fi
		if [ -n "$cpub" ] && [ -n "$uport" ]; then
			break
		fi
		/bin/sleep 1
		i=$((i + 1))
	done
	if [ -z "$cpub" ] || [ -z "$uport" ]; then
		log_waiting "controller public key or published UDP port was not available"
		close_wireguard
		return 1
	fi
	if ! set_peer; then
		close_wireguard
		return 1
	fi
	/sbin/route -n delete -net "$STABLE_NET" >/dev/null 2>&1 || true
	if ! /sbin/route -n add -net "$STABLE_NET" -interface "$iface"; then
		close_wireguard
		return 1
	fi
	wait_reason=""
	log "ready on $iface via 127.0.0.1:${uport}"
	return 0
}

run() {
	log "helper starting"
	ensure_dirs
	if ! ensure_control; then
		log "the tunnel control directory could not be created"
		down
	fi
	while true; do
		pause_for_control
		if [ "$control_restart" = 1 ] || [ "$want_tunnel" = 0 ]; then
			if tunnel_is_up || [ -n "$pid" ]; then
				log "closing the tunnel"
				close_wireguard
			fi
			control_restart=0
		fi
		if [ "$want_tunnel" = 0 ]; then
			continue
		fi
		if ! tunnel_is_up; then
			open_tunnel || true
			continue
		fi
		if ! controller_is_current; then
			log_waiting "controller $CONTAINER is not running; closing the tunnel"
			close_wireguard
			continue
		fi
		if ! tunnel_is_up; then
			log "wireguard-go or the utun is gone; closing the tunnel"
			close_wireguard
			continue
		fi
		key=$(read_controller_key || true)
		port=$(published_udp_port || true)
		if [ -n "$key" ] && [ "$key" != "$cpub" ]; then
			log "controller public key changed"
			if ! "$WG_BIN" set "$iface" peer "$cpub" remove; then
				close_wireguard
				continue
			fi
			cpub=$key
			if [ -n "$port" ]; then
				uport=$port
			fi
			if ! set_peer; then
				close_wireguard
				continue
			fi
		elif [ -n "$port" ] && [ "$port" != "$uport" ]; then
			log "published UDP port changed to $port"
			uport=$port
			if ! set_peer; then
				close_wireguard
				continue
			fi
		fi
	done
}

# Reads the app.path contents on stdin. It must be exactly one line, with or without
# a final newline: an absolute path ending in .app, no control characters, and no
# empty, "." or ".." component. Nothing is trimmed.
parse_app_path() {
	path=$(LC_ALL=C /usr/bin/awk '
		NR == 1 { line = $0; next }
		{ bad = 1 }
		END {
			if (NR != 1 || bad || line ~ /[[:cntrl:]]/) exit 1
			print line
		}
	') || return 1
	case "$path" in
	/*.app) ;;
	*) return 1 ;;
	esac
	case "$path" in
	*//*|*/../*|*/..|*/./*|*/.|*/.app) return 1 ;;
	esac
	printf '%s\n' "$path"
}

# The record must be a root-owned plain file that is not group- or world-writable.
read_app_bundle_path() {
	[ -f "$APP_PATH_FILE" ] && [ ! -L "$APP_PATH_FILE" ] || return 1
	info=$(/usr/bin/stat -f '%u %Lp' "$APP_PATH_FILE" 2>/dev/null) || return 1
	set -- $info
	[ "${1:-}" = 0 ] || return 1
	mode_is_gw_writable "${2:-}" && return 1
	parse_app_path <"$APP_PATH_FILE"
}

# Prints present, gone, or unknown for a bundle path. Gone means the path does not
# exist or is not a directory. A lookup the system refuses, such as a folder the
# root helper has no privacy permission for, is unknown, not gone.
bundle_dir_state() {
	if msg=$(LC_ALL=C /usr/bin/stat -L -f '%HT' -- "$1" 2>&1); then
		if [ "$msg" = "Directory" ]; then
			printf 'present\n'
		elif [ -n "$msg" ]; then
			printf 'gone\n'
		else
			printf 'unknown\n'
		fi
		return 0
	fi
	case "$msg" in
	*": No such file or directory" | *": Not a directory") printf 'gone\n' ;;
	*) printf 'unknown\n' ;;
	esac
}

# A missing or untrusted app.path is gone.
app_bundle_state() {
	if ! path=$(read_app_bundle_path); then
		printf 'gone\n'
		return 0
	fi
	bundle_dir_state "$path"
}

remove_real_dir() {
	link=$1
	want=$2
	if [ ! -e "$link" ] && [ ! -L "$link" ]; then
		return 0
	fi
	if [ -L "$link" ]; then
		log "refusing to remove symlink $link"
		return 0
	fi
	if [ ! -d "$link" ]; then
		/bin/rm -f "$link"
		return 0
	fi
	got=$(CDPATH= cd -- "$link" && pwd -P) || {
		log "refusing to remove $link"
		return 0
	}
	if [ "$got" != "$want" ]; then
		log "refusing to remove $link because it resolved to $got"
		return 0
	fi
	/bin/rm -rf "$got"
}

remove_real_file() {
	link=$1
	if [ ! -e "$link" ] && [ ! -L "$link" ]; then
		return 0
	fi
	if [ -L "$link" ] || [ -f "$link" ]; then
		/bin/rm -f "$link"
		return 0
	fi
	log "refusing to remove $link because it is not a file"
}

remove_hosts_block() {
	[ -f "$HOSTS_FILE" ] && [ ! -L "$HOSTS_FILE" ] || return 0
	/usr/bin/grep -Fxq "$HOSTS_BEGIN" "$HOSTS_FILE" || return 0
	dir=$(/usr/bin/dirname "$HOSTS_FILE")
	tmp=$(/usr/bin/mktemp "${dir}/.whalias-hosts.XXXXXX") || return 0
	if ! /usr/bin/awk -v begin="$HOSTS_BEGIN" -v end="$HOSTS_END" '
		$0 == begin {
			if (depth != 0) bad = 1
			depth = 1
			found = 1
			next
		}
		$0 == end {
			if (depth != 1) bad = 1
			depth = 0
			next
		}
		depth == 0 { print }
		END { exit (bad || depth != 0 || !found) ? 1 : 0 }
	' "$HOSTS_FILE" >"$tmp"; then
		log "left $HOSTS_FILE unchanged because the Whalias block is not paired"
		/bin/rm -f "$tmp"
		return 0
	fi
	info=$(/usr/bin/stat -f '%u %g %Mp%Lp' "$HOSTS_FILE" 2>/dev/null) || info=""
	set -- $info
	if [ -z "${1:-}" ] || [ -z "${2:-}" ] || [ -z "${3:-}" ]; then
		log "left $HOSTS_FILE unchanged because its permissions could not be read"
		/bin/rm -f "$tmp"
		return 0
	fi
	/usr/sbin/chown "$1:$2" "$tmp" 2>/dev/null || true
	if ! /bin/chmod "$3" "$tmp" 2>/dev/null; then
		log "left $HOSTS_FILE unchanged because its permissions could not be preserved"
		/bin/rm -f "$tmp"
		return 0
	fi
	if /bin/mv -f "$tmp" "$HOSTS_FILE"; then
		log "removed the Whalias block from $HOSTS_FILE"
	else
		log "could not rewrite $HOSTS_FILE"
		/bin/rm -f "$tmp"
	fi
}

# internal/ca issues a self-issued root as O=Whalias, CN=Whalias. Only that exact
# subject and issuer is ours; another certificate is left alone.
cert_is_whalias() {
	subject=$(/usr/bin/openssl x509 -in "$1" -noout -subject -nameopt RFC2253 2>/dev/null || true)
	subject=${subject#subject=}
	subject=${subject# }
	issuer=$(/usr/bin/openssl x509 -in "$1" -noout -issuer -nameopt RFC2253 2>/dev/null || true)
	issuer=${issuer#issuer=}
	issuer=${issuer# }
	[ "$subject" = "CN=Whalias,O=Whalias" ] && [ "$issuer" = "CN=Whalias,O=Whalias" ]
}

# Writes each PEM certificate in $1 to $2/cert.1, $2/cert.2, and so on.
split_pem_certs() {
	/usr/bin/awk -v base="$2/cert" '
		/-----BEGIN CERTIFICATE-----/ { if (inside) close(out); n++; out = base "." n; inside = 1 }
		inside { print > out }
		/-----END CERTIFICATE-----/ { if (inside) close(out); inside = 0 }
	' "$1"
}

# Prints the certificate's SHA-256 fingerprint as 64 uppercase hex digits.
cert_sha256_hex() {
	fp=$(/usr/bin/openssl x509 -in "$1" -noout -fingerprint -sha256 2>/dev/null || true)
	hex=$(printf '%s\n' "$fp" | /usr/bin/sed -n 's/.*Fingerprint=\([0-9A-Fa-f:]*\)$/\1/p' | /usr/bin/tr -d ':' | /usr/bin/tr '[:lower:]' '[:upper:]')
	case "$hex" in
	'' | *[!0-9A-F]*) return 1 ;;
	esac
	[ "${#hex}" -eq 64 ] || return 1
	printf '%s\n' "$hex"
}

single_pem_cert() {
	[ -f "$1" ] && [ ! -L "$1" ] || return 1
	[ "$(/usr/bin/grep -c -- '-----BEGIN ' "$1" 2>/dev/null || true)" = 1 ] || return 1
	[ "$(/usr/bin/grep -c -- '-----BEGIN CERTIFICATE-----' "$1" 2>/dev/null || true)" = 1 ] || return 1
	[ "$(/usr/bin/grep -c -- '-----END CERTIFICATE-----' "$1" 2>/dev/null || true)" = 1 ] || return 1
}

forget_cert_file() {
	single_pem_cert "$1" || return 0
	cert_is_whalias "$1" || return 0
	/usr/bin/security remove-trusted-cert -d "$1" >/dev/null 2>&1 || true
	hex=$(cert_sha256_hex "$1") || return 0
	if /usr/bin/security delete-certificate -Z "$hex" "$SYSKEYCHAIN" >/dev/null 2>&1; then
		log "removed Whalias certificate $hex from $SYSKEYCHAIN"
	fi
}

# Forget the recorded ca.pem, then every remaining Whalias root in the System
# keychain, so an older or rotated root does not stay trusted. The split files live
# in a private mktemp -d directory so no other user can pre-create their names.
remove_ca() {
	if [ -d "$ETC_DIR" ] && [ ! -L "$ETC_DIR" ]; then
		forget_cert_file "${ETC_DIR}/ca.pem"
	fi
	work=$(/usr/bin/mktemp -d "${TMPDIR:-/tmp}/whalias-ca.XXXXXX") || {
		log "could not search $SYSKEYCHAIN for Whalias certificates"
		return 0
	}
	/usr/bin/security find-certificate -a -c Whalias -p "$SYSKEYCHAIN" >"$work/all.pem" 2>/dev/null || true
	split_pem_certs "$work/all.pem" "$work"
	i=1
	while [ -f "$work/cert.$i" ]; do
		forget_cert_file "$work/cert.$i"
		i=$((i + 1))
	done
	/bin/rm -rf "$work"
}

# Stop and remove the labelled controller, an ordinary bridge named whalias, and
# the whalias-data volume. A container or network that only shares the name is
# left alone. Other containers on the bridge are disconnected and keep running.
# If the engine does not answer, those three objects stay.
engine_remove_whalias() {
	if ! engine_open; then
		log "Docker did not answer. The whalias container, bridge, and volume were left."
		return 0
	fi
	if ! engine_http GET "/v${ENGINE_API}/containers/${CONTAINER}/json"; then
		log "the whalias container was left (Docker did not answer)"
	else
		case "$ENGINE_CODE" in
		200)
			role=$(format_inspect "$ENGINE_BODY" role || true)
			engine_cleanup
			if [ "$role" = controller ]; then
				engine_http DELETE "/v${ENGINE_API}/containers/${CONTAINER}?force=true" || true
				case "$ENGINE_CODE" in
				200 | 204 | 404) ;;
				*) log "the whalias container was left (HTTP ${ENGINE_CODE})" ;;
				esac
				engine_cleanup
			else
				log "A container named whalias exists without the dev.whalias.role=controller label and was left alone."
			fi
			;;
		404) engine_cleanup ;;
		*)
			log "the whalias container was left (HTTP ${ENGINE_CODE})"
			engine_cleanup
			;;
		esac
	fi
	if ! engine_http GET "/v${ENGINE_API}/networks/${CONTAINER}"; then
		log "the whalias bridge was left (Docker did not answer)"
	elif [ "$ENGINE_CODE" = 200 ]; then
		meta=$(format_inspect "$ENGINE_BODY" network || true)
		ids=$(format_inspect "$ENGINE_BODY" ids || true)
		engine_cleanup
		tab=$(printf '\t')
		case "$meta" in
		"bridge${tab}false")
			if [ -n "$ids" ]; then
				body=$(/usr/bin/mktemp "${TMPDIR:-/tmp}/whalias-disc.XXXXXX") || body=""
				if [ -n "$body" ]; then
					while IFS= read -r id; do
						valid_cid "$id" || continue
						printf '{"Container":"%s"}\n' "$id" >"$body"
						engine_http POST "/v${ENGINE_API}/networks/${CONTAINER}/disconnect" "$body" || true
						engine_cleanup
					done <<EOF
$ids
EOF
					/bin/rm -f "$body"
				fi
			fi
			engine_http DELETE "/v${ENGINE_API}/networks/${CONTAINER}" || true
			case "$ENGINE_CODE" in
			200 | 204 | 404) ;;
			*) log "the whalias bridge was left (HTTP ${ENGINE_CODE})" ;;
			esac
			engine_cleanup
			;;
		*)
			log "The whalias network is not an ordinary bridge and was left alone."
			;;
		esac
	elif [ "$ENGINE_CODE" != 404 ]; then
		log "the whalias bridge was left (HTTP ${ENGINE_CODE})"
		engine_cleanup
	else
		engine_cleanup
	fi
	engine_http DELETE "/v${ENGINE_API}/volumes/${VOLUME}" || true
	case "$ENGINE_CODE" in
	200 | 204 | 404) ;;
	*) log "the whalias-data volume was left (HTTP ${ENGINE_CODE})" ;;
	esac
	engine_cleanup
}

# helper.sh is removed after the other files in this directory.
remove_libexec() {
	d=$WG_LIBEXEC_DIR
	[ -d "$d" ] && [ ! -L "$d" ] || return 0
	got=$(CDPATH= cd -- "$d" && pwd -P) || return 0
	if [ "$got" != /usr/local/libexec/whalias ]; then
		log "refusing to remove $d because it resolved to $got"
		return 0
	fi
	/bin/rm -f \
		"$d/wireguard-go" \
		"$d/wg" \
		"$d/wireguard-go.LICENSE" \
		"$d/wireguard-tools.COPYING" \
		"$d/wireguard-tools.MIT"
	if [ -d "$d/licenses" ] && [ ! -L "$d/licenses" ]; then
		lic=$(CDPATH= cd -- "$d/licenses" && pwd -P) || lic=""
		if [ "$lic" = /usr/local/libexec/whalias/licenses ]; then
			/bin/rm -f \
				"$d/licenses/wireguard-go.LICENSE" \
				"$d/licenses/wireguard-tools.COPYING" \
				"$d/licenses/wireguard-tools.MIT"
			/bin/rmdir "$d/licenses" 2>/dev/null || log "left $d/licenses in place"
		fi
	fi
	/bin/rm -f "$d/helper.sh"
	/bin/rmdir "$d" 2>/dev/null || log "left $d in place"
}

# Same cleanup as the window, the whalias command, and a cask uninstall.
# The helper's own files go last. This process exits.
uninstall_self() {
	set +e
	trap '' EXIT TERM INT HUP
	uninstalling=1
	log "Whalias.app is gone. Uninstalling."
	select_wireguard_pair || fallback_wg_bin || true
	teardown_tunnel
	engine_remove_whalias
	remove_ca
	remove_hosts_block
	remove_real_file "$RESOLVER"
	remove_real_dir "$ETC_DIR" /private/etc/whalias
	remove_real_file "$CLI"
	remove_real_dir "$STATE" /private/var/lib/whalias
	remove_real_dir "$RUNDIR" /private/var/run/whalias
	remove_real_dir "$LOG_DIR" /private/var/log/whalias
	remove_real_file "$PLIST"
	remove_libexec
	/bin/launchctl bootout "system/${LABEL}" >/dev/null 2>&1 || true
	exit 0
}

if [ "$(/usr/bin/id -u)" -ne 0 ]; then
	printf '%s must run as root\n' "$LABEL" >&2
	exit 1
fi

umask 022
case "${1:-}" in
down)
	select_wireguard_pair || fallback_wg_bin || true
	down
	;;
"")
	case "$(app_bundle_state)" in
	present) ;;
	gone) uninstall_self ;;
	*) log "the recorded Whalias.app could not be checked. Uninstall was not run." ;;
	esac
	trap 'down' EXIT TERM INT HUP
	run
	;;
*)
	printf 'usage: %s [down]\n' "$0" >&2
	exit 2
	;;
esac
