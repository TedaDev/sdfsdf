#!/usr/bin/env bash
#=================================================
# Proxmox VE LXC Installer for JDownloader 2 with XFCE + noVNC
# by ChatGPT | Inspired by tteck | Revised by Gemini
# --- OPTIMIZED VERSION ---
#=================================================

set -euo pipefail
shopt -s nocaseglob

YW=$(echo "\033[33m")
GN=$(echo "\033[32m")
RD=$(echo "\033[31m")
BL=$(echo "\033[36m")
RESET=$(echo "\033[m")
BOLD=$(echo "\033[1m")

header_info() {
  echo -e "${BL}${BOLD}
  ┌──────────────────────────────────────┐
  │   JDownloader 2 LXC Installer        │
  │   with XFCE + noVNC (Web GUI)        │
  └──────────────────────────────────────┘${RESET}"
}

error_exit() {
  echo -e "${RD}Error: $1${RESET}" >&2
  exit 1
}

# --- Benutzerabfragen ---
read -r -p "Container ID (z.B. 106): " CT_ID
read -r -p "Hostname (z.B. jdownloader): " CT_HOSTNAME
read -r -p "Disk-Größe in GB (z.B. 8 oder 8G): " CT_DISK_SIZE
read -r -p "Arbeitsspeicher in MB (z.B. 2048): " CT_MEM
read -r -p "Anzahl der CPU-Kerne (z.B. 2): " CT_CORES
read -r -p "Passwort für Linux & VNC: " CT_PASSWORD

# --- Vordefinierte Variablen ---
CT_NET="dhcp"
CT_USER="jdownloader"
CT_UNPRIVILEGED=1

