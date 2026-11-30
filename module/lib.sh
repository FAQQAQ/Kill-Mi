#!/system/bin/sh
# Sourced by module scripts and the self-contained uninstall recovery copy.
STATE_DIR=/data/adb/xsof_guard_local
MODULE_DIR=/data/adb/modules/xsof_guard_local
MOD_VERSION=v1.1.0
LOCKED=0

. "$MODDIR/runtime.sh"
rt_setup

init_state() {
  umask 077
  rt_install_exec "创建模块状态目录" rt_ensure_dir "$STATE_DIR" || return 1
  rt_install_exec "创建原状态保存目录" rt_ensure_dir "$STATE_DIR/original" || return 1
  rt_install_exec "创建恢复脚本目录" rt_ensure_dir "$STATE_DIR/recovery" || return 1
  rt_install_exec "设置保存目录权限（0700）" chmod 0700 "$STATE_DIR" "$STATE_DIR/original" "$STATE_DIR/recovery" || return 1
  rm -f "$STATE_DIR/events.previous.log" "$STATE_DIR/recovery-output.log" "$STATE_DIR/firewall.last" 2>/dev/null || :
}

# Bounded event log: only called on actual state changes or errors (never on no-op polls).
log_event() {
  local msg="$1" log_file="$STATE_DIR/events.log" ts count
  [ -n "$msg" ] && [ -d "$STATE_DIR" ] || return 0
  ts=$(date '+%m-%d %H:%M:%S' 2>/dev/null)
  printf '[%s] %s\n' "${ts:-boot}" "$msg" >> "$log_file" 2>/dev/null || return 0
  chmod 0600 "$log_file" 2>/dev/null || :
  count=$(wc -l < "$log_file" 2>/dev/null | tr -d '[:space:]')
  case "$count" in
    ''|*[!0-9]*) return 0 ;;
  esac
  if [ "$count" -gt 240 ]; then
    tail -n 200 "$log_file" > "$log_file.tmp.$$" 2>/dev/null &&
      chmod 0600 "$log_file.tmp.$$" 2>/dev/null &&
      mv -f "$log_file.tmp.$$" "$log_file" 2>/dev/null || rm -f "$log_file.tmp.$$" 2>/dev/null
  fi
}

release_lock() {
  if [ "$LOCKED" = "1" ]; then
    rt_install_exec "清理模块操作锁记录" rm -f "$STATE_DIR/lock/pid" "$STATE_DIR/lock/boot"
    rt_install_exec "删除模块操作锁目录" rmdir "$STATE_DIR/lock" 2>/dev/null
    LOCKED=0
  fi
}

acquire_lock() {
  local tries=0 owner saved_boot this_boot lock_error lock_rc=0
  this_boot=$(cat /proc/sys/kernel/random/boot_id 2>/dev/null)
  while :; do
    if lock_error=$(mkdir "$STATE_DIR/lock" 2>&1); then break
    else lock_rc=$?; fi
    owner=$(cat "$STATE_DIR/lock/pid" 2>/dev/null)
    saved_boot=$(cat "$STATE_DIR/lock/boot" 2>/dev/null)
    case "$owner" in
      ''|*[!0-9]*)
        if [ "$tries" -ge 5 ]; then
          rmdir "$STATE_DIR/lock" 2>/dev/null
        fi
        ;;
      *)
        if [ -n "$saved_boot" ] && [ "$saved_boot" != "$this_boot" ] ||
           ! kill -0 "$owner" 2>/dev/null; then
          rm -f "$STATE_DIR/lock/pid" "$STATE_DIR/lock/boot"
          rmdir "$STATE_DIR/lock" 2>/dev/null
        fi
        ;;
    esac
    tries=$((tries + 1))
    if [ "$tries" -ge 30 ]; then
      rt_install_error "获取模块操作锁（已重试 30 次）" "mkdir $STATE_DIR/lock" "$lock_rc" \
        "$lock_error
