#!/bin/bash
# Aplica la configuracion de los dotfiles ejecutando, en orden, cada script de
# apply.d/ (uno por cosa: enlaces, un servicio, un archivo de sistema...).
#
# Cada script revisa antes de actuar, asi que se pueden ejecutar todos cuantas
# veces se quiera: solo cambian (y piden sudo para) lo que falte. Usar despues
# de un git pull. install.sh lo llama al final de una instalacion desde cero.
#
# Uso:
#   ./apply.sh            -> todos
#   ./apply.sh whatsapp   -> solo los que contengan "whatsapp" en el nombre
#
# Agregar algo nuevo: un archivo apply.d/<timestamp>-<nombre>.sh, con el
# timestamp de `date +%Y%m%d%H%M%S` para que quede al final. Puede usar las
# funciones de lib/apply-helpers.sh (changed, enable_system, write_root_file...).

set -uo pipefail
cd "$(dirname "$0")"

filter="${1:-}"
export APPLY_CHANGES
APPLY_CHANGES=$(mktemp)
trap 'rm -f "$APPLY_CHANGES"' EXIT

failed=()
ran=0
for script in apply.d/*.sh; do
    name=$(basename "$script" .sh)
    [[ -z "$filter" || "$name" == *"$filter"* ]] || continue
    ran=$((ran + 1))
    echo "== ${name#*-}"
    # Subshell: cada script corre aislado con set -e; si uno falla, se avisa
    # y se sigue con el resto. Va fuera de un if a proposito: bash ignora set -e
    # dentro de una subshell que esta en la condicion de un if.
    # shellcheck source=/dev/null
    (set -euo pipefail; source lib/apply-helpers.sh; source "$script")
    # shellcheck disable=SC2181 # ver el comentario de arriba
    if [ $? -ne 0 ]; then
        echo "  !! fallo $name"
        failed+=("$name")
    fi
done

if [ "$ran" -eq 0 ]; then
    echo "Ningun script de apply.d/ coincide con \"$filter\"." >&2
    exit 1
fi

echo
changes=$(wc -l <"$APPLY_CHANGES")
if [ "$changes" -eq 0 ]; then
    echo "Todo al dia, no habia nada que aplicar."
else
    echo "Listo: $changes cambio(s) aplicado(s)."
fi
if [ "${#failed[@]}" -gt 0 ]; then
    echo "Fallaron: ${failed[*]}"
    exit 1
fi
