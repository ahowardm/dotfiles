# Timer que corre hypr/scripts/battery_alert.sh cada 30 s.
systemctl --user daemon-reload
enable_user battery-alert.timer
