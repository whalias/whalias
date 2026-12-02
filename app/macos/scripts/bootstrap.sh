#!/bin/sh
# Root steps for one administrator prompt. The Whalias window does not stay
# root. WireGuard binaries are copied only when the package slice has filled
# Contents/Resources/wireguard. This script does not search PATH and does not
# look up a Docker desktop application or a named desktop context. Every
# docker command runs as the logged-in user, never as root.
#
# Scratch files live in one private mktemp -d directory under /tmp. Files are
# installed with install -S, which renames a temporary file over the target,
# so a link planted at a target name is replaced, not written through.
set -eu
PATH=/usr/bin:/bin:/usr/sbin:/sbin
LC_ALL=C
TMPDIR=/tmp
export PATH LC_ALL TMPDIR
umask 022
unset DOCKER_CONTEXT DOCKER_CERT_PATH DOCKER_TLS_VERIFY
unset http_proxy https_proxy HTTP_PROXY HTTPS_PROXY ALL_PROXY all_proxy NO_PROXY no_proxy

RES=$(CDPATH= cd -- "$(/usr/bin/dirname "$0")" && pwd -P)

APP=""
DOCKER_BIN=""
SOCKET=""
SOURCE="dockerhub"
LOCAL_DIR=""
TARGET_USER=""
TARGET_UID=""
TARGET_GID=""
TARGET_HOME=""
DIGEST=""
NAMES=""
WORK=""

ETC_DIR=/etc/whalias
CONFIG=/etc/whalias/config.env
CA_PEM=/etc/whalias/ca.pem
# Written by untrust-ca. While it exists, repair does not trust the CA again;
# only trust-ca or a fresh install does.
CA_UNTRUSTED=/etc/whalias/ca.untrusted
STATE=/var/lib/whalias
APP_PATH_FILE=/var/lib/whalias/app.path
HOSTFILE=/var/lib/whalias/docker.host
KEYDIR=/var/lib/whalias/keys
LIBEXEC=/usr/local/libexec/whalias
LOG_DIR=/var/log/whalias
PLIST=/Library/LaunchDaemons/dev.whalias.tunnel.plist
RESOLVER=/etc/resolver/wha.internal
CLI=/usr/local/bin/whalias
SYSKEYCHAIN=/Library/Keychains/System.keychain
HOSTS_FILE=/etc/hosts
HOSTS_BEGIN="# BEGIN Whalias"
HOSTS_END="# END Whalias"
DATA_VOLUME=/System/Volumes/Data
PLACEHOLDER_DIGEST="sha256:0000000000000000000000000000000000000000000000000000000000000000"

die() {
	printf '%s\n' "$*" >&2
	exit 1
}

cleanup() {
	if [ -n "$WORK" ]; then
		/bin/rm -rf "$WORK"
	fi
}

# The helper treats anything but a mode with no group or other write bit as
# untrusted, so the same test is used here.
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

# Succeeds when the directory and every parent up to / are root-owned and not
# group- or world-writable, so no other account can swap a file root installs.
root_chain_ok() {
	dir=$1
	while :; do
		info=$(/usr/bin/stat -f '%u %Lp' "$dir" 2>/dev/null) || return 1
		set -- $info
		[ "${1:-}" = 0 ] || return 1
		mode_is_gw_writable "${2:-}" && return 1
		if [ "$dir" = / ]; then
			return 0
		fi
		dir=$(/usr/bin/dirname "$dir")
	done
}

# Checks the nearest existing ancestor of $1 before creating any directory
# underneath it, so root never creates a directory through a non-root or
# symlinked parent.
check_parent_root_chain() {
	p=$(/usr/bin/dirname "$1")
	while [ ! -e "$p" ] && [ ! -L "$p" ] && [ "$p" != / ]; do
		p=$(/usr/bin/dirname "$p")
	done
	[ -d "$p" ] || die "$p is not a directory. $1 was left unchanged."
	rp=$(CDPATH= cd -- "$p" && pwd -P) || die "$p could not be opened."
	root_chain_ok "$rp" || die "$p or a parent directory is writable by an account other than root."
}

# A directory Whalias owns: created root:wheel 0755 when missing, never a
# link, resolving to the canonical path, and root-only all the way up.
owned_dir() {
	d=$1
	want=$2
	if [ -L "$d" ] || { [ -e "$d" ] && [ ! -d "$d" ]; }; then
		die "$d is not a plain directory. It was left unchanged."
	fi
	if [ ! -d "$d" ]; then
		check_parent_root_chain "$d"
		/usr/bin/install -d -o root -g wheel -m 755 "$d"
	fi
	got=$(CDPATH= cd -- "$d" && pwd -P) || die "$d could not be opened."
	[ "$got" = "$want" ] || die "$d resolved to $got. It was left unchanged."
	root_chain_ok "$(/usr/bin/dirname "$got")" || die "$d parent directory is writable by an account other than root."
	/usr/sbin/chown root:wheel "$got"
	/bin/chmod 755 "$got"
	root_chain_ok "$got" || die "$d or a parent directory is writable by an account other than root."
}

# A system directory Whalias writes one file into. It is created when missing
# and is not re-owned when it exists.
system_dir() {
	d=$1
	want=$2
	if [ -L "$d" ] || { [ -e "$d" ] && [ ! -d "$d" ]; }; then
		die "$d is not a plain directory. It was left unchanged."
	fi
	if [ ! -d "$d" ]; then
		check_parent_root_chain "$d"
		/usr/bin/install -d -o root -g wheel -m 755 "$d"
	fi
	got=$(CDPATH= cd -- "$d" && pwd -P) || die "$d could not be opened."
	[ "$got" = "$want" ] || die "$d resolved to $got. It was left unchanged."
	root_chain_ok "$got" || die "$d or a parent directory is writable by an account other than root."
}

