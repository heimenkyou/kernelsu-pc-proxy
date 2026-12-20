#!/system/bin/sh
# 卸载模块时停止守护并清除本模块设置的全局代理。
DATA=/data/adb/pc_proxy
if [ -f "$DATA/daemon.pid" ]; then
    pid=$(cat "$DATA/daemon.pid" 2>/dev/null)
    case "$pid" in
        ''|*[!0-9]*) ;;
        *) kill "$pid" 2>/dev/null; sleep 0.2 2>/dev/null; kill -9 "$pid" 2>/dev/null ;;
    esac
fi
/system/bin/settings put global http_proxy :0 >/dev/null 2>&1
/system/bin/settings put global global_http_proxy_host '' >/dev/null 2>&1
/system/bin/settings put global global_http_proxy_port 0 >/dev/null 2>&1
rm -rf "$DATA/lock" "$DATA/daemon.pid" 2>/dev/null
