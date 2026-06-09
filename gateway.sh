#!/system/bin/sh

# ==============================================================================
# 透明网关核心控制脚本 (gateway.sh)
# 适用系统: Android (已 Root, 支持 HyperOS 3.0 / Android 15+)
# ==============================================================================

# 配置变量
DAEMON_PID_FILE="/data/local/tmp/gateway_daemon.pid"
LOG_FILE="/data/local/tmp/gateway.log"
PREF_ID=500

log_msg() {
    local time_str=$(date "+%Y-%m-%d %H:%M:%S")
    echo "[$time_str] $1" >> "$LOG_FILE"
    echo "$1"
}

# 动态获取活动的网卡及参数
detect_network() {
    # 1. 强开移动数据网络（双网共存）
    settings put global mobile_data_always_on 1 >/dev/null 2>&1

    # 2. 识别 Wi-Fi 网卡
    # 动态抓取活动 Wi-Fi 网卡名称（通常是 wlan0，AP模式下可能是 ap0）
    WIFI_NIC=$(ip -4 route show | grep -E "wlan|ap" | awk '{print $5}' | head -n 1)
    [ -z "$WIFI_NIC" ] && WIFI_NIC="wlan0"

    # 获取 Wi-Fi 网段 IP 和掩码（如 192.168.31.100/24）
    WIFI_IP_INFO=$(ip -4 addr show dev "$WIFI_NIC" 2>/dev/null | grep "inet" | head -n 1 | awk '{print $2}')
    
    if [ ! -z "$WIFI_IP_INFO" ]; then
        # 提取 Wi-Fi 分配的 IP
        WIFI_IP=$(echo "$WIFI_IP_INFO" | cut -d'/' -f1)
        # 提取掩码位并计算局域网段
        MASK_PART=$(echo "$WIFI_IP_INFO" | cut -d'/' -f2)
        SUBNET=$(echo "$WIFI_IP" | cut -d'.' -f1-3)".0/$MASK_PART"
    else
        WIFI_IP=""
        SUBNET="192.168.0.0/16" # 默认回退值
    fi

    # 3. 识别 5G 移动网卡
    # 寻找非 Wi-Fi、非本地环回的活动出口网卡
    CELL_NIC=$(ip -4 route show | grep -v "$WIFI_NIC" | grep -v "lo" | awk '/default dev/{print $5}' | head -n 1)
    if [ -z "$CELL_NIC" ]; then
        # 备用方法：根据网卡命名规范匹配
        CELL_NIC=$(ip link show | grep -E "rmnet|ccmni|usb" | grep "UP" | awk '{print $2}' | cut -d':' -f1 | head -n 1)
    fi
    [ -z "$CELL_NIC" ] && CELL_NIC="rmnet_data0" # 默认回退值

    # 获取 5G 数据网络 IP
    CELL_IP=$(ip -4 addr show dev "$CELL_NIC" 2>/dev/null | grep "inet" | head -n 1 | awk '{print $2}' | cut -d'/' -f1)

    # 4. 获取 5G 路由表 ID
    # 寻找包含 5G 网卡默认路由的路由表
    TABLE_ID=$(ip route show table all | grep "default dev $CELL_NIC" | grep -oE "table [0-9]+" | awk '{print $2}' | head -n 1)
    if [ -z "$TABLE_ID" ]; then
        # 备用方法：寻找任何引用了 5G 网卡的路由表
        TABLE_ID=$(ip route show table all | grep "$CELL_NIC" | grep -oE "table [0-9]+" | awk '{print $2}' | head -n 1)
    fi
    [ -z "$TABLE_ID" ] && TABLE_ID="1008" # 默认回退值
}

# 开启内核转发与防火墙配置
apply_rules() {
    detect_network
    
    log_msg "--- 开启透明网关配置 ---"
    log_msg "局域网卡: $WIFI_NIC (IP: $WIFI_IP)"
    log_msg "局域网段: $SUBNET"
    log_msg "蜂窝数据卡: $CELL_NIC (IP: $CELL_IP)"
    log_msg "蜂窝路由表 ID: $TABLE_ID"

    # 开启 IPv4 内核转发
    echo 1 > /proc/sys/net/ipv4/ip_forward

    # 注入 iptables 规则 (先清理，防止重复注入)
    iptables -t nat -D POSTROUTING -o "$CELL_NIC" -j MASQUERADE 2>/dev/null
    iptables -D FORWARD -i "$WIFI_NIC" -o "$CELL_NIC" -j ACCEPT 2>/dev/null
    iptables -D FORWARD -i "$CELL_NIC" -o "$WIFI_NIC" -m state --state RELATED,ESTABLISHED -j ACCEPT 2>/dev/null

    iptables -t nat -A POSTROUTING -o "$CELL_NIC" -j MASQUERADE
    iptables -A FORWARD -i "$WIFI_NIC" -o "$CELL_NIC" -j ACCEPT
    iptables -A FORWARD -i "$CELL_NIC" -o "$WIFI_NIC" -m state --state RELATED,ESTABLISHED -j ACCEPT

    # 注入策略路由 ip rule (先清理，防止重复注入)
    ip rule del from "$SUBNET" table "$TABLE_ID" pref "$PREF_ID" 2>/dev/null
    ip rule add from "$SUBNET" table "$TABLE_ID" pref "$PREF_ID"

    log_msg "转发规则注入完毕！"
}

