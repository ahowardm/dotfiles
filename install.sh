#!/bin/bash

# Detiene el script si algo falla
set -e

# Instalar yay
if ! command -v yay &>/dev/null; then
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
# shellcheck disable=SC2024 # la lista es del usuario, no necesita sudo
sudo pacman -S --needed --noconfirm - <pacman-pkgs.txt
yay -S --needed --noconfirm - <aur-pkgs.txt

if ! command -v sentry-cli &>/dev/null; then
  echo "Instalando sentry-cli"
  curl -fsS https://cli.sentry.dev/install | sh
fi

# Timer semanal (usa reflector.conf)
sudo systemctl enable --now reflector.timer

# Enlaces, servicios y archivos de sistema. Tambien se puede ejecutar solo,
# en cualquier momento, para aplicar cambios de configuracion.
./apply.sh
