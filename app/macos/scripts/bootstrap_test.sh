#!/bin/sh
# Exercises bootstrap.sh functions against scratch files. Installs nothing,
# does not run as root, does not call launchctl or Docker, and replaces
# security(1) with a recorder so the keychain is not touched.
set -u

PATH=/usr/bin:/bin:/usr/sbin:/sbin
LC_ALL=C
export PATH LC_ALL

here=$(CDPATH= cd -- "$(/usr/bin/dirname "$0")" && pwd -P)
SCRIPT="$here/bootstrap.sh"
BUILD="$here/../build.sh"
nfail=0

ok() { printf 'ok   %s\n' "$*"; }
bad() {
	printf 'FAIL %s\n' "$*"
	nfail=$((nfail + 1))
}

extract() {
	for fn in "$@"; do
		/usr/bin/awk -v fn="$fn" '
			$0 == fn "() {" { p = 1 }
			p { print }
			p && $0 == "}" { exit }
		' "$SCRIPT"
	done
}

T=$(/usr/bin/mktemp -d /tmp/whalias-bootstrap-test.XXXXXX)
T=$(CDPATH= cd -- "$T" && pwd -P)
trap '/bin/rm -rf "$T"' EXIT

die() {
	printf '%s\n' "$*" >&2
	exit 1
}

printf '%s\n' '--- syntax and build guards'
if /bin/sh -n "$SCRIPT"; then ok "sh -n bootstrap.sh"; else bad "sh -n bootstrap.sh"; fi
code=$(/usr/bin/grep -v '^[[:space:]]*#' "$SCRIPT")
for pat in '8443' '--internal' 'docker push' 'desktop-linux' '/Applications/Docker.app'; do
	if /usr/bin/grep -q -- "$pat" "$SCRIPT"; then bad "bootstrap.sh mentions $pat"; else ok "no $pat"; fi
done
if /usr/bin/grep -E -q '(^|[^[:alnum:]_])(kill|killall|pkill)([^[:alnum:]_]|$)' "$SCRIPT"; then bad "signals a process"; else ok "no process signals"; fi
if printf '%s\n' "$code" | /usr/bin/grep 'mktemp' | /usr/bin/grep -vq 'mktemp -d'; then
	bad "a mktemp call is not mktemp -d"
else
	ok "every mktemp is a private directory"
fi
if printf '%s\n' "$code" | /usr/bin/grep -E -q 'install +-o'; then
	bad "an install call does not use -S"
else
	ok "every file install uses -S"
fi
if printf '%s\n' "$code" | /usr/bin/grep -E -q 'exec +(-[a-z]*t|--tty)'; then bad "docker exec -t"; else ok "docker exec has no -t"; fi
if printf '%s\n' "$code" | /usr/bin/grep -q 'add-trusted-cert -d -r trustRoot -k "$SYSKEYCHAIN"'; then ok "trust uses the System keychain"; else bad "add-trusted-cert form"; fi
if /bin/sh -n "$BUILD"; then ok "sh -n build.sh"; else bad "sh -n build.sh"; fi

printf '%s\n' '--- app path'
DATA_VOLUME=/System/Volumes/Data
RES=""
APP=""
eval "$(extract validate_app_path require_own_bundle)"
/bin/mkdir -p "$T/Apps/Whalias.app/Contents/Resources" "$T/Apps/.app" "$T/Apps/My Whalias.app"
/bin/ln -s "$T/Apps/Whalias.app" "$T/Apps/Link.app"
/bin/ln -s "$T/Apps" "$T/AppsLink"
good="$T/Apps/Whalias.app"
if (validate_app_path "$good") 2>/dev/null; then ok "accepts $good"; else bad "refused $good"; fi
if (validate_app_path "$T/Apps/My Whalias.app") 2>/dev/null; then ok "accepts a space in the bundle name"; else bad "refused a space"; fi
ctl=$(printf '\001')
nl='
'
for p in "/.app" "/Applications/.app" "$T/Apps/.app" "Whalias.app" "$T/Apps/Whalias.app/" \
	"$T/Apps/Whal${ctl}ias.app" "$T/Apps/Wh${nl}alias.app" "$T//Apps/Whalias.app" "$T/./Apps/Whalias.app" \
	"$T/Apps/../Apps/Whalias.app" "/private/var/folders/x/T/AppTranslocation/1/d/Whalias.app" \
	"/Volumes/Whalias/Whalias.app" "/volumes/Whalias/Whalias.app" "$T/Apps/Link.app" "$T/AppsLink/Whalias.app" \
	"$T/Apps/Missing.app"; do
	if (validate_app_path "$p") 2>/dev/null; then bad "accepted $(printf '%s' "$p" | /usr/bin/od -c | /usr/bin/head -n 2 | /usr/bin/tr -s ' ')"; else ok "refused $(printf '%s' "$p" | /usr/bin/tr '\001\n' '??')"; fi
