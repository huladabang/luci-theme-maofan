#!/bin/sh
# MaoFan（猫点饭）OpenWrt / ImmortalWrt 一键安装、升级与卸载脚本
# 兼容 OpenWrt / ImmortalWrt / iStoreOS 23.05 / 24.10 (opkg) 及 25.12+ (apk)
# 项目主页：https://github.com/huladabang/luci-theme-maofan

set -eu

REPO="huladabang/luci-theme-maofan"
DEFAULT_VER="1.3.6"
DEFAULT_REL="r1"
META_URL="https://mao.fan/openwrt/theme/latest.json"
API_URL="https://api.github.com/repos/${REPO}/releases/latest"
MANIFEST_FILE="/etc/maofan/installed-files.list"

ACTION="install"
REQ_VER=""
CUSTOM_MIRROR="${MIRROR:-}"
AUTO_ENABLE=1
TMP_DIR=""
PENDING=""
CONFIG_LINKS=""

log()  { printf '[MaoFan] %s\n' "$*"; }
warn() { printf '[MaoFan] 注意：%s\n' "$*" >&2; }
die()  { printf '[MaoFan] 错误：%s\n' "$*" >&2; exit 1; }

# opkg removes unchanged conffiles. Keep their inodes linked in the same
# directory during removal, without copying or changing the active files.
restore_configs() {
	[ -n "$CONFIG_LINKS" ] || return 0
	for name in maofan maofan_screen; do
		[ -e "$CONFIG_LINKS/$name" ] || continue
		if [ -e "/etc/config/$name" ]; then
			rm -f "$CONFIG_LINKS/$name"
		else
			mv "$CONFIG_LINKS/$name" "/etc/config/$name"
		fi
	done
	rmdir "$CONFIG_LINKS"
	CONFIG_LINKS=""
}

cleanup() {
	restore_configs
	[ -z "${PENDING:-}" ] || rm -f "$PENDING"
	[ -n "${TMP_DIR:-}" ] && [ -d "$TMP_DIR" ] && rm -rf "$TMP_DIR"
	return 0
}
trap cleanup EXIT
trap 'exit 130' INT
trap 'exit 143' TERM

usage() {
	cat <<'EOF'
MaoFan（猫点饭）OpenWrt 主题与仪表盘一键安装脚本

用法:
  sh install.sh [选项]

选项:
  --version <版本>   安装指定版本（例如 1.1.0，默认自动检测最新版）
  --mirror <前缀>    指定自定义 GitHub 下载镜像前缀（默认优先走 mao.fan 官方 CDN）
  --no-enable        仅安装/升级，不自动切换当前 LuCI 主题
  --uninstall        卸载 MaoFan 三件套并恢复默认主题（不改动网络配置）
  -h, --help         显示帮助信息
EOF
}

while [ "$#" -gt 0 ]; do
	case "$1" in
		--version)
			[ "$#" -ge 2 ] || die "--version 缺少参数"
			REQ_VER="$2"
			shift 2
			;;
		--mirror)
			[ "$#" -ge 2 ] || die "--mirror 缺少参数"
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
			die "未知参数：$1（使用 --help 查看用法）"
			;;
	esac
done

# 基础环境校验
[ "$(id -u)" -eq 0 ] || die "请使用 root 权限在 OpenWrt 路由器上运行此脚本"
[ -f /etc/openwrt_release ] || [ -d /usr/lib/lua/luci ] || [ -d /usr/share/ucode/luci ] || \
	die "未检测到 OpenWrt / ImmortalWrt 环境，请在路由器 SSH 中运行"

# 选择下载工具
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

# 检测包管理器：优先识别真实包库（兼容 OpenWrt 23.05/24.10 opkg、25.12+/SNAPSHOT apk 以及双包管理器共存固件）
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

# Do not mix legacy IPK extraction with an existing native installation.
if [ "$PKG_MGR" = apk ]; then
	apk info >/dev/null 2>&1 || die "无法读取 apk 安装数据库，无法确认文件归属"
	for pkg in maofan-data luci-app-maofan luci-theme-maofan maofan-screen; do
		if apk info -e "$pkg" >/dev/null 2>&1; then
			die "$pkg 已由 apk 管理，请使用 apk 更新或卸载"
		fi
	done
