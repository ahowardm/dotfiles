#!/usr/bin/env bash
# Grabadora de reuniones para waybar (modulos custom/rec, custom/rec-out y
# custom/rec-mic). Graba el audio del sistema (monitor de una salida) y
# opcionalmente un microfono con ffmpeg via pipewire-pulse. Al detener, llama a
# plaud-upload.sh.
#
# Flujo:
#   clic en 󰍬        -> modo elegir: rec-out y rec-mic muestran una barra EN VIVO
#                       por cada parlante/microfono; scroll o clic cambia el
#                       elegido (subrayado, con su nombre al lado)
#   clic en ● Grabar -> graba con lo elegido (clic derecho: cancelar)
#   clic en ● 12:34  -> detiene y lanza la subida
#
# Uso:
#   rec.sh toggle               -> elegir / grabar / detener segun el estado (on-click)
#   rec.sh menu                 -> menu de walker (on-click-right; cancela si se esta eligiendo)
#   rec.sh start [ambos|sistema]-> graba sin elegir: salida y mic en uso por alguna app
#   rec.sh select | cancel      -> entra / sale del modo elegir
#   rec.sh sel out|mic +1|-1    -> cambia el dispositivo elegido (scroll)
#   rec.sh stop                 -> detiene y lanza la subida
#   rec.sh watch main|out|mic   -> salida continua JSON para waybar (exec sin interval)
#
# Solo controla los ffmpeg que lanzo el mismo (PID guardado y verificado). Nunca
# mata otros ffmpeg.

set -euo pipefail

STATE="${XDG_RUNTIME_DIR:-/tmp}/rec"
METER="$STATE/m"   # modo elegir: listas, seleccion y niveles de cada dispositivo
REC_DIR="$HOME/Grabaciones"
SCRIPTS="$HOME/.config/waybar/scripts"
SELECT_TIMEOUT=180 # el modo elegir se cierra solo (libera los dispositivos)

mkdir -p "$STATE" "$REC_DIR"

notify() { notify-send -a "Grabadora" "$@" || true; }

# ---------------------------------------------------------------- estado

# PID del ffmpeg de grabacion si sigue vivo; vacio si no hay grabacion activa.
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

# Version barata (solo builtins) para los loops de waybar.
is_recording() {
    local p
    [ -f "$STATE/pid" ] && read -r p <"$STATE/pid" 2>/dev/null && [ -d "/proc/$p" ]
}
is_selecting() { [ -f "$METER/active" ]; }

clear_state() { rm -f "$STATE/pid" "$STATE/file" "$STATE/start" "$STATE/sources" "$STATE"/lvl*; }

# ---------------------------------------------------------------- dispositivos

# Apps que usan cada dispositivo, sin contar los ffmpeg propios (Lavf...).
# $1: sink-inputs | source-outputs ; $2: campo .sink | .source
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

# Nombre corto para la barra.
short_name() {
    sed -E 's/^Monitor of //; s/ \(3rd Gen\.\)//; s/Wireless VoIP Headset-Receiver/Headset/;
            s/High Definition Audio Controller/HD/; s/ Audio Controller//;
            s/ (Analog Stereo|Mono|Output \(Stereo\)|Headphones \/ Line 1-2)$//;
            s/^(.{30}).+/\1…/'
}

desc_of() {
    pactl -f json list sources | jq -r --arg n "$1" '.[] | select(.name==$n) | .description' | head -1
}

# Fuentes automaticas: la salida/mic que usa alguna app (ej. Meet en Brave); si
# ninguna, la predeterminada. Deja AUTO_SYS (monitor) y AUTO_MIC.
auto_sources() {
    local s m
    s=$(list_sinks | awk -F'\t' '$3 != "" {print $1; exit}')
    m=$(list_mics | awk -F'\t' '$3 != "" {print $1; exit}')
    AUTO_SYS="${s:-$(pactl get-default-sink)}.monitor"
    AUTO_MIC="${m:-$(pactl get-default-source)}"
}

