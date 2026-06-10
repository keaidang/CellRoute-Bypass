#!/system/bin/sh

# ==============================================================================
# CGI API 接口脚本 (api.sh) - Magisk/KSU 模块专版
# 部署路径: /data/adb/modules/transparent_gateway/webui/cgi-bin/api.sh
# ==============================================================================

CGI_DIR=$(dirname $(realpath "$0"))
MODDIR=$(dirname $(dirname "$CGI_DIR"))
GATEWAY_SH="$MODDIR/gateway.sh"
LOG_FILE="$MODDIR/gateway.log"

# 解析 QUERY_STRING 获取 action 参数
ACTION=""
if [ ! -z "$QUERY_STRING" ]; then
    ACTION=$(echo "$QUERY_STRING" | grep -oE "action=[a-zA-Z_0-9]+" | cut -d'=' -f2)
fi

# 处理日志请求
if [ "$ACTION" = "logs" ]; then
    echo "Content-Type: text/plain; charset=utf-8"
    echo "Cache-Control: no-cache"
    echo "Connection: close"
    echo ""
    if [ -f "$LOG_FILE" ]; then
        tail -n 100 "$LOG_FILE"
    else
        echo "暂无运行日志。"
    fi
    exit 0
fi

# 处理 JSON API 请求
echo "Content-Type: application/json; charset=utf-8"
echo "Cache-Control: no-cache"
echo "Connection: close"
echo ""

# 检查核心脚本是否存在
if [ ! -f "$GATEWAY_SH" ]; then
    echo "{"
    echo "  \"status\": \"error\","
    echo "  \"message\": \"未找到核心网关脚本: $GATEWAY_SH\""
    echo "}"
    exit 0
fi

# 执行核心命令
case "$ACTION" in
    start)
        sh "$GATEWAY_SH" start >/dev/null 2>&1
        sleep 1
        sh "$GATEWAY_SH" status_json
        ;;
    stop)
        sh "$GATEWAY_SH" stop >/dev/null 2>&1
        sleep 1
        sh "$GATEWAY_SH" status_json
        ;;
    status)
        sh "$GATEWAY_SH" status_json
        ;;
    restart)
        sh "$GATEWAY_SH" stop >/dev/null 2>&1
        sleep 1
        sh "$GATEWAY_SH" start >/dev/null 2>&1
        sleep 1
        sh "$GATEWAY_SH" status_json
        ;;
    save_settings)
        # 提取并解码 URL 参数的通用辅助函数
        get_param() {
            local key="$1"
            local val=$(echo "$QUERY_STRING" | grep -oE "${key}=[^&]*" | cut -d'=' -f2)
            local decoded="${val//+/ }"
            printf '%b' "${decoded//%/\\x}"
        }

        # 1. 运行模式与基础代理配置
        MODE_VAL=$(get_param "mode")
        [ -z "$MODE_VAL" ] && MODE_VAL="nat"
        
        SOCKS5_PORT_VAL=$(get_param "socks5_port")
        [ -z "$SOCKS5_PORT_VAL" ] && SOCKS5_PORT_VAL="1080"
        
        HTTP_PORT_VAL=$(get_param "http_port")
        [ -z "$HTTP_PORT_VAL" ] && HTTP_PORT_VAL="8087"
        
        PROXY_AUTH_VAL=$(get_param "proxy_auth")
        [ -z "$PROXY_AUTH_VAL" ] && PROXY_AUTH_VAL="0"
        
        PROXY_USER_VAL=$(get_param "proxy_user")
        PROXY_PASS_VAL=$(get_param "proxy_pass")
        
        # 2. Cloudflare DDNS 配置
        CF_ENABLED_VAL=$(get_param "cf_enabled")
        [ -z "$CF_ENABLED_VAL" ] && CF_ENABLED_VAL="0"
        
        CF_DOMAIN_VAL=$(get_param "cf_domain")
        CF_ZONE_ID_VAL=$(get_param "cf_zone_id")
        CF_TOKEN_VAL=$(get_param "cf_token")

        # 3. 高级网络共存配置
        FORCE_DATA=$(get_param "force_data")
        [ -z "$FORCE_DATA" ] && FORCE_DATA="1"
        
        DISABLE_PORTAL=$(get_param "disable_portal")
        [ -z "$DISABLE_PORTAL" ] && DISABLE_PORTAL="1"
        
        WIFI_NIC_VAL=$(get_param "wifi_nic")
        CELL_NIC_VAL=$(get_param "cell_nic")
        TABLE_ID_VAL=$(get_param "table_id")
        SUBNET_VAL=$(get_param "subnet")

        # 将持久化配置写入模块所在的 gateway.conf
        cat <<EOF > "$MODDIR/gateway.conf"
MODE="${MODE_VAL}"
SOCKS5_PORT=${SOCKS5_PORT_VAL}
HTTP_PORT=${HTTP_PORT_VAL}
PROXY_AUTH=${PROXY_AUTH_VAL}
PROXY_USER="${PROXY_USER_VAL}"
PROXY_PASS="${PROXY_PASS_VAL}"
CF_ENABLED=${CF_ENABLED_VAL}
CF_DOMAIN="${CF_DOMAIN_VAL}"
CF_ZONE_ID="${CF_ZONE_ID_VAL}"
CF_TOKEN="${CF_TOKEN_VAL}"
FORCE_MOBILE_DATA_ALWAYS_ON=${FORCE_DATA}
DISABLE_CAPTIVE_PORTAL=${DISABLE_PORTAL}
WIFI_NIC_OVERRIDE="${WIFI_NIC_VAL}"
CELL_NIC_OVERRIDE="${CELL_NIC_VAL}"
TABLE_ID_OVERRIDE="${TABLE_ID_VAL}"
SUBNET_OVERRIDE="${SUBNET_VAL}"
EOF

        # 如果当前网关/代理服务守护进程正在运行，保存设置后立即热重载配置
        if [ -f "$MODDIR/gateway_daemon.pid" ]; then
            sh "$GATEWAY_SH" stop >/dev/null 2>&1
            sleep 1
            sh "$GATEWAY_SH" start >/dev/null 2>&1
            sleep 1
        fi
        
        sh "$GATEWAY_SH" status_json
        ;;
    *)
        sh "$GATEWAY_SH" status_json
        ;;
esac
