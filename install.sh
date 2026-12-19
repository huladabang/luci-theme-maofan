#!/bin/sh
# MaoFan one-click install, upgrade, and uninstall script for OpenWrt / ImmortalWrt
# Compatible with OpenWrt / ImmortalWrt / iStoreOS 23.05 / 24.10 (opkg) and 25.12+ (apk)
# Project homepage: https://github.com/huladabang/luci-theme-maofan

set -eu

REPO="huladabang/luci-theme-maofan"
DEFAULT_VER="1.3.1"
DEFAULT_REL="r1"
META_URL="https://mao.fan/openwrt/theme/latest.json"
API_URL="https://api.github.com/repos/${REPO}/releases/latest"
MANIFEST_FILE="/etc/maofan/installed-files.list"

ACTION="install"
REQ_VER=""
CUSTOM_MIRROR="${MIRROR:-}"
AUTO_ENABLE=1
TMP_DIR=""

log()  { printf '[MaoFan] %s\n' "$*"; }
warn() { printf '[MaoFan] warning: %s\n' "$*" >&2; }
die()  { printf '[MaoFan] error: %s\n' "$*" >&2; exit 1; }

cleanup() {
	[ -n "${TMP_DIR:-}" ] && [ -d "$TMP_DIR" ] && rm -rf "$TMP_DIR"
}
trap cleanup EXIT INT TERM

usage() {
	cat <<'EOF'
MaoFan OpenWrt theme and dashboard one-click installer

Usage:
  sh install.sh [options]

Options:
  --version <version>  Install a specific version (for example 1.1.0; latest is detected by default)
  --mirror <prefix>    Use a GitHub download mirror prefix (for example https://ghfast.top/)
  --no-enable          Install/upgrade only; do not switch the active LuCI theme
  --uninstall          Uninstall the three MaoFan packages and restore the default theme (network configuration is not changed)
  -h, --help           Show this help text
EOF
}

while [ "$#" -gt 0 ]; do
	case "$1" in
		--version)
			[ "$#" -ge 2 ] || die "--version requires an argument"
			REQ_VER="$2"
			shift 2
			;;
		--mirror)
			[ "$#" -ge 2 ] || die "--mirror requires an argument"
			CUSTOM_MIRROR="$2"
			shift 2
			;;
		--no-enable)
			AUTO_ENABLE=0
			shift
			;;
		--uninstall)
			ACTION="uninstall"
			shift
			;;
		-h|--help)
			usage
			exit 0
			;;
		*)
			die "unknown argument: $1 (use --help for usage)"
			;;
	esac
done

# Basic environment checks
[ "$(id -u)" -eq 0 ] || die "Run this script as root on an OpenWrt router"
[ -f /etc/openwrt_release ] || [ -d /usr/lib/lua/luci ] || [ -d /usr/share/ucode/luci ] || \
	die "OpenWrt / ImmortalWrt was not detected; run this script in the router SSH shell"

# Select a download tool
FETCH_TOOL=""
if command -v curl >/dev/null 2>&1; then
	FETCH_TOOL="curl"
elif command -v uclient-fetch >/dev/null 2>&1; then
	FETCH_TOOL="uclient-fetch"
elif command -v wget >/dev/null 2>&1; then
	FETCH_TOOL="wget"
fi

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

# Detect the package manager by inspecting real package databases (supports opkg on 23.05/24.10, apk on 25.12+/SNAPSHOT, and mixed firmware)
PKG_MGR=""
if command -v apk >/dev/null 2>&1 && [ -s /lib/apk/db/installed ]; then
	PKG_MGR="apk"
elif command -v opkg >/dev/null 2>&1 && [ -s /usr/lib/opkg/status ]; then
	PKG_MGR="opkg"
elif command -v apk >/dev/null 2>&1; then
	PKG_MGR="apk"
elif command -v opkg >/dev/null 2>&1; then
	PKG_MGR="opkg"
else
	PKG_MGR="unpack"
fi

