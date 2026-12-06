#!/bin/bash
# ShellShock Bootstrap Audit
# Mirrors install.sh phases — validates the install is intact.
# Read-only. Does not modify anything.

RED='\033[0;31m'
GREEN='\033[0;32m'
YELLOW='\033[1;33m'
CYAN='\033[0;36m'
BOLD='\033[1m'
NC='\033[0m'

PASS=0; FAIL=0; WARN=0

pass() { echo -e "  ${GREEN}[PASS]${NC} $1"; PASS=$((PASS+1)); }
fail() { echo -e "  ${RED}[FAIL]${NC} $1"; FAIL=$((FAIL+1)); }
warn() { echo -e "  ${YELLOW}[WARN]${NC} $1"; WARN=$((WARN+1)); }
section() { echo -e "\n${CYAN}${BOLD}── $1 ──${NC}"; }

cmd() {
    if command -v "$1" &>/dev/null; then pass "$1"
    else fail "$1 not in PATH"; fi
}
file() {
    local path="$1" label="${2:-$1}"
    if [[ -f "$path" && -s "$path" ]]; then pass "$label"
    elif [[ -f "$path" ]]; then fail "$label (empty — download failed)"
    else fail "$label missing"; fi
}
dir() {
    if [[ -d "$1" ]]; then pass "${2:-$1}"
    else fail "${2:-$1} missing"; fi
}
pkg() {
    if dpkg -l "$1" 2>/dev/null | grep -q "^ii"; then pass "$1"
    else fail "$1 not installed"; fi
}
pymod() {
    if python3 -c "import $1" 2>/dev/null; then pass "$1 (python)"
    else fail "$1 (python) not importable"; fi
}
pipx_pkg() {
    if pipx list --short 2>/dev/null | awk '{print tolower($1)}' | grep -qx "${1,,}"; then pass "$1 (pipx)"
    else fail "$1 (pipx) not installed"; fi
}
gem_pkg() {
    if gem list -i "$1" &>/dev/null; then pass "$1 (gem)"
    else fail "$1 (gem) not installed"; fi
}
gobin() {
    # $1 = tool name for display; $2 = actual binary name if different (e.g. ligolo-ng -> proxy)
    local tool="$1" binary="${2:-$1}"
    if [[ -f "$HOME/go/bin/$binary" ]] || command -v "$binary" &>/dev/null; then pass "$tool (go)"
    else fail "$tool (go) missing — reinstall: go install"; fi
}

echo -e "${BOLD}ShellShock Bootstrap Audit${NC}  —  $(date)"
echo -e "Home: $HOME"

# ── PHASE 3: CORE PACKAGES ────────────────────────────────────────────────────
section "Phase 3 — Core Packages"
for p in curl wget git vim tmux unzip p7zip-full build-essential gcc make cmake \
          python3 python3-pip pipx ruby ruby-dev \
          nmap masscan socat tcpdump wireshark tshark ldap-utils openvpn \
          nikto sqlmap whatweb cewl jq krb5-user faketime \
          gdb patchelf nasm mingw-w64 osslsigncode \
          binwalk steghide foremost pngcheck \
          john hashcat hydra \
          enum4linux smbmap nbtscan \
          metasploit-framework exploitdb \
          proxychains4 sshpass rlwrap; do
    pkg "$p"
done
# Tools where package name differs across Debian/Parrot versions — check binary
cmd dig      # dnsutils / bind9-dnsutils
cmd nslookup # dnsutils / bind9-dnsutils
cmd exiftool # libimage-exiftool-perl
{ command -v xfreerdp || command -v xfreerdp3; } &>/dev/null && pass "xfreerdp" || fail "xfreerdp/xfreerdp3 not in PATH"
cmd ntpdate  # ntpsec-ntpdate / ntpdate
# nodejs/npm may come from nodesource (not debian repos) — check binary
cmd node; cmd npm
# docker may be installed as docker-ce rather than docker.io
command -v docker &>/dev/null && pass "docker" || pkg docker.io

