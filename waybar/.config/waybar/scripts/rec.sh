#!/usr/bin/env bash
# Grabadora de reuniones para waybar (modulo custom/rec).
# Graba el audio del sistema (monitor de una salida) y opcionalmente un
# microfono con ffmpeg via pipewire-pulse. Al detener, llama a plaud-upload.sh.
#
# Uso:
#   rec.sh toggle          -> graba (preguntando fuentes) o detiene (on-click)
#   rec.sh start [modo]    -> ambos | sistema (automatico) | elegir (default:
#                             lista parlantes y micros con medidor de actividad)
#   rec.sh stop            -> detiene y lanza la subida
#   rec.sh menu            -> menu de walker con todas las acciones (on-click-right)
#   rec.sh status          -> JSON para waybar (return-type: json)
#
# Solo controla el ffmpeg que lanzo el mismo (PID guardado en $STATE). Nunca
# mata otros ffmpeg.

set -euo pipefail

STATE="${XDG_RUNTIME_DIR:-/tmp}/rec"
REC_DIR="$HOME/Grabaciones"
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

clear_state() { rm -f "$STATE/pid" "$STATE/file" "$STATE/start" "$STATE/sources" "$STATE"/lvl*; }

# Menu dmenu con walker. Imprime el indice elegido (vacio si se cancela).
pick() {
    local prompt="$1"
    shift
    printf '%s\n' "$@" | walker --dmenu --index -p "$prompt" 2>/dev/null || true
}

desc_of() { # descripcion legible de una fuente pulse
    pactl -f json list sources | jq -r --arg n "$1" '.[] | select(.name==$n) | .description' | head -1
}

# Barra de nivel a partir de dB (pico): -60 dB o menos = vacia, 0 dB = llena.
meter() {
    awk -v d="${1:--100}" -v w="${2:-5}" 'BEGIN {
        if (d !~ /^-?[0-9.]+$/) d = -100
        n = int((d + 60) / 60 * w + 0.5); if (n < 0) n = 0; if (n > w) n = w
        s = ""; for (i = 0; i < w; i++) s = s (i < n ? "█" : "░"); print s }'
}

# Barra de un caracter para waybar.
meter1() {
    awk -v d="${1:--100}" 'BEGIN {
        split("▁ ▂ ▃ ▄ ▅ ▆ ▇ █", c, " ")
        if (d !~ /^-?[0-9.]+$/) d = -100
        n = int((d + 60) / 60 * 8 + 0.5); if (n < 1) n = 1; if (n > 8) n = 8
        print c[n] }'
}

# Mide el pico (dB) de cada fuente durante 1 s, todas en paralelo.
# Entrada: nombres de fuentes por stdin. Salida: "dB<TAB>nombre" por linea.
measure() {
    local dir="$STATE/measure" n i=0
    rm -rf "$dir"; mkdir -p "$dir"
    local -a names=()
    while IFS= read -r n; do
        names+=("$n")
        ffmpeg -nostdin -hide_banner -f pulse -i "$n" -t 1 -af volumedetect -f null - 2>&1 9>&- |
            sed -n 's/.*max_volume: \(-\{0,1\}[0-9.]*\) dB.*/\1/p' >"$dir/$i" &
        i=$((i + 1))
    done
    wait
    for i in "${!names[@]}"; do
        printf '%s\t%s\n' "$(cat "$dir/$i" 2>/dev/null || true)" "${names[$i]}"
    done
}

