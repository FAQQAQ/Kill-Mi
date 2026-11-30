#!/system/bin/sh
MODDIR=${0%/*}
. "$MODDIR/lib.sh"
. "$MODDIR/firewall.sh"
. "$MODDIR/privacy-targets.sh"
. "$MODDIR/data-mask.sh"
init_state || exit 1

service_cleanup() {
  (fw_clear)
  (acquire_lock && { dm_cleanup; release_lock; })
}
trap service_cleanup EXIT
trap 'exit 0' INT TERM

# Prepare recovery copy once at boot (no repeated flash writes inside the loop).
(acquire_lock && { ensure_recovery; release_lock; }) || :
log_event "START v1.1.0 ; user=0"
wait_pm || log_event "WAIT package service timeout ; retrying"

any_target_registered() {
  local list
  list=$(pm list packages --user 0 2>/dev/null) || return 0
  rt_lines "$list" | grep -Eq '^package:(com\.mobiletools\.systemhelper|com\.miui\.guardprovider|com\.xiaomi\.trustservice|com\.miui\.analytics|com\.xiaomi\.registration)$'
}

cycle=0
while [ -d "$MODDIR" ]; do
  if [ -f "$MODDIR/disable" ] || [ -f "$MODDIR/remove" ] ||
     [ -f "$STATE_DIR/uninstall.pending" ]; then
    log_event "STOP module disabled/removing"
    break
  fi

  # 1. Keep securitycenter's 5 XSOF/anti-fraud components disabled
  (apply_components)

  # 2. Only run heavy package discovery, freeze fallback & UID firewall when any target is still registered in PM
  if any_target_registered; then
    (acquire_lock && { dm_discover_paths; release_lock; })
    (pt_apply_targets)
    (fw_apply)
  else
    # Ensure any stale firewall chain is cleared if targets are now completely masked
    if [ -f "$STATE_DIR/firewall.boot" ] || [ -f "$STATE_DIR/firewall.claim4" ] || [ -f "$STATE_DIR/firewall.claim6" ]; then
      (fw_clear)
    fi
  fi

  cycle=$((cycle + 1))
  # First 5 minutes: check every 60s; afterwards back off to once per hour (3600s).
  if [ "$cycle" -lt 5 ]; then
    sleep 60 &
  else
    sleep 3600 &
  fi
  wait $!
done
