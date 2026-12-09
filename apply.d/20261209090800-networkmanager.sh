# NetworkManager en vez de iwd
if systemctl is-enabled -q iwd 2>/dev/null || systemctl is-active -q iwd; then
    sudo systemctl disable --now iwd
    changed "deshabilitado iwd"
fi
enable_system NetworkManager