done
if (DATA_VOLUME=/dev; validate_app_path "$good") 2>/dev/null; then bad "accepted a bundle on another volume"; else ok "refused a bundle on another volume"; fi
APP=$good
RES="$good/Contents/Resources"
if (require_own_bundle) 2>/dev/null; then ok "setup script inside the recorded bundle"; else bad "refused its own bundle"; fi
RES="$T/Elsewhere.app/Contents/Resources"
if (require_own_bundle) 2>/dev/null; then bad "accepted a setup script from another bundle"; else ok "refused a setup script from another bundle"; fi

printf '%s\n' '--- modes and names'
eval "$(extract mode_is_gw_writable valid_name_line)"
for m in 644 0644 755 0755 600 0700; do
	if mode_is_gw_writable "$m"; then bad "$m called writable"; else ok "$m not writable"; fi
done
for m in 664 0664 646 777 0775 '' x; do
	if mode_is_gw_writable "$m"; then ok "'$m' writable"; else bad "'$m' called safe"; fi
done
for l in "10.254.253.1 web.wha.internal" "10.254.253.254 a-b.c.wha.internal"; do
	if valid_name_line "$l"; then ok "name line $l"; else bad "refused $l"; fi
done
for l in "10.254.253.0 web.wha.internal" "10.254.253.255 web.wha.internal" "10.1.1.1 web.wha.internal" \
	"10.254.253.1.2 web.wha.internal" "10.254.253.01 web.wha.internal" "10.254.253.foo.1 web.wha.internal" \
	"10.254.253.1 web.example.com" "10.254.253.1  web.wha.internal" "10.254.253.1 Web.wha.internal" \
	"10.254.253.1 -web.wha.internal" "10.254.253.1 web-.wha.internal" "10.254.253.1 a.-b.wha.internal" \
	"10.254.253.1 a_b.wha.internal" "10.254.253.1 .wha.internal" "10.254.253.1 a..wha.internal" "10.254.253.1 web.wha.internal x"; do
	if valid_name_line "$l"; then bad "accepted '$l'"; else ok "refused '$l'"; fi
done

