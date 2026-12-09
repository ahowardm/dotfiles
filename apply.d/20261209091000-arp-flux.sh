# Evitar falsos conflictos de IP cuando wifi y ethernet quedan en la misma subred (ARP flux).
# Con el default arp_ignore=0, wlan0 responde el ARP probe de la IP del cable y NetworkManager
# desmonta IPv4 del cable en cada renovacion DHCP, botando la ruta default al wifi.
if write_root_file /etc/sysctl.d/99-arp-flux.conf <<'CONF'
net.ipv4.conf.all.arp_ignore = 1
net.ipv4.conf.all.arp_announce = 2
CONF
then
    sudo sysctl --system >/dev/null
fi