# ---------------------------------------------------------------- modo elegir

# Filtro que escribe el pico de una entrada en un archivo cada $2 muestras
# (a 48 kHz). ffmpeg lo lee rec.sh watch.
level_filter() { # $1: archivo, $2: muestras por medicion
    echo "asetnsamples=n=$2:p=0,astats=metadata=1:reset=1:measure_perchannel=none,ametadata=mode=print:key=lavfi.astats.Overall.Peak_level:direct=1:file=$1"
}

meter_stop() {
    local pid
    if [ -f "$METER/pid" ]; then
        pid=$(<"$METER/pid")
        if [ -r "/proc/$pid/cmdline" ] && tr '\0' '\n' <"/proc/$pid/cmdline" | grep -q "^-filter_complex$"; then
            tr '\0' '\n' <"/proc/$pid/cmdline" | grep -qF "$METER/" && kill -TERM "$pid" 2>/dev/null || true
        fi
    fi
    rm -rf "$METER"
}

# Abre un unico ffmpeg que mide en vivo todos los parlantes (sus monitores) y
# microfonos, y preselecciona los que usa alguna app o los predeterminados.
select_start() {
    meter_stop
    mkdir -p "$METER"
    list_sinks >"$METER/out.tsv"
    list_mics >"$METER/mic.tsv"

    auto_sources
    awk -F'\t' -v n="${AUTO_SYS%.monitor}" '$1 == n {print NR - 1; exit}' "$METER/out.tsv" >"$METER/sel_out"
    awk -F'\t' -v n="$AUTO_MIC" '$1 == n {print NR - 1; exit}' "$METER/mic.tsv" >"$METER/sel_mic"
    [ -s "$METER/sel_out" ] || echo 0 >"$METER/sel_out"
    [ -s "$METER/sel_mic" ] || echo 0 >"$METER/sel_mic"

    local -a args=()
    local graph="" k=0 i name kind
    for kind in out mic; do
        i=0
        while IFS=$'\t' read -r name _; do
            [ "$kind" = out ] && name="$name.monitor"
            args+=(-f pulse -i "$name")
            # 9600 muestras = 0.2 s. La entrada 0 va a la salida (ffmpeg
            # necesita una); el resto termina en anullsink.
            graph+="[$k:a]$(level_filter "$(printf '%s/%s_%02d' "$METER" "$kind" "$i")" 9600)"
            if [ "$k" -eq 0 ]; then graph+="[o];"; else graph+=",anullsink;"; fi
            i=$((i + 1)); k=$((k + 1))
        done <"$METER/$kind.tsv"
    done
    graph="${graph%;}"

    setsid ffmpeg -nostdin -hide_banner -loglevel error "${args[@]}" \
        -filter_complex "$graph" -map "[o]" -f null - \
        </dev/null >"$METER/ffmpeg.log" 2>&1 9>&- &
    echo $! >"$METER/pid"
    date +%s >"$METER/active"
}

select_cancel() { meter_stop; }

# Cambia el elegido. La lista de microfonos tiene una opcion extra al final:
# "Sin microfono".
sel() {
    local kind="$1" delta="${2:-1}" n i
    is_selecting || return 0
    n=$(wc -l <"$METER/$kind.tsv")
    [ "$kind" = mic ] && n=$((n + 1))
    [ "$n" -gt 0 ] || return 0
    i=$(<"$METER/sel_$kind")
    i=$(( ((i + delta) % n + n) % n ))
    echo "$i" >"$METER/sel_$kind.tmp" && mv "$METER/sel_$kind.tmp" "$METER/sel_$kind"
}

record_selected() {
    local i sys mic
    i=$(<"$METER/sel_out")
    sys=$(awk -F'\t' -v i="$((i + 1))" 'NR == i {print $1}' "$METER/out.tsv")
    i=$(<"$METER/sel_mic")
    mic=$(awk -F'\t' -v i="$((i + 1))" 'NR == i {print $1}' "$METER/mic.tsv") # vacio = sin mic
    meter_stop
    [ -n "$sys" ] || { notify -u critical "No se pudo grabar" "No hay salida elegida"; return 1; }
    record "$sys.monitor" "$mic"
}

