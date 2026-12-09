# Desactivar WiFi power save para evitar cortes intermitentes. NetworkManager
# solo se reinicia si cambia el archivo: reiniciarlo corta la conexion.
if write_root_file /etc/NetworkManager/conf.d/wifi-powersave.conf <<'CONF'
[connection]
wifi.powersave = 2
CONF
then
    sudo systemctl restart NetworkManager
    changed "reiniciado NetworkManager"
fi
