#!/system/bin/sh
# Runs on KernelSU / APatch after the metamodule / OverlayFS has mounted system directories.
# Only fallback-mounts neutral tmpfs on directories that still have visible APKs.
MODDIR=${0%/*}
. "$MODDIR/lib.sh"
. "$MODDIR/data-mask.sh"
init_state || exit 1
dm_apply post-mount || :