# ── PHASE 5: GO ───────────────────────────────────────────────────────────────
section "Phase 5 — Go"
if [[ -f /usr/local/go/bin/go ]]; then
    pass "Go installed: $(/usr/local/go/bin/go version 2>/dev/null)"
    GO_MINOR=$(/usr/local/go/bin/go env GOVERSION 2>/dev/null | sed -E 's/^go1\.([0-9]+).*/\1/')
    [[ "${GO_MINOR:-0}" -ge 26 ]] || warn "Go is older than 1.26 — nuclei/httpx need newer; re-run install.sh to upgrade"
else
    fail "Go not found at /usr/local/go/bin/go"
fi

# ── PHASE 6: SHELL ENVIRONMENT ────────────────────────────────────────────────
section "Phase 6 — Shell Environment"
file "$HOME/.shellshock_env" "~/.shellshock_env"
if grep -q "shellshock_env" "$HOME/.bashrc" 2>/dev/null \
   || grep -q "shellshock_env" "$HOME/.zshrc" 2>/dev/null \
   || grep -q "shellshock_env" "$HOME/.profile" 2>/dev/null; then
    pass "~/.shellshock_env sourced by shell config"
else
    warn "~/.shellshock_env not referenced in .bashrc / .zshrc / .profile"
fi

# ── PHASE 7: PYTHON TOOLS ─────────────────────────────────────────────────────
section "Phase 7 — Python Tools"
for m in impacket minikerberos ldap3 pwn Crypto gmpy2 z3 scapy \
          flask paramiko jwt requests bs4 lxml OpenSSL \
          dotenv mcp playwright; do
    pymod "$m"
done
cmd nxc; cmd netexec
for p in netexec impacket certipy-ad bloodyad bloodhound-ce ldapdomaindump sprayhound \
         mitm6 coercer donpapi pypykatz powerview evil-winrm-py enum4linux-ng \
         penelope-shell-handler uploadserver git-dumper arjun ropgadget ropper volatility3; do
    pipx_pkg "$p"
done
cmd bloodhound-ce-python; cmd certipy; cmd penelope; cmd enum4linux-ng; cmd vol
# crackmapexec superseded by nxc; open-interpreter dropped — not checked

# Cloned helper repos (run with system python + global impacket)
dir "$HOME/tools/repos/gMSADumper" "gMSADumper repo"
dir "$HOME/tools/repos/PKINITtools" "PKINITtools repo"

# ── PHASE 8: RUBY TOOLS ───────────────────────────────────────────────────────
section "Phase 8 — Ruby Tools"
gem_pkg evil-winrm
gem_pkg one_gadget
gem_pkg haiti-hash
gem_pkg zsteg

# ── PHASE 9: GO SECURITY TOOLS ───────────────────────────────────────────────
section "Phase 9 — Go Security Tools"
gobin httpx; gobin subfinder; gobin dnsx; gobin nuclei; gobin ffuf
gobin gobuster; gobin kerbrute; gobin chisel; gobin interactsh-client
gobin katana; gobin naabu; gobin gf; gobin anew
[[ -f "$HOME/.config/shellshock/go-tools.list" ]] && pass "go-tools.list manifest (used by tools-update.sh)" \
    || warn "~/.config/shellshock/go-tools.list missing — re-run install.sh"

# ── PHASE 10: REPOS, WORDLISTS & SCRIPTS ─────────────────────────────────────
section "Phase 10 — Repos"
for r in SecLists PayloadsAllTheThings Responder PEASS-ng; do
    dir "$HOME/tools/repos/$r" "$r"
done

section "Phase 10 — Wordlists"
dir  "$HOME/wordlists/SecLists"          "~/wordlists/SecLists"
file "$HOME/wordlists/rockyou.txt"       "rockyou.txt"
for l in common-dirs big-dirs medium-dirs dirbuster-medium dirbuster-small \
          params subdomains-5k subdomains-20k vhosts; do
    [[ -e "$HOME/wordlists/${l}.txt" ]] && pass "wordlist symlink: ${l}.txt" \
        || warn "wordlist symlink missing: ${l}.txt (non-critical)"
done

section "Phase 10 — Quick-Access Scripts"
file "$HOME/tools/scripts/linpeas.sh"   "linpeas.sh"
file "$HOME/tools/scripts/winpeas.exe"  "winpeas.exe"
file "$HOME/tools/scripts/pspy64"       "pspy64"
file "$HOME/tools/scripts/chisel"       "chisel (linux target binary)"
cmd stegseek
cmd feroxbuster
cmd rustscan

