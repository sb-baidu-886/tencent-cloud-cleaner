#!/bin/bash
# ============================================================================
# Tencent Cloud Agent Cleaner (腾讯云监控组件一键清理)
# ============================================================================
# 清理腾讯云 VPS 预装的所有监控/安全 Agent，防止复活
#
# 覆盖组件：
#   - YunJing (云镜/主机安全)  — 进程监控、入侵检测、漏洞扫描
#   - BaradAgent (云监控)      — CPU/内存/磁盘/网络指标上报
#   - Sgagent (安全组件网关)   — 安全组件管理器
#   - TATAgent (自动化助手)    — 远程命令执行
#   - Stargate (星号网关)      — 内部通信组件
#
# 用法：
#   curl -fsSL https://raw.githubusercontent.com/USER/tencent-cloud-cleaner/main/clean.sh | sudo bash
#   # 或
#   sudo bash clean.sh
#   # 仅检测不清理
#   sudo bash clean.sh --dry-run
#
# 原理：
#   1. 停止并杀掉所有腾讯 Agent 进程
#   2. 调用官方卸载脚本（如有）
#   3. 删除安装目录、配置、日志
#   4. 清理 cron/systemd 残留
#   5. 用 chattr +i 锁定目录和 cron 文件，阻止自动复活
#
# 注意：
#   - 需要 root 权限
#   - 清理后腾讯云控制台的"主机安全"等功能将不可用
#   - 不影响 VPS 正常运行和网络连通
# ============================================================================

set -euo pipefail

# --- 颜色 ---
RED='\033[0;31m'
GREEN='\033[0;32m'
YELLOW='\033[1;33m'
CYAN='\033[0;36m'
NC='\033[0m'

info()  { echo -e "${CYAN}[INFO]${NC} $*"; }
ok()    { echo -e "${GREEN}[OK]${NC} $*"; }
warn()  { echo -e "${YELLOW}[WARN]${NC} $*"; }
err()   { echo -e "${RED}[ERROR]${NC} $*"; }

DRY_RUN=false
[[ "${1:-}" == "--dry-run" ]] && DRY_RUN=true && warn "Dry-run 模式：仅检测，不执行清理"

# --- 权限检查 ---
if [[ $EUID -ne 0 ]]; then
    err "需要 root 权限，请使用 sudo 运行"
    exit 1
fi

echo ""
echo "=============================================="
echo "  腾讯云监控组件一键清理 v1.0"
echo "=============================================="
echo ""

# ============================================================================
# 定义所有已知腾讯 Agent
# ============================================================================

declare -A AGENTS=(
    [YunJing]="/usr/local/qcloud/YunJing"
    [BaradAgent]="/usr/local/qcloud/monitor/barad"
    [Sgagent]="/usr/local/qcloud/monitor/sgagent"
    [TATAgent]="/usr/local/qcloud/tat_agent"
    [Stargate]="/usr/local/qcloud/stargate"
)

PROCESS_PATTERNS=(
    "YDService" "YDLive" "YDEyes"
    "barad_agent" "sgagent" "tat_agent"
    "stargate" "ydeyesinst"
)

SYSTEMD_SERVICES=(
    "yunjing" "yd_service" "YDService" "YDLive"
    "barad_agent" "sgagent" "tat_agent"
    "stargate"
)

CRON_FILES=(
    "/etc/cron.d/yunjing"
    "/etc/cron.d/barad_agent"
    "/etc/cron.d/sgagent"
    "/etc/cron.d/tat_agent"
    "/etc/cron.d/stargate"
)

# ============================================================================
# 阶段 1：检测
# ============================================================================

info "阶段 1/5：检测已安装的腾讯组件..."
echo ""

FOUND_ANY=false

for name in "${!AGENTS[@]}"; do
    dir="${AGENTS[$name]}"
    if [[ -d "$dir" ]]; then
        FOUND_ANY=true
        warn "发现 $name → $dir"
        # 显示进程
        ps aux | grep -E "${name}|$(basename "$dir")" | grep -v grep | head -3 || true
    else
        ok "$name 未安装"
    fi
done

# 检查 /usr/local/qcloud 总目录
if [[ -d "/usr/local/qcloud" ]]; then
    warn "发现 /usr/local/qcloud 目录："
    ls -la /usr/local/qcloud/ 2>/dev/null || true
fi

# 检查出站连接
info "检查腾讯出站连接..."
TENCENT_CONNS=$(ss -tnp state established 2>/dev/null | grep -E "YDService|barad|sgagent|tat_agent" || true)
if [[ -n "$TENCENT_CONNS" ]]; then
    warn "发现腾讯 Agent 出站连接："
    echo "$TENCENT_CONNS"
else
    ok "无腾讯 Agent 出站连接"
fi

echo ""

if ! $FOUND_ANY && [[ ! -d "/usr/local/qcloud" ]]; then
    ok "未发现任何腾讯 Agent，服务器很干净！"
    exit 0
fi

if $DRY_RUN; then
    warn "Dry-run 完成，以上为检测结果。去掉 --dry-run 参数执行清理。"
    exit 0
fi

# ============================================================================
# 阶段 2：停止服务和进程
# ============================================================================

info "阶段 2/5：停止所有腾讯 Agent 服务和进程..."

# 尝试官方卸载
for name in "${!AGENTS[@]}"; do
    dir="${AGENTS[$name]}"
    for script in "$dir/agent_tool.sh" "$dir/uninstall.sh"; do
        if [[ -x "$script" ]]; then
            info "调用官方卸载：$script uninst"
            "$script" uninst 2>/dev/null || "$script" stop 2>/dev/null || true
        fi
    done
done