# /usr/local/bin can belong to a package manager's user. Its owner is left as
# it is; install -S still replaces a planted link instead of following it.
command_dir() {
	d=/usr/local/bin
	if [ -L /usr/local ] || { [ -e /usr/local ] && [ ! -d /usr/local ]; }; then
		die "/usr/local is not a plain directory. The whalias command was not installed."
	fi
	if [ -d /usr/local ]; then
		ul=$(CDPATH= cd -- /usr/local && pwd -P) || die "/usr/local could not be opened."
		[ "$ul" = /usr/local ] || die "/usr/local resolved to $ul. The whalias command was not installed."
	fi
	if [ -L "$d" ] || { [ -e "$d" ] && [ ! -d "$d" ]; }; then
		die "$d is not a plain directory. The whalias command was not installed."
	fi
	if [ ! -d "$d" ]; then
		/usr/bin/install -d -o root -g wheel -m 755 "$d"
	fi
	got=$(CDPATH= cd -- "$d" && pwd -P) || die "$d could not be opened."
	[ "$got" = "$d" ] || die "$d resolved to $got. The whalias command was not installed."
}

# put_file <dest> <mode> <scratch name>: stdin becomes dest, root:wheel.
put_file() {
	tmp="$WORK/$3"
	/bin/rm -f "$tmp"
	/bin/cat >"$tmp"
	/usr/bin/install -S -o root -g wheel -m "$2" "$tmp" "$1"
	/bin/rm -f "$tmp"
}

[ "$(/usr/bin/id -u)" -eq 0 ] || die "Whalias setup must run as root."

# The same rule the helper applies to app.path, plus what makes a bundle a bad
# record: a translocated copy, a disk image or external volume that is not
# mounted at boot, and a path through a link. A path the helper cannot trust,
# or a bundle that is gone at boot, makes the helper uninstall Whalias.
validate_app_path() {
	p=$1
	case "$p" in
	/*.app) ;;
	*) die "The app path must be an absolute path ending in .app." ;;
	esac
	case "$p" in
	*[[:cntrl:]]*) die "The app path has a control character." ;;
	esac
	case "$p" in
	*//* | */./* | */. | */../* | */.. | */.app)
		die "The app path has an empty, . or .. component, or an empty bundle name."
		;;
	esac
	case "$p" in
	*AppTranslocation*)
		die "Whalias is in an App Translocation folder. Move it to /Applications and open that copy."
		;;
	esac
	case "$p" in
	/[Vv][Oo][Ll][Uu][Mm][Ee][Ss]/*)
		die "Whalias is running from a disk image or an external volume. Move it to /Applications and open that copy."
		;;
	esac
	[ -d "$p" ] && [ ! -L "$p" ] || die "The app bundle is not a directory."
	got=$(CDPATH= cd -- "$p" 2>/dev/null && pwd -P) || die "The app bundle could not be opened. Move it to /Applications and open that copy."
	[ "$got" = "$p" ] || die "The app path goes through a link to $got. Open that copy instead."
	dev=$(/usr/bin/stat -f '%d' "$p") || die "The app bundle could not be checked."
	data=$(/usr/bin/stat -f '%d' "$DATA_VOLUME") || die "The startup disk could not be checked."
	[ "$dev" = "$data" ] || die "Whalias is not on the startup disk. Move it to /Applications and open that copy."
}

# This script must be the one inside the bundle being recorded, so app.path
# and the installed helper come from the same copy.
require_own_bundle() {
	validate_app_path "$APP"
	[ "$RES" = "$APP/Contents/Resources" ] || die "This setup script is not inside $APP."
}

validate_socket_format() {
	case "$1" in
	unix:///*) ;;
	*) die "The Docker socket must be a unix:// URL." ;;
	esac
	case "$1" in
	*[[:space:]]* | *[[:cntrl:]]* | *..*) die "The Docker socket is not a single absolute path." ;;
	esac
}

validate_socket() {
	validate_socket_format "$1"
	sock=${1#unix://}
	[ -S "$sock" ] || die "The Docker socket is not a socket."
}

validate_docker_bin() {
	[ -n "$1" ] || return 0
	case "$1" in
	/*) ;;
	*) die "The docker client path must be absolute." ;;
	esac
	case "$1" in
	*[[:cntrl:]]* | *=*) die "The docker client path is not valid." ;;
	esac
}

validate_digest() {
	if placeholder_digest; then
		die "The Docker Hub image digest is a placeholder. Refusing to pull it. Choose a local build, or wait until a release digest is set."
	fi
	case "$DIGEST" in
	sha256:*) hex=${DIGEST#sha256:} ;;
	*) die "The image digest is not a sha256 digest." ;;
	esac
	case "$hex" in
	*[!0-9a-f]*) die "The image digest is not a sha256 digest." ;;
	esac
	[ "${#hex}" -eq 64 ] || die "The image digest is not a sha256 digest."
}

validate_local_dir() {
	case "$1" in
	/*) ;;
	*) die "The local build path must be absolute." ;;
	esac
	case "$1" in
	*[[:space:]]* | *[[:cntrl:]]* | *//* | */./* | */. | */../* | */.. | *=*)
		die "The local build path is not a plain absolute directory."
		;;
	esac
	[ -d "$1" ] || die "The local build path is not a directory."
	[ -f "$1/Dockerfile" ] || die "The local build path has no Dockerfile."
}

