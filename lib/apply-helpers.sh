# Funciones para los scripts de apply.d/ (apply.sh las carga antes de cada uno).
# Todas revisan antes de actuar: solo cambian, y piden sudo, si hace falta.

# Registra un cambio aplicado (apply.sh los cuenta al final).
changed() {
    echo "  -> $*"
    echo "$*" >>"$APPLY_CHANGES"
}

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

# Idem para servicios de usuario (sin sudo).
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
# Devuelve 0 si lo escribio (para encadenar un reload) y 1 si ya estaba igual:
# usar siempre dentro de un if. Como ahi bash ignora set -e, los errores se
# manejan a mano: exit termina el script y apply.sh lo cuenta como fallido.
write_root_file() { # $1: destino, $2: permisos (default 644)
    local dest="$1" tmp cmp=(cmp -s)
    # Si el destino no se puede leer (p. ej. en /etc/wireguard, solo root),
    # comparar con sudo; si no, se reescribiria en cada ejecucion.
    [ -r "$dest" ] || { [ -x "$(dirname "$dest")" ] && [ ! -e "$dest" ]; } || cmp=(sudo cmp -s)
    tmp=$(mktemp) || exit 1
    cat >"$tmp" || { rm -f "$tmp"; exit 1; }
    if "${cmp[@]}" "$tmp" "$dest"; then
        rm -f "$tmp"
        return 1
    fi
    sudo install -D -m "${2:-644}" "$tmp" "$dest" || { rm -f "$tmp"; exit 1; }
    rm -f "$tmp"
    changed "escrito $dest"
}

# Ejecuta stow y registra un cambio si creo o quito enlaces.
stow_pkg() { # argumentos: los de stow (opciones y paquete)
    local out
    out=$(stow -v "$@" 2>&1) || { echo "$out" >&2; return 1; }
    if grep -qE '^(UN)?LINK:' <<<"$out"; then
        changed "stow $*"
    fi
}