# ---------------------------------------------------------------- grabacion

record() { # $1: fuente del sistema (monitor), $2: microfono (vacio = sin mic)
    local SYS="$1" MIC="$2"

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

    # Cada entrada se divide (asplit): una rama va a la grabacion sin tocar y
    # la otra a un medidor que escribe el pico cada 0.25 s en $STATE/lvlN.
    lvl() { echo "[$1:a]asplit[a$1][m$1];[m$1]$(level_filter "$STATE/lvl$1" 12000),anullsink"; }
    local -a cmd=(ffmpeg -nostdin -hide_banner -loglevel warning -f pulse -i "$SYS")
    local sources graph
    sources="󰓃 Sistema: $(desc_of "$SYS" | short_name)"
    if [ -n "$MIC" ]; then
        cmd+=(-f pulse -i "$MIC")
        graph="$(lvl 0);$(lvl 1);[a0][a1]amix=inputs=2:duration=longest:normalize=0[out]"
        sources+=$'\n'"󰍬 Microfono: $(desc_of "$MIC" | short_name)"
    else
        graph="$(lvl 0);[a0]anull[out]"
    fi
    cmd+=(-filter_complex "$graph" -map "[out]" -ac 1 -ar 16000 -b:a 64k "$file")

    # setsid: ffmpeg queda en su propia sesion y sobrevive a reinicios de waybar.
    # 9>&- : el hijo no debe heredar el lock, o lo retendria mientras graba.
    setsid "${cmd[@]}" </dev/null >"$STATE/ffmpeg.log" 2>&1 9>&- &
    echo $! >"$STATE/pid"
    echo "$file" >"$STATE/file"
    date +%s >"$STATE/start"
    echo "$sources" >"$STATE/sources"

    # Si ffmpeg falla (fuente invalida, etc.) muere en el primer segundo.
    sleep 1.5
    if [ -z "$(rec_pid)" ]; then
        notify -u critical -i dialog-error "No se pudo grabar" "$(tail -n 3 "$STATE/ffmpeg.log")"
        clear_state
        rm -f "$file"
        return 1
    fi
    notify -i media-record "Grabando" "$sources"
}

start() { # graba sin elegir: ambos (default) | sistema
    if [ -n "$(rec_pid)" ]; then
        notify -i dialog-information "Ya hay una grabacion en curso"
        return 0
    fi
    select_cancel
    clear_state
    auto_sources
    case "${1:-ambos}" in
        sistema) record "$AUTO_SYS" "" ;;
        *) record "$AUTO_SYS" "$AUTO_MIC" ;;
    esac
}

stop() {
    local pid file
    pid=$(rec_pid)
    if [ -z "$pid" ]; then
        clear_state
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

    local dur
    dur=$(ffprobe -v error -show_entries format=duration -of csv=p=0 "$file" 2>/dev/null || true)
    [[ "$dur" =~ ^[0-9] ]] || dur=0
    dur=$(printf '%02d:%02d' $((${dur%.*} / 60)) $((${dur%.*} % 60)))
    notify -i media-playback-stop "Grabacion detenida ($dur)" "$(basename "$file")"

    # La subida puede quedar esperando una accion de la notificacion: se desacopla.
    setsid "$SCRIPTS/plaud-upload.sh" "$file" </dev/null >/dev/null 2>&1 9>&- &
}

toggle() {
    if [ -n "$(rec_pid)" ]; then
        stop
    elif is_selecting; then
        clear_state
        record_selected
    else
        select_start
    fi
}

# ---------------------------------------------------------------- menu

pick() { # menu dmenu con walker; imprime el indice elegido (vacio si se cancela)
    local prompt="$1"
    shift
    printf '%s\n' "$@" | walker --dmenu --index -p "$prompt" 2>/dev/null || true
}

