#!/system/bin/sh

# ==============================================================================
# Magisk / KernelSU 开机启动加载脚本 (99_transparent_gateway.sh)
# 部署路径: /data/adb/service.d/99_transparent_gateway.sh
# ==============================================================================

# 等待系统完全引导并加载网络服务 (避免阻塞 boot 阶段，延时 10 秒)
sleep 10

# 配置路径
GATEWAY_SH="/data/local/tmp/gateway.sh"
WEBUI_DIR="/data/local/tmp/gateway_webui"
LOG_FILE="/data/local/tmp/gateway.log"

log_boot() {
    echo "[$(date "+%Y-%m-%d %H:%M:%S")] [BOOT] $1" >> "$LOG_FILE"
}

log_boot "开机脚本拉起中..."

# 1. 寻找可用的 Busybox 二进制文件
BUSYBOX=""
SEARCH_PATHS="/data/adb/magisk/busybox /data/adb/ksu/bin/busybox /data/adb/ap/bin/busybox /system/xbin/busybox /system/bin/busybox"

for path in $SEARCH_PATHS; do
    if [ -x "$path" ]; then
        BUSYBOX="$path"
        break
    fi
done

if [ -z "$BUSYBOX" ]; then
    if which busybox >/dev/null 2>&1; then
        BUSYBOX="busybox"
    fi
fi

if [ -z "$BUSYBOX" ]; then
    log_boot "错误: 系统中未找到 busybox，无法启动 Web 服务！"
else
    log_boot "使用 Busybox 路径: $BUSYBOX"
    
    # 检查 Web UI 目录是否存在
    if [ -d "$WEBUI_DIR" ]; then
        # 杀掉可能已经运行的 httpd 服务以防冲突
        pkill -f "httpd -p 0.0.0.0:8080" 2>/dev/null
        
        # 启动 httpd 服务，监听 8080 端口，根目录设为 WEBUI_DIR
        # httpd 会在后台运行，所以可以直接执行
        $BUSYBOX httpd -p 0.0.0.0:8080 -h "$WEBUI_DIR"
        
        if [ $? -eq 0 ]; then
            log_boot "Busybox Web UI 服务成功启动于端口 8080"
        else
            log_boot "错误: Web UI 服务启动失败！"
        fi
    else
        log_boot "错误: 未找到 Web UI 目录 $WEBUI_DIR"
    fi
fi

# 2. 启动核心网关服务
if [ -f "$GATEWAY_SH" ]; then
    log_boot "正在拉起核心网关进程..."
    # 异步启动核心网关，确保网络建立
    sh "$GATEWAY_SH" start >> "$LOG_FILE" 2>&1
else
    log_boot "错误: 未找到核心网关脚本 $GATEWAY_SH"
fi

log_boot "开机初始化脚本执行完毕。"
