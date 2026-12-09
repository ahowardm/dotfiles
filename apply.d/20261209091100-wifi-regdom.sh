# Dominio regulatorio de Chile para desbloquear txpower a 20 dBm
if ! iw reg get | grep -q '^country CL'; then
    sudo iw reg set CL
    changed "dominio regulatorio wifi: CL"
fi
