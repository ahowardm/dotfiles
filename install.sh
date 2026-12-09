#!/bin/bash

# Detiene el script si algo falla
set -e

# Instalar yay
if !command -v yay &>/dev/null; then
  echo "Instalando yay"
  rm -rf /tmp/yay
  git clone https://aur.archlinux.org/yay.git /tmp/yay
  cd /tmp/yay
  makepkg -si --noconfirm
  cd -
fi

echo "Actualizando mirrorlist"
sudo pacman -S --needed --noconfirm reflector

sudo install -d /etc/xdg/reflector
sudo tee /etc/xdg/reflector/reflector.conf >/dev/null <<'EOF'
--verbose
--country Chile,Brazil
--protocol https
--latest 20
--sort rate
--save /etc/pacman.d/mirrorlist
EOF

# Genera la mirrorlist ahora usando la misma config que usará el timer
sudo systemctl start reflector.service

# Ahora sí, actualiza con mirrors nuevos
sudo pacman -Syyu --noconfirm

echo "Instalando paquetes pacman"
sudo pacman -S --needed --noconfirm - <pacman-pkgs.txt
yay -S --needed --noconfirm - <aur-pkgs.txt

if ! command -v sentry-cli &>/dev/null; then
  echo "Instalando sentry-cli"
  curl -fsS https://cli.sentry.dev/install | sh
fi

echo "Configurando dotfiles"
stow hypr
stow mise
stow waybar
stow systemd
stow starship
stow nvim
stow applications
# Enlaces whatsapp:// (wa.me, api.whatsapp.com) -> WhatsApp Web como app de Brave
xdg-mime default whatsapp-link.desktop x-scheme-handler/whatsapp

systemctl --user enable --now battery-alert.timer
sudo systemctl enable --now bluetooth.service
./network.sh
sudo systemctl enable --now tlp.service
sudo systemctl enable --now docker.socket
sudo systemctl enable --now cups.socket
# Backend de CUPS que localiza impresoras por MAC (macsocket://aa-bb-cc-dd-ee-ff)
sudo install -m 755 cups/macsocket /usr/lib/cups/backend/macsocket
sudo systemctl enable --now avahi-daemon.service
# Resolver nombres .local (impresoras por mDNS)
if ! grep -q mdns_minimal /etc/nsswitch.conf; then
  sudo sed -i 's/^hosts: mymachines /hosts: mymachines mdns_minimal [NOTFOUND=return] /' /etc/nsswitch.conf
fi
sudo usermod -aG docker "$USER"
sudo systemctl mask systemd-rfkill.service
sudo systemctl mask systemd-rfkill.socket

# Timer semanal (usa reflector.conf)
sudo systemctl enable --now reflector.timer

# Permitir cerrar la tapa del laptop con dock/monitor externo sin suspender
sudo sed -i 's/#HandleLidSwitchDocked=ignore/HandleLidSwitchDocked=ignore/' /etc/systemd/logind.conf
