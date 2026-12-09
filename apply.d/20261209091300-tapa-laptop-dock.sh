# Permitir cerrar la tapa del laptop con dock/monitor externo sin suspender
if grep -q '^#HandleLidSwitchDocked=ignore' /etc/systemd/logind.conf; then
    sudo sed -i 's/^#HandleLidSwitchDocked=ignore/HandleLidSwitchDocked=ignore/' /etc/systemd/logind.conf
    changed "HandleLidSwitchDocked=ignore en logind.conf (aplica al reiniciar)"
fi