# One-click uninstall
do_uninstall() {
	log "Uninstalling the MaoFan theme and dashboard..."
	if command -v uci >/dev/null 2>&1; then
		cur_theme="$(uci -q get luci.main.mediaurlbase || true)"
		if [ "$cur_theme" = "/luci-static/maofan" ]; then
			if [ -d /www/luci-static/argon ]; then
				uci set luci.main.mediaurlbase='/luci-static/argon'
				log "Theme switched back to Argon"
			else
				uci set luci.main.mediaurlbase='/luci-static/bootstrap'
				log "Theme switched back to Bootstrap"
			fi
		fi
		uci -q delete luci.themes.Maofan || true
		uci commit luci >/dev/null 2>&1 || true
	fi

	[ -x /etc/init.d/maofan-collector ] && /etc/init.d/maofan-collector stop >/dev/null 2>&1 || true
	[ -x /etc/init.d/maofan-collector ] && /etc/init.d/maofan-collector disable >/dev/null 2>&1 || true

	if command -v opkg >/dev/null 2>&1; then
		opkg remove luci-theme-maofan luci-app-maofan maofan-data >/dev/null 2>&1 || true
	fi

	if [ -f "$MANIFEST_FILE" ]; then
		while IFS= read -r fpath; do
			[ -n "$fpath" ] || continue
			case "$fpath" in
				/etc/config/maofan) continue ;;
			esac
			rm -f "$fpath" 2>/dev/null || true
		done < "$MANIFEST_FILE"
		rm -f "$MANIFEST_FILE"
	fi

	rm -rf /usr/libexec/maofan-stun /tmp/maofan-history.json /tmp/maofan-history.json.new /tmp/maofan-nat.json /tmp/maofan-wallpapers.json /tmp/luci-indexcache* /tmp/luci-modulecache
	[ -x /etc/init.d/rpcd ] && /etc/init.d/rpcd reload >/dev/null 2>&1 || true
	log "Uninstall complete (/etc/config/maofan and all network configuration were preserved)."
	exit 0
}

[ "$ACTION" = "uninstall" ] && do_uninstall

[ -n "$FETCH_TOOL" ] || die "curl, uclient-fetch, and wget are unavailable; cannot download the packages"

# Strictly check for the ucode LuCI template engine (distinguish OpenWrt 23.05+ from legacy 21.02 / 22.03 Lua LuCI)
if [ ! -d /usr/share/ucode/luci/template ]; then
	die "This firmware uses the legacy Lua LuCI (/usr/share/ucode/luci/template was not found), such as OpenWrt 21.02 / 22.03 or some vendor firmware. MaoFan only supports ucode-based LuCI on OpenWrt / ImmortalWrt 23.05 / 24.10 / 25.12+."
fi

# Check available disk space (keep at least 300 KB)
avail_kb="$(df -k /overlay 2>/dev/null | awk 'NR==2 {print $4}')"
if [ -z "$avail_kb" ]; then
	avail_kb="$(df -k / 2>/dev/null | awk 'NR==2 {print $4}')"
fi
if [ -n "$avail_kb" ] && [ "$avail_kb" -lt 300 ] 2>/dev/null; then
	die "Insufficient free router storage (about ${avail_kb} KB available; at least 300 KB required)"
fi

# Parse the version number
detect_latest_version() {
	raw="$(fetch_text "$META_URL" 5 || true)"
	ver="$(printf '%s' "$raw" | sed -n 's/.*"version"[[:space:]]*:[[:space:]]*"v\{0,1\}\([0-9][0-9.]*\)".*/\1/p' | head -n 1)"
	if [ -n "$ver" ]; then
		printf '%s\n' "$ver"
		return 0
	fi
	raw="$(fetch_text "$API_URL" 6 || true)"
	ver="$(printf '%s' "$raw" | sed -n 's/.*"tag_name"[[:space:]]*:[[:space:]]*"v\{0,1\}\([0-9][0-9.]*\)".*/\1/p' | head -n 1)"
	if [ -n "$ver" ]; then
		printf '%s\n' "$ver"
		return 0
	fi
	printf '%s\n' "$DEFAULT_VER"
}

if [ -n "$REQ_VER" ]; then
	VERSION="$(printf '%s' "$REQ_VER" | sed 's/^[vV]//')"
else
	log "Checking for the latest version..."
	VERSION="$(detect_latest_version)"
fi