printf '%s\n' '--- certificates'
mkcert() {
	# mkcert <name> <dn lines> <extensions or empty> [issuer name] [bc line] [eku line]
	# LibreSSL ignores -subj when the config sets prompt = no, so the
	# subject is written into the config, in RDN order.
	name=$1
	dn=$2
	ext=$3
	issuer=${4:-}
	bc=${5:-"basicConstraints = critical,CA:TRUE,pathlen:0"}
	eku=${6:-"extendedKeyUsage = serverAuth"}
	cfg="$T/$name.cnf"
	{
		printf '%s\n' '[req]' 'distinguished_name = dn' 'prompt = no' '[dn]' "$dn" '[v3]'
		printf '%s\n' "$bc" 'keyUsage = critical,keyCertSign,cRLSign'
		if [ -n "$eku" ]; then printf '%s\n' "$eku"; fi
		if [ -n "$ext" ]; then printf '%s\n' "$ext"; fi
	} >"$cfg"
	/usr/bin/openssl ecparam -name prime256v1 -genkey -noout -out "$T/$name.key" 2>/dev/null
	if [ -n "$issuer" ]; then
		/usr/bin/openssl req -new -key "$T/$name.key" -config "$cfg" -out "$T/$name.csr" 2>/dev/null
		/usr/bin/openssl x509 -req -in "$T/$name.csr" -CA "$T/$issuer.pem" -CAkey "$T/$issuer.key" -set_serial 9 -days 1 \
			-extfile "$cfg" -extensions v3 -out "$T/$name.pem" 2>/dev/null
	else
		/usr/bin/openssl req -x509 -new -key "$T/$name.key" -days 1 -config "$cfg" -extensions v3 -out "$T/$name.pem" 2>/dev/null
	fi
}
whalias_dn='O = Whalias
CN = Whalias'
constraints='nameConstraints = critical,permitted;DNS:wha.internal,permitted;email:wha.internal,permitted;URI:wha.internal,excluded;IP:0.0.0.0/0.0.0.0,excluded;IP:0:0:0:0:0:0:0:0/0:0:0:0:0:0:0:0'
mkcert good "$whalias_dn" "$constraints"
mkcert open "$whalias_dn" ""
mkcert wide "$whalias_dn" 'nameConstraints = critical,permitted;DNS:wha.internal,permitted;DNS:example.com,permitted;email:wha.internal,permitted;URI:wha.internal,excluded;IP:0.0.0.0/0.0.0.0,excluded;IP:0:0:0:0:0:0:0:0/0:0:0:0:0:0:0:0'
mkcert soft "$whalias_dn" 'nameConstraints = permitted;DNS:wha.internal,permitted;email:wha.internal,permitted;URI:wha.internal,excluded;IP:0.0.0.0/0.0.0.0,excluded;IP:0:0:0:0:0:0:0:0/0:0:0:0:0:0:0:0'
mkcert noip "$whalias_dn" 'nameConstraints = critical,permitted;DNS:wha.internal,permitted;email:wha.internal,permitted;URI:wha.internal'
mkcert noipv6 "$whalias_dn" 'nameConstraints = critical,permitted;DNS:wha.internal,permitted;email:wha.internal,permitted;URI:wha.internal,excluded;IP:0.0.0.0/0.0.0.0'
mkcert nouri "$whalias_dn" 'nameConstraints = critical,permitted;DNS:wha.internal,permitted;email:wha.internal,excluded;IP:0.0.0.0/0.0.0.0,excluded;IP:0:0:0:0:0:0:0:0/0:0:0:0:0:0:0:0'
mkcert noemail "$whalias_dn" 'nameConstraints = critical,permitted;DNS:wha.internal,permitted;URI:wha.internal,excluded;IP:0.0.0.0/0.0.0.0,excluded;IP:0:0:0:0:0:0:0:0/0:0:0:0:0:0:0:0'
mkcert permip "$whalias_dn" 'nameConstraints = critical,permitted;DNS:wha.internal,permitted;email:wha.internal,permitted;URI:wha.internal,permitted;IP:10.0.0.0/255.0.0.0,excluded;IP:0.0.0.0/0.0.0.0,excluded;IP:0:0:0:0:0:0:0:0/0:0:0:0:0:0:0:0'
mkcert nopathlen "$whalias_dn" "$constraints" "" "basicConstraints = critical,CA:TRUE"
mkcert wideeku "$whalias_dn" "$constraints" "" "basicConstraints = critical,CA:TRUE,pathlen:0" "extendedKeyUsage = serverAuth,clientAuth"
mkcert other 'O = Other
CN = Other Root' ""
mkcert forged "$whalias_dn" "$constraints" other
mkcert extra 'O = Whalias
OU = x
CN = Whalias' "$constraints"
for c in good forged extra; do
	printf '%s: %s / %s\n' "$c" "$(/usr/bin/openssl x509 -in "$T/$c.pem" -noout -subject -nameopt RFC2253)" "$(/usr/bin/openssl x509 -in "$T/$c.pem" -noout -issuer -nameopt RFC2253)"
done
/bin/cat "$T/good.pem" "$T/good.key" >"$T/withkey.pem"
/bin/cat "$T/good.pem" "$T/open.pem" >"$T/two.pem"
{ printf '%s\n' 'garbage prefix'; /bin/cat "$T/good.pem"; } >"$T/junk.pem"

