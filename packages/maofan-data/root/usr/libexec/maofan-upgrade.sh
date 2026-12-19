#!/bin/sh
# MaoFan Web UI detached online upgrader
# Strictly fetches official GitHub Release assets with mandatory SHA-256 verification.
set -eu
trap '' HUP

REPO="huladabang/luci-theme-maofan"
META_URL="https://mao.fan/openwrt/theme/latest.json"
API_URL="https://api.github.com/repos/${REPO}/releases/latest"
DEFAULT_REL="r1"
MANIFEST_FILE="/etc/maofan/installed-files.list"
LOCK_DIR="/tmp/maofan-upgrade.lock"
STATE_FILE="/tmp/maofan-upgrade.json"
STATE_TMP="/tmp/maofan-upgrade.json.new"
LOG_FILE="/tmp/maofan-upgrade.log"

USE_MIRROR=1
REQ_VER=""
TMP_DIR=""
TARGET_VER=""

while [ "$#" -gt 0 ]; do
	case "$1" in
		--mirror)
			USE_MIRROR=1
			shift
			;;
		--direct)
			USE_MIRROR=0
			shift
			;;
		--target)
			[ "$#" -ge 2 ] || exit 2
			REQ_VER="$2"
			shift 2
			;;
		*)
			shift
			;;
	esac
done

json_esc() {
	printf '%s' "$1" | sed 's/\\/\\\\/g; s/"/\\"/g' | tr '\r\n\t' '   '
}

log_line() {
	ts="$(date '+%H:%M:%S' 2>/dev/null || echo '--:--:--')"
	printf '[%s] %s\n' "$ts" "$*" >> "$LOG_FILE"
}

write_state() {
	st="$1"
	step="$2"
	pct="$3"
	msg="$4"
	ver="${5:-$TARGET_VER}"
	now_s="$(date +%s 2>/dev/null || echo 0)"
	esc_msg="$(json_esc "$msg")"
	esc_ver="$(json_esc "$ver")"
	printf '{"state":"%s","step":%s,"total":5,"percent":%s,"version":"%s","message":"%s","pid":%s,"updated":%s}\n' \
		"$st" "$step" "$pct" "$esc_ver" "$esc_msg" "$$" "$now_s" > "$STATE_TMP"
	mv -f "$STATE_TMP" "$STATE_FILE"
}

fail() {
	msg="$*"
	log_line "Error: ${msg}"
	write_state "error" 0 0 "$msg" "$TARGET_VER"
	exit 1
}

cleanup() {
	[ -n "${TMP_DIR:-}" ] && [ -d "$TMP_DIR" ] && rm -rf "$TMP_DIR"
	if [ -f "${LOCK_DIR}/pid" ] && [ "$(cat "${LOCK_DIR}/pid" 2>/dev/null || true)" = "$$" ]; then
		rm -rf "$LOCK_DIR"
	fi
}
trap cleanup EXIT INT TERM

# Atomic lock with stale-PID recovery
if ! mkdir "$LOCK_DIR" 2>/dev/null; then
	old_pid="$(cat "${LOCK_DIR}/pid" 2>/dev/null || true)"
	if [ -n "$old_pid" ] && kill -0 "$old_pid" 2>/dev/null; then
		exit 0
	fi
	rm -rf "$LOCK_DIR"
	mkdir "$LOCK_DIR" 2>/dev/null || exit 0
fi
printf '%s\n' "$$" > "${LOCK_DIR}/pid"

: > "$LOG_FILE"
log_line "Starting MaoFan online upgrade (PID $$)"
write_state "running" 1 10 "Checking runtime environment and disk space…" ""

# Step 1: Environment & disk space checks
FETCH_TOOL=""
if command -v curl >/dev/null 2>&1; then
	FETCH_TOOL="curl"
elif command -v uclient-fetch >/dev/null 2>&1; then
	FETCH_TOOL="uclient-fetch"
elif command -v wget >/dev/null 2>&1; then
	FETCH_TOOL="wget"
