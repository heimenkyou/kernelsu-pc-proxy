#!/system/bin/sh
# 开机后等系统就绪，再由 ctl.sh 根据配置决定是否启动守护。
SCRIPT_DIR=${0%/*}
MODDIR=${SCRIPT_DIR%/*}
. "$SCRIPT_DIR/core.sh"

i=0
while [ "$(getprop sys.boot_completed)" != "1" ] && [ "$i" -lt 60 ]; do
    sleep 2
    i=$((i + 1))
done
sleep 2
sh "$SCRIPT_DIR/ctl.sh" boot-start >> "$DATA/daemon.log" 2>&1