case "$VERSION" in
	*-r*)
		PKG_VER="$VERSION"
		TAG_VER="v$(printf '%s' "$VERSION" | sed 's/-r[0-9]*$//')"
		;;
	*)
		PKG_VER="${VERSION}-${DEFAULT_REL}"
		TAG_VER="v${VERSION}"
		;;
esac

log "Preparing to install MaoFan ${PKG_VER} (package manager: ${PKG_MGR}, download tool: ${FETCH_TOOL})"

TMP_DIR="$(mktemp -d /tmp/maofan-install.XXXXXX)"
BASE_URL="https://github.com/${REPO}/releases/download/${TAG_VER}"
CDN_BASE="https://mao.fan/openwrt/theme/releases/${TAG_VER}"
PREFERRED_CHANNEL=""

channel_url() {
	ch="$1"
	fname="$2"
	case "$ch" in
		custom)
			m_prefix="$(printf '%s' "$CUSTOM_MIRROR" | sed 's:/*$::')"
			printf '%s/%s/%s' "$m_prefix" "$BASE_URL" "$fname"
			;;
		maofan)  printf '%s/%s' "$CDN_BASE" "$fname" ;;
		ghfast)  printf 'https://ghfast.top/%s/%s' "$BASE_URL" "$fname" ;;
		ghproxy) printf 'https://gh-proxy.com/%s/%s' "$BASE_URL" "$fname" ;;
		direct)  printf '%s/%s' "$BASE_URL" "$fname" ;;
		*)       return 1 ;;
	esac
}

channel_label() {
	case "$1" in
		custom)  printf '%s' "$CUSTOM_MIRROR" ;;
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
	if [ -n "$CUSTOM_MIRROR" ]; then
		base_order="custom maofan ghfast ghproxy direct"
	else
		base_order="maofan ghfast ghproxy direct"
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
				log "Download source connected: $(channel_label "$ch")"
			fi
			return 0
		fi
	done
	return 1
}

PKG1="maofan-data_${PKG_VER}_all.ipk"
PKG2="luci-app-maofan_${PKG_VER}_all.ipk"
PKG3="luci-theme-maofan_${PKG_VER}_all.ipk"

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

STUN_ARCH="$(detect_stun_arch)"
STUN_ASSET=""
if [ -n "$STUN_ARCH" ]; then
	STUN_ASSET="maofan-stun-${STUN_ARCH}"
fi

for f in "$PKG1" "$PKG2" "$PKG3"; do
	log "Downloading ${f}..."
	download_asset "$f" || die "Failed to download ${f}; check the network or try MIRROR=https://ghfast.top/"
done

STUN_DOWNLOADED=0
if [ -n "$STUN_ASSET" ]; then
	log "Downloading the bundled zero-dependency STUN probe tool ${STUN_ASSET} (about 60 KB)..."
	if download_asset "$STUN_ASSET"; then
		STUN_DOWNLOADED=1
	else
		warn "Failed to download ${STUN_ASSET}; falling back to system ucode-mod-socket when available"
	fi
fi

# Optional SHA256 integrity verification (only verifies files downloaded in this run)
if command -v sha256sum >/dev/null 2>&1 && download_asset "SHA256SUMS.txt"; then
	log "Verifying package SHA256 checksums..."
	: > "$TMP_DIR/verify.sums"
	for f in "$PKG1" "$PKG2" "$PKG3"; do
		grep "  ${f}\$" "$TMP_DIR/SHA256SUMS.txt" >> "$TMP_DIR/verify.sums" || true
	done
	if [ "$STUN_DOWNLOADED" -eq 1 ]; then
		grep "  ${STUN_ASSET}\$" "$TMP_DIR/SHA256SUMS.txt" >> "$TMP_DIR/verify.sums" || true
	fi
	if [ -s "$TMP_DIR/verify.sums" ]; then
		(cd "$TMP_DIR" && sha256sum -c verify.sums >/dev/null 2>&1) || \
			die "Package SHA256 verification failed; installation aborted"
	fi
fi

