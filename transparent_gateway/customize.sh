# customize.sh - Magisk/KernelSU 自定义安装脚本
SKIPUNZIP=0

ui_print "- 正在安装透明旁路由网关模块..."
ui_print "- 设置脚本可执行权限..."

chmod +x "$MODPATH/gateway.sh"
chmod +x "$MODPATH/service.sh"
chmod +x "$MODPATH/uninstall.sh"
chmod +x "$MODPATH/bin/sing-box"
chmod +x "$MODPATH/webui/cgi-bin/api.sh"

ui_print "- 安装成功！"
ui_print "- 请重启手机，WebUI 服务将默认运行在 8080 端口。"
