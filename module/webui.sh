#!/system/bin/sh
MODDIR=${0%/*}
. "$MODDIR/lib.sh"
. "$MODDIR/hosts-lib.sh"
. "$MODDIR/firewall.sh"
. "$MODDIR/privacy-targets.sh"
. "$MODDIR/data-mask.sh"

print_web_status() {
  local requested boot needed rules disabled=0 unknown=0 target current conflict=0 reason planned domains_count=0
  requested=$(hg_read_mode)
  boot=$(hg_boot_mode)
  hg_conflict && conflict=1
  planned="$requested"
  [ "$conflict" = "0" ] || planned=0
  needed=unknown
  case "$boot:$planned" in
    0:0|1:1) needed=0 ;;
    0:1|1:0) needed=1 ;;
  esac
  if awk -f "$MODDIR/check-hosts.awk" "$MODDIR/domains.list" /system/etc/hosts >/dev/null 2>&1; then rules=1; else rules=0; fi
  if [ -r "$MODDIR/domains.list" ]; then
    domains_count=$(awk 'NF && $0 !~ /^#/ { n++ } END { print n+0 }' "$MODDIR/domains.list" 2>/dev/null)
  fi
  if load_dump; then
    while IFS= read -r target; do
      [ -n "$target" ] || continue
      current=$(component_state "$target")
      [ "$current" != "disabled" ] || disabled=$((disabled + 1))
      case "$current" in unknown|"") unknown=$((unknown + 1)) ;; esac
    done < "$MODDIR/components.list"
  else
    unknown=5
  fi
  reason=$(cat "$STATE_DIR/hosts.reason" 2>/dev/null)
  case "$reason" in auto-conflict|invalid-config|user) ;; *) reason=none ;; esac
  fw_status_summary
  echo "version=$MOD_VERSION"
  echo "hosts_requested=$requested"
  echo "hosts_boot_mode=$boot"
  echo "reboot_required=$needed"
  echo "hosts_rules_ok=$rules"
  echo "domains_count=${domains_count:-0}"
  echo "components_disabled=$disabled"
  echo "components_unknown=$unknown"
  echo "hosts_conflicts=$conflict"
  echo "hosts_reason=$reason"
  echo "fw_state=$FW_SUMMARY_STATE"
  echo "fw_count=$FW_SUMMARY_COUNT"
  echo "fw_uids=$FW_SUMMARY_UIDS"
  pt_web_status
}

[ "$(id -u)" = "0" ] || { echo "需要 root 权限" >&2; exit 1; }
case "$1" in
  status) print_web_status ;;
  domains)
    [ -r "$MODDIR/domains.list" ] || { echo "无法读取 domains.list" >&2; exit 1; }
    awk 'NF && $0 !~ /^#/ { sub(/\r$/, ""); print }' "$MODDIR/domains.list"
    ;;
  logs)
    if [ -s "$STATE_DIR/events.log" ]; then
      cat "$STATE_DIR/events.log"
    else
      echo "暂无事件日志（仅在状态变更或发生异常时记录）。"
    fi
    ;;
  reapply)
    init_state || exit 1
    (acquire_lock && { dm_discover_paths; release_lock; }) || :
    (apply_components) || :
    (pt_apply_targets) || :
    (fw_apply) || :
    print_web_status
    ;;
  detail) sh "$MODDIR/status.sh"; exit 0 ;;
  scan) [ "$#" -eq 1 ] || exit 1; sh "$MODDIR/scan.sh" ;;
  set-hosts)
    [ "$#" -eq 2 ] || { echo "参数数量错误" >&2; exit 1; }
    case "$2" in 0|1) ;; *) echo "只允许 0 或 1" >&2; exit 1 ;; esac
    init_state || exit 1
    acquire_lock || { echo "其他模块操作正在执行，请稍后重试。" >&2; exit 1; }
    trap release_lock EXIT
    trap 'release_lock; exit 1' INT TERM
    hg_set_mode "$2" || exit 1
    release_lock
    print_web_status
    ;;
  reboot)
    log_event "USER requested reboot from WebUI"
    svc power reboot >/dev/null 2>&1 || reboot >/dev/null 2>&1
    ;;
  *) echo "用法：webui.sh status | domains | logs | reapply | detail | scan | set-hosts 0/1 | reboot" >&2; exit 1 ;;
esac