placeholder_digest() {
	[ "$DIGEST" = "$PLACEHOLDER_DIGEST" ]
}

parse_args() {
	while [ $# -gt 0 ]; do
		[ $# -ge 2 ] || die "Setup argument $1 has no value."
		case "$1" in
		--app) APP=$2 ;;
		--docker) DOCKER_BIN=$2 ;;
		--socket) SOCKET=$2 ;;
		--source) SOURCE=$2 ;;
		--local-dir) LOCAL_DIR=$2 ;;
		--user) TARGET_USER=$2 ;;
		--uid) TARGET_UID=$2 ;;
		--gid) TARGET_GID=$2 ;;
		--home) TARGET_HOME=$2 ;;
		--digest) DIGEST=$2 ;;
		--names) NAMES=$2 ;;
		*) die "Unknown setup argument." ;;
		esac
		shift 2
	done
	case "$SOURCE" in
	dockerhub | local) ;;
	*) die "The image source must be dockerhub or local." ;;
	esac
}

require_identity() {
	[ -n "$TARGET_USER" ] && [ -n "$TARGET_UID" ] && [ -n "$TARGET_GID" ] && [ -n "$TARGET_HOME" ] || die "The logged-in user was not provided."
	case "$TARGET_USER" in
	*[!A-Za-z0-9._-]* | -*) die "The logged-in user name is not valid." ;;
	esac
	case "$TARGET_UID" in
	*[!0-9]* | 0 | "") die "The logged-in user id is not valid." ;;
	esac
	case "$TARGET_GID" in
	*[!0-9]* | "") die "The logged-in group id is not valid." ;;
	esac
	[ "$(/usr/bin/id -u "$TARGET_USER" 2>/dev/null)" = "$TARGET_UID" ] || die "The logged-in user name and id do not match."
	case "$TARGET_HOME" in
	/*) ;;
	*) die "The home directory must be absolute." ;;
	esac
	case "$TARGET_HOME" in
	*[[:cntrl:]]* | *=* | */../* | */..) die "The home directory is not valid." ;;
	esac
	[ -d "$TARGET_HOME" ] || die "The home directory does not exist."
}

run_docker() {
	validate_docker_bin "$DOCKER_BIN"
	[ -n "$DOCKER_BIN" ] && [ -x "$DOCKER_BIN" ] || return 1
	if [ -n "$SOCKET" ]; then
		/usr/bin/sudo -n -u "$TARGET_USER" -H \
			/usr/bin/env -u DOCKER_CONTEXT -u DOCKER_CERT_PATH -u DOCKER_TLS_VERIFY \
			HOME="$TARGET_HOME" \
			USER="$TARGET_USER" \
			LOGNAME="$TARGET_USER" \
			DOCKER_HOST="$SOCKET" \
			PATH="/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin" \
			"$DOCKER_BIN" "$@"
	else
		/usr/bin/sudo -n -u "$TARGET_USER" -H \
			/usr/bin/env -u DOCKER_CONTEXT -u DOCKER_CERT_PATH -u DOCKER_TLS_VERIFY -u DOCKER_HOST \
			HOME="$TARGET_HOME" \
			USER="$TARGET_USER" \
			LOGNAME="$TARGET_USER" \
			PATH="/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin" \
			"$DOCKER_BIN" "$@"
	fi
}

docker_answers() {
	run_docker info >/dev/null 2>&1
}

install_tree() {
	owned_dir "$ETC_DIR" /private/etc/whalias
	system_dir /etc/resolver /private/etc/resolver
	system_dir /Library/LaunchDaemons /Library/LaunchDaemons
	system_dir /usr/local/libexec /usr/local/libexec
	owned_dir "$LIBEXEC" /usr/local/libexec/whalias
	command_dir
	system_dir /var/lib /private/var/lib
	owned_dir "$STATE" /private/var/lib/whalias
	owned_dir "$LOG_DIR" /private/var/log/whalias
	d="$STATE/docker-config"
	if [ -L "$d" ] || { [ -e "$d" ] && [ ! -d "$d" ]; }; then
		die "$d is not a plain directory. It was left unchanged."
	fi
	/usr/bin/install -d -o root -g wheel -m 700 "$d"
	/usr/sbin/chown root:wheel "$d"
	/bin/chmod 700 "$d"
	# The controller writes its public key here, so the logged-in user owns it.
	if [ -L "$KEYDIR" ] || { [ -e "$KEYDIR" ] && [ ! -d "$KEYDIR" ]; }; then
		die "$KEYDIR is not a plain directory. It was left unchanged."
	fi
	if [ ! -d "$KEYDIR" ]; then
		/bin/mkdir "$KEYDIR"
	fi
	/usr/sbin/chown -h "$TARGET_UID:$TARGET_GID" "$KEYDIR"
	/bin/chmod -h 755 "$KEYDIR"
}

write_config() {
	if [ "$SOURCE" = local ]; then
		validate_local_dir "$LOCAL_DIR"
		printf '%s\n' "WHALIAS_IMAGE_SOURCE=local" "WHALIAS_LOCAL_DIR=$LOCAL_DIR" | put_file "$CONFIG" 644 config.env
	else
		printf '%s\n' "WHALIAS_IMAGE_SOURCE=dockerhub" | put_file "$CONFIG" 644 config.env
	fi
}

