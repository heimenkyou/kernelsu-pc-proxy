#!/system/bin/sh
# KernelSU 开机脚本：异步等待并拉起后台守护，不阻塞开机。
MODDIR=${0%/*}
DATA=/data/adb/pc_proxy
mkdir -p "$DATA" 2>/dev/null
nohup sh "$MODDIR/scripts/boot.sh" >> "$DATA/daemon.log" 2>&1 < /dev/null &
