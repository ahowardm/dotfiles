# Tunel WireGuard casa-admin (ver wireguard/casa-admin.conf). No se habilita
# wg-quick@casa-admin a proposito: el tunel se sube a mano.
# /etc/wireguard es solo de root, asi que este script siempre pide sudo.

key=/etc/wireguard/casa-admin.key

# Llave privada propia de este equipo. Si se crea una nueva, hay que registrar
# la llave publica en el peer del router.
if ! sudo test -e "$key"; then
    sudo install -d -m 700 /etc/wireguard
    sudo sh -c "umask 077; wg genkey > $key && chmod 400 $key"
    changed "generada $key; registrar en el router la llave publica: $(sudo cat "$key" | wg pubkey)"
fi

write_root_file /etc/wireguard/casa-admin.conf 600 <wireguard/casa-admin.conf || true
