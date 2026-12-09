# CUPS + descubrimiento de impresoras por mDNS
enable_system cups.socket avahi-daemon.service

# Backend de CUPS que localiza impresoras por MAC (macsocket://aa-bb-cc-dd-ee-ff)
if ! cmp -s cups/macsocket /usr/lib/cups/backend/macsocket; then
    sudo install -m 755 cups/macsocket /usr/lib/cups/backend/macsocket
    changed "instalado backend CUPS macsocket"
fi

# Resolver nombres .local (impresoras por mDNS)
if ! grep -q mdns_minimal /etc/nsswitch.conf; then
    sudo sed -i 's/^hosts: mymachines /hosts: mymachines mdns_minimal [NOTFOUND=return] /' /etc/nsswitch.conf
    changed "mdns_minimal en /etc/nsswitch.conf"
fi