write_app_path() {
	require_own_bundle
	printf '%s\n' "$APP" | put_file "$APP_PATH_FILE" 644 app.path
}

write_socket() {
	[ -n "$SOCKET" ] || return 0
	validate_socket_format "$SOCKET"
	sock=${SOCKET#unix://}
	[ -S "$sock" ] || return 0
	printf '%s\n' "$SOCKET" | put_file "$HOSTFILE" 600 docker.host
}

install_files() {
	install_tree
	write_config
	write_socket
	# The helper reads this before it will stay up. Bootstrap checks it again.
	write_app_path
	printf '%s\n' 'nameserver 127.0.0.1' 'port 5387' | put_file "$RESOLVER" 644 resolver
	[ -f "$RES/helper.sh" ] || die "The app bundle is missing helper.sh."
	[ -f "$RES/dev.whalias.tunnel.plist" ] || die "The app bundle is missing the tunnel plist."
	[ -f "$RES/whalias" ] || die "The app bundle is missing the whalias command."
	/usr/bin/install -S -o root -g wheel -m 755 "$RES/helper.sh" "$LIBEXEC/helper.sh"
	/usr/bin/install -S -o root -g wheel -m 644 "$RES/dev.whalias.tunnel.plist" "$PLIST"
	/usr/bin/install -S -o root -g wheel -m 755 "$RES/whalias" "$CLI"
	if [ -f "$RES/wireguard/wireguard-go" ] && [ -f "$RES/wireguard/wg" ]; then
		/usr/bin/install -S -o root -g wheel -m 755 "$RES/wireguard/wireguard-go" "$LIBEXEC/wireguard-go"
		/usr/bin/install -S -o root -g wheel -m 755 "$RES/wireguard/wg" "$LIBEXEC/wg"
		for lic in wireguard-go.LICENSE wireguard-tools.COPYING wireguard-tools.MIT; do
			if [ -f "$RES/wireguard/$lic" ]; then
				/usr/bin/install -S -o root -g wheel -m 644 "$RES/wireguard/$lic" "$LIBEXEC/$lic"
			fi
		done
	else
		printf '%s\n' "This app build has no WireGuard binaries. The helper selects a Homebrew pair, then /usr/local/libexec/whalias."
	fi
}

# Callers test this function's status, which turns errexit off inside it, so
# each step returns its own failure.
prepare_image() {
	if [ "$SOURCE" = local ]; then
		validate_local_dir "$LOCAL_DIR"
		run_docker build -t whalias:local "$LOCAL_DIR" || return 1
		IMAGE=whalias:local
		return 0
	fi
	validate_digest
	IMAGE="docker.io/whalias/whalias@${DIGEST}"
	run_docker pull "$IMAGE" || return 1
}

ensure_network() {
	if run_docker network inspect whalias >/dev/null 2>&1; then
		internal=$(run_docker network inspect --format '{{.Internal}}' whalias)
		driver=$(run_docker network inspect --format '{{.Driver}}' whalias)
		[ "$internal" = false ] || die "A network named whalias exists and it is internal. It was left unchanged."
		[ "$driver" = bridge ] || die "A network named whalias exists and it is not a bridge. It was left unchanged."
		return 0
	fi
	run_docker network create --label dev.whalias.role=network whalias >/dev/null
}

ensure_volume() {
	if run_docker volume inspect whalias-data >/dev/null 2>&1; then
		return 0
	fi
	run_docker volume create whalias-data >/dev/null
}

valid_cid() {
	case "$1" in
	*[!0-9a-f]*) return 1 ;;
	esac
	[ "${#1}" -eq 64 ]
}

