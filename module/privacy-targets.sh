#!/system/bin/sh
# Source after lib.sh. Fallback pm disable-user for all 5 target packages + registration components.

pt_absent_dump() {
  rt_lines "$2" | awk -v package="$1" '
    function trim(s) {sub(/^[ \t]+/,"",s);sub(/[ \t\r]+$/,"",s);return s}
    function depth(s,t) {t=s;sub(/[^ \t].*$/,"",t);return length(t)}
    NF {
      line=trim($0); indent=depth($0)
      if(line=="Unable to find package: " package) missing=1
      else other=1
      if(line=="Hidden system packages:") {active=0; stopped=1}
      if(line ~ /^Package \[/) {
        active=0
        if(!seen && !stopped && index(line,"Package [" package "]")==1) {
          active=1;seen=1;root=indent
        }
        next
      }
      if(active && indent<=root) active=0
      if(active && indent==root+2 && line=="pkg=null") null_code=1
    }
    END { exit !((missing && !other) || null_code) }'
}

pt_empty_system_dir() {
  local path="$1" visible
  [ -d "$path" ] || return 1
  visible=$(find "$path" -type f -name '*.apk' -print 2>/dev/null | head -1) || return 1
  [ -z "$visible" ]
}

pt_std_dir_for_package() {
  case "$1" in
    com.mobiletools.systemhelper) echo /system/priv-app/com.mobiletools.systemhelper ;;
    com.miui.guardprovider) [ -d /product ] && echo /product/app/MIUIGuardProvider || echo /system/product/app/MIUIGuardProvider ;;
    com.xiaomi.trustservice) [ -d /product ] && echo /product/app/MiTrustService || echo /system/product/app/MiTrustService ;;
    com.miui.analytics) [ -d /product ] && echo /product/app/AnalyticsCore || echo /system/product/app/AnalyticsCore ;;
    com.xiaomi.registration) [ -d /product ] && echo /product/priv-app/AutoRegistration || echo /system/product/priv-app/AutoRegistration ;;
    *) return 1 ;;
  esac
}

pt_is_registration_target() {
  case "$1" in
    com.xiaomi.registration/com.xiaomi.registration.autoregistration.AutoRegReceiver|\
    com.xiaomi.registration/com.xiaomi.registration.autoregistration.AutoRegIntentService|\
    com.xiaomi.registration/com.xiaomi.registration.autoregistration.RegistrationJobService) return 0 ;;
    *) return 1 ;;
  esac
}

pt_active() {
  [ ! -f "$MODULE_DIR/disable" ] && [ ! -f "$MODULE_DIR/remove" ] &&
    [ ! -f "$STATE_DIR/uninstall.pending" ]
}

pt_load_registration() {
  PT_REG_ABSENT=0
  PT_REG_DUMP=$(dumpsys -t 12 package --all-components com.xiaomi.registration 2>&1)
  [ "$?" = "0" ] && [ -n "$PT_REG_DUMP" ] || return 1
  case "$PT_REG_DUMP" in *"DUMP TIMEOUT"*) return 1 ;; esac
  if pt_absent_dump com.xiaomi.registration "$PT_REG_DUMP"; then
    PT_REG_ABSENT=1
    PT_REG_USERS=""
    return 0
  fi
  PT_REG_USERS=$(rt_lines "$PT_REG_DUMP" |
    awk -v package=com.xiaomi.registration -f "$MODDIR/read-package.awk") || return 1
  [ -n "$PT_REG_USERS" ]
}

pt_registration_state() {
  [ "${PT_REG_ABSENT:-0}" != "1" ] || { echo absent; return; }
  local value
  value=$(rt_lines "$PT_REG_DUMP" |
    awk -v component="$1" -v user_id=0 -f "$MODDIR/read-component.awk") || value=unknown
  case "$value" in default|enabled|disabled|absent|user-absent) echo "$value" ;; *) echo unknown ;; esac
}

pt_load_pkg() {
  local pkg="$1" dump
  PT_PKG_ROWS=""
  PT_PKG_ABSENT=0
  dump=$(dumpsys -t 12 package "$pkg" 2>&1)
  [ "$?" = "0" ] && [ -n "$dump" ] || return 1
  case "$dump" in *"DUMP TIMEOUT"*) return 1 ;; esac
  if pt_absent_dump "$pkg" "$dump"; then
    PT_PKG_ABSENT=1
    return 0
  fi
  PT_PKG_ROWS=$(rt_lines "$dump" |
    awk -v package="$pkg" -f "$MODDIR/read-package.awk") || return 1
  [ -n "$PT_PKG_ROWS" ]
}

