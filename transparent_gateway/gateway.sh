#!/system/bin/sh

# ==============================================================================
# 透明网关/代理服务核心控制脚本 (gateway.sh)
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
MODE="nat"             # 运行模式: nat (路由网关) / proxy (代理服务)
SOCKS5_PORT=1080       # SOCKS5 代理端口
HTTP_PORT=8087         # HTTP 代理端口
PROXY_AUTH=0           # 代理认证: 0 (关闭) / 1 (开启)
PROXY_USER=""          # 代理用户名
PROXY_PASS=""          # 代理密码

CF_ENABLED=0           # Cloudflare DDNS: 0 (关闭) / 1 (开启)
CF_TOKEN=""            # Cloudflare API Token
CF_ZONE_ID=""          # Cloudflare Zone ID
CF_DOMAIN=""           # Cloudflare 动态解析域名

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
    # 兜底：如果检测到的路由表 ID 无效 (例如 rmnet_ipa0)，回退到 main
    if ! ip route show table "$TABLE_ID" >/dev/null 2>&1; then
        TABLE_ID="main"
    fi
}

# 开启内核转发与防火墙配置 (NAT 模式)
apply_rules() {
    detect_network
    
    log_msg "--- 开启透明网关 (NAT 路由) 模式 ---"
    log_msg "局域网卡: $WIFI_NIC (IP: $WIFI_IP)"
    log_msg "局域网段: $SUBNET"
    log_msg "蜂窝数据卡: $CELL_NIC (IP: $CELL_IP)"
    log_msg "蜂窝路由表 ID: $TABLE_ID"

    # 1. 备份系统原始网络设置
    backup_system_settings

    # 2. 内网和蜂窝网卡配置强制并发保持
    apply_network_coexistence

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
    
    ip rule del to "$SUBNET" table main pref $((PREF_ID - 1)) 2>/dev/null
    ip rule add to "$SUBNET" table main pref $((PREF_ID - 1))

    log_msg "NAT 转发规则及路由策略注入完毕！"
}

# 开启代理服务模式 (SOCKS5/HTTP)
start_proxy() {
    detect_network
    log_msg "--- 开启代理服务 (sing-box) 模式 ---"
    log_msg "局域网卡: $WIFI_NIC (IP: $WIFI_IP)"
    log_msg "蜂窝数据卡: $CELL_NIC (IP: $CELL_IP)"

    # 1. 备份系统配置并强制激活双网络
    backup_system_settings
    apply_network_coexistence

    # 2. 动态生成 sing-box 配置文件
    local sb_conf="$MODDIR/sing-box.json"
    local auth_str=""
    if [ "$PROXY_AUTH" = "1" ] && [ ! -z "$PROXY_USER" ] && [ ! -z "$PROXY_PASS" ]; then
        auth_str="\"users\": [{\"username\": \"$PROXY_USER\", \"password\": \"$PROXY_PASS\"}],"
    fi

    cat <<EOF > "$sb_conf"
{
  "log": {
    "level": "warn",
    "timestamp": true
  },
  "dns": {
    "servers": [
      {
        "tag": "ali",
        "address": "223.5.5.5",
        "detour": "direct-out"
      }
    ]
  },
  "inbounds": [
    {
      "type": "socks",
      "tag": "socks-in",
      "listen": "0.0.0.0",
      "listen_port": $SOCKS5_PORT,
      ${auth_str}
      "sniff": true
    },
    {
      "type": "http",
      "tag": "http-in",
      "listen": "0.0.0.0",
      "listen_port": $HTTP_PORT,
      ${auth_str}
      "sniff": true
    }
  ],
  "outbounds": [
    {
      "type": "direct",
      "tag": "direct-out",
      "bind_interface": "$CELL_NIC"
    }
  ]
}
EOF

    # 3. 运行 sing-box 进程
    local sb_bin="$MODDIR/bin/sing-box"
    if [ ! -f "$sb_bin" ]; then
        sb_bin="/data/local/tmp/sing-box" # 自动化测试兜底
    fi

    if [ ! -f "$sb_bin" ]; then
        log_msg "错误: 未找到 sing-box 二进制可执行文件！"
        exit 1
    fi

    chmod 755 "$sb_bin"
    pkill -f "$sb_bin run -c" 2>/dev/null

    "$sb_bin" run -c "$sb_conf" > "$MODDIR/sing-box.log" 2>&1 &
    local sb_pid=$!
    echo $sb_pid > "$MODDIR/sing-box.pid"
    
    sleep 1
    if kill -0 $sb_pid 2>/dev/null; then
        log_msg "sing-box 启动成功 [PID: $sb_pid]，监听 SOCKS5:$SOCKS5_PORT, HTTP:$HTTP_PORT"
    else
        log_msg "错误: sing-box 启动失败，请检查日志:"
        cat "$MODDIR/sing-box.log"
    fi

    # 4. 挂载流量统计 iptables 规则
    setup_proxy_iptables
}

