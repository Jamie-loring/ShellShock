#!/bin/bash
# ShellShock Bootstrap Audit
# Mirrors install.sh phases — validates the install is intact.
# Read-only. Does not modify anything.
#
# Usage: audit.sh [--deep]
#   --deep  also launch every tool (proves it runs, not just that a file exists)
#           and report tools installed more than once (apt vs pipx vs go vs
#           release binary), which copy wins on PATH, and the apt version it
#           shadows — i.e. what install.sh could stop installing.
# Run as your normal user, not with sudo (pipx/go tools live in your home).

DEEP=false
for arg in "$@"; do
    case "$arg" in
        --deep|-d) DEEP=true ;;
        -h|--help) sed -n '2,11p' "$0" | sed 's/^# \{0,1\}//'; exit 0 ;;
        *) echo "Unknown option: $arg (try --help)"; exit 2 ;;
    esac
done

# Same PATH order as an interactive ShellShock shell, even if run from a bare one
for d in "$HOME/.local/bin" "$HOME/go/bin" /usr/local/go/bin; do
    [[ ":$PATH:" == *":$d:"* ]] || PATH="$d:$PATH"
done
export PATH
[[ $EUID -eq 0 ]] && echo -e "\033[1;33m[!] Running as root — pipx/go checks will look in /root. Run as your normal user.\033[0m"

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

# ── PHASE 4: ENGAGEMENTS ENCRYPTION ───────────────────────────────────────────
section "Phase 4 — Engagements encryption at rest"
if lsblk -o TYPE -rn 2>/dev/null | grep -qx crypt; then
    pass "Whole-disk encryption (LUKS) active"
elif [[ -f "$HOME/.engagements.cipher/gocryptfs.conf" ]]; then
    pass "gocryptfs vault initialised (~/.engagements.cipher)"
else
    fail "~/engagements is NOT encrypted — no LUKS and no vault. Fix: gocryptfs -init ~/.engagements.cipher"
fi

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

# ── DEEP MODE: LAUNCH CHECKS + DUPLICATE REPORT ──────────────────────────────
if $DEEP; then

