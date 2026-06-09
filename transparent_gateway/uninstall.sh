#!/system/bin/sh
# uninstall.sh - 卸载模块时清理规则
MODDIR=${0%/*}

if [ -f "$MODDIR/gateway.sh" ]; then
    sh "$MODDIR/gateway.sh" stop
fi

pkill -f "httpd -p 0.0.0.0:8080 -h $MODDIR/webui" 2>/dev/null