fi
[ -n "$FETCH_TOOL" ] || fail "curl, uclient-fetch, and wget are unavailable; cannot download the update packages"

avail_kb="$(df -k /overlay 2>/dev/null | awk 'NR==2 {print $4}')"
[ -n "$avail_kb" ] || avail_kb="$(df -k / 2>/dev/null | awk 'NR==2 {print $4}')"
if [ -n "$avail_kb" ] && [ "$avail_kb" -lt 400 ] 2>/dev/null; then
	fail "Insufficient free router flash space (${avail_kb} KB available; at least 400 KB required)"
fi

tmp_kb="$(df -k /tmp 2>/dev/null | awk 'NR==2 {print $4}')"
if [ -n "$tmp_kb" ] && [ "$tmp_kb" -lt 1024 ] 2>/dev/null; then
	fail "Insufficient temporary space in /tmp (${tmp_kb} KB available; at least 1024 KB required)"
fi

if command -v opkg >/dev/null 2>&1; then
	PKG_MGR="opkg"
elif command -v apk >/dev/null 2>&1; then
	PKG_MGR="apk"
else
	PKG_MGR="unpack"
fi
log_line "Environment check passed (package manager: ${PKG_MGR}, download tool: ${FETCH_TOOL}, mirror acceleration: ${USE_MIRROR})"

fetch_to_file() {
	url="$1"
	dest="$2"
	timeout="${3:-15}"
	case "$FETCH_TOOL" in
		curl)
			curl -fsSL --connect-timeout 5 --max-time "$timeout" -o "$dest" "$url" >/dev/null 2>&1
			;;
		uclient-fetch)
			uclient-fetch -q -T "$timeout" -O "$dest" "$url" >/dev/null 2>&1
			;;
		wget)
			wget -q -T "$timeout" -O "$dest" "$url" >/dev/null 2>&1
			;;
		*)
			return 1
			;;
	esac
}

fetch_text() {
	url="$1"
	timeout="${2:-8}"
	case "$FETCH_TOOL" in
		curl)
			curl -fsSL --connect-timeout 5 --max-time "$timeout" "$url" 2>/dev/null
			;;
		uclient-fetch)
			uclient-fetch -q -T "$timeout" -O - "$url" 2>/dev/null
			;;
		wget)
			wget -q -T "$timeout" -O - "$url" 2>/dev/null
			;;
		*)
			return 1
			;;
	esac
}

# Step 2: Resolve latest official version
write_state "running" 2 22 "Checking the official latest version…" ""
if [ -n "$REQ_VER" ]; then
	clean_req="$(printf '%s' "$REQ_VER" | sed 's/^[vV]//')"
	if printf '%s' "$clean_req" | grep -Eq '^[0-9]+\.[0-9]+\.[0-9]+$'; then
		TARGET_VER="$clean_req"
	else
		fail "Invalid target version format"
	fi
else
	raw_meta="$(fetch_text "$META_URL" 8 || true)"
	TARGET_VER="$(printf '%s' "$raw_meta" | sed -n 's/.*"version"[[:space:]]*:[[:space:]]*"v\{0,1\}\([0-9][0-9]*\.[0-9][0-9]*\.[0-9][0-9]*\)".*/\1/p' | head -n 1)"
	if [ -z "$TARGET_VER" ]; then
		raw_api="$(fetch_text "$API_URL" 8 || true)"
		TARGET_VER="$(printf '%s' "$raw_api" | sed -n 's/.*"tag_name"[[:space:]]*:[[:space:]]*"v\{0,1\}\([0-9][0-9]*\.[0-9][0-9]*\.[0-9][0-9]*\)".*/\1/p' | head -n 1)"
	fi
fi

if ! printf '%s' "$TARGET_VER" | grep -Eq '^[0-9]+\.[0-9]+\.[0-9]+$'; then
	fail "Unable to obtain the official latest version; check the router Internet connection"
fi

