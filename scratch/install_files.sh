#!/system/bin/sh
cp /data/local/tmp/gateway.sh /data/adb/modules/transparent_gateway/gateway.sh
cp /data/local/tmp/index.html /data/adb/modules/transparent_gateway/webui/index.html
chmod 755 /data/adb/modules/transparent_gateway/gateway.sh
chmod 644 /data/adb/modules/transparent_gateway/webui/index.html
rm -f /data/local/tmp/gateway.sh /data/local/tmp/index.html
