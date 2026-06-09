#!/system/bin/sh

# ==============================================================================
# 透明网关核心控制脚本 (gateway.sh)
# 适用系统: Android (已 Root, 支持 HyperOS 3.0 / Android 15+)
# ==============================================================================

# 核心配置文件路径 (自动识别运行脚本所在目录)
MODDIR=$(dirname $(realpath "$0"))
CONFIG_FILE="$MODDIR/gateway.conf"
ORIG_SETTINGS_FILE="$MODDIR/gateway_orig_settings.conf"
DAEMON_PID_FILE="$MODDIR/gateway_daemon.pid"
LOG_FILE="$MODDIR/gateway.log"
PREF_ID=500

# 默认设置参数 (可通过 Web UI 更改写入 config 文件)
FORCE_MOBILE_DATA_ALWAYS_ON=1
DISABLE_CAPTIVE_PORTAL=1
WIFI_NIC_OVERRIDE=""
CELL_NIC_OVERRIDE=""
TABLE_ID_OVERRIDE=""
SUBNET_OVERRIDE=""

# 加载用户持久化配置 (如果存在)
[ -f "$CONFIG_FILE" ] && . "$CONFIG_FILE"

log_msg() {
    local time_str=$(date "+%Y-%m-%d %H:%M:%S")
    echo "[$time_str] $1" >> "$LOG_FILE"
    echo "$1"
}

# 动态获取/用户指定活动的网卡及网络参数
detect_network() {
    # 1. 识别 Wi-Fi 网卡
    if [ ! -z "$WIFI_NIC_OVERRIDE" ]; then
        WIFI_NIC="$WIFI_NIC_OVERRIDE"
    else
        WIFI_NIC=$(ip -4 addr show | grep -E "wlan|ap" | grep "inet" | awk '{print $NF}' | head -n 1)
        if [ -z "$WIFI_NIC" ]; then
            WIFI_NIC=$(ip -4 route show | grep -E "wlan|ap" | grep -v "kernel" | awk '{print $3}' | head -n 1)
        fi
        [ -z "$WIFI_NIC" ] && WIFI_NIC="wlan0"
    fi

    # 获取 Wi-Fi 网段 IP
    WIFI_IP=$(ip -4 addr show dev "$WIFI_NIC" 2>/dev/null | grep "inet" | head -n 1 | awk '{print $2}' | cut -d'/' -f1)

    # 2. 识别 Wi-Fi 局域网段
    if [ ! -z "$SUBNET_OVERRIDE" ]; then
        SUBNET="$SUBNET_OVERRIDE"
    else
        WIFI_IP_INFO=$(ip -4 addr show dev "$WIFI_NIC" 2>/dev/null | grep "inet" | head -n 1 | awk '{print $2}')
        if [ ! -z "$WIFI_IP_INFO" ]; then
            MASK_PART=$(echo "$WIFI_IP_INFO" | cut -d'/' -f2)
            if [ ! -z "$WIFI_IP" ]; then
                SUBNET=$(echo "$WIFI_IP" | cut -d'.' -f1-3)".0/$MASK_PART"
            else
                SUBNET="192.168.0.0/16"
            fi
        else
            SUBNET="192.168.0.0/16" # 默认回退值
        fi
    fi

    # 3. 识别 5G 移动网卡
    if [ ! -z "$CELL_NIC_OVERRIDE" ]; then
        CELL_NIC="$CELL_NIC_OVERRIDE"
    else
        CELL_NIC=$(ip -4 addr show | grep -E "rmnet|ccmni|usb" | grep "inet" | awk '{print $NF}' | cut -d'@' -f1 | head -n 1)
        if [ -z "$CELL_NIC" ]; then
            CELL_NIC=$(ip -4 route show | grep -v "$WIFI_NIC" | grep -v "lo" | awk '/default dev/{print $5}' | head -n 1)
        fi
        if [ -z "$CELL_NIC" ]; then
            CELL_NIC=$(ip link show | grep -E "rmnet|ccmni|usb" | grep "UP" | awk '{print $2}' | cut -d':' -f1 | cut -d'@' -f1 | head -n 1)
        fi
    fi
    [ -z "$CELL_NIC" ] && CELL_NIC="rmnet_data0" # 默认回退值

    # 获取 5G 数据网络 IP
    CELL_IP=$(ip -4 addr show dev "$CELL_NIC" 2>/dev/null | grep "inet" | head -n 1 | awk '{print $2}' | cut -d'/' -f1)

    # 4. 获取 5G 路由表 ID
    if [ ! -z "$TABLE_ID_OVERRIDE" ]; then
        TABLE_ID="$TABLE_ID_OVERRIDE"
    else
        TABLE_ID=$(ip route show table all | grep "default" | grep "dev $CELL_NIC" | grep -oE "table [a-zA-Z0-9_-]+" | awk '{print $2}' | head -n 1)
        if [ -z "$TABLE_ID" ]; then
            TABLE_ID=$(ip route show table all | grep "$CELL_NIC" | grep -oE "table [a-zA-Z0-9_-]+" | awk '{print $2}' | head -n 1)
        fi
        [ -z "$TABLE_ID" ] && TABLE_ID="$CELL_NIC"
    fi
}