fi

wait_for_maofan() {
	for _ in 1 2 3 4 5; do
		ubus list maofan 2>/dev/null | grep -qx maofan && return 0
		sleep 1
	done
	return 1
}

# Match the exact asset name once, including optional binaries we actually apply.
verify_asset() {
	expected="$(awk -v asset="$1" '
		NF == 2 && $2 == asset { hash = $1; n++ }
		END { if (n != 1 || length(hash) != 64 || hash ~ /[^[:xdigit:]]/) exit 1; print tolower(hash) }
	' "$TMP_DIR/SHA256SUMS.txt")" || die "SHA256SUMS.txt 缺少或重复了 $1 的有效校验记录"
	actual="$(sha256sum "$TMP_DIR/$1")" || die "无法计算 $1 的 SHA-256"
	[ "${actual%% *}" = "$expected" ] || die "$1 的 SHA-256 校验失败"
}

# Old unpack manifests may remain after a native package takes ownership.
check_owner() {
	if [ "$PKG_MGR" = apk ] && apk info -W "$1" >/dev/null 2>&1; then
		die "$1 已由 apk 管理，请使用 apk 更新或卸载对应的软件包"
	fi
	if [ "$PKG_MGR" = opkg ]; then
		owner="$(opkg search "$1" 2>/dev/null)" || die "无法查询 $1 的 opkg 归属"
		if [ "$ACTION" = uninstall ]; then
			case "${owner%% *}" in
				maofan-data|luci-theme-maofan|luci-app-maofan|maofan-screen) return 0 ;;
			esac
		fi
		[ -z "$owner" ] || die "$1 已由 opkg 管理（$owner），不能手动覆盖或删除"
	fi
}

replace_file() {
	PENDING="$(mktemp "$2.XXXXXX")" || die "创建 $2 的临时文件失败"
	cp -p "$1" "$PENDING" || die "复制 $2 失败"
	mv -f "$PENDING" "$2" || die "安装 $2 失败"
	PENDING=""
}

# Stage all payloads first. Existing UCI files never leave their original path.
# Rename each completed file so replacing the running upgrader does not truncate it.
unpack_packages() {
	stage="$(mktemp -d "$TMP_DIR/unpack.XXXXXX")" || die "创建临时目录失败"
	mkdir -p "$stage/root" || die "创建解包目录失败"
	for pkg in "$@"; do
		rm -f "$stage/data.tar.gz" || die "清理临时文件失败"
		tar -xzf "$TMP_DIR/$pkg" -C "$stage" || die "解包 $pkg 失败"
		[ -s "$stage/data.tar.gz" ] || die "$pkg 缺少 data.tar.gz"
		tar -xzf "$stage/data.tar.gz" -C "$stage/root" || die "解包 $pkg 的文件失败"
	done
	find "$stage/root" -type f > "$stage/files" || die "读取文件清单失败"
	[ -s "$stage/files" ] || die "安装包未包含文件"
	: > "$stage/paths"
	while IFS= read -r src; do
		path="${src#"$stage/root"}"
		case "$path" in
			/etc/config/maofan|/etc/config/maofan_screen)
				if [ -e "$path" ] || [ -L "$path" ]; then continue; fi ;;
		esac
		check_owner "$path"
		printf '%s\n' "$path" >> "$stage/paths" || die "写入临时清单失败"
	done < "$stage/files"

	mkdir -p /etc/maofan || die "创建安装目录失败"
	while IFS= read -r path; do
		mkdir -p "${path%/*}" || die "创建 $path 所在目录失败"
		replace_file "$stage/root$path" "$path"
	done < "$stage/paths"
	if [ -f "$MANIFEST_FILE" ]; then
		cat "$MANIFEST_FILE" >> "$stage/paths" || die "读取旧安装清单失败"
	fi
	PENDING="$(mktemp "$MANIFEST_FILE.XXXXXX")" || die "创建安装清单失败"
	sort -u "$stage/paths" > "$PENDING" || die "生成安装清单失败"
	mv -f "$PENDING" "$MANIFEST_FILE" || die "保存安装清单失败"
	PENDING=""
}