# Where a binary came from, judged by its path (and dpkg for system paths)
source_of() {
    local path="$1" real pkg
    real=$(readlink -f "$path" 2>/dev/null || echo "$path")
    case "$real" in
        "$HOME"/.local/share/pipx/*|"$HOME"/.local/pipx/*) echo "pipx" ;;
        "$HOME"/go/bin/*)                                   echo "go install" ;;
        "$HOME"/.local/share/claude/*)                      echo "native installer" ;;
        "$HOME"/.local/bin/*)                               echo "pip --user" ;;
        /usr/local/go/*|/usr/local/go[0-9]*/*)               echo "go tarball" ;;
        /usr/local/*)
            if head -c 64 "$real" 2>/dev/null | grep -q python; then echo "pip (global)"; else echo "release binary"; fi ;;
        *)
            pkg=$(dpkg -S "$real" 2>/dev/null | head -n1 | cut -d: -f1)
            [[ -z "$pkg" ]] && pkg=$(dpkg -S "$path" 2>/dev/null | head -n1 | cut -d: -f1)
            if [[ -n "$pkg" ]]; then echo "apt:$pkg $(dpkg-query -W -f='${Version}' "$pkg" 2>/dev/null)"
            else echo "unknown"; fi ;;
    esac
}

# First line of a tool's version/help output, with ANSI codes and blank lines stripped
first_line() {
    sed -e 's/\x1b\[[0-9;]*[A-Za-z]//g' | grep -v '^[[:space:]]*$' | grep -viE '^(\[|_|\||/|\\|-{3,}|={3,})' | head -n1 | cut -c1-70
}

# probe <command> <args...> — run it, pass if it launches cleanly
LAUNCH_FAILS=()
probe() {
    local bin="$1"; shift
    if ! command -v "$bin" &>/dev/null; then
        warn "$bin — not installed (skipped)"
        return
    fi
    local out rc
    out=$(timeout 20 "$bin" "$@" 2>&1 </dev/null); rc=$?
    if [[ $rc -eq 124 ]]; then
        warn "$bin — timed out after 20s"
    elif [[ $rc -eq 126 || $rc -eq 127 ]] \
      || grep -qE 'Traceback \(most recent|ModuleNotFoundError|ImportError|error while loading shared libraries|cannot execute|Exec format error|LoadError|cannot load such file|GLIBC_[0-9.]+. not found|bad interpreter' <<< "$out"; then
        fail "$bin — broken: $(grep -m1 -E 'Error|error|not found|cannot' <<< "$out" | cut -c1-90)"
        LAUNCH_FAILS+=("$bin")
    else
        pass "$bin — $(first_line <<< "$out")"
    fi
}

section "Deep — Launch checks"
# Active Directory
probe nxc --version
probe secretsdump.py -h
probe certipy -h
probe bloodyAD -h
probe bloodhound-ce-python -h
probe ldapdomaindump -h
probe mitm6 -h
probe coercer -h
probe donpapi -h
probe pypykatz -h
probe powerview -h
probe evil-winrm-py --version
probe evil-winrm --version
probe enum4linux-ng -h
probe kerbrute version
probe sprayhound -h
# Network / pivoting
probe nmap --version
probe rustscan --version
probe naabu -version
probe chisel --version
probe ligolo-proxy -h
probe "$HOME/tools/bloodhound/bloodhound-cli" help
if command -v xfreerdp3 &>/dev/null; then probe xfreerdp3 --version; else probe xfreerdp /version; fi
# Web
probe httpx -version
probe nuclei -version
probe ffuf -V
probe gobuster version
probe feroxbuster --version
probe katana -version
probe subfinder -version
probe dnsx -version
probe interactsh-client -version
probe sqlmap --version
probe git-dumper -h
probe arjun -h
# Shells / transfer
probe penelope -h
probe uploadserver -h
# Pwn / RE / forensics / cracking
probe gdb --version
probe pwndbg --version
probe ROPgadget --version
probe ropper --version
probe one_gadget --version
probe vol -h
probe stegseek --version
probe zsteg --help
probe haiti --version
probe hashcat --version
probe john --list=build-info
# Platform
probe go version
probe claude --version
probe docker --version

section "Deep — Duplicate installs (same command, several copies)"
DUP_COUNT=0
TRIM=()
for bin in nxc netexec NetExec certipy bloodyAD ldapdomaindump mitm6 coercer donpapi pypykatz \
           powerview evil-winrm evil-winrm-py enum4linux-ng penelope uploadserver git-dumper arjun \
           ROPgadget ropper vol chisel kerbrute httpx nuclei ffuf gobuster feroxbuster katana \
           subfinder dnsx naabu interactsh-client rustscan stegseek pwndbg gdb go claude \
           secretsdump.py GetUserSPNs.py getTGT.py ntlmrelayx.py; do
    # De-dupe by resolved path: /bin and /usr/bin are the same dir on merged-/usr systems
    mapfile -t copies < <(type -a -P "$bin" 2>/dev/null | while read -r p; do
        printf '%s\t%s\n' "$(readlink -f "$p")" "$p"; done | awk -F'\t' '!seen[$1]++ {print $2}')
    (( ${#copies[@]} > 1 )) || continue
    DUP_COUNT=$((DUP_COUNT + 1))
    warn "$bin — ${#copies[@]} copies:"
    winner_src=""
    for i in "${!copies[@]}"; do
        src=$(source_of "${copies[$i]}")
        if [[ $i -eq 0 ]]; then
            winner_src="$src"
            echo -e "      ${GREEN}▶ ${copies[$i]}${NC}  ($src)  ← runs"
        else
            echo -e "        ${copies[$i]}  ($src)  ← shadowed"
            [[ "$src" == apt:* ]] && TRIM+=("$bin: Parrot ships ${src#apt:}; ShellShock's ${winner_src} copy wins")
        fi
    done
done
(( DUP_COUNT == 0 )) && pass "No command has more than one copy on PATH"

section "Deep — Same tool under different names"
# impacket: distro scripts (impacket-X) and the pipx install (X.py) side by side
if command -v impacket-secretsdump &>/dev/null && command -v secretsdump.py &>/dev/null; then
    warn "impacket installed twice: $(source_of "$(command -v impacket-secretsdump)") (impacket-*) and $(source_of "$(command -v secretsdump.py)") (*.py) — aliases prefer impacket-*"
    TRIM+=("impacket: distro impacket-scripts present; pipx impacket may be redundant (aliases use impacket-* first)")
else
    pass "impacket: single install"
fi
# Legacy BloodHound collector — its output does not import into BloodHound CE
if command -v bloodhound-python &>/dev/null; then
    warn "bloodhound-python (legacy collector, $(source_of "$(command -v bloodhound-python)")) is installed — its JSON won't import into BloodHound CE; use bloodhound-ce-python"
fi
if command -v enum4linux &>/dev/null && command -v enum4linux-ng &>/dev/null; then
    pass "enum4linux (perl) + enum4linux-ng both present (intentional)"
fi

section "Deep — Trim candidates"
if (( ${#TRIM[@]} == 0 )); then
    pass "Nothing obvious to trim"
else
    for t in "${TRIM[@]}"; do echo -e "  ${CYAN}•${NC} $t"; done
    echo -e "  ${CYAN}Compare versions above: if the apt one is current, install.sh can drop its own copy.${NC}"
fi

fi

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