pt_pkg_state_for_user() {
  local value
  value=$(rt_lines "$PT_PKG_ROWS" | awk -v user="$1" '
    $1==user { found++; if($2=="false") value="absent"; else if($2=="true" && $3~/^[0-4]$/) value=$3; else value="unknown" }
    END { if(found==1) print value; else print "unknown" }') || value=unknown
  case "$value" in 0|1|2|3|4|absent) echo "$value" ;; *) echo unknown ;; esac
}

pt_package_path() {
  printf '%s/original/package.%s.user-%s.state\n' "$STATE_DIR" "$1" "$2"
}

pt_save_package() {
  local path="$1" state="$2" saved
  case "$state" in 0|1|2|3|4) ;; *) return 1 ;; esac
  if [ -f "$path" ]; then
    saved=$(cat "$path")
    case "$saved" in 0|1|2|3|4) return 0 ;; *) return 1 ;; esac
  fi
  printf '%s\n' "$state" > "$path.tmp.$$" &&
    chmod 0600 "$path.tmp.$$" && mv -f "$path.tmp.$$" "$path"
}

pt_package_verb() {
  case "$1" in
    0) echo default-state ;; 1) echo enable ;; 2) echo disable ;;
    3) echo disable-user ;; 4) echo disable-until-used ;; *) return 1 ;;
  esac
}

# Fallback freeze: if any of the 5 target packages is still registered in PM, disable-user it.
pt_apply_targets() {
  local pkg target before after user installed state path failed=0
  init_state || return 1
  acquire_lock || return 1
  trap release_lock EXIT
  trap 'release_lock; exit 1' INT TERM
  pt_active || { release_lock; return 0; }

  # 1. Disable registration components if com.xiaomi.registration is still present
  if pt_load_registration; then
    if [ "$PT_REG_ABSENT" = "0" ]; then
      while IFS= read -r target; do
        [ -n "$target" ] || continue
        pt_is_registration_target "$target" || continue
        before=$(pt_registration_state "$target")
        case "$before" in
          absent|user-absent) continue ;;
          unknown) failed=1; continue ;;
        esac
        save_original "$target" "$before" || { failed=1; continue; }
        [ "$before" != "disabled" ] || continue
        pt_active || break
        if ! pm disable --user 0 "$target" >/dev/null 2>&1; then
          log_event "FAIL disable ${target#*/}"
          failed=1
          continue
        fi
        if pt_load_registration; then after=$(pt_registration_state "$target"); else after=unknown; fi
        if [ "$after" = "disabled" ]; then
          log_event "DISABLED ${target#*/}"
        else
          failed=1
        fi
      done < "$MODDIR/registration-components.list"
    fi
  else
    failed=1
  fi

  # 2. Fallback pm disable-user for ALL 5 target packages if masking didn't remove them from PM
  for pkg in com.mobiletools.systemhelper com.miui.guardprovider com.xiaomi.trustservice com.miui.analytics com.xiaomi.registration; do
    pt_active || break
    if ! pt_load_pkg "$pkg"; then
      failed=1
      continue
    fi
    [ "$PT_PKG_ABSENT" = "0" ] || continue
    while read -r user installed state; do
      [ -n "$user" ] || continue
      case "$installed:$state" in false:*) continue ;; true:[0-4]) ;; *) failed=1; continue ;; esac
      path=$(pt_package_path "$pkg" "$user")
      pt_save_package "$path" "$state" || { failed=1; continue; }
      case "$state" in 2|3) continue ;; esac
      pt_active || break
      if ! pm disable-user --user "$user" "$pkg" >/dev/null 2>&1; then
        log_event "FAIL freeze $pkg (user $user)"
        failed=1
        continue
      fi
      if pt_load_pkg "$pkg"; then after=$(pt_pkg_state_for_user "$user"); else after=unknown; fi
      if [ "$after" = "3" ]; then
        log_event "FROZEN $pkg (user $user, fallback)"
      else
        failed=1
      fi
    done <<__PT_PKG_USERS__