# A container is the controller only when it carries the controller label.
# Its CA becomes a trusted root, so a container that merely has the name is
# not enough. Prints the container ID on success so callers can exec by ID.
controller_cid() {
	raw=$(run_docker container inspect --format '{{.Id}} {{index .Config.Labels "dev.whalias.role"}}' whalias 2>/dev/null) || return 1
	cid=${raw%% *}
	label=${raw#* }
	[ "$cid $label" = "$raw" ] || return 1
	[ "$label" = controller ] || return 1
	valid_cid "$cid" || return 1
	printf '%s\n' "$cid"
}

controller_is_whalias() {
	controller_cid >/dev/null
}

ensure_container() {
	if run_docker container inspect whalias >/dev/null 2>&1; then
		if ! controller_is_whalias; then
			printf '%s\n' "A container named whalias exists without the dev.whalias.role=controller label. It was left unchanged, and its certificate was not trusted." >&2
			return 1
		fi
		run_docker start whalias >/dev/null 2>&1 || true
		return 0
	fi
	if [ "$SOURCE" = dockerhub ] && placeholder_digest; then
		printf '%s\n' "The Docker Hub digest is a placeholder. The whalias container was not created." >&2
		return 1
	fi
	prepare_image || return 1
	key_mount=$(CDPATH= cd -- "$KEYDIR" && pwd -P) || return 1
	[ "$key_mount" = /private/var/lib/whalias/keys ] || return 1
	# OrbStack uses this label for the container icon.
	run_docker run -d \
		--name whalias \
		--network whalias \
		--restart=always \
		--privileged \
		--label dev.whalias.role=controller \
		--label dev.orbstack.icon=https://whalias.dev/assets/logo.svg \
		--env-file "$CONFIG" \
		-v /var/run/docker.sock:/var/run/docker.sock \
		-v "${key_mount}:/keys" \
		-v whalias-data:/data \
		-p 127.0.0.1:5387:5387/tcp \
		-p 127.0.0.1:5387:5387/udp \
		-p 127.0.0.1::51820/udp \
		"$IMAGE" \
		controller >/dev/null
}

container_running() {
	cid=$(controller_cid) || return 1
	state=$(run_docker container inspect --format '{{.State.Running}}' "$cid" 2>/dev/null || true)
	[ "$state" = true ]
}

single_pem_cert() {
	[ -f "$1" ] && [ ! -L "$1" ] || return 1
	! /usr/bin/grep -q 'PRIVATE KEY' "$1" || return 1
	/usr/bin/awk '
		BEGIN { state = 0; body = 0 }
		{
			sub(/\r$/, "")
		}
		/^[[:space:]]*$/ { next }
		state == 0 {
			if ($0 != "-----BEGIN CERTIFICATE-----") { bad = 1; exit 1 }
			state = 1
			next
		}
		state == 1 {
			if ($0 == "-----END CERTIFICATE-----") {
				state = 2
				next
			}
			if ($0 !~ /^[A-Za-z0-9+\/=]+$/) { bad = 1; exit 1 }
			body++
			next
		}
		{ bad = 1; exit 1 }
		END { exit (!bad && state == 2 && body > 0) ? 0 : 1 }
	' "$1"
}

# internal/ca issues a self-issued root as O=Whalias, CN=Whalias. Only that
# exact subject and issuer is ours; a subject match alone is not.
cert_is_whalias() {
	subject=$(/usr/bin/openssl x509 -in "$1" -noout -subject -nameopt RFC2253 2>/dev/null || true)
	subject=${subject#subject=}
	subject=${subject# }
	issuer=$(/usr/bin/openssl x509 -in "$1" -noout -issuer -nameopt RFC2253 2>/dev/null || true)
	issuer=${issuer#issuer=}
	issuer=${issuer# }
	[ "$subject" = "CN=Whalias,O=Whalias" ] && [ "$issuer" = "CN=Whalias,O=Whalias" ]
}

# A trusted root vouches for every name it is not constrained from. The
# controller's root is a self-signed CA with pathlen:0, serverAuth EKU, and a
# critical name constraint that permits DNS, email, and URI only under
# wha.internal and excludes every IPv4 and IPv6 address; anything else is not
# added to the System keychain.
cert_is_constrained_root() {
	/usr/bin/openssl verify -CAfile "$1" "$1" >/dev/null 2>&1 || return 1
	text=$(/usr/bin/openssl x509 -in "$1" -noout -text 2>/dev/null) || return 1
	printf '%s\n' "$text" | /usr/bin/awk '
		/^        X509v3 extensions:[[:space:]]*$/ { in_ext = 1; cur = ""; sect = ""; next }
		in_ext && /^    Signature Algorithm:/ { in_ext = 0; cur = ""; sect = ""; next }
		!in_ext { next }
		/^            [^[:space:]]/ {
			hdr = $0
			sub(/^            /, "", hdr)
			sub(/[[:space:]]*$/, "", hdr)
			cur = hdr
			sect = ""
			if (cur == "X509v3 Basic Constraints: critical") seen_bc = 1
			else if (cur == "X509v3 Key Usage: critical") seen_ku = 1
			else if (cur == "X509v3 Extended Key Usage:" || cur == "X509v3 Extended Key Usage: critical") seen_eku = 1
			else if (cur == "X509v3 Name Constraints: critical") seen_nc = 1
			next
		}
		{
			val = $0
			sub(/^[[:space:]]*/, "", val)
			sub(/[[:space:]]*$/, "", val)
			if (val == "") next
		}
		cur == "X509v3 Basic Constraints: critical" {
			if (val == "CA:TRUE, pathlen:0") bc_ok++
			else bad = 1
			next
		}
		cur == "X509v3 Key Usage: critical" {
			if (val == "Certificate Sign, CRL Sign") ku_ok++
			else bad = 1
			next
		}
		cur == "X509v3 Extended Key Usage:" || cur == "X509v3 Extended Key Usage: critical" {
			if (val == "TLS Web Server Authentication") eku_ok++
			else bad = 1
			next
		}
		cur == "X509v3 Name Constraints: critical" {
			if (val == "Permitted:") { sect = "p"; next }
			if (val == "Excluded:") { sect = "e"; next }
			if (sect == "p") {
				if (val == "DNS:wha.internal") dns++
				else if (val == "email:wha.internal") email++
				else if (val == "URI:wha.internal") uri++
				else bad = 1
				next
			}
			if (sect == "e") {
				if (val == "IP:0.0.0.0/0.0.0.0") v4++
				else if (val == "IP:0:0:0:0:0:0:0:0/0:0:0:0:0:0:0:0") v6++
				else bad = 1
				next
			}
			bad = 1
		}
		END {
			exit (seen_bc && bc_ok == 1 && seen_ku && ku_ok == 1 &&
			      seen_eku && eku_ok == 1 && seen_nc &&
			      dns == 1 && email == 1 && uri == 1 &&
			      v4 == 1 && v6 == 1 && !bad) ? 0 : 1
		}
	'
}

ca_file_ok() {
	single_pem_cert "$1" && cert_is_whalias "$1" && cert_is_constrained_root "$1"
}

install_ca() {
	cid=$(controller_cid) || {
		printf '%s\n' "The whalias container is not the Whalias controller. Its certificate was not trusted." >&2
		return 1
	}
	pem="$WORK/ca.pem"
	i=0
	got=0
	while [ "$i" -lt 20 ]; do
		/bin/rm -f "$pem"
		if run_docker exec "$cid" whalias ca >"$pem" 2>/dev/null && ca_file_ok "$pem"; then
			got=1
			break
		fi
		/bin/sleep 1
		i=$((i + 1))
	done
	if [ "$got" != 1 ]; then
		/bin/rm -f "$pem"
		printf '%s\n' "The controller did not return one public Whalias root constrained to wha.internal." >&2
		return 1
	fi
	# A rotated root replaces the one recorded before, so the old one does not
	# stay trusted.
	if [ -f "$CA_PEM" ] && [ ! -L "$CA_PEM" ] && ! /usr/bin/cmp -s "$CA_PEM" "$pem"; then
		forget_cert_file "$CA_PEM"
	fi
	/usr/bin/install -S -o root -g wheel -m 644 "$pem" "$CA_PEM" || return 1
	/usr/bin/cmp -s "$pem" "$CA_PEM" || return 1
	/bin/rm -f "$pem"
	# The administrator shell cannot show a window. macOS refuses the trust
	# change from there: "no user interaction was possible." The logged-in
	# user's session can show the certificate prompt.
	if ! run_trust_settings add-trusted-cert -d -r trustRoot -k "$SYSKEYCHAIN" "$CA_PEM"; then
		printf '%s\n' "macOS did not trust the public CA. Approve the certificate prompt, then try again." >&2
		return 1
	fi
	/bin/rm -f "$CA_UNTRUSTED"
}

# Trust-settings changes need a GUI session, and the System keychain is only
# writable by root. Stay root, and enter the logged-in user's session so macOS
# can show the certificate prompt. Dropping to that user makes
# SecCertificateAddToKeychain fail with a write permissions error. With no
# logged-in user recorded, call security directly so tests can record the
# arguments.
run_trust_settings() {
	uid=${TARGET_UID:-}
	if [ -z "$uid" ]; then
		/usr/bin/security "$@"
		return
	fi
	/bin/launchctl asuser "$uid" /usr/bin/security "$@"
}

cert_sha256_hex() {
	fp=$(/usr/bin/openssl x509 -in "$1" -noout -fingerprint -sha256 2>/dev/null || true)
	hex=$(printf '%s\n' "$fp" | /usr/bin/sed -n 's/.*Fingerprint=\([0-9A-Fa-f:]*\)$/\1/p' | /usr/bin/tr -d ':' | /usr/bin/tr '[:lower:]' '[:upper:]')
	case "$hex" in
	'' | *[!0-9A-F]*) return 1 ;;
	esac
	[ "${#hex}" -eq 64 ] || return 1
	printf '%s\n' "$hex"
}

# Trust is removed before the certificate is deleted, both in the System
# keychain, and only for a single PEM that is exactly the Whalias root.
forget_cert_file() {
	single_pem_cert "$1" || return 0
	cert_is_whalias "$1" || return 0
	run_trust_settings remove-trusted-cert -d "$1" >/dev/null 2>&1 || true
	hex=$(cert_sha256_hex "$1") || return 0
	/usr/bin/security delete-certificate -Z "$hex" "$SYSKEYCHAIN" >/dev/null 2>&1 || true
}

# Writes each PEM certificate in $1 to $2.1, $2.2, and so on.
split_pem_certs() {
	/usr/bin/awk -v base="$2" '
		/-----BEGIN CERTIFICATE-----/ { if (inside) close(out); n++; out = base "." n; inside = 1 }
		inside { print > out }
		/-----END CERTIFICATE-----/ { if (inside) close(out); inside = 0 }
	' "$1"
}

untrust_ca() {
	if [ -f "$CA_PEM" ] && [ ! -L "$CA_PEM" ]; then
		forget_cert_file "$CA_PEM"
	fi
	kc="$WORK/keychain"
	/bin/rm -rf "$kc"
	/bin/mkdir -m 700 "$kc"
	/usr/bin/security find-certificate -a -c Whalias -p "$SYSKEYCHAIN" >"$kc/all.pem" 2>/dev/null || true
	split_pem_certs "$kc/all.pem" "$kc/cert"
	i=1
	while [ -f "$kc/cert.$i" ]; do
		forget_cert_file "$kc/cert.$i"
		i=$((i + 1))
	done
	/bin/rm -rf "$kc"
	if [ -d "$ETC_DIR" ] && [ ! -L "$ETC_DIR" ]; then
		if [ "$ETC_DIR" = /etc/whalias ]; then
			got=$(CDPATH= cd -- "$ETC_DIR" && pwd -P) || die "$ETC_DIR could not be opened."
			[ "$got" = /private/etc/whalias ] || die "$ETC_DIR resolved to $got. It was left unchanged."
			root_chain_ok "$got" || die "$ETC_DIR or a parent directory is writable by an account other than root."
		fi
		if [ -f "$CA_PEM" ] && [ ! -L "$CA_PEM" ]; then
			/bin/rm -f "$CA_PEM"
		fi
		: | put_file "$CA_UNTRUSTED" 644 ca.untrusted
	fi
}

assert_app_path() {
	[ -d "$STATE" ] && [ ! -L "$STATE" ] || die "$STATE is missing or not a plain directory."
	got_state=$(CDPATH= cd -- "$STATE" && pwd -P) || die "$STATE could not be opened."
	[ "$got_state" = /private/var/lib/whalias ] || die "$STATE resolved to $got_state."
	root_chain_ok "$got_state" || die "$STATE or a parent directory is writable by an account other than root."
	[ -f "$APP_PATH_FILE" ] && [ ! -L "$APP_PATH_FILE" ] || die "app.path is missing."
	info=$(/usr/bin/stat -f '%u %Lp' "$APP_PATH_FILE") || die "app.path could not be checked."
	set -- $info
	[ "${1:-}" = 0 ] || die "app.path is not owned by root."
	if mode_is_gw_writable "${2:-}"; then
		die "app.path is writable by an account other than root."
	fi
	lines=$(/usr/bin/wc -l <"$APP_PATH_FILE" | /usr/bin/tr -d ' ')
	[ "$lines" = 1 ] || die "app.path is not exactly one line."
	got=$(/bin/cat "$APP_PATH_FILE")
	[ "$got" = "$APP" ] || die "app.path does not match this Whalias.app."
	validate_app_path "$got"
}

bootstrap_daemon() {
	assert_app_path
	system_dir /Library/LaunchDaemons /Library/LaunchDaemons
	[ -f "$PLIST" ] && [ ! -L "$PLIST" ] || die "The tunnel plist is missing or not a plain file."
	pinfo=$(/usr/bin/stat -f '%u %Lp' "$PLIST") || die "The tunnel plist could not be checked."
	set -- $pinfo
	[ "${1:-}" = 0 ] || die "The tunnel plist is not owned by root."
	if mode_is_gw_writable "${2:-}"; then
		die "The tunnel plist is writable by an account other than root."
	fi
	if /bin/launchctl print system/dev.whalias.tunnel >/dev/null 2>&1; then
		/bin/launchctl bootout system/dev.whalias.tunnel >/dev/null 2>&1 || true
		i=0
		while [ "$i" -lt 20 ]; do
			if ! /bin/launchctl print system/dev.whalias.tunnel >/dev/null 2>&1; then
				break
			fi
			/bin/sleep 0.5
			i=$((i + 1))
		done
	fi
	/bin/launchctl bootstrap system "$PLIST"
}

require_launch_args() {
	require_own_bundle
	if [ -n "$SOCKET" ]; then
		validate_socket_format "$SOCKET"
	fi
	validate_docker_bin "$DOCKER_BIN"
	require_identity
	if [ "$SOURCE" = local ]; then
		validate_local_dir "$LOCAL_DIR"
	fi
}

cmd_bootstrap() {
	[ -n "$SOCKET" ] || die "The Docker socket was not recorded."
	require_launch_args
	validate_socket "$SOCKET"
	if [ "$SOURCE" = dockerhub ]; then
		validate_digest
	fi
	docker_answers || die "Docker did not answer."
	install_files
	ensure_network
	ensure_volume
	ensure_container || die "The whalias controller was not started."
	container_running || die "The whalias controller is not running."
	install_ca || die "The public CA was not trusted."
	bootstrap_daemon
	printf '%s\n' "Whalias is installed."
}

cmd_repair() {
	require_launch_args
	install_files
	if docker_answers; then
		ensure_network
		ensure_volume
		if ensure_container && container_running; then
			if [ -f "$CA_UNTRUSTED" ] && [ ! -L "$CA_UNTRUSTED" ]; then
				printf '%s\n' "The public CA stays untrusted because it was removed in the window. Trust CA adds it again."
			else
				install_ca || printf '%s\n' "The public CA was not updated."
			fi
			bootstrap_daemon
		else
			printf '%s\n' "The controller is not running, so the tunnel was not started."
		fi
	else
		printf '%s\n' "Docker did not answer. Host files were repaired. The whalias container, bridge, and volume were left as they are."
	fi
}

valid_name_line() {
	line=$1
	ip=${line%% *}
	name=${line#* }
	[ "$ip $name" = "$line" ] || return 1
	case "$ip" in
	10.254.253.*) ;;
	*) return 1 ;;
	esac
	octet=${ip#10.254.253.}
	case "$octet" in
	'' | 0* | *[!0-9]*) return 1 ;;
	esac
	[ "$octet" -ge 1 ] && [ "$octet" -le 254 ] || return 1
	[ "${#name}" -le 253 ] || return 1
	case "$name" in
	*.wha.internal) ;;
	*) return 1 ;;
	esac
	case "$name" in
	*[!a-z0-9.-]* | .* | *..* | -* | *- | *.-* | *-.*) return 1 ;;
	esac
	old_ifs=$IFS
	IFS=.
	for label in $name; do
		if [ -z "$label" ] || [ "${#label}" -gt 63 ]; then
			IFS=$old_ifs
			return 1
		fi
	done
	IFS=$old_ifs
}