## OPTIMIERUNG 1: Festplatten-Fehler beheben ##
# Entfernt automatisch das 'G' am Ende, falls der Benutzer es eingibt.
CT_DISK_SIZE_NUM=${CT_DISK_SIZE//G/}

header_info
echo -e "${YW}→ Starte LXC Erstellung...${RESET}"

# Template suchen und herunterladen, falls nicht vorhanden
TEMPLATE_NAME="debian-12-standard"
TEMPLATE_FILE=$(pveam available --section system | grep $TEMPLATE_NAME | awk '{print $2}')
[ -z "$TEMPLATE_FILE" ] && error_exit "Kein Debian 12 Template gefunden!"
if ! pveam list local | grep -q $TEMPLATE_FILE; then
    echo -e "${YW}→ Lade Debian 12 Template herunter...${RESET}"
    pveam download local $TEMPLATE_FILE
fi

pct create "$CT_ID" "local:vztmpl/$TEMPLATE_FILE" \
  -hostname "$CT_HOSTNAME" \
  -cores "$CT_CORES" \
  -memory "$CT_MEM" \
  -net0 name=eth0,bridge=vmbr0,ip="$CT_NET" \
  -unprivileged "$CT_UNPRIVILEGED" \
  -rootfs "local-lvm:$CT_DISK_SIZE_NUM" \
  -features nesting=1

pct start "$CT_ID"
sleep 5

echo -e "${YW}→ Installiere Software im Container...${RESET}"

# --- Software-Installation in einem Block ausführen ---
pct exec "$CT_ID" -- bash -c "
  # System aktualisieren und Abhängigkeiten installieren
  apt update && apt upgrade -y
  apt install -y xfce4 xfce4-goodies tigervnc-standalone-server tigervnc-common wget openjdk-17-jre-headless git apache2-utils curl unzip sudo xfonts-base

  # Benutzer anlegen und konfigurieren
  useradd -m -s /bin/bash $CT_USER
  echo '$CT_USER:$CT_PASSWORD' | chpasswd
  usermod -aG sudo $CT_USER

  # JDownloader herunterladen
  mkdir -p /home/$CT_USER/jdownloader
  cd /home/$CT_USER/jdownloader
  wget -q http://installer.jdownloader.org/JDownloader.jar
  chown -R $CT_USER:$CT_USER /home/$CT_USER

  # TigerVNC einrichten
  mkdir -p /home/$CT_USER/.vnc
  echo '$CT_PASSWORD' | vncpasswd -f > /home/$CT_USER/.vnc/passwd
  chown -R $CT_USER:$CT_USER /home/$CT_USER/.vnc
  chmod 600 /home/$CT_USER/.vnc/passwd

  cat <<EOF > /home/$CT_USER/.vnc/xstartup
#!/bin/sh
unset SESSION_MANAGER
unset DBUS_SESSION_BUS_ADDRESS
/usr/bin/startxfce4 &
EOF
  chmod +x /home/$CT_USER/.vnc/xstartup
  chown $CT_USER:$CT_USER /home/$CT_USER/.vnc/xstartup

  # VNC-Server systemd Service erstellen
  cat <<EOF >/etc/systemd/system/vncserver@.service
[Unit]
Description=TigerVNC Server for %i
After=network.target
[Service]
Type=forking
User=%i
PAMName=login
PIDFile=/home/%i/.vnc/%H:1.pid
ExecStart=/usr/bin/vncserver -depth 24 -geometry 1920x1080 -localhost no :1
ExecStop=/usr/bin/vncserver -kill :1
[Install]
WantedBy=multi-user.target
EOF

  # noVNC installieren
  git clone https://github.com/novnc/noVNC.git /opt/noVNC >/dev/null
  git clone https://github.com/novnc/websockify.git /opt/noVNC/utils/websockify >/dev/null
  ln -s /opt/noVNC/vnc.html /opt/noVNC/index.html

  # noVNC systemd Service erstellen
  cat <<EOF >/etc/systemd/system/novnc.service
[Unit]
Description=noVNC WebSocket Proxy
Wants=vncserver@$CT_USER.service
After=vncserver@$CT_USER.service
[Service]
Type=simple
ExecStart=/opt/noVNC/utils/launch.sh --vnc localhost:5901 --listen 6080
Restart=always
RestartSec=5
[Install]
WantedBy=multi-user.target
EOF

  ## OPTIMIERUNG 2: ECHTEN HINTERGRUND-DIENST FÜR JDownloader ERSTELLEN ##
  # Dieser Dienst sorgt dafür, dass JDownloader immer läuft, auch ohne VNC.
  cat <<EOF >/etc/systemd/system/jdownloader.service
[Unit]
Description=JDownloader2 Headless
After=network.target
[Service]
User=$CT_USER
Group=$CT_USER
Type=simple
ExecStart=/usr/bin/java -jar /home/$CT_USER/jdownloader/JDownloader.jar
Restart=always
RestartSec=30
[Install]
WantedBy=multi-user.target
EOF

  # JDownloader Autostart für die grafische Oberfläche (behalten wir zusätzlich)
  mkdir -p /home/$CT_USER/.config/autostart
  cat <<EOF > /home/$CT_USER/.config/autostart/jdownloader.desktop
[Desktop Entry]
Type=Application
Name=JDownloader 2
Exec=java -jar /home/$CT_USER/jdownloader/JDownloader.jar
StartupNotify=false
Terminal=false
EOF
  chown -R $CT_USER:$CT_USER /home/$CT_USER/.config

  # Dienste aktivieren und starten
  systemctl daemon-reload
  systemctl enable vncserver@$CT_USER.service
  systemctl enable novnc.service
  systemctl enable jdownloader.service # Den neuen Dienst auch aktivieren!
"

pct exec "$CT_ID" -- systemctl start jdownloader.service
IP=$(pct exec "$CT_ID" -- hostname -I | awk '{print $1}')

echo -e "${GN}
╭──────────────────────────────────────╮
│        INSTALLATION FERTIG           │
╰──────────────────────────────────────╯
${YW}WICHTIG: Die MyJDownloader-Einrichtung muss jetzt manuell erfolgen!${RESET}

  1. Öffne eine neue Konsole für den Container ${BOLD}$CT_ID${RESET}.
  2. Stoppe den Dienst: ${BOLD}systemctl stop jdownloader.service${RESET}
  3. Wechsle zum Benutzer: ${BOLD}su - $CT_USER${RESET}
  4. Starte JDownloader manuell: ${BOLD}java -jar jdownloader/JDownloader.jar${RESET}
  5. Gib deine ${BOLD}MyJDownloader E-Mail und dein Passwort${RESET} in der Konsole ein.
  6. Warte bis der Prozess endet, dann tippe ${BOLD}exit${RESET}.
  7. Starte den Dienst wieder: ${BOLD}systemctl start jdownloader.service${RESET}

Danach ist dein JDownloader 24/7 über ${BOLD}https://my.jdownloader.org${RESET} erreichbar.

---
Optionaler Zugriff auf die JDownloader GUI via Browser:
→ ${BOLD}http://$IP:6080${RESET}

Anmeldedaten (VNC & Linux User):
→ Benutzer: ${BOLD}$CT_USER${RESET}
→ Passwort: ${BOLD}$CT_PASSWORD${RESET}

Proxmox CT ID: ${BOLD}$CT_ID${RESET}
${RESET}"
