#!/system/bin/sh
[ "$BOOTMODE" = "true" ] || abort "请在已启动的安卓系统中，通过 Magisk / KernelSU / APatch 安装。"
if [ "${KSU:-}" = "true" ]; then
  ROOT_FRAMEWORK=KernelSU
elif [ "${APATCH:-}" = "true" ]; then
  ROOT_FRAMEWORK=APatch
elif [ -n "${MAGISK_VER_CODE:-}" ]; then
  ROOT_FRAMEWORK=Magisk
else
  abort "需要 Magisk、KernelSU 或 APatch。"
fi

# Standard REPLACE list handled natively by Magisk / KernelSU / APatch installers.
REPLACE="
/system/priv-app/com.mobiletools.systemhelper
/system/product/app/MIUIGuardProvider
/system/product/app/MiTrustService
/system/product/app/AnalyticsCore
/system/product/priv-app/AutoRegistration
"

exec 2>&1
if [ -r "$MODPATH/install-diagnostics.sh" ]; then
  . "$MODPATH/install-diagnostics.sh"
else
  KI_INSTALL_ACTIVE=0
  ki_stage() { ui_print "[安装步骤] $1"; }
  ki_issue() { ui_print "[安装错误] $1；命令/检查：$2；退出码：$3；原因：$4"; }
  ki_run() { shift; "$@"; }
  ki_source() { . "$1"; }
fi

ui_print "========================================"
ui_print "       Kill Mi  v1.1.0"
ui_print "========================================"
ui_print "运行环境：$ROOT_FRAMEWORK"
ui_print "本模块将执行："
ui_print "1. 遮蔽 SystemHelper、MiTrustService、GuardProvider、统计分析与运营商服务。"
ui_print "   - 标准预装目录优先走框架原生 REPLACE / OverlayFS；"
ui_print "   - 自动探测真实 APK 路径（含 mi_ext、pangu、/data/app 更新副本），仅对漏网目录补挂遮蔽。"
ui_print "2. 禁用手机管家内五个指定 XSOF / 反诈组件；上述五包若遮蔽未成功，自动降级为冻结兜底。"
ui_print "3. SystemHelper、GuardProvider 重新出现且 UID 独占时，自动拦截其 IPv4/IPv6 出站。"
ui_print "4. hosts 开启时屏蔽 domains.list 中的精确域名（WebUI 可开关，冲突时自动关闭）。"
ui_print "----------------------------------------"
ui_print "【重要影响说明】"
ui_print "屏蔽域名可能影响：地震预警/志愿者、报警快速定位、ADB 安装验证、运营商注册与云查杀。"
ui_print "WebUI 可单独关闭 hosts（重启生效），不会撤销目录遮蔽、组件禁用与 UID 拦截。"
ui_print "----------------------------------------"
ui_print "60 秒内短按音量加继续安装；按音量减或无操作取消。"
ki_stage "等待音量键确认"
ki_source "$MODPATH/install-confirm.sh" || abort "无法加载音量键确认脚本。"
confirm_volume_install || abort "未获得音量加确认，安装已取消。"
ui_print "----------------------------------------"

ki_stage "设置模块文件权限与 OverlayFS 属性"
set_perm_recursive "$MODPATH" 0 0 0755 0644
ki_perm_rc=$?
[ "$ki_perm_rc" -eq 0 ] || ki_issue "设置模块目录与文件权限" "set_perm_recursive $MODPATH 0 0 0755 0644" "$ki_perm_rc" "框架权限函数失败。"
for script in firewall.sh post-fs-data.sh post-mount.sh service.sh action.sh status.sh uninstall.sh recover.sh mask-status.sh hosts-conflicts.sh webui.sh scan.sh privacy-targets.sh data-mask.sh package-state.sh; do
  [ -f "$MODPATH/$script" ] || continue
  set_perm "$MODPATH/$script" 0 0 0755
  ki_perm_rc=$?
  [ "$ki_perm_rc" -eq 0 ] || ki_issue "设置可执行脚本权限" "set_perm $MODPATH/$script 0 0 0755" "$ki_perm_rc" "框架权限函数失败。"
done

# Best-effort OverlayFS opaque xattr for KSU / APatch metamodules
for rel in system/priv-app/com.mobiletools.systemhelper \
    system/product/app/MIUIGuardProvider \
    system/product/app/MiTrustService \
    system/product/app/AnalyticsCore \
    system/product/priv-app/AutoRegistration; do
  if [ -d "$MODPATH/$rel" ]; then
    if command -v setfattr >/dev/null 2>&1; then
      setfattr -n trusted.overlay.opaque -v y "$MODPATH/$rel" 2>/dev/null || :
    fi
  fi
done

MODDIR="$MODPATH"
ki_stage "加载安装依赖"
[ -r "$MODPATH/runtime.sh" ] || abort "无法加载运行依赖。"
ki_source "$MODPATH/lib.sh" || abort "无法加载模块公共函数。"
ki_source "$MODPATH/hosts-lib.sh" || abort "无法加载 hosts 函数。"
ki_source "$MODPATH/package-state.sh" || abort "无法加载包状态函数。"
ki_source "$MODPATH/data-mask.sh" || abort "无法加载路径遮蔽函数。"
ui_print "Shell：${RT_SHELL}；awk：${RT_AWK:-不可用}；BusyBox：${RT_BB:-使用系统工具}"

ki_stage "初始化原状态与偏好保存目录"
init_state || abort "原状态与偏好目录初始化失败。"
ki_stage "获取模块操作锁"
acquire_lock || abort "无法获取模块操作锁。"

ki_stage "读取并保存目标包原状态"
ps_save_baselines || ui_print "部分包原状态未能读取；其余安装步骤继续。"

ki_stage "探测目标包真实安装路径（首次重启即生效）"
dm_discover_paths || ui_print "部分路径探测未完成；开机后将继续自动探测。"

resume_uninstall=0
[ ! -f "$STATE_DIR/uninstall.pending" ] || resume_uninstall=1

ki_stage "检查 hosts 开关、冲突与文件准备"
if ! hg_prepare_from_mode; then
  release_lock
  abort "hosts 文件准备失败，已停止安装。"
fi
if [ "$resume_uninstall" = "1" ]; then
  if ! rt_install_write "保存重新安装的 hosts 设置" "$MODPATH/reinstall.hosts-mode" "$HG_EFFECTIVE"; then
    release_lock
    abort "无法保存 hosts 设置。"
  fi
  ui_print "重新安装已准备，重启后生效；无需先恢复组件。"
fi

ki_stage "释放模块操作锁"
release_lock

if [ "$HG_EFFECTIVE" = "0" ]; then
  ui_print "本模块 hosts 当前设置为关闭，目录遮蔽和组件禁用仍保留。"
  [ "$(cat "$STATE_DIR/hosts.reason" 2>/dev/null)" != "auto-conflict" ] ||
    ui_print "原因：检测到其他 hosts 模块，已自动关闭并保存。"
else
  ui_print "本模块 hosts 当前设置为开启。"
fi
if [ -d /data/adb/modules/miui_three_apps_mask ] &&
   [ ! -f /data/adb/modules/miui_three_apps_mask/remove ]; then
  ui_print "提醒：检测到旧的三目录遮蔽模块，请勿重复启用。"
fi
ui_print "撤销本模块的遮蔽和冻结，请在管理器中移除后重启。"
ui_print "安装完成，请重启手机。"
ui_print "========================================"