# 一键卸载
do_uninstall() {
	log "开始卸载 MaoFan 主题与仪表盘..."
	# Check the entire old manifest before stopping services or switching themes.
	if [ -f "$MANIFEST_FILE" ]; then
		while IFS= read -r fpath; do
			[ -z "$fpath" ] || check_owner "$fpath"
		done < "$MANIFEST_FILE"
	fi
	for fpath in /usr/libexec/maofan-stun /usr/libexec/maofan-screen /etc/init.d/maofan-screen; do
		check_owner "$fpath"
	done
	if command -v uci >/dev/null 2>&1; then
		cur_theme="$(uci -q get luci.main.mediaurlbase || true)"
		if [ "$cur_theme" = "/luci-static/maofan" ]; then
			if [ -d /www/luci-static/argon ]; then
				uci set luci.main.mediaurlbase='/luci-static/argon'
				log "已将主题切回 Argon"
			else
				uci set luci.main.mediaurlbase='/luci-static/bootstrap'
				log "已将主题切回 Bootstrap"
			fi
		fi
		uci -q delete luci.themes.Maofan || true
		uci commit luci || die "保存主题配置失败"
	fi

	[ -x /etc/init.d/maofan-collector ] && /etc/init.d/maofan-collector stop >/dev/null 2>&1 || true
	[ -x /etc/init.d/maofan-collector ] && /etc/init.d/maofan-collector disable >/dev/null 2>&1 || true
	if [ -x /etc/init.d/maofan-screen ]; then
		/etc/init.d/maofan-screen stop >/dev/null 2>&1 || true
		/etc/init.d/maofan-screen disable >/dev/null 2>&1 || true
		log "已停止 MaoFan 副屏并恢复原厂屏幕"
	fi

	if [ "$PKG_MGR" = opkg ]; then
		CONFIG_LINKS="$(mktemp -d /etc/config/.maofan.XXXXXX)"
		for name in maofan maofan_screen; do
			if [ -f "/etc/config/$name" ]; then
				ln "/etc/config/$name" "$CONFIG_LINKS/$name" || die "无法保留 /etc/config/$name"
			fi
		done
		opkg remove maofan-screen luci-theme-maofan luci-app-maofan maofan-data || die "opkg 卸载失败"
		restore_configs
	fi

	if [ -f "$MANIFEST_FILE" ]; then
		while IFS= read -r fpath; do
			[ -n "$fpath" ] || continue
			case "$fpath" in
				/etc/config/maofan|/etc/config/maofan_screen) continue ;;
			esac
			rm -f "$fpath" || die "无法删除 $fpath"
		done < "$MANIFEST_FILE"
		rm -f "$MANIFEST_FILE"
	fi

	rm -rf /usr/libexec/maofan-stun /usr/libexec/maofan-screen /etc/init.d/maofan-screen /tmp/maofan-history.json /tmp/maofan-history.json.new /tmp/maofan-nat.json /tmp/maofan-wallpapers.json /tmp/luci-indexcache* /tmp/luci-modulecache
	if [ -x /etc/init.d/rpcd ]; then
		/etc/init.d/rpcd reload || die "rpcd 重载失败"
	fi
	log "卸载完成（已保留 /etc/config/maofan 及全部网络配置）。"
	exit 0
}

[ "$ACTION" = "uninstall" ] && do_uninstall

[ -n "$FETCH_TOOL" ] || die "未找到 curl / uclient-fetch / wget，无法下载安装包"

# 严格检查 ucode LuCI 模板引擎（区分 OpenWrt 23.05+ 与旧版 21.02 / 22.03 Lua LuCI）
if [ ! -d /usr/share/ucode/luci/template ]; then
	die "当前固件使用的是旧版 Lua LuCI（未找到 /usr/share/ucode/luci/template），例如 OpenWrt 21.02 / 22.03 或部分原厂旧底座固件。MaoFan 仅支持基于 ucode LuCI 的 OpenWrt / ImmortalWrt 23.05 / 24.10 / 25.12+。"
