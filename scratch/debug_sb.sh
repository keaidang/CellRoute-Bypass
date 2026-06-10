#!/system/bin/sh
cat <<EOF > /data/local/tmp/debug.json
{
  "inbounds": [
    {
      "type": "socks",
      "listen": "0.0.0.0",
      "listen_port": 10800
    }
  ],
  "outbounds": [
    {
      "type": "direct"
    }
  ]
}
EOF

echo "Running sing-box with debug.json..."
/data/local/tmp/sing-box run -c /data/local/tmp/debug.json &
PID=$!
sleep 2
echo "Active ports listening:"
netstat -ntlp 2>/dev/null || netstat -an | grep 10800
kill -9 $PID
rm -f /data/local/tmp/debug.json
echo "Done."