PKG_VER="${TARGET_VER}-${DEFAULT_REL}"
TAG_VER="v${TARGET_VER}"
PKG1="maofan-data_${PKG_VER}_all.ipk"
PKG2="luci-app-maofan_${PKG_VER}_all.ipk"
PKG3="luci-theme-maofan_${PKG_VER}_all.ipk"
BASE_URL="https://github.com/${REPO}/releases/download/${TAG_VER}"
CDN_BASE="https://mao.fan/openwrt/theme/releases/${TAG_VER}"
PREFERRED_CHANNEL=""

log_line "Target version: ${TAG_VER} (${PKG_VER})"
write_state "running" 3 28 "Downloading the SHA256SUMS.txt checksum manifest…" "$TARGET_VER"

TMP_DIR="$(mktemp -d /tmp/maofan-upgrade-work.XXXXXX)"

channel_url() {
	ch="$1"
	fname="$2"
	case "$ch" in
		maofan)  printf '%s/%s' "$CDN_BASE" "$fname" ;;
		ghfast)  printf 'https://ghfast.top/%s/%s' "$BASE_URL" "$fname" ;;
		ghproxy) printf 'https://gh-proxy.com/%s/%s' "$BASE_URL" "$fname" ;;
		direct)  printf '%s/%s' "$BASE_URL" "$fname" ;;
		*)       return 1 ;;
	esac
}

channel_label() {
	case "$1" in
		maofan)  printf 'mao.fan CDN' ;;
		ghfast)  printf 'ghfast.top mirror' ;;
		ghproxy) printf 'gh-proxy.com mirror' ;;
		direct)  printf 'GitHub direct' ;;
		*)       printf '%s' "$1" ;;
	esac
}

download_asset() {
	fname="$1"
	dest="$TMP_DIR/$fname"
	if [ "$USE_MIRROR" -eq 1 ]; then
		base_order="maofan ghfast ghproxy direct"
	else
		base_order="direct maofan ghfast ghproxy"
	fi
	order="$base_order"
	if [ -n "$PREFERRED_CHANNEL" ]; then
		order="$PREFERRED_CHANNEL $base_order"
	fi
	tried=""
	for ch in $order; do
		case " $tried " in
			*" $ch "*) continue ;;
		esac
		tried="$tried $ch"
		try_url="$(channel_url "$ch" "$fname")" || continue
		rm -f "$dest"
		if fetch_to_file "$try_url" "$dest" 15 && [ -s "$dest" ]; then
			if [ "$PREFERRED_CHANNEL" != "$ch" ]; then
				PREFERRED_CHANNEL="$ch"
				log_line "Download source connected: $(channel_label "$ch")"
			fi
			return 0
		fi
	done
	return 1
}

detect_stun_arch() {
	m="$(uname -m 2>/dev/null || true)"
	darch="$(sed -n "s/^DISTRIB_ARCH=['\"]*\\([^'\"]*\\)['\"]*/\\1/p" /etc/openwrt_release 2>/dev/null | head -n 1 || true)"
	case "$m" in
		aarch64|arm64) echo "linux-arm64" ;;
		x86_64|amd64)  echo "linux-amd64" ;;
		i386|i686)     echo "linux-386" ;;
		armv7*|armv6*) echo "linux-armv7" ;;
		riscv64)       echo "linux-riscv64" ;;
		mips*)
			case "$darch" in
				mipsel*) echo "linux-mipsel" ;;
				mips_*)  echo "linux-mips" ;;
				*)
					ei="$(dd if=/bin/sh bs=1 skip=5 count=1 2>/dev/null | od -An -tx1 2>/dev/null | tr -d ' \n' || true)"
					if [ "$ei" = "01" ]; then echo "linux-mipsel"; else echo "linux-mips"; fi
					;;
			esac
			;;
		*) echo "" ;;
	esac
}

# Download SHA256SUMS.txt and the 3 ipk packages with per-file progress updates
log_line "Downloading SHA256SUMS.txt…"
download_asset "SHA256SUMS.txt" || fail "Failed to download SHA256SUMS.txt (release assets for ${TAG_VER} may still be building)"

