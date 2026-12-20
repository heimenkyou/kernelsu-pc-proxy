#!/system/bin/sh
# KernelSU 模块公共函数：配置、状态、代理探测与开关、VPS IP 同步。

MODDIR="${MODDIR:-/data/adb/modules/pc_proxy}"
DATA=/data/adb/pc_proxy
CONF="$DATA/config.conf"
STATE="$DATA/state"
LOG="$DATA/daemon.log"
PIDFILE="$DATA/daemon.pid"
LOCKDIR="$DATA/lock"
VPS_LAST="$DATA/vps_last"

DEFAULT_IP=192.168.1.100
DEFAULT_PORT=7897
TERMUX_HOME=/data/data/com.termux/files/home
TERMUX_PREFIX=/data/data/com.termux/files/usr
CHECK_URL=http://connect.rom.miui.com/generate_204
API_TOKEN_FILE="$DATA/read_token"
API_URL_FILE="$DATA/api_url"
VPS_SYNC_INTERVAL=60

# Termux 的 curl/ssh 依赖自己的库与配置目录，只在这两个命令上提供 Termux 环境；
# 不能全局设置 LD_LIBRARY_PATH 或把 Termux bin 放在 PATH 前面，否则 /system/bin/settings 等系统程序会加载错库。
export PATH=/system/bin:/system/xbin:/vendor/bin
unset http_proxy https_proxy HTTP_PROXY HTTPS_PROXY all_proxy ALL_PROXY no_proxy NO_PROXY

SETTINGS=/system/bin/settings
IP_BIN=/system/bin/ip
DUMPSYS=/system/bin/dumpsys

CURL_BIN=""
[ -x "$TERMUX_PREFIX/bin/curl" ] && CURL_BIN="$TERMUX_PREFIX/bin/curl"
if [ -z "$CURL_BIN" ]; then
    CURL_BIN=$(command -v curl 2>/dev/null)
fi

run_curl() {
    if [ "$CURL_BIN" = "$TERMUX_PREFIX/bin/curl" ]; then
        HOME="$TERMUX_HOME" PREFIX="$TERMUX_PREFIX" LD_LIBRARY_PATH="$TERMUX_PREFIX/lib" \
            PATH="$TERMUX_PREFIX/bin:/system/bin:/system/xbin" "$CURL_BIN" "$@"
    else
        "$CURL_BIN" "$@"
    fi
}

ensure_data() {
    mkdir -p "$DATA" 2>/dev/null
    if [ ! -f "$CONF" ]; then
        save_config_file "$DEFAULT_IP" "$DEFAULT_PORT" 1 1
    fi
}

is_ipv4() {
    local old_ifs octet n
    case "$1" in
        ''|*[!0-9.]*|.*|*.|*..*) return 1 ;;
    esac
    old_ifs=$IFS
    IFS=.
    set -- $1
    IFS=$old_ifs
    [ "$#" -eq 4 ] || return 1
    for octet in "$@"; do
        case "$octet" in
            ''|*[!0-9]*) return 1 ;;
        esac
        [ "${#octet}" -le 3 ] || return 1
        while [ "${octet#0}" != "$octet" ]; do
            octet=${octet#0}
        done
        [ -z "$octet" ] && octet=0
        [ "$octet" -le 255 ] || return 1
    done
    return 0
}

is_port() {
    case "$1" in
        0*|'') return 1 ;;
        *[!0-9]*) return 1 ;;
    esac
    [ "${#1}" -le 5 ] || return 1
    [ "$1" -ge 1 ] && [ "$1" -le 65535 ]
}

load_config() {
    local k v
    cfg_ip="$DEFAULT_IP"
    cfg_port="$DEFAULT_PORT"
    cfg_sync=1
    cfg_auto=1
    [ -f "$CONF" ] || return 0
    while IFS='=' read -r k v; do
        case "$k" in
            ip)
                if is_ipv4 "$v"; then cfg_ip="$v"; fi
                ;;
            port)
                if is_port "$v"; then cfg_port="$v"; fi
                ;;
            sync)
                if [ "$v" = 0 ] || [ "$v" = 1 ]; then cfg_sync="$v"; fi
                ;;
            auto)
                if [ "$v" = 0 ] || [ "$v" = 1 ]; then cfg_auto="$v"; fi
                ;;
        esac
    done < "$CONF"
}