# Check core dependencies through real execution (only LuCI built-in ucode + fs/ubus/uci + rpcd are required; no extra dependencies)
MISSING_DEPS=""
check_runtime_deps() {
	MISSING_DEPS=""
	if ! command -v ucode >/dev/null 2>&1; then
		MISSING_DEPS="ucode ucode-mod-fs ucode-mod-ubus ucode-mod-uci"
	else
		ucode -e "require('fs')" >/dev/null 2>&1 || MISSING_DEPS="$MISSING_DEPS ucode-mod-fs"
		ucode -e "require('ubus')" >/dev/null 2>&1 || MISSING_DEPS="$MISSING_DEPS ucode-mod-ubus"
		ucode -e "require('uci')" >/dev/null 2>&1 || MISSING_DEPS="$MISSING_DEPS ucode-mod-uci"
	fi
	if ! command -v rpcd >/dev/null 2>&1 && [ ! -x /sbin/rpcd ] && [ ! -x /etc/init.d/rpcd ]; then
		MISSING_DEPS="$MISSING_DEPS rpcd"
	fi
	MISSING_DEPS="$(printf '%s' "$MISSING_DEPS" | sed 's/^ *//')"
}

ensure_deps() {
	check_runtime_deps

	# Automatically remove any version/symbol-incompatible ucode-mod-socket left behind (common after cross-date SNAPSHOT installs)
	if [ -f /usr/lib/ucode/socket.so ] && ! ucode -e "require('socket')" >/dev/null 2>&1; then
		warn "Detected an incompatible leftover ucode-mod-socket package; removing it automatically..."
		if [ "$PKG_MGR" = "apk" ]; then
			apk del ucode-mod-socket >/dev/null 2>&1 || true
		elif [ "$PKG_MGR" = "opkg" ]; then
			opkg remove ucode-mod-socket >/dev/null 2>&1 || true
		fi
	fi

	[ -z "$MISSING_DEPS" ] && return 0

	case "$PKG_MGR" in
		opkg)
			opkg update >/dev/null 2>&1 || warn "opkg update failed; trying to install dependencies directly"
			log "Installing missing core dependencies with opkg: ${MISSING_DEPS}..."
			# shellcheck disable=SC2086
			opkg install $MISSING_DEPS || die "Failed to install required dependencies: ${MISSING_DEPS} (check repository connectivity or install them manually)"
			;;
		apk)
			apk update >/dev/null 2>&1 || warn "apk update failed; trying to install dependencies directly"
			log "Installing missing core dependencies with apk: ${MISSING_DEPS}..."
			# shellcheck disable=SC2086
			apk add $MISSING_DEPS || die "Failed to install required dependencies: ${MISSING_DEPS} (check repository connectivity or install them manually)"
			;;
		*)
			die "Required runtime components are missing: ${MISSING_DEPS}, and no supported package manager was detected"
			;;
	esac
}

install_stun_bin() {
	[ "$STUN_DOWNLOADED" -eq 1 ] || return 0
	chmod 0755 "$TMP_DIR/$STUN_ASSET" 2>/dev/null || return 0
	if "$TMP_DIR/$STUN_ASSET" -V >/dev/null 2>&1; then
		mkdir -p /usr/libexec
		cp -f "$TMP_DIR/$STUN_ASSET" /usr/libexec/maofan-stun.new
		chmod 0755 /usr/libexec/maofan-stun.new
		mv -f /usr/libexec/maofan-stun.new /usr/libexec/maofan-stun
		log "Installed the bundled zero-dependency STUN tool (/usr/libexec/maofan-stun, ${STUN_ARCH})"
	else
		warn "${STUN_ASSET} is incompatible with this CPU architecture; skipped"
	fi
}

