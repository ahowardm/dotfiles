enable_system docker.socket
if ! id -nG "$USER" | tr ' ' '\n' | grep -qx docker; then
    sudo usermod -aG docker "$USER"
    changed "$USER agregado al grupo docker (requiere volver a iniciar sesion)"
fi
