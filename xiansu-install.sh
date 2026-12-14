#!/bin/bash
#
# xiansu 一键安装脚本
#
#   用法（推荐：codeload 源站直出，无 CDN 缓存）：
#     bash <(curl -fsSL https://codeload.github.com/tools-lfre/xiansu/tar.gz/refs/heads/main | tar -xzO --wildcards '*/xiansu-install.sh')
#
#   安装内容：
#     /usr/local/bin/xiansu        主脚本（限速管理菜单）
#     /etc/xiansu/                 配置目录
#     /etc/systemd/system/xiansu-limit.service   开机自恢复服务
#
#   装完直接在终端输入：xiansu
#
set -euo pipefail

RED='\033[0;31m'
GREEN='\033[0;32m'
YELLOW='\033[0;33m'
CYAN='\033[0;36m'
PLAIN='\033[0m'

XIANSU_REPO="${XIANSU_REPO:-tools-lfre/xiansu}"
RAW_BASE="https://raw.githubusercontent.com/${XIANSU_REPO}/main"
TARGET="/usr/local/bin/xiansu"
# 缓存破坏参数：raw / jsDelivr 的 @main 会被 CDN 缓存旧内容，加随机参数强制回源
CACHE_BUST="$(date +%s)${RANDOM}"
SOURCE_URL="${RAW_BASE}/xiansu?cb=${CACHE_BUST}"
TARBALL_URL="https://codeload.github.com/${XIANSU_REPO}/tar.gz/refs/heads/main"
CDN_URL="https://cdn.jsdelivr.net/gh/${XIANSU_REPO}@main/xiansu?cb=${CACHE_BUST}"
SUMS_URL="${RAW_BASE}/SHA256SUMS?cb=${CACHE_BUST}"

info()  { printf '%s[信息]%s %s\n' "$CYAN"  "$PLAIN" "$*"; }
ok()    { printf '%s[成功]%s %s\n' "$GREEN" "$PLAIN" "$*"; }
warn()  { printf '%s[警告]%s %s\n' "$YELLOW" "$PLAIN" "$*"; }
fail()  { printf '%s[错误]%s %s\n' "$RED"    "$PLAIN" "$*" >&2; exit 1; }

# ---------------------------------------------------------------- 环境检查 --
check_root() {
    if [ "$(id -u)" -ne 0 ]; then
        fail "请用 root 身份运行：sudo bash xiansu-install.sh"
    fi
}

check_os() {
    if [ -f /etc/os-release ]; then
        # shellcheck disable=SC1091
        . /etc/os-release
        printf '  系统   : %s %s\n' "$NAME" "${VERSION:-}"
    fi
    printf '  内核   : %s\n' "$(uname -r)"
    printf '  架构   : %s\n' "$(uname -m)"
}