$PT_PKG_ROWS
__PT_PKG_USERS__
  done

  release_lock
  return "$failed"
}

pt_restore_targets() {
  local target path original current after verb failed=0 reg_needed=0
  init_state || return 1
  acquire_lock || return 1
  trap release_lock EXIT
  trap 'release_lock; exit 1' INT TERM
  while IFS= read -r target; do
    [ -n "$target" ] || continue
    pt_is_registration_target "$target" || continue
    path=$(backup_path "$target")
    [ ! -f "$path" ] || reg_needed=1
  done < "$MODDIR/registration-components.list"
  if [ "$reg_needed" = "1" ]; then
    if pt_load_registration && [ "$PT_REG_ABSENT" = "0" ]; then
      while IFS= read -r target; do
        [ -n "$target" ] || continue
        pt_is_registration_target "$target" || continue
        path=$(backup_path "$target")
        [ -f "$path" ] || continue
        original=$(cat "$path")
        case "$original" in default) verb=default-state ;; enabled) verb=enable ;; disabled) verb=disable ;; *) failed=1; continue ;; esac
        current=$(pt_registration_state "$target")
        case "$current" in
          absent|user-absent) rm -f "$path"; continue ;;
          unknown) failed=1; continue ;;
        esac
        if [ "$current" = "$original" ] || [ "$current" != "disabled" ]; then rm -f "$path"; continue; fi
        if ! pm "$verb" --user 0 "$target" >/dev/null 2>&1; then failed=1; continue; fi
        if pt_load_registration; then after=$(pt_registration_state "$target"); else after=unknown; fi
        if [ "$after" = "$original" ]; then rm -f "$path"; else failed=1; fi
      done < "$MODDIR/registration-components.list"
    else
      failed=1
    fi
  fi
  release_lock
  return "$failed"
}

# Returns one of: masked | absent | frozen | active | unknown
pt_package_status() {
  local pkg="$1" std_dir user installed state total=0 disabled=0 unknown=0
  if ! pt_load_pkg "$pkg"; then
    echo unknown
    return
  fi
  if [ "$PT_PKG_ABSENT" = "1" ]; then
    std_dir=$(pt_std_dir_for_package "$pkg" 2>/dev/null)
    if [ -n "$std_dir" ] && pt_empty_system_dir "$std_dir"; then
      echo masked
    else
      echo absent
    fi
    return
  fi
  while read -r user installed state; do
    [ -n "$user" ] || continue
    case "$installed" in
      false) continue ;;
      true)
        total=$((total + 1))
        case "$state" in
          2|3) disabled=$((disabled + 1)) ;;
          0|1|4) ;;
          *) unknown=$((unknown + 1)) ;;
        esac
        ;;
      *) unknown=$((unknown + 1)) ;;
    esac
  done <<__PT_SINGLE_STATUS__
$PT_PKG_ROWS
__PT_SINGLE_STATUS__
  if [ "$unknown" -gt 0 ]; then echo unknown
  elif [ "$total" -eq 0 ]; then echo absent
  elif [ "$disabled" -eq "$total" ]; then echo frozen
  else echo active; fi
}

pt_web_status() {
  printf 'pkg_systemhelper=%s\n' "$(pt_package_status com.mobiletools.systemhelper)"
  printf 'pkg_guardprovider=%s\n' "$(pt_package_status com.miui.guardprovider)"
  printf 'pkg_trustservice=%s\n' "$(pt_package_status com.xiaomi.trustservice)"
  printf 'pkg_analytics=%s\n' "$(pt_package_status com.miui.analytics)"
  printf 'pkg_registration=%s\n' "$(pt_package_status com.xiaomi.registration)"
}

pt_detail() {
  local pkg st label
  echo '--- 五个目标包防护状态 ---'
  for pkg in com.mobiletools.systemhelper com.miui.guardprovider com.xiaomi.trustservice com.miui.analytics com.xiaomi.registration; do
    st=$(pt_package_status "$pkg")
    case "$st" in
      masked) label='已遮蔽（目录为空，PM 未登记）' ;;
      absent) label='未安装 / PM 未登记' ;;
      frozen) label='已冻结兜底（disable-user）' ;;
      active) label='WARN: 仍处于启用状态' ;;
      *) label='UNKNOWN: 状态读取失败' ;;
    esac
    printf '%s : %s\n' "$pkg" "$label"
  done
}
