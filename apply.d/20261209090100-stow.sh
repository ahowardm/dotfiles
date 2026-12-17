# Enlaces de los paquetes de configuracion en $HOME.

# El paquete systemd antes se instalaba en ~/user por una ruta mal armada en el
# repo; se quita ese enlace viejo si existe.
if [ -L "$HOME/user" ] && [[ "$(readlink "$HOME/user")" == *dotfiles/systemd/user ]]; then
    rm "$HOME/user"
    changed "quitado enlace viejo ~/user"
fi

for pkg in hypr backgrounds mise waybar starship nvim yazi applications; do
    stow_pkg "$pkg"
done

# --no-folding: ~/.config/systemd/user queda como carpeta real y solo los
# archivos son enlaces. Si no, systemctl --user enable escribiria sus enlaces
# (default.target.wants) dentro del repo.
stow_pkg --no-folding systemd

# Comandos propios en ~/.local/bin. --no-folding por lo mismo: si no,
# ~/.local/bin podria quedar como enlace al repo y otras herramientas
# instalarian ahi sus binarios.
stow_pkg --no-folding vpn
