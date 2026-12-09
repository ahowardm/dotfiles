#!/usr/bin/env bash
# Grabadora de reuniones para waybar (modulo custom/rec).
# Graba lo que suena (monitor de una salida) + el microfono con ffmpeg via
# pipewire-pulse. Las fuentes se detectan solas: la salida y el microfono que
# esta usando alguna app (ej. Meet en Brave); si ninguna, los predeterminados.
# Al detener, llama a plaud-upload.sh.
#
# Uso:
#   rec.sh toggle          -> graba o detiene (on-click)
#   rec.sh start | stop
#   rec.sh open            -> abre la carpeta de grabaciones (on-click-right)
#   rec.sh status          -> JSON para waybar (return-type: json)
#
# Solo controla el ffmpeg que lanzo el mismo (PID guardado en $STATE). Nunca
# mata otros ffmpeg.

set -euo pipefail

STATE="${XDG_RUNTIME_DIR:-/tmp}/rec"
REC_DIR="$HOME/recordings"
SCRIPTS="$HOME/.config/waybar/scripts"
SIGNAL=9   # signal del modulo custom/rec en waybar

mkdir -p "$STATE" "$REC_DIR"

refresh_waybar() { pkill -RTMIN+"$SIGNAL" waybar 2>/dev/null || true; }
notify() { notify-send -a "Grabadora" "$@" || true; }

# PID del ffmpeg propio si sigue vivo; vacio si no hay grabacion activa.
# Verifica /proc/PID/cmdline para no confundirse si el PID fue reutilizado.
rec_pid() {
    [ -f "$STATE/pid" ] && [ -f "$STATE/file" ] || return 0
    local pid file
    pid=$(<"$STATE/pid")
    file=$(<"$STATE/file")
    if [ -r "/proc/$pid/cmdline" ] &&
        tr '\0' '\n' <"/proc/$pid/cmdline" | grep -qxF "$file" &&
        tr '\0' '\n' <"/proc/$pid/cmdline" | head -1 | grep -q 'ffmpeg$'; then
        echo "$pid"
    fi
}

clear_state() { rm -f "$STATE/pid" "$STATE/file" "$STATE/start" "$STATE/sources"; }

desc_of() { # descripcion legible de una fuente pulse
    pactl -f json list sources | jq -r --arg n "$1" '.[] | select(.name==$n) | .description' | head -1
}

# Primer dispositivo en uso por alguna app, sin contar ffmpeg (Lavf...) para
# no tomar otras grabaciones como si fueran la reunion.
# $1: sink-inputs | source-outputs ; $2: campo .sink | .source ; $3: sinks | sources
device_in_use() {
    local idx
    idx=$(pactl -f json list "$1" | jq -r --arg f "$2" \
        '[.[] | select((.properties."application.name" // "") | test("^Lavf") | not) | .[$f]] | first // empty')
    [ -n "$idx" ] || return 0
    pactl -f json list "$3" | jq -r --argjson i "$idx" \
        '.[] | select(.index == $i and (.name | endswith(".monitor") | not)) | .name'
}

# Deja en SYS (monitor de la salida) y MIC las fuentes a grabar.
detect_sources() {
    local sink mic
    sink=$(device_in_use sink-inputs sink sinks)
    mic=$(device_in_use source-outputs source sources)
    SYS="${sink:-$(pactl get-default-sink)}.monitor"
    MIC="${mic:-$(pactl get-default-source)}"
}

start() {
    if [ -n "$(rec_pid)" ]; then
        notify -i dialog-information "Ya hay una grabacion en curso"
        return 0
    fi
    clear_state
    detect_sources

    # pipewire-pulse no falla con una fuente inexistente: graba la default sin
    # avisar. Por eso se valida antes de lanzar ffmpeg.
    local src
    for src in "$SYS" ${MIC:+"$MIC"}; do
        if ! pactl -f json list sources | jq -e --arg n "$src" 'any(.[]; .name == $n)' >/dev/null; then
            notify -u critical -i dialog-error "No se pudo grabar" "Fuente no disponible: $src"
            return 1
        fi
    done

    local file
    file="$REC_DIR/reunion_$(date +%Y-%m-%d_%H%M%S).mp3"

    local -a cmd=(ffmpeg -nostdin -hide_banner -loglevel warning -f pulse -i "$SYS")
    local sources
    sources="Sistema: $(desc_of "$SYS" | sed 's/^Monitor of //')"
    if [ -n "$MIC" ]; then
        cmd+=(-f pulse -i "$MIC" -filter_complex "amix=inputs=2:duration=longest:normalize=0")
        sources+=$'\n'"Microfono: $(desc_of "$MIC")"
    fi
    cmd+=(-ac 1 -ar 16000 -b:a 64k "$file")

    # setsid: ffmpeg queda en su propia sesion y sobrevive a reinicios de waybar.
    # En un script no interactivo el hijo no es lider de grupo, asi que setsid
    # hace exec y $! es el PID real de ffmpeg.
    # 9>&- : el hijo no debe heredar el lock, o lo retendria mientras graba.
    setsid "${cmd[@]}" </dev/null >"$STATE/ffmpeg.log" 2>&1 9>&- &
    local pid=$!
    echo "$pid" >"$STATE/pid"
    echo "$file" >"$STATE/file"
    date +%s >"$STATE/start"
    echo "$sources" >"$STATE/sources"

    # Si ffmpeg falla (fuente invalida, etc.) muere en el primer segundo.
    sleep 1.5
    if [ -z "$(rec_pid)" ]; then
        notify -u critical -i dialog-error "No se pudo grabar" "$(tail -n 3 "$STATE/ffmpeg.log")"
        clear_state
        rm -f "$file"
        refresh_waybar
        return 1
    fi
    notify -i media-record "Grabando" "$sources"
    refresh_waybar
}

