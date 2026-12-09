#!/usr/bin/env bash
# Abre enlaces whatsapp:// en WhatsApp Web como app de Brave (igual que SUPER+G).
#
# wa.me y api.whatsapp.com redirigen a whatsapp://send?phone=...&text=...,
# pensado para la app de escritorio, que no existe en Linux. Brave se lo pasa
# a xdg-open; este script queda registrado como manejador de x-scheme-handler/whatsapp
# (ver applications/.local/share/applications/whatsapp-link.desktop).
#
#   whatsapp://send?phone=569...&text=hola -> https://web.whatsapp.com/send?phone=569...&text=hola

set -euo pipefail

url="${1:-}"
rest="${url#whatsapp:}"
rest="${rest#//}"
path="${rest%%\?*}"
query=""
[[ "$rest" == *\?* ]] && query="?${rest#*\?}"

web="https://web.whatsapp.com/${path}${query}"

if [ -n "${WHATSAPP_LINK_DRY:-}" ]; then
    echo "$web"
    exit 0
fi
exec brave --app="$web"