section "Phase 10 — Pivoting & BloodHound CE"
file "$HOME/tools/ligolo-ng/proxy"     "ligolo-ng proxy"
file "$HOME/tools/ligolo-ng/agent"     "ligolo-ng agent (linux)"
file "$HOME/tools/ligolo-ng/agent.exe" "ligolo-ng agent (windows)"
file "$HOME/tools/bloodhound/bloodhound-cli" "bloodhound-cli"
command -v docker &>/dev/null && { docker compose version &>/dev/null || command -v docker-compose &>/dev/null; } \
    && pass "docker compose available" || warn "docker compose not available — BloodHound CE (bh-up) needs it"

# ── PHASE 10.5: BINARY EXPLOITATION ──────────────────────────────────────────
section "Phase 10.5 — Binary Exploitation"
cmd pwndbg
if [[ -f "$HOME/.gdbinit" ]] && grep -q "gef" "$HOME/.gdbinit" 2>/dev/null; then
    pass ".gdbinit loads GEF"
else
    warn ".gdbinit not configured — GEF won't auto-load in gdb"
fi
[[ -f "$HOME/.gdbinit-gef.py" ]] && pass "gef downloaded" || warn "gef not downloaded (~/.gdbinit-gef.py missing)"

# ── PHASE 11: WINDOWS BINARIES ───────────────────────────────────────────────
section "Phase 11 — Windows Binaries"
WIN="$HOME/tools/windows"
file "$WIN/SharpHound.exe"      "SharpHound.exe"
file "$WIN/Rubeus.exe"          "Rubeus.exe"
file "$WIN/Seatbelt.exe"        "Seatbelt.exe"
file "$WIN/PowerView.ps1"       "PowerView.ps1"
file "$WIN/Certify.exe"         "Certify.exe"
file "$WIN/PrintSpoofer64.exe"  "PrintSpoofer64.exe"
file "$WIN/GodPotato-NET4.exe"  "GodPotato-NET4.exe"
file "$WIN/SharpDPAPI.exe"      "SharpDPAPI.exe"
file "$WIN/mimikatz.exe"        "mimikatz.exe"
file "$WIN/chisel.exe"          "chisel.exe"
file "$WIN/nc.exe"              "nc.exe"
file "$WIN/RunasCs.exe"         "RunasCs.exe"
file "$WIN/ligolo-agent.exe"    "ligolo-agent.exe"

# ── PHASE 12: CUSTOM ENVIRONMENT ─────────────────────────────────────────────
section "Phase 12 — Custom Environment"
if [[ -f "$HOME/.shellshock_env" ]]; then
    pass "~/.shellshock_env exists"
    shopt -s expand_aliases
    source "$HOME/.shellshock_env" 2>/dev/null
    for a in secretsdump GetNPUsers GetUserSPNs getTGT getST smbserver psexec wmiexec; do
        if alias "$a" &>/dev/null; then pass "alias: $a"
        else fail "alias: $a not defined — re-source ~/.shellshock_env"; fi
    done
else
    fail "~/.shellshock_env missing"
fi

# ── PHASE 16: CLAUDE CODE ─────────────────────────────────────────────────────
section "Phase 16 — Claude Code"
cmd claude
[[ -f "$HOME/CLAUDE.md" ]] && pass "CLAUDE.md present" \
    || warn "CLAUDE.md missing from ~"

# ── SUMMARY ──────────────────────────────────────────────────────────────────
TOTAL=$((PASS + FAIL + WARN))
echo ""
echo -e "${BOLD}────────────────────────────────────${NC}"
echo -e "${BOLD}$TOTAL checks${NC}"
echo -e "  ${GREEN}Pass:${NC}  $PASS"
echo -e "  ${YELLOW}Warn:${NC}  $WARN"
echo -e "  ${RED}Fail:${NC}  $FAIL"
echo -e "${BOLD}────────────────────────────────────${NC}"

[[ $FAIL -gt 0 ]] \
    && echo -e "\n${RED}Incomplete. Review FAILs above.${NC}" && exit 1 \
    || echo -e "\n${GREEN}All checks passed.${NC}" && exit 0