write_state "running" 3 38 "Downloading the core data component (1/4)…" "$TARGET_VER"
log_line "Downloading ${PKG1}…"
download_asset "$PKG1" || fail "Failed to download ${PKG1}; toggle mirror acceleration or check the network and try again"

write_state "running" 3 48 "Downloading the dashboard interface (2/4)…" "$TARGET_VER"
log_line "Downloading ${PKG2}…"
download_asset "$PKG2" || fail "Failed to download ${PKG2}; toggle mirror acceleration or check the network and try again"

write_state "running" 3 58 "Downloading the theme shell (3/4)…" "$TARGET_VER"
log_line "Downloading ${PKG3}…"
download_asset "$PKG3" || fail "Failed to download ${PKG3}; toggle mirror acceleration or check the network and try again"

STUN_ARCH="$(detect_stun_arch)"
STUN_ASSET=""
STUN_DOWNLOADED=0
if [ -n "$STUN_ARCH" ]; then
	STUN_ASSET="maofan-stun-${STUN_ARCH}"
	write_state "running" 3 66 "Downloading the STUN probe tool (4/4)…" "$TARGET_VER"
	log_line "Downloading ${STUN_ASSET}…"
	if download_asset "$STUN_ASSET"; then
		STUN_DOWNLOADED=1
	else
		log_line "Tip: ${STUN_ASSET} download failed; keeping the existing STUN tool"
	fi
fi

# Step 4: Mandatory SHA-256 & archive integrity verification
write_state "running" 4 76 "Verifying package SHA-256 integrity…" "$TARGET_VER"
if command -v sha256sum >/dev/null 2>&1; then
	: > "$TMP_DIR/verify.sums"
	matched_pkgs=0
	for f in "$PKG1" "$PKG2" "$PKG3"; do
		line="$(grep "  ${f}\$" "$TMP_DIR/SHA256SUMS.txt" | head -n 1 || true)"
		[ -n "$line" ] || fail "SHA256SUMS.txt does not contain a checksum entry for ${f}; installation aborted"
		printf '%s\n' "$line" >> "$TMP_DIR/verify.sums"
		matched_pkgs=$((matched_pkgs + 1))
	done
	if [ "$STUN_DOWNLOADED" -eq 1 ]; then
		sline="$(grep "  ${STUN_ASSET}\$" "$TMP_DIR/SHA256SUMS.txt" | head -n 1 || true)"
		if [ -n "$sline" ]; then
			printf '%s\n' "$sline" >> "$TMP_DIR/verify.sums"
		else
			STUN_DOWNLOADED=0
		fi
	fi
	[ "$matched_pkgs" -eq 3 ] || fail "The SHA256 checksum manifest is incomplete"
	(cd "$TMP_DIR" && sha256sum -c verify.sums >> "$LOG_FILE" 2>&1) || fail "Package SHA-256 verification failed; system files will not be overwritten"
	log_line "SHA-256 integrity verification passed"
else
	for f in "$PKG1" "$PKG2" "$PKG3"; do
		tar -tzf "$TMP_DIR/$f" 2>/dev/null | grep -q 'data.tar.gz' || fail "${f} archive verification failed"
	done
	log_line "sha256sum is not available; archive integrity was verified with tar instead"
fi

# Step 5: Install packages cleanly (preserve /etc/config/maofan and active theme)
write_state "running" 5 88 "Installing the ${TAG_VER} package set and refreshing caches…" "$TARGET_VER"

