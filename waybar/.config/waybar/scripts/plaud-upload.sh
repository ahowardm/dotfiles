#!/usr/bin/env bash
# Sube una grabacion a Plaud. Lo llama rec.sh al detener una grabacion.
#
# Uso: plaud-upload.sh <archivo.mp3>
#
# Plaud no tiene (todavia) una API oficial para subir audio a una cuenta
# personal, asi que por ahora la subida es manual: copia la ruta del archivo al
# portapapeles y ofrece abrir Plaud Web (Import audio) y la carpeta.
# Cuando exista una via automatica, se implementa en upload_api() y se cambia
# la llamada al final; rec.sh no necesita cambios.

set -euo pipefail

file="${1:?uso: $0 <archivo>}"
[ -f "$file" ] || { notify-send -a "Grabadora" -u critical "Plaud" "No existe: $file"; exit 1; }

upload_manual() {
    # La ruta queda en el portapapeles: en el selector de archivos se pega con
    # Ctrl+L, Ctrl+V.
    wl-copy -- "$file" 2>/dev/null || true

    local size action
    size=$(du -h "$file" | cut -f1)
    # --action implica --wait: notify-send imprime la accion elegida.
    action=$(notify-send -a "Grabadora" -i document-send \
        -A plaud="Abrir Plaud Web" -A folder="Abrir carpeta" \
        "Lista para subir a Plaud" \
        "$(basename "$file") ($size)"$'\n'"Ruta copiada al portapapeles" || true)

    case "$action" in
        plaud) xdg-open "https://web.plaud.ai" >/dev/null 2>&1 ;;
        # yazi necesita terminal (xdg-open no se la da): igual que SUPER+E.
        folder) ghostty -e yazi "$(dirname "$file")" >/dev/null 2>&1 ;;
    esac
}

upload_manual