eval "$(extract single_pem_cert cert_is_whalias cert_is_constrained_root ca_file_ok cert_sha256_hex split_pem_certs)"
if ca_file_ok "$T/good.pem"; then ok "trusts a constrained Whalias root"; else bad "refused the constrained Whalias root"; fi
for c in open wide soft noip noipv6 nouri noemail permip nopathlen wideeku other forged extra withkey two junk; do
	if ca_file_ok "$T/$c.pem"; then bad "would trust $c"; else ok "would not trust $c"; fi
done
SECURITY_LOG="$T/security.log"
SYSKEYCHAIN=/Library/Keychains/System.keychain
fake_security() {
	printf '%s\n' "$*" >>"$SECURITY_LOG"
	if [ "$1" = find-certificate ]; then
		/bin/cat "$T/good.pem" "$T/forged.pem" "$T/open.pem"
	fi
	return 0
}
eval "$(extract run_trust_settings forget_cert_file | /usr/bin/sed 's#/usr/bin/security#fake_security#g')"
: >"$SECURITY_LOG"
forget_cert_file "$T/forged.pem"
forget_cert_file "$T/extra.pem"
forget_cert_file "$T/two.pem"
if [ -s "$SECURITY_LOG" ]; then bad "removed a certificate that is not exactly ours: $(/bin/cat "$SECURITY_LOG")"; else ok "forged issuer, extra attribute, and two PEMs are left alone"; fi
: >"$SECURITY_LOG"
forget_cert_file "$T/good.pem"
hex=$(cert_sha256_hex "$T/good.pem")
first=$(/usr/bin/sed -n 1p "$SECURITY_LOG")
second=$(/usr/bin/sed -n 2p "$SECURITY_LOG")
case "$first" in
"remove-trusted-cert -d $T/good.pem") ok "trust removed first" ;;
*) bad "first call $first" ;;
esac
if [ "$second" = "delete-certificate -Z $hex $SYSKEYCHAIN" ]; then ok "then delete-certificate -Z in the System keychain"; else bad "second call $second"; fi

WORK="$T/work"
/bin/mkdir -m 700 "$WORK"
ETC_DIR="$T/etc"
CA_PEM="$T/etc/ca.pem"
CA_UNTRUSTED="$T/etc/ca.untrusted"
/bin/mkdir "$ETC_DIR"
eval "$(extract put_file | /usr/bin/sed 's#-o root -g wheel ##')"
eval "$(extract untrust_ca | /usr/bin/sed 's#/usr/bin/security#fake_security#g')"
: >"$SECURITY_LOG"
/bin/cp "$T/good.pem" "$CA_PEM"
(untrust_ca)
if [ -e "$CA_UNTRUSTED" ]; then ok "untrust-ca records that the person removed trust"; else bad "no ca.untrusted marker"; fi
if [ ! -e "$CA_PEM" ]; then ok "untrust-ca removes stale ca.pem"; else bad "untrust-ca left ca.pem"; fi
# The keychain fake returns good, forged, and open. open is self-issued as
# exactly CN=Whalias,O=Whalias, like an older root, so it is removed too;
# forged only shares the subject.
if /usr/bin/grep -q "$(cert_sha256_hex "$T/forged.pem")" "$SECURITY_LOG"; then
	bad "untrust-ca deleted a certificate from another issuer"
else
	ok "untrust-ca left the certificate from another issuer"
fi
for c in good open; do
	if /usr/bin/grep -q "delete-certificate -Z $(cert_sha256_hex "$T/$c.pem") $SYSKEYCHAIN" "$SECURITY_LOG"; then ok "untrust-ca deleted $c"; else bad "untrust-ca left $c"; fi
done

