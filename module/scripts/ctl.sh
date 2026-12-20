#!/system/bin/sh
# WebUI 与开机脚本调用的控制入口。
SCRIPT_DIR=${0%/*}
MODDIR=${SCRIPT_DIR%/*}
. "$SCRIPT_DIR/core.sh"

action="${1:-status}"
[ $# -gt 0 ] && shift

init_applied() {
    if is_proxy_set; then
        APPLIED=1
    else
        APPLIED=0
    fi
}

case "$action" in
    status)
        print_status
        ;;
    wifi-warning)
        wifi_manual_proxy
        ;;
    connect)
        ensure_data
        load_config
        save_config_file "$cfg_ip" "$cfg_port" "$cfg_sync" 1
        rm -f "$VPS_LAST" 2>/dev/null
        if acquire_lock; then
            load_config
            log_line "manual connect requested ip=$cfg_ip port=$cfg_port sync=$cfg_sync"
            if [ "$cfg_sync" = 1 ]; then
                latest=$(fetch_vps_ip)
                if [ -n "$latest" ] && [ "$latest" != "$cfg_ip" ]; then
                    log_line "manual connect synced ip $cfg_ip -> $latest"
                    save_config_file "$latest" "$cfg_port" "$cfg_sync" 1
                    cfg_ip="$latest"
                fi
            fi
            write_state checking 0 0 ""
            init_applied
            # 一键连接已经主动取过一次最新 IP，本次检测不再重复请求接口
            ALLOW_VPS=0
            run_check
            log_line "manual connect result state=$RESULT_STATE ip=$cfg_ip port=$cfg_port applied=$APPLIED"
            release_lock
        fi
        start_daemon
        print_status
        ;;
    disconnect)
        ensure_data
        load_config
        log_line "manual disconnect requested ip=$cfg_ip"
        save_config_file "$cfg_ip" "$cfg_port" "$cfg_sync" 0
        stop_daemon
        if acquire_lock; then
            load_config
            if is_proxy_set; then
                if apply_off; then
                    write_state manual_off 0 0 ""
                    log_line "manual disconnect result cleared=1"
                else
                    write_state apply_failed 0 1 apply_failed
                    log_line "manual disconnect result cleared=0 error=apply_failed"
                fi
            else
                write_state manual_off 0 0 ""
                log_line "manual disconnect result cleared=1"
            fi
            release_lock
        fi
        print_status
        ;;
    save)
        new_ip="$1"
        new_port="$2"
        new_sync="${3:-}"
        ensure_data
        load_config
        if ! is_ipv4 "$new_ip"; then
            print_error invalid_ip
            exit 2
        fi
        if ! is_port "$new_port"; then
            print_error invalid_port
            exit 2
        fi
        if [ "$new_sync" != 0 ] && [ "$new_sync" != 1 ]; then
            new_sync="$cfg_sync"
        fi
        save_config_file "$new_ip" "$new_port" "$new_sync" "$cfg_auto"
        rm -f "$VPS_LAST" 2>/dev/null
        log_line "manual save ip=$new_ip port=$new_port sync=$new_sync auto=$cfg_auto"
        if [ "$cfg_auto" = 1 ]; then
            if acquire_lock; then
                load_config
                write_state checking 0 0 ""
                init_applied
                ALLOW_VPS=1
                run_check
                log_line "manual save result state=$RESULT_STATE ip=$cfg_ip port=$cfg_port applied=$APPLIED"
                release_lock
            fi
            start_daemon
        fi
        print_status
        ;;
    logs)
        if [ -f "$LOG" ]; then
            tail -n 80 "$LOG"
        fi
        ;;
    set-sync)
        new_sync="$1"
        ensure_data
        load_config
        if [ "$new_sync" != 0 ] && [ "$new_sync" != 1 ]; then
            print_error invalid_sync
            exit 2
        fi
        save_config_file "$cfg_ip" "$cfg_port" "$new_sync" "$cfg_auto"
        rm -f "$VPS_LAST" 2>/dev/null
        log_line "sync setting changed to $new_sync"
        print_status
        ;;
    check)
        ensure_data
        load_config
        log_line "manual check requested ip=$cfg_ip port=$cfg_port"
        if [ "$cfg_auto" = 1 ]; then
            rm -f "$VPS_LAST" 2>/dev/null
            if acquire_lock; then
                load_config
                write_state checking 0 0 ""
                init_applied
                ALLOW_VPS=1
                run_check
                log_line "manual check result state=$RESULT_STATE ip=$cfg_ip port=$cfg_port applied=$APPLIED"
                release_lock
            fi
            start_daemon
        fi
        print_status
        ;;
    boot-start)
        ensure_data
        load_config
        if [ "$cfg_auto" = 1 ]; then
            start_daemon
        else
            if is_proxy_set; then apply_off >/dev/null 2>&1; fi
            write_state manual_off 0 0 ""
        fi
        ;;
    start-daemon)
        start_daemon
        ;;
    stop-daemon)
        stop_daemon
        ;;
    restart-daemon)
        ensure_data
        load_config
        stop_daemon
        if [ "$cfg_auto" = 1 ]; then start_daemon; fi
        ;;
    *)
        print_error unknown_action
        exit 2
        ;;
esac
exit 0