# 停止代理服务模式
stop_proxy() {
    log_msg "停止 sing-box 代理服务..."
    if [ -f "$MODDIR/sing-box.pid" ]; then
        local pid=$(cat "$MODDIR/sing-box.pid")
        [ ! -z "$pid" ] && kill -9 "$pid" 2>/dev/null
        rm -f "$MODDIR/sing-box.pid"
    fi
    pkill -f "sing-box run -c" 2>/dev/null
    clear_proxy_iptables
    rm -f "$MODDIR/sing-box.json"
}

# 注入 iptables 统计规则链
setup_proxy_iptables() {
    iptables -N gateway_PROXY 2>/dev/null
    iptables -F gateway_PROXY
    
    # 上/下行流量统计规则挂载
    iptables -A gateway_PROXY -p tcp --dport $SOCKS5_PORT
    iptables -A gateway_PROXY -p tcp --sport $SOCKS5_PORT
    iptables -A gateway_PROXY -p tcp --dport $HTTP_PORT
    iptables -A gateway_PROXY -p tcp --sport $HTTP_PORT
    
    iptables -D INPUT -j gateway_PROXY 2>/dev/null
    iptables -I INPUT 1 -j gateway_PROXY
    iptables -D OUTPUT -j gateway_PROXY 2>/dev/null
    iptables -I OUTPUT 1 -j gateway_PROXY
}

# 清除 iptables 统计规则
clear_proxy_iptables() {
    iptables -D INPUT -j gateway_PROXY 2>/dev/null
    iptables -D OUTPUT -j gateway_PROXY 2>/dev/null
    iptables -F gateway_PROXY 2>/dev/null
    iptables -X gateway_PROXY 2>/dev/null
}

# 备份系统原始网络设置，以便退出时还原
backup_system_settings() {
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
}

# 强开双网络共存
apply_network_coexistence() {
    if [ "$FORCE_MOBILE_DATA_ALWAYS_ON" = "1" ]; then
        settings put global mobile_data_always_on 1 >/dev/null 2>&1
        settings put global mobile_data 1 >/dev/null 2>&1
    fi
    
    if [ "$DISABLE_CAPTIVE_PORTAL" = "1" ]; then
        settings put global captive_portal_mode 0 >/dev/null 2>&1
        settings put global captive_portal_detection_enabled 0 >/dev/null 2>&1
    fi
}

# 清理防火墙与路由规则并还原配置 (适用于任何模式停止)
clean_rules() {
    detect_network
    log_msg "--- 开始清理透明网关/代理服务规则 ---"

    # 关闭内核转发
    echo 0 > /proc/sys/net/ipv4/ip_forward

    # 停止代理服务
    stop_proxy

    # 删除 NAT iptables 规则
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

    while ip rule show | grep -q "to $SUBNET lookup main"; do
        ip rule del to "$SUBNET" table main pref $((PREF_ID - 1)) 2>/dev/null
    done
    ip rule del to "$SUBNET" table main 2>/dev/null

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

    # 清理缓存状态文件
    rm -f "$MODDIR/cell_public_ip.txt"
    rm -f "$MODDIR/cf_last_ip.txt"
    rm -f "$MODDIR/proxy_traffic_last.tmp"

    log_msg "清理与还原工作全部完毕。"
}

