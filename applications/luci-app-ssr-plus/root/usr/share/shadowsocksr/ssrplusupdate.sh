#!/bin/sh
/usr/bin/lua /usr/share/shadowsocksr/update.lua
sleep 2
/usr/bin/lua /usr/share/shadowsocksr/subscribe.lua
