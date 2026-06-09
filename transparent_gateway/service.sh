#!/system/bin/sh
# service.sh - 开机自启动脚本
MODDIR=${0%/*}

# 等待系统引导完毕
until [ "$(getprop sys.boot_completed)" = "1" ]; do
    sleep 2
done

# 延时 10 秒等待网络服务就绪
sleep 10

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

if [ ! -z "$BUSYBOX" ]; then
    # 杀掉可能冲突的旧 httpd 服务
    pkill -f "httpd -p 0.0.0.0:8080 -h $MODDIR/webui" 2>/dev/null
    
    # 开启 httpd webui 服务
    $BUSYBOX httpd -p 0.0.0.0:8080 -h "$MODDIR/webui"
fi

# 启动透明网关
if [ -f "$MODDIR/gateway.sh" ]; then
    sh "$MODDIR/gateway.sh" start
fi