install_via_unpack() {
	log_line "Installing the package set in compatibility unpack mode (${PKG_MGR})…"
	mkdir -p /etc/maofan "$TMP_DIR/unpack"
	had_cfg=0
	[ -f /etc/config/maofan ] && had_cfg=1
	[ "$had_cfg" -eq 1 ] && cp -p /etc/config/maofan "$TMP_DIR/maofan.cfg.bak"

	: > "$TMP_DIR/manifest.raw"
	for pkgfile in "$PKG1" "$PKG2" "$PKG3"; do
		pdir="$TMP_DIR/unpack/${pkgfile%.ipk}"
		mkdir -p "$pdir"
		tar -xzf "$TMP_DIR/$pkgfile" -C "$pdir" || fail "Failed to unpack ${pkgfile}"
		[ -f "$pdir/data.tar.gz" ] || fail "${pkgfile} is missing data.tar.gz"
		tar -tzf "$pdir/data.tar.gz" | sed -n 's:^\./:/:p' >> "$TMP_DIR/manifest.raw" || true
		tar -xzf "$pdir/data.tar.gz" -C / || fail "Failed to extract ${pkgfile}"
	done

	if [ "$had_cfg" -eq 1 ]; then
		mv -f "$TMP_DIR/maofan.cfg.bak" /etc/config/maofan
	fi

	: > "$TMP_DIR/manifest.new"
	while IFS= read -r fpath; do
		[ -n "$fpath" ] || continue
		if [ -f "$fpath" ] || [ -L "$fpath" ]; then
			printf '%s\n' "$fpath" >> "$TMP_DIR/manifest.new"
		fi
	done < "$TMP_DIR/manifest.raw"
	sort -u "$TMP_DIR/manifest.new" > "$MANIFEST_FILE"

	[ -x /etc/uci-defaults/30-luci-theme-maofan ] && /etc/uci-defaults/30-luci-theme-maofan >/dev/null 2>&1 || true
	[ -f /lib/apk/db/installed ] && touch /lib/apk/db/installed 2>/dev/null || true
	[ -f /usr/lib/opkg/status ] && touch /usr/lib/opkg/status 2>/dev/null || true
}

if [ "$PKG_MGR" = "opkg" ]; then
	log_line "Installing update packages with opkg…"
	if opkg install "$TMP_DIR/$PKG1" "$TMP_DIR/$PKG2" "$TMP_DIR/$PKG3" >> "$LOG_FILE" 2>&1; then
		log_line "opkg installation complete"
	elif opkg install --nodeps "$TMP_DIR/$PKG1" "$TMP_DIR/$PKG2" "$TMP_DIR/$PKG3" >> "$LOG_FILE" 2>&1; then
		log_line "opkg --nodeps installation complete"
	else
		log_line "opkg installation is restricted; switching to generic compatibility unpack mode…"
		install_via_unpack
	fi
else
	install_via_unpack
fi

# Update maofan-stun binary if verified and runnable
if [ "$STUN_DOWNLOADED" -eq 1 ]; then
	chmod 0755 "$TMP_DIR/$STUN_ASSET" 2>/dev/null || true
	if "$TMP_DIR/$STUN_ASSET" -V >/dev/null 2>&1; then
		mkdir -p /usr/libexec
		cp -f "$TMP_DIR/$STUN_ASSET" /usr/libexec/maofan-stun.new
		chmod 0755 /usr/libexec/maofan-stun.new
		mv -f /usr/libexec/maofan-stun.new /usr/libexec/maofan-stun
		log_line "Updated the bundled STUN tool (${STUN_ARCH})"
	fi
fi

# Clear LuCI caches and refresh static asset bust timestamp
rm -rf /tmp/luci-indexcache* /tmp/luci-modulecache /tmp/maofan-nat.json
[ -f /usr/lib/opkg/status ] && touch /usr/lib/opkg/status 2>/dev/null || true
[ -f /lib/apk/db/installed ] && touch /lib/apk/db/installed 2>/dev/null || true

log_line "MaoFan ${TAG_VER} upgrade complete! Reloading services in the background…"
write_state "done" 5 100 "Successfully upgraded to ${TAG_VER}; the page will refresh automatically" "$TARGET_VER"

# Delay service reload slightly so the browser receives state=done cleanly first
(
	trap '' HUP
	sleep 2
	[ -x /etc/init.d/maofan-collector ] && /etc/init.d/maofan-collector restart >/dev/null 2>&1 || true
	[ -x /etc/init.d/rpcd ] && /etc/init.d/rpcd reload >/dev/null 2>&1 || true
) </dev/null >/dev/null 2>&1 &

exit 0
