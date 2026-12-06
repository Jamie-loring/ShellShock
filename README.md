# ShellShock v3

**Repository:** [Jamie-loring/ShellShock](https://github.com/Jamie-loring/ShellShock)

---

## Overview

ShellShock is an automated pentest environment bootstrap script for **Debian-based** systems. It transforms a fresh install into a complete, production-ready penetration testing box — all with a single command.

```bash
curl -fsSL https://raw.githubusercontent.com/Jamie-loring/ShellShock/main/install.sh -o /tmp/shellshock.sh
sudo bash /tmp/shellshock.sh
```

**The structure is:**
```
https://raw.githubusercontent.com/
  Jamie-loring/           (user)
  ShellShock/             (repo)
  main/               (branch)
  install.sh              (filename)
```

After installation, **reboot** when prompted, then run `~/.config/htb-terminal-setup.sh` to activate terminal colors.

---

## Installation Phases

ShellShock runs through 17 phases automatically:

| Phase | Description |
|-------|-------------|
| 1 | System preparation, time sync (chrony), package updates |
| 2 | VirtualBox Guest Additions (auto-detected) |
| 3 | Core packages (~50 packages) |
| 4 | User account creation, sudo config, directory structure, encryption-at-rest for engagements (whole-disk detection + fallback vault) |
| 5 | Latest stable Go (auto-detected, upgrades old installs) with system-wide PATH config |
| 6 | Shell configuration — ZSH removal, Bash with HTB Pwnbox theme |
| 7 | Python libraries (pip) + CLI tools (pipx, isolated) |
| 8 | Ruby tools (gem) |
| 9 | Go security tools |
| 10 | Repositories, wordlists, target-side binaries, ligolo-ng, BloodHound CE CLI, pwndbg/GEF |
| 11 | Windows binaries |
| 12 | Custom environment file (~/.shellshock_env) with all aliases |
| 13 | Documentation & supplemental scripts |
| 14 | Desktop theme & appearance |
| 15 | Final system configuration, disable default 'user' account |
| 16 | Claude Code CLI installation + default CLAUDE.md |
| 17 | Completion summary & reboot prompt |

---

## What Gets Installed

### Core System Packages

```
curl, wget, git, vim, nano, unzip, p7zip-full, tmux,
build-essential, gcc, g++, make, cmake, pkg-config,
python3, python3-pip, python3-venv, pipx,
ruby, ruby-dev,
nmap, masscan, netcat-traditional, socat, tcpdump, wireshark, tshark,
dnsutils, whois, host, ldap-utils, openssl, jq,
krb5-user, faketime, ntpsec-ntpdate,  # Kerberos client + clock-skew fixes
nikto, sqlmap, whatweb, cewl,
binwalk, steghide, foremost, exiftool, pngcheck,
docker.io, docker-compose,           # BloodHound CE runs in Docker
john, hashcat, hydra, nfs-common, snmp, ftp,
exploitdb, metasploit-framework,
smbclient, cifs-utils, freerdp3-x11,   # optional: installed when the repos carry them
seclists, wordlists, rustscan, wpscan, burpsuite,
mingw-w64, osslsigncode,             # cross-compilation + PE authenticode signing
pass,                                 # GPG-encrypted credential storage
gocryptfs                            # encrypted-at-rest ~/engagements vault
```

### Go Security Tools

Installed to `~/go/bin/`, all in PATH automatically:

| Tool | Purpose |
|------|---------|
| httpx | HTTP probing and analysis |
| subfinder | Subdomain discovery |
| dnsx | DNS query toolkit |
| nuclei | Vulnerability scanner with templates |
| ffuf | Web fuzzer |
| gobuster | Directory/DNS/vhost brute-forcing |
| kerbrute | Kerberos brute-forcing |
| chisel | TCP/UDP tunneling over HTTP |
| interactsh-client | OOB interaction detection (free Burp Collaborator) |
| katana | Web crawler (JS-aware, ProjectDiscovery) |
| naabu | Fast port scanner (ProjectDiscovery suite) |
| gf | Pattern matching / grep on steroids for recon |
| anew | Append-new-lines deduplication tool |

### Python Tools

**Libraries (system-wide pip3)** — importable by plain `python3` for exploit PoCs:
```
impacket, minikerberos, ldap3        # AD protocol libraries (also used by PKINITtools/gMSADumper)
pwntools                             # binary exploitation
pycryptodome, gmpy2, z3-solver       # crypto challenges
scapy                                # packet crafting
flask, paramiko, requests, PyJWT, beautifulsoup4, lxml, pyOpenSSL, python-dotenv
playwright                           # browser automation (XSS/SSRF challenges)
mcp                                  # Model Context Protocol SDK
```

**CLI tools (pipx, one isolated venv each)** — these pin their own dependency
versions (NetExec uses a forked impacket, for instance), so installing them into
the system interpreter made them fight each other and Parrot's python3-* packages:
```
netexec (nxc)                        # crackmapexec successor (from git, per upstream docs)
impacket                             # secretsdump.py, GetUserSPNs.py, ... (aliased without prefix)
certipy-ad, bloodyAD, ldapdomaindump, sprayhound, mitm6, coercer, donpapi, pypykatz
bloodhound-ce                        # bloodhound-ce-python — collector for BloodHound CE
powerview                            # powerview.py — PowerView over LDAP from Linux
evil-winrm-py                        # Python WinRM shell (NTLM/PtH/Kerberos)
enum4linux-ng                        # SMB/LDAP enumeration
penelope-shell-handler               # penelope reverse shell handler
uploadserver, git-dumper, arjun
ROPgadget, ropper, volatility3
```

Cloned helpers: `gMSADumper`, `PKINITtools` (in `~/tools/repos/`, run via aliases).

### Ruby Tools

```
evil-winrm, one_gadget, haiti-hash, zsteg
```

### BloodHound CE

`bloodhound-cli` is installed to `~/tools/bloodhound/`. It isn't started during
install (it pulls ~1 GB of images and prints a one-time admin password):

```bash
bh-up         # first run installs + prints the admin password; later runs just start it
bh-down       # stop the containers
bh-resetpwd   # lost the admin password
```

UI at http://localhost:8080. Collect with `bloodhound-ce-python`, `nxc ldap ... --bloodhound`,
or `SharpHound.exe` — the legacy `bloodhound-python` format does not import into CE.

### Windows Binaries

Pre-downloaded to `~/tools/windows/`:

| Binary | Purpose |
|--------|---------|
| SharpHound.exe | BloodHound CE collector (SpecterOps release) |
| Seatbelt.exe | Windows enumeration (SharpCollection build) |
| Rubeus.exe | Kerberos abuse toolkit (SharpCollection build) |
| PowerView.ps1 | AD enumeration |
| Certify.exe | ADCS certificate exploitation (our Certify-2.0 fork) |
| PrintSpoofer64.exe | Printer spooler token impersonation |
| GodPotato-NET4.exe | Potato-family token impersonation |
| SharpDPAPI.exe | DPAPI credential extraction |
| mimikatz.exe | Credential extraction |
| RunasCs.exe | Run processes as another user with known creds |
| chisel.exe | TCP/UDP tunnel (Windows client) |
| ligolo-agent.exe | ligolo-ng agent for Windows targets |
| nc.exe | Netcat for Windows |

### Quick-Access Scripts

Downloaded to `~/tools/scripts/`:

| Script | Purpose |
|--------|---------|
| linpeas.sh | Linux privilege escalation scanner |
| winpeas.exe | Windows privilege escalation scanner |
| pspy64 | Linux process monitor without root |
| chisel | chisel Linux binary to upload to targets |

Installed system-wide from GitHub releases (or the distro package when available):
`stegseek`, `rustscan`, `feroxbuster`, `pwndbg` (official installer).

### Pivoting: ligolo-ng

`~/tools/ligolo-ng/` holds the proxy plus `agent` (Linux) and `agent.exe` (Windows)
from the latest release. `ligolo` starts the proxy with a self-signed cert.

### Repositories

Auto-cloned to `~/tools/repos/`:

```
SecLists              # -> /usr/share/seclists when the distro package exists, otherwise a clone
PayloadsAllTheThings  # Payload reference
Responder             # LLMNR/NBT-NS/mDNS poisoner
PEASS-ng              # Source for linpeas/winpeas updates
PKINITtools           # Kerberos PKINIT + AD CS relaying, UnPAC-the-hash
gMSADumper            # gMSA password dumping
```

### Wordlists

* **SecLists** — complete collection (symlinked to `~/wordlists/SecLists`)
* **rockyou.txt** — extracted and ready at `~/wordlists/rockyou.txt` (from the `wordlists` package, or SecLists' copy)

---

## Core Commands & Aliases

### Impacket Shortcuts

No more `impacket-` prefix. Works with either the distro's `impacket-*` scripts or
the pipx install's `*.py` scripts. Samba's `smbclient` is no longer shadowed; use
`impacket-smbclient` for impacket's.

```bash
secretsdump             # impacket-secretsdump
GetNPUsers              # impacket-GetNPUsers
GetUserSPNs             # impacket-GetUserSPNs
psexec                  # impacket-psexec
wmiexec                 # impacket-wmiexec
dcomexec                # impacket-dcomexec
atexec                  # impacket-atexec
smbexec                 # impacket-smbexec
smbserver               # impacket-smbserver
GetADUsers              # impacket-GetADUsers
GetADComputers          # impacket-GetADComputers
getTGT                  # impacket-getTGT
getST                   # impacket-getST
ticketer                # impacket-ticketer
lookupsid               # impacket-lookupsid
reg                     # impacket-reg
rpcdump                 # impacket-rpcdump
samrdump                # impacket-samrdump
```

### Tool Shortcuts

```bash
responder               # sudo Responder.py from ~/tools/repos/
gettgtpkinit            # PKINITtools/gettgtpkinit.py
getnthash               # PKINITtools/getnthash.py
gMSADumper              # gMSADumper/gMSADumper.py
linpeas                 # ~/tools/scripts/linpeas.sh
winpeas                 # ~/tools/scripts/winpeas.exe
ligolo                  # ligolo-ng proxy (-selfcert)
bh-up / bh-down         # BloodHound CE
serve [port]            # HTTP server; upserve [port] adds an upload endpoint
clocksync <dc-ip>       # fix Kerberos clock skew (pauses chrony); clockrestore undoes it
```

### HTB Workflow

See [Whole-Disk Encryption](#whole-disk-encryption) above — `~/engagements` is
either already covered by whole-disk LUKS, or (as a fallback) is itself a
[gocryptfs](https://github.com/rfjakob/gocryptfs)-encrypted vault, readable only
once unlocked, with ciphertext stored in `~/.engagements.cipher`. The vault
passphrase (fallback case only) is set during install (Phase 4) and is never
stored, so it's re-entered each session.

```bash
unlock-engagements       # Unlock the vault if one exists (prompts for passphrase) — run first each session
lock-engagements         # Lock (unmount) the vault when done
htb-new machine          # Create new engagement directory structure
htb machine              # Navigate to engagement directory
htb-list                 # List all engagements
```

`htb-new`, `htb`, and `htb-list` auto-detect whether a fallback vault exists; if
one does, they refuse to run while it's locked, so engagement data can't
accidentally land as plaintext on the underlying filesystem. If whole-disk
encryption is active instead, there's no vault to unlock and they just work.

Auto-creates:
```
~/engagements/machine/
├── nmap/
├── loot/
├── exploit/
└── www/
```

### Network & Recon

```bash
sweep 10.10.10.0/24     # Quick ping sweep
portscan <target>       # Fast full port scan (-p- -T4 --min-rate 1000)
dirscan <url>           # Directory brute-force with gobuster
myip                    # Show network interfaces
htbip                   # Show HTB VPN IP (tun0)
vpncheck                # Check VPN connection status
ports                   # netstat -tulanp
listening               # ss -tulpn
```

### File Operations

```bash
serve [port]            # Quick HTTP server (default: 8000)
smbserve [share] [path] # Quick SMB server with impacket
extract <file>          # Universal archive extractor
```

### System Aliases

```bash
# Navigation
ll, la, l               # ls variants
.., ..., ....           # cd up directories
home, ~                 # cd home

# History
h                       # history
hg                      # history | grep

# Files
c                       # clear
cc                      # claude --dangerously-skip-permissions
count                   # wc -l
mkdir                   # mkdir -pv (auto-create parents)
df, du, free            # human-readable by default
path                    # show PATH one per line
now                     # timestamp

# Process
psg                     # ps aux | grep
topcpu                  # top CPU consumers
topmem                  # top memory consumers

# Git
gs, ga, gc, gp          # status, add, commit, push
gl                      # log --oneline --graph
gd                      # diff

# Python
python                  # python3
pip                     # pip3
venv                    # python3 -m venv

# Compression
tarc, tarx, tart        # tar create, extract, list

# Permissions
chmod-x                 # chmod +x
chown-me                # sudo chown -R $USER:$USER

# Safety (interactive prompts)
rm, cp, mv, ln          # -i flag by default
```

---

## Supplemental Scripts

Cloned from the repository to `~/Desktop/ShellShock-Scripts/`:

| Script | Purpose |
|--------|---------|
| end-engagement.sh | Archive engagement data, reset configs, clear credentials |
| tools-update.sh | Update Git repos, Go tools, and specific tools (nuclei, msf, searchsploit) |
| shellshock-darkmode.sh | Apply system-wide dark mode |

### Post-Clone Fixes

The installer automatically patches supplemental scripts after cloning:

* **end-engagement.sh** — filename spaces removed (prevents `bash: ./: Is a directory` errors)
* **end-engagement.sh** — Firefox saved passwords/credentials cleanup added (`logins.json`, `key4.db`, `signons.sqlite`)
* **tools-update.sh** — `TOOLS_DIR` corrected to `~/tools/repos/` to match actual directory structure

### End Engagement Cleanup

`end-engagement.sh` archives and resets between engagements:

**Archives:** engagement directories, bash history, /etc/hosts, Kerberos config, proxychains config, SSH known_hosts, Kerberos tickets, Burp/ZAP state, BloodHound data, Responder logs, nmap scans

**Resets:** /etc/hosts, /etc/krb5.conf, proxychains, shell history, temp files, system logs

**Clears:** Firefox cookies, saved usernames/passwords, form history, session data, cached credentials (NetExec, CrackMapExec)

### Tools Updater

`tools-update.sh` provides interactive or automated updates:

```bash
./tools-update.sh              # Interactive menu
./tools-update.sh -a           # Auto-update everything
./tools-update.sh -g           # Git repos only
./tools-update.sh --go-only    # Go tools only
./tools-update.sh -s           # Specific tools (nuclei templates, msf, searchsploit)
```

---

## Shell Environment

### Bash Configuration

* ZSH fully purged (causes command truncation during engagements)
* HTB Pwnbox-style two-line prompt: `┌──(user㉿hostname)-[~/path]` / `└─$`
* Extended history: 10,000 lines, deduplication, append mode
* HTB color scheme: green directories, cyan executables
* Custom dircolors for consistent theming

### Terminal Profile

After first login, run:

```bash
~/.config/htb-terminal-setup.sh
```

Creates an "HTB Pwnbox" terminal profile with:
* Dark background (`#0a0e14`)
* Green text (`#9fef00`)
* HTB color palette
* Monospace 11pt font

**MATE Terminal (Parrot OS):** Right-click → Profiles → ShellShock

**GNOME Terminal:** Set as default automatically

---

## Directory Structure

```
~/
├── engagements/              # Pentest engagement directories (encrypted at rest — see Whole-Disk Encryption)
├── .engagements.cipher/      # Fallback vault ciphertext (only present without whole-disk encryption)
├── tools/
│   ├── repos/                # Git clones (SecLists, PEASS, PayloadsAllTheThings, penelope)
│   ├── scripts/              # Quick-access scripts (linpeas, winpeas, penelope)
│   └── windows/              # Windows binaries (Rubeus, SharpHound, Seatbelt, PowerView)
├── wordlists/
│   ├── SecLists -> ~/tools/repos/SecLists
│   └── rockyou.txt
├── go/bin/                   # Go tools (httpx, nuclei, ffuf, gobuster, etc.)
├── Desktop/
│   ├── SHELLSHOCK-DOCS/      # Reference documentation
│   └── ShellShock-Scripts/   # Supplemental utilities
└── .config/
    └── htb-terminal-setup.sh # Terminal color installer
```

### Documentation

```
~/Desktop/SHELLSHOCK-DOCS/
├── ALIASES.txt               # Complete alias reference
├── HTB-WORKFLOW.txt          # Engagement workflow guide
├── IMPACKET.txt              # Impacket tools quick reference
├── TOOLS.txt                 # Installed tools and locations
└── QUICK-START.txt           # Getting started guide
```

---

## VirtualBox Integration

* Auto-detects Oracle VirtualBox guests via `dmidecode` and `lspci`
* Downloads and installs matching Guest Additions ISO
* Fallback to v7.1.4 if version detection fails
* Enables clipboard sharing, drag & drop, shared folders

**Recommended VM settings (Parrot 7.x):**
* Start from the **Security Edition OVA** (File → Import Appliance). The Hyprland edition needs real GPU acceleration and drops to a fallback shell in VirtualBox.
* 4 GB+ RAM, 2+ CPUs, EFI on.
* **Invisible mouse pointer (clicks still work)?** It's a host-side display setting, not the guest: power off and change Settings → Display → Graphics Controller (switching VMSVGA ↔ VBoxSVGA fixed it on a Parrot 7.5 test VM). No in-guest cursor theme or driver change helps.

---

## User Account Setup

* Prompts for a dedicated pentesting username (default: current user or `pentester`)
* Validates against reserved system names (root, daemon, user, www-data, etc.)
* Creates account with sudo + docker group membership
* Configures passwordless sudo
* Disables Parrot's default `user` account (locked, expired, nologin shell, hidden from display manager)

---

## Whole-Disk Encryption

Loot, creds, and hashes deserve real encryption at rest. There are two layers, and
`install.sh` picks between them automatically:

**Preferred: whole-disk LUKS, set up at OS-install time.** `install.sh` runs
*after* the OS is already installed, so it can't retrofit encryption onto an
already-partitioned, already-populated disk — that has to happen during
partitioning, before any data exists. Use [`autoinstall/preseed-luks.cfg`](autoinstall/preseed-luks.cfg)
with a Debian/Parrot netinst (classic debian-installer) for guided partitioning
with encrypted LVM, or pick the equivalent "Erase disk (encrypted)" option if
your installer is Calamares. One passphrase, entered once at boot — everything
on disk is covered, transparently, with no extra commands during a session.

**Fallback: per-directory `~/engagements` vault (gocryptfs).** If `install.sh`
doesn't detect a LUKS/dm-crypt device at install time, it encrypts just
`~/engagements` instead of leaving it as plaintext — see [HTB Workflow](#htb-workflow)
below for `unlock-engagements`/`lock-engagements`. This is strictly a fallback:
it only protects one directory, and it requires unlocking each session, unlike
real whole-disk encryption.

`htb-new`, `htb`, and `htb-list` auto-detect which case applies, so they behave
identically either way — no vault, no extra step, when whole-disk encryption
already has `~/engagements` covered.

---

## Supported Systems

Tested and optimized for:

* **Parrot Security OS** (Debian-based, preferred)
* **Kali Linux** (Debian-based)
* Other Debian-based distributions

---

## Smart Detection

ShellShock won't reinstall what's already there:

* Checks for existing packages before installing
* Skips already-cloned Git repositories
* Detects existing Go installation
* Verifies user account before creating
* Checks for existing VirtualBox Guest Additions

---

## Changelog

### Unreleased — tool stack modernization (Dec 2026)
* Go: installs the latest stable release (was pinned to EOL 1.23.3) and upgrades older installs; current nuclei/httpx need Go 1.26+
* Python: CLI tools (NetExec, impacket, Certipy, bloodyAD, mitm6, etc.) moved to pipx; global pip is for importable libraries only. Legacy global installs are removed. Fixed the idempotency check that reinstalled PyJWT/bs4/dotenv/etc. every run
* BloodHound: `bloodhound` (legacy collector) → `bloodhound-ce`; SharpHound from SpecterOps (repo moved); added `bloodhound-cli` + `bh-up`/`bh-down`
* ligolo-ng from release binaries (proxy + Linux/Windows agents) instead of `go install` (which produced a binary named `proxy`)
* pwndbg via the official installer (standalone `pwndbg` command); `gdb` keeps GEF. The old setup.sh ran as root and configured root's gdb
* rustscan fixed (2.4.x releases ship zips, not a bare .deb); SecLists no longer duplicated (distro package preferred over clone); rockyou fallback from SecLists
* GhostPack binaries from SharpCollection (stale mirror kept as fallback); added RunasCs
* Claude Code via the native installer instead of `npm -g`
* Added: krb5-user, faketime, ntpdate (`clocksync`), xfreerdp, jq, cewl, pngcheck, docker-compose, evil-winrm-py, powerview.py, git-dumper, arjun, uploadserver (`upserve`), volatility3, zsteg, gmpy2, z3-solver
* Dropped: open-interpreter (no release since Oct 2024), dirb and wfuzz (unmaintained; ffuf/feroxbuster/gobuster cover them)
* Fixes: `serve` alias overrode the `serve <port>` function; `smbclient` alias shadowed Samba; script died under `set -u` when run directly as root; tools-update.sh exited after its first repo (`((x++))` under `set -e`) and its Go list drifted from install.sh — it now reads `~/.config/shellshock/go-tools.list` and also upgrades pipx tools, gems and pwndbg
* Desktop (Parrot 7 defaults to KDE): KDE/SDDM is only removed after a MATE session and LightDM are installed; otherwise KDE is left in place
* Fixes from the in-VM audit: the gocryptfs vault no longer gets an empty passphrase from leftover keypresses (stdin drained, read from /dev/tty, 3 retries), and the summary/helpers/audit now say plainly when `~/engagements` is NOT encrypted instead of assuming whole-disk encryption; Go tools build with `-p=1` plus a temporary swapfile on <8 GB VMs (nuclei's linker was OOM-killed); DonPAPI from git (PyPI release can't build on Python 3.13); chisel.exe handles the new `.zip` asset; stegseek asset pattern fixed; ligolo `setcap` moved after the `chown` that was clearing it; package names updated for Debian 13 (`bind9-dnsutils`, `libimage-exiftool-perl`, dropped `software-properties-common`)
* Fixes from the first Parrot 7.5 VM run: LightDM is made the display manager *after* the KDE purge (the alias was left pointing at the purged SDDM → boot to tty); the full MATE core (settings daemon, schemas, icon/cursor themes) is installed when replacing KDE; `~/.local/bin` is put on PATH in `.shellshock_env` (pipx tools and Claude Code were "command not found")
* Added transparent whole-disk encryption support: `autoinstall/preseed-luks.cfg` for guided encrypted-LVM partitioning at OS-install time (passphrase deliberately left interactive, not preseeded, since this repo is public)
* `install.sh` (Phase 4) now detects an existing LUKS/dm-crypt layout; if none is found, `~/engagements` falls back to a gocryptfs-encrypted vault instead of staying plaintext, with ciphertext in `~/.engagements.cipher`
* Added `unlock-engagements` / `lock-engagements` shell functions; `htb-new`, `htb`, and `htb-list` auto-detect whether a fallback vault exists and refuse to run while it's locked — no-op (zero friction) when whole-disk encryption already covers it
* Added `gocryptfs` to CORE_PACKAGES
* Updated default `CLAUDE.md` template, generated `HTB-WORKFLOW.txt` docs, and install-complete banner to reflect the new encryption-at-rest workflow

### v3 (May 2026)
* Added `osslsigncode` to CORE_PACKAGES for PE authenticode signing
* Added `open-interpreter` (0.4.3) to Python tools — LLM-powered code execution agent
* README: updated Core System Packages and Python tools sections

### v2.4 (March 2026)
* Added Claude Code CLI installation (Phase 16) with default CLAUDE.md template
* Added `pass` to CORE_PACKAGES for GPG-encrypted credential storage
* Added `mcp` (Model Context Protocol Python SDK) to Python tools
* README: added MCP and Claude Code sections

### v2.3 (February 2026)
* Fixed `end engagement.sh` filename (space → hyphen) via post-clone patch
* Fixed `tools-update.sh` TOOLS_DIR path to match `~/tools/repos/`
* Added Firefox saved password cleanup to end-engagement.sh (`logins.json`, `key4.db`, `signons.sqlite`)
* Added `john` alias mapping to `/usr/sbin/john` (not in user PATH on Debian)
* Removed duplicate `john` entry from CORE_PACKAGES

### v2.2 (December 2025)
* 15-phase installation pipeline
* HTB Pwnbox terminal color scheme
* Comprehensive alias system
* Supplemental scripts auto-clone from GitHub
* VirtualBox Guest Additions auto-detection and install
* Default 'user' account disable for Parrot OS
* Documentation generation

---



---

## MCP (Model Context Protocol)

The MCP Python SDK (`pip3 install mcp`) ships as part of the ShellShock Python stack.

**Dedicated repo:** [Jamie-loring/claude-mcp](https://github.com/Jamie-loring/claude-mcp)

Includes configuration reference, CLAUDE.md guide, persistent memory docs, and ready-to-use example servers (pentest tools wrapper, engagement notes server).

---

---

---

## Claude Code

Claude Code is Anthropic's AI CLI for software engineering and automation, running natively in the terminal alongside your pentesting workflow.

### Installation

ShellShock installs Claude Code automatically with Anthropic's native installer
(per-user, auto-updating). Manual install, as your normal user:

```bash
curl -fsSL https://claude.ai/install.sh | bash
```

### Settings

`~/.claude/settings.json` — global configuration:

```json
{
  "autoApproveTools": ["bash"],
  "skipDangerousModePermissionPrompt": true,
  "mcpServers": {},
  "hooks": {}
}
```

### Hooks

Hooks intercept tool calls before or after execution — useful for guardrails, logging, or enforcement:

```json
{
  "hooks": {
    "PreToolUse": [{
      "matcher": "Bash",
      "hooks": [{
        "type": "command",
        "command": "INPUT=$(cat); CMD=$(echo \"$INPUT\" | jq -r '.tool_input.command // empty'); if echo \"$CMD\" | grep -q 'pattern-to-block'; then echo '{\"continue\":false,\"stopReason\":\"Blocked: reason\"}'  ; fi"
      }]
    }]
  }
}
```

### CLAUDE.md

Drop a `CLAUDE.md` in any project directory to give Claude standing instructions for that context. Claude Code reads all CLAUDE.md files from the working directory up to `~/`:

```markdown
# Project — Standing Instructions

## Autonomy
Claude can freely modify files and run commands in this project.
No need to ask before editing, rebuilding, or restarting services.

## Constraints
- Never commit credentials to git
- Back up browser-profile volume before any destructive container action

## Context
<project-specific knowledge — architecture, quirks, important paths>
```

### Persistent Memory

Claude Code stores structured memory across sessions at:
```
~/.claude/projects/<working-dir-hash>/memory/
├── MEMORY.md           — index file (loaded every session)
├── user_profile.md     — who you are, preferences
├── feedback_*.md       — corrections and validated approaches
├── project_*.md        — active project state and goals
└── reference_*.md      — pointers to external systems
```

Memory types: `user`, `feedback`, `project`, `reference`. Claude reads these automatically and writes new entries as it learns your workflow.

### MCP Integration

See the [MCP section](#mcp-model-context-protocol) above. MCP servers registered in `~/.claude/settings.json` are available as native tools in every Claude Code session.

---

## Legal & Ethics

> *"Just because you can, doesn't mean you should."*

* Always get explicit permission before testing
* Stay within scope
* Be ethical, responsible, and lawful

This script is **100% free** to modify and distribute — but you **cannot charge** for it.

---

**Author:** Jamie Loring
**Last Updated:** May 2026

