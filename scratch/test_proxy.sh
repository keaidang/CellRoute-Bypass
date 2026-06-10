#!/system/bin/sh
# test_proxy.sh - 手机端自动化代理功能测试脚本
# 运行环境: Android (Root)

TEST_DIR="/data/local/tmp"
SB_BIN="$TEST_DIR/sing-box"
CFG_FILE="$TEST_DIR/sing-box-test.json"
LOG_FILE="$TEST_DIR/sing-box-test.log"
PID_FILE="$TEST_DIR/sing-box-test.pid"
SOCKS5_PORT=10800
HTTP_PORT=10870

log_msg() {
    echo "[TEST] $1"
}

# 1. 识别可用网络接口
detect_network() {
    WIFI_NIC=$(ip -4 addr show | grep -E "wlan|ap" | grep "inet" | awk '{print $NF}' | head -n 1)
    CELL_NIC=$(ip -4 addr show | grep -E "rmnet|ccmni|usb" | grep "inet" | awk '{print $NF}' | cut -d'@' -f1 | head -n 1)
    
    if [ -z "$CELL_NIC" ]; then
        # 兜底：如果没开蜂窝数据，绑定到 WIFI (wlan0) 进行连通性测试
        BIND_NIC="$WIFI_NIC"
        log_msg "未检测到活动的蜂窝数据网卡，测试出站将绑定到 Wi-Fi 网卡: $BIND_NIC"
    else
        BIND_NIC="$CELL_NIC"
        log_msg "检测到蜂窝数据网卡: $CELL_NIC，测试出站将绑定到此网卡"
    fi
}

# 2. 生成临时测试配置文件 (包含 DNS 节点以避免 Android 本地解析失败)
generate_config() {
    log_msg "生成 sing-box 配置文件..."
    cat <<EOF > "$CFG_FILE"
{
  "log": {
    "level": "info",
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
      "listen_port": $SOCKS5_PORT
    },
    {
      "type": "http",
      "tag": "http-in",
      "listen": "0.0.0.0",
      "listen_port": $HTTP_PORT
    }
  ],
  "outbounds": [
    {
      "type": "direct",
      "tag": "direct-out",
      "bind_interface": "$BIND_NIC"
    }
  ]
}
EOF
}

# 3. 运行代理服务
start_proxy() {
    log_msg "启动 sing-box 测试服务..."
    if [ ! -f "$SB_BIN" ]; then
        log_msg "错误: 未找到 sing-box 二进制文件 $SB_BIN"
        exit 1
    fi
    chmod 755 "$SB_BIN"
    
    # 后台运行
    "$SB_BIN" run -c "$CFG_FILE" > "$LOG_FILE" 2>&1 &
    local pid=$!
    echo $pid > "$PID_FILE"
    
    sleep 2
    if kill -0 $pid 2>/dev/null; then
        log_msg "sing-box 启动成功，PID: $pid"
    else
        log_msg "错误: sing-box 启动失败，查看日志:"
        cat "$LOG_FILE"
        exit 1
    fi
}

# 4. 初始化 iptables 测试规则
setup_iptables() {
    log_msg "注入 iptables 流量统计测试规则..."
    iptables -N gateway_PROXY_TEST 2>/dev/null
    iptables -F gateway_PROXY_TEST
    
    # 注入上传/下载规则
    iptables -A gateway_PROXY_TEST -p tcp --dport $SOCKS5_PORT
    iptables -A gateway_PROXY_TEST -p tcp --sport $SOCKS5_PORT
    iptables -A gateway_PROXY_TEST -p tcp --dport $HTTP_PORT
    iptables -A gateway_PROXY_TEST -p tcp --sport $HTTP_PORT
    
    iptables -I INPUT 1 -j gateway_PROXY_TEST
    iptables -I OUTPUT 1 -j gateway_PROXY_TEST
}