锁目录：$STATE_DIR/lock
记录的进程：${owner:-未记录}；记录的启动标识：${saved_boot:-未记录}"
      return 1
    fi
    sleep 1
  done
  LOCKED=1
  rt_install_write "写入锁的启动标识" "$STATE_DIR/lock/boot" "$this_boot"
  rt_install_write "写入锁的进程号" "$STATE_DIR/lock/pid" "$$"
}

wait_pm() {
  local tries=0
  while [ "$tries" -lt 120 ]; do
    if pm path android 2>/dev/null | grep -q '^package:'; then return 0; fi
    sleep 2
    tries=$((tries + 1))
  done
  return 1
}

load_dump() {
  DUMP_ERROR=""
  DUMP_RC=0
  DUMP=$(dumpsys -t 12 package --all-components com.miui.securitycenter 2>&1)
  DUMP_RC=$?
  if [ "$DUMP_RC" -ne 0 ]; then
    DUMP_ERROR="dumpsys rc=$DUMP_RC: $(rt_lines "$DUMP" | head -1)"
    return 1
  fi
  [ -n "$DUMP" ] || { DUMP_ERROR="dumpsys 返回为空"; return 1; }
  case "$DUMP" in
    *"DUMP TIMEOUT"*) DUMP_ERROR="dumpsys 超时"; return 1 ;;
  esac
  if ! rt_lines "$DUMP" | awk '
    /^[ \t]*Package \[com\.miui\.securitycenter\]/ { found=1 }
    END { exit !found }'; then
    DUMP_ERROR="未返回手机管家包块：$(rt_lines "$DUMP" | head -1)"
    return 1
  fi
}

component_state() {
  local parsed
  parsed=$(rt_lines "$DUMP" |
    awk -v component="$1" -v user_id=0 -f "$MODDIR/read-component.awk" 2>/dev/null) || {
      echo unknown
      return
    }
  case "$parsed" in default|enabled|disabled|absent|user-absent|unknown) echo "$parsed" ;; *) echo unknown ;; esac
}

component_diagnostic() {
  rt_lines "$DUMP" |
    awk -v component="$1" -v user_id=0 -v diagnose=1 -f "$MODDIR/read-component.awk"
}

is_target() {
  case "$1" in
    com.miui.securitycenter/com.xiaomi.security.xsof.frauddetection.service.MiFraudDetectionService|\
    com.miui.securitycenter/com.xiaomi.security.xsof.MiSafetyDetectService|\
    com.miui.securitycenter/com.xiaomi.security.xsof.frauddetection.provider.FraudDetectionProvider|\
    com.miui.securitycenter/com.xiaomi.security.xsof.XSOFProvider|\
    com.miui.securitycenter/com.miui.antifraud.AntiFraudReceiver) return 0 ;;
    *) return 1 ;;
  esac
}

backup_path() {
  printf '%s/original/%s.state\n' "$STATE_DIR" "${1#*/}"
}

save_original() {
  local target="$1" state="$2" path saved
  path=$(backup_path "$target")
  if [ -f "$path" ]; then
    saved=$(cat "$path")
    case "$saved" in default|enabled|disabled) return 0 ;; *) return 1 ;; esac
  fi
  case "$state" in default|enabled|disabled) ;; *) return 1 ;; esac
  printf '%s\n' "$state" > "$path.tmp.$$" &&
    chmod 0600 "$path.tmp.$$" && mv -f "$path.tmp.$$" "$path"
}

# Only copy recovery scripts when missing or module version changed (avoids flash wear).
ensure_recovery() {
  local file force="${1:-0}" need_copy=0
  local files="lib.sh runtime.sh firewall.sh read-component.awk components.list recover.sh privacy-targets.sh read-package.awk registration-components.list data-mask.sh masked-packages.list extra-mask-paths.list package-state.sh"
  if [ "$force" = "1" ] || [ "$(cat "$STATE_DIR/recovery/.version" 2>/dev/null)" != "$MOD_VERSION" ]; then
    need_copy=1
  else
    for file in $files; do
      if [ ! -f "$STATE_DIR/recovery/$file" ]; then
        need_copy=1
        break
      fi
    done
  fi
  [ "$need_copy" = "1" ] || return 0
  for file in $files; do
    cp "$MODDIR/$file" "$STATE_DIR/recovery/$file.tmp" &&
      chmod 0600 "$STATE_DIR/recovery/$file.tmp" &&
      mv -f "$STATE_DIR/recovery/$file.tmp" "$STATE_DIR/recovery/$file" || return 1
  done
  printf '%s\n' "$MOD_VERSION" > "$STATE_DIR/recovery/.version.tmp" &&
    chmod 0600 "$STATE_DIR/recovery/.version.tmp" &&
    mv -f "$STATE_DIR/recovery/.version.tmp" "$STATE_DIR/recovery/.version" || return 1
  rm -f "$STATE_DIR/recovery/legacy-uid-cleanup.sh"
}