save_config_file() {
    local ip="$1" port="$2" sync="$3" auto="$4" tmp
    mkdir -p "$DATA" 2>/dev/null
    tmp="$CONF.tmp.$$"
    printf 'ip=%s\nport=%s\nsync=%s\nauto=%s\n' "$ip" "$port" "$sync" "$auto" > "$tmp" || return 1
    chmod 600 "$tmp" 2>/dev/null
    mv -f "$tmp" "$CONF" || return 1
    return 0
}

write_state() {
    local st="$1" lat="$2" pon="$3" err="$4" tmp
    mkdir -p "$DATA" 2>/dev/null
    tmp="$STATE.tmp.$$"
    printf 'state=%s\nlatency=%s\nproxy_on=%s\nerror=%s\nlast_check=%s\n' \
        "$st" "$lat" "$pon" "$err" "$(date +%s)" > "$tmp" || return 1
    chmod 600 "$tmp" 2>/dev/null
    mv -f "$tmp" "$STATE" || return 1
    return 0
}

read_state() {
    local k v
    st_state=""
    st_latency=0
    st_proxy_on=0
    st_error=""
    st_last_check=0
    [ -f "$STATE" ] || return 0
    while IFS='=' read -r k v; do
        case "$k" in
            state) st_state="$v" ;;
            latency)
                case "$v" in ''|*[!0-9]*) ;; *) st_latency="$v" ;; esac
                ;;
            proxy_on)
                if [ "$v" = 1 ]; then st_proxy_on=1; else st_proxy_on=0; fi
                ;;
            error) st_error="$v" ;;
            last_check)
                case "$v" in ''|*[!0-9]*) ;; *) st_last_check="$v" ;; esac
                ;;
        esac
    done < "$STATE"
}

acquire_lock() {
    local i=0 owner
    mkdir -p "$DATA" 2>/dev/null
    while [ "$i" -lt 80 ]; do
        if mkdir "$LOCKDIR" 2>/dev/null; then
            echo $$ > "$LOCKDIR/pid"
            return 0
        fi
        owner=$(cat "$LOCKDIR/pid" 2>/dev/null)
        case "$owner" in
            ''|*[!0-9]*) ;;
            *)
                if ! kill -0 "$owner" 2>/dev/null; then
                    rm -rf "$LOCKDIR" 2>/dev/null
                    continue
                fi
                ;;
        esac
        sleep 0.1 2>/dev/null || sleep 1
        i=$((i + 1))
    done
    return 1
}

release_lock() {
    rm -rf "$LOCKDIR" 2>/dev/null
}

daemon_running() {
    local pid
    [ -f "$PIDFILE" ] || return 1
    pid=$(cat "$PIDFILE" 2>/dev/null)
    case "$pid" in ''|*[!0-9]*) return 1 ;; esac
    kill -0 "$pid" 2>/dev/null
}

start_daemon() {
    ensure_data
    load_config
    [ "$cfg_auto" = 1 ] || return 0
    daemon_running && return 0
    rm -f "$PIDFILE" 2>/dev/null
    nohup sh "$MODDIR/scripts/daemon.sh" >> "$LOG" 2>&1 < /dev/null &
    echo $! > "$PIDFILE"
    return 0
}

stop_daemon() {
    local pid
    if [ -f "$PIDFILE" ]; then
        pid=$(cat "$PIDFILE" 2>/dev/null)
        case "$pid" in
            ''|*[!0-9]*) ;;
            *)
                kill "$pid" 2>/dev/null
                sleep 0.2 2>/dev/null
                kill -9 "$pid" 2>/dev/null
                ;;
        esac
        rm -f "$PIDFILE" 2>/dev/null
    fi
}

log_line() {
    local sz
    echo "$(date '+%m-%d %H:%M:%S') $*" >> "$LOG" 2>/dev/null
    sz=$(wc -c < "$LOG" 2>/dev/null)
    case "$sz" in
        ''|*[!0-9]*) ;;
        *)
            if [ "$sz" -gt 65536 ]; then
                tail -n 200 "$LOG" > "$LOG.tmp" 2>/dev/null && mv -f "$LOG.tmp" "$LOG" 2>/dev/null
            fi
            ;;
    esac
}

get_global_proxy() {
    "$SETTINGS" get global http_proxy 2>/dev/null | tr -d '\r' | head -n 1
}

is_proxy_set() {
    local v
    v=$(get_global_proxy)
    case "$v" in
        ''|null|':0') return 1 ;;
        *) return 0 ;;
    esac
}

