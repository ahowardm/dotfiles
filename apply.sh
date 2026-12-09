#!/bin/bash
# Aplica la configuracion de los dotfiles: enlaces (stow), apps por defecto,
# servicios y archivos de sistema.
#
# Se puede ejecutar cuantas veces se quiera: revisa cada cosa y solo cambia (y
# pide sudo para) lo que falte. Usar despues de un git pull o de agregar algo
# nuevo aqui. install.sh lo llama al final de una instalacion desde cero.

set -euo pipefail
cd "$(dirname "$0")"

CHANGES=0
changed() {
    echo "  -> $*"
    CHANGES=$((CHANGES + 1))
}
section() { echo "== $*"; }

# Habilita y arranca servicios del sistema que no lo esten.
enable_system() {
    local u
    for u in "$@"; do
        if ! systemctl is-enabled -q "$u" 2>/dev/null || ! systemctl is-active -q "$u"; then
            sudo systemctl enable --now "$u"
            changed "habilitado $u"
        fi
    done
}

enable_user() {
    local u
    for u in "$@"; do
        if ! systemctl --user is-enabled -q "$u" 2>/dev/null || ! systemctl --user is-active -q "$u"; then
            systemctl --user enable --now "$u"
            changed "habilitado $u (usuario)"
        fi
    done
}

mask_system() {
    local u
    for u in "$@"; do
        if [ "$(systemctl is-enabled "$u" 2>/dev/null)" != masked ]; then
            sudo systemctl mask "$u"
            changed "enmascarado $u"
        fi
    done
}

# Escribe un archivo de sistema con el contenido de stdin, solo si cambia.
# Devuelve 0 si lo escribio (para encadenar un reload) y 1 si ya estaba igual.
write_root_file() { # $1: destino, $2: permisos (default 644)
    local dest="$1" tmp
    tmp=$(mktemp)
    cat >"$tmp"
    if cmp -s "$tmp" "$dest"; then
        rm -f "$tmp"
        return 1
    fi
    sudo install -D -m "${2:-644}" "$tmp" "$dest"
    rm -f "$tmp"
    changed "escrito $dest"
}

section "Enlaces (stow)"
# El paquete systemd antes se instalaba en ~/user por una ruta mal armada en el
# repo; se quita ese enlace viejo si existe.
if [ -L "$HOME/user" ] && [[ "$(readlink "$HOME/user")" == *dotfiles/systemd/user ]]; then
    rm "$HOME/user"
    changed "quitado enlace viejo ~/user"
fi
for pkg in hypr mise waybar starship nvim yazi applications; do
    stow "$pkg"
done
# --no-folding: ~/.config/systemd/user queda como carpeta real y solo los
# archivos son enlaces. Si no, systemctl --user enable escribiria sus enlaces
# (default.target.wants) dentro del repo.
stow --no-folding systemd

section "Apps por defecto"
# Enlaces whatsapp:// (wa.me, api.whatsapp.com) -> WhatsApp Web como app de Brave
if [ "$(xdg-mime query default x-scheme-handler/whatsapp)" != whatsapp-link.desktop ]; then
    xdg-mime default whatsapp-link.desktop x-scheme-handler/whatsapp
    changed "whatsapp:// -> whatsapp-link.desktop"
fi

section "Servicios de usuario"
systemctl --user daemon-reload
enable_user battery-alert.timer

section "Servicios del sistema"
enable_system bluetooth.service tlp.service docker.socket cups.socket avahi-daemon.service
mask_system systemd-rfkill.service systemd-rfkill.socket
if ! id -nG "$USER" | tr ' ' '\n' | grep -qx docker; then
    sudo usermod -aG docker "$USER"
    changed "$USER agregado al grupo docker (requiere volver a iniciar sesion)"
fi

section "Red"
# Desactivar WiFi power save para evitar cortes intermitentes
if write_root_file /etc/NetworkManager/conf.d/wifi-powersave.conf <<'EOF'
[connection]
wifi.powersave = 2
EOF
then
    NM_RESTART=1
fi

# Evitar falsos conflictos de IP cuando wifi y ethernet quedan en la misma subred (ARP flux).
# Con el default arp_ignore=0, wlan0 responde el ARP probe de la IP del cable y NetworkManager
# desmonta IPv4 del cable en cada renovacion DHCP, botando la ruta default al wifi.
if write_root_file /etc/sysctl.d/99-arp-flux.conf <<'EOF'
net.ipv4.conf.all.arp_ignore = 1
net.ipv4.conf.all.arp_announce = 2
EOF
then
    sudo sysctl --system >/dev/null
fi

# NetworkManager en vez de iwd
if systemctl is-enabled -q iwd 2>/dev/null || systemctl is-active -q iwd; then
    sudo systemctl disable --now iwd
    changed "deshabilitado iwd"
fi
enable_system NetworkManager
# Solo se reinicia si cambio su configuracion: reiniciar corta la conexion.
if [ -n "${NM_RESTART:-}" ]; then
    sudo systemctl restart NetworkManager
    changed "reiniciado NetworkManager"
fi

# Dominio regulatorio de Chile para desbloquear txpower a 20 dBm
if ! iw reg get | grep -q '^country CL'; then
    sudo iw reg set CL
    changed "dominio regulatorio wifi: CL"
fi

section "Impresoras"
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

section "Energia"
# Permitir cerrar la tapa del laptop con dock/monitor externo sin suspender
if grep -q '^#HandleLidSwitchDocked=ignore' /etc/systemd/logind.conf; then
    sudo sed -i 's/^#HandleLidSwitchDocked=ignore/HandleLidSwitchDocked=ignore/' /etc/systemd/logind.conf
    changed "HandleLidSwitchDocked=ignore en logind.conf (aplica al reiniciar)"
fi

echo
if [ "$CHANGES" -eq 0 ]; then
    echo "Todo al dia, no habia nada que aplicar."
else
    echo "Listo: $CHANGES cambio(s) aplicado(s)."
fi
