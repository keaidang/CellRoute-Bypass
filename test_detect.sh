#!/system/bin/sh
WIFI_NIC=$(ip -4 addr show | grep -E "wlan|ap" | grep "inet" | awk '{print $NF}' | head -n 1)
CELL_NIC=$(ip -4 addr show | grep -E "rmnet|ccmni|usb|p2p" | grep "inet" | awk '{print $NF}' | cut -d'@' -f1 | head -n 1)
TABLE_ID=$(ip route show table all | grep "default" | grep "dev $CELL_NIC" | grep -oE "table [a-zA-Z0-9_-]+" | awk '{print $2}' | head -n 1)
[ -z "$TABLE_ID" ] && TABLE_ID=$(ip route show table all | grep "$CELL_NIC" | grep -oE "table [a-zA-Z0-9_-]+" | awk '{print $2}' | head -n 1)
[ -z "$TABLE_ID" ] && TABLE_ID="$CELL_NIC"
echo "WIFI: $WIFI_NIC"
echo "CELL: $CELL_NIC"
echo "TABLE: $TABLE_ID"