apply_on() {
    local ip="$1" port="$2" v
    "$SETTINGS" put global global_http_proxy_host "$ip" >/dev/null 2>&1 || return 1
    "$SETTINGS" put global global_http_proxy_port "$port" >/dev/null 2>&1 || return 1
    "$SETTINGS" put global http_proxy "$ip:$port" >/dev/null 2>&1 || return 1
    v=$(get_global_proxy)
    [ "$v" = "$ip:$port" ]
}

apply_off() {
    "$SETTINGS" put global http_proxy :0 >/dev/null 2>&1
    "$SETTINGS" put global global_http_proxy_host '' >/dev/null 2>&1
    "$SETTINGS" put global global_http_proxy_port 0 >/dev/null 2>&1
    "$SETTINGS" put global global_http_proxy_exclusion_list '' >/dev/null 2>&1
    "$SETTINGS" put global global_proxy_pac_url '' >/dev/null 2>&1
    ! is_proxy_set
}

ms_from_time() {
    local t="$1" sec frac
    case "$t" in
        ''|*[!0-9.]*) echo 0; return ;;
    esac
    sec=${t%%.*}
    if [ "$sec" = "$t" ]; then
        frac=0
    else
        frac=${t#*.}
    fi
    frac="${frac}000"
    frac=${frac%"${frac#???}"}
    while [ "${frac#0}" != "$frac" ]; do
        frac=${frac#0}
    done
    [ -z "$frac" ] && frac=0
    [ -z "$sec" ] && sec=0
    echo $((sec * 1000 + frac))
}

probe_proxy() {
    local ip="$1" port="$2" out rc code tim
    [ -n "$CURL_BIN" ] || return 1
    out=$(run_curl -sS -x "http://$ip:$port" --connect-timeout 2 --max-time 4 \
        -o /dev/null -w '%{http_code} %{time_total}' "$CHECK_URL" 2>/dev/null)
    rc=$?
    code=${out%% *}
    tim=${out#* }
    PROBE_LAT=$(ms_from_time "$tim")
    if [ "$rc" -eq 0 ]; then
        case "$code" in
            2??|3??) return 0 ;;
        esac
    fi
    return 1
}

wifi_active() {
    "$IP_BIN" -4 addr show wlan0 2>/dev/null | grep -q 'inet '
}

screen_on() {
    local b
    b=$(cat /sys/class/backlight/panel0-backlight/brightness 2>/dev/null)
    case "$b" in
        ''|*[!0-9]*) return 0 ;;
    esac
    [ "$b" -gt 0 ]
}

get_api_url() {
    local url
    url=$(cat "$API_URL_FILE" 2>/dev/null | tr -d '\r\n')
    case "$url" in
        https://*) printf '%s' "$url" ;;
        *) return 1 ;;
    esac
}

fetch_vps_ip() {
    local token url ip
    [ -n "$CURL_BIN" ] || return 1
    token=$(cat "$API_TOKEN_FILE" 2>/dev/null | tr -d '\r\n')
    [ -n "$token" ] || return 1
    url=$(get_api_url) || return 1
    ip=$(run_curl -4 -fsS --connect-timeout 3 --max-time 5 \
        -H "X-Pc-Token: $token" "$url" 2>/dev/null | head -n 1 | tr -d '\r ')
    is_ipv4 "$ip" || return 1
    printf '%s' "$ip"
}

maybe_sync_ip() {
    local last now ip
    now=$(date +%s)
    last=$(cat "$VPS_LAST" 2>/dev/null)
    case "$last" in ''|*[!0-9]*) last=0 ;; esac
    if [ $((now - last)) -lt "$VPS_SYNC_INTERVAL" ]; then
        return 1
    fi
    echo "$now" > "$VPS_LAST" 2>/dev/null
    ip=$(fetch_vps_ip) || {
        log_line "api fetch failed"
        return 1
    }
    [ -n "$ip" ] && [ "$ip" != "$cfg_ip" ] || return 1
    save_config_file "$ip" "$cfg_port" "$cfg_sync" "$cfg_auto" || return 1
    cfg_ip="$ip"
    printf '%s' "$ip"
}