# 动态获取流量字节数并计算速率
calculate_proxy_traffic() {
    local up_bytes=0
    local down_bytes=0
    
    # 读 dport 的字节数 (上传)
    local dport_socks_bytes=$(iptables -vnL gateway_PROXY -x 2>/dev/null | awk -v p="$SOCKS5_PORT" '$10 == "dpt:"p {print $2}')
    local dport_http_bytes=$(iptables -vnL gateway_PROXY -x 2>/dev/null | awk -v p="$HTTP_PORT" '$10 == "dpt:"p {print $2}')
    [ -z "$dport_socks_bytes" ] && dport_socks_bytes=0
    [ -z "$dport_http_bytes" ] && dport_http_bytes=0
    up_bytes=$((dport_socks_bytes + dport_http_bytes))
    
    # 读 sport 的字节数 (下载)
    local sport_socks_bytes=$(iptables -vnL gateway_PROXY -x 2>/dev/null | awk -v p="$SOCKS5_PORT" '$10 == "spt:"p {print $2}')
    local sport_http_bytes=$(iptables -vnL gateway_PROXY -x 2>/dev/null | awk -v p="$HTTP_PORT" '$10 == "spt:"p {print $2}')
    [ -z "$sport_socks_bytes" ] && sport_socks_bytes=0
    [ -z "$sport_http_bytes" ] && sport_http_bytes=0
    down_bytes=$((sport_socks_bytes + sport_http_bytes))
    
    CUMULATIVE_TRAFFIC=$((up_bytes + down_bytes))
}

# Cloudflare DDNS Wi-Fi 局域网内网 IP 同步
sync_cloudflare_ddns() {
    [ "$CF_ENABLED" != "1" ] && return
    [ -z "$CF_TOKEN" ] || [ -z "$CF_ZONE_ID" ] || [ -z "$CF_DOMAIN" ] && return
    
    # 校验 Wi-Fi IP
    local current_ip="$WIFI_IP"
    [ -z "$current_ip" ] && return
    
    local last_ip=""
    [ -f "$MODDIR/cf_last_ip.txt" ] && last_ip=$(cat "$MODDIR/cf_last_ip.txt")
    
    if [ "$current_ip" = "$last_ip" ]; then
        return # 无变化免刷 API
    fi
    
    log_msg "检测到 Wi-Fi IP 改变 ($last_ip -> $current_ip)，开始 Cloudflare DDNS 更新..."
    
    # 对 Cloudflare 域名进行 DoH 解析以避开内网 DNS 污染或死锁
    local api_ip=$(curl --interface "$CELL_NIC" -s -H "accept: application/dns-json" "https://1.1.1.1/dns-query?name=api.cloudflare.com" | grep -oE '"data":"[0-9.]+"' | cut -d'"' -f4 | head -n 1)
    if [ -z "$api_ip" ]; then
        api_ip="api.cloudflare.com"
    fi
    
    # 1. 查找 DNS Record ID
    local dns_record_json=$(curl --interface "$CELL_NIC" -s -X GET \
        -H "Host: api.cloudflare.com" \
        -H "Authorization: Bearer $CF_TOKEN" \
        -H "Content-Type: application/json" \
        "https://$api_ip/client/v4/zones/$CF_ZONE_ID/dns_records?name=$CF_DOMAIN")
        
    local record_id=$(echo "$dns_record_json" | grep -oE '"id":"[a-f0-9]+"' | cut -d'"' -f4 | head -n 1)
    
    if [ -z "$record_id" ]; then
        # 记录不存在，创建记录
        local create_response=$(curl --interface "$CELL_NIC" -s -X POST \
            -H "Host: api.cloudflare.com" \
            -H "Authorization: Bearer $CF_TOKEN" \
            -H "Content-Type: application/json" \
            -d "{\"type\":\"A\",\"name\":\"$CF_DOMAIN\",\"content\":\"$current_ip\",\"ttl\":120,\"proxied\":false}" \
            "https://$api_ip/client/v4/zones/$CF_ZONE_ID/dns_records")
        if echo "$create_response" | grep -q '"success":true'; then
            log_msg "Cloudflare DDNS 记录 '$CF_DOMAIN' 创建并同步成功！"
            echo "$current_ip" > "$MODDIR/cf_last_ip.txt"
        else
            log_msg "错误: 创建 Cloudflare DDNS 记录失败: $create_response"
        fi
        return
    fi
    
    # 2. 更新已存在的记录
    local update_response=$(curl --interface "$CELL_NIC" -s -X PATCH \
        -H "Host: api.cloudflare.com" \
        -H "Authorization: Bearer $CF_TOKEN" \
        -H "Content-Type: application/json" \
        -d "{\"type\":\"A\",\"name\":\"$CF_DOMAIN\",\"content\":\"$current_ip\",\"ttl\":120,\"proxied\":false}" \
        "https://$api_ip/client/v4/zones/$CF_ZONE_ID/dns_records/$record_id")
        
    if echo "$update_response" | grep -q '"success":true'; then
        log_msg "Cloudflare DDNS 记录 '$CF_DOMAIN' 更新同步成功 -> $current_ip"
        echo "$current_ip" > "$MODDIR/cf_last_ip.txt"
    else
        log_msg "错误: 更新 Cloudflare DDNS 记录失败: $update_response"
    fi
}

