#!/system/bin/sh
MODDIR=${0%/*}
. "$MODDIR/lib.sh"
. "$MODDIR/data-mask.sh"
echo "--- 标准目录遮蔽（当前进程视角）---"
while IFS= read -r relative; do
  [ -n "$relative" ] || continue
  target=$(dm_std_dir_target "$relative") || { echo "UNKNOWN: 非预期目录条目"; continue; }
  if [ ! -d "$target" ]; then
    echo "ABSENT: $target 目录不存在"
  else
    visible=$(find "$target" -type f -name '*.apk' -print 2>/dev/null)
    result=$?
    if [ "$result" -ne 0 ]; then
      echo "UNKNOWN: $target 读取失败"
    elif [ -n "$visible" ]; then
      echo "WARN: $target 仍有可见 APK"
      rt_lines "$visible"
    else
      echo "EMPTY: $target 目录为空"
    fi
  fi
done < "$MODDIR/masked-directories.list"
echo
echo "--- 五个目标包的系统登记路径 ---"
while IFS= read -r package; do
  [ -n "$package" ] || continue
  paths=$(pm path --user 0 "$package" 2>/dev/null)
  if rt_lines "$paths" | grep -q '^package:'; then
    echo "WARN: $package 仍存在登记路径："
    rt_lines "$paths" | sed 's/^/  /'
  else
    echo "OK: $package 未登记（已遮蔽或不存在）"
  fi
done < "$MODDIR/masked-packages.list"
echo
echo "--- 本次启动补位挂载（tmpfs）---"
current_paths=$(dm_current_paths 2>/dev/null)
if [ -n "$current_paths" ]; then
  while IFS= read -r path; do
    [ -n "$path" ] || continue
    echo "EMPTY: $path"
  done <<__CURRENT_MASK_PATHS__
$current_paths
__CURRENT_MASK_PATHS__
else
  echo "本次启动无需补位挂载（原生挂载器已覆盖或无额外路径）。"
fi
echo
echo "--- 运行时已探测路径缓存 ---"
if [ -s "$STATE_DIR/discovered-paths.list" ]; then
  cat "$STATE_DIR/discovered-paths.list"
else
  echo "无额外探测路径记录。"
fi
