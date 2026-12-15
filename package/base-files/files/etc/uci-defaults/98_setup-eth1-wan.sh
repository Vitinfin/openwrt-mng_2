#!/bin/sh

echo "============================================"
echo "Starting network setup..."
echo "============================================"

# ModemManager bearer (wwan0): default route metric 10 задаёт mng2. Ethernet — fallback metric 100.
uci set network.wan=interface
uci set network.wan.device='eth0'
uci set network.wan.proto='dhcp'
uci set network.wan.metric='100'

uci set network.wan6=interface
uci set network.wan6.device='eth0'
uci set network.wan6.proto='dhcpv6'
uci set network.wan6.metric='100'

uci del network.lan.ifname 2>/dev/null
uci del network.lan.device 2>/dev/null
uci set network.lan.device='eth1'

uci del network.ppp 2>/dev/null

# ===== Firewall =====
echo "Cleaning up WAN zones..."
WAN_ZONES=$(uci show firewall 2>/dev/null | grep "\.name='wan'" | grep "@zone\[" | cut -d'[' -f2 | cut -d']' -f1 | sort -rn)
for idx in $WAN_ZONES; do
    uci delete firewall.@zone[$idx] 2>/dev/null
done

uci add firewall zone
uci set firewall.@zone[-1].name='wan'
uci set firewall.@zone[-1].network='wan wan6'
uci set firewall.@zone[-1].input='REJECT'
uci set firewall.@zone[-1].output='ACCEPT'
uci set firewall.@zone[-1].forward='REJECT'
uci set firewall.@zone[-1].masq='1'
uci set firewall.@zone[-1].mtu_fix='1'

echo "Cleaning up forwarding rules..."
FWD_ALL=$(uci show firewall 2>/dev/null | grep "@forwarding\[" | cut -d'[' -f2 | cut -d']' -f1 | sort -rn)
for idx in $FWD_ALL; do
    uci delete firewall.@forwarding[$idx] 2>/dev/null
done

uci add firewall forwarding
uci set firewall.@forwarding[-1].src='lan'
uci set firewall.@forwarding[-1].dest='wan'
echo "Forwarding lan->wan created"

OLD_RULES=$(uci show firewall 2>/dev/null | grep "name='Allow-\(HTTP\|HTTPS\|SSH\)-from-WAN'" | cut -d'[' -f2 | cut -d']' -f1 | sort -rn)
for idx in $OLD_RULES; do
    uci delete firewall.@rule[$idx] 2>/dev/null
done

uci add firewall rule
uci set firewall.@rule[-1].name='Allow-HTTP-from-WAN'
uci set firewall.@rule[-1].src='wan'
uci set firewall.@rule[-1].dest_port='80'
uci set firewall.@rule[-1].proto='tcp'
uci set firewall.@rule[-1].target='ACCEPT'

uci add firewall rule
uci set firewall.@rule[-1].name='Allow-HTTPS-from-WAN'
uci set firewall.@rule[-1].src='wan'
uci set firewall.@rule[-1].dest_port='443'
uci set firewall.@rule[-1].proto='tcp'
uci set firewall.@rule[-1].target='ACCEPT'

uci add firewall rule
uci set firewall.@rule[-1].name='Allow-SSH-from-WAN'
uci set firewall.@rule[-1].src='wan'
uci set firewall.@rule[-1].dest_port='22'
uci set firewall.@rule[-1].proto='tcp'
uci set firewall.@rule[-1].target='ACCEPT'

uci commit network || echo "Warning: Failed to commit network"
uci commit firewall || echo "Warning: Failed to commit firewall"

# ===== IP forwarding =====
echo "Enabling IP forwarding..."
sysctl -w net.ipv4.ip_forward=1 2>/dev/null
grep -q "net.ipv4.ip_forward=1" /etc/sysctl.conf 2>/dev/null || echo "net.ipv4.ip_forward=1" >> /etc/sysctl.conf

# ===== SSH (dropbear) - настройка через UCI =====
echo "Configuring SSH (dropbear via UCI)..."
mkdir -p /etc/dropbear

[ -f /etc/dropbear/dropbear_ed25519_host_key ] || dropbearkey -t ed25519 -f /etc/dropbear/dropbear_ed25519_host_key 2>/dev/null
[ -f /etc/dropbear/dropbear_rsa_host_key ] || dropbearkey -t rsa -f /etc/dropbear/dropbear_rsa_host_key 2>/dev/null
[ -f /etc/dropbear/dropbear_ecdsa_host_key ] || dropbearkey -t ecdsa -f /etc/dropbear/dropbear_ecdsa_host_key 2>/dev/null
chmod 600 /etc/dropbear/*

# Настраиваем dropbear через UCI (стандартный способ)
uci set dropbear.@dropbear[0].rootlogin='1' 2>/dev/null
uci set dropbear.@dropbear[0].Port='22' 2>/dev/null
uci set dropbear.@dropbear[0].PasswordAuth='on' 2>/dev/null
uci set dropbear.@dropbear[0].Interface='' 2>/dev/null
uci commit dropbear 2>/dev/null

# Перезапускаем dropbear через стандартную службу
/etc/init.d/dropbear restart 2>/dev/null || echo "Warning: Failed to restart dropbear"

# ===== Перезапуск сетевых сервисов =====
echo "Restarting network services..."
sleep 2
/etc/init.d/network restart 2>/dev/null || ubus call network reload 2>/dev/null || echo "Warning: Failed to restart network"
sleep 3
fw4 reload 2>/dev/null || fw3 reload 2>/dev/null || echo "Warning: Failed to reload firewall"

# ===== Явный подъём интерфейсов =====
echo "Bringing up interfaces..."
ip link set lo up 2>/dev/null
ip link set eth0 up 2>/dev/null
ip link set eth1 up 2>/dev/null

# ===== Создаём rc.local для автозапуска CAN при каждой загрузке =====
echo "Creating /etc/rc.local for CAN auto-start..."
cat > /etc/rc.local << 'RCEOF'
#!/bin/sh

# Запуск CAN через продвинутый скрипт
/usr/bin/can-setup.sh start &

exit 0
RCEOF

chmod +x /etc/rc.local

# ===== Добавляем вызов этого скрипта в rc.local для применения настроек при каждой загрузке =====
SCRIPT_PATH=$(readlink -f "$0")
echo "Adding script call to rc.local for boot-time execution..."

# Проверяем, есть ли уже вызов скрипта в rc.local
if ! grep -q "$SCRIPT_PATH" /etc/rc.local 2>/dev/null; then
    # Добавляем вызов скрипта перед exit 0
    sed -i "/^exit 0/i\\$SCRIPT_PATH" /etc/rc.local
    echo "Script call added to rc.local"
else
    echo "Script call already exists in rc.local"
fi

echo "============================================"
echo "Setup complete."
echo "============================================"
echo "Script location: $SCRIPT_PATH"
echo "To run manually: $SCRIPT_PATH"
echo "Script will run automatically on every boot via rc.local"

# НЕ удаляем скрипт, так как он вызывается при каждой загрузке