# 清理防火墙与路由规则
clean_rules() {
    detect_network
    log_msg "--- 开始清理透明网关规则 ---"

    # 关闭内核转发
    echo 0 > /proc/sys/net/ipv4/ip_forward

    # 删除 iptables 规则
    iptables -t nat -D POSTROUTING -o "$CELL_NIC" -j MASQUERADE 2>/dev/null
    iptables -D FORWARD -i "$WIFI_NIC" -o "$CELL_NIC" -j ACCEPT 2>/dev/null
    iptables -D FORWARD -i "$CELL_NIC" -o "$WIFI_NIC" -m state --state RELATED,ESTABLISHED -j ACCEPT 2>/dev/null

    # 删除策略路由 rule
    # 循环删除所有匹配前缀和路由表的规则，直到删净
    while ip rule show | grep -q "from $SUBNET lookup $TABLE_ID"; do
        ip rule del from "$SUBNET" table "$TABLE_ID" pref "$PREF_ID" 2>/dev/null
    done
    
    # 兼容没有指定 pref 时的备份清理
    ip rule del from "$SUBNET" table "$TABLE_ID" 2>/dev/null

    log_msg "规则清理完毕，系统网络已恢复默认状态。"
}

# 守护进程：防止 netd 重置规则（支持动态接口适配）
run_watchdog() {
    log_msg "防冲刷守护进程启动成功 [PID: $$]"

    while true; do
        # 动态探测当前最新的网络状态，适配 Wi-Fi 断连、切换以及蜂窝卡 IP 变动
        detect_network

        # 如果关键网卡未就绪，则等待下一次循环
        if [ -z "$WIFI_NIC" ] || [ -z "$CELL_NIC" ] || [ -z "$TABLE_ID" ]; then
            sleep 5
            continue
        fi

        # 1. 检查内核转发开关
        local fwd_val=$(cat /proc/sys/net/ipv4/ip_forward)
        if [ "$fwd_val" != "1" ]; then
            log_msg "检测到 ip_forward 状态异常 ($fwd_val)，重新设置为 1"
            echo 1 > /proc/sys/net/ipv4/ip_forward
        fi

        # 2. 检查 iptables 规则
        if ! iptables -t nat -C POSTROUTING -o "$CELL_NIC" -j MASQUERADE >/dev/null 2>&1; then
            log_msg "检测到 iptables nat 规则 ($CELL_NIC) 丢失，重新注入..."
            iptables -t nat -D POSTROUTING -o "$CELL_NIC" -j MASQUERADE 2>/dev/null
            iptables -t nat -A POSTROUTING -o "$CELL_NIC" -j MASQUERADE
        fi

        if ! iptables -C FORWARD -i "$WIFI_NIC" -o "$CELL_NIC" -j ACCEPT >/dev/null 2>&1; then
            log_msg "检测到 iptables forward 规则 ($WIFI_NIC -> $CELL_NIC) 丢失，重新注入..."
            iptables -D FORWARD -i "$WIFI_NIC" -o "$CELL_NIC" -j ACCEPT 2>/dev/null
            iptables -D FORWARD -i "$CELL_NIC" -o "$WIFI_NIC" -m state --state RELATED,ESTABLISHED -j ACCEPT 2>/dev/null
            
            iptables -A FORWARD -i "$WIFI_NIC" -o "$CELL_NIC" -j ACCEPT
            iptables -A FORWARD -i "$CELL_NIC" -o "$WIFI_NIC" -m state --state RELATED,ESTABLISHED -j ACCEPT
        fi

        # 3. 检查 ip rule 策略路由
        if ! ip rule show | grep -q "from $SUBNET lookup $TABLE_ID"; then
            log_msg "检测到 ip rule 策略路由 ($SUBNET -> Table $TABLE_ID) 丢失，重新注入..."
            ip rule del from "$SUBNET" table "$TABLE_ID" pref "$PREF_ID" 2>/dev/null
            ip rule add from "$SUBNET" table "$TABLE_ID" pref "$PREF_ID"
        fi

        sleep 5
    done
}