stop() {
    local pid file
    pid=$(rec_pid)
    if [ -z "$pid" ]; then
        clear_state
        refresh_waybar
        return 0
    fi
    file=$(<"$STATE/file")

    # SIGINT hace que ffmpeg cierre el archivo correctamente (igual que 'q').
    kill -INT "$pid"
    for _ in $(seq 1 100); do
        [ -d "/proc/$pid" ] || break
        sleep 0.1
    done
    [ -d "/proc/$pid" ] && kill -KILL "$pid" 2>/dev/null || true
    clear_state
    refresh_waybar

    local dur
    dur=$(ffprobe -v error -show_entries format=duration -of csv=p=0 "$file" 2>/dev/null || true)
    [[ "$dur" =~ ^[0-9] ]] || dur=0
    dur=$(printf '%02d:%02d' $((${dur%.*} / 60)) $((${dur%.*} % 60)))
    notify -i media-playback-stop "Grabacion detenida ($dur)" "$(basename "$file")"

    # La subida puede quedar esperando una accion de la notificacion: se desacopla.
    setsid "$SCRIPTS/plaud-upload.sh" "$file" </dev/null >/dev/null 2>&1 9>&- &
}

toggle() {
    if [ -n "$(rec_pid)" ]; then stop; else start; fi
}

# yazi es una app de terminal: xdg-open lo lanza sin terminal y falla. Se abre
# igual que el atajo SUPER+E de hyprland.lua.
open_dir() { setsid ghostty -e yazi "$REC_DIR" </dev/null >/dev/null 2>&1 9>&- & }

status() {
    local pid
    pid=$(rec_pid)
    if [ -z "$pid" ]; then
        jq -nc '{text: "󰍬", class: "idle",
                 tooltip: "Grabadora\nClic: grabar la reunion\nClic derecho: abrir carpeta"}'
        return 0
    fi
    local start file elapsed size
    start=$(<"$STATE/start")
    file=$(<"$STATE/file")
    elapsed=$(($(date +%s) - start))
    if [ "$elapsed" -ge 3600 ]; then
        elapsed=$(printf '%d:%02d:%02d' $((elapsed / 3600)) $((elapsed % 3600 / 60)) $((elapsed % 60)))
    else
        elapsed=$(printf '%02d:%02d' $((elapsed / 60)) $((elapsed % 60)))
    fi
    # ffmpeg escribe en bloques de 256 KB: los primeros ~30 s el archivo pesa 0.
    size=$(du -h "$file" 2>/dev/null | cut -f1 || true)
    [ "$size" = 0 ] && size=""
    jq -nc --arg t "$elapsed" --arg f "$(basename "$file")" --arg s "$size" \
        --arg src "$(<"$STATE/sources")" \
        '{text: "● \($t)", class: "recording",
          tooltip: "\($src)\n\($f)\(if $s == "" then "" else " (\($s))" end)\nClic: detener"}'
}

cmd="${1:-status}"
shift || true

# status no toma el lock: waybar lo llama cada segundo y solo lee archivos.
if [ "$cmd" = status ]; then
    status
    exit 0
fi

# Evita carreras por doble clic: una sola accion a la vez.
exec 9>"$STATE/lock"
flock -n 9 || exit 0

case "$cmd" in
    start | stop | toggle) "$cmd" ;;
    open) open_dir ;;
    *)
        echo "uso: $0 {toggle|start|stop|open|status}" >&2
        exit 2
        ;;
esac