# Apps que usan cada dispositivo, sin contar los ffmpeg propios (Lavf...).
# $1: sink-inputs | source-outputs ; $2: campo .sink | .source
# Salida JSON: {"<indice>": "Brave, Spotify", ...}
apps_by_device() {
    pactl -f json list "$1" | jq -c --arg f "$2" '
        [.[] | {d: (.[$f] | tostring), a: (.properties."application.name" // "?")}
             | select(.a | test("^Lavf") | not)]
        | group_by(.d) | map({key: .[0].d, value: ([.[].a] | unique | join(", "))})
        | from_entries'
}

# Lineas "nombre<TAB>descripcion<TAB>apps<TAB>default" de salidas o microfonos.
list_sinks() {
    local apps def
    apps=$(apps_by_device sink-inputs sink)
    def=$(pactl get-default-sink)
    pactl -f json list sinks | jq -r --argjson a "$apps" --arg def "$def" \
        '.[] | [.name, .description, ($a[.index | tostring] // ""), (if .name == $def then "1" else "" end)] | @tsv'
}
list_mics() {
    local apps def
    apps=$(apps_by_device source-outputs source)
    def=$(pactl get-default-source)
    pactl -f json list sources | jq -r --argjson a "$apps" --arg def "$def" \
        '.[] | select(.name | endswith(".monitor") | not)
         | [.name, .description, ($a[.index | tostring] // ""), (if .name == $def then "1" else "" end)] | @tsv'
}

# Fuentes automaticas: la salida/mic que esta usando alguna app (ej. Meet en
# Brave); si ninguna, la predeterminada. Deja AUTO_SYS (monitor) y AUTO_MIC.
auto_sources() {
    local s m
    s=$(list_sinks | awk -F'\t' '$3 != "" {print $1; exit}')
    m=$(list_mics | awk -F'\t' '$3 != "" {print $1; exit}')
    AUTO_SYS="${s:-$(pactl get-default-sink)}.monitor"
    AUTO_MIC="${m:-$(pactl get-default-source)}"
}

# Menu con medidor de actividad. $1: titulo, $2: sinks|mics, $3: opcion extra
# al inicio (opcional). Imprime el nombre del dispositivo elegido, "-" si se
# eligio la opcion extra, o nada si se cancelo.
pick_device() {
    local title="$1" kind="$2" extra="${3:-}" list
    if [ "$kind" = sinks ]; then list=$(list_sinks); else list=$(list_mics); fi
    [ -n "$list" ] || return 0

    # Se mide el monitor de cada salida (lo que suena) o el microfono mismo.
    local levels
    levels=$(cut -f1 <<<"$list" |
        if [ "$kind" = sinks ]; then sed 's/$/.monitor/'; else cat; fi | measure)

    # Une nivel + datos y ordena: lo que tiene sonido primero. Se pasa a \x1f
    # como separador porque read colapsa tabs vacios consecutivos.
    local -a names labels
    local db name desc apps def mute
    while IFS=$'\x1f' read -r db name desc apps def; do
        names+=("$name")
        # -91 dB es cero digital: muteado por hardware, apagado o desconectado.
        mute=""
        awk -v d="$db" 'BEGIN { exit !(d <= -90) }' && mute="   (sin señal)"
        labels+=("$(meter "$db")  $desc${apps:+   ▶ $apps}${def:+   (predeterminado)}$mute")
    # Orden: primero lo que usa alguna app (ej. Meet), luego por nivel (en
    # tramos de la barra, para que el ruido no desordene) y luego el
    # predeterminado. Asi el primero (preseleccionado en walker) es casi
    # siempre el correcto.
    done < <(paste <(cut -f1 <<<"$levels") <(cat <<<"$list") |
        awk -F'\t' 'BEGIN{OFS="\t"} {
            if ($1 == "") $1 = -100
            b = int(($1 + 60) / 12 + 0.5); if (b < 0) b = 0
            print ($4 != "" ? 1 : 0), b, ($5 != "" ? 1 : 0), $0 }' |
        sort -t$'\t' -k1,1nr -k2,2nr -k3,3nr -s | cut -f4- | tr '\t' '\037')

    # La opcion extra va al final para que Enter elija el dispositivo activo.
    local i
    i=$(pick "$title" "${labels[@]}" ${extra:+"$extra"})
    [ -n "$i" ] || return 0
    if [ "$i" -ge "${#names[@]}" ]; then echo "-"; else echo "${names[$i]}"; fi
}

# Deja en SYS y MIC los nombres de las fuentes a grabar (MIC puede quedar vacio).
choose_sources() {
    local mode="$1" d
    auto_sources
    SYS="$AUTO_SYS"
    MIC="$AUTO_MIC"
    case "$mode" in
        ambos) ;;
        sistema) MIC="" ;;
        elegir)
            notify -t 1500 -i audio-card "Midiendo actividad de audio..." || true
            d=$(pick_device "󰓃 Parlantes / audifonos a grabar (▶ = app usandolo)" sinks)
            [ -n "$d" ] || return 1
            SYS="$d.monitor"
            d=$(pick_device "󰍬 Microfono a grabar (▶ = app usandolo)" mics "Sin microfono")
            [ -n "$d" ] || return 1
            if [ "$d" = "-" ]; then MIC=""; else MIC="$d"; fi
            ;;
        *) return 1 ;;
    esac
}

short_desc() { desc_of "$1" | sed 's/^Monitor of //'; }

