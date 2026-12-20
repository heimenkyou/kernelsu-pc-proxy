#!/system/bin/sh
# 后台守护：亮屏时按状态自适应检测，息屏降低频率；不使用 wakelock，系统深度休眠时不会周期性唤醒。
SCRIPT_DIR=${0%/*}
MODDIR=${SCRIPT_DIR%/*}
. "$SCRIPT_DIR/core.sh"

ensure_data
echo $$ > "$PIDFILE"
log_line "daemon started pid=$$"

cleanup() {
    rm -f "$PIDFILE" 2>/dev/null
    owner=$(cat "$LOCKDIR/pid" 2>/dev/null)
    [ "$owner" = "$$" ] && release_lock
    log_line "daemon exited pid=$$"
    exit 0
}
trap cleanup TERM INT HUP

load_config
[ "$cfg_auto" = 1 ] || exit 0

if is_proxy_set; then APPLIED=1; else APPLIED=0; fi
RESULT_STATE=checking
RESULT_LAT=0
RESULT_APPLIED="$APPLIED"
failure_step=0
last_check=0
prev_screen=0
screen_on && prev_screen=1
write_state checking 0 "$APPLIED" ""

while true; do
    load_config
    [ "$cfg_auto" = 1 ] || break

    now=$(date +%s)
    scr=0
    screen_on && scr=1

    force=0
    if [ "$scr" = 1 ] && [ "$prev_screen" = 0 ]; then
        # 刚亮屏：立即检测，并允许立刻重新同步 VPS IP
        force=1
        failure_step=0
        rm -f "$VPS_LAST" 2>/dev/null
    fi
    prev_screen=$scr

    if [ "$RESULT_STATE" = connected ]; then
        if [ "$scr" = 1 ]; then interval=5; else interval=30; fi
    elif [ "$RESULT_STATE" = nowifi ]; then
        if [ "$scr" = 1 ]; then interval=10; else interval=60; fi
    elif [ "$scr" = 1 ]; then
        case "$failure_step" in
            0|1) interval=5 ;;
            2) interval=15 ;;
            *) interval=30 ;;
        esac
    else
        interval=60
    fi

    if [ "$force" = 1 ] || [ $((now - last_check)) -ge "$interval" ]; then
        if acquire_lock; then
            load_config
            if [ "$cfg_auto" = 1 ]; then
                # ctl.sh 操作也可能改过系统代理；以共享状态文件为准同步内存中的 APPLIED。
                read_state
                if [ -f "$STATE" ]; then
                    if [ "$st_proxy_on" = 1 ]; then APPLIED=1; else APPLIED=0; fi
                fi
                ALLOW_VPS="$scr"
                old_state="$RESULT_STATE"
                run_check
                if [ "$RESULT_STATE" = connected ]; then
                    failure_step=0
                else
                    failure_step=$((failure_step + 1))
                    [ "$failure_step" -gt 3 ] && failure_step=3
                fi
                if [ "$old_state" != "$RESULT_STATE" ]; then
                    log_line "state $old_state -> $RESULT_STATE ip=$cfg_ip port=$cfg_port applied=$APPLIED"
                fi
            fi
            release_lock
        fi
        last_check=$(date +%s)
    fi

    sleep 5
done

cleanup
