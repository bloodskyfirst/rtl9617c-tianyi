# RTL9617C 天邑光猫固件云编译

基于 [crysister/rtl9617c-immortalwrt](https://github.com/crysister/rtl9617c-immortalwrt)（`master` 分支）源码，用 GitHub Actions 云端编译 **ImmortalWrt（Linux 6.18）** 固件。**不存放源码**，每次从上游拉取；靠缓存工具链和 `dl` 加速。

## 支持的机型

| 机型 | Profile | 网口 | 说明 |
|------|---------|------|------|
| 天邑 TYFZA1 2.5G | `tianyi_tyfza1_2p5g` | 2.5G | 标准版 |
| 天邑 TYFZA1 4GE | `tianyi_tyfza1_4ge` | 4GE | 标准版 |
| 天邑 TYFZA1 2.5G ASIC | `tianyi_tyfza1_2p5g_asic` | 2.5G | ASIC 版 |
| 天邑 TYFZA1 4GE ASIC | `tianyi_tyfza1_4ge_asic` | 4GE | ASIC 版 |

> 这 4 个机型是 crysister 源码独有的（lyq1996 主仓库没有）。ASIC 版和标准版 DTS 不同，**固件不通用**，请勿刷错。

## 内置插件

- **RTL9617C 专属**：PON/ONU 管理、PE 协处理器看板、智能硬件流控 v2（含 VPN 硬件加速、流量镜像、防火墙）、Wi-Fi 6 WFO、FTTR
- **代理界面**：`luci-app-passwall` + `luci-app-openclash` 的 **LuCI 界面已内置**
- **DNS 分流（本 fork 新增）**：`mosdns` + `luci-app-mosdns` + `geo2txt`（[sbwml/luci-app-mosdns](https://github.com/sbwml/luci-app-mosdns) v5，独立 LuCI 分流界面，覆盖 feeds 自带旧版）；支持自定义 YAML 做可信上游/规则分流，默认不启用，刷机后在 LuCI 配置
- **内存压缩（本 fork 新增）**：`kmod-zram` + `zram-swap` + `earlyoom`（内核开启 `CONFIG_KERNEL_SWAP`）。首次开机由 `97-zram-mosdns-lowmem` 设 zram 为实际 `MemTotal` 的 1/4（上限 256MB）、`lzo` 算法、swap 优先级 100；并调小 mosdns 缓存与统计（`cache_size=4096`、关闭 dump/stats）降低常驻内存
- **DNS 注入检测守护进程运行期依赖**：`nftables-json`（`/usr/sbin/nft` 写带 timeout 的动态集合）、`ca-bundle`（可信 DoH 证书）；守护进程本体可从外部以 Go 单文件 procd 服务加入

> **与上游配置仓库的区别**：`luxinxin0378-create/rtl9617c-tianyi` 原版**未启用 zram / earlyoom**，其 `mosdns` 仅作为 `luci-app-ssr-plus` 的附属核心随代理一起编译；本 fork 在此基础上新增了独立的 mosdns v5 分流体系与 zram 内存压缩。

> **关于 zram 的常见误解**：zram 是把一部分物理 RAM 做成压缩 swap，**不会让开机的「可用内存」数字变大**，只在内存吃紧时把冷页压缩换出以缓解峰值压力、避免 OOM。512M 机型实测 `MemTotal≈462 MiB`，zram 自动设为 `115 MiB` 并正常挂载，`Swap used=0` 表示开机无压力、尚未触发换出；用 `/etc/init.d/zram status` 可查看实时压缩比。

> **注意**：为控制体积，PassWall / OpenClash 的**代理核心（xray、sing-box、clash 等）均未编译进固件**。刷机后需在插件里自行下载/上传核心，否则无法科学上网。这样做固件体积能小 20–40 MB。

## 怎么编译

1. 打开本仓库 **Actions** → 左侧选 **Build RTL9617C 天邑固件**。
2. 点 **Run workflow**：
   - `device`：选 `all` 一次编全部 4 款，或单独选一个机型（默认 `tyfza1-4ge`，见下方切换说明）；
   - `ignore_cache`：默认 `false`（用缓存加速），想强制全量重编选 `true`；
   - `upload_release`：默认 `true`，产物发到 Release。
3. 跑完后到 **Releases** 下载对应机型的固件，或在本次 Actions 页面底部下载 Artifacts。

**Release 版本规则**：每次编译生成一条**独立 Release**（tag 带时间戳，如 `rtl9617c-tianyi-tyfza1-2p5g-20261207-1745`）。最新那条标记为**正式版**（醒目、带 Latest 标记），之前的历史版本自动转为**预发布**保留（灰色标记，仍可下载用于回退）。认准没有 "Pre-release" 标签的那条就是最新固件。

### 默认构建机型（两阶段切换）

- `.github/workflows/build.yml` 顶部的 `env.DEFAULT_DEVICE` 决定 **push / 定时触发**时编哪些机型；手动 Run workflow 的 `device` 输入可临时覆盖它。
- **首次验证阶段**：`DEFAULT_DEVICE: tyfza1-4ge`，只编标准版 4GE，用来验证 mosdns / zram / 守护进程依赖无误。
- **验证通过后恢复 4 机型并行**：把 `DEFAULT_DEVICE` 改成 `all`（顺带把 `workflow_dispatch.inputs.device.default` 也改成 `all`，让页面默认值一致），提交到 `main` 即可。此后无需再改：每周定时任务会拉取上游 `master` 最新提交并 4 款机型 matrix 同时编译；修改 `configs/`、`scripts/` 推送到 `main` 同样会 4 款全编。

### 构建触发机制（含「跟随上游」的实现方式）

只有以下三种情况会启动构建：

1. **手动触发**：Actions → **Run workflow**，可通过 `device` 临时选择机型或 `all`。
2. **定时触发**：cron `0 18 * * 0`（UTC，即北京时间**每周一 02:00**），按 `DEFAULT_DEVICE` 编译。所谓「跟随上游更新」是由**本仓库的这个定时任务去 `git clone` 上游 `crysister/rtl9617c-immortalwrt` 的 `master` 最新提交**实现的，并不是上游推送事件触发下游。
3. **push 触发（带 paths 过滤）**：推送到 `main` 且改动命中以下路径才会触发：
   ```text
   configs/**
   scripts/**
   .github/workflows/build.yml
   ```

> **只改 `README.md` 或其他文档不会触发构建，也不影响自动依赖构建**：文档不参与任何编译步骤；`build_dir` 缓存键 `CFG_HASH` 也只哈希 `configs/common.config`、`configs/<profile>.config`、`configs/ucode/mac80211.uc`、`scripts/diy-part1.sh`、`scripts/diy-part2.sh`，不含文档文件，因此不会令缓存失效或改变包依赖。若希望上游一提交就立刻重编，可另行缩短 cron 间隔或加 `repository_dispatch`，但当前设计是每周定时全量跟随。

## 缓存机制（为什么这样更快）

- **工具链缓存**：`staging_dir/host*` 和 `staging_dir/tool*`，按「源码+分支+commit」做 key，首次编译后存缓存，后续命中直接跳过工具链（省 20–40 分钟）。
- **ccache**：缓存 C/C++ 编译中间产物。
- **dl 缓存**：缓存下载的源码包，避免重复下载。
- **matrix 并行**：4 个机型同时编，总时长接近单个机型。

命中缓存后单次编译约 10–20 分钟，首次全量约 1 小时。

## 目录结构

```
.github/workflows/build.yml   # 主编译流程（matrix 4 机型 + 缓存 + Release）
scripts/prepare-config.sh      # 拼接 .config，只保留一个机型 profile
scripts/defconfig.sh           # defconfig 并校验机型、mosdns v5 与 zram 配置
scripts/diy-part1.sh           # 拉取 passwall/openclash 界面与 mosdns v5（sbwml）
scripts/diy-part2.sh           # 时区/5G WiFi/版本标记 + zram 与 mosdns 低内存 uci-defaults
configs/common.config          # 通用配置
configs/<profile>.config       # 各机型配置
configs/ucode/mac80211.uc      # 无线生成器（SSID 按机型固化）
```

## 已固化修复（无开机脚本）

- **全部机型**：默认 Wi-Fi SSID 按机型命名（`TYFZA1-2.5G_2.4G`/`_5G`、`TYFZA1-4GE-ASIC_5G` 等），国家码 CN；编译期固化 `mac80211.uc` 实现，无开机脚本。
- 天邑未固化 `/etc/config/system`，`01_leds` 正常生成网口灯 trigger，无网口灯缺失问题。

## 刷机提醒

- 第三方固件有变砖风险，刷机前**务必备份原厂 mtd 分区**。
- 可配合 [rtl9617c-uboot](https://github.com/lyq1996/rtl9617c-uboot)（带 Web 恢复页）救砖——注意确认 U-Boot 是否支持你的具体机型。
- 确认好自己的硬件版本再刷，ASIC 版与标准版固件不通用。