check_deps() {
    local missing=()
    command -v tc >/dev/null 2>&1 || missing+=("tc")
    command -v ip >/dev/null 2>&1 || missing+=("ip")
    # 下载只需要 curl 或 wget 其中之一即可，不是两个都要
    if ! command -v curl >/dev/null 2>&1 && ! command -v wget >/dev/null 2>&1; then
        missing+=("curl/wget")
    fi

    if [ ${#missing[@]} -gt 0 ]; then
        warn "缺少依赖：${missing[*]}"
        info "正在安装依赖 ..."
        if command -v apt-get >/dev/null 2>&1; then
            apt-get update -qq && apt-get install -y -qq iproute2 curl wget ca-certificates
        elif command -v yum >/dev/null 2>&1; then
            yum install -y -q iproute curl wget ca-certificates
        elif command -v dnf >/dev/null 2>&1; then
            dnf install -y -q iproute curl wget ca-certificates
        elif command -v pacman >/dev/null 2>&1; then
            pacman -Sy --noconfirm iproute2 curl wget ca-certificates
        else
            fail "无法自动安装依赖，请手动安装后重试：
    Debian/Ubuntu : apt-get install -y iproute2 curl wget
    CentOS/RHEL    : yum install -y iproute curl wget
    Arch           : pacman -S iproute2 curl wget"
        fi
        ok "依赖安装完成"
    fi
    command -v tc >/dev/null 2>&1 || fail "tc 命令仍不可用，请手动安装 iproute2"
    command -v ip >/dev/null 2>&1 || fail "ip 命令仍不可用，请手动安装 iproute2"
}

# ---------------------------------------------------------------- 下载脚本 --
# 下载源优先级（关键：必须优先无 CDN 缓存的源，否则会装到旧版）：
#   1) codeload.github.com  tarball —— 源站直出，无 CDN 缓存，始终最新（首选）
#   2) raw.githubusercontent.com  单文件直链（带缓存破坏参数）
#   3) jsDelivr CDN  第三方镜像（带缓存破坏参数，兜底）
# 历史教训：raw / jsDelivr 的 @main 曾缓存旧脚本，导致反复安装到旧版。

# 校验下载内容：必须是 bash 脚本且包含预期函数
validate_script() {
    local f="$1"
    if [ ! -s "$f" ]; then
        return 1
    fi
    head -n1 "$f" | grep -q "bash" || return 1
    grep -q "show_status()" "$f" || return 1
    return 0
}

# 若服务器上有 sha256sum，则用它校验主脚本哈希（防止缓存旧版蒙混过关）。
# 取仓库自带 SHA256SUMS；拿不到则跳过校验（不阻断安装）。
verify_checksum() {
    local f="$1" sums want
    command -v sha256sum >/dev/null 2>&1 || return 0
    sums="$(mktemp /tmp/xiansu-sums.XXXXXX)"
    if download_to "$SUMS_URL" "$sums" && grep -q '\*xiansu$' "$sums"; then
        want="$(awk '$2=="*xiansu"{print $1}' "$sums" | head -n1)"
        if [ -n "$want" ]; then
            local got
            got="$(sha256sum "$f" | awk '{print $1}')"
            if [ "$got" != "$want" ]; then
                rm -f "$sums"
                return 1
            fi
        fi
    fi
    rm -f "$sums"
    return 0
}

# 用 curl / wget 下载到目标文件，成功返回 0
download_to() {
    local url="$1" out="$2"
    if command -v curl >/dev/null 2>&1; then
        curl -fsSL --retry 2 --connect-timeout 15 --max-time 120 "$url" -o "$out" 2>/dev/null
    elif command -v wget >/dev/null 2>&1; then
        wget -q --tries=2 --timeout=15 -O "$out" "$url" 2>/dev/null
    else
        return 1
    fi
}

# 方式 1/3：单文件直链
fetch_raw() {
    local url="$1" tmp="$2"
    download_to "$url" "$tmp" || return 1
    validate_script "$tmp"
}

# 方式 2：仓库 tarball
# 注意：必须把主脚本复制到调用方指定的输出路径，
# 否则清理临时目录时会把结果一起删掉（曾导致「下载成功但文件不存在」）。
fetch_tarball() {
    local out="$1" tmpdir found
    tmpdir="$(mktemp -d /tmp/xiansu-dl.XXXXXX)" || return 1

    if ! download_to "${TARBALL_URL}" "${tmpdir}/repo.tar.gz"; then
        rm -rf "$tmpdir"; return 1
    fi
    if ! tar -xzf "${tmpdir}/repo.tar.gz" -C "$tmpdir" 2>/dev/null; then
        rm -rf "$tmpdir"; return 1
    fi

    # tarball 内目录名为 <repo>-<branch>，用 find 定位主脚本
    found="$(find "$tmpdir" -maxdepth 3 -type f -name xiansu ! -name '*.sh' 2>/dev/null | head -n1)"
    if [ -z "$found" ]; then
        found="$(find "$tmpdir" -maxdepth 3 -type f -name xiansu 2>/dev/null | head -n1)"
    fi
    if [ -z "$found" ] || ! validate_script "$found"; then
        rm -rf "$tmpdir"; return 1
    fi

    cp -f "$found" "$out" || { rm -rf "$tmpdir"; return 1; }
    rm -rf "$tmpdir"
    [ -s "$out" ]
}

fetch_script() {
    local tmp
    tmp="$(mktemp /tmp/xiansu.XXXXXX)"

    info "正在下载 xiansu 主脚本 ..."

    # --- 方式 1：仓库 tarball（无 CDN 缓存，首选）---
    info "[1/3] 尝试仓库 tarball（源站直出，最新）..."
    if fetch_tarball "$tmp" && verify_checksum "$tmp"; then
        MAIN_TMP="$tmp"
        ok "下载完成（$(wc -c <"$tmp" | tr -d ' ') 字节，来源：仓库 tarball，已校验）"
        return 0
    fi
    rm -f "$tmp"

    # --- 方式 2：raw 直链（带缓存破坏参数）---
    info "[2/3] tarball 不可用，尝试 raw 直链 ..."
    if fetch_raw "$SOURCE_URL" "$tmp" && verify_checksum "$tmp"; then
        MAIN_TMP="$tmp"
        ok "下载完成（$(wc -c <"$tmp" | tr -d ' ') 字节，来源：raw 直链，已校验）"
        return 0
    fi
    rm -f "$tmp"

    # --- 方式 3：jsDelivr CDN（带缓存破坏参数，兜底）---
    info "[3/3] 尝试 jsDelivr CDN ..."
    if fetch_raw "$CDN_URL" "$tmp" && verify_checksum "$tmp"; then
        MAIN_TMP="$tmp"
        ok "下载完成（$(wc -c <"$tmp" | tr -d ' ') 字节，来源：jsDelivr CDN，已校验）"
        return 0
    fi
    rm -f "$tmp"

    fail "全部下载源均失败或校验不通过。请检查服务器网络后重试：
    bash <(curl -fsSL \"https://codeload.github.com/${XIANSU_REPO}/tar.gz/refs/heads/main\" | tar -xzO --wildcards '*/xiansu-install.sh')"
}

# ---------------------------------------------------------------- 安装部署 --
install_script() {
    mkdir -p /usr/local/bin
    # 先备份旧版本，出问题可回退
    if [ -f "$TARGET" ]; then
        cp -f "$TARGET" "${TARGET}.bak.$(date +%Y%m%d%H%M%S)"
        info "已备份旧版本到 ${TARGET}.bak.*"
    fi
    install -m 755 "$MAIN_TMP" "$TARGET"
    rm -f "$MAIN_TMP"
    ok "已安装到 $TARGET"
}

setup_path() {
    # /usr/local/bin 在绝大多数 Linux 发行版里是标准 PATH，
    # 只有当前 shell 未包含它时才需要补写（用 command -v 实测，比解析 PATH 可靠）
    if command -v xiansu >/dev/null 2>&1; then
        ok "xiansu 命令已可直接使用：$(command -v xiansu)"
        return 0
    fi

    warn "当前 shell 的 PATH 中未包含 /usr/local/bin"
    local rc changed=0
    for rc in /etc/profile.d/xiansu.sh /etc/profile /root/.bashrc /root/.profile; do
        [ -f "$rc" ] || continue
        if ! grep -q "/usr/local/bin" "$rc"; then
            printf '\n# added by xiansu-install\nexport PATH="$PATH:/usr/local/bin"\n' >>"$rc"
            info "已向 $rc 追加 PATH 设置"
            changed=1
        fi
    done

    if [ "$changed" = "1" ]; then
        # 让当前 shell 立即生效
        export PATH="$PATH:/usr/local/bin"
        ok "已更新 PATH，当前会话即可使用 xiansu 命令"
    else
        ok "如提示 command not found，请执行：export PATH=\$PATH:/usr/local/bin"
    fi
}

show_next_steps() {
    cat <<EOF

========================================
  安装完成
========================================

  主脚本   : $TARGET
  配置目录 : /etc/xiansu
  自恢复   : xiansu-limit.service（需先完成一次限速配置）

  常用命令：
    xiansu            进入中文菜单（设置 / 查看 / 取消限速）
    xiansu status     查看当前限速状态
    xiansu test       环境自检 + 预览将要下发的规则
    xiansu raw        查看内核里完整的 tc 原始输出（排障用）
    xiansu clear      取消限速并恢复默认网络策略

  现在就可以直接输入 xiansu 开始配置。

EOF
}

# -------------------------------------------------------------------- 主流程 --
main() {
    printf '\n========================================\n'
    printf '  xiansu · S-UI 服务器限速管理 · 安装向导\n'
    printf '========================================\n\n'

    check_root
    printf '\n'
    check_os
    printf '\n'

    check_deps
    fetch_script
    install_script
    setup_path

    show_next_steps

    # 若当前是交互式终端，直接进入菜单
    if [ -t 0 ] && [ -t 1 ]; then
        printf '是否现在进入限速菜单？[Y/n]：'
        read -r ans
        case "$ans" in
            n|N|no|NO) echo "稍后可用 xiansu 命令进入"; exit 0 ;;
        esac
        exec "$TARGET"
    fi
}

main "$@"
