#!/system/bin/sh
# Source after lib.sh. Dynamic path discovery and neutral tmpfs fallback masking.
DM_APP_ROOT=/data/app
DM_MOUNTINFO=/proc/self/mountinfo
DM_BOOTID=/proc/sys/kernel/random/boot_id
DM_SOURCE=tmpfs
DM_DISCOVERED_FILE="$STATE_DIR/discovered-paths.list"

dm_active() {
  [ ! -f "$MODULE_DIR/disable" ] && [ ! -f "$MODULE_DIR/remove" ] || return 1
  [ -f "$STATE_DIR/uninstall.pending" ] || return 0
  case "$(cat "$MODDIR/reinstall.hosts-mode" 2>/dev/null)" in 0|1) return 0 ;; *) return 1 ;; esac
}

dm_allowed_package() {
  case "$1" in
    com.miui.guardprovider|com.mobiletools.systemhelper|com.xiaomi.trustservice|com.miui.analytics|com.xiaomi.registration) return 0 ;;
    *) return 1 ;;
  esac
}

dm_namespace_ok() {
  local current global
  current=$(readlink /proc/self/ns/mnt 2>/dev/null)
  global=$(readlink /proc/1/ns/mnt 2>/dev/null)
  [ -n "$current" ] && [ "$current" = "$global" ]
}

dm_get_boot() {
  DM_THIS_BOOT=$(cat "$DM_BOOTID" 2>/dev/null)
  case "$DM_THIS_BOOT" in ''|*[!A-Za-z0-9-]*) return 1 ;; esac
}

dm_root_ok() {
  local canonical
  [ -d "$DM_APP_ROOT" ] && [ ! -L "$DM_APP_ROOT" ] &&
    [ -r "$DM_APP_ROOT" ] && [ -x "$DM_APP_ROOT" ] || return 1
  canonical=$(cd "$DM_APP_ROOT" 2>/dev/null && pwd -P) || return 1
  [ "$canonical" = "$DM_APP_ROOT" ]
}

