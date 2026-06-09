#!/system/bin/sh

# ==============================================================================
# CGI API 接口脚本 (api.sh) - Magisk/KSU 模块专版
# 部署路径: /data/adb/modules/transparent_gateway/webui/cgi-bin/api.sh
# ==============================================================================

CGI_DIR=$(dirname $(realpath "$0"))
MODDIR=$(dirname $(dirname "$CGI_DIR"))
GATEWAY_SH="$MODDIR/gateway.sh"
LOG_FILE="$MODDIR/gateway.log"

# 解析 QUERY_STRING 获取 action 参数 (例如: action=start)
ACTION=""
if [ ! -z "$QUERY_STRING" ]; then
    ACTION=$(echo "$QUERY_STRING" | grep -oE "action=[a-zA-Z_0-9]+" | cut -d'=' -f2)
fi

# 处理日志请求 (直接返回纯文本，避开 JSON 转义麻烦)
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
        # 从 QUERY_STRING 提取高级配置参数
        FORCE_DATA=$(echo "$QUERY_STRING" | grep -oE "force_data=[0-1]" | cut -d'=' -f2)
        DISABLE_PORTAL=$(echo "$QUERY_STRING" | grep -oE "disable_portal=[0-1]" | cut -d'=' -f2)
        
        WIFI_NIC_VAL=$(echo "$QUERY_STRING" | grep -oE "wifi_nic=[a-zA-Z0-9_-]*" | cut -d'=' -f2)
        CELL_NIC_VAL=$(echo "$QUERY_STRING" | grep -oE "cell_nic=[a-zA-Z0-9_-]*" | cut -d'=' -f2)
        TABLE_ID_VAL=$(echo "$QUERY_STRING" | grep -oE "table_id=[a-zA-Z0-9_-]*" | cut -d'=' -f2)
        SUBNET_VAL=$(echo "$QUERY_STRING" | grep -oE "subnet=[a-zA-Z0-9_./-]*" | cut -d'=' -f2)

        # 写入持久化配置文件 (gateway.conf - 保存在模块自身目录下)
        echo "FORCE_MOBILE_DATA_ALWAYS_ON=${FORCE_DATA:-1}" > "$MODDIR/gateway.conf"
        echo "DISABLE_CAPTIVE_PORTAL=${DISABLE_PORTAL:-1}" >> "$MODDIR/gateway.conf"
        echo "WIFI_NIC_OVERRIDE=\"${WIFI_NIC_VAL}\"" >> "$MODDIR/gateway.conf"
        echo "CELL_NIC_OVERRIDE=\"${CELL_NIC_VAL}\"" >> "$MODDIR/gateway.conf"
        echo "TABLE_ID_OVERRIDE=\"${TABLE_ID_VAL}\"" >> "$MODDIR/gateway.conf"
        echo "SUBNET_OVERRIDE=\"${SUBNET_VAL}\"" >> "$MODDIR/gateway.conf"

        # 如果当前网关处于运行状态，保存设置后立即热重载/重启网关应用配置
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
