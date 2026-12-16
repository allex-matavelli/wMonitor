#!/usr/bin/env bash
# Instala o Monitor Widget em ~/.local/share/monitor-widget e abre o widget.
# Uso:  bash instalar.sh
set -e
SRC="$(cd "$(dirname "$0")" && pwd)"
DEST="$HOME/.local/share/monitor-widget"
AUTOSTART="$HOME/.config/autostart/monitor-widget.desktop"

if ! command -v python3 >/dev/null 2>&1; then
  echo "python3 nao encontrado. Instale com: sudo apt install python3"
  exit 1
fi
if ! python3 -c "import gi; gi.require_version('Gtk','3.0'); from gi.repository import Gtk" >/dev/null 2>&1; then
  echo "Falta o GTK para Python. Instale com:"
  echo "    sudo apt install python3-gi python3-gi-cairo gir1.2-gtk-3.0"
  echo "e rode este instalador de novo."
  exit 1
fi
if ! python3 -c "import gi; gi.require_foreign('cairo')" >/dev/null 2>&1; then
  echo "Aviso: para os aneis do modo compacto ficarem proporcionais ao uso, instale:"
  echo "    sudo apt install python3-gi-cairo"
fi
if [ ! -f "$SRC/monitor_widget.py" ]; then
  echo "Extraia o zip inteiro antes de rodar o instalador."
  exit 1
fi

echo "Fechando o widget, se ja estiver aberto..."
pkill -f "monitor-widget/monitor_widget.py" 2>/dev/null || true

mkdir -p "$DEST"
cp "$SRC/monitor_widget.py" "$DEST/monitor_widget.py"
[ -f "$SRC/LEIAME.txt" ] && cp "$SRC/LEIAME.txt" "$DEST/LEIAME.txt"
chmod +x "$DEST/monitor_widget.py"
echo "Instalado em $DEST"

read -r -p "Iniciar o widget junto com o sistema? [s/N] " resp || resp=""
case "$resp" in
  s|S|sim|Sim|SIM)
    mkdir -p "$(dirname "$AUTOSTART")"
    cat > "$AUTOSTART" <<EOF
[Desktop Entry]
Type=Application
Name=Monitor Widget
Exec=$(command -v python3) "$DEST/monitor_widget.py"
X-GNOME-Autostart-enabled=true
X-GNOME-Autostart-Delay=5
EOF
    echo "Inicio automatico ligado."
    ;;
esac

nohup python3 "$DEST/monitor_widget.py" >/dev/null 2>&1 &
echo
echo "Pronto. O widget abre no canto superior esquerdo da tela."
echo "O botao ... no rodape (ou o botao direito) abre o menu: fonte, largura, o que mostrar, fechar."
if ! command -v secret-tool >/dev/null 2>&1; then
  echo "Para mostrar o Antigravity, instale tambem: sudo apt install libsecret-tools"
fi
