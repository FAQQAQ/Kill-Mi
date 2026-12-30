<div align="center">

# Kill Mi

**针对小米 HyperOS / MIUI 的 XSOF、反诈组件与部分系统遥测屏蔽模块**

[![Release](https://img.shields.io/github/v/release/FAQQAQ/Kill-Mi?style=flat-square&label=Release)](https://github.com/FAQQAQ/Kill-Mi/releases)
[![Stars](https://img.shields.io/github/stars/FAQQAQ/Kill-Mi?style=flat-square&label=Stars)](https://github.com/FAQQAQ/Kill-Mi/stargazers)
[![Downloads](https://img.shields.io/github/downloads/FAQQAQ/Kill-Mi/total?style=flat-square&label=Downloads)](https://github.com/FAQQAQ/Kill-Mi/releases)
[![License](https://img.shields.io/github/license/FAQQAQ/Kill-Mi?style=flat-square)](LICENSE)
![Root](https://img.shields.io/badge/Root-Magisk%20%7C%20KernelSU%20%7C%20APatch-4c1?style=flat-square)

[功能特性](#核心功能) · [安装与兼容](#安装与兼容性) · [WebUI](#webui-与诊断) · [影响说明](#影响与注意事项) · [更新日志](CHANGELOG.md)

</div>

---

## 核心功能

Kill Mi 采用「**目录遮蔽为主、冻结与防火墙兜底、域名屏蔽可选**」的多层防护策略，卸载模块重启后自动还原系统原状态：

| 防护层 | 作用对象 | 实现方式 |
| --- | --- | --- |
| **目录遮蔽** | 5 个目标系统应用 | 优先走框架/元模块原生 `REPLACE` / OverlayFS；启动时按动态探测路径（含 `/product/pangu`、`/mi_ext`、`/data/app` 更新副本）对漏网目录自动补挂中性 `tmpfs` |
| **冻结兜底** | 全部 5 个目标应用 | 若某个包未能被目录遮蔽，后台自动降级执行 `pm disable-user` 冻结，卸载模块时按备份恢复原状态 |
| **组件禁用** | 手机管家 5 个指定组件 | 禁用 `com.miui.securitycenter` 内与 XSOF / 反诈相关的服务、Provider 与广播接收器 |
| **UID 防火墙** | SystemHelper、GuardProvider | 目标包重新出现且拥有独占普通应用 UID 时，自动建立 IPv4 / IPv6 出站拦截规则 |
| **精确 hosts** | 21 个遥测/反诈/云控域名 | 仅屏蔽精确域名（`0.0.0.0` / `::`）；检测到其他 hosts 模块时自动关闭以免冲突，可在 WebUI 随时开关或一键导出域名 |

<details>
<summary>查看完整处理清单（5 个目标应用 / 5 个手机管家组件 / 21 个屏蔽域名）</summary>

**1. 遮蔽目标包（5 个）**
- `com.miui.guardprovider`（系统安全组件）
- `com.mobiletools.systemhelper`（SystemHelper，自动排除高通同名包 `com.qualcomm.qti.services.systemhelper`）
- `com.xiaomi.trustservice`（MiTrustService）
- `com.miui.analytics`（统计分析）
- `com.xiaomi.registration`（运营商服务）

**2. 手机管家禁用组件（5 个）**
- `com.miui.securitycenter/com.xiaomi.security.xsof.frauddetection.service.MiFraudDetectionService`
- `com.miui.securitycenter/com.xiaomi.security.xsof.MiSafetyDetectService`
- `com.miui.securitycenter/com.xiaomi.security.xsof.frauddetection.provider.FraudDetectionProvider`
- `com.miui.securitycenter/com.xiaomi.security.xsof.XSOFProvider`
- `com.miui.securitycenter/com.miui.antifraud.AntiFraudReceiver`

**3. 默认 hosts 屏蔽域名（21 个，详见 [`module/domains.list`](module/domains.list)）**
- `flash.sec.miui.com` / `api.sec.miui.com` / `srv.sec.miui.com` / `data.sec.miui.com` / `framework.sec.miui.com`
- `virus-engine.sec.miui.com` / `fraud-detection.engine.miui.com` / `detection-aigc.engine.miui.com`
- `tracking.miui.com` / `om.tracking.miui.com` / `tracking.india.miui.com` / `tracking.rus.miui.com` / `tracking.eu.miui.com` / `tracking.intl.miui.com` / `pn-tracking-bak.onetrack.mi.com`
- `api.ad.xiaomi.com` / `dm.wo.com.cn` / `eps.caict.ac.cn` / `gateway-papa.cloud.weizhi.com` / `zzhc.vnet.cn` / `typdm.tydevice.com`

</details>

---

## 安装与兼容性

### 支持环境

| Root 管理器 | 标准目录与 `hosts` | 补位挂载与隐藏联动 |
| --- | --- | --- |
| **KernelSU / KernelSU-Next / SukiSU**（装有元模块） | 推荐配合 Hybrid Mount / meta-overlayfs / Magic Mount 等元模块原生处理 | 补位 `tmpfs` 自动登记 `ksud kernel umount add -f 2`，并通过 `/data/adb/` 中转 `tmpfs+bind` 兼容内置 SUSFS v2.x LKM |
| **KernelSU / KernelSU-Next / SukiSU**（无元模块） | 核心 5 包遮蔽与 5 组件禁用自动走补位生效；`hosts` 需交由第三方软件或元模块处理 | 同上，自动联动内核 `try_umount`（需保持 `kernel_umount` 开启） |
| **Magisk** | 使用自带 Magic Mount 原生处理 | 额外路径补挂中性 `tmpfs` 并保留原 SELinux 上下文，隐藏效果视所用隐藏方案而定 |
| **APatch** | 由 APatch 挂载机制处理 | 支持传统 `ksu_susfs` 联动（若已安装且内核支持 `add_sus_mount`） |

> [!NOTE]
> 关于 SUSFS 联动：若检测到支持 `add_sus_mount` 的独立 `ksu_susfs`（如 SUSFS v1.5.x）会自动调用；对于 KernelSU-Next 内置 SUSFS v2.x 等已废弃 `add_sus_mount` 的环境，模块不依赖该废弃接口，改为通过 KernelSU 内核 `try_umount` 与 `/data/adb/` 中转 `tmpfs+bind` 兼容，并在诊断中明确区分各项状态。

### 安装与卸载

1. 前往 [Releases](https://github.com/FAQQAQ/Kill-Mi/releases) 下载最新压缩包。
2. 在 Magisk / KernelSU / APatch 管理器中刷入；安装界面 **60 秒内短按音量 + 确认**（音量 - 或超时取消）。
3. 重启设备生效。
4. **卸载**：直接在管理器中移除模块并重启，模块会在开机后自动恢复被禁用的组件、目标包原状态，并清理防火墙规则与缓存。

> [!TIP]
> 若已安装去广告或其他修改 `/system/etc/hosts` 的模块，Kill Mi 会自动关闭自身的 hosts 屏蔽避免冲突；你可以在 WebUI 中一键复制域名列表导入 AdGuard / Clash / AdAway。

---

## WebUI 与诊断

在 KernelSU / APatch / MMRL / WebUI-X 中打开本模块 WebUI，可直接查看与操作：
- **实时防护总览**：5 个目标包独立状态（已遮蔽 / 已冻结兜底 / 未生效）、手机管家组件计数、UID 防火墙与 hosts 状态。
- **一键操作**：hosts 开关、立即重跑防护、事件日志（上限 200 行，仅记录变更与异常）、详细状态与深度扫描。
- **域名一键导出**：支持 **纯域名**、**hosts**、**AdGuard (`||domain^`)** 三种格式复制。
- **元挂载诊断**：遇到挂载冲突或隐藏排查时，可在 root shell 运行 `sh /data/adb/modules/xsof_guard_local/mount-diagnose.sh` 获取完整只读诊断报告。

---

## 影响与注意事项

> [!WARNING]
> 屏蔽上述组件与域名会影响部分系统内置功能，请确认后再安装：
> - **可能不可用或受影响**：地震预警、地震监测志愿者、报警快速定位、系统反诈拦截、ADB 安装验证、运营商设备注册、系统云查杀与部分云端规则更新。
> - **部分域名被多项业务共用**：按整域名屏蔽会连带影响共用该域名的功能。在 WebUI 关闭 hosts 并重启即可撤销域名层屏蔽，其余防护仍保留。
> - **更新副本清理**：遮蔽 `/data/app` 中的更新副本后，系统可能会清理对应目标应用的更新与数据。

---

## 开发与打包

模块源码位于 [`module/`](module/) 目录，自行打包只需进入该目录压缩内部全部内容（确保 `module.prop` 与 `META-INF/` 位于压缩包根目录）：

```sh
cd module && zip -r ../Kill-Mi.zip . -x '*.DS_Store' '__MACOSX/*'
```

## 贡献者

欢迎通过 Issue / Pull Request 反馈问题、协助实机测试或提交改进，后续参与贡献的朋友将列于此处。

## 相关资料与许可

- **逆向分析资料**：[HyperOS4-XSOF-Analysis](https://github.com/FAQQAQ/HyperOS4-XSOF-Analysis)
- **作者**：GitHub [@FAQQAQ](https://github.com/FAQQAQ)
- **鸣谢**：安装脚本模板沿用 [Magisk `module_installer.sh`](https://github.com/topjohnwu/Magisk/blob/master/scripts/module_installer.sh)（[GPL-3.0](https://github.com/FAQQAQ/Kill-Mi/blob/main/LICENSE)）；本模块由 GPT-6.3 Astra 与 Antigravity 辅助制作。

---

<p align="center">如果这个模块对你有帮助，欢迎顺手点个 ⭐ Star 支持一下！</p>
