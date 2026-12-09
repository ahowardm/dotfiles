# Enlaces whatsapp:// (wa.me, api.whatsapp.com) -> WhatsApp Web como app de Brave
# (applications/.local/share/applications/whatsapp-link.desktop).
if [ "$(xdg-mime query default x-scheme-handler/whatsapp)" != whatsapp-link.desktop ]; then
    xdg-mime default whatsapp-link.desktop x-scheme-handler/whatsapp
    changed "whatsapp:// -> whatsapp-link.desktop"
fi