fi

# 检查可用磁盘空间（至少保留 300 KB）
avail_kb="$(df -k /overlay 2>/dev/null | awk 'NR==2 {print $4}')"
if [ -z "$avail_kb" ]; then
	avail_kb="$(df -k / 2>/dev/null | awk 'NR==2 {print $4}')"
fi
if [ -n "$avail_kb" ] && [ "$avail_kb" -lt 300 ] 2>/dev/null; then
	die "路由器剩余存储空间不足（当前约 ${avail_kb} KB，至少需要 300 KB）"
fi

# 解析版本号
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
	log "正在检测最新版本..."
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

log "准备安装 MaoFan ${PKG_VER}（包管理器：${PKG_MGR}，下载工具：${FETCH_TOOL}）"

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
		ghproxy) printf 'https://gh-proxy.com/%s/%s' "$BASE_URL" "$fname" ;;
		direct)  printf '%s/%s' "$BASE_URL" "$fname" ;;
		*)       return 1 ;;
	esac
}

channel_label() {
	case "$1" in
		custom)  printf '%s' "$CUSTOM_MIRROR" ;;
		maofan)  printf 'mao.fan CDN' ;;
		ghproxy) printf 'gh-proxy.com 镜像' ;;
		direct)  printf 'GitHub 官方直连' ;;
		*)       printf '%s' "$1" ;;
	esac
}

download_asset() {
	fname="$1"
	dest="$TMP_DIR/$fname"
	if [ -n "$CUSTOM_MIRROR" ]; then
		base_order="custom maofan ghproxy direct"
	else
		base_order="maofan ghproxy direct"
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
				log "已连通下载源：$(channel_label "$ch")"
			fi
			return 0
		fi
	done
	return 1
}

PKG1="maofan-data_${PKG_VER}_all.ipk"
PKG2="luci-app-maofan_${PKG_VER}_all.ipk"
PKG3="luci-theme-maofan_${PKG_VER}_all.ipk"
PKG_SCREEN="maofan-screen_${PKG_VER}_aarch64.ipk"

detect_screen_support() {
	case "$(uname -m 2>/dev/null || true)" in
		aarch64|arm64) ;;
		*) return 1 ;;
	esac
	[ -c /dev/fb0 ] || return 1
	[ "$(cat /sys/class/graphics/fb0/virtual_size 2>/dev/null || true)" = "172,320" ] || return 1
	[ "$(cat /sys/class/graphics/fb0/bits_per_pixel 2>/dev/null || true)" = "16" ] || return 1
	return 0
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

STUN_ARCH="$(detect_stun_arch)"
STUN_ASSET=""
if [ -n "$STUN_ARCH" ]; then
	STUN_ASSET="maofan-stun-${STUN_ARCH}"
fi

for f in "$PKG1" "$PKG2" "$PKG3"; do
	log "正在下载 ${f}..."
	download_asset "$f" || die "下载 ${f} 失败，请检查网络或尝试设置自定义 MIRROR 前缀"
done

STUN_DOWNLOADED=0
if [ -n "$STUN_ASSET" ]; then
	log "正在下载内置 STUN 探测工具 ${STUN_ASSET}（约 60 KB，零依赖）..."
	if download_asset "$STUN_ASSET"; then
		STUN_DOWNLOADED=1
	else
		warn "下载 ${STUN_ASSET} 失败，将回退使用系统 ucode-mod-socket（如有）"
	fi
fi

SCREEN_DOWNLOADED=0
if detect_screen_support; then
	log "检测到 172x320 1.47 寸副屏硬件，正在下载 ${PKG_SCREEN}（约 155 KB）..."
	if download_asset "$PKG_SCREEN"; then
		SCREEN_DOWNLOADED=1
	else
		warn "下载 ${PKG_SCREEN} 失败，跳过副屏组件安装（稍后可在设置中一键安装）"
	fi
fi