printf '%s\n' '--- hosts file'
HOSTS_FILE="$T/hosts"
HOSTS_BEGIN="# BEGIN Whalias"
HOSTS_END="# END Whalias"
original='127.0.0.1 localhost
255.255.255.255 broadcasthost
::1 localhost'
reset_hosts() {
	printf '%s\n' "$original" >"$HOSTS_FILE"
	/usr/bin/chgrp "$(/usr/bin/id -g)" "$HOSTS_FILE"
	/bin/chmod 0644 "$HOSTS_FILE"
}
fail_chmod() { return 1; }
fail_stat() { return 1; }
eval "$(extract rewrite_hosts)"
printf '%s\n' "$HOSTS_BEGIN" "10.254.253.1 web.wha.internal" "$HOSTS_END" >"$T/block"
: >"$T/empty"
reset_hosts
before_mode=$(/usr/bin/stat -f '%Mp%Lp' "$HOSTS_FILE")
(rewrite_hosts "$T/block")
if /usr/bin/grep -Fxq "10.254.253.1 web.wha.internal" "$HOSTS_FILE" && /usr/bin/grep -Fxq "127.0.0.1 localhost" "$HOSTS_FILE"; then ok "hosts-on adds the block and keeps other lines"; else bad "hosts-on result $(/bin/cat "$HOSTS_FILE")"; fi
if [ "$(/usr/bin/stat -f '%Mp%Lp' "$HOSTS_FILE")" = "$before_mode" ]; then ok "mode kept at $before_mode"; else bad "mode changed to $(/usr/bin/stat -f '%Mp%Lp' "$HOSTS_FILE")"; fi
(rewrite_hosts "$T/block")
if [ "$(/usr/bin/grep -c -Fx "$HOSTS_BEGIN" "$HOSTS_FILE")" = 1 ]; then ok "turning it on twice keeps one block"; else bad "two blocks"; fi
(rewrite_hosts "$T/empty")
if [ "$(/bin/cat "$HOSTS_FILE")" = "$original" ]; then ok "hosts-off restores the file exactly"; else bad "hosts-off left $(/bin/cat "$HOSTS_FILE" | /usr/bin/od -c | /usr/bin/tail -n 3)"; fi

printf '%s\n' "$original" "$HOSTS_END" >"$HOSTS_FILE"
/bin/chmod 0644 "$HOSTS_FILE"
snap=$(/bin/cat "$HOSTS_FILE")
if (rewrite_hosts "$T/block") 2>/dev/null; then bad "rewrote a file with a stray END marker"; else ok "stray END marker refused"; fi
if [ "$(/bin/cat "$HOSTS_FILE")" = "$snap" ]; then ok "stray END file unchanged"; else bad "stray END file changed"; fi

reset_hosts
eval "$(extract rewrite_hosts | /usr/bin/sed 's#/bin/chmod "$mode"#fail_chmod "$mode"#')"
if (rewrite_hosts "$T/block") 2>/dev/null; then bad "rewrote hosts when chmod failed"; else ok "chmod failure stops the rewrite"; fi
if [ "$(/bin/cat "$HOSTS_FILE")" = "$original" ] && [ "$(/usr/bin/stat -f '%Lp' "$HOSTS_FILE")" = 644 ]; then ok "hosts unchanged and still 0644 after a chmod failure"; else bad "hosts after chmod failure: $(/usr/bin/stat -f '%Lp' "$HOSTS_FILE")"; fi
eval "$(extract rewrite_hosts | /usr/bin/sed "s#info=\$(/usr/bin/stat#info=\$(fail_stat#")"
if (rewrite_hosts "$T/block") 2>/dev/null; then bad "rewrote hosts when stat failed"; else ok "stat failure stops the rewrite"; fi
if [ "$(/bin/cat "$HOSTS_FILE")" = "$original" ] && [ "$(/usr/bin/stat -f '%Lp' "$HOSTS_FILE")" = 644 ]; then ok "hosts unchanged and still 0644 after a stat failure"; else bad "hosts after stat failure"; fi
if [ -z "$(/bin/ls -A "$WORK" | /usr/bin/grep -v '^keychain$' || true)" ]; then ok "no scratch hosts file left behind"; else bad "left $(/bin/ls -A "$WORK")"; fi
if [ -z "$(/bin/ls -A "$T" | /usr/bin/grep '^\.whalias-hosts\.' || true)" ]; then ok "no temp dir left beside hosts"; else bad "left $(/bin/ls -A "$T" | /usr/bin/grep '^\.whalias-hosts\.')"; fi

printf '\n'
if [ "$nfail" -eq 0 ]; then
	printf '%s\n' "PASS bootstrap_test.sh"
	exit 0
fi
printf 'FAIL bootstrap_test.sh: %d failed\n' "$nfail"
exit 1
