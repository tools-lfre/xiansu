#!/bin/bash
#
# xiansu 一键安装脚本
#
#   用法：
#     bash <(curl -Ls https://raw.githubusercontent.com/tools-lfre/xiansu/main/xiansu-install.sh)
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
SOURCE_URL="${RAW_BASE}/xiansu"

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
    command -v tc   >/dev/null 2>&1 || missing+=("tc")
    command -v ip   >/dev/null 2>&1 || missing+=("ip")
    command -v curl >/dev/null 2>&1 && command -v wget >/dev/null 2>&1 && \
        { command -v tc >/dev/null 2>&1 && command -v ip >/dev/null 2>&1; } || missing+=("curl/wget")

    if [ ${#missing[@]} -gt 0 ]; then
        warn "缺少依赖：${missing[*]}"
        info "正在安装依赖 ..."
        if command -v apt-get >/dev/null 2>&1; then
            apt-get update -qq && apt-get install -y -qq iproute2 curl ca-certificates
        elif command -v yum >/dev/null 2>&1; then
            yum install -y -q iproute curl ca-certificates
        elif command -v dnf >/dev/null 2>&1; then
            dnf install -y -q iproute curl ca-certificates
        elif command -v pacman >/dev/null 2>&1; then
            pacman -Sy --noconfirm iproute2 curl ca-certificates
        else
            fail "无法自动安装依赖，请手动安装 iproute2（提供 tc / ip 命令）后重试"
        fi
        ok "依赖安装完成"
    fi
    command -v tc >/dev/null 2>&1 || fail "tc 命令仍不可用，请手动安装 iproute2"
    command -v ip >/dev/null 2>&1 || fail "ip 命令仍不可用，请手动安装 iproute2"
}

# ---------------------------------------------------------------- 下载脚本 --
fetch_script() {
    local tmp
    tmp="$(mktemp /tmp/xiansu.XXXXXX)"

    info "正在下载 xiansu 主脚本 ..."
    info "源地址：$SOURCE_URL"

    if command -v curl >/dev/null 2>&1; then
        curl -fsSL --retry 3 --connect-timeout 15 "$SOURCE_URL" -o "$tmp" || {
            rm -f "$tmp"; fail "下载失败，请检查网络或手动下载后重试"
        }
    elif command -v wget >/dev/null 2>&1; then
        wget -q --tries=3 --timeout=15 -O "$tmp" "$SOURCE_URL" || {
            rm -f "$tmp"; fail "下载失败，请检查网络或手动下载后重试"
        }
    else
        rm -f "$tmp"; fail "缺少 curl 或 wget，无法下载"
    fi

    # 基本有效性检查：必须是 bash 脚本且包含关键函数
    if [ ! -s "$tmp" ]; then
        rm -f "$tmp"; fail "下载到的文件为空"
    fi
    if ! head -n1 "$tmp" | grep -q "bash"; then
        rm -f "$tmp"; fail "下载到的文件不是有效的 bash 脚本"
    fi
    if ! grep -q "show_status()" "$tmp"; then
        rm -f "$tmp"; fail "下载到的文件缺少预期内容，可能被网络劫持或仓库已变更"
    fi

    MAIN_TMP="$tmp"
    ok "下载完成（$(wc -c <"$tmp" | tr -d ' ') 字节）"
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
    # 确保 /usr/local/bin 在 PATH 中
    local current
    current="$(echo "$PATH" | tr ':' '\n')"
    if ! echo "$current" | grep -qx "/usr/local/bin"; then
        warn "/usr/local/bin 不在当前 PATH 中"
        for rc in /etc/profile /etc/bash.bashrc /root/.bashrc /root/.profile; do
            [ -f "$rc" ] || continue
            if ! grep -q "/usr/local/bin" "$rc"; then
                printf '\n# added by xiansu-install\nexport PATH="$PATH:/usr/local/bin"\n' >>"$rc"
                info "已向 $rc 追加 PATH 设置"
            fi
        done
        ok "新开一个终端后即可直接使用 xiansu 命令"
    fi
}

setup_service() {
    if ! command -v systemctl >/dev/null 2>&1; then
        warn "未检测到 systemd，跳过开机自恢复配置"
        return 0
    fi
    info "正在配置开机自恢复服务 ..."
    if "$TARGET" install-service >/dev/null 2>&1; then
        ok "已安装 xiansu-limit.service（限速配置后会自动启用）"
    else
        warn "服务安装失败，不影响手动使用；可在菜单 [4] 中重新开启"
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
    setup_service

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