install_via_unpack() {
	log "Installing the three packages in generic unpack compatibility mode (${PKG_MGR})..."
	mkdir -p /etc/maofan "$TMP_DIR/unpack"
	had_cfg=0
	[ -f /etc/config/maofan ] && had_cfg=1
	[ "$had_cfg" -eq 1 ] && cp -p /etc/config/maofan "$TMP_DIR/maofan.cfg.bak"

	: > "$TMP_DIR/manifest.raw"
	for pkgfile in "$PKG1" "$PKG2" "$PKG3"; do
		pdir="$TMP_DIR/unpack/${pkgfile%.ipk}"
		mkdir -p "$pdir"
		tar -xzf "$TMP_DIR/$pkgfile" -C "$pdir" || die "Failed to unpack ${pkgfile}"
		[ -f "$pdir/data.tar.gz" ] || die "${pkgfile} is malformed (missing data.tar.gz)"
		tar -tzf "$pdir/data.tar.gz" | sed -n 's:^\./:/:p' >> "$TMP_DIR/manifest.raw" || true
		tar -xzf "$pdir/data.tar.gz" -C / || die "Failed to extract files from ${pkgfile}"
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

	[ -x /etc/uci-defaults/30-luci-theme-maofan ] && /etc/uci-defaults/30-luci-theme-maofan || true
	[ -x /etc/init.d/maofan-collector ] && /etc/init.d/maofan-collector enable >/dev/null 2>&1 || true
	[ -x /etc/init.d/maofan-collector ] && /etc/init.d/maofan-collector restart >/dev/null 2>&1 || true
	# Refresh package database timestamps so LuCI updates the ?v= cache-busting suffix for frontend static assets
	[ -f /lib/apk/db/installed ] && touch /lib/apk/db/installed 2>/dev/null || true
	[ -f /usr/lib/opkg/status ] && touch /usr/lib/opkg/status 2>/dev/null || true
}

install_via_opkg() {
	log "Installing the three packages with opkg..."
	# Note: do not use --force-reinstall; it would trigger the old theme postrm and reset theme configuration
	if opkg install "$TMP_DIR/$PKG1" "$TMP_DIR/$PKG2" "$TMP_DIR/$PKG3"; then
		return 0
	fi
	warn "Standard opkg installation failed (possibly because the SNAPSHOT/custom firmware package database differs from built-in components). The runtime environment is complete, so trying --nodeps..."
	if opkg install --nodeps "$TMP_DIR/$PKG1" "$TMP_DIR/$PKG2" "$TMP_DIR/$PKG3"; then
		return 0
	fi
	warn "opkg --nodeps also failed; falling back to generic unpack compatibility mode..."
	install_via_unpack
}

ensure_deps
if [ "$PKG_MGR" = "opkg" ]; then
	install_via_opkg
else
	install_via_unpack
fi
install_stun_bin

# Clear LuCI caches and reload rpcd (restart automatically if newly registered ubus objects do not appear)
rm -rf /tmp/luci-indexcache* /tmp/luci-modulecache
if [ -x /etc/init.d/rpcd ]; then
	/etc/init.d/rpcd reload >/dev/null 2>&1 || true
	if command -v ubus >/dev/null 2>&1 && ! ubus list maofan >/dev/null 2>&1; then
		/etc/init.d/rpcd restart >/dev/null 2>&1 || true
	fi
fi

# Enable the MaoFan theme by default (preserve existing user configuration)
if [ "$AUTO_ENABLE" -eq 1 ] && command -v uci >/dev/null 2>&1; then
	uci set luci.themes.Maofan='/luci-static/maofan'
	uci set luci.main.mediaurlbase='/luci-static/maofan'
	uci commit luci
	log "MaoFan theme enabled automatically"
fi

# Remove stale NAT cache so the upgraded logic probes again immediately
rm -f /tmp/maofan-nat.json

# Detect the per-device traffic accounting engine
if ! command -v nlbw >/dev/null 2>&1; then
	if [ -r /proc/net/nf_conntrack ]; then
		log "nlbwmon was not detected; the built-in lightweight conntrack per-device traffic accounting was enabled automatically (works out of the box with no extra dependencies)"
	elif [ "$PKG_MGR" = "apk" ]; then
		warn "Neither nlbwmon nor conntrack was detected; per-device traffic statistics will be unavailable (optional: apk add nlbwmon luci-app-nlbwmon)"
	else
		warn "Neither nlbwmon nor conntrack was detected; per-device traffic statistics will be unavailable (optional: opkg install nlbwmon luci-app-nlbwmon)"
	fi
fi

lan_ip="$(uci -q get network.lan.ipaddr 2>/dev/null | awk '{print $1}' | cut -d/ -f1 || true)"
log "=============================================="
log "MaoFan ${PKG_VER} installation complete!"
if [ -n "$lan_ip" ]; then
	log "Refresh or log in to LuCI again: http://${lan_ip}/"
else
	log "Refresh or log in to your router LuCI interface again"
fi
log "Tip: if the page reports insufficient permissions after the first upgrade, log out and log in again."
log "=============================================="
