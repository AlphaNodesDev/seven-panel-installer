#!/usr/bin/env bash
set -euo pipefail

### Seven Panel - 7 Days To Die Server Panel Installer
### Target: Ubuntu/Debian, fresh VPS, root user

PANEL_REPO_URL="https://github.com/AlphaNodesDev/seven-panel.git"
PANEL_DIR="/opt/seven-panel"
GAME_USER="7dtd"
GAME_HOME="/home/${GAME_USER}"
GAME_PORT="26900"
PANEL_PORT="3000"

log() { echo -e "\033[1;32m[SevenPanel]\033[0m $*"; }
err() { echo -e "\033[1;31m[SevenPanel ERROR]\033[0m $*" >&2; }

require_root() {
  if [[ "$(id -u)" -ne 0 ]]; then
    err "This script must be run as root."
    exit 1
  fi
}

prompt_config() {
  echo "=== Seven Panel Installer ==="
  read -rp "Enter PANEL_API_KEY (password for web panel) [random if empty]: " PANEL_API_KEY
  if [[ -z "${PANEL_API_KEY}" ]]; then
    PANEL_API_KEY=$(tr -dc A-Za-z0-9 </dev/urandom | head -c 24)
    log "Generated PANEL_API_KEY: ${PANEL_API_KEY}"
  fi

  read -rp "Enter TELNET_PASSWORD for 7DTD (must match serverconfig.xml) [default: SevenTelnet123]: " TELNET_PASSWORD
  TELNET_PASSWORD=${TELNET_PASSWORD:-SevenTelnet123}

  read -rp "Install 7 Days To Die server with steamcmd? [Y/n]: " INSTALL_7DTD
  INSTALL_7DTD=${INSTALL_7DTD:-Y}
}

install_deps() {
  log "Updating system and installing dependencies..."
  apt-get update -y
  apt-get install -y curl wget git unzip screen gnupg ca-certificates

  # Node.js (LTS via NodeSource)
  if ! command -v node &>/dev/null; then
    log "Installing Node.js..."
    curl -fsSL https://deb.nodesource.com/setup_lts.x | bash -
    apt-get install -y nodejs
  fi

  # steamcmd for 7DTD
  if [[ "${INSTALL_7DTD^^}" == "Y" ]]; then
    log "Installing steamcmd and 32-bit libs..."
    dpkg --add-architecture i386
    apt-get update -y
    apt-get install -y steamcmd lib32gcc-s1
  fi

  # For stats endpoint
  npm install -g npm >/dev/null 2>&1 || true
}

setup_game_user() {
  if ! id "${GAME_USER}" &>/dev/null; then
    log "Creating user ${GAME_USER}..."
    useradd -m -d "${GAME_HOME}" -s /bin/bash "${GAME_USER}"
  else
    log "User ${GAME_USER} already exists, skipping."
  fi
}

install_7dtd() {
  if [[ "${INSTALL_7DTD^^}" != "Y" ]]; then
    log "Skipping 7DTD server installation as requested."
    return
  fi

  log "Installing 7 Days To Die server via steamcmd..."
  sudo -u "${GAME_USER}" steamcmd +login anonymous +force_install_dir "${GAME_HOME}" +app_update 294420 validate +quit

  if [[ ! -f "${GAME_HOME}/startserver.sh" ]]; then
    log "Creating basic startserver.sh..."
    cat > "${GAME_HOME}/startserver.sh" <<EOF
#!/usr/bin/env bash
cd "\$(dirname "\$0")"
./7DaysToDieServer.x86_64 -logfile output_log__\$(date +%Y-%m-%d__%H-%M-%S).txt -configfile=serverconfig.xml -quit -batchmode -nographics -dedicated
EOF
    chown "${GAME_USER}:${GAME_USER}" "${GAME_HOME}/startserver.sh"
    chmod +x "${GAME_HOME}/startserver.sh"
  fi

  # Enable telnet in serverconfig.xml if present
  if [[ -f "${GAME_HOME}/serverconfig.xml" ]]; then
    log "Configuring telnet in serverconfig.xml..."
    sed -i 's#name="TelnetEnabled" value="false"#name="TelnetEnabled" value="true"#g' "${GAME_HOME}/serverconfig.xml" || true
    sed -i "s#name=\"TelnetPassword\" value=\"[^\"]*\"#name=\"TelnetPassword\" value=\"${TELNET_PASSWORD}\"#g" "${GAME_HOME}/serverconfig.xml" || true
  else
    log "WARNING: serverconfig.xml not found, you must configure it manually."
  fi
}