# 执行一次检测并按结果更新系统代理与状态文件。
# 调用方需持有锁，并维护 APPLIED（当前全局代理是否已开启）。
# 结果写入 RESULT_STATE / RESULT_LAT / RESULT_APPLIED。
run_check() {
    local newip
    load_config
    APPLIED="${APPLIED:-0}"
    ALLOW_VPS="${ALLOW_VPS:-1}"

    if [ "$cfg_auto" != 1 ]; then
        if [ "$APPLIED" = 1 ]; then
            if apply_off; then
                APPLIED=0
            else
                RESULT_STATE=apply_failed
                RESULT_LAT=0
                RESULT_APPLIED=1
                write_state apply_failed 0 1 apply_failed
                return 1
            fi
        fi
        RESULT_STATE=manual_off
        RESULT_LAT=0
        RESULT_APPLIED=0
        write_state manual_off 0 0 ""
        return 0
    fi

    if ! wifi_active; then
        if [ "$APPLIED" = 1 ]; then
            if apply_off; then
                APPLIED=0
            else
                RESULT_STATE=apply_failed
                RESULT_LAT=0
                RESULT_APPLIED=1
                write_state apply_failed 0 1 apply_failed
                return 1
            fi
        fi
        RESULT_STATE=nowifi
        RESULT_LAT=0
        RESULT_APPLIED=0
        write_state nowifi 0 0 ""
        return 0
    fi

    if probe_proxy "$cfg_ip" "$cfg_port"; then
        if [ "$APPLIED" != 1 ]; then
            if apply_on "$cfg_ip" "$cfg_port"; then
                APPLIED=1
            else
                RESULT_STATE=apply_failed
                RESULT_LAT=0
                RESULT_APPLIED=0
                write_state apply_failed 0 0 apply_failed
                return 1
            fi
        fi
        RESULT_STATE=connected
        RESULT_LAT="$PROBE_LAT"
        RESULT_APPLIED=1
        write_state connected "$RESULT_LAT" 1 ""
        return 0
    fi

    # 探测失败：先立刻关闭全局代理，避免手机断网，再尝试从 VPS 同步最新 IP。
    if [ "$APPLIED" = 1 ]; then
        if apply_off; then
            APPLIED=0
        else
            RESULT_STATE=apply_failed
            RESULT_LAT=0
            RESULT_APPLIED=1
            write_state apply_failed 0 1 apply_failed
            return 1
        fi
    fi
    RESULT_STATE=unavailable
    RESULT_LAT=0
    RESULT_APPLIED=0
    write_state unavailable 0 0 ""

    if [ "$cfg_sync" = 1 ] && [ "$ALLOW_VPS" = 1 ]; then
        newip=$(maybe_sync_ip)
        if [ -n "$newip" ]; then
            cfg_ip="$newip"
            if probe_proxy "$cfg_ip" "$cfg_port"; then
                if apply_on "$cfg_ip" "$cfg_port"; then
                    APPLIED=1
                    RESULT_STATE=connected
                    RESULT_LAT="$PROBE_LAT"
                    RESULT_APPLIED=1
                    write_state connected "$RESULT_LAT" 1 ""
                    log_line "vps ip updated to $cfg_ip port $cfg_port"
                    return 0
                else
                    RESULT_STATE=apply_failed
                    RESULT_LAT=0
                    RESULT_APPLIED=0
                    write_state apply_failed 0 0 apply_failed
                    return 1
                fi
            fi
        fi
    fi
    return 0
}

print_status() {
    local d=0 err st lat pon lc
    load_config
    read_state
    daemon_running && d=1
    st="${st_state:-checking}"
    lat="${st_latency:-0}"
    pon="${st_proxy_on:-0}"
    lc="${st_last_check:-0}"
    err=$(printf '%s' "$st_error" | tr -cd 'A-Za-z0-9_')
    printf '{"ok":true,"auto":%s,"ip":"%s","port":%s,"sync":%s,"state":"%s","latency":%s,"last_check":%s,"proxy_on":%s,"daemon":%s,"error":"%s"}\n' \
        "$cfg_auto" "$cfg_ip" "$cfg_port" "$cfg_sync" "$st" "$lat" "$lc" "$pon" "$d" "$err"
}

print_error() {
    printf '{"ok":false,"error":"%s"}\n' "$(printf '%s' "$1" | tr -cd 'A-Za-z0-9_')"
}

wifi_manual_proxy() {
    local block
    block=$("$DUMPSYS" connectivity 2>/dev/null | grep -m 1 -E 'NetworkAgentInfo\{.*(WIFI|wlan)')
    [ -n "$block" ] || return 0
    printf '%s' "$block" | sed -n 's/.*HttpProxy: \[\([^]]*\)\] \([0-9][0-9]*\).*/\1:\2/p' | head -n 1
}
