#!/bin/bash

# Suma todas las baterias presentes (BAT0, BAT1...), como hace TLP. Antes
# leia BAT0 y BAT1 fijos y fallaba en equipos con una sola bateria.
POWER_SUPPLY="${POWER_SUPPLY:-/sys/class/power_supply}"
TOTAL_NOW=0
TOTAL_FULL=0
STATE="Charging"
for bat in "$POWER_SUPPLY"/BAT*; do
  [[ -r "$bat/energy_now" ]] || continue
  TOTAL_NOW=$((TOTAL_NOW + $(<"$bat/energy_now")))
  TOTAL_FULL=$((TOTAL_FULL + $(<"$bat/energy_full")))
  # Descargando si cualquiera de ellas se esta descargando
  [[ "$(<"$bat/status")" == "Discharging" ]] && STATE="Discharging"
done

# Sin baterias (o sin datos): nada que vigilar
((TOTAL_FULL > 0)) || exit 0
LEVEL=$((100 * TOTAL_NOW / TOTAL_FULL))

# Thresholds
LOW=20
CRIT=10
CRIT_HARD=5

# Flags for anti-spam
RUNTIME="/run/user/$UID"
F_LOW="$RUNTIME/batt_low"
F_CRIT="$RUNTIME/batt_crit"

# Logic
if [[ "$STATE" == "Discharging" ]]; then

  if ((LEVEL <= LOW)) && [[ ! -f "$F_LOW" ]]; then
    notify-send -u normal "🔋 Batería baja" "Queda $LEVEL%"
    touch "$F_LOW"
  fi

  if ((LEVEL <= CRIT)) && [[ ! -f "$F_CRIT" ]]; then
    notify-send -u critical "⚠️ Batería crítica" "Queda $LEVEL%"
    touch "$F_CRIT"
  fi

  if ((LEVEL <= CRIT_HARD)); then
    notify-send -u critical "💀 Nivel crítico" "Suspendiendo..."
    sleep 2
    systemctl suspend
  fi

else
  rm -f "$F_LOW" "$F_CRIT"
fi
