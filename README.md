# xiansu · S-UI 服务器限速管理脚本

Linux 内核级（tc / HTB）端口限速工具，中文交互菜单，专为 S-UI 等代理面板服务器设计。
限速规则完全由内核调度，不依赖面板版本，改完立即生效，重启后自动恢复。

## 一键安装（记住这一条就够了）

在服务器上以 root 执行：

```bash
bash <(curl -fsSL https://codeload.github.com/tools-lfre/xiansu/tar.gz/refs/heads/main | tar -xzO --wildcards '*/xiansu-install.sh')
```

装完在终端输入 `xiansu` 即可进入中文菜单。仓库是**公开的**，整条链路完全匿名，无需 token。

> **为什么用这条（重要）**：入口直接从 GitHub `codeload` 源站拉取 tarball 并执行其中的安装脚本——**源站直出、没有 CDN 缓存**。
> 之前用的 `jsdelivr@main` / `raw@main` 曾把脚本缓存成旧版，导致反复装到旧脚本；tarball 入口从根上避免了这个问题。
> 安装脚本内部同样优先用 tarball 下载主脚本，并用仓库自带的 `SHA256SUMS` 校验哈希，三级下载兜底。
>
> 若服务器 `tar` 不支持 `--wildcards`（极少见），用这条等价命令：
> ```bash
> curl -fsSL https://codeload.github.com/tools-lfre/xiansu/tar.gz/refs/heads/main -o /tmp/x.tar.gz && \
> tar -xzOf /tmp/x.tar.gz xiansu-main/xiansu-install.sh | bash
> ```
>
> 安装脚本会自动完成：检查依赖 → 下载主脚本 → 校验内容 → 安装到 `/usr/local/bin/xiansu`
> → 必要时把 `/usr/local/bin` 写入 PATH → 直接进入菜单。开机自恢复服务在首次设置限速时自动安装。

### 更新 / 重装

升级到最新版或重装，只需**再执行一次上面那条一键命令**。脚本会先备份旧版到
`/usr/local/bin/xiansu.bak.时间戳`，配置目录 `/etc/xiansu` 不受影响。

若你只想要主脚本（不走向导）：

```bash
cd /tmp && rm -rf xiansu-main xiansu.tar.gz && \
curl -fsSL https://codeload.github.com/tools-lfre/xiansu/tar.gz/refs/heads/main -o xiansu.tar.gz && \
tar -xzf xiansu.tar.gz && \
install -m 755 xiansu-main/xiansu /usr/local/bin/xiansu && \
hash -r && echo "已更新: $(wc -l < /usr/local/bin/xiansu) 行"
```

## 卸载

```bash
xiansu clear                      # 先取消限速并恢复原有网络策略
systemctl disable --now xiansu-limit.service 2>/dev/null  # 关闭开机自恢复
rm -f /usr/local/bin/xiansu /etc/systemd/system/xiansu-limit.service
rm -rf /etc/xiansu                # 删除配置与备份
```

## 常用命令

| 命令 | 说明 |
|------|------|
| `xiansu` | 进入中文交互菜单（设置 / 查看 / 取消 / 开机自启开关） |
| `xiansu status` | 查看当前限速状态（内核生效摘要） |
| `xiansu test` | 环境自检 + 预览将要下发的 tc 规则（只读，不改网卡） |
| `xiansu raw` | 查看内核里完整的 tc 原始输出（排障用） |
| `xiansu dry-run` | 预览规则但不实际生效 |
| `xiansu apply` | 按已保存配置静默应用（systemd 开机调用） |
| `xiansu clear` | 取消限速并恢复原有 qdisc 策略 |
| `xiansu version` | 显示版本号 |

## 功能特性

### 限速模式

| 模式 | 说明 |
|------|------|
| 全部端口（默认） | 所有流量统一限速，含 SSH 与面板 |
| 端口段 | 例 `9000-9999`，每个端口独立限速 |
| 指定端口 | 例 `443,8443`，可混写 `80,1000-1005` |