last_file() { ls -t "$REC_DIR"/*.mp3 2>/dev/null | head -1 || true; }

menu() {
    if is_selecting; then
        select_cancel
        return 0
    fi
    local -a opts acts
    if [ -n "$(rec_pid)" ]; then
        opts+=("Detener grabacion"); acts+=(stop)
    else
        opts+=("Grabar: elegir parlantes y microfono (medidores en vivo)"
            "Grabar ya: lo que usa la reunion (sistema + microfono)"
            "Grabar ya: solo sistema")
        acts+=(select_start "start ambos" "start sistema")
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

# ---------------------------------------------------------------- waybar

BARS=(▁ ▂ ▃ ▄ ▅ ▆ ▇ █)
# Deja en BAR una barra de 1 caracter para un pico en dB (-60 dB a 0 dB).
bar1() {
    local d="${1%%.*}"
    [[ "$d" =~ ^-?[0-9]+$ ]] || d=-100
    local n=$(((d + 60) * 8 / 60))
    if [ "$n" -lt 1 ]; then n=1; elif [ "$n" -gt 8 ]; then n=8; fi
    BAR="${BARS[n - 1]}"
}
# Deja en BARW una barra de $2 caracteres.
barw() {
    local d="${1%%.*}" w="$2" s="" j
    [[ "$d" =~ ^-?[0-9]+$ ]] || d=-100
    local n=$(((d + 60) * w / 60))
    for ((j = 0; j < w; j++)); do
        if [ "$j" -lt "$n" ]; then s+="█"; else s+="░"; fi
    done
    BARW="$s"
}

# Deja en LV[i] el ultimo pico de cada archivo "<prefijo>NN" (una sola llamada).
read_levels() { # $@: archivos
    LV=()
    local line idx=0
    while IFS= read -r line; do
        case "$line" in
            "==> "*)
                idx="${line% <==}"
                idx="${idx##*[!0-9]}"
                idx=$((10#$idx))
                ;;
            *Peak_level=*) LV[idx]="${line#*=}" ;;
        esac
    done < <(tail -n 1 -v "$@" 2>/dev/null)
}

# Deja en ESC el texto escapado para pango dentro de un string JSON (sin
# subshell: los loops corren varias veces por segundo).
esc() {
    local s="$1"
    s="${s//&/&amp;}"; s="${s//</&lt;}"; s="${s//>/&gt;}"
    s="${s//\\/\\\\}"; s="${s//\"/\\\"}"; s="${s//$'\n'/\\n}"
    ESC="$s"
}

LAST=""
emit() { # $1 text (ya escapado), $2 tooltip (ya escapado), $3 class
    local out
    printf -v out '{"text":"%s","tooltip":"%s","class":"%s"}' "$1" "$2" "$3"
    if [ "$out" != "$LAST" ]; then
        printf '%s\n' "$out"
        LAST="$out"
    fi
}

watch_main() {
    local now start el src tip t
    while :; do
        if is_recording; then
            printf -v now '%(%s)T' -1
            read -r start <"$STATE/start" 2>/dev/null || start=$now
            el=$((now - start))
            if [ "$el" -ge 3600 ]; then
                printf -v el '%d:%02d:%02d' $((el / 3600)) $((el % 3600 / 60)) $((el % 60))
            else
                printf -v el '%02d:%02d' $((el / 60)) $((el % 60))
            fi
            read_levels "$STATE"/lvl[01]
            t="● $el"
            tip="$(<"$STATE/sources")"$'\n'
            bar1 "${LV[0]:-}"; t+=" 󰓃$BAR"
            barw "${LV[0]:-}" 10; tip+=$'\n'"Sistema    $BARW"
            if [ -f "$STATE/lvl1" ]; then
                bar1 "${LV[1]:-}"; t+=" 󰍬$BAR"
                barw "${LV[1]:-}" 10; tip+=$'\n'"Microfono  $BARW"
            fi
            tip+=$'\n\n'"Clic: detener"
            esc "$t"; t="$ESC"
            esc "$tip"
            emit "$t" "$ESC" recording
            sleep 0.25
        elif is_selecting; then
            esc $'Clic: grabar con lo elegido\nClic derecho: cancelar\n\nScroll o clic sobre 󰓃 / 󰍬 para cambiar'
            emit "● Grabar" "$ESC" select
            printf -v now '%(%s)T' -1
            read -r start <"$METER/active" 2>/dev/null || start=$now
            if [ $((now - start)) -gt "$SELECT_TIMEOUT" ]; then
                setsid "$0" cancel </dev/null >/dev/null 2>&1 &
                sleep 1
            fi
            sleep 0.3
        else
            esc $'Grabadora\nClic: elegir parlantes y microfono\nClic derecho: menu'
            emit "󰍬" "$ESC" idle
            sleep 0.3
        fi
    done
}

watch_dev() { # $1: out | mic
    local kind="$1" icon session="" cur i n sel strip tip name apps def
    local -a names descs appss
    [ "$kind" = out ] && icon="󰓃" || icon="󰍬"
    while :; do
        if ! is_selecting || [ ! -f "$METER/$kind.tsv" ]; then
            emit "" "" ""
            session=""
            sleep 0.3
            continue
        fi
        # Lista de dispositivos: se carga al entrar al modo elegir.
        read -r cur <"$METER/active" 2>/dev/null || cur=""
        if [ "$cur" != "$session" ]; then
            session="$cur"
            names=(); descs=(); appss=()
            # \x1f como separador: read colapsa tabs vacios consecutivos.
            while IFS=$'\x1f' read -r name desc apps def; do
                names+=("$name")
                descs+=("$(short_name <<<"$desc")")
                appss+=("$apps")
            done < <(tr '\t' '\037' <"$METER/$kind.tsv")
        fi
        n=${#names[@]}
        read -r sel <"$METER/sel_$kind" 2>/dev/null || sel=0
        read_levels "$METER/${kind}"_[0-9][0-9]

        strip=""
        tip=""
        for ((i = 0; i < n; i++)); do
            bar1 "${LV[i]:-}"
            barw "${LV[i]:-}" 6
            if [ "$i" -eq "$sel" ]; then
                strip+="<span underline='double' color='#f38ba8'>$BAR</span>"
                tip+="▶ "
            else
                strip+="$BAR"
                tip+="   "
            fi
            tip+="$BARW  ${descs[i]}${appss[i]:+  [${appss[i]}]}"$'\n'
        done
        if [ "$kind" = mic ]; then
            [ "$sel" -eq "$n" ] && tip+="▶ " || tip+="   "
            tip+="Sin microfono"$'\n'
        fi
        tip+=$'\n'"Scroll / clic: cambiar"

        if [ "$sel" -ge "$n" ]; then
            name="Sin microfono"
        else
            name="${descs[sel]}${appss[sel]:+ ▶ ${appss[sel]}}"
        fi
        esc "$name"; name="$ESC"
        esc "$tip"
        emit "$icon $strip  $name" "$ESC" "$kind"
        sleep 0.2
    done
}

# ---------------------------------------------------------------- main

cmd="${1:-}"
shift || true

case "$cmd" in
    watch)
        set +e # los loops no deben morir por un error puntual
        case "${1:-main}" in
            out | mic) watch_dev "$1" ;;
            *) watch_main ;;
        esac
        exit 0
        ;;
    sel)
        sel "$@"
        exit 0
        ;;
esac

# Evita carreras por doble clic: una sola accion a la vez.
exec 9>"$STATE/lock"
flock -n 9 || exit 0

case "$cmd" in
    toggle | menu | start | stop) "$cmd" "$@" ;;
    select) select_start ;;
    cancel) select_cancel ;;
    *)
        echo "uso: $0 {toggle|menu|start [ambos|sistema]|select|cancel|sel out|mic +1|-1|stop|watch main|out|mic}" >&2
        exit 2
        ;;
esac