# 开启内核转发与防火墙配置
apply_rules() {
    detect_network
    
    log_msg "--- 开启透明网关配置 ---"
    log_msg "局域网卡: $WIFI_NIC (IP: $WIFI_IP)"
    log_msg "局域网段: $SUBNET"
    log_msg "蜂窝数据卡: $CELL_NIC (IP: $CELL_IP)"
    log_msg "蜂窝路由表 ID: $TABLE_ID"

    # 1. 备份系统原始网络设置，以便退出时还原 (防止覆盖真正的原始值)
    if [ ! -f "$ORIG_SETTINGS_FILE" ]; then
        local orig_always_on=$(settings get global mobile_data_always_on)
        local orig_mobile_data=$(settings get global mobile_data)
        local orig_cp_mode=$(settings get global captive_portal_mode)
        local orig_cp_enabled=$(settings get global captive_portal_detection_enabled)
        
        [ "$orig_always_on" = "null" ] && orig_always_on="0"
        [ "$orig_mobile_data" = "null" ] && orig_mobile_data="1"
        [ "$orig_cp_mode" = "null" ] && orig_cp_mode="1"
        [ "$orig_cp_enabled" = "null" ] && orig_cp_enabled="1"

        echo "ORIG_ALWAYS_ON=$orig_always_on" > "$ORIG_SETTINGS_FILE"
        echo "ORIG_MOBILE_DATA=$orig_mobile_data" >> "$ORIG_SETTINGS_FILE"
        echo "ORIG_CP_MODE=$orig_cp_mode" >> "$ORIG_SETTINGS_FILE"
        echo "ORIG_CP_ENABLED=$orig_cp_enabled" >> "$ORIG_SETTINGS_FILE"
        log_msg "已备份系统原始网络配置。"
    fi

    # 2. 根据用户配置强开双网共存及强制关闭 Captive Portal 检测 (确保连上未登录的 Wi-Fi 不断开)
    if [ "$FORCE_MOBILE_DATA_ALWAYS_ON" = "1" ]; then
        log_msg "强制启用双网并发 (总是保持数据连通)"
        settings put global mobile_data_always_on 1 >/dev/null 2>&1
        settings put global mobile_data 1 >/dev/null 2>&1
    fi
    
    if [ "$DISABLE_CAPTIVE_PORTAL" = "1" ]; then
        log_msg "禁用 Captive Portal 强制门户检测 (防止 WiFi 因为未登录断连)"
        settings put global captive_portal_mode 0 >/dev/null 2>&1
        settings put global captive_portal_detection_enabled 0 >/dev/null 2>&1
    fi

    # 3. 开启 IPv4 内核转发
    echo 1 > /proc/sys/net/ipv4/ip_forward

    # 4. 注入 iptables 规则 (先清理，防止重复注入)
    iptables -t nat -D POSTROUTING -o "$CELL_NIC" -j MASQUERADE 2>/dev/null
    iptables -D FORWARD -i "$WIFI_NIC" -o "$CELL_NIC" -j ACCEPT 2>/dev/null
    iptables -D FORWARD -i "$CELL_NIC" -o "$WIFI_NIC" -m state --state RELATED,ESTABLISHED -j ACCEPT 2>/dev/null
    iptables -D FORWARD -i "$WIFI_NIC" -j gateway_FORWARD 2>/dev/null
    iptables -F gateway_FORWARD 2>/dev/null
    iptables -X gateway_FORWARD 2>/dev/null

    iptables -N gateway_FORWARD 2>/dev/null
    iptables -I FORWARD 1 -i "$WIFI_NIC" -j gateway_FORWARD
    iptables -t nat -I POSTROUTING 1 -o "$CELL_NIC" -j MASQUERADE
    iptables -I FORWARD 2 -i "$WIFI_NIC" -o "$CELL_NIC" -j ACCEPT
    iptables -I FORWARD 3 -i "$CELL_NIC" -o "$WIFI_NIC" -m state --state RELATED,ESTABLISHED -j ACCEPT

    # 5. 注入策略路由 ip rule (先清理，防止重复注入)
    ip rule del from "$SUBNET" table "$TABLE_ID" pref "$PREF_ID" 2>/dev/null
    ip rule add from "$SUBNET" table "$TABLE_ID" pref "$PREF_ID"
    # 新增：允许回程流量和局域网间转发流量使用 Wi-Fi 路由表，避免被 Android 默认的 unreachable (pref 32000) 规则拦截
    ip rule del to "$SUBNET" table "$WIFI_NIC" pref $((PREF_ID - 1)) 2>/dev/null
    ip rule add to "$SUBNET" table "$WIFI_NIC" pref $((PREF_ID - 1))

    log_msg "转发规则及路由策略注入完毕！"
}