# 5. 测试代理连通性
test_connectivity() {
    log_msg "测试 SOCKS5 代理连通性 (目标: baidu.com)..."
    local socks_code=$(curl -s -o /dev/null -w "%{http_code}" -x "socks5h://127.0.0.1:$SOCKS5_PORT" https://www.baidu.com --connect-timeout 5)
    log_msg "SOCKS5 连通性测试 HTTP 返回码: $socks_code"
    
    log_msg "测试 HTTP 代理连通性 (目标: baidu.com)..."
    local http_code=$(curl -s -o /dev/null -w "%{http_code}" -x "http://127.0.0.1:$HTTP_PORT" https://www.baidu.com --connect-timeout 5)
    log_msg "HTTP 连通性测试 HTTP 返回码: $http_code"
    
    if [ "$socks_code" = "200" ] || [ "$socks_code" = "301" ] || [ "$socks_code" = "302" ]; then
        log_msg "代理连通性测试 [通过]"
    else
        log_msg "警告: 连通性测试未返回正常代码"
    fi
}

# 6. 测试流量计数与流速
test_traffic_counting() {
    log_msg "开始多次请求 baidu.com 产生流量以测试流量统计..."
    
    # 记录下载前流量
    local bytes_before=$(iptables -vnL gateway_PROXY_TEST -x | awk '/spt:10800/ {print $2}')
    [ -z "$bytes_before" ] && bytes_before=0
    log_msg "下载前 SOCKS5 端口下行字节数: $bytes_before B"
    
    local time_start=$(date +%s)
    
    # 请求 baidu.com 5 次以产生流量
    for i in 1 2 3 4 5; do
        curl -s -x "socks5h://127.0.0.1:$SOCKS5_PORT" "https://www.baidu.com" > /dev/null
        sleep 0.2
    done
    
    local time_end=$(date +%s)
    local time_diff=$((time_end - time_start))
    [ $time_diff -le 0 ] && time_diff=1
    
    # 记录下载后流量
    local bytes_after=$(iptables -vnL gateway_PROXY_TEST -x | awk '/spt:10800/ {print $2}')
    [ -z "$bytes_after" ] && bytes_after=0
    log_msg "下载后 SOCKS5 端口下行字节数: $bytes_after B"
    
    local downloaded=$((bytes_after - bytes_before))
    local speed=$((downloaded / time_diff))
    
    log_msg "本次下载流量: $downloaded Bytes (~$((downloaded/1024)) KB)"
    log_msg "平均流速: $speed B/s (~$((speed/1024)) KB/s)"
    
    if [ $downloaded -gt 1000 ]; then
        log_msg "流量统计与计数测试 [通过]"
    else
        log_msg "错误: 计数流量过低 ($downloaded Bytes)，测试 [失败]"
    fi
}

# 7. 测试 netstat 提取客户端 IP
test_client_detection() {
    log_msg "测试连接客户端 IP 识别..."
    # 保持 stdin 打开，让 nc 模拟连接保持 3 秒
    sleep 3 | nc 127.0.0.1 $SOCKS5_PORT >/dev/null 2>&1 &
    local nc_pid=$!
    sleep 0.5
    
    local clients=$(netstat -nt 2>/dev/null | awk -v p1="$SOCKS5_PORT" -v p2="$HTTP_PORT" '$4 ~ ":"p1"$" || $4 ~ ":"p2"$" {print $5}' | sed -E 's/::ffff://g; s/:[0-9]+$//' | sort -u)
    
    log_msg "检测到的活动客户端 IP:"
    echo "$clients"
    
    kill -9 $nc_pid 2>/dev/null
    
    if echo "$clients" | grep -q "127.0.0.1"; then
        log_msg "客户端 IP 检测测试 [通过]"
    else
        log_msg "错误: 未检测到模拟连接，测试 [失败]"
    fi
}

# 8. 测试 Cloudflare API 出站连通性
test_cloudflare_connectivity() {
    log_msg "测试 Cloudflare API 连通性 (绑定接口: $BIND_NIC)..."
    local cf_code=$(curl --interface "$BIND_NIC" -s -o /dev/null -w "%{http_code}" https://api.cloudflare.com/client/v4/ips --connect-timeout 5)
    log_msg "Cloudflare API 出站测试 HTTP 返回码: $cf_code"
    
    if [ "$cf_code" = "200" ]; then
        log_msg "Cloudflare API 蜂窝/物理出站测试 [通过]"
    else
        log_msg "警告: Cloudflare API 出站测试未返回 200 (若手机无网络服务，此属正常)"
    fi
}

# 9. 清理工作
cleanup() {
    log_msg "开始清理测试环境..."
    
    # 终止进程
    if [ -f "$PID_FILE" ]; then
        local pid=$(cat "$PID_FILE")
        if [ ! -z "$pid" ]; then
            kill -9 "$pid" 2>/dev/null
            log_msg "已终止 sing-box 进程 [PID: $pid]"
        fi
        rm -f "$PID_FILE"
    fi
    
    # 清理 iptables
    iptables -D INPUT -j gateway_PROXY_TEST 2>/dev/null
    iptables -D OUTPUT -j gateway_PROXY_TEST 2>/dev/null
    iptables -F gateway_PROXY_TEST 2>/dev/null
    iptables -X gateway_PROXY_TEST 2>/dev/null
    log_msg "已清理 iptables 测试规则"
    
    # 打印 log 文件内容以供调试
    if [ -f "$LOG_FILE" ]; then
        echo "=== sing-box 运行日志 ==="
        cat "$LOG_FILE"
        echo "========================="
    fi
    
    # 清理临时文件
    rm -f "$CFG_FILE"
    rm -f "$LOG_FILE"
    log_msg "测试清理完毕。"
}

# 主执行流程
trap cleanup EXIT INT TERM

detect_network
generate_config
start_proxy
setup_iptables
test_connectivity
test_traffic_counting
test_client_detection
test_cloudflare_connectivity