### 双向限速

- **下行**（服务器 → 客户端）：HTB 整形，排队不丢包
- **上行**（客户端 → 服务器）：默认 IFB 整形（排队不丢包），可切 police 模式（丢包式）

### 关键设计

- **每个端口独立配额**：选端口段时，每个端口各自分到一份限速值，不是共享总额度
- **SSH 保底通道**：端口段模式下自动为 SSH（22）建立最高优先级通道，限速不会把 SSH 挤掉
- **BBR 兼容**：每个限速类下挂 `fq` 子队列，保证 BBR 的 pacing 正常工作
- **显式 burst**：HTB 令牌桶容量显式指定（速率的 100ms，下限 64KB）。内核自动算出的值往往只有 1 个 MTU，会导致实测吞吐掉到标称值的 60~70%
- **原有策略备份**：应用限速前用 `tc -f` 导出原有 qdisc/class/filter，取消限速时原样还原，不丢用户原有配置
- **下发后校验 + 自动回滚**：规则不兼容时自动清理并恢复原状，不会留下半成品规则
- **失败自动降级**：内核缺 `ifb` 模块时自动切回 police 模式并明确提示；配置记录实际生效的模式，状态显示不会与内核实际行为不符

## 注意事项

### 实测值约为标称值的 86%

内核限速存在固定开销，实测速率约为设置值的 **86%**。想让实测达到 25 Mbps，建议设置 **29 Mbps**。

### IFB 模式会改变入方向接口

IFB 模式下，入方向流量以 `ifb0` 进入系统。**防火墙中带 `-i eth0` 的放行规则会失效，可能导致 SSH 断开。**

安装前先确认：

```bash
iptables -S INPUT | head -20
ufw status verbose 2>/dev/null | head -10
```

输出里**没有 `-i eth0`** 才能放心使用 IFB（默认）；有的话请在菜单里选 `[1]` police 模式。

### 「全部端口」模式会限制面板与 SSH

选「全部端口」时 SSH 和 S-UI 面板流量也会被限速（面板会变慢但不断开）。
如果只想限制代理业务端口，请用「端口段」或「指定端口」模式。

### 端口数上限

端口段模式单次最多解析 **2000** 个端口（HTB classid 上限 65535，留了保守余量）。

## 工作原理

```
下行（eth0 出口）
  HTB 根类 1:1  ← 链路上限
    ├── 1:998  SSH 保底类   prio 0  最高优先级
    ├── 1:999  其它流量类   prio 1  代理回源 / ACK
    └── 1:1000+ 端口类      prio 2  受控端口，超速排队
         └── fq  子队列（BBR pacing）

上行（ingress）
  IFB 模式：mirred redirect → ifb0 → 同样的 HTB 树
  police 模式：ingress filter + action police（超速丢包）
```

HTB 的 `prio` 数值越小越优先调度；`rate` 是保底速率，`ceil` 是上限速率；
父类 `rate` 必须 ≥ 所有子类 `rate` 之和，否则子类保底会降级为按比例共享，单端口拿不到满额。

## 文件位置

| 路径 | 说明 |
|------|------|
| `/usr/local/bin/xiansu` | 主脚本 |
| `/etc/xiansu/config` | 当前配置 |
| `/var/log/xiansu.log` | 运行日志 |
| `/etc/xiansu/backup/` | 原有 qdisc 策略备份 |
| `/etc/systemd/system/xiansu-limit.service` | 开机自恢复服务 |

## 故障排查

```bash
xiansu test     # 环境自检：tc 版本、网卡、链路速率、将下发的规则
xiansu raw      # 内核里生效的完整 tc 规则
xiansu status   # 配置 + 内核生效摘要
journalctl -u xiansu-limit.service -n 50   # 服务日志
cat /tmp/xiansu-apply.log                  # 最近一次规则下发日志
```

## 相关项目

- [tools-lfre/s-ui](https://github.com/tools-lfre/s-ui) —— S-UI 自托管安装脚本
