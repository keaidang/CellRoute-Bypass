#!/system/bin/sh

# ==============================================================================
# CGI API 接口脚本 (api.sh)
# 部署路径: /data/local/tmp/gateway_webui/cgi-bin/api.sh
# ==============================================================================

GATEWAY_SH="/data/local/tmp/gateway.sh"
LOG_FILE="/data/local/tmp/gateway.log"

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
        # 异步启动核心网关，防止 httpd 挂起等待
        sh "$GATEWAY_SH" start >/dev/null 2>&1
        # 稍微延迟一下以获取最新状态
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
    *)
        # 默认返回状态
        sh "$GATEWAY_SH" status_json
        ;;
esac