command -v sha256sum >/dev/null 2>&1 || die "缺少 sha256sum，无法校验安装包"
download_asset "SHA256SUMS.txt" || die "下载 SHA256SUMS.txt 失败"
for f in "$PKG1" "$PKG2" "$PKG3"; do
	verify_asset "$f"
done
if [ "$STUN_DOWNLOADED" -eq 1 ]; then
	verify_asset "$STUN_ASSET"
	check_owner /usr/libexec/maofan-stun
fi
if [ "$SCREEN_DOWNLOADED" -eq 1 ]; then
	verify_asset "$PKG_SCREEN"
fi
log "SHA-256 完整性校验通过"

# 通过真实运行能力检测核心依赖（仅需 LuCI 自带的 ucode + fs/ubus/uci + rpcd，零额外依赖）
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

	if [ -f /usr/lib/ucode/socket.so ] && ! ucode -e "require('socket')" >/dev/null 2>&1; then
		warn "可选组件 ucode-mod-socket 无法加载，保留现有组件"
	fi

	[ -z "$MISSING_DEPS" ] && return 0

	case "$PKG_MGR" in
		opkg)
			opkg update >/dev/null 2>&1 || warn "opkg update 失败，尝试直接安装依赖"
			log "正在通过 opkg 安装缺失核心依赖：${MISSING_DEPS}..."
			# shellcheck disable=SC2086
			opkg install $MISSING_DEPS || die "必要依赖安装失败：${MISSING_DEPS}（请先检查软件源网络或手动安装）"
			;;
		apk)
			apk update >/dev/null 2>&1 || warn "apk update 失败，尝试直接安装依赖"
			log "正在通过 apk 安装缺失核心依赖：${MISSING_DEPS}..."
			# shellcheck disable=SC2086
			apk add $MISSING_DEPS || die "必要依赖安装失败：${MISSING_DEPS}（请先检查软件源网络或手动安装）"
			;;
		*)
			die "当前系统缺少必要运行组件：${MISSING_DEPS}，且未检测到可用包管理器"
			;;
	esac
}

install_stun_bin() {
	[ "$STUN_DOWNLOADED" -eq 1 ] || return 0
	chmod 0755 "$TMP_DIR/$STUN_ASSET" 2>/dev/null || return 0
	if "$TMP_DIR/$STUN_ASSET" -V >/dev/null 2>&1; then
		mkdir -p /usr/libexec
		replace_file "$TMP_DIR/$STUN_ASSET" /usr/libexec/maofan-stun
		log "已安装内置零依赖 STUN 工具（/usr/libexec/maofan-stun，${STUN_ARCH}）"
	else
		warn "${STUN_ASSET} 与当前 CPU 架构不兼容，已跳过"
	fi
}

install_via_unpack() {
	log "正在以兼容模式解包安装三件套（${PKG_MGR}）…"
	unpack_packages "$PKG1" "$PKG2" "$PKG3"
	if [ -x /etc/uci-defaults/30-luci-theme-maofan ]; then
		/etc/uci-defaults/30-luci-theme-maofan || die "注册主题失败"
	fi
	if [ -x /etc/init.d/maofan-collector ]; then
		/etc/init.d/maofan-collector enable || die "采集服务启用失败"
		/etc/init.d/maofan-collector restart || die "采集服务启动失败"
	fi
	[ -f /lib/apk/db/installed ] && touch /lib/apk/db/installed 2>/dev/null || true
	[ -f /usr/lib/opkg/status ] && touch /usr/lib/opkg/status 2>/dev/null || true
}

install_via_opkg() {
	log "正在通过 opkg 安装三件套..."
	# 注意：禁止使用 --force-reinstall，避免触发旧主题 postrm 重置主题配置
	if opkg install "$TMP_DIR/$PKG1" "$TMP_DIR/$PKG2" "$TMP_DIR/$PKG3"; then
		return 0
	fi
	warn "opkg 标准安装失败（可能是 SNAPSHOT/定制固件包数据库与系统内置组件不一致），由于已验证运行环境完整，尝试 --nodeps 安装..."
	if opkg install --nodeps "$TMP_DIR/$PKG1" "$TMP_DIR/$PKG2" "$TMP_DIR/$PKG3"; then
		return 0
	fi
	warn "opkg --nodeps 仍失败，自动回退为通用兼容解包模式..."
	install_via_unpack
}

