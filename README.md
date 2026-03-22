# Tencent Cloud Agent Cleaner

腾讯云 VPS 预装监控组件一键清理脚本。

## 为什么需要这个？

腾讯云（Tencent Cloud / Lighthouse）服务器默认预装多个监控 Agent：

| 组件 | 功能 | 风险 |
|------|------|------|
| **YunJing (云镜)** | 进程监控、入侵检测、漏洞扫描 | 上报进程列表、端口、文件变动 |
| **BaradAgent** | CPU/内存/磁盘/网络指标采集 | 持续上报系统性能数据 |
| **Sgagent** | 安全组件网关 | 管理和更新其他 Agent |
| **TATAgent** | 自动化助手 | **可远程执行命令** |
| **Stargate** | 内部通信组件 | Agent 间通信网关 |

这些组件：
- 持续与腾讯服务器保持长连接
- 占用 50-100MB+ 内存
- 有自愈机制（杀掉会自动复活）
- cron + @reboot + 进程内自动重装，三重复活

## 使用方法

### 一键执行（推荐）

```bash
curl -fsSL https://raw.githubusercontent.com/sb-baidu-886/tencent-cloud-cleaner/master/clean.sh | sudo bash
```

### 先检测再清理

```bash
# 仅检测，不执行任何清理
curl -fsSL https://raw.githubusercontent.com/sb-baidu-886/tencent-cloud-cleaner/master/clean.sh | sudo bash -s -- --dry-run

# 确认后执行清理
curl -fsSL https://raw.githubusercontent.com/sb-baidu-886/tencent-cloud-cleaner/master/clean.sh | sudo bash
```

### 手动执行

```bash
git clone https://github.com/sb-baidu-886/tencent-cloud-cleaner.git
cd tencent-cloud-cleaner
sudo bash clean.sh
```

## 工作原理

脚本分 5 个阶段：

1. **检测** — 扫描已安装的腾讯组件和出站连接
2. **停止** — 调用官方卸载脚本 + 停止 systemd 服务 + kill 进程
3. **删除** — 清理安装目录、临时文件、systemd/init.d 残留
4. **清理 cron** — 清空腾讯 cron 定时任务
5. **防复活** — 用 `chattr +i` 锁定目录和 cron 文件

### 关于防复活

腾讯 Agent（尤其是 YunJing）有极强的自愈能力：

- `@reboot` cron：开机自动重装
- `*/30` cron：每 30 分钟检查并重装
- 进程内自愈：被杀后从 `/tmp` 缓存自动解压重装

单纯 `kill + rm` 无法清除。本脚本使用 `chattr +i`（Linux 不可变文件属性）锁定安装目录，即使 root 也无法写入，从根本上阻止复活。

## 清理后影响

- 腾讯云控制台的「主机安全」「云监控」等面板将无数据
- VPS 本身运行、网络、SSH 完全不受影响
- 释放约 50-100MB 内存

## 恢复方法

如果需要恢复腾讯 Agent（不建议）：

```bash
# 解锁目录
sudo chattr -i /usr/local/qcloud
sudo chattr -i /etc/cron.d/yunjing
# 然后在腾讯云控制台重新安装 Agent
```

## 适用范围

- 腾讯云 CVM / Lighthouse 轻量服务器
- Ubuntu / Debian / CentOS / RHEL 系统
- 需要 root 权限

## 免责声明

本脚本仅清理腾讯云预装的监控组件。清理后，腾讯云控制台的安全防护和监控功能将不可用。请根据自身需求决定是否使用。

## License

MIT
