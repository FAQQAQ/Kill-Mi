#!/system/bin/sh
MODDIR=${0%/*}
. "$MODDIR/lib.sh"
. "$MODDIR/hosts-lib.sh"
. "$MODDIR/firewall.sh"
. "$MODDIR/privacy-targets.sh"
echo "=== Kill Mi $MOD_VERSION ==="
echo "范围：五目标包原生遮蔽 + 漏网自动补位 + 全五包冻结兜底；手机管家 5 组件禁用；hosts 屏蔽；独立 UID 防火墙。"
echo
[ -f "$MODDIR/disable" ] && echo "WARN: 模块已停用。"
[ -f "$MODDIR/remove" ] && echo "WARN: 模块已标记移除，重启后执行恢复。"
sh "$MODDIR/mask-status.sh"
echo
pt_detail
echo
echo "--- 独立 UID 防火墙后备拦截 ---"
fw_status_summary
case "$FW_SUMMARY_STATE" in
  active) echo "OK: 正在拦截 $FW_SUMMARY_COUNT 个独占 UID（$FW_SUMMARY_UIDS）" ;;
  idle) echo "OK: 空闲（目标包未出现或已遮蔽，无需建立规则）" ;;
  *) echo "WARN: iptables 不可用" ;;
esac
echo
echo "--- 手机管家五组件状态 ---"
if load_dump; then
  count=0
  uncertain=0
  first_unknown=""
  while IFS= read -r target; do
    [ -n "$target" ] || continue
    current=$(component_state "$target")
    [ "$current" = "disabled" ] && count=$((count + 1))
    if [ "$current" = "unknown" ]; then
      uncertain=$((uncertain + 1))
      [ -n "$first_unknown" ] || first_unknown="$target"
    fi
    printf '%s : %s\n' "$current" "${target#*/}"
  done < "$MODDIR/components.list"
  if [ "$uncertain" = "5" ]; then
    echo "WARN: 已禁用状态未知"
  elif [ "$uncertain" -gt 0 ]; then
    printf 'WARN: 已确认禁用：%s；未知：%s\n' "$count" "$uncertain"
  else
    echo "OK: 已禁用 $count/5"
  fi
  if [ -n "$first_unknown" ]; then
    printf '解析：'
    component_diagnostic "$first_unknown"
  fi
else
  echo "FAIL: 组件读取失败：$DUMP_ERROR"
fi
echo
echo "--- hosts 开关与冲突 ---"
requested=$(hg_read_mode)
boot=$(hg_boot_mode)
echo "下次启动设置：${requested}；本次启动记录：${boot}（1=开，0=关，unknown=未知）"
sh "$MODDIR/hosts-conflicts.sh"
echo
echo "--- 当前进程所见 hosts ---"
hosts_result=0
if [ "$requested" = "1" ]; then
  awk -f "$MODDIR/check-hosts.awk" "$MODDIR/domains.list" /system/etc/hosts
  hosts_result=$?
else
  echo "本模块 hosts 已设为关闭或状态未知，请在 WebUI 复制域名交给自己的屏蔽软件。"
fi
[ -f "$STATE_DIR/uninstall.pending" ] && echo "WARN: 卸载恢复仍待完成。"
exit "$hosts_result"