# Validate that a directory is a safe leaf app directory (never a partition/container root).
dm_safe_target_dir() {
  local path="$1" parent canonical relative
  case "$path" in
    ''|*[!A-Za-z0-9_./=+~-]*|*..*|*com.qualcomm.qti.services.systemhelper*) return 1 ;;
  esac
  # Reject known container roots
  case "$path" in
    /|/system|/system/app|/system/priv-app|/system/product|/system/product/app|/system/product/priv-app|\
    /product|/product/app|/product/priv-app|/product/pangu|/product/pangu/system|/product/pangu/system/app|/product/pangu/system/priv-app|\
    /system_ext|/system_ext/app|/system_ext/priv-app|/vendor|/vendor/app|/vendor/priv-app|/odm|/odm/app|/odm/priv-app|\
    /mi_ext|/mi_ext/system|/mi_ext/system/app|/mi_ext/system/priv-app|/mi_ext/product|/mi_ext/product/app|/mi_ext/product/priv-app|\
    /mnt/vendor/mi_ext|/mnt/vendor/mi_ext/system|/mnt/vendor/mi_ext/system/app|/mnt/vendor/mi_ext/system/priv-app|\
    /cust|/cust/app|/data|/data/app|/data/app-private|/data/preloads|/data/preinstall|/data/miui|/data/miui/app)
      return 1 ;;
  esac
  # Must live under an allowed app partition prefix
  case "$path" in
    /data/app/*)
      relative=${path#/data/app/}
      case "$relative" in
        '~~'*/*)
          case "${relative#*/}" in ''|*/*) return 1 ;; esac ;;
        */*) return 1 ;;
        '~~'*) return 1 ;;
      esac
      ;;
    /system/app/*|/system/priv-app/*|/system/product/app/*|/system/product/priv-app/*|\
    /product/app/*|/product/priv-app/*|/product/pangu/*|\
    /system_ext/app/*|/system_ext/priv-app/*|\
    /mi_ext/*|/mnt/vendor/mi_ext/*|\
    /vendor/app/*|/vendor/priv-app/*|/odm/app/*|/odm/priv-app/*|\
    /cust/app/*|/data/preloads/*|/data/preinstall/*|/data/miui/app/*)
      ;;
    *) return 1 ;;
  esac
  [ -d "$path" ] && [ ! -L "$path" ] && [ -r "$path" ] && [ -x "$path" ] || return 1
  parent="$path"
  while [ "$parent" != / ]; do
    [ ! -L "$parent" ] || return 1
    parent=${parent%/*}
    [ -n "$parent" ] || parent=/
  done
  canonical=$(cd "$path" 2>/dev/null && pwd -P) || return 1
  [ "$canonical" = "$path" ]
}

dm_has_apk() {
  local path="$1" found
  [ -d "$path" ] || return 1
  found=$(find "$path" -maxdepth 2 -type f -name '*.apk' -print 2>/dev/null | head -1)
  [ -n "$found" ]
}

dm_read_selinux_context() {
  local path="$1" line ctx
  line=$(LC_ALL=C ls -ldZ "$path" 2>/dev/null)
  ctx=$(printf '%s\n' "$line" | awk '{ for (i=1; i<=NF; i++) if ($i ~ /^u:object_r:[^:]+:s0/) { print $i; exit } }')
  if [ -n "$ctx" ]; then
    printf '%s\n' "$ctx"
    return 0
  fi
  case "$path" in
    /data/app/*) printf 'u:object_r:apk_data_file:s0\n' ;;
    *) printf 'u:object_r:system_file:s0\n' ;;
  esac
}

dm_susfs_hide_mount() {
  local path="$1" bin
  for bin in /data/adb/ksu/bin/ksu_susfs /data/adb/ap/bin/ksu_susfs /system/bin/ksu_susfs; do
    if [ -x "$bin" ]; then
      "$bin" add_sus_mount "$path" >/dev/null 2>&1 || :
      return 0
    fi
  done
}

dm_is_tmpfs_mounted() {
  local path="$1"
  [ -r "$DM_MOUNTINFO" ] || return 1
  awk -v path="$path" '
    NF {
      sep=0
      for (i=7; i<=NF; i++) if ($i == "-") { sep=i; break }
      if (sep && $5 == path && $(sep+1) == "tmpfs") { found=1; exit }
    }
    END { exit !found }' "$DM_MOUNTINFO" 2>/dev/null
}

dm_add_record() {
  local package="$1" path="$2"
  case "
$DM_RECORDS
" in
    *"
$DM_THIS_BOOT $package $path
"*) return 0 ;;
  esac
  if [ -n "$DM_RECORDS" ]; then
    DM_RECORDS="$DM_RECORDS
$DM_THIS_BOOT $package $path"
  else
    DM_RECORDS="$DM_THIS_BOOT $package $path"
  fi
}

dm_load_existing_records() {
  local boot pkg path
  DM_RECORDS=""
  [ -f "$STATE_DIR/dm.boot" ] || return 0
  while read -r boot pkg path; do
    [ "$boot" = "$DM_THIS_BOOT" ] && [ -n "$pkg" ] && [ -n "$path" ] || continue
    dm_add_record "$pkg" "$path"
  done < "$STATE_DIR/dm.boot"
}

dm_write_records() {
  if [ -z "$DM_RECORDS" ]; then
    rm -f "$STATE_DIR/dm.boot"
    return 0
  fi
  rt_lines "$DM_RECORDS" > "$STATE_DIR/dm.boot.tmp.$$" &&
    chmod 0600 "$STATE_DIR/dm.boot.tmp.$$" &&
    mv -f "$STATE_DIR/dm.boot.tmp.$$" "$STATE_DIR/dm.boot"
}

dm_mount_one() {
  local package="$1" path="$2" ctx
  [ -e "$path" ] || return 0
  dm_safe_target_dir "$path" || return 0
  if dm_is_tmpfs_mounted "$path"; then
    dm_add_record "$package" "$path"
    return 0
  fi
  # Skip mounting if directory already has no visible APK (e.g. handled by REPLACE/OverlayFS).
  dm_has_apk "$path" || return 0
  dm_active || return 1
  ctx=$(dm_read_selinux_context "$path")
  if mount -t tmpfs -o mode=0755,nodev,nosuid,noexec "$DM_SOURCE" "$path" >/dev/null 2>&1; then
    [ -z "$ctx" ] || chcon "$ctx" "$path" >/dev/null 2>&1 || :
    dm_susfs_hide_mount "$path"
    dm_add_record "$package" "$path"
    log_event "MASK mounted tmpfs on $path ($package)"
    return 0
  fi
  log_event "FAIL mount tmpfs on $path ($package)"
  return 1
}

dm_list_data_app_paths() {
  local package="$1" found path
  DM_PATHS=""
  dm_allowed_package "$package" && dm_root_ok || return 0
  found=$(find "$DM_APP_ROOT" -mindepth 1 -maxdepth 2 -type d -name "$package-*" -print 2>/dev/null) || return 0
  [ -n "$found" ] || return 0
  while IFS= read -r path; do
    [ -n "$path" ] || continue
    dm_safe_target_dir "$path" || continue
    if [ -n "$DM_PATHS" ]; then
      DM_PATHS="$DM_PATHS
$path"
    else
      DM_PATHS="$path"
    fi
  done <<__DM_FOUND_PATHS__
$found
__DM_FOUND_PATHS__
}

dm_std_dir_target() {
  case "$1" in
    system/product/*)
      if [ -d /product ]; then printf '/product/%s\n' "${1#system/product/}"
      else printf '/%s\n' "$1"; fi ;;
    system/*) printf '/%s\n' "$1" ;;
    *) return 1 ;;
  esac
}

dm_std_dir_package() {
  case "$1" in
    *MIUIGuardProvider) echo com.miui.guardprovider ;;
    *com.mobiletools.systemhelper) echo com.mobiletools.systemhelper ;;
    *MiTrustService) echo com.xiaomi.trustservice ;;
    *AnalyticsCore) echo com.miui.analytics ;;
    *AutoRegistration) echo com.xiaomi.registration ;;
    *) return 1 ;;
  esac
}

# mode="post-mount" also checks the 5 standard directories in case the mounter missed any.
# mode="early" (Magisk post-fs-data) only mounts /data/app + extra + discovered paths, letting Magic Mount handle the 5 standard dirs.
dm_apply() {
  local mode="${1:-post-mount}" package path relative target failed=0
  dm_active || return 0
  dm_namespace_ok && dm_get_boot || return 1
  init_state || return 1
  dm_load_existing_records

  # 1. /data/app update copies for all 5 target packages
  if [ -r "$MODDIR/masked-packages.list" ]; then
    while IFS= read -r package; do
      [ -n "$package" ] || continue
      dm_allowed_package "$package" || continue
      dm_list_data_app_paths "$package"
      while IFS= read -r path; do
        [ -n "$path" ] || continue
        dm_mount_one "$package" "$path" || failed=1
      done <<__DM_APPLY_DATA__
$DM_PATHS
__DM_APPLY_DATA__
    done < "$MODDIR/masked-packages.list"
  fi

  # 2. Known extra Xiaomi paths (no hash check; mounts only if APK exists)
  if [ -r "$MODDIR/extra-mask-paths.list" ]; then
    while read -r package path _; do
      [ -n "$package" ] && [ -n "$path" ] || continue
      dm_allowed_package "$package" || continue
      dm_mount_one "$package" "$path" || failed=1
    done < "$MODDIR/extra-mask-paths.list"
  fi

  # 3. Dynamically discovered codePaths saved from previous boots / install
  if [ -r "$DM_DISCOVERED_FILE" ]; then
    while read -r package path _; do
      [ -n "$package" ] && [ -n "$path" ] || continue
      dm_allowed_package "$package" || continue
      dm_mount_one "$package" "$path" || failed=1
    done < "$DM_DISCOVERED_FILE"
  fi

  # 4. In post-mount mode (after OverlayFS/Hybrid Mount), fallback-mask any standard dir that still leaks an APK
  if [ "$mode" = "post-mount" ] && [ -r "$MODDIR/masked-directories.list" ]; then
    while IFS= read -r relative; do
      [ -n "$relative" ] || continue
      target=$(dm_std_dir_target "$relative") || continue
      package=$(dm_std_dir_package "$relative") || continue
      dm_mount_one "$package" "$target" || failed=1
    done < "$MODDIR/masked-directories.list"
  fi

  dm_write_records || failed=1
  return "$failed"
}

# Discover real codePaths via `pm path` and persist new entries (writes disk only on change).
dm_discover_paths() {
  local package raw line apk dir existing merged changed=0
  [ -r "$MODDIR/masked-packages.list" ] || return 0
  init_state || return 1
  existing=""
  [ -r "$DM_DISCOVERED_FILE" ] && existing=$(cat "$DM_DISCOVERED_FILE" 2>/dev/null)
  merged="$existing"

  while IFS= read -r package; do
    [ -n "$package" ] || continue
    dm_allowed_package "$package" || continue
    raw=$(pm path --user 0 "$package" 2>/dev/null)
    [ -n "$raw" ] || raw=$(pm path "$package" 2>/dev/null)
    [ -n "$raw" ] || continue
    while IFS= read -r line; do
      case "$line" in
        package:*.apk)
          apk=${line#package:}
          dir=${apk%/*}
          dm_safe_target_dir "$dir" || continue
          case "
$merged
" in
            *"
$package $dir
"*) ;;
            *)
              if [ -n "$merged" ]; then
                merged="$merged
$package $dir"
              else
                merged="$package $dir"
              fi
              changed=1
              log_event "DISCOVER $package -> $dir"
              ;;
          esac
          ;;
      esac
    done <<__DM_PM_PATHS__
$raw
__DM_PM_PATHS__
  done < "$MODDIR/masked-packages.list"

  if [ "$changed" = "1" ]; then
    rt_lines "$merged" | awk 'NF==2 && !seen[$0]++' > "$DM_DISCOVERED_FILE.tmp.$$" &&
      chmod 0600 "$DM_DISCOVERED_FILE.tmp.$$" &&
      mv -f "$DM_DISCOVERED_FILE.tmp.$$" "$DM_DISCOVERED_FILE"
  fi
  return 0
}

dm_current_paths() {
  local boot pkg path
  dm_namespace_ok && dm_get_boot || return 1
  [ -r "$STATE_DIR/dm.boot" ] || return 0
  while read -r boot pkg path; do
    [ "$boot" = "$DM_THIS_BOOT" ] && [ -n "$path" ] || continue
    if dm_is_tmpfs_mounted "$path"; then
      printf '%s\n' "$path"
    fi
  done < "$STATE_DIR/dm.boot"
}

dm_cleanup() {
  local boot pkg path failed=0 loops
  dm_namespace_ok && dm_get_boot || return 1
  init_state || return 1
  [ -r "$STATE_DIR/dm.boot" ] || return 0
  DM_RECORDS=""
  while read -r boot pkg path; do
    [ "$boot" = "$DM_THIS_BOOT" ] && [ -n "$path" ] || continue
    dm_allowed_package "$pkg" || continue
    loops=0
    while dm_is_tmpfs_mounted "$path"; do
      if ! umount "$path" >/dev/null 2>&1; then
        umount -l "$path" >/dev/null 2>&1 || { failed=1; dm_add_record "$pkg" "$path"; break; }
      fi
      loops=$((loops + 1))
      if [ "$loops" -ge 8 ]; then
        failed=1
        dm_add_record "$pkg" "$path"
        break
      fi
    done
  done < "$STATE_DIR/dm.boot"
  dm_write_records || failed=1
  return "$failed"
}