# 检查进程是否真实存活
is_daemon_alive() {
    if [ -f "$DAEMON_PID_FILE" ]; then
        local pid=$(cat "$DAEMON_PID_FILE")
        if [ ! -z "$pid" ] && kill -0 "$pid" 2>/dev/null; then
            return 0
        fi
    fi
    return 1
}

# 命令分发
case "$1" in
    start)
        if is_daemon_alive; then
            echo "透明网关及守护进程已在运行 [PID: $(cat $DAEMON_PID_FILE)]，无需重复启动。"
            exit 0
        fi

        # 配置并注入规则
        apply_rules

        # 启动后台守护进程 (改用无参数调用，依赖内部动态检测)
        sh "$0" watchdog >> "$LOG_FILE" 2>&1 &
        echo $! > "$DAEMON_PID_FILE"
        echo "透明网关启动成功！守护进程 PID: $(cat $DAEMON_PID_FILE)"
        ;;
        
    stop)
        # 杀掉守护进程
        if [ -f "$DAEMON_PID_FILE" ]; then
            local pid=$(cat "$DAEMON_PID_FILE")
            if [ ! -z "$pid" ] && kill -0 "$pid" 2>/dev/null; then
                kill -9 "$pid" 2>/dev/null
                log_msg "已终止守护进程 [PID: $pid]"
            fi
            rm -f "$DAEMON_PID_FILE"
        fi

        # 清理网络规则
        clean_rules
        ;;
        
    watchdog)
        # 仅限内部调用，运行守护循环
        run_watchdog "$2" "$3" "$4" "$5"
        ;;
        
    status)
        detect_network
        echo "=== 透明网关运行状态 ==="
        if is_daemon_alive; then
            echo "守护进程状态: [正在运行] PID: $(cat $DAEMON_PID_FILE)"
        else
            echo "守护进程状态: [未运行]"
        fi
        echo "内核转发开关 (ip_forward): $(cat /proc/sys/net/ipv4/ip_forward)"
        echo "局域网网卡: $WIFI_NIC (IP: $WIFI_IP)"
        echo "局域网段: $SUBNET"
        echo "5G移动网卡: $CELL_NIC (IP: $CELL_IP)"
        echo "5G路由表ID: $TABLE_ID"
        
        # 统计活动局域网客户端（扫描 ARP 缓存中处于 REACHABLE/DELAY 状态的 IP，排除本地）
        echo "--- 活动内网客户端 ---"
        local clients=$(ip neigh show dev "$WIFI_NIC" | grep -E "REACHABLE|DELAY|STALE" | awk '{print $1}')
        if [ -z "$clients" ]; then
            echo "无活动连接设备"
        else
            echo "$clients"
        fi
        ;;

    status_json)
        # 专为 Web UI CGI 接口输出的 JSON 格式
        detect_network
        
        # 判断守护进程状态
        local active="false"
        local daemon_pid="null"
        if is_daemon_alive; then
            active="true"
            daemon_pid=$(cat "$DAEMON_PID_FILE")
        fi

        # 获取活动客户端数
        local client_count=$(ip neigh show dev "$WIFI_NIC" | grep -E "REACHABLE|DELAY|STALE" | wc -l)
        local ip_forward_val=$(cat /proc/sys/net/ipv4/ip_forward)

        # 检查规则是否配置正确
        local rule_ok="false"
        if ip rule show | grep -q "from $SUBNET lookup $TABLE_ID" && iptables -t nat -C POSTROUTING -o "$CELL_NIC" -j MASQUERADE >/dev/null 2>&1; then
            rule_ok="true"
        fi

        # 获取系统负载与时间
        local uptime_str=$(uptime | cut -d',' -f1 | awk '{print $3" "$4}')
        
        # 构造 JSON
        echo "{"
        echo "  \"status\": \"success\","
        echo "  \"active\": $active,"
        echo "  \"daemon_pid\": $daemon_pid,"
        echo "  \"ip_forward\": $ip_forward_val,"
        echo "  \"rule_ok\": $rule_ok,"
        echo "  \"wifi_nic\": \"$WIFI_NIC\","
        echo "  \"wifi_ip\": \"$WIFI_IP\","
        echo "  \"subnet\": \"$SUBNET\","
        echo "  \"cell_nic\": \"$CELL_NIC\","
        echo "  \"cell_ip\": \"$CELL_IP\","
        echo "  \"table_id\": \"$TABLE_ID\","
        echo "  \"client_count\": $client_count"
        echo "}"
        ;;
        
    *)
        echo "用法: $0 {start|stop|status|status_json}"
        exit 1
        ;;
esac
