#!/bin/bash
if [ -z "${BASH_VERSION:-}" ]; then
    echo "install.sh needs bash: run 'sudo bash install.sh'" >&2
    exit 1
fi
set -e

# Repository information
REPO_OWNER="iceteaSA"
REPO_NAME="unifi-ptz-better-patrol"
BRANCH="${PTZ_PATROL_BRANCH:-main}"
BASE_URL="https://raw.githubusercontent.com/$REPO_OWNER/$REPO_NAME/$BRANCH"
INSTALL_COMMIT=unknown
INSTALL_DIRTY=""

if [[ "$BRANCH" != "main" ]]; then
    echo "WARNING: Installing unverified code from branch '$BRANCH' fetched directly from GitHub."
fi

# Check for root privileges
if [ "$(id -u)" -ne 0 ]; then
    echo "Error: This script must be run as root (sudo)"
    exit 1
fi

# Check for systemd availability
if ! command -v systemctl >/dev/null 2>&1; then
    echo "Error: systemd is required but not found"
    exit 1
fi

# Check for curl availability
if ! command -v curl >/dev/null 2>&1; then
    echo "Error: curl is required but not found"
    exit 1
fi

INSTALL_DIR="/data/ptz-patrol"
SERVICE_NAME="ptz-patrol"
ONBOOT_DIR="/data/on_boot.d"
ONBOOT_SCRIPT="$ONBOOT_DIR/10-ptz-patrol.sh"

# --- Parse optional arguments ---
ARG_NVR=""
ARG_USER=""
ARG_PASS=""

while [[ $# -gt 0 ]]; do
    case "$1" in
        --bootstrap) break ;;  # handled separately below
        --nvr)       ARG_NVR="$2"; shift 2 ;;
        --username)  ARG_USER="$2"; shift 2 ;;
        --password)  ARG_PASS="$2"; shift 2 ;;
        --help|-h)
            echo "Usage: install.sh [OPTIONS]"
            echo ""
            echo "Options:"
            echo "  --nvr ADDRESS      NVR address (e.g. https://10.0.0.1)"
            echo "  --username USER    Local admin username"
            echo "  --password PASS    Local admin password"
            echo "  --bootstrap        Re-install deps/service after firmware update"
            echo "  --help             Show this help"
            echo ""
            echo "Environment:"
            echo "  PTZ_PATROL_BRANCH  Install from a specific branch (default: main)"
            echo ""
            echo "Examples:"
            echo "  sudo bash install.sh --nvr https://10.0.0.1 --username patrol --password secret"
            echo "  PTZ_PATROL_BRANCH=dev sudo bash install.sh"
            exit 0
            ;;
        *)
            echo "Unknown option: $1 (use --help for usage)"
            exit 1
            ;;
    esac
done

echo "Installing from branch: $BRANCH"

# Script directory
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

# An installed copy must refresh from the repository on update; otherwise its
# local-file preference turns every destination into a successful no-op.
INSTALLER_IS_INSTALLED=false
if [ "$(realpath "$SCRIPT_DIR")" = "$(realpath "$INSTALL_DIR")" ]; then
    INSTALLER_IS_INSTALLED=true
fi

LOCAL_CHECKOUT=false
if [[ "$INSTALLER_IS_INSTALLED" == false && -f "$SCRIPT_DIR/install.sh" && -f "$SCRIPT_DIR/api.sh" && -f "$SCRIPT_DIR/discover.sh" && -f "$SCRIPT_DIR/patrol.sh" && -f "$SCRIPT_DIR/ptz-patrol.sh" ]]; then
    LOCAL_CHECKOUT=true
fi

# Create install directory
mkdir -p "$INSTALL_DIR" || {
    echo "Error: Failed to create directory $INSTALL_DIR"
    exit 1
}

# Check if directory is writable
if [ ! -w "$INSTALL_DIR" ]; then
    echo "Error: Directory $INSTALL_DIR is not writable"
    exit 1
fi

# Config credentials must stay private during updates and bootstrap.
if [ -f "$INSTALL_DIR/config.json" ]; then
    chmod 0600 "$INSTALL_DIR/config.json"
fi