# 守护进程：防重置与动态适配
run_watchdog() {
    log_msg "防冲刷守护进程启动成功 [PID: $$]"
    local cf_counter=55 # 启动后 5 秒立即刷新一次 DDNS 和公网 IP 缓存

    while true; do
        detect_network

        # 等待接口就绪
        if [ -z "$WIFI_NIC" ] || [ -z "$CELL_NIC" ]; then
            sleep 5
            continue
        fi

        if [ "$MODE" = "proxy" ]; then
            # 1. 代理服务守护
            local sb_pid="null"
            [ -f "$MODDIR/sing-box.pid" ] && sb_pid=$(cat "$MODDIR/sing-box.pid")
            if [ -z "$sb_pid" ] || ! kill -0 "$sb_pid" 2>/dev/null; then
                log_msg "检测到 sing-box 进程挂掉，重新启动中..."
                start_proxy
            fi
            
            # 2. 检查流量统计规则挂载
            if ! iptables -C INPUT -j gateway_PROXY >/dev/null 2>&1; then
                setup_proxy_iptables
            fi
        else
            # 1. NAT 模式内核转发校验
            local fwd_val=$(cat /proc/sys/net/ipv4/ip_forward)
            if [ "$fwd_val" != "1" ]; then
                echo 1 > /proc/sys/net/ipv4/ip_forward
            fi

            # 2. NAT iptables 校验
            if ! iptables -t nat -C POSTROUTING -o "$CELL_NIC" -j MASQUERADE >/dev/null 2>&1; then
                log_msg "检测到 nat 伪装规则丢失，重新注入..."
                iptables -t nat -D POSTROUTING -o "$CELL_NIC" -j MASQUERADE 2>/dev/null
                iptables -t nat -I POSTROUTING 1 -o "$CELL_NIC" -j MASQUERADE
            fi

            if ! iptables -C FORWARD -i "$WIFI_NIC" -j gateway_FORWARD >/dev/null 2>&1; then
                iptables -D FORWARD -i "$WIFI_NIC" -j gateway_FORWARD 2>/dev/null
                iptables -N gateway_FORWARD 2>/dev/null
                iptables -I FORWARD 1 -i "$WIFI_NIC" -j gateway_FORWARD
            fi

            if ! iptables -C FORWARD -i "$WIFI_NIC" -o "$CELL_NIC" -j ACCEPT >/dev/null 2>&1; then
                iptables -D FORWARD -i "$WIFI_NIC" -o "$CELL_NIC" -j ACCEPT 2>/dev/null
                iptables -D FORWARD -i "$CELL_NIC" -o "$WIFI_NIC" -m state --state RELATED,ESTABLISHED -j ACCEPT 2>/dev/null
                
                iptables -I FORWARD 2 -i "$WIFI_NIC" -o "$CELL_NIC" -j ACCEPT
                iptables -I FORWARD 3 -i "$CELL_NIC" -o "$WIFI_NIC" -m state --state RELATED,ESTABLISHED -j ACCEPT
            fi

            # 3. NAT 路由策略校验
            if ! ip rule show | grep -q "from $SUBNET lookup $TABLE_ID"; then
                ip rule del from "$SUBNET" table "$TABLE_ID" pref "$PREF_ID" 2>/dev/null
                ip rule add from "$SUBNET" table "$TABLE_ID" pref "$PREF_ID"
            fi

            if ! ip rule show | grep -q "to $SUBNET lookup main"; then
                ip rule del to "$SUBNET" table main pref $((PREF_ID - 1)) 2>/dev/null
                ip rule add to "$SUBNET" table main pref $((PREF_ID - 1))
            fi
        fi

        # 周期性后台更新公网 IP 缓存与触发 DDNS 更新 (默认 60 秒轮询)
        cf_counter=$((cf_counter + 5))
        if [ $cf_counter -ge 60 ]; then
            cf_counter=0
            # 后台运行，绝不阻塞主守护循环
            curl --interface "$CELL_NIC" -s --connect-timeout 4 https://ipinfo.io/ip > "$MODDIR/cell_public_ip.txt" 2>/dev/null &
            sync_cloudflare_ddns &
        fi

        sleep 5
    done
}