cmd_hosts_on() {
	[ -n "$NAMES" ] && [ -f "$NAMES" ] && [ ! -L "$NAMES" ] || die "The name list is missing."
	block="$WORK/block"
	printf '%s\n' "$HOSTS_BEGIN" >"$block"
	while IFS= read -r line || [ -n "$line" ]; do
		[ -n "$line" ] || continue
		valid_name_line "$line" || die "A hosts-file line is not a Whalias name. $HOSTS_FILE was left unchanged."
		printf '%s\n' "$line" >>"$block"
	done <"$NAMES"
	printf '%s\n' "$HOSTS_END" >>"$block"
	rewrite_hosts "$block"
}

cmd_hosts_off() {
	[ -f "$HOSTS_FILE" ] && [ ! -L "$HOSTS_FILE" ] || return 0
	/usr/bin/grep -Fxq -e "$HOSTS_BEGIN" -e "$HOSTS_END" "$HOSTS_FILE" || return 0
	empty="$WORK/empty"
	: >"$empty"
	rewrite_hosts "$empty"
}

# Replaces the lines between the markers, or removes them when $1 is empty.
# Other lines are kept. The new file lives in a private mktemp -d directory
# beside the hosts file so rename(2) is atomic on the same filesystem. It takes
# the old owner and mode; if either cannot be read or set, the hosts file is
# left as it was.
rewrite_hosts() {
	block=$1
	[ -f "$HOSTS_FILE" ] && [ ! -L "$HOSTS_FILE" ] || die "$HOSTS_FILE is not a plain file."
	hosts_dir=$(/usr/bin/dirname "$HOSTS_FILE")
	if [ "$HOSTS_FILE" = /etc/hosts ]; then
		got_etc=$(CDPATH= cd -- "$hosts_dir" && pwd -P) || die "$hosts_dir could not be opened."
		[ "$got_etc" = /private/etc ] || die "$hosts_dir resolved to $got_etc. $HOSTS_FILE was left unchanged."
		root_chain_ok "$got_etc" || die "$hosts_dir or a parent directory is writable by an account other than root."
	fi
	info=$(/usr/bin/stat -f '%u %g %Mp%Lp' "$HOSTS_FILE" 2>/dev/null) || die "The permissions of $HOSTS_FILE could not be read. It was left unchanged."
	set -- $info
	owner=${1:-}
	group=${2:-}
	mode=${3:-}
	case "$owner" in '' | *[!0-9]*) die "The owner of $HOSTS_FILE could not be read. It was left unchanged." ;; esac
	case "$group" in '' | *[!0-9]*) die "The group of $HOSTS_FILE could not be read. It was left unchanged." ;; esac
	case "$mode" in [0-7][0-7][0-7][0-7]) ;; *) die "The mode of $HOSTS_FILE could not be read. It was left unchanged." ;; esac
	hosts_work=$(/usr/bin/mktemp -d "${hosts_dir}/.whalias-hosts.XXXXXX") || die "A private scratch directory could not be created beside $HOSTS_FILE. It was left unchanged."
	tmp="$hosts_work/hosts"
	if /usr/bin/grep -Fxq -e "$HOSTS_BEGIN" -e "$HOSTS_END" "$HOSTS_FILE"; then
		if ! /usr/bin/awk -v begin="$HOSTS_BEGIN" -v end="$HOSTS_END" '
			$0 == begin { if (depth != 0) bad = 1; depth = 1; found = 1; next }
			$0 == end { if (depth != 1) bad = 1; depth = 0; next }
			depth == 0 { print }
			END { exit (bad || depth != 0 || !found) ? 1 : 0 }
		' "$HOSTS_FILE" >"$tmp"; then
			/bin/rm -rf "$hosts_work"
			die "The Whalias block in $HOSTS_FILE is not paired. It was left unchanged."
		fi
	else
		/bin/cat "$HOSTS_FILE" >"$tmp" || {
			/bin/rm -rf "$hosts_work"
			die "$HOSTS_FILE could not be read. It was left unchanged."
		}
	fi
	if [ -s "$block" ]; then
		if [ -s "$tmp" ] && [ -n "$(/usr/bin/tail -c 1 "$tmp")" ]; then
			printf '\n' >>"$tmp"
		fi
		/bin/cat "$block" >>"$tmp"
	fi
	if ! /usr/sbin/chown "$owner:$group" "$tmp"; then
		/bin/rm -rf "$hosts_work"
		die "The owner of $HOSTS_FILE could not be kept. It was left unchanged."
	fi
	if ! /bin/chmod "$mode" "$tmp"; then
		/bin/rm -rf "$hosts_work"
		die "The mode of $HOSTS_FILE could not be kept. It was left unchanged."
	fi
	if [ "$(/usr/bin/stat -f '%u %g %Mp%Lp' "$tmp" 2>/dev/null)" != "$owner $group $mode" ]; then
		/bin/rm -rf "$hosts_work"
		die "The owner or mode of $HOSTS_FILE could not be kept. It was left unchanged."
	fi
	if ! /bin/mv -f "$tmp" "$HOSTS_FILE"; then
		/bin/rm -rf "$hosts_work"
		die "$HOSTS_FILE could not be replaced. It was left unchanged."
	fi
	/bin/rm -rf "$hosts_work"
}

cmd_restart() {
	require_own_bundle
	bootstrap_daemon
}

usage() {
	die "usage: bootstrap.sh bootstrap|repair|hosts-on|hosts-off|trust-ca|untrust-ca|restart-tunnel"
}

[ $# -ge 1 ] || usage
cmd=$1
shift
parse_args "$@"
WORK=$(/usr/bin/mktemp -d /tmp/whalias-setup.XXXXXX) || die "A private scratch directory could not be created."
trap cleanup EXIT
trap 'exit 1' HUP INT TERM
case "$cmd" in
bootstrap) cmd_bootstrap ;;
repair) cmd_repair ;;
hosts-on) cmd_hosts_on ;;
hosts-off) cmd_hosts_off ;;
trust-ca)
	require_launch_args
	owned_dir "$ETC_DIR" /private/etc/whalias
	docker_answers || die "Docker did not answer."
	container_running || die "The whalias controller is not running."
	install_ca || die "The public CA was not trusted."
	;;
untrust-ca) untrust_ca ;;
restart-tunnel) cmd_restart ;;
*) usage ;;
esac
