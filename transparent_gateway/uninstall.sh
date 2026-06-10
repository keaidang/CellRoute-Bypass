#!/system/bin/sh
# uninstall.sh - 卸载模块时清理规则
MODDIR=${0%/*}

# 1. 尝试通过 stop 流程清理和还原
if [ -f "$MODDIR/gateway.sh" ]; then
    sh "$MODDIR/gateway.sh" stop
fi

# 2. 强制恢复系统网络设置的默认值（防残留兜底）
settings put global captive_portal_mode 1 >/dev/null 2>&1
settings put global captive_portal_detection_enabled 1 >/dev/null 2>&1
settings put global mobile_data_always_on 0 >/dev/null 2>&1

# 3. 杀掉遗留的 webui httpd 进程
pkill -f "httpd -p 0.0.0.0:8080 -h $MODDIR/webui" 2>/dev/null