install_panel() {
  log "Cloning Seven Panel repo..."
  git clone "${PANEL_REPO_URL}" "${PANEL_DIR}" || {
    log "Repo already exists, pulling latest..."
    cd "${PANEL_DIR}" && git pull
  }

  cd "${PANEL_DIR}"

  log "Installing backend dependencies..."
  npm install

  # If frontend is inside /frontend, build it and copy to public
  if [[ -d "frontend" ]]; then
    log "Building frontend..."
    cd frontend
    npm install
    npm run build
    cd ..
    mkdir -p public
    cp -r frontend/dist/* public/
  fi

  # Ensure /public exists at least
  mkdir -p public
}

create_systemd_services() {
  log "Creating systemd services..."

  # 7DTD server
  cat >/etc/systemd/system/7dtd.service <<EOF
[Unit]
Description=7 Days To Die Dedicated Server
After=network.target

[Service]
Type=simple
User=${GAME_USER}
WorkingDirectory=${GAME_HOME}
ExecStart=${GAME_HOME}/startserver.sh
Restart=on-failure
RestartSec=10

[Install]
WantedBy=multi-user.target
EOF

  # Seven Panel
  cat >/etc/systemd/system/seven-panel.service <<EOF
[Unit]
Description=Seven Panel - 7 Days To Die Server Panel
After=network.target

[Service]
Type=simple
User=root
WorkingDirectory=${PANEL_DIR}
Environment=PANEL_API_KEY=${PANEL_API_KEY}
Environment=TELNET_PASSWORD=${TELNET_PASSWORD}
ExecStart=/usr/bin/node ${PANEL_DIR}/server.js
Restart=always
RestartSec=5

[Install]
WantedBy=multi-user.target
EOF

  systemctl daemon-reload
  systemctl enable 7dtd.service
  systemctl enable seven-panel.service
  systemctl restart 7dtd.service
  systemctl restart seven-panel.service
}

open_firewall() {
  if command -v ufw &>/dev/null; then
    log "Configuring UFW firewall (if enabled)..."
    ufw allow "${GAME_PORT}"/tcp || true
    ufw allow "${GAME_PORT}"/udp || true
    ufw allow "${PANEL_PORT}"/tcp || true
  fi
}

summary() {
  log "Installation complete!"
  echo
  echo "================ Seven Panel Installed ================"
  echo "Panel URL:  http://YOUR_SERVER_IP:${PANEL_PORT}"
  echo "Panel API key (login password): ${PANEL_API_KEY}"
  echo "7DTD Telnet Password: ${TELNET_PASSWORD}"
  echo "Game user: ${GAME_USER}"
  echo "Game dir:  ${GAME_HOME}"
  echo
  echo "Systemd services:"
  echo "  - 7dtd.service        (7 Days To Die server)"
  echo "  - seven-panel.service (Seven Panel backend + frontend)"
  echo
  echo "You can check logs with:"
  echo "  journalctl -u 7dtd -f"
  echo "  journalctl -u seven-panel -f"
  echo "======================================================"
}

main() {
  require_root
  prompt_config
  install_deps
  setup_game_user
  install_7dtd
  install_panel
  create_systemd_services
  open_firewall
  summary
}

main "$@"
