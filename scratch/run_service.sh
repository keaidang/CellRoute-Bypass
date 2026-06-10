#!/system/bin/sh
MODDIR="/data/adb/modules/transparent_gateway"

# 寻找 busybox
BUSYBOX=""
SEARCH_PATHS="/data/adb/magisk/busybox /data/adb/ksu/bin/busybox /data/adb/ap/bin/busybox /system/xbin/busybox /system/bin/busybox"
for path in $SEARCH_PATHS; do
    if [ -x "$path" ]; then
        BUSYBOX="$path"
        break
    fi
done
[ -z "$BUSYBOX" ] && which busybox >/dev/null 2>&1 && BUSYBOX="busybox"

echo "找到 Busybox: $BUSYBOX"

# 1. 杀死旧的 web 服务
pkill -f "httpd -p 0.0.0.0:8080" 2>/dev/null
echo "已终止旧 httpd 实例"

# 2. 启动 web 服务
if [ ! -z "$BUSYBOX" ]; then
    $BUSYBOX httpd -p 0.0.0.0:8080 -h "$MODDIR/webui"
    echo "Busybox httpd 已在端口 8080 启动"
else
    echo "错误: 找不到 Busybox，无法启动 HTTPD!"
fi

# 3. 重启网关核心脚本
echo "正在重启 gateway.sh..."
sh "$MODDIR/gateway.sh" stop >/dev/null 2>&1
sleep 1
sh "$MODDIR/gateway.sh" start

echo "已全部启动。"