# Install dependencies
install_deps() {
    local missing=()
    command -v jq   &>/dev/null || missing+=(jq)
    command -v curl &>/dev/null || missing+=(curl)

    if (( ${#missing[@]} > 0 )); then
        echo "Installing dependencies: ${missing[*]}"
        apt-get update -qq
        apt-get install -y -qq "${missing[@]}"
    else
        echo "Dependencies satisfied"
    fi
}

# Function to get a file from local directory or download from GitHub
get_file() {
    local filename="$1"
    local destination="$2"

    # A checkout is an offline-capable source; the installed copy is not.
    if [ "$INSTALLER_IS_INSTALLED" = false ] && [ -f "$SCRIPT_DIR/$filename" ]; then
        echo "Using local file: $filename"
        cp "$SCRIPT_DIR/$filename" "$destination"
    else
        echo "Downloading $filename from repository..."
        local temp_destination="${destination}.tmp.$$"
        if ! curl -fsSL "$BASE_URL/$filename" -o "$temp_destination"; then
            rm -f "$temp_destination"
            echo "Error: Failed to download $filename"
            exit 1
        fi
        mv "$temp_destination" "$destination"
    fi
}

# Bootstrap mode: re-install deps and service after firmware update
if [[ "${1:-}" == "--bootstrap" ]]; then
    echo "=== Bootstrap ==="
    install_deps
    if [ ! -f "/etc/systemd/system/$SERVICE_NAME.service" ]; then
        get_file "ptz-patrol.service" "/etc/systemd/system/$SERVICE_NAME.service"
        systemctl daemon-reload
        systemctl enable "$SERVICE_NAME"
    fi
    exit 0
fi

# Resolve a normal install only after bootstrap exits; this pins every remote
# download to one commit without changing bootstrap's offline behavior.
if [[ "$LOCAL_CHECKOUT" == true ]]; then
    if command -v git >/dev/null 2>&1; then
        if INSTALL_COMMIT=$(git -C "$SCRIPT_DIR" rev-parse HEAD 2>/dev/null) && [[ "$INSTALL_COMMIT" =~ ^[0-9a-f]{40}$ ]]; then
            if local_status=$(git -C "$SCRIPT_DIR" status --porcelain 2>/dev/null); then
                if [[ -n "$local_status" ]]; then
                    INSTALL_DIRTY=true
                else
                    INSTALL_DIRTY=false
                fi
            fi
        else
            INSTALL_COMMIT=unknown
            echo "WARNING: Could not read a valid commit from the local checkout; install commit is unknown."
        fi
    fi
    if ! command -v git >/dev/null 2>&1; then
        echo "WARNING: Git is unavailable in the local checkout; install commit is unknown."
    fi
else
    resolved_commit=$(curl -fsSL --max-time 10 -H 'Accept: application/vnd.github.sha' "https://api.github.com/repos/$REPO_OWNER/$REPO_NAME/commits/$BRANCH" 2>/dev/null) || resolved_commit=
    if [[ "$resolved_commit" =~ ^[0-9a-f]{40}$ ]]; then
        INSTALL_COMMIT=$resolved_commit
        BASE_URL="https://raw.githubusercontent.com/$REPO_OWNER/$REPO_NAME/$INSTALL_COMMIT"
    else
        echo "WARNING: Could not resolve branch '$BRANCH' to a commit; downloading from branch URL."
    fi
fi

echo "=== PTZ Patrol Installer ==="
install_deps

# Install script files
for f in install.sh api.sh lease.sh discover.sh patrol.sh ptz-patrol.sh; do
    get_file "$f" "$INSTALL_DIR/$f"
    chmod +x "$INSTALL_DIR/$f"
done
chmod 0755 "$INSTALL_DIR/lease.sh"
get_file "VERSION" "$INSTALL_DIR/VERSION"
chmod 0644 "$INSTALL_DIR/VERSION"

# Install uninstall script
get_file "uninstall.sh" "$INSTALL_DIR/uninstall.sh"
chmod +x "$INSTALL_DIR/uninstall.sh"

# Install config
(
    umask 077
    if [ ! -f "$INSTALL_DIR/config.json" ]; then
        private_cfg=$(mktemp "$INSTALL_DIR/config.json.new.XXXXXX")
        trap 'rm -f "$private_cfg"' EXIT
        get_file "config.json.example" "$private_cfg"
        chmod 0600 "$private_cfg"
        mv "$private_cfg" "$INSTALL_DIR/config.json"
        if [ -z "$ARG_NVR" ] && [ -z "$ARG_USER" ] && [ -z "$ARG_PASS" ]; then
            echo "Config created — edit $INSTALL_DIR/config.json with your credentials"
        fi
    else
        echo "Config already exists, not overwriting"
    fi
    chmod 0600 "$INSTALL_DIR/config.json"

    # Private intermediate files prevent credential exposure during updates.
    if [ -n "$ARG_NVR" ] || [ -n "$ARG_USER" ] || [ -n "$ARG_PASS" ]; then
        if ! command -v jq &>/dev/null; then
            echo "Error: jq is required to set config values"
            exit 1
        fi
        local_cfg="$INSTALL_DIR/config.json"
        tmp_cfg=$(mktemp "$INSTALL_DIR/config.json.tmp.XXXXXX")
        tmp_out=$(mktemp "$INSTALL_DIR/config.json.out.XXXXXX")
        trap 'rm -f "$tmp_cfg" "$tmp_out"' EXIT
        cp "$local_cfg" "$tmp_cfg"
        if ! jq . "$tmp_cfg" >/dev/null 2>&1; then
            echo "Error: $local_cfg is not valid JSON — cannot apply credential flags"
            exit 1
        fi
        if [ -n "$ARG_NVR" ]; then
            jq --rawfile v <(printf '%s' "$ARG_NVR") '.nvr_address = $v' "$tmp_cfg" > "$tmp_out" && mv "$tmp_out" "$tmp_cfg"
        fi
        if [ -n "$ARG_USER" ]; then
            jq --rawfile v <(printf '%s' "$ARG_USER") '.username = $v' "$tmp_cfg" > "$tmp_out" && mv "$tmp_out" "$tmp_cfg"
        fi
        if [ -n "$ARG_PASS" ]; then
            jq --rawfile v <(printf '%s' "$ARG_PASS") '.password = $v' "$tmp_cfg" > "$tmp_out" && mv "$tmp_out" "$tmp_cfg"
        fi
        mv "$tmp_cfg" "$local_cfg"
        chmod 0600 "$local_cfg"
        echo "Config updated with provided credentials"
    fi
)

# Install systemd service
SERVICE_FILE="/etc/systemd/system/$SERVICE_NAME.service"
get_file "ptz-patrol.service" "$SERVICE_FILE"

# Verify service file was created
if [ ! -f "$SERVICE_FILE" ]; then
    echo "Error: Failed to create service file"
    exit 1
fi

# Reload systemd
echo "Reloading systemd configuration..."
systemctl daemon-reload || {
    echo "Error: Failed to reload systemd configuration"
    exit 1
}

# This hook is only for systems that run /data/on_boot.d. The measured recorders do not
# use it, and the systemd unit stayed installed in the measured firmware update.
mkdir -p "$ONBOOT_DIR"
cat > "$ONBOOT_SCRIPT" <<'BOOT'
#!/bin/bash
# Install the dependencies and the unit again if they are missing after a firmware update
/data/ptz-patrol/install.sh --bootstrap
systemctl restart ptz-patrol 2>/dev/null || true
BOOT
chmod +x "$ONBOOT_SCRIPT"
echo "on_boot.d hook installed"

# Record the deployed files after all deploy steps and before the service
# starts, so the daemon's startup log reports this install, not the previous one.
install_ref=$BRANCH
if [[ "$LOCAL_CHECKOUT" == true ]]; then
    install_ref=local
fi
install_info_tmp="$INSTALL_DIR/install-info.tmp.$$"
printf 'ref=%s\ncommit=%s\ninstalled_at=%s\n' "$install_ref" "$INSTALL_COMMIT" "$(date -u +%Y-%m-%dT%H:%M:%SZ)" > "$install_info_tmp"
if [[ -n "$INSTALL_DIRTY" ]]; then
    printf 'dirty=%s\n' "$INSTALL_DIRTY" >> "$install_info_tmp"
fi
mv "$install_info_tmp" "$INSTALL_DIR/install-info"

# Smart service management
if systemctl is-active --quiet "$SERVICE_NAME.service"; then
    echo "Service already running — performing hot update"
    if ! systemctl restart "$SERVICE_NAME.service"; then
        echo "Error: Failed to restart service"
        echo "Check service status with: systemctl status $SERVICE_NAME.service"
        exit 1
    fi
    echo "Service successfully updated and restarted"
else
    echo "Performing fresh installation"
    if ! systemctl enable --now "$SERVICE_NAME.service"; then
        echo "Error: Failed to enable and start service"
        echo "Check service status with: systemctl status $SERVICE_NAME.service"
        exit 1
    fi
    echo "Service successfully enabled and started"
fi

echo ""
echo "Installation successful!"
echo "Configuration: nano $INSTALL_DIR/config.json"
echo "Discovery:     bash $INSTALL_DIR/discover.sh"
echo "Status check:  journalctl -u $SERVICE_NAME.service -f"
