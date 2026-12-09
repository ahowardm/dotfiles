# Ahorro de energia. TLP maneja el estado de las radios (wifi/bluetooth), y su
# documentacion pide enmascarar systemd-rfkill para que no choquen.
enable_system tlp.service
mask_system systemd-rfkill.service systemd-rfkill.socket