# 清理防火墙与路由规则并还原配置
clean_rules() {
    detect_network
    log_msg "--- 开始清理透明网关规则 ---"

    # 关闭内核转发
    echo 0 > /proc/sys/net/ipv4/ip_forward

    # 删除 iptables 规则
    iptables -t nat -D POSTROUTING -o "$CELL_NIC" -j MASQUERADE 2>/dev/null
    iptables -D FORWARD -i "$WIFI_NIC" -o "$CELL_NIC" -j ACCEPT 2>/dev/null
    iptables -D FORWARD -i "$CELL_NIC" -o "$WIFI_NIC" -m state --state RELATED,ESTABLISHED -j ACCEPT 2>/dev/null
    iptables -D FORWARD -i "$WIFI_NIC" -j gateway_FORWARD 2>/dev/null
    iptables -F gateway_FORWARD 2>/dev/null
    iptables -X gateway_FORWARD 2>/dev/null

    # 删除策略路由 rule
    while ip rule show | grep -q "from $SUBNET lookup $TABLE_ID"; do
        ip rule del from "$SUBNET" table "$TABLE_ID" pref "$PREF_ID" 2>/dev/null
    done
    ip rule del from "$SUBNET" table "$TABLE_ID" 2>/dev/null

    while ip rule show | grep -q "to $SUBNET lookup $WIFI_NIC"; do
        ip rule del to "$SUBNET" table "$WIFI_NIC" pref $((PREF_ID - 1)) 2>/dev/null
    done
    ip rule del to "$SUBNET" table "$WIFI_NIC" 2>/dev/null

    # 恢复系统原始网络设置
    if [ -f "$ORIG_SETTINGS_FILE" ]; then
        . "$ORIG_SETTINGS_FILE"
        log_msg "还原原始系统网络配置: 总是激活数据=$ORIG_ALWAYS_ON, 数据开关=$ORIG_MOBILE_DATA, 门户检测模式=$ORIG_CP_MODE, 检测使能=$ORIG_CP_ENABLED"
        settings put global mobile_data_always_on "$ORIG_ALWAYS_ON" >/dev/null 2>&1
        settings put global mobile_data "$ORIG_MOBILE_DATA" >/dev/null 2>&1
        settings put global captive_portal_mode "$ORIG_CP_MODE" >/dev/null 2>&1
        settings put global captive_portal_detection_enabled "$ORIG_CP_ENABLED" >/dev/null 2>&1
        rm -f "$ORIG_SETTINGS_FILE"
    fi

    log_msg "规则清理与系统设置还原完毕，网络已恢复默认状态。"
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
            iptables -t nat -I POSTROUTING 1 -o "$CELL_NIC" -j MASQUERADE
        fi

        if ! iptables -C FORWARD -i "$WIFI_NIC" -j gateway_FORWARD >/dev/null 2>&1; then
            iptables -D FORWARD -i "$WIFI_NIC" -j gateway_FORWARD 2>/dev/null
            iptables -N gateway_FORWARD 2>/dev/null
            iptables -I FORWARD 1 -i "$WIFI_NIC" -j gateway_FORWARD
        fi

        if ! iptables -C FORWARD -i "$WIFI_NIC" -o "$CELL_NIC" -j ACCEPT >/dev/null 2>&1; then
            log_msg "检测到 iptables forward 规则 ($WIFI_NIC -> $CELL_NIC) 丢失，重新注入..."
            iptables -D FORWARD -i "$WIFI_NIC" -o "$CELL_NIC" -j ACCEPT 2>/dev/null
            iptables -D FORWARD -i "$CELL_NIC" -o "$WIFI_NIC" -m state --state RELATED,ESTABLISHED -j ACCEPT 2>/dev/null
            
            iptables -I FORWARD 2 -i "$WIFI_NIC" -o "$CELL_NIC" -j ACCEPT
            iptables -I FORWARD 3 -i "$CELL_NIC" -o "$WIFI_NIC" -m state --state RELATED,ESTABLISHED -j ACCEPT
        fi

        # 3. 检查 ip rule 策略路由
        if ! ip rule show | grep -q "from $SUBNET lookup $TABLE_ID"; then
            log_msg "检测到 ip rule 策略路由 ($SUBNET -> Table $TABLE_ID) 丢失，重新注入..."
            ip rule del from "$SUBNET" table "$TABLE_ID" pref "$PREF_ID" 2>/dev/null
            ip rule add from "$SUBNET" table "$TABLE_ID" pref "$PREF_ID"
        fi

        if ! ip rule show | grep -q "to $SUBNET lookup $WIFI_NIC"; then
            log_msg "检测到 ip rule 目的路由 (to $SUBNET -> Table $WIFI_NIC) 丢失，重新注入..."
            ip rule del to "$SUBNET" table "$WIFI_NIC" pref $((PREF_ID - 1)) 2>/dev/null
            ip rule add to "$SUBNET" table "$WIFI_NIC" pref $((PREF_ID - 1))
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
 
        # 启动后台守护进程 (通过 trap 忽略 HUP，通过 exec 保持 PID 一致)
        (trap '' HUP; exec sh "$0" watchdog < /dev/null >> "$LOG_FILE" 2>&1) &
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
        run_watchdog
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
        
        # 统计活动局域网客户端
        echo "--- 活动内网客户端 ---"
        # 确保统计链挂载
        iptables -N gateway_FORWARD 2>/dev/null
        if ! iptables -C FORWARD -i "$WIFI_NIC" -j gateway_FORWARD >/dev/null 2>&1; then
            iptables -I FORWARD 1 -i "$WIFI_NIC" -j gateway_FORWARD
        fi
        
        # 动态添加发现的 IP 到统计链
        local raw_ips=$(ip neigh show dev "$WIFI_NIC" 2>/dev/null | awk '{print $1}' | grep '\.' | sort -u)
        for ip in $raw_ips; do
            [ -z "$ip" ] && continue
            if ! iptables -C gateway_FORWARD -s "$ip" -j RETURN >/dev/null 2>&1; then
                iptables -A gateway_FORWARD -s "$ip" -j RETURN
            fi
        done

        # 筛选出有实际转发流量 (数据包包数 > 0) 的 IP 地址
        local clients=$(iptables -vnL gateway_FORWARD 2>/dev/null | tail -n +3 | awk '$1 > 0 {print $8}' | grep -v "0.0.0.0" | sort -u)
        # 重置统计链计数器，以便下一次能准确统计出在这期间活跃的设备
        iptables -Z gateway_FORWARD >/dev/null 2>&1

        if [ -z "$clients" ]; then
            echo "无活动连接设备"
        else
            echo "$clients"
        fi
        ;;

    status_json)
        # 专为 Web UI CGI 接口输出 of the JSON 格式
        detect_network
        
        # 判断守护进程状态
        local active="false"
        local daemon_pid="null"
        if is_daemon_alive; then
            active="true"
            daemon_pid=$(cat "$DAEMON_PID_FILE")
        fi

        # 获取活动客户端列表 (仅包含有实际转发流量的 IPv4 客户端)
        iptables -N gateway_FORWARD 2>/dev/null
        if ! iptables -C FORWARD -i "$WIFI_NIC" -j gateway_FORWARD >/dev/null 2>&1; then
            iptables -I FORWARD 1 -i "$WIFI_NIC" -j gateway_FORWARD
        fi

        # 动态将邻居 IP 写入统计链
        local raw_ips=$(ip neigh show dev "$WIFI_NIC" 2>/dev/null | awk '{print $1}' | grep '\.' | sort -u)
        for ip in $raw_ips; do
            [ -z "$ip" ] && continue
            if ! iptables -C gateway_FORWARD -s "$ip" -j RETURN >/dev/null 2>&1; then
                iptables -A gateway_FORWARD -s "$ip" -j RETURN
            fi
        done

        # 筛选出包数 > 0 的 IP
        local clients=$(iptables -vnL gateway_FORWARD 2>/dev/null | tail -n +3 | awk '$1 > 0 {print $8}' | grep -v "0.0.0.0" | sort -u)
        # 重置统计链计数器，以便下一次能准确统计出在这期间活跃的设备
        iptables -Z gateway_FORWARD >/dev/null 2>&1

        local client_count=0
        local clients_json=""
        if [ ! -z "$clients" ]; then
            for ip in $clients; do
                [ -z "$ip" ] && continue
                client_count=$((client_count + 1))
                if [ -z "$clients_json" ]; then
                    clients_json="\"$ip\""
                else
                    clients_json="$clients_json, \"$ip\""
                fi
            done
        fi

        local ip_forward_val=$(cat /proc/sys/net/ipv4/ip_forward)

        # 检查规则是否配置正确
        local rule_ok="false"
        if ip rule show | grep -q "from $SUBNET lookup $TABLE_ID" && iptables -t nat -C POSTROUTING -o "$CELL_NIC" -j MASQUERADE >/dev/null 2>&1; then
            rule_ok="true"
        fi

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
        echo "  \"client_count\": $client_count,"
        echo "  \"clients\": [$clients_json],"
        echo "  \"force_mobile_data_always_on\": $FORCE_MOBILE_DATA_ALWAYS_ON,"
        echo "  \"disable_captive_portal\": $DISABLE_CAPTIVE_PORTAL,"
        echo "  \"wifi_nic_override\": \"$WIFI_NIC_OVERRIDE\","
        echo "  \"cell_nic_override\": \"$CELL_NIC_OVERRIDE\","
        echo "  \"table_id_override\": \"$TABLE_ID_OVERRIDE\","
        echo "  \"subnet_override\": \"$SUBNET_OVERRIDE\""
        echo "}"
        ;;
        
    *)
        echo "用法: $0 {start|stop|status|status_json}"
        exit 1
        ;;
esac