apply_components() {
  local target before after output failed=0
  init_state || return 1
  acquire_lock || return 1
  trap release_lock EXIT
  trap 'release_lock; exit 1' INT TERM
  if [ -f "$MODULE_DIR/disable" ] || [ -f "$MODULE_DIR/remove" ] ||
     [ -f "$STATE_DIR/uninstall.pending" ]; then release_lock; return 0; fi
  load_dump || { log_event "FAIL package-dump :: $DUMP_ERROR"; release_lock; return 1; }
  while IFS= read -r target; do
    [ -n "$target" ] || continue
    is_target "$target" || { failed=1; continue; }
    before=$(component_state "$target")
    case "$before" in
      absent|user-absent) continue ;;
      unknown) log_event "UNKNOWN $target ; no change"; failed=1; continue ;;
      default|enabled|disabled) ;;
      *) failed=1; continue ;;
    esac
    save_original "$target" "$before" || {
      log_event "FAIL backup $target ; no change"; failed=1; continue
    }
    [ "$before" = "disabled" ] && continue
    if [ -f "$MODULE_DIR/disable" ] || [ -f "$MODULE_DIR/remove" ] ||
       [ -f "$STATE_DIR/uninstall.pending" ]; then break; fi
    output=$(pm disable --user 0 "$target" 2>&1)
    if [ "$?" -ne 0 ]; then
      log_event "FAIL disable $target :: $output"; failed=1; continue
    fi
    if load_dump; then after=$(component_state "$target"); else after=unknown; fi
    if [ "$after" = "disabled" ]; then
      log_event "DISABLED ${target#*/} (was $before)"
    else
      log_event "FAIL verify ${target#*/} ; observed=$after"
      failed=1
    fi
  done < "$MODDIR/components.list"
  release_lock
  return "$failed"
}

restore_components() {
  local target original current expected verb output path failed=0
  init_state || return 1
  acquire_lock || return 1
  trap release_lock EXIT
  trap 'release_lock; exit 1' INT TERM
  load_dump || { log_event "FAIL restore package-dump :: $DUMP_ERROR"; release_lock; return 1; }
  while IFS= read -r target; do
    [ -n "$target" ] || continue
    is_target "$target" || { failed=1; continue; }
    path=$(backup_path "$target")
    [ -f "$path" ] || continue
    original=$(cat "$path")
    case "$original" in
      default) verb=default-state ;;
      enabled) verb=enable ;;
      disabled) verb=disable ;;
      *) log_event "FAIL invalid-backup $target"; failed=1; continue ;;
    esac
    current=$(component_state "$target")
    case "$current" in
      absent|user-absent)
        rm -f "$path"
        continue
        ;;
      unknown)
        log_event "FAIL restore unknown $target"; failed=1; continue
        ;;
    esac
    if [ "$current" = "$original" ] || [ "$current" != "disabled" ]; then
      rm -f "$path"
      continue
    fi
    output=$(pm "$verb" --user 0 "$target" 2>&1)
    if [ "$?" -ne 0 ]; then
      log_event "FAIL restore $target :: $output"; failed=1; continue
    fi
    if load_dump; then expected=$(component_state "$target"); else expected=unknown; fi
    if [ "$expected" = "$original" ]; then
      log_event "RESTORED ${target#*/} -> $original"
      rm -f "$path"
    else
      log_event "FAIL restore-verify ${target#*/} ; observed=$expected"
      failed=1
    fi
  done < "$MODDIR/components.list"
  release_lock
  return "$failed"
}