# 检查守护进程是否真实存活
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
            echo "服务守护进程已在运行 [PID: $(cat $DAEMON_PID_FILE)]，无需重复启动。"
            exit 0
        fi

        # 确保互斥启动：在启动前清除所有其他模式的可能残留 (两个模式同时只能开启一个)
        clean_rules

        # 根据配置决定启动哪种模式
        if [ "$MODE" = "proxy" ]; then
            start_proxy
        else
            apply_rules
        fi

        # 启动后台守护进程
        (trap '' HUP; exec sh "$0" watchdog < /dev/null >> "$LOG_FILE" 2>&1) &
        echo $! > "$DAEMON_PID_FILE"
        echo "服务及守护进程启动成功！守护进程 PID: $(cat $DAEMON_PID_FILE)"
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

        # 清理网络规则及代理进程
        clean_rules
        ;;
        
    watchdog)
        run_watchdog
        ;;
        
    status)
        detect_network
        echo "=== 系统运行状态 ==="
        if is_daemon_alive; then
            echo "守护进程状态: [正在运行] PID: $(cat $DAEMON_PID_FILE)"
        else
            echo "守护进程状态: [未运行]"
        fi
        echo "当前运行模式: $MODE"
        echo "局域网网卡: $WIFI_NIC (IP: $WIFI_IP)"
        echo "5G移动网卡: $CELL_NIC (IP: $CELL_IP)"
        
        if [ "$MODE" = "proxy" ]; then
            echo "SOCKS5 端口: $SOCKS5_PORT | HTTP 端口: $HTTP_PORT"
            calculate_proxy_traffic
            echo "实时速度: 上行 $UPLOAD_SPEED B/s | 下行 $DOWNLOAD_SPEED B/s"
            echo "累计流量: $CUMULATIVE_TRAFFIC 字节"
        fi
        ;;

    status_json)
        # 专为 Web UI CGI 接口输出 JSON 格式
        detect_network
        
        local active="false"
        local daemon_pid="null"
        if is_daemon_alive; then
            active="true"
            daemon_pid=$(cat "$DAEMON_PID_FILE")
        fi

        local rule_ok="false"
        if [ "$MODE" = "proxy" ]; then
            local sb_pid="null"
            [ -f "$MODDIR/sing-box.pid" ] && sb_pid=$(cat "$MODDIR/sing-box.pid")
            if [ ! -z "$sb_pid" ] && kill -0 "$sb_pid" 2>/dev/null; then
                rule_ok="true"
            fi
        else
            if ip rule show | grep -q "from $SUBNET lookup $TABLE_ID" && iptables -t nat -C POSTROUTING -o "$CELL_NIC" -j MASQUERADE >/dev/null 2>&1; then
                rule_ok="true"
            fi
        fi

        local clients_json=""
        local client_count=0
        if [ "$MODE" = "proxy" ]; then
            local clients=$(netstat -nt 2>/dev/null | awk -v p1="$SOCKS5_PORT" -v p2="$HTTP_PORT" '$4 ~ ":"p1"$" || $4 ~ ":"p2"$" {print $5}' | sed -E 's/::ffff://g; s/:[0-9]+$//' | sort -u)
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
        else
            iptables -N gateway_FORWARD 2>/dev/null
            if ! iptables -C FORWARD -i "$WIFI_NIC" -j gateway_FORWARD >/dev/null 2>&1; then
                iptables -I FORWARD 1 -i "$WIFI_NIC" -j gateway_FORWARD
            fi
            local raw_ips=$(ip neigh show dev "$WIFI_NIC" 2>/dev/null | awk '{print $1}' | grep '\.' | sort -u)
            for ip in $raw_ips; do
                [ -z "$ip" ] && continue
                if ! iptables -C gateway_FORWARD -s "$ip" -j RETURN >/dev/null 2>&1; then
                    iptables -A gateway_FORWARD -s "$ip" -j RETURN
                fi
            done
            local clients=$(iptables -vnL gateway_FORWARD 2>/dev/null | tail -n +3 | awk '$1 > 0 {print $8}' | grep -v "0.0.0.0" | sort -u)
            iptables -Z gateway_FORWARD >/dev/null 2>&1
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
        fi

        local up_speed=0
        local down_speed=0
        local total_bytes=0
        if [ "$MODE" = "proxy" ]; then
            calculate_proxy_traffic
            total_bytes=$CUMULATIVE_TRAFFIC
        fi

        local cell_public_ip="未检测"
        [ -f "$MODDIR/cell_public_ip.txt" ] && cell_public_ip=$(cat "$MODDIR/cell_public_ip.txt")
        local ddns_status="未启用"
        if [ "$CF_ENABLED" = "1" ]; then
            if [ -f "$MODDIR/cf_last_ip.txt" ]; then
                ddns_status="已同步 ($(cat $MODDIR/cf_last_ip.txt))"
            else
                ddns_status="等待同步"
            fi
        fi

        local ip_forward_val=$(cat /proc/sys/net/ipv4/ip_forward)

        # 构造 JSON
        echo "{"
        echo "  \"status\": \"success\","
        echo "  \"active\": $active,"
        echo "  \"daemon_pid\": $daemon_pid,"
        echo "  \"mode\": \"$MODE\","
        echo "  \"rule_ok\": $rule_ok,"
        echo "  \"ip_forward\": $ip_forward_val,"
        echo "  \"wifi_nic\": \"$WIFI_NIC\","
        echo "  \"wifi_ip\": \"$WIFI_IP\","
        echo "  \"subnet\": \"$SUBNET\","
        echo "  \"cell_nic\": \"$CELL_NIC\","
        echo "  \"cell_ip\": \"$CELL_IP\","
        echo "  \"cell_public_ip\": \"$cell_public_ip\","
        echo "  \"table_id\": \"$TABLE_ID\","
        echo "  \"client_count\": $client_count,"
        echo "  \"clients\": [$clients_json],"
        echo "  \"upload_speed\": $up_speed,"
        echo "  \"download_speed\": $down_speed,"
        echo "  \"cumulative_traffic\": $total_bytes,"
        echo "  \"socks5_port\": $SOCKS5_PORT,"
        echo "  \"http_port\": $HTTP_PORT,"
        echo "  \"proxy_auth\": $PROXY_AUTH,"
        echo "  \"proxy_user\": \"$PROXY_USER\","
        echo "  \"proxy_pass\": \"$PROXY_PASS\","
        echo "  \"cf_enabled\": $CF_ENABLED,"
        echo "  \"cf_domain\": \"$CF_DOMAIN\","
        echo "  \"cf_zone_id\": \"$CF_ZONE_ID\","
        echo "  \"cf_token\": \"$CF_TOKEN\","
        echo "  \"ddns_status\": \"$ddns_status\","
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