# 停止 systemd 服务
for svc in "${SYSTEMD_SERVICES[@]}"; do
    systemctl stop "$svc" 2>/dev/null || true
    systemctl disable "$svc" 2>/dev/null || true
done

# 逐个杀进程（避免 pkill -f 误杀 SSH）
for pattern in "${PROCESS_PATTERNS[@]}"; do
    pids=$(pgrep -x "$pattern" 2>/dev/null || true)
    if [[ -n "$pids" ]]; then
        info "杀掉 $pattern (PIDs: $pids)"
        echo "$pids" | xargs kill -9 2>/dev/null || true
    fi
done

# 等待进程退出
sleep 2

# 二次清理：用更宽泛的匹配（但精确到路径避免误杀）
for pid in $(ps -eo pid,cmd | grep "/usr/local/qcloud" | grep -v grep | awk '{print $1}'); do
    info "清理残留进程 PID=$pid"
    kill -9 "$pid" 2>/dev/null || true
done

ok "进程清理完成"

# ============================================================================
# 阶段 3：删除文件和目录
# ============================================================================

info "阶段 3/5：删除安装目录和临时文件..."

# 解锁（如有之前的 chattr +i）
chattr -i /usr/local/qcloud 2>/dev/null || true
chattr -R -i /usr/local/qcloud 2>/dev/null || true

# 删除主目录
rm -rf /usr/local/qcloud
ok "已删除 /usr/local/qcloud"

# 删除 /usr/local/sa（旧版安全 Agent）
if [[ -d "/usr/local/sa" ]]; then
    rm -rf /usr/local/sa
    ok "已删除 /usr/local/sa"
fi

# 清理 /tmp 中的安装包
rm -f /tmp/ydeyesinst* /tmp/yunjing* /tmp/sgagent* /tmp/barad* /tmp/tat_agent* 2>/dev/null || true
ok "已清理 /tmp 安装包"

# 清理 systemd 残留
rm -f /etc/systemd/system/yunjing* /lib/systemd/system/yunjing* 2>/dev/null || true
rm -f /etc/systemd/system/barad* /lib/systemd/system/barad* 2>/dev/null || true
rm -f /etc/systemd/system/sgagent* /lib/systemd/system/sgagent* 2>/dev/null || true
rm -f /etc/systemd/system/tat_agent* /lib/systemd/system/tat_agent* 2>/dev/null || true
systemctl daemon-reload 2>/dev/null || true
ok "已清理 systemd 残留"

# 清理 init.d 残留
rm -f /etc/init.d/yunjing* /etc/init.d/barad* /etc/init.d/sgagent* /etc/init.d/tat_agent* 2>/dev/null || true
ok "已清理 init.d 残留"

# ============================================================================
# 阶段 4：清理 cron 定时任务
# ============================================================================

info "阶段 4/5：清理定时任务..."

for cronfile in "${CRON_FILES[@]}"; do
    if [[ -f "$cronfile" ]]; then
        chattr -i "$cronfile" 2>/dev/null || true
        truncate -s 0 "$cronfile"
        ok "已清空 $cronfile"
    fi
done

# 清理用户 crontab 中的腾讯条目
if crontab -l 2>/dev/null | grep -qiE "qcloud|yunjing|barad|sgagent|tat_agent"; then
    crontab -l 2>/dev/null | grep -viE "qcloud|yunjing|barad|sgagent|tat_agent" | crontab - 2>/dev/null || true
    ok "已清理用户 crontab"
fi

ok "定时任务清理完成"

# ============================================================================
# 阶段 5：防复活加固
# ============================================================================

info "阶段 5/5：防复活加固（chattr +i 锁定）..."

# 创建不可变空目录占位，阻止 Agent 自动重装
mkdir -p /usr/local/qcloud
chattr +i /usr/local/qcloud
ok "已锁定 /usr/local/qcloud（不可变）"

# 锁定 cron 文件
for cronfile in "${CRON_FILES[@]}"; do
    if [[ -f "$cronfile" ]]; then
        chattr +i "$cronfile"
        ok "已锁定 $cronfile（不可变）"
    fi
done

# ============================================================================
# 最终验证
# ============================================================================

echo ""
echo "=============================================="
echo "  清理结果验证"
echo "=============================================="
echo ""

# 进程
REMAINING=$(ps aux | grep -E "/usr/local/qcloud|YDService|YDLive|barad_agent|sgagent|tat_agent" | grep -v grep || true)
if [[ -z "$REMAINING" ]]; then
    ok "进程：无残留"
else
    warn "仍有残留进程："
    echo "$REMAINING"
fi

# 目录
if [[ -d "/usr/local/qcloud" ]]; then
    CONTENTS=$(ls /usr/local/qcloud/ 2>/dev/null)
    if [[ -z "$CONTENTS" ]]; then
        ok "目录：/usr/local/qcloud 已锁定为空目录"
    else
        warn "目录：/usr/local/qcloud 仍有内容：$CONTENTS"
    fi
fi

# 出站连接
CONNS=$(ss -tnp state established 2>/dev/null | grep -E "YDService|barad|sgagent" || true)
if [[ -z "$CONNS" ]]; then
    ok "网络：无腾讯 Agent 出站连接"
else
    warn "网络：仍有出站连接"
    echo "$CONNS"
fi

# chattr 状态
info "不可变属性验证："
lsattr -d /usr/local/qcloud 2>/dev/null || true
for cronfile in "${CRON_FILES[@]}"; do
    [[ -f "$cronfile" ]] && lsattr "$cronfile" 2>/dev/null || true
done

echo ""
ok "清理完成！腾讯云 Agent 已移除，目录已锁定防复活。"
echo ""
info "如需恢复腾讯 Agent（不建议），执行："
echo "  chattr -i /usr/local/qcloud"
echo "  chattr -i /etc/cron.d/yunjing"
echo ""