ensure_screen_service() {
	[ -x /etc/init.d/maofan-screen ] || return 0
	sc_en="$(uci -q get maofan_screen.main.enabled 2>/dev/null || echo 1)"
	if [ "$sc_en" != "0" ]; then
		/etc/init.d/maofan-screen enable || die "副屏服务启用失败"
		/etc/init.d/maofan-screen restart || die "副屏服务启动失败"
	fi
}

install_screen_pkg() {
	[ "$SCREEN_DOWNLOADED" -eq 1 ] || return 0
	if [ "$PKG_MGR" = "opkg" ]; then
		if [ -x /etc/init.d/maofan-screen ]; then
			MAOFAN_SCREEN_RESTARTING=1 /etc/init.d/maofan-screen stop >/dev/null 2>&1 || true
		fi
		if opkg install "$TMP_DIR/$PKG_SCREEN"; then
			ensure_screen_service
			log "已通过 opkg 安装并启动 MaoFan 副屏组件"
			return 0
		fi
		if opkg install --nodeps "$TMP_DIR/$PKG_SCREEN"; then
			ensure_screen_service
			log "已通过 opkg (--nodeps) 安装并启动 MaoFan 副屏组件"
			return 0
		fi
		warn "opkg 安装副屏包受限，自动回退兼容解包模式..."
	fi
	unpack_packages "$PKG_SCREEN"
	ensure_screen_service
	log "已安装 MaoFan 副屏组件"
}

ensure_deps
if [ "$PKG_MGR" = "opkg" ]; then
	install_via_opkg
else
	install_via_unpack
fi
install_stun_bin
install_screen_pkg

# 清理 LuCI 缓存并重载 rpcd（若新注册的 ubus 接口未生效则自动 restart）
rm -rf /tmp/luci-indexcache* /tmp/luci-modulecache
if ! /etc/init.d/rpcd reload || ! wait_for_maofan; then
	/etc/init.d/rpcd restart || die "rpcd 重启失败"
	wait_for_maofan || die "重启后未找到 maofan 服务"
fi

# 默认启用 MaoFan 主题（保留老用户已有配置）
if [ "$AUTO_ENABLE" -eq 1 ] && command -v uci >/dev/null 2>&1; then
	uci set luci.themes.Maofan='/luci-static/maofan'
	uci set luci.main.mediaurlbase='/luci-static/maofan'
	uci commit luci
	log "已自动启用 MaoFan 主题"
fi

# 清理旧的 NAT 缓存，使升级后立即按最新逻辑重新探测
rm -f /tmp/maofan-nat.json

# 提示单设备流量统计引擎
if ! command -v nlbw >/dev/null 2>&1; then
	if [ -r /proc/net/nf_conntrack ]; then
		log "未检测到 nlbwmon，已自动启用内置 conntrack 轻量单设备流量统计（开箱即用，零额外依赖）"
	elif [ "$PKG_MGR" = "apk" ]; then
		warn "未检测到 nlbwmon 或 conntrack，单设备流量统计将不可用（可选执行：apk add nlbwmon luci-app-nlbwmon）"
	else
		warn "未检测到 nlbwmon 或 conntrack，单设备流量统计将不可用（可选执行：opkg install nlbwmon luci-app-nlbwmon）"
	fi
fi

lan_ip="$(uci -q get network.lan.ipaddr 2>/dev/null | awk '{print $1}' | cut -d/ -f1 || true)"
log "=============================================="
log "MaoFan ${PKG_VER} 安装完成！"
if [ -n "$lan_ip" ]; then
	log "请刷新或重新登录 LuCI：http://${lan_ip}/"
else
	log "请刷新或重新登录您的路由器 LuCI 管理后台"
fi
log "提示：首次升级若页面提示权限不足，退出重新登录即可生效。"
log "=============================================="