start() {
    if [ -n "$(rec_pid)" ]; then
        notify -i dialog-information "Ya hay una grabacion en curso"
        return 0
    fi
    clear_state

    # Sin modo (clic en waybar): siempre se elige viendo la actividad.
    choose_sources "${1:-elegir}" || return 0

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

    # Cada entrada se divide (asplit): una rama va a la grabacion sin tocar y la
    # otra a un medidor que escribe el pico cada 0.5 s en $STATE/lvlN, que
    # rec.sh status muestra en waybar (~1 MB/hora en tmpfs).
    lvl() {
        echo "[$1:a]asplit[a$1][m$1];[m$1]asetnsamples=n=24000:p=0,astats=metadata=1:reset=1:measure_perchannel=none,ametadata=mode=print:key=lavfi.astats.Overall.Peak_level:direct=1:file=$STATE/lvl$1,anullsink"
    }
    local -a cmd=(ffmpeg -nostdin -hide_banner -loglevel warning -f pulse -i "$SYS")
    local sources graph
    sources="󰓃 Sistema: $(short_desc "$SYS")"
    if [ -n "$MIC" ]; then
        cmd+=(-f pulse -i "$MIC")
        graph="$(lvl 0);$(lvl 1);[a0][a1]amix=inputs=2:duration=longest:normalize=0[out]"
        sources+=$'\n'"󰍬 Microfono: $(short_desc "$MIC")"
    else
        graph="$(lvl 0);[a0]anull[out]"
    fi
    cmd+=(-map "[out]")
    cmd+=(-filter_complex "$graph" -ac 1 -ar 16000 -b:a 64k "$file")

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
    if [ -n "$(rec_pid)" ]; then stop; else start "$@"; fi
}

last_file() { ls -t "$REC_DIR"/*.mp3 2>/dev/null | head -1 || true; }

menu() {
    local -a opts acts
    if [ -n "$(rec_pid)" ]; then
        opts+=("Detener grabacion"); acts+=(stop)
    else
        opts+=("Grabar: sistema + microfono" "Grabar: solo sistema" "Grabar: elegir dispositivos...")
        acts+=("start ambos" "start sistema" "start elegir")
    fi
    if [ -n "$(last_file)" ]; then
        opts+=("Subir ultima grabacion"); acts+=(upload_last)
    fi
    opts+=("Abrir carpeta de grabaciones" "Abrir Plaud Web")
    acts+=(open_dir open_plaud)

    local i
    i=$(pick "Grabadora" "${opts[@]}")
    [ -n "$i" ] || return 0
    case "${acts[$i]}" in
        upload_last) setsid "$SCRIPTS/plaud-upload.sh" "$(last_file)" </dev/null >/dev/null 2>&1 9>&- & ;;
        open_dir) setsid xdg-open "$REC_DIR" >/dev/null 2>&1 9>&- & ;;
        open_plaud) setsid xdg-open "https://web.plaud.ai" >/dev/null 2>&1 9>&- & ;;
        *) ${acts[$i]} ;;
    esac
}

status() {
    local pid
    pid=$(rec_pid)
    if [ -z "$pid" ]; then
        jq -nc '{text: "󰍬", class: "idle",
                 tooltip: "Grabadora\nClic: grabar\nClic derecho: menu"}'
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

    # Nivel en vivo de cada entrada (ultimo pico escrito por ffmpeg).
    local meters="" levels="" n db icon name
    for n in 0 1; do
        [ -f "$STATE/lvl$n" ] || continue
        db=$(tail -n 1 "$STATE/lvl$n" 2>/dev/null | sed -n 's/.*Peak_level=//p')
        if [ "$n" = 0 ]; then icon="󰓃"; name="Sistema"; else icon="󰍬"; name="Microfono"; fi
        meters+=" $icon$(meter1 "$db")"
        [[ "$db" =~ ^-?[0-9] ]] && db=$(awk -v d="$db" 'BEGIN { printf "%d dB", d }') || db="silencio"
        levels+="$name: $(meter "${db% dB}" 10) $db"$'\n'
    done

    jq -nc --arg t "$elapsed" --arg f "$(basename "$file")" --arg s "$size" \
        --arg src "$(<"$STATE/sources")" --arg m "$meters" --arg l "$levels" \
        '{text: "● \($t)\($m)", class: "recording",
          tooltip: "\($src)\n\n\($l)\n\($f)\(if $s == "" then "" else " (\($s))" end)\nClic: detener"}'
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
    start | stop | toggle | menu) "$cmd" "$@" ;;
    *)
        echo "uso: $0 {toggle|start [ambos|sistema|elegir]|stop|menu|status}" >&2
        exit 2
        ;;
esac
