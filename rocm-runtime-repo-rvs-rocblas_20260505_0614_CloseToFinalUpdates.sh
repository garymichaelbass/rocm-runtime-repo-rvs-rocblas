#!/usr/bin/env bash
#
#===============================================================================
# File:           rocm-runtime-repo-rvs-rocblas_20260504_2300_FailListAndGraphicsRepoFix.sh
# Author:         Gary Bass
# Version:        1.0
# Summary:        ROCm Installer for Runtime, Repository, Validation Suite (RVS), and rocBLAS on Ubuntu
# Execution:      bash rocm-runtime-repo-rvs-rocblas_20260504_2300_FailListAndGraphicsRepoFix.sh
# Options:        --mode=local|remote, --help
# Requirements:   Ubuntu fresh install server
# Environment(s): Ubuntu 24.04, Ubuntu 22.04
# Dependencies:   BASH >= 5, ROCm >= 7.2
# Variables:      CONFIG_FILE, SSH_USER, SSH_KEY, SSH_KEY_WIN, REMOTE_IP, ROCM_VERSION,
#                 AMDGPU_DEB_VERSION, SKIP_COMPLETED, ROCBLAS_BUILD_TIMEOUT, EXPECTED_AMDGPU_DEB_SHA256
# Repository:     https://github.com/garymichaelbass/rocm-runtime-repo-rvs-rocblas
# License:        MIT
#
# See README.md for full documentation, configuration options,
# troubleshooting, and detailed sweep parameters.
# =============================================================================
#
# DESCRIPTION:
#   Dual-mode installer that performs the following on an Ubuntu 24.04 (noble)
#   or 22.04 (jammy) host:
#
#       STEP 1 : Install ROCm Runtime Tools (includes 2 reboots)
#       STEP 2 : Configure ROCm Environment and Repository
#       STEP 3 : Install ROCm Validation Suite (RVS)
#       STEP 4 : Compile ROCm Benchmark Code (rocBLAS clients)
#       STEP 5 : Run end-to-end Validation
#
#   The script can run in either of two modes, selected at startup:
#
#     1) Run remotely  — the script runs on a workstation (e.g., Windows
#                        Git-Bash) and uses SSH to drive the install on a
#                        remote AMD Developer Cloud Ubuntu VM. The two
#                        reboots happen on the remote VM; the controller
#                        polls for it to come back online via
#                        wait_for_system_online and continues.
#
#     2) Run locally   — the script runs DIRECTLY on the AMD Developer Cloud
#                        Ubuntu VM that is being installed. To survive the
#                        two reboots required by the install, the script
#                        installs a one-shot systemd unit
#                        (rocm-install-resume.service) that re-launches the
#                        script with --resume after each boot. State is
#                        persisted to ~/.rocm-install-state/resume.env so the
#                        resumed instance picks up where the previous one
#                        left off and continues writing to the same
#                        outputs/<TIMESTAMP>/ directory. The systemd unit is
#                        automatically removed on successful completion.
#
#   All output is captured into outputs/YYYYMMDD_HHMMSS/ (the same directory
#   is reused across resumes).
#
#   See AMD ROCm install docs: https://rocm.docs.amd.com/projects/install-on-linux/en/latest/
#
# FEATURES:
#   - User prompt on startup to choose mode (local vs. remote)
#   - Local mode: survives two reboots via a self-installing systemd one-shot
#     resume service and a persistent resume-state file
#   - Local mode: auto re-execs as root if invoked unprivileged (so sudo is
#     only prompted once, and post-reboot systemd execution is consistent)
#   - Remote mode: SSH-Agent based key management
#   - Idempotent execution: completed phases are skipped on re-run
#   - All apt operations use apt-get (scripting-stable interface) and run with
#     DEBIAN_FRONTEND=noninteractive for clean non-TTY output
#   - Per-run output directory under outputs/YYYYMMDD_HHMMSS/
#   - outputs/latest/ is a fresh COPY of the most recent run (no symlinks)
#   - Auto-detects Ubuntu codename (noble/jammy) and GPU arch (gfx9xx) at runtime
#   - Persists PATH/LD_LIBRARY_PATH via /etc/profile.d and /etc/ld.so.conf.d
#   - SHA256 checksum verification of the AMD GPU installer .deb (when configured)
#   - Per-boot journalctl capture (current + previous + previous-previous)
#   - Post-install validation produces a dedicated validation.txt:
#       rocminfo, hipconfig, rocblas-bench SGEMM, RVS gpup_single.conf
#     A failure in validation marks the overall run as FAIL.
#
# OUTPUT DIRECTORY LAYOUT (./outputs/<TIMESTAMP>/):
#   run.log                   Full transcript of the script (stdout + stderr).
#   commands_executed.sh      Annotated record of every command that was
#                             executed against the target Ubuntu host.
#                             In remote mode these were run via SSH on
#                             $REMOTE_HOST (do not re-run locally).
#                             In local mode these were run directly on
#                             $REMOTE_HOSTNAME and are safe to inspect/replay.
#   system_info_start.txt     System info captured BEFORE installation begins
#                             (only commands that work pre-install are run).
#   system_info_end.txt       System info captured AFTER installation completes
#                             (full set including ROCm-only tooling).
#                             Each entry includes the command's exit code.
#   validation.txt            Structured pass/fail summary of the validation
#                             phase, with key excerpts from each check.
#   rocblas-bench.txt         Full captured stdout/stderr from the rocblas-bench
#                             SGEMM validation check (regression baseline).
#   env_variables.txt         Filtered remote environment variables (no creds).
#   <SCRIPT_NAME>             Verbatim copy of this script as it was run.
#   journalctl.txt            journalctl -b 0/-1/-2 from the target host
#                             (current + previous two boots, separated).
#   dmesg.txt                 Output of `dmesg -T` on the target host.
#   summary.txt               Human-readable run summary (includes mode).
#
# USAGE:
#   bash rocm-runtime-repo-rvs-rocblas_20260504_2300_FailListAndGraphicsRepoFix.sh
#       [--mode=local|remote] [--resume] [--cleanup-resume-service]
#       [--no-color]
#
#   With no flags, the script prompts you to choose between:
#       1) Run locally
#       2) Run remotely
#
#   --mode=local | --mode=remote
#       Skip the prompt and run in the chosen mode (useful for automation).
#
#   --resume
#       Internal flag used by the systemd one-shot resume service (local
#       mode). You normally do not invoke this by hand; it is set by the
#       service unit installed by the script before it issues `sudo reboot`.
#
#   --cleanup-resume-service
#       Disable and remove the systemd one-shot resume service, then exit
#       without doing any install work. Use this if a previous local-mode
#       run failed and you do NOT want the install to auto-resume on the
#       next reboot.
#
# REQUIREMENTS:
#   - SSH client installed
#   - Valid SSH private key (default path settable via .rocm-install.conf)
#   - Network access to the target Ubuntu system
#
# CONFIGURATION:
#   Settings can be supplied via three layers (highest precedence wins):
#     1. Environment variables (e.g. SSH_KEY=/path bash script.sh)
#     2. Local config file: ./.rocm-install.conf (auto-sourced if present)
#     3. Hard-coded defaults in this script
#
#   On first run the script writes ./.rocm-install.conf.example next to itself
#   if no example file exists. Copy it to .rocm-install.conf and edit.
#   Add .rocm-install.conf to .gitignore.
#
# ENVIRONMENT / CONFIG VARIABLES:
#   CONFIG_FILE                    Path to local config file
#                                  (default: ./.rocm-install.conf)#   SSH_USER                       Remote SSH user (default: root)
#   SSH_KEY                        Path to SSH private key (Bash/Git-Bash style).
#                                  Default: $HOME/.ssh/id_rsa
#   SSH_KEY_WIN                    Windows-style path for display only. If empty,
#                                  it is auto-derived from SSH_KEY (e.g.
#                                  /c/Users/x/.ssh/id_rsa -> C:\Users\x\.ssh\id_rsa).
#   REMOTE_IP                      Remote system IP (otherwise prompted; the
#                                  last-used value is cached and offered as
#                                  the default on subsequent runs)
#   ROCM_VERSION                   ROCm release to install (default: "latest").
#                                  Set to "latest" to query repo.radeon.com for
#                                  the newest release at runtime, or pin a
#                                  specific value such as "7.2.1".
#   AMDGPU_DEB_VERSION             amdgpu-install .deb version. Default: "auto",
#                                  which discovers the matching .deb filename
#                                  for ROCM_VERSION + Ubuntu codename. Pin only
#                                  if you need a specific point release, e.g.
#                                  "7.2.1.70201-1".
#   SKIP_COMPLETED                 Skip already-completed phases (default: true).
#                                  Set to "false" to force re-run of all phases.
#   ROCBLAS_BUILD_TIMEOUT          Wall-clock cap on the rocBLAS clients build
#                                  (default: 45m). Passed directly to coreutils
#                                  `timeout`, e.g. "45m", "1h", "30m".
#   EXPECTED_AMDGPU_DEB_SHA256     Optional. If set, the script verifies the
#                                  downloaded amdgpu-install .deb against this
#                                  SHA256 hash before installing it.
#

# ============================================================
# ---------- CLI argument parsing ----------------------------
# ============================================================
#
# Recognised flags:
#   --mode=local | --mode=remote   Skip the interactive mode prompt.
#   --resume                       Set by the systemd resume service.
#   --cleanup-resume-service       Disable + remove the resume service,
#                                  then exit (does NOT run any install).
#
# Anything else is left untouched and silently ignored, since the original
# version of this script did not take any flags.
#
# INSTALLATION COMMANDS:
#
#   STEP 1 : Install ROCm Runtime Tools (includes 2 reboots)
#        - sudo apt update
#        - sudo apt upgrade -y
#        - sudo reboot
#        - wget -O amdgpu-install_7.2.1.70201-1_all.deb  \
#                 https://repo.radeon.com/amdgpu-install/7.2.1/ubuntu/noble/amdgpu-install_7.2.1.70201-1_all.deb  
#        - sudo apt install -y ./amdgpu-install_7.2.1.70201-1_all.deb
#        - sudo amdgpu-install -y --usecase=rocm,rocmdev,hiplibsdk,mlsdk,opencl,graphics --no-dkms
#        - sudo apt install -y amdgpu-dkms
#        - sudo apt install -y rdma-core ibverbs-providers libibverbs1
#        - sudo apt install -y linux-modules-extra-$(uname -r)
#        - sudo depmod -a
#        - sudo apt install -y rocm-libs
#        - sudo reboot
#
#    STEP 2 : Configure ROCm Environment and Repository
#        - sudo usermod -a -G render,video $LOGNAME
#        - wget -qO - https://repo.radeon.com/rocm/rocm.gpg.key | sudo gpg --dearmor -o /usr/share/keyrings/rocm.gpg
#        - echo "deb [arch=amd64 signed-by=/usr/share/keyrings/rocm.gpg] https://repo.radeon.com/rocm/apt/debian/ \ 
#               jammy main" | sudo tee /etc/apt/sources.list.d/rocm.list
#        - sudo apt update
#        - sudo apt install -y rocm-dev rocm-libs rocm-smi
#
#    STEP 3 : Install ROCm Validation Suite (RVS)
#        - wget -O amdgpu-install_7.2.1.70201-1_all.deb  \
#                https://repo.radeon.com/amdgpu-install/7.2.1/ubuntu/noble/amdgpu-install_7.2.1.70201-1_all.deb  
#        - sudo apt install -y ./amdgpu-install_7.2.1.70201-1_all.deb  # Install AMD GPU Installer
#        - sudo apt install -y libpci3 libpci-dev libyaml-cpp-dev amd-smi-lib rocblas
#        - sudo apt install -y rocm-validation-suite
#        - export PATH=/opt/rocm/bin:$PATH
#
#    STEP 4 : Compile ROCm Benchmark Code (rocBLAS clients)
#        - sudo apt update
#        - sudo apt install -y gfortran
#        - sudo apt install -y libgtest-dev
#        - sudo apt remove cmake cmake-data -y
#        - wget -O - https://apt.kitware.com/keys/kitware-archive-latest.asc | sudo apt-key add -
#        - echo 'deb https://apt.kitware.com/ubuntu/ jammy main' | sudo tee /etc/apt/sources.list.d/kitware.list
#        - sudo apt update
#        - sudo apt install -y cmake -y
#        - sudo apt install -y git python3-dev
#        - git clone https://github.com/ROCm/rocBLAS.git
#        - cd rocBLAS
#        - git checkout rocm-7.2.1
#        - ./install.sh --clients-only -a gfx942        # Takes five minutes
#        - export PATH=$PATH:~/rocBLAS/build/release/clients/staging
#        - export LD_LIBRARY_PATH=~/rocBLAS/build/release/rocblas/library:~/rocBLAS/build/release:/opt/rocm/lib:$LD_LIBRARY_PATH
#        - mkdir -p ~/rocblas_tests
#


CLI_MODE=""
CLI_RESUME=0
CLI_CLEANUP_ONLY=0
CLI_NO_COLOR=0
for _arg in "$@"; do
    case "$_arg" in
        --mode=local)               CLI_MODE="local" ;;
        --mode=remote)              CLI_MODE="remote" ;;
        --resume)                   CLI_RESUME=1 ;;
        --cleanup-resume-service)   CLI_CLEANUP_ONLY=1 ;;
        --no-color)                 CLI_NO_COLOR=1 ;;
        *) ;;
    esac
done

# Resolve absolute paths for this invocation. These are used by the systemd
# resume service unit (which runs from / with no $PWD inheritance) and by the
# resume state file so a resumed run can find the same script and config.
SCRIPT_PATH_ABS="$(readlink -f -- "$0" 2>/dev/null || echo "$0")"
SCRIPT_DIR_ABS="$(cd "$(dirname -- "$SCRIPT_PATH_ABS")" 2>/dev/null && pwd)"
SCRIPT_DIR_ABS="${SCRIPT_DIR_ABS:-$(pwd)}"

# Resume-state file. Local mode persists run metadata here so that a script
# instance launched after reboot by the systemd service can pick up where
# the previous instance left off. The path must be fixed (not under $HOME)
# because the post-reboot systemd unit runs as root with HOME=/root, while
# the initial invocation may have been made under a different user.
RESUME_STATE_DIR="/var/lib/rocm-install-state"
RESUME_STATE_FILE="${RESUME_STATE_DIR}/resume.env"
RESUME_SERVICE_NAME="rocm-install-resume.service"
RESUME_SERVICE_UNIT="/etc/systemd/system/${RESUME_SERVICE_NAME}"
RESUME_SERVICE_LOG="/var/log/rocm-install-resume.log"

# Per-step "done" marker directory. Default is per-user under $HOME (used by
# remote mode); local mode re-pins this to a fixed system path further down,
# AFTER EXECUTION_MODE is known, so done markers also survive reboots.
STATE_DIR="${HOME}/.rocm-install-state"

# Defaults; possibly overridden by the resume state file when --resume is set.
EXECUTION_MODE=""
RESUME_STAGE="fresh"

# ============================================================
# ---------- Resume-only fast path: cleanup-only flag --------
# ============================================================
if (( CLI_CLEANUP_ONLY == 1 )); then
    echo "Cleaning up the ROCm-install resume systemd service (if installed)..."
    if [[ "$EUID" -ne 0 ]]; then
        echo "  Re-executing under sudo to access /etc/systemd/system ..."
        exec sudo -E bash "$SCRIPT_PATH_ABS" --cleanup-resume-service
    fi
    if systemctl list-unit-files --type=service 2>/dev/null \
            | grep -q "^${RESUME_SERVICE_NAME}"; then
        systemctl disable "$RESUME_SERVICE_NAME" 2>/dev/null || true
        rm -f -- "$RESUME_SERVICE_UNIT"
        systemctl daemon-reload || true
        echo "  Removed ${RESUME_SERVICE_UNIT} and reloaded systemd."
    else
        echo "  No ${RESUME_SERVICE_NAME} found. Nothing to remove."
    fi
    rm -f -- "$RESUME_STATE_FILE"
    echo "  Cleared ${RESUME_STATE_FILE} (if present)."
    exit 0
fi

# ============================================================
# ---------- Resume-state load (only when --resume) ----------
# ============================================================
# When invoked with --resume, the systemd unit is launching us after a reboot.
# Re-load the saved metadata so the rest of the script targets the same
# OUTPUT_DIR, mode, and resume stage as before.

if (( CLI_RESUME == 1 )); then
    if [[ ! -f "$RESUME_STATE_FILE" ]]; then
        echo "ERROR: --resume specified but no state file at $RESUME_STATE_FILE" >&2
        echo "       Cannot determine where to pick up. Aborting." >&2
        exit 1
    fi
    # shellcheck disable=SC1090
    source "$RESUME_STATE_FILE"
    # Resume runs always operate in local mode (the systemd unit is only
    # installed by local mode), but we honour whatever the state file says.
    : "${EXECUTION_MODE:=local}"
    : "${RESUME_STAGE:=fresh}"
fi

# ============================================================
# ---------- Mode selection (interactive or via --mode=) -----
# ============================================================
prompt_for_mode() {
    # Prompt the user to pick between local and remote execution.
    # Loops until a valid choice is made, or aborts on EOF.
    local choice
    while true; do
        echo ""
        echo "Select execution mode:"
        echo "  1) Run locally   (this script runs ON the AMD Developer Cloud Ubuntu VM;"
        echo "                    survives the two reboots via a systemd resume service)"
        echo "  2) Run remotely  (this script runs on a workstation and uses SSH to drive"
        echo "                    the install on a remote AMD Developer Cloud Ubuntu VM)"
        echo ""
        if ! read -r -p "Enter 1 or 2 [default: 2]: " choice; then
            echo "" >&2
            echo "ERROR: no input received for mode selection. Aborting." >&2
            exit 1
        fi
        choice="${choice:-2}"
        case "$choice" in
            1|local|LOCAL|Local)    EXECUTION_MODE="local";  return 0 ;;
            2|remote|REMOTE|Remote) EXECUTION_MODE="remote"; return 0 ;;
            *) echo "  Invalid choice: '$choice'. Please enter 1 or 2." ;;
        esac
    done
}

# Precedence for mode selection:
#   1. --resume already loaded EXECUTION_MODE from the state file.
#   2. CLI flag --mode=local|remote
#   3. Interactive prompt
if [[ -z "$EXECUTION_MODE" ]]; then
    if [[ -n "$CLI_MODE" ]]; then
        EXECUTION_MODE="$CLI_MODE"
    else
        prompt_for_mode
    fi
fi

if [[ "$EXECUTION_MODE" != "local" && "$EXECUTION_MODE" != "remote" ]]; then
    echo "ERROR: invalid EXECUTION_MODE='$EXECUTION_MODE'. Must be 'local' or 'remote'." >&2
    exit 1
fi

echo ""
printf "${DIM}Execution mode:${RESET} ${BOLD}%s${RESET}\n" "$EXECUTION_MODE"
if (( CLI_RESUME == 1 )); then
    printf "${DIM}Resume stage  :${RESET} ${BOLD}%s${RESET}\n" "$RESUME_STAGE"
fi

# Local mode: pin STATE_DIR to a fixed system path so per-step "done" markers
# survive reboots and are readable by both the initial invocation and the
# post-reboot systemd-launched invocation.
if [[ "$EXECUTION_MODE" == "local" ]]; then
    STATE_DIR="$RESUME_STATE_DIR"
fi
IP_CACHE_FILE="${STATE_DIR}/last_ip"   # remote-mode-only; harmless in local mode

# ============================================================
# ---------- Local mode: re-exec as root if not already ------
# ============================================================
# In local mode the script must run as root because:
#   - it issues sudo apt-get / sudo reboot / sudo tee /etc/...
#   - the resume systemd unit runs as root anyway, so for consistency we
#     want both the initial invocation and resumed invocations to be root.
# Re-exec via sudo so the user is prompted for a password at most once.
# We pass --mode=local explicitly so the post-sudo invocation does not
# re-prompt the user for their mode choice.
if [[ "$EXECUTION_MODE" == "local" && "$EUID" -ne 0 ]]; then
    echo ""
    echo "Local mode requires root (for apt-get, reboot, and systemd unit install)."
    echo "Re-executing under sudo: sudo -E bash $SCRIPT_PATH_ABS --mode=local $*"
    # Build the post-sudo argv: --mode=local, plus the original argv minus
    # any --mode=... that was already there (we're forcing it to local).
    _post_sudo_argv=( "--mode=local" )
    for _a in "$@"; do
        case "$_a" in
            --mode=*) ;;   # drop, we just set it
            *) _post_sudo_argv+=( "$_a" ) ;;
        esac
    done
    exec sudo -E bash "$SCRIPT_PATH_ABS" "${_post_sudo_argv[@]}"
fi

# ============================================================
# ---------- Configuration (layered: env > conf > defaults) --
# ============================================================

# Snapshot env-provided values BEFORE sourcing the conf file so that
# environment variables on the command line take precedence over conf-file values.
# (On a --resume run, the resume-state file has already been sourced above, which
# means ROCM_VERSION etc. are already in the environment as concrete values; the
# snapshot+re-apply pattern below preserves them through the conf-file source.)
_ENV_SSH_USER="${SSH_USER:-}"
_ENV_SSH_KEY="${SSH_KEY:-}"
_ENV_SSH_KEY_WIN="${SSH_KEY_WIN:-}"
_ENV_REMOTE_IP="${REMOTE_IP:-}"
_ENV_ROCM_VERSION="${ROCM_VERSION:-}"
_ENV_AMDGPU_DEB_VERSION="${AMDGPU_DEB_VERSION:-}"
_ENV_ROCBLAS_BUILD_TIMEOUT="${ROCBLAS_BUILD_TIMEOUT:-}"
_ENV_EXPECTED_AMDGPU_DEB_SHA256="${EXPECTED_AMDGPU_DEB_SHA256:-}"

# Source local config file if present.
SCRIPT_DIR="$SCRIPT_DIR_ABS"
CONFIG_FILE="${CONFIG_FILE:-$SCRIPT_DIR/.rocm-install.conf}"
if [[ -f "$CONFIG_FILE" ]]; then
    # shellcheck disable=SC1090
    source "$CONFIG_FILE"
fi

# Re-apply env values on top of conf-file values; fall through to defaults if neither set.
# SSH_KEY defaults to a generic per-user path so the script works out-of-the-box
# for a first-time user. Override in .rocm-install.conf or via env.
SSH_USER="${_ENV_SSH_USER:-${SSH_USER:-root}}"
SSH_KEY="${_ENV_SSH_KEY:-${SSH_KEY:-${HOME}/.ssh/id_rsa}}"
SSH_KEY_WIN="${_ENV_SSH_KEY_WIN:-${SSH_KEY_WIN:-}}"
# Auto-derive a Windows-style display path from SSH_KEY when SSH_KEY_WIN is empty.
# Maps Git-Bash-style "/c/Users/foo/.ssh/key" to "C:\Users\foo\.ssh\key" for the
# connection-detail printout. Display-only — never used by the SSH client itself.
if [[ -z "$SSH_KEY_WIN" && "$SSH_KEY" =~ ^/([a-zA-Z])/(.*)$ ]]; then
    _drv="${BASH_REMATCH[1]}"
    _rest="${BASH_REMATCH[2]}"
    SSH_KEY_WIN="${_drv^^}:\\${_rest//\//\\}"
    unset _drv _rest
fi
REMOTE_IP="${_ENV_REMOTE_IP:-${REMOTE_IP:-}}"
EXPECTED_AMDGPU_DEB_SHA256="${_ENV_EXPECTED_AMDGPU_DEB_SHA256:-${EXPECTED_AMDGPU_DEB_SHA256:-}}"

# ROCm release selection. Defaults to "latest", which is resolved to a concrete
# version (e.g. "7.2.1") at runtime by querying repo.radeon.com. AMDGPU_DEB_VERSION
# defaults to "auto", which discovers the matching .deb filename once the Ubuntu
# codename is known. Either may be pinned via env or .rocm-install.conf.
ROCM_VERSION="${_ENV_ROCM_VERSION:-${ROCM_VERSION:-latest}}"
AMDGPU_DEB_VERSION="${_ENV_AMDGPU_DEB_VERSION:-${AMDGPU_DEB_VERSION:-auto}}"

# Wall-clock cap on the rocBLAS clients build (passed to coreutils `timeout`).
# Prevents a wedged build from blocking the run forever.
ROCBLAS_BUILD_TIMEOUT="${_ENV_ROCBLAS_BUILD_TIMEOUT:-${ROCBLAS_BUILD_TIMEOUT:-45m}}"

# SSH options:
#   ConnectTimeout=10        Cap on initial TCP/handshake (does NOT cover commands).
#   ServerAliveInterval=30   Send a keepalive every 30s during a long command...
#   ServerAliveCountMax=4    ...and tear the connection down after 4 missed
#                            replies (~2 minutes of silence). This guarantees
#                            SSH eventually notices a wedged remote (e.g. a
#                            stalled apt-get) instead of blocking forever.
SSH_OPTS=(-i "$SSH_KEY"
          -o StrictHostKeyChecking=accept-new
          -o ConnectTimeout=10
          -o ServerAliveInterval=30
          -o ServerAliveCountMax=4)

# System metadata (populated at runtime).
# ROCM_VERSION and AMDGPU_DEB_VERSION are set above from config; on a --resume
# run they are concrete values restored from the resume state file.
UBUNTU_CODENAME=""        # filled in: "noble" or "jammy"
UBUNTU_VERSION=""         # filled in: "24.04 LTS (noble)" or "22.04 LTS (jammy)"
AMDGPU_URL=""             # filled in: full URL to amdgpu-install .deb
GPU_ARCH=""               # filled in by detect_gpu_arch() after ROCm install
REMOTE_HOSTNAME=""

# ---------- Output Directory Setup ----------
# On a fresh run we create outputs/<TIMESTAMP>/. On a --resume invocation the
# resume state file has already populated TIMESTAMP and OUTPUT_DIR, so we
# reuse the existing directory (and append to its run.log) instead of
# creating a fresh one.
SCRIPT_NAME="$(basename "$SCRIPT_PATH_ABS")"
SCRIPT_PATH="$SCRIPT_PATH_ABS"
if [[ -z "${TIMESTAMP:-}" ]]; then
    TIMESTAMP="$(date +%Y%m%d_%H%M%S)"
fi
# OUTPUT_BASE_DIR defaults to ./outputs but in local-mode --resume we are
# launched from / by systemd, so prefer SCRIPT_DIR_ABS as the anchor when
# the path would otherwise be relative.
if [[ -z "${OUTPUT_BASE_DIR:-}" ]]; then
    OUTPUT_BASE_DIR="${SCRIPT_DIR_ABS}/outputs"
fi
if [[ -z "${OUTPUT_DIR:-}" ]]; then
    OUTPUT_DIR="${OUTPUT_BASE_DIR}/${TIMESTAMP}"
fi

RUN_LOG="${OUTPUT_DIR}/run.log"
COMMANDS_FILE="${OUTPUT_DIR}/commands_executed.sh"
SYSINFO_START_FILE="${OUTPUT_DIR}/system_info_start.txt"
SYSINFO_END_FILE="${OUTPUT_DIR}/system_info_end.txt"
VALIDATION_FILE="${OUTPUT_DIR}/validation.txt"
ROCBLAS_BENCH_FILE="${OUTPUT_DIR}/rocblas-bench.txt"
ENV_FILE="${OUTPUT_DIR}/env_variables.txt"
JOURNAL_FILE="${OUTPUT_DIR}/journalctl.txt"
DMESG_FILE="${OUTPUT_DIR}/dmesg.txt"
SUMMARY_FILE="${OUTPUT_DIR}/summary.txt"
SCRIPT_COPY="${OUTPUT_DIR}/${SCRIPT_NAME}"
PHASES_FILE="${OUTPUT_DIR}/.phases.tsv"   # internal; not in user-facing index

mkdir -p "$OUTPUT_DIR" || { echo "ERROR: cannot create $OUTPUT_DIR" >&2; exit 1; }

# ============================================================
# ---------- Color palette (ANSI) ----------------------------
# ============================================================
# Auto-disabled if --no-color, NO_COLOR=1, or stdout isn't a terminal.
# The strip-on-write pipeline below ensures the log file stays clean ASCII
# regardless: the terminal sees colors, the file sees plain text.
if (( CLI_NO_COLOR == 1 )) || [[ -n "${NO_COLOR:-}" ]] || [[ ! -t 1 ]]; then
    RED=''; GREEN=''; YELLOW=''; BLUE=''; CYAN=''; MAGENTA='';
    BOLD=''; DIM=''; UL=''; RESET=''
else
    RED=$'\033[0;31m'
    GREEN=$'\033[0;32m'
    YELLOW=$'\033[1;33m'
    BLUE=$'\033[0;34m'
    CYAN=$'\033[0;36m'
    MAGENTA=$'\033[0;35m'
    BOLD=$'\033[1m'
    DIM=$'\033[2m'
    UL=$'\033[4m'
    RESET=$'\033[0m'
fi

# Mirror all stdout/stderr to terminal AND run.log (appending across resumes).
# The split here keeps the terminal colorful and the on-disk log plain ASCII:
#   - Terminal branch: receives the original byte stream (colors intact).
#   - Log-file branch: passes through `sed` which strips CSI escape sequences
#     of the form ESC[...letter, then appends to run.log.
exec > >(tee >(sed -u $'s/\033\\[[0-9;]*[A-Za-z]//g' >> "$RUN_LOG")) 2>&1

if (( CLI_RESUME == 1 )); then
    printf "\n${BOLD}${YELLOW}════════════════════════════════════════════════════════════════${RESET}\n"
    printf "${BOLD}${YELLOW} Resuming run after reboot${RESET}\n"
    printf "${DIM} Stage         :${RESET} %s\n"   "$RESUME_STAGE"
    printf "${DIM} Output dir    :${RESET} %s\n"   "$OUTPUT_DIR"
    printf "${DIM} Resumed at    :${RESET} %s\n"   "$(date -u '+%Y-%m-%d %H:%M:%S UTC')"
    printf "${BOLD}${YELLOW}════════════════════════════════════════════════════════════════${RESET}\n"
fi

# Copy the script verbatim into the output directory (best effort, idempotent).
cp -- "$SCRIPT_PATH" "$SCRIPT_COPY" 2>/dev/null \
    || echo "WARN: could not copy script ($SCRIPT_PATH) to $SCRIPT_COPY"

# ---------- Run state ----------
COMMAND_COUNT=0
CURRENT_PHASE_FAILURES=0
CURRENT_PHASE_NAME=""        # set by run_phase(); used to tag entries in FAILED_COMMANDS_DETAIL
TOTAL_FAILED_COMMANDS=0
# Per-failure detail; one entry per failed command of the form
#   "STEP_NN|phase|exit_code|description"
# Populated by ssh_remote_cmd / run_local_command / run_validation_check.
# Rendered at end-of-run after "Failed cmds total :" and embedded into
# summary.txt in the "Fails" section.
FAILED_COMMANDS_DETAIL=()

# Preserve the original run start time across resume invocations so that
# summary.txt timing reflects total wall-clock from the first invocation.
# (ORIGINAL_START_* may have been loaded from the resume state file.)
if [[ -z "${ORIGINAL_START_TIME:-}" ]]; then
    ORIGINAL_START_TIME="$(date '+%Y-%m-%d %H:%M:%S')"
    ORIGINAL_START_TIME_UTC="$(date -u '+%Y-%m-%d %H:%M:%S UTC')"
    ORIGINAL_START_EPOCH="$(date +%s)"
fi
START_TIME="$ORIGINAL_START_TIME"
START_TIME_UTC="$ORIGINAL_START_TIME_UTC"
START_EPOCH="$ORIGINAL_START_EPOCH"

SKIP_COMPLETED="${SKIP_COMPLETED:-true}"

# Validation phase counters.
VALIDATION_TOTAL=0
VALIDATION_PASSED=0
VALIDATION_PLANNED=4
VALIDATION_PHASE_START=0

# ---------- Logging helpers (colorized) ----------
# Tag-prefixed message helpers. Tags are color-coded and bracketed so they
# survive ANSI-stripping in run.log as plain "[INFO] ...", "[OK] ..." etc.
info()    { printf "${BLUE}[INFO]${RESET}  %s\n" "$*"; }
success() { printf "${GREEN}[OK]${RESET}    %s\n" "$*"; }
warn()    { printf "${YELLOW}[WARN]${RESET}  %s\n" "$*"; }
error()   { printf "${RED}[ERROR]${RESET} %s\n" "$*" >&2; }

# Cyan-underlined section header — mirrors the screenshots from prior runs.
# Used in place of the older `===== <title> =====` lines.
section_header() {
    local title="$*"
    printf "\n${BOLD}${CYAN}${UL}%s${RESET}\n" " $title "
}

# Yellow boxed phase banner — used by run_phase() so each top-level phase
# is visually distinct from the per-step "── 2026-... ── STEP NN ──" rules.
phase_banner() {
    local title="$*"
    local width=64
    local pad=$(( width - ${#title} - 4 ))
    (( pad < 0 )) && pad=0
    local fill_top fill_bot
    fill_top=$(printf '═%.0s' $(seq 1 $width))
    fill_bot=$fill_top
    printf "\n${BOLD}${YELLOW}╔%s╗${RESET}\n"  "$fill_top"
    printf "${BOLD}${YELLOW}║${RESET}  ${BOLD}%s${RESET}%*s${BOLD}${YELLOW}║${RESET}\n" "$title" "$pad" ""
    printf "${BOLD}${YELLOW}╚%s╝${RESET}\n"   "$fill_bot"
}

# Back-compat shim: many call sites still invoke `section` (no args) just to
# emit a blank line before the next "===== ... =====" echo. Keep that.
section() {
    echo ""
}

die() {
    echo "" >&2
    error "$1"
    exit 1
}

format_duration() {
    local seconds=$1
    local hours=$((seconds / 3600))
    local minutes=$(((seconds % 3600) / 60))
    local secs=$((seconds % 60))
    printf "%dh %dm %ds" "$hours" "$minutes" "$secs"
}

# Best-effort audible beep, used to alert a logged-in local user before a
# significant event (e.g. a reboot in local mode). Writes ASCII BEL (\a) to
# stderr so it reaches the controlling terminal whether the script is being
# tee'd to a log or not. Args:
#   $1 = number of beeps (default 3)
#   $2 = optional message broadcast via wall(1) so other TTYs see context
beep_user() {
    local count="${1:-3}"
    local msg="${2:-}"
    local i
    for ((i = 0; i < count; i++)); do
        printf '\a' >&2
        sleep 0.3
    done
    if [[ -n "$msg" ]] && command -v wall >/dev/null 2>&1; then
        echo "$msg" | wall 2>/dev/null || true
    fi
}

mark_step_complete() {
    local step_name="$1"
    mkdir -p "$STATE_DIR"
    touch "$STATE_DIR/$REMOTE_IP-$step_name.done"
}

is_step_complete() {
    local step_name="$1"
    [[ -f "$STATE_DIR/$REMOTE_IP-$step_name.done" ]]
}

skip_if_complete() {
    local step_name="$1"
    if [[ "$SKIP_COMPLETED" == "true" ]] && is_step_complete "$step_name"; then
        printf "${DIM}⊘ Skipping (already completed):${RESET} %s\n" "$step_name"
        return 0
    fi
    return 1
}

# ============================================================
# ---------- Local-mode: resume state + systemd unit ---------
# ============================================================
#
# These helpers are only invoked when EXECUTION_MODE == "local". They give
# the script the ability to survive two reboots on the same machine it is
# running on by:
#
#   1. Saving enough metadata (mode, stage, output dir, detected OS/GPU,
#      original start time) to ${RESUME_STATE_FILE} that a fresh script
#      instance launched after reboot can pick up where the previous
#      instance left off.
#   2. Installing a systemd one-shot service unit that, on every boot
#      AFTER it is enabled, runs:
#          bash <SCRIPT_PATH_ABS> --resume
#      The unit is enabled (multi-user.target) BEFORE issuing reboot, and
#      disabled+removed on successful run completion.
#
# Per-stage idempotence: install_systemd_resume_service is safe to call
# multiple times (overwrites the unit file, daemon-reload, enables again).

save_resume_state() {
    # Persist enough state for a post-reboot --resume to continue this run.
    local next_stage="$1"

    mkdir -p "$RESUME_STATE_DIR"
    chmod 0755 "$RESUME_STATE_DIR" 2>/dev/null || true

    # Build the file with literal values (single-quoted) so sourcing it back
    # in a fresh bash process restores the exact strings, even with spaces.
    {
        printf '# Generated by %s at %s\n' "$SCRIPT_NAME" "$(date -u '+%Y-%m-%d %H:%M:%S UTC')"
        printf 'EXECUTION_MODE=%q\n'         "$EXECUTION_MODE"
        printf 'RESUME_STAGE=%q\n'           "$next_stage"
        printf 'TIMESTAMP=%q\n'              "$TIMESTAMP"
        printf 'OUTPUT_BASE_DIR=%q\n'        "$OUTPUT_BASE_DIR"
        printf 'OUTPUT_DIR=%q\n'             "$OUTPUT_DIR"
        printf 'SCRIPT_PATH_ABS=%q\n'        "$SCRIPT_PATH_ABS"
        printf 'SCRIPT_DIR_ABS=%q\n'         "$SCRIPT_DIR_ABS"
        printf 'CONFIG_FILE=%q\n'            "$CONFIG_FILE"
        printf 'ROCM_VERSION=%q\n'           "$ROCM_VERSION"
        printf 'AMDGPU_DEB_VERSION=%q\n'     "$AMDGPU_DEB_VERSION"
        printf 'UBUNTU_CODENAME=%q\n'        "${UBUNTU_CODENAME:-}"
        printf 'UBUNTU_VERSION=%q\n'         "${UBUNTU_VERSION:-}"
        printf 'AMDGPU_URL=%q\n'             "${AMDGPU_URL:-}"
        printf 'GPU_ARCH=%q\n'               "${GPU_ARCH:-}"
        printf 'REMOTE_IP=%q\n'              "${REMOTE_IP:-}"
        printf 'REMOTE_HOSTNAME=%q\n'        "${REMOTE_HOSTNAME:-}"
        printf 'EXPECTED_AMDGPU_DEB_SHA256=%q\n' "${EXPECTED_AMDGPU_DEB_SHA256:-}"
        printf 'ORIGINAL_START_TIME=%q\n'    "$ORIGINAL_START_TIME"
        printf 'ORIGINAL_START_TIME_UTC=%q\n' "$ORIGINAL_START_TIME_UTC"
        printf 'ORIGINAL_START_EPOCH=%q\n'   "$ORIGINAL_START_EPOCH"
        printf 'TOTAL_FAILED_COMMANDS=%q\n'  "$TOTAL_FAILED_COMMANDS"
    } > "$RESUME_STATE_FILE"
    chmod 0644 "$RESUME_STATE_FILE" 2>/dev/null || true

    echo "  Saved resume state -> $RESUME_STATE_FILE (next stage: $next_stage)"
}

clear_resume_state() {
    rm -f -- "$RESUME_STATE_FILE" 2>/dev/null || true
}

install_systemd_resume_service() {
    # Idempotent: writes /etc/systemd/system/${RESUME_SERVICE_NAME} with the
    # absolute script path baked in, then daemon-reloads and enables it.
    # The unit:
    #   - Runs as root (default for system units)
    #   - Type=oneshot RemainAfterExit=no — exits as soon as the script
    #     finishes (or runs to its next reboot)
    #   - WantedBy=multi-user.target — fires every boot until disabled
    #   - Tee'd to ${RESUME_SERVICE_LOG} so resumed runs are visible even
    #     if a TTY isn't attached
    cat > "$RESUME_SERVICE_UNIT" <<EOF
[Unit]
Description=ROCm install resume after reboot
After=network-online.target
Wants=network-online.target
ConditionPathExists=${RESUME_STATE_FILE}

[Service]
Type=oneshot
RemainAfterExit=no
WorkingDirectory=${SCRIPT_DIR_ABS}
ExecStart=/usr/bin/env bash ${SCRIPT_PATH_ABS} --resume
StandardOutput=append:${RESUME_SERVICE_LOG}
StandardError=append:${RESUME_SERVICE_LOG}
TimeoutStartSec=0

[Install]
WantedBy=multi-user.target
EOF
    chmod 0644 "$RESUME_SERVICE_UNIT"

    systemctl daemon-reload || {
        warn "systemctl daemon-reload failed"
    }
    systemctl enable "$RESUME_SERVICE_NAME" >/dev/null 2>&1 || {
        warn "systemctl enable $RESUME_SERVICE_NAME failed"
    }
    info "Installed and enabled $RESUME_SERVICE_NAME"
}

uninstall_systemd_resume_service() {
    # Called on successful overall completion in local mode.
    if [[ -f "$RESUME_SERVICE_UNIT" ]]; then
        systemctl disable "$RESUME_SERVICE_NAME" >/dev/null 2>&1 || true
        rm -f -- "$RESUME_SERVICE_UNIT"
        systemctl daemon-reload >/dev/null 2>&1 || true
        info "Removed $RESUME_SERVICE_NAME"
    fi
    clear_resume_state
}

# ---------- Mode-aware reboot ----------
# In remote mode, issue `sudo reboot` over SSH and poll for the host to come
# back online. In local mode, persist resume state, ensure the systemd resume
# service is installed/enabled, and then issue `sudo reboot` locally. The
# script process exits as the system goes down; on boot, the systemd unit
# re-launches the script with --resume.
do_reboot() {
    local next_stage="$1"

	if [[ "$EXECUTION_MODE" == "remote" ]]; then
		BOOT_ID_BEFORE_REBOOT=$(ssh "${SSH_OPTS[@]}" -o ConnectTimeout=5 -o BatchMode=yes \
			"$REMOTE_HOST" 'cat /proc/sys/kernel/random/boot_id' 2>/dev/null)
		if [[ -z "$BOOT_ID_BEFORE_REBOOT" ]]; then
			die "Could not capture pre-reboot boot_id from $REMOTE_HOST."
		fi
		echo "Pre-reboot boot_id: $BOOT_ID_BEFORE_REBOOT"
		export BOOT_ID_BEFORE_REBOOT

		ssh_remote_cmd "sudo reboot  # Reboot remote host"
		wait_for_system_online
		return 0
	fi

    # ----- Local mode -----
    section_header "Local reboot (next stage: $next_stage)"

    save_resume_state "$next_stage"
    install_systemd_resume_service

    # Audible warning before pulling the rug out from under any logged-in user.
    # Three beeps before each of the two reboots in local mode.
    beep_user 3 "ROCm installer: rebooting in 5s (next stage: $next_stage). Script will auto-resume on next boot."

    echo "  Rebooting now. The script will resume automatically on next boot"
    echo "  via the systemd one-shot unit ${RESUME_SERVICE_NAME}."
    echo "  Resume log will be appended to: ${RESUME_SERVICE_LOG}"
    echo "  (You can also follow the run.log under ${OUTPUT_DIR}.)"
    sync
    sleep 5

    # Reboot the local host. The script process will be killed as the
    # system goes down; we add a defensive sleep+exit so we never fall
    # through to subsequent commands if reboot is delayed for any reason.
    REBOOTING_FOR_RESUME=1
    /sbin/shutdown -r now || reboot || /usr/sbin/reboot || sudo reboot
    sleep 120
    exit 0
}

# ---------- Example config file (written if missing) ----------
write_example_config_if_missing() {
    local example_file="${SCRIPT_DIR}/.rocm-install.conf.example"
    if [[ -f "$example_file" ]]; then
        return 0
    fi
    cat > "$example_file" <<'EOF'
# Local configuration for the ROCm installer script.
#
# Copy this file to .rocm-install.conf and edit the values for your setup.
# Add .rocm-install.conf to .gitignore so your local paths are not committed.
#
# Precedence (highest wins):
#   1. Environment variables on the command line
#   2. This config file (.rocm-install.conf)
#   3. Hard-coded defaults in the script

# Remote SSH user (default: root)
SSH_USER=root

# Path to your SSH private key. On Windows / Git-Bash, use the
# /c/Users/<your-username>/... form so SSH inside Git-Bash can read it.
# Default if unset: $HOME/.ssh/id_rsa
# SSH_KEY="$HOME/.ssh/id_rsa"

# Windows-style path (display only; shown in connection-detail output).
# If left unset, the script auto-derives this from SSH_KEY by mapping
# /c/Users/foo/.ssh/key  ->  C:\Users\foo\.ssh\key
# Override only if the auto-derived value is wrong for your setup.
# SSH_KEY_WIN='C:\Users\<your-username>\.ssh\id_rsa'

# Optional: pre-fill the remote IP. Otherwise the script prompts and offers
# the last-used IP as the default on subsequent runs.
# REMOTE_IP=192.168.1.100

# ROCm release to install.
#   "latest" (default) -- query repo.radeon.com at runtime for the newest
#                         available version directory. Resolves to a concrete
#                         version (e.g. 7.2.1) which is then frozen for the
#                         remainder of the run (and across resume-after-reboot
#                         in local mode).
#   "<x.y.z>"          -- pin a specific release (e.g. ROCM_VERSION=7.2.1).
# ROCM_VERSION=latest

# amdgpu-install .deb version (the version embedded in the .deb filename, e.g.
# the "7.2.1.70201-1" part of amdgpu-install_7.2.1.70201-1_all.deb).
#   "auto" (default) -- discover by listing the repo directory once
#                       ROCM_VERSION and the Ubuntu codename are known.
#   "<deb-version>"  -- pin a specific point release.
# AMDGPU_DEB_VERSION=auto

# Wall-clock cap on the rocBLAS clients build. Anything `coreutils timeout`
# accepts works (e.g. 30m, 45m, 1h). Default: 45m.
# ROCBLAS_BUILD_TIMEOUT=45m

# Optional: SHA256 of the AMD GPU installer .deb. If set, the script verifies
# the downloaded file against this hash before installing it. To compute:
#   sha256sum amdgpu-install_<version>_all.deb
# on a trusted machine after a known-good download. Leave unset to skip.
# EXPECTED_AMDGPU_DEB_SHA256=""
EOF
    echo "Created example config: $example_file"
    echo "  Copy to .rocm-install.conf and edit for your environment."
}

# ---------- commands_executed.sh management ----------
write_commands_header() {
    local existing=""
    if [[ -s "$COMMANDS_FILE" ]]; then
        existing=$(cat "$COMMANDS_FILE")
    fi

    local mode_warn
    if [[ "$EXECUTION_MODE" == "local" ]]; then
        mode_warn="# These commands were executed LOCALLY on ${REMOTE_HOSTNAME:-the local host} (no SSH was used)."
    else
        mode_warn="# These commands were executed on ${REMOTE_HOST:-the remote host} via SSH. Do not run locally."
    fi

    cat > "$COMMANDS_FILE" <<EOF
#!/usr/bin/env bash
# ========================================
# Command Execution Log
# Run Directory : ${OUTPUT_DIR}
# Started       : ${START_TIME_UTC}
# Script        : ${SCRIPT_NAME}
# Mode          : ${EXECUTION_MODE}
# Hostname      : ${REMOTE_HOSTNAME:-unknown}
# Remote Host   : ${REMOTE_HOST:-unknown}
# ========================================
${mode_warn}
EOF
    if [[ -n "$existing" ]]; then
        printf '%s\n' "$existing" >> "$COMMANDS_FILE"
    fi
}

# Append a single remote command to commands_executed.sh.
log_direct_remote_command() {
    local remote_cmd="$1"
    local note="${2:-}"
    local ts
    ts=$(date '+%Y-%m-%d %H:%M:%S')
    {
        echo ""
        if [[ -n "$note" ]]; then
            echo "# $ts [RUN] ($note)"
        else
            echo "# $ts [RUN]"
        fi
        printf '%s\n' "$remote_cmd"
    } >> "$COMMANDS_FILE"
}

# ---------- Step header (used by all *_run helpers) ----------
print_step_header() {
    echo ""
    COMMAND_COUNT=$((COMMAND_COUNT + 1))
    local step_num
    step_num=$(printf "%02d" "$COMMAND_COUNT")
    local time
    time=$(date '+%Y-%m-%d %H:%M:%S')

    # Colorized rule:
    #   ── <timestamp> ── STEP NN ───────────────────────────────
    # The timestamp is dim, "STEP NN" is bold cyan, and the trailing
    # box-drawing characters are dim so the eye is drawn to the step number.
    local header_text="── $time ── STEP $step_num "
    local padding=$((80 - ${#header_text}))
    (( padding < 0 )) && padding=0
    local trail
    trail=$(printf '─%.0s' $(seq 1 $padding))
    printf "${DIM}── %s ──${RESET} ${BOLD}${CYAN}STEP %s${RESET} ${DIM}%s${RESET}\n" \
        "$time" "$step_num" "$trail"
}

# ---------- Failure-detail helpers ----------
# Extract a short human-readable description from a command string. Commands in
# this script all follow the convention "<cmd>  # <comment>", so we pull the
# comment out as the description. Falls back to the first 100 chars of the
# command when no "  # " marker is present.
_describe_failed_cmd() {
    local cmd="$1"
    local desc
    if [[ "$cmd" == *"  # "* ]]; then
        desc="${cmd##*  # }"
    else
        desc="$cmd"
    fi
    # Collapse runs of whitespace, then truncate. 140 chars is enough for the
    # full comment in nearly every case in this script.
    desc=$(printf '%s' "$desc" | tr -s '[:space:]' ' ')
    if (( ${#desc} > 140 )); then
        desc="${desc:0:137}..."
    fi
    printf '%s' "$desc"
}

# Append one entry to FAILED_COMMANDS_DETAIL. Entries are pipe-delimited and
# rendered later by render_failed_commands_detail.
_record_command_failure() {
    local step_num="$1"     # zero-padded NN
    local exit_code="$2"
    local description="$3"
    local phase="${CURRENT_PHASE_NAME:-pre-phase}"
    FAILED_COMMANDS_DETAIL+=("STEP ${step_num}|${phase}|${exit_code}|${description}")
}

# ---------- Run a LOCAL command (no SSH) ----------
# Used for things like ssh-add, read prompts, ssh-agent setup.
run_local_command() {
    local cmd="$1"

    print_step_header
    printf "${MAGENTA}\$${RESET} ${BOLD}%s${RESET}\n" "$cmd"

    eval "$cmd"
    local rc=$?
    if (( rc != 0 )); then
        printf "${RED}[exit: %d]${RESET}\n" "$rc"
        CURRENT_PHASE_FAILURES=$((CURRENT_PHASE_FAILURES + 1))
        TOTAL_FAILED_COMMANDS=$((TOTAL_FAILED_COMMANDS + 1))
        local _step_padded
        _step_padded=$(printf "%02d" "$COMMAND_COUNT")
        _record_command_failure "$_step_padded" "$rc" "$(_describe_failed_cmd "$cmd")"
    fi
    return $rc
}

# ---------- Run a TARGET command silently (mode-aware) ----------
# Used by collectors and detection helpers that need to capture stdout/stderr
# without going through the print_step_header / commands_executed.sh path.
target_exec() {
    local cmd="$1"
    if [[ "$EXECUTION_MODE" == "remote" ]]; then
        ssh "${SSH_OPTS[@]}" -o BatchMode=yes "$REMOTE_HOST" "$cmd"
    else
        bash -c "$cmd"
    fi
}

# ---------- Run a TARGET command (mode-aware) ----------
# In remote mode this SSHes the command to $REMOTE_HOST and displays both:
#   Remote_Version: $ ssh -i <key> ... <host> <cmd>
#   Local_Version:  $ <cmd>
#
# In local mode this runs the command directly via bash and displays:
#   Local_Version:  $ <cmd>
#
# Either way, the canonical command text is logged to commands_executed.sh.
ssh_remote_cmd() {
    local remote_cmd="$1"

    log_direct_remote_command "$remote_cmd"

    print_step_header

    if [[ "$EXECUTION_MODE" == "remote" ]]; then
        local ssh_prefix="ssh -i ${SSH_KEY} -o StrictHostKeyChecking=accept-new -o ConnectTimeout=10 -o ServerAliveInterval=30 -o ServerAliveCountMax=4 -o BatchMode=yes ${REMOTE_HOST}"
        printf "${DIM}Remote_Version:${RESET} ${MAGENTA}\$${RESET} ${DIM}%s${RESET} %s\n" "$ssh_prefix" "$remote_cmd"
        printf "${DIM}Local_Version:${RESET}  ${MAGENTA}\$${RESET} ${BOLD}%s${RESET}\n" "$remote_cmd"

        ssh "${SSH_OPTS[@]}" -o BatchMode=yes "$REMOTE_HOST" "$remote_cmd"
    else
        printf "${DIM}Local_Version:${RESET}  ${MAGENTA}\$${RESET} ${BOLD}%s${RESET}\n" "$remote_cmd"
        bash -c "$remote_cmd"
    fi
    local rc=$?
    if (( rc != 0 )); then
        printf "${RED}[exit: %d]${RESET}\n" "$rc"
        CURRENT_PHASE_FAILURES=$((CURRENT_PHASE_FAILURES + 1))
        TOTAL_FAILED_COMMANDS=$((TOTAL_FAILED_COMMANDS + 1))
        local _step_padded
        _step_padded=$(printf "%02d" "$COMMAND_COUNT")
        _record_command_failure "$_step_padded" "$rc" "$(_describe_failed_cmd "$remote_cmd")"
    fi
    return $rc
}

# ---------- Run an apt-* command via SSH with DEBIAN_FRONTEND=noninteractive ----------
# Wraps ssh_remote_cmd; inserts `sudo DEBIAN_FRONTEND=noninteractive` so the
# remote apt-get does not waste three lines per call trying to start Dialog
# and Readline frontends that have no TTY.
ssh_apt() {
    local apt_cmd="$1"
    ssh_remote_cmd "sudo DEBIAN_FRONTEND=noninteractive ${apt_cmd}"
}

# ---------- Phase wrapper (records timing + status) ----------
run_phase() {
    local phase_label="$1"
    local phase_func="$2"

    phase_banner "PHASE: $phase_label"

    local start_e end_e dur status status_color
    start_e=$(date +%s)
    CURRENT_PHASE_FAILURES=0
    CURRENT_PHASE_NAME="$phase_label"   # tag any failures during this phase

    "$phase_func"

    CURRENT_PHASE_NAME=""               # back to "between-phase" for any later failures

    end_e=$(date +%s)
    dur=$((end_e - start_e))

    if (( CURRENT_PHASE_FAILURES > 0 )); then
        status="FAIL"
        status_color="$RED"
    else
        status="PASS"
        status_color="$GREEN"
    fi

    printf "${BOLD}[Phase complete]${RESET} %s — ${BOLD}%s%s${RESET} (%ds, %d failed command(s))\n" \
        "$phase_label" "$status_color" "$status" "$dur" "$CURRENT_PHASE_FAILURES"
    printf '%s\t%s\t%d\t%d\n' "$phase_label" "$status" "$dur" \
        "$CURRENT_PHASE_FAILURES" >> "$PHASES_FILE"
}

# ============================================================
# ---------- System info collection --------------------------
# ============================================================
#
# Split into two arrays:
#   COMMON      : commands that work both pre- and post-install.
#                 Run on every snapshot.
#   ROCM_ONLY   : commands that only succeed once ROCm + amd-smi are installed.
#                 Run only on the post-install snapshot.

SYSINFO_COMMANDS_COMMON=(
    "date"
    "lsb_release -a"
    "uname -a"
    "hostnamectl"
    "sudo -n dmidecode -t system 2>/dev/null || dmidecode -t system 2>/dev/null || echo '(dmidecode unavailable or requires root)'"
    'lscpu | grep -E "Model name|Socket|Core|Thread|CPU\(s\)|MHz"'
    "numactl --hardware"
    "free -h"
    "lsmem"
    "lsblk -o NAME,SIZE,TYPE,MOUNTPOINT"
    'nproc --all && echo "Total CPU Threads: $(nproc --all)"'
    'lspci -vv -d 1002: | grep -E "AMD|LnkCap:|LnkSta:|Region"'
    "df -h"
    'source /etc/os-release && printf "%s (%s)\n" "$PRETTY_NAME" "$VERSION_CODENAME"'
)

SYSINFO_COMMANDS_ROCM_ONLY=(
    "amd-smi version"
    "rocm-smi --showproductname"
    "rocm-smi --showmeminfo vram"
    "rocm-smi"
    "cat /opt/rocm/.info/version"
    "dkms status"
    "lsmod | grep -E '^amdgpu|^amdkfd' || echo '(amdgpu/amdkfd kernel modules not loaded)'"
    "ls -la /dev/kfd /dev/dri/render* 2>&1 || true"
    "amd-smi"
    "amd-smi static | head -30"
)

collect_system_info() {
    local outfile="$1"
    local label="$2"   # "start" or "end"

    echo ""
    echo "Collecting system info ($label) -> $outfile"

    # Pre-install snapshot only runs the COMMON commands; post-install runs both.
    local -a commands=("${SYSINFO_COMMANDS_COMMON[@]}")
    if [[ "$label" == "end" ]]; then
        commands+=("${SYSINFO_COMMANDS_ROCM_ONLY[@]}")
    fi

    : > "$outfile"
    {
        echo "================================================================"
        echo " System Information ($label)"
        echo " Captured: $(date -u '+%Y-%m-%d %H:%M:%S UTC')"
        echo " Host    : ${REMOTE_HOSTNAME:-unknown} (${REMOTE_IP:-unknown})"
        echo "================================================================"
        echo ""
    } >> "$outfile"

    local cmd rc
    for cmd in "${commands[@]}"; do
        {
            echo "=============================================="
            echo "$cmd"
        } >> "$outfile"

        target_exec "$cmd" >> "$outfile" 2>&1
        rc=$?
        echo "[exit: $rc]" >> "$outfile"
        echo "" >> "$outfile"

        log_direct_remote_command "$cmd" "system_info_${label}"

        if (( rc == 0 )); then
            printf "  ${GREEN}[OK]${RESET}      %s\n" "$cmd"
        else
            printf "  ${RED}[exit %3d]${RESET} %s\n" "$rc" "$cmd"
        fi
    done

    info "System info ($label) saved to: $outfile"
}

# ---------- Defensive package install (before start snapshot) ----------
# Some Ubuntu cloud images ship without `numactl`, `pciutils` (lspci), or
# `dmidecode`. Without them, the start snapshot would silently fail or omit
# data. Install them up front so both snapshots are reliable.
ensure_baseline_packages() {
    section_header "Ensure baseline packages (numactl, pciutils, lsb-release, dmidecode)"

    # Defensive cleanup of stale ROCm/AMDGPU/graphics apt source files left
    # over from a previous (failed) install. If a prior run installed e.g.
    # amdgpu-install_31.20.*_all.deb (which pins apt at the now-404
    # rocm/apt/26.11), the very first `apt-get update` below would fail
    # with "404 Not Found" and stay failed until the broken .list files
    # were manually removed. We pre-emptively delete them so the install
    # is idempotent across previous-run failures.
    #
    # Safe on a clean VM: `rm -f` on non-existent paths is a no-op. The
    # next install_rocm_runtime() phase reinstalls amdgpu-install from
    # the correct source, which rewrites these .list files with the
    # right repo URLs.
    ssh_remote_cmd "sudo rm -f /etc/apt/sources.list.d/rocm.list /etc/apt/sources.list.d/graphics.list /etc/apt/sources.list.d/amdgpu.list  # Remove stale ROCm/AMDGPU/graphics apt sources from any prior failed install (idempotent: no-op on a clean VM)"

    ssh_apt "apt-get update -qq  # Refresh package lists for baseline install"
    ssh_apt "apt-get install -y numactl pciutils lsb-release dmidecode  # Defensive install: tools used by system_info snapshots"
}

# ---------- Environment variables (remote, filtered) ----------
# Source /etc/profile.d/rocm.sh first (best-effort) so the captured environment
# reflects the ROCm PATH/LD additions that are configured by this installer.
# Non-login SSH commands (and bash -c sub-shells in local mode) do NOT source
# /etc/profile.d/* by default, which is why the env file would otherwise show
# a plain PATH with no /opt/rocm/bin.
collect_env_variables() {
    echo ""
    echo "Collecting filtered remote environment variables -> $ENV_FILE"

    local env_cmd
    env_cmd="{ [ -r /etc/profile.d/rocm.sh ] && . /etc/profile.d/rocm.sh; } 2>/dev/null; printenv | grep -Eiv 'KEY|TOKEN|SECRET|PASS|AUTH|CRED|BEARER|PRIVATE|LICENSE'"

    target_exec "$env_cmd" > "$ENV_FILE" 2>&1
    local rc=$?

    log_direct_remote_command "$env_cmd > env_variables.txt" "env_variables"

    if (( rc == 0 )); then
        echo "  Env vars saved ($(wc -l < "$ENV_FILE" 2>/dev/null || echo 0) lines, exit: 0)"
    else
        echo "  Env vars saved (exit: $rc — grep may have filtered everything)"
    fi
}

# ---------- journalctl: per-boot, current + previous + previous-previous ----------
# After two reboots in this script, the boots are:
#   -b 0  : current (post-2nd-reboot, where validation runs)
#   -b -1 : between the two reboots (post-1st-reboot, before ROCm install)
#   -b -2 : pre-install (before any reboots)
# If a boot doesn't exist (fresh image with no history), journalctl prints a
# brief "Failed to look up boot" line and the script moves on.
collect_journalctl() {
    echo ""
    echo "Collecting remote journalctl (boots 0, -1, -2) -> $JOURNAL_FILE"

    : > "$JOURNAL_FILE"
    local boot
    for boot in 0 -1 -2; do
        local label
        case "$boot" in
            0)  label="boot 0 (current)" ;;
            -1) label="boot -1 (previous)" ;;
            -2) label="boot -2 (previous-previous)" ;;
        esac
        {
            echo "================================================================"
            echo "===== ${label} ====="
            echo "================================================================"
            target_exec "journalctl -b ${boot} --no-pager" 2>&1
            echo ""
        } >> "$JOURNAL_FILE"
    done

    log_direct_remote_command \
        "for b in 0 -1 -2; do echo \"== boot \$b ==\"; journalctl -b \$b --no-pager; done > journalctl.txt" \
        "journalctl"

    local lines
    lines=$(wc -l < "$JOURNAL_FILE" 2>/dev/null || echo 0)
    echo "  journalctl saved (${lines} lines across 3 boots)"
}

# ---------- dmesg -T ----------
collect_dmesg() {
    echo ""
    echo "Collecting remote dmesg -T -> $DMESG_FILE"

    target_exec "dmesg -T" > "$DMESG_FILE" 2>&1
    local rc=$?

    log_direct_remote_command "dmesg -T > dmesg.txt" "dmesg"

    local lines
    lines=$(wc -l < "$DMESG_FILE" 2>/dev/null || echo 0)
    echo "  dmesg saved (exit: $rc, $lines lines)"
    if (( rc != 0 )); then
        echo "  NOTE: dmesg may require sudo if dmesg_restrict=1 on the remote."
    fi
}

# ---------- Display Helpers ----------
display_connection_details() {
    echo ""
    if [[ "$EXECUTION_MODE" == "local" ]]; then
        echo "  Connection Details:"
        echo "    Mode:     local execution (this machine)"
        echo "    Host:     $(hostname) ($(hostname -I 2>/dev/null | awk '{print $1}'))"
        echo ""
        echo "  Hostname       : ${REMOTE_HOSTNAME:-unknown}"
        echo "  Remote Host IP : ${REMOTE_IP} (placeholder; running locally)"
        echo "  Local User     : ${SSH_USER}"
        echo "  Ubuntu Version : ${UBUNTU_VERSION}"
        echo "  ROCm Version   : ${ROCM_VERSION}"
        echo "  AMDGPU URL     : ${AMDGPU_URL}"
        echo "  Output Dir     : ${OUTPUT_DIR}"
        echo "  Resume state   : ${RESUME_STATE_FILE} (stage: ${RESUME_STAGE})"
        echo ""
        return 0
    fi

    echo "  Connection Details:"
    echo "    BASH:    ssh -i ${SSH_KEY} ${SSH_USER}@${REMOTE_IP}"
    echo "    Windows: ssh -i ${SSH_KEY_WIN} ${SSH_USER}@${REMOTE_IP}"
    echo ""
    echo "  Hostname       : ${REMOTE_HOSTNAME:-unknown}"
    echo "  Remote Host IP : ${REMOTE_IP}"
    echo "  Remote User    : ${SSH_USER}"
    echo "  Ubuntu Version : ${UBUNTU_VERSION}"
    echo "  ROCm Version   : ${ROCM_VERSION}"
    echo "  AMDGPU URL     : ${AMDGPU_URL}"
    echo "  SSH Key        : ${SSH_KEY}"
    echo "  Output Dir     : ${OUTPUT_DIR}"
    echo ""
}

get_remote_hostname() {
    REMOTE_HOSTNAME=$(target_exec 'hostname' 2>/dev/null || echo "unknown")
}

# ---------- Remote OS / GPU detection ----------
# ---------- ROCm version + amdgpu-install .deb resolution ----------
# resolve_rocm_version    : if ROCM_VERSION="latest", query repo.radeon.com for
#                           the newest version directory (e.g. 7.2.1) and pin
#                           ROCM_VERSION to it for the rest of the run.
# resolve_amdgpu_deb_version: if AMDGPU_DEB_VERSION="auto", list the directory
#                           for the chosen ROCm version + Ubuntu codename and
#                           extract the amdgpu-install_*_all.deb filename.
#
# Both run on the controller (the workstation in remote mode, the VM itself in
# local mode). On a --resume run, ROCM_VERSION and AMDGPU_DEB_VERSION are
# already concrete values restored from the resume state file, so both
# functions short-circuit and become no-ops.
resolve_rocm_version() {
    if [[ "${ROCM_VERSION,,}" != "latest" ]]; then
        return 0
    fi

    section_header "Resolve ROCm version (ROCM_VERSION=latest)"

    # The fetch runs on the TARGET, not on the controller:
    #   - Remote mode: target_exec → SSH → curl on the AMD VM (which has
    #     unrestricted access to AMD's repo by construction).
    #   - Local mode:  target_exec → bash -c on this same machine.
    # This avoids "controller can't reach repo.radeon.com" failures behind
    # corporate firewalls / proxies / DNS filtering on the workstation.
    local index_url="https://repo.radeon.com/amdgpu-install/"
    local listing latest curl_err curl_rc

    # Verify curl exists on the target. If it doesn't, give the user a
    # specific instruction rather than a generic "Could not fetch".
    if ! target_exec 'command -v curl >/dev/null 2>&1'; then
        die "curl not found on target. Either install curl on the target or pin ROCM_VERSION explicitly in .rocm-install.conf."
    fi

    # Run curl on the target. We let stderr surface (no 2>/dev/null) so any
    # genuine failure mode (TLS, HTTP error, DNS) is visible. Stdout
    # captured into $listing; stderr captured into $curl_err for inclusion
    # in the die() message below if curl fails.
    curl_err=$(mktemp)
    listing=$(target_exec "curl -fsSL --max-time 30 '$index_url'" 2>"$curl_err")
    curl_rc=$?

    if (( curl_rc != 0 )); then
        echo "  curl exit: $curl_rc"
        echo "  curl stderr:"
        sed 's/^/    /' "$curl_err"
        rm -f -- "$curl_err"
        die "Could not fetch $index_url from the target. Set ROCM_VERSION explicitly in .rocm-install.conf."
    fi
    rm -f -- "$curl_err"

    # IMPORTANT: repo.radeon.com/amdgpu-install/ contains TWO unrelated
    # families of subdirectories:
    #
    #   ROCm release versions   - single-digit major: 5.x, 5.x.y, 6.x.y,
    #                             7.x, 7.x.y    (these are what we want)
    #   AMDGPU driver releases  - two-digit major:   21.x, 22.x, 23.x,
    #                             25.x, 30.x, 31.x  (these are NOT ROCm)
    #
    # Both contain amdgpu-install_*_all.deb files. The driver-release
    # .debs configure apt for an OLDER ROCm release (e.g. the 31.20
    # driver pins rocm/apt/26.11, which currently 404s on the public
    # repo and breaks every subsequent apt operation).
    #
    # We restrict the regex to single-digit majors (5-9) so the driver
    # directories are ignored. ROCm has used majors 5, 6, 7 historically;
    # this leaves room for 8 and 9 without further changes. If/when ROCm
    # eventually ships a major-10 release this regex will need a refresh.
    latest=$(printf '%s\n' "$listing" \
        | grep -oE 'href="[5-9]\.[0-9]+(\.[0-9]+)?/?"' \
        | grep -oE '[5-9]\.[0-9]+(\.[0-9]+)?' \
        | sort -uV \
        | tail -1)

    if [[ -z "$latest" ]]; then
        die "Could not parse any ROCm-style version directories (single-digit major) from $index_url. Set ROCM_VERSION explicitly in .rocm-install.conf."
    fi

    ROCM_VERSION="$latest"
    info "Resolved latest ROCm version: ${BOLD}${ROCM_VERSION}${RESET}"
}

resolve_amdgpu_deb_version() {
    if [[ -n "$AMDGPU_DEB_VERSION" && "${AMDGPU_DEB_VERSION,,}" != "auto" ]]; then
        return 0
    fi

    section_header "Discover amdgpu-install .deb filename (AMDGPU_DEB_VERSION=auto)"

    if ! target_exec 'command -v curl >/dev/null 2>&1'; then
        die "curl not found on target. Either install curl on the target or pin AMDGPU_DEB_VERSION explicitly in .rocm-install.conf."
    fi

    if [[ -z "$UBUNTU_CODENAME" ]]; then
        die "resolve_amdgpu_deb_version called before UBUNTU_CODENAME was detected (internal ordering bug)."
    fi

    local dir_url="https://repo.radeon.com/amdgpu-install/${ROCM_VERSION}/ubuntu/${UBUNTU_CODENAME}/"
    local listing deb_filename curl_err curl_rc

    # Run curl on the target so corporate-firewall'd workstations don't
    # block the repo lookup. Surface stderr on failure for diagnostics.
    curl_err=$(mktemp)
    listing=$(target_exec "curl -fsSL --max-time 30 '$dir_url'" 2>"$curl_err")
    curl_rc=$?

    if (( curl_rc != 0 )); then
        echo "  curl exit: $curl_rc"
        echo "  curl stderr:"
        sed 's/^/    /' "$curl_err"
        rm -f -- "$curl_err"
        die "Could not fetch $dir_url from the target. Check ROCM_VERSION ($ROCM_VERSION) + codename ($UBUNTU_CODENAME), or pin AMDGPU_DEB_VERSION explicitly."
    fi
    rm -f -- "$curl_err"

    deb_filename=$(printf '%s\n' "$listing" \
        | grep -oE 'amdgpu-install_[0-9][^"<>[:space:]]*_all\.deb' \
        | sort -uV \
        | tail -1)

    if [[ -z "$deb_filename" ]]; then
        die "Could not find amdgpu-install_*_all.deb in $dir_url. Pin AMDGPU_DEB_VERSION explicitly."
    fi

    AMDGPU_DEB_VERSION=$(printf '%s\n' "$deb_filename" \
        | sed -E 's/^amdgpu-install_([^_]+)_all\.deb$/\1/')
    info "Resolved AMDGPU_DEB_VERSION = ${BOLD}${AMDGPU_DEB_VERSION}${RESET}"
    info "(.deb filename = ${deb_filename})"
}

detect_remote_os() {
    section_header "Detect remote Ubuntu codename"

    UBUNTU_CODENAME=$(target_exec 'lsb_release -cs' 2>/dev/null | tr -d '[:space:]')

    case "$UBUNTU_CODENAME" in
        noble)
            UBUNTU_VERSION="24.04 LTS (noble)"
            ;;
        jammy)
            UBUNTU_VERSION="22.04 LTS (jammy)"
            ;;
        "")
            die "Could not detect remote Ubuntu codename (lsb_release returned empty)."
            ;;
        *)
            die "Unsupported Ubuntu codename: '$UBUNTU_CODENAME'. Expected noble or jammy."
            ;;
    esac

    # Resolve ROCM_VERSION and AMDGPU_DEB_VERSION now that we know the codename.
    # Both are no-ops on a --resume run (concrete values restored from state).
    resolve_rocm_version
    resolve_amdgpu_deb_version

    AMDGPU_URL="https://repo.radeon.com/amdgpu-install/${ROCM_VERSION}/ubuntu/${UBUNTU_CODENAME}/amdgpu-install_${AMDGPU_DEB_VERSION}_all.deb"

    info "Codename       : ${BOLD}${UBUNTU_CODENAME}${RESET}"
    info "Version label  : ${BOLD}${UBUNTU_VERSION}${RESET}"
    info "ROCm version   : ${BOLD}${ROCM_VERSION}${RESET}"
    info "AMDGPU package : ${AMDGPU_URL}"
}

detect_gpu_arch() {
    section_header "Detect GPU compute architecture (rocminfo)"

    # ----- Pre-flight: verify rocminfo is on disk at all -----
    # If it isn't, ROCm itself didn't install — surface a clear message rather
    # than the more generic "Could not detect GPU architecture" downstream.
    if ! target_exec 'test -x /opt/rocm/bin/rocminfo' 2>/dev/null; then
        error "/opt/rocm/bin/rocminfo not present or not executable."
        warn  "ROCm runtime install likely did not complete cleanly."
        warn  "Diagnostic: dpkg -l | grep -E 'rocminfo|hsa-rocr|rocm-core'"
        target_exec "dpkg -l 2>/dev/null | grep -E 'rocminfo|hsa-rocr|rocm-core' || true" 2>&1 \
            | sed 's/^/    /'
        die "rocminfo is missing — cannot detect GPU architecture."
    fi

    # ----- Pre-flight: amdgpu kernel module must be loaded -----
    # After a non-DKMS install path, or if amdgpu-dkms's module build failed
    # silently, the module won't be loaded after reboot 2 — and rocminfo will
    # then fail to enumerate any agents. Detect and try to recover.
    if ! target_exec 'lsmod 2>/dev/null | grep -q "^amdgpu "' 2>/dev/null; then
        warn "amdgpu kernel module is not loaded; attempting modprobe..."
        target_exec 'sudo modprobe amdgpu' 2>&1 | sed 's/^/    /' || true
        sleep 5
        if ! target_exec 'lsmod 2>/dev/null | grep -q "^amdgpu "' 2>/dev/null; then
            warn "amdgpu still not loaded after modprobe. Diagnostics follow:"
            target_exec 'dkms status 2>&1; ls /lib/modules/$(uname -r)/updates/dkms/ 2>&1 || true' 2>&1 \
                | sed 's/^/    /'
        else
            success "amdgpu kernel module is now loaded."
        fi
    fi

    # ----- Detect with retry (GPU agents can take a moment to register) -----
    local attempt
    for attempt in 1 2 3; do
        GPU_ARCH=$(target_exec '/opt/rocm/bin/rocminfo 2>/dev/null | awk "/^[[:space:]]+Name:[[:space:]]+gfx/ {print \$2; exit}"' \
            2>/dev/null | tr -d '[:space:]')
        if [[ -n "$GPU_ARCH" ]]; then
            break
        fi
        if (( attempt < 3 )); then
            warn "rocminfo did not enumerate a gfx agent (attempt ${attempt}/3); retrying in 5s..."
            sleep 5
        fi
    done

    if [[ -z "$GPU_ARCH" ]]; then
        # Dump enough state for the user to diagnose without re-running.
        echo ""
        warn "rocminfo could not detect a GPU architecture. Collecting diagnostics:"
        echo ""
        echo "  --- lsmod (amdgpu/amdkfd) ---"
        target_exec 'lsmod | grep -E "^amdgpu|^amdkfd" || echo "(neither amdgpu nor amdkfd is loaded)"' 2>&1 \
            | sed 's/^/    /'
        echo ""
        echo "  --- /dev/kfd, /dev/dri ---"
        target_exec 'ls -la /dev/kfd /dev/dri/ 2>&1 || true' 2>&1 \
            | sed 's/^/    /'
        echo ""
        echo "  --- rocminfo (first 30 lines) ---"
        target_exec '/opt/rocm/bin/rocminfo 2>&1 | head -30 || true' 2>&1 \
            | sed 's/^/    /'
        echo ""
        die "Could not detect GPU architecture from rocminfo. Is ROCm installed and the GPU visible?"
    fi
    if [[ ! "$GPU_ARCH" =~ ^gfx[0-9a-f]+$ ]]; then
        die "Detected GPU architecture '$GPU_ARCH' does not look like a gfx target."
    fi

    success "GPU arch       : ${BOLD}${GPU_ARCH}${RESET}"

    log_direct_remote_command \
        "/opt/rocm/bin/rocminfo | awk '/^  Name:[[:space:]]+gfx/ {print \$2; exit}'  # detected: $GPU_ARCH" \
        "detect_gpu_arch"
}

# ---------- Connection / SSH setup ----------
gather_connection_details() {
    section_header "Gather connection details"

    if [[ "$EXECUTION_MODE" == "local" ]]; then
        # Local mode: there's nothing remote to dial. Set placeholder values
        # so the rest of the script (state file naming, summary lines,
        # display_connection_details) has stable, meaningful strings.
        REMOTE_IP="localhost"
        REMOTE_HOST="localhost"
        SSH_KEY="(not used in local mode)"
        SSH_KEY_WIN="(not used in local mode)"
        SSH_USER="${SSH_USER:-$(id -un)}"
        info "Mode  : ${BOLD}local${RESET}"
        info "Target: localhost (this machine, $(hostname))"
        return 0
    fi

    if [[ -z "${REMOTE_IP:-}" ]]; then
        local default_ip=""
        if [[ -f "$IP_CACHE_FILE" ]]; then
            default_ip=$(cat "$IP_CACHE_FILE" 2>/dev/null | tr -d '[:space:]')
        fi

        if [[ -n "$default_ip" ]]; then
            run_local_command "read -r -p 'Enter the IP address of the remote Ubuntu 24.04 LTS system [${default_ip}]: ' REMOTE_IP"
        else
            run_local_command "read -r -p 'Enter the IP address of the remote Ubuntu 24.04 LTS system: ' REMOTE_IP"
        fi
        REMOTE_IP="${REMOTE_IP:-$default_ip}"
    fi

    if [[ -z "${REMOTE_IP:-}" ]]; then
        die "No IP address provided."
    fi

    # Cache for next run.
    mkdir -p "$STATE_DIR"
    echo "$REMOTE_IP" > "$IP_CACHE_FILE"

    REMOTE_HOST="${SSH_USER}@${REMOTE_IP}"
    info "Target:  ${BOLD}${REMOTE_HOST}${RESET}"
    info "SSH key: ${SSH_KEY}"
}

setup_ssh_agent() {
    if [[ "$EXECUTION_MODE" == "local" ]]; then
        return 0   # No SSH agent needed when running directly on the target.
    fi

    section_header "Load SSH key into ssh-agent (passphrase prompt expected)"

    if [[ -z "${SSH_AUTH_SOCK:-}" ]] || ! ssh-add -l >/dev/null 2>&1; then
        run_local_command "eval \"\$(ssh-agent -s)\" >/dev/null"
    fi

    # ssh-add reads the passphrase directly from /dev/tty in normal operation.
    # However, in Git-Bash on Windows (Mintty) when our stdout/stderr have
    # been redirected through a tee/sed pipeline, the prompt and the
    # "Bad passphrase, try again" retry messages can be buffered or lost,
    # giving the user only ONE chance even though ssh-add internally allows
    # three. Below we:
    #   - explicitly `< /dev/tty` so reads come from the controlling terminal;
    #   - allow up to 3 outer retries from us with clear messages between them;
    #   - print a tag-prefixed warning rather than failing silently.
    print_step_header
    printf "${MAGENTA}\$${RESET} ${BOLD}ssh-add '%s'${RESET}\n" "$SSH_KEY"

    local attempt=0
    local max_attempts=3
    local rc=1
    while (( attempt < max_attempts )); do
        attempt=$((attempt + 1))
        if ssh-add "$SSH_KEY" </dev/tty; then
            rc=0
            break
        fi
        rc=$?
        if (( attempt < max_attempts )); then
            warn "ssh-add failed (attempt ${attempt}/${max_attempts}). Wrong passphrase or bad key path?"
            warn "Retrying — please re-enter the passphrase for ${SSH_KEY}."
        fi
    done

    if (( rc != 0 )); then
        printf "${RED}[exit: %d]${RESET}\n" "$rc"
        CURRENT_PHASE_FAILURES=$((CURRENT_PHASE_FAILURES + 1))
        TOTAL_FAILED_COMMANDS=$((TOTAL_FAILED_COMMANDS + 1))
        die "ssh-add failed after ${max_attempts} attempts. Check the key path and passphrase."
    fi
    success "SSH key loaded into ssh-agent."

    info "Keys currently loaded in ssh-agent:"
    run_local_command "ssh-add -l"
}

verify_ssh_connectivity() {
    if [[ "$EXECUTION_MODE" == "local" ]]; then
        section_header "Verify local privileges"
        if [[ "$EUID" -ne 0 ]]; then
            die "Local mode must run as root. Re-execution under sudo failed; please run: sudo bash $SCRIPT_NAME"
        fi
        success "Running as root (uid 0)."
        return 0
    fi

    section_header "Verify SSH connectivity"

    # `true` is intentional here: it's the smallest possible no-op command, so
    # we use it purely to confirm that the SSH transport, key, and remote shell
    # are working before any real work runs. The trailing comment is so this
    # entry doesn't look out-of-place in commands_executed.sh.
    ssh_remote_cmd "true  # SSH connectivity check (no-op exit 0 to verify auth + reachability)" \
        || die "Unable to SSH to $REMOTE_HOST. Check IP, key, and network."
    success "Connection OK."
}

wait_for_system_online() {
    section_header "Wait for remote to come back online"

    sleep 15

    local DEADLINE
    DEADLINE=$(( $(date +%s) + 600 ))
    local ATTEMPT=0

    while true; do
        ATTEMPT=$((ATTEMPT + 1))
        local NOW
        NOW=$(date +%s)

        if (( NOW >= DEADLINE )); then
            die "Remote did not come back online within 5 minutes."
        fi

        printf "${DIM}[%s]${RESET} Attempt %d: probing %s ...\n" \
            "$(date '+%H:%M:%S')" "$ATTEMPT" "$REMOTE_HOST"

		local CURRENT_BOOT_ID
		if CURRENT_BOOT_ID=$(ssh "${SSH_OPTS[@]}" \
								-o ConnectTimeout=5 \
								-o BatchMode=yes \
								"$REMOTE_HOST" 'cat /proc/sys/kernel/random/boot_id' 2>/dev/null); then

			# Intentionally global: read by wait_for_system_online
			if [[ -n "$CURRENT_BOOT_ID" && "$CURRENT_BOOT_ID" != "$BOOT_ID_BEFORE_REBOOT" ]]; then
				success "Remote is back. New boot_id: $CURRENT_BOOT_ID (reboot confirmed)."
				break
			else
				warn "Reachable, but boot_id unchanged ($CURRENT_BOOT_ID) — not rebooted yet. Polling..."
			fi
		else
			info "Not reachable yet."
		fi


        sleep 10
    done
}

# ============================================================
# ---------- ROCm install phases -----------------------------
# ============================================================

# STEP 1: Install ROCm Runtime Tools
#
# This phase contains the two reboots required by the install. To support
# local-mode resume across reboots (where the script process dies when the
# system goes down), it is split into three sub-stages keyed off
# $RESUME_STAGE. In remote mode the script runs straight through all three
# without exiting.
install_rocm_runtime() {
    skip_if_complete "rocm_runtime" && return

    local stage="${RESUME_STAGE:-fresh}"

    # ----- Sub-stage A: pre-first-reboot -----
    # apt update + dist upgrade, then reboot to pick up the upgraded kernel
    # before installing the AMD GPU kernel module package.
    if [[ "$stage" == "fresh" ]]; then
        ssh_apt "apt-get update  # Update the list of available packages (does not install pkgs)"
        ssh_apt 'apt-get -o Dpkg::Options::="--force-confdef" -o Dpkg::Options::="--force-confold" -y upgrade  # Upgrades packages; keep locally modified config files (equivalent to choosing option 2 at sshd_config prompt)'

        # do_reboot:
        #   remote mode -> ssh sudo reboot, then wait_for_system_online
        #   local  mode -> persist resume state, install systemd unit, reboot
        #                  (the script exits here as the system goes down)
        do_reboot "after_reboot_1"
        # Only reached in remote mode; falls through to sub-stage B.
    fi

    # ----- Sub-stage B: between the two reboots -----
    # Download the AMD GPU installer .deb, optionally verify SHA256, install
    # it (which configures the ROCm apt repo), then install the ROCm stack
    # and amdgpu-dkms, then reboot to load the new kernel module.
    if [[ "$stage" == "fresh" || "$stage" == "after_reboot_1" ]]; then
        ssh_remote_cmd "wget -O amdgpu-install_${AMDGPU_DEB_VERSION}_all.deb ${AMDGPU_URL}  # Downloads AMD GPU Installer .deb (auto-detected codename: ${UBUNTU_CODENAME})"

        # SHA256 verification of downloaded .deb (skipped if EXPECTED_AMDGPU_DEB_SHA256 unset)
        if [[ -n "$EXPECTED_AMDGPU_DEB_SHA256" ]]; then
            ssh_remote_cmd "echo '${EXPECTED_AMDGPU_DEB_SHA256}  amdgpu-install_${AMDGPU_DEB_VERSION}_all.deb' | sha256sum -c -  # Verify SHA256 of downloaded .deb against EXPECTED_AMDGPU_DEB_SHA256"
        else
            echo ""
            echo "  NOTE: EXPECTED_AMDGPU_DEB_SHA256 is not set; skipping checksum verification."
            echo "        To enable, sha256sum the .deb on a trusted machine and set the value"
            echo "        in .rocm-install.conf or as an env var."
        fi

        ssh_apt "apt-get install -y ./amdgpu-install_${AMDGPU_DEB_VERSION}_all.deb  # Install AMD GPU Installer (also writes a versioned /etc/apt/sources.list.d/rocm.list pointing at /rocm/apt/${ROCM_VERSION})"

        # The amdgpu-install_${ROCM_VERSION} .deb writes /etc/apt/sources.list.d/rocm.list
        # with TWO repo lines:
        #   1) deb ... https://repo.radeon.com/rocm/apt/${ROCM_VERSION}     noble main   (works)
        #   2) deb ... https://repo.radeon.com/graphics/${ROCM_VERSION}/ubuntu noble main (often 404)
        #
        # On point releases (e.g. 7.2.2) the /graphics/${ROCM_VERSION}/ path simply
        # does not exist on repo.radeon.com — only /graphics/<major.minor>/ (e.g.
        # /graphics/7.2/) and the previous patch (e.g. /graphics/7.2.1/) do. Without
        # this patch, the next `apt-get update` fails with:
        #     E: The repository 'https://repo.radeon.com/graphics/${ROCM_VERSION}/ubuntu
        #        noble Release' does not have a Release file.
        # which returns exit 100. That cascades into the inner `apt-get update`
        # invoked by `amdgpu-install` below, which silently aborts the install
        # before pulling in the rocmdev/hiplibsdk packages — so /opt/rocm/bin/amdclang++
        # and /opt/rocm/bin/hipconfig never land, and the rocBLAS clients build
        # later fails ("CMAKE_CXX_COMPILER /opt/rocm/bin/amdclang++ is not a full
        # path to an existing compiler tool").
        #
        # Fix: rewrite "graphics/${ROCM_VERSION}" to "graphics/${ROCM_VERSION%.*}",
        # i.e. the major.minor (which always exists on repo.radeon.com). This is
        # exactly the workaround AMD's own ROCm 7.2.2 quick-start docs prescribe.
        ssh_remote_cmd "sudo sed -i 's|graphics/${ROCM_VERSION}|graphics/${ROCM_VERSION%.*}|g' /etc/apt/sources.list.d/rocm.list  # Patch broken graphics/<patch> URL to graphics/<major.minor> per AMD's ROCm quick-start workaround"

        ssh_remote_cmd "sudo DEBIAN_FRONTEND=noninteractive amdgpu-install -y --usecase=rocm,rocmdev,hiplibsdk,mlsdk,opencl,graphics --no-dkms  # Install ROCm Runtime, HIP Runtime + Compiler (hipcc), rocBLAS, rocBLASLt, rocFFT, rocRAND, rocSOLVER, rocSPARSE, RCCL, MIOpen, rocWMMA, rocPRIM, rocThrust, hipBLASLt, hipBLAS, hipFFT, hipRAND, hipSPARSE, hipSOLVER, hipTensor, OpenCL runtime and graphics stack"
        ssh_apt "apt-get install -y amdgpu-dkms  # Install AMD GPU kernel driver module package"
        ssh_apt "apt-get install -y rdma-core ibverbs-providers libibverbs1  # Install InfiniBand and RDMA userspace libraries required by the amdgpu kernel module"
        ssh_apt "apt-get install -y linux-modules-extra-\$(uname -r)  # Install peer memory symbols kernel modules needed by amdgpu"
        ssh_remote_cmd "sudo depmod -a  # Rebuild kernel module dependency map"
        ssh_apt "apt-get install -y rocm-libs  # Install rocm-core, hsa-rocr, hip-runtime-amd, rocblas, rocfft, rocrand, rocsolver, rocsparse, rccl, hipblas, hipblaslt, hipfft, hiprand, hipsparse, hipsolver, hiptensor"

        do_reboot "after_reboot_2"
        # Only reached in remote mode; falls through to sub-stage C.
    fi

    # ----- Sub-stage C: post-second-reboot -----
    # The kernel is now running with amdgpu-dkms loaded. Mark the phase done.
    mark_step_complete "rocm_runtime"
}

# STEP 2: Configure ROCm Environment
#
# Post-install configuration:
#   - Add the SSH user to render/video groups (no-op for root, useful for non-root users)
#   - Persist /opt/rocm/bin in PATH for all login shells via /etc/profile.d/rocm.sh
#   - Register /opt/rocm/lib with the dynamic linker via /etc/ld.so.conf.d/rocm.conf
#
# Note: amdgpu-install already configures a versioned, signed-by repo at
# /etc/apt/sources.list.d/rocm.list pointing at /rocm/apt/${ROCM_VERSION}, so
# no additional repo setup is needed here.
configure_rocm_environment() {
    skip_if_complete "rocm_environment" && return

    ssh_remote_cmd "sudo usermod -a -G render,video \$LOGNAME  # Adds current user to render,video groups (no-op for root)"

    ssh_remote_cmd "echo 'export PATH=/opt/rocm/bin:\$PATH' | sudo tee /etc/profile.d/rocm.sh >/dev/null && sudo chmod 0644 /etc/profile.d/rocm.sh  # Persist /opt/rocm/bin in PATH for all login shells"

    ssh_remote_cmd "echo '/opt/rocm/lib' | sudo tee /etc/ld.so.conf.d/rocm.conf >/dev/null && sudo ldconfig  # Add /opt/rocm/lib to dynamic linker config and refresh cache"

    mark_step_complete "rocm_environment"
}

# STEP 3: Install ROCm Validation Suite (RVS)
#
# The two packages installed in this phase (amd-smi-lib, rocm-validation-suite)
# come from the ROCm apt repo that was configured by the amdgpu-install .deb
# in install_rocm_runtime(). After reboot 2 the apt cache reflects the state
# from BEFORE the install — the `dpkg --add-architecture` etc. that
# amdgpu-install ran behind the scenes don't propagate to apt's cached
# package list automatically. Without an explicit `apt-get update` here, the
# install fails with:
#
#     E: Unable to locate package amd-smi-lib
#     E: Unable to locate package rocm-validation-suite
#
# even though both packages are present in the configured repo. The
# `apt-get update` call below is the fix.
install_rocm_validation_suite() {
    skip_if_complete "rocm_validation_suite" && return

    ssh_apt "apt-get update  # Refresh apt cache so the ROCm repo's amd-smi-lib + rocm-validation-suite are locatable post-reboot"
    ssh_apt "apt-get install -y libpci3 libpci-dev libyaml-cpp-dev amd-smi-lib  # Install RVS runtime dependencies (rocblas already installed via rocm-libs in STEP 1)"
    ssh_apt "apt-get install -y rocm-validation-suite  # Install the ROCm Validation Suite (RVS)"

    mark_step_complete "rocm_validation_suite"
}

# STEP 4: Compile ROCm Benchmark Code (rocBLAS clients)
compile_rocm_benchmark_code() {
    skip_if_complete "rocm_benchmark_code" && return

    detect_gpu_arch

    ssh_apt "apt-get install -y gfortran  # Install Fortran BLAS/LAPACK symbols used by executables"
    ssh_apt "apt-get install -y libgtest-dev  # Install Google Test (GTest) unit testing framework"
    ssh_apt "apt-get remove cmake cmake-data -y  # Remove old cmake as version 3.22 is outdated for rocBLAS"

    # Modern apt key handling: write Kitware key to /etc/apt/keyrings as a
    # dearmored binary keyring, then reference it via signed-by=. The legacy
    # apt-key tool is deprecated on noble (warns) and removed on Ubuntu 25.10+.
    ssh_remote_cmd "sudo install -m 0755 -d /etc/apt/keyrings  # Ensure /etc/apt/keyrings exists (recommended path for repo-scoped GPG keys)"
    ssh_remote_cmd "wget -qO - https://apt.kitware.com/keys/kitware-archive-latest.asc | sudo gpg --dearmor --yes -o /etc/apt/keyrings/kitware.gpg  # Download Kitware GPG key and store as a repo-scoped binary keyring (modern signed-by= pattern, replaces deprecated apt-key). --yes makes this idempotent: overwrites existing keyring without prompting on re-run."
    ssh_remote_cmd "echo 'deb [arch=amd64 signed-by=/etc/apt/keyrings/kitware.gpg] https://apt.kitware.com/ubuntu/ ${UBUNTU_CODENAME} main' | sudo tee /etc/apt/sources.list.d/kitware.list  # Adds the official Kitware APT repository (codename: ${UBUNTU_CODENAME}) scoped to the Kitware key only"

    ssh_apt "apt-get update  # Update the list of available packages (does not install pkgs)"
    ssh_apt "apt-get install -y cmake  # Install up-to-date cmake"
    ssh_apt "apt-get install -y git python3-dev  # Install Python 3 header files and development libraries for compiling C/C++ code"
    ssh_remote_cmd "git clone https://github.com/ROCm/rocBLAS.git  # Clone the official rocBLAS source code repository from GitHub to the local machine"
    ssh_remote_cmd "cd rocBLAS && git checkout rocm-${ROCM_VERSION} && timeout --kill-after=30s ${ROCBLAS_BUILD_TIMEOUT} ./install.sh --clients-only -a ${GPU_ARCH}  # (typically ~5 min; aborted if it stalls past ${ROCBLAS_BUILD_TIMEOUT}) Build rocBLAS benchmark and test clients (auto-detected arch: ${GPU_ARCH}). Note: SSH ServerAliveInterval/ServerAliveCountMax in SSH_OPTS additionally guarantees a wedged connection is dropped, not blocked-on forever."

    ssh_remote_cmd "mkdir -p ~/rocblas_tests  # Create results folder for rocBLAS test artifacts"

    mark_step_complete "rocm_benchmark_code"
}

# ============================================================
# ---------- STEP 5: Validation phase ------------------------
# ============================================================
#
# Runs end-to-end checks that prove rocBLAS actually works on this GPU.
# Failures roll up into the phase tracker so summary.txt shows FAIL.
# Each check produces a structured entry in validation.txt with a one-line
# PASS/FAIL header and a relevant excerpt of its output.

# Capture-and-execute helper for validation checks.
# Args:
#   $1 = check label (human-readable)
#   $2 = remote command (full text including trailing comment)
#   $3 = excerpt-extractor pipeline (run on captured stdout/stderr).
#        Default: `head -20`
#   $4 = optional path. If provided, the FULL captured stdout+stderr is also
#        saved to this file (e.g. so rocblas-bench output is preserved as a
#        regression baseline alongside the short excerpt in validation.txt).
run_validation_check() {
    local label="$1"
    local remote_cmd="$2"
    local excerpt_filter="${3:-head -20}"
    local save_full_to="${4:-}"

    VALIDATION_TOTAL=$((VALIDATION_TOTAL + 1))
    local check_num=$VALIDATION_TOTAL

    log_direct_remote_command "$remote_cmd"

    print_step_header

    if [[ "$EXECUTION_MODE" == "remote" ]]; then
        local ssh_prefix="ssh -i ${SSH_KEY} -o StrictHostKeyChecking=accept-new -o ConnectTimeout=10 -o ServerAliveInterval=30 -o ServerAliveCountMax=4 -o BatchMode=yes ${REMOTE_HOST}"
        printf "${DIM}Remote_Version:${RESET} ${MAGENTA}\$${RESET} ${DIM}%s${RESET} %s\n" "$ssh_prefix" "$remote_cmd"
        printf "${DIM}Local_Version:${RESET}  ${MAGENTA}\$${RESET} ${BOLD}%s${RESET}\n" "$remote_cmd"
    else
        printf "${DIM}Local_Version:${RESET}  ${MAGENTA}\$${RESET} ${BOLD}%s${RESET}\n" "$remote_cmd"
    fi

    local out_file
    out_file=$(mktemp)

    local start_e end_e elapsed
    start_e=$(date +%s)

    # Run against the target; tee captures output for excerpt building, while
    # still streaming to terminal/run.log via the global `exec > >(tee ...)`.
    target_exec "$remote_cmd" 2>&1 | tee "$out_file"
    local rc=${PIPESTATUS[0]}

    end_e=$(date +%s)
    elapsed=$((end_e - start_e))

    local status_word
    if (( rc == 0 )); then
        status_word="PASS"
        VALIDATION_PASSED=$((VALIDATION_PASSED + 1))
        printf "${GREEN}[PASS]${RESET}  validation %d/%d (%ds)\n" \
            "$check_num" "$VALIDATION_PLANNED" "$elapsed"
    else
        status_word="FAIL"
        printf "${RED}[exit: %d]${RESET}\n" "$rc"
        printf "${RED}[FAIL]${RESET}  validation %d/%d (%ds)\n" \
            "$check_num" "$VALIDATION_PLANNED" "$elapsed"
        CURRENT_PHASE_FAILURES=$((CURRENT_PHASE_FAILURES + 1))
        TOTAL_FAILED_COMMANDS=$((TOTAL_FAILED_COMMANDS + 1))
        local _step_padded _val_desc
        _step_padded=$(printf "%02d" "$COMMAND_COUNT")
        # Use the human label here ("hipconfig --full", "rocblas-bench 1024x1024 SGEMM",
        # etc.) — much more useful than the raw remote command.
        _val_desc="validation [${check_num}/${VALIDATION_PLANNED}]: ${label}"
        _record_command_failure "$_step_padded" "$rc" "$_val_desc"
    fi

    # Build the excerpt for validation.txt.
    local excerpt
    excerpt=$(eval "$excerpt_filter" < "$out_file" 2>/dev/null)
    if [[ -z "$excerpt" ]]; then
        excerpt="(no output captured)"
    fi

    # Header line with dot-leader.
    local header_text
    printf -v header_text "[%d/%d] %s" "$check_num" "$VALIDATION_PLANNED" "$label"
    local dots_count=$(( 60 - ${#header_text} ))
    (( dots_count < 4 )) && dots_count=4
    local dots
    dots=$(printf '.%.0s' $(seq 1 $dots_count))

    {
        printf "%s %s %s (exit %d, %ds)\n" \
            "$header_text" "$dots" "$status_word" "$rc" "$elapsed"
        printf '%s\n' "$excerpt" | sed 's/^/  /'
        echo ""
    } >> "$VALIDATION_FILE"

    # Optionally archive the full captured output (e.g. rocblas-bench.txt).
    # Done before deleting the tempfile so callers can use it as a regression
    # baseline across runs.
    if [[ -n "$save_full_to" ]]; then
        if cp -- "$out_file" "$save_full_to" 2>/dev/null; then
            info "Full output saved to: $save_full_to"
        else
            warn "could not save full output to $save_full_to"
        fi
    fi

    rm -f "$out_file"
    return $rc
}

validate_installation() {
    # Note: deliberately NOT skip_if_complete — validation should always run,
    # since it's the actual PASS/FAIL signal for the run.

    VALIDATION_TOTAL=0
    VALIDATION_PASSED=0
    VALIDATION_PLANNED=4
    VALIDATION_PHASE_START=$(date +%s)

    {
        echo "================================================================"
        echo " Post-install Validation Results"
        echo " Captured: $(date -u '+%Y-%m-%d %H:%M:%S UTC')"
        echo " Host    : ${REMOTE_HOSTNAME:-unknown} (${REMOTE_IP:-unknown})"
        echo "================================================================"
        echo ""
    } > "$VALIDATION_FILE"

    # 1. rocminfo — first gfx target is the GPU; capture its name.
    run_validation_check \
        "rocminfo gfx agent enumeration" \
        '/opt/rocm/bin/rocminfo | grep -E "Name:.*gfx" | head -1  # Confirm a gfx GPU agent is enumerable via ROCm' \
        'cat'

    # 2. hipconfig --full — pull the headline lines for the excerpt.
    run_validation_check \
        "hipconfig --full" \
        '/opt/rocm/bin/hipconfig --full  # Confirm HIP toolchain (compiler, paths, platform) is reported correctly' \
        'grep -E "^HIP version|^HIP_PATH|^ROCM_PATH|^HIP_COMPILER|^HIP_PLATFORM|^HIP_RUNTIME"'

    # 3. rocblas-bench — small 1024x1024 SGEMM, exits 0 on success.
    #    No LD_LIBRARY_PATH override needed: /opt/rocm/lib is on the loader
    #    path via the configure_rocm_environment phase (/etc/ld.so.conf.d/rocm.conf).
    #    The previous override pointed at directories that don't contain a
    #    librocblas.so (--clients-only builds with -DSKIP_LIBRARY=ON), and
    #    triggered a spurious "incompatible rocblas" warning from rocBLAS.
    #
    #    The awk pattern keeps the rocblas-Gflops data row in validation.txt as a
    #    regression baseline. Real rocblas-bench output looks like:
    #        transA,transB,M,N,K,alpha,lda,beta,ldb,ldc,rocblas-Gflops,us
    #        N,N,1024,1024,1024,1, 1024, 0, 1024, 1024, 13458.7, 159.469
    #    so the data row begins with "<X>,<Y>,<digit>" where X,Y in {N,T,C}. The
    #    previous regex "^[NCT][NCT],[0-9]" required two transpose chars with NO
    #    comma between them, so the data row was always silently filtered out.
    #    Fixed pattern: "^[NCT],[NCT],[0-9]".
    #    Full output is also archived to rocblas-bench.txt for reference.
    run_validation_check \
        "rocblas-bench 1024x1024 SGEMM" \
        '$HOME/rocBLAS/build/release/clients/staging/rocblas-bench -f gemm -r f32_r --transposeA N --transposeB N -m 1024 -n 1024 -k 1024 --alpha 1.0 --beta 0.0 --lda 1024 --ldb 1024 --ldc 1024  # Run a 1024x1024 SGEMM end-to-end on the GPU (must exit 0)' \
        'awk "/^Device ID|^rocBLAS version|^transA,transB,M,N,K|^[NCT],[NCT],[0-9]/{print}"' \
        "$ROCBLAS_BENCH_FILE"

    # 4. RVS gpup_single.conf — RVS-side smoke test (GPU properties, no stress).
    #    Heavier suites (peqt, iet, gst, MI300X_single.conf) remain manual.
    run_validation_check \
        "RVS gpup_single.conf" \
        'sudo /opt/rocm/bin/rvs -c /opt/rocm/share/rocm-validation-suite/conf/gpup_single.conf  # RVS lightweight smoke test (GPU Properties); MI300X_single.conf remains manual' \
        'grep -E "RVS version|RVS-GPUP-TC[0-9]+ +\| +GPUP +\| +"'

    # Footer
    local end_e
    end_e=$(date +%s)
    local total_elapsed=$((end_e - VALIDATION_PHASE_START))
    {
        echo "----------------------------------------------------------------"
        if (( VALIDATION_PASSED == VALIDATION_PLANNED )); then
            printf "  Overall: PASS (%d/%d checks passed, %ds total)\n" \
                "$VALIDATION_PASSED" "$VALIDATION_PLANNED" "$total_elapsed"
        else
            printf "  Overall: FAIL (%d/%d checks passed, %ds total)\n" \
                "$VALIDATION_PASSED" "$VALIDATION_PLANNED" "$total_elapsed"
        fi
        echo "----------------------------------------------------------------"
    } >> "$VALIDATION_FILE"

    echo ""
    info "Validation summary written to: $VALIDATION_FILE"
}

# ============================================================
# ---------- Failed-commands renderer ------------------------
# ============================================================
#
# Renders FAILED_COMMANDS_DETAIL as a multi-line block. Two flavours:
#
#   render_failed_commands_detail "color"  → for terminal/run.log (with ANSI)
#   render_failed_commands_detail "plain"  → for summary.txt        (no ANSI)
#
# Output looks like (plain):
#   STEP 16 | ROCm runtime install      | exit 100 | Refresh package lists ...
#   STEP 25 | RVS install               | exit 100 | Refresh apt cache so ...
#   STEP 35 | rocBLAS build             | exit 100 | Update the list of ...
#   STEP 37 | rocBLAS build             | exit   1 | (typically ~5 min; ...
#   STEP 40 | Post-install validation   | exit 127 | validation [2/4]: hipconfig --full
#   STEP 41 | Post-install validation   | exit 127 | validation [3/4]: rocblas-bench ...
#
# When FAILED_COMMANDS_DETAIL is empty, this is a no-op — caller decides
# whether to render a heading.
render_failed_commands_detail() {
    local flavour="${1:-plain}"
    local entry step phase rc desc line
    if (( ${#FAILED_COMMANDS_DETAIL[@]} == 0 )); then
        return 0
    fi
    for entry in "${FAILED_COMMANDS_DETAIL[@]}"; do
        IFS='|' read -r step phase rc desc <<<"$entry"
        # Pad phase to 26 chars and exit code to 3 chars for a tidy column layout.
        printf -v line "    %-7s | %-26s | exit %3s | %s" \
            "$step" "$phase" "$rc" "$desc"
        if [[ "$flavour" == "color" ]]; then
            printf "${RED}%s${RESET}\n" "$line"
        else
            printf '%s\n' "$line"
        fi
    done
}

# ============================================================
# ---------- Summary generation ------------------------------
# ============================================================
generate_summary() {
    local exit_code="${1:-0}"
    local end_time_utc end_epoch duration overall_status

    end_time_utc="$(date -u '+%Y-%m-%d %H:%M:%S UTC')"
    end_epoch="$(date +%s)"
    duration=$((end_epoch - START_EPOCH))

    overall_status="PASS"
    if (( exit_code != 0 )); then
        overall_status="FAIL"
    elif [[ -f "$PHASES_FILE" ]] && grep -q $'\tFAIL\t' "$PHASES_FILE"; then
        overall_status="FAIL"
    fi

    local phases_section=""
    if [[ -f "$PHASES_FILE" ]]; then
        while IFS=$'\t' read -r pname pstatus pdur pfails; do
            local pdur_fmt
            pdur_fmt=$(printf "%dm %02ds" $((pdur / 60)) $((pdur % 60)))
            if [[ "$pstatus" == "FAIL" ]]; then
                phases_section+=$(printf "  [%s]  %-32s %s  (%d failed cmd(s))\n" \
                    "$pstatus" "$pname" "$pdur_fmt" "$pfails")
            else
                phases_section+=$(printf "  [%s]  %-32s %s\n" \
                    "$pstatus" "$pname" "$pdur_fmt")
            fi
            phases_section+=$'\n'
        done < "$PHASES_FILE"
    else
        phases_section="  (no phase data recorded)"$'\n'
    fi

    local kernel_line="(see system_info_end.txt)"
    local os_line="${UBUNTU_VERSION}"
    if [[ -s "$SYSINFO_END_FILE" ]]; then
        local k
        k=$(awk '/^==+$/{getline cmd; if(cmd=="uname -a"){getline; print; exit}}' "$SYSINFO_END_FILE" 2>/dev/null)
        [[ -n "$k" ]] && kernel_line="$k"
    fi

    local checksum_line
    if [[ -n "$EXPECTED_AMDGPU_DEB_SHA256" ]]; then
        checksum_line="enabled (verified ${EXPECTED_AMDGPU_DEB_SHA256:0:12}…)"
    else
        checksum_line="not configured (set EXPECTED_AMDGPU_DEB_SHA256 in .rocm-install.conf to enable)"
    fi

    # Build the "Fails" block. Empty when nothing failed; otherwise a fully
    # framed section ready to splice in directly after Phases. The trailing
    # blank line matches the spacing convention used by the other sections in
    # summary.txt so the layout is identical whether or not anything failed.
    local fails_section=""
    if (( ${#FAILED_COMMANDS_DETAIL[@]} > 0 )); then
        fails_section=$(cat <<FAILS_HEAD
----------------------------------------------------------------
  Fails
----------------------------------------------------------------
$(render_failed_commands_detail "plain")
FAILS_HEAD
)
        # Two trailing newlines: first ends the last STEP line, second is the
        # blank-line separator before the next section header.
        fails_section+=$'\n\n'
    fi

    cat > "$SUMMARY_FILE" <<EOF
================================================================
  ROCm + RVS + rocBLAS Install — Run Summary
================================================================

  RESULT: ${overall_status}
  Exit code     : ${exit_code}
  Failed cmds   : ${TOTAL_FAILED_COMMANDS}

----------------------------------------------------------------
  Run Identification
----------------------------------------------------------------
  Script        : ${SCRIPT_NAME}
  Mode          : ${EXECUTION_MODE}
  Run directory : ${OUTPUT_DIR}
  Hostname      : ${REMOTE_HOSTNAME:-unknown}
  Remote IP     : ${REMOTE_IP:-unknown}
  User          : ${SSH_USER}
  Started       : ${START_TIME_UTC}
  Ended         : ${end_time_utc}
  Duration      : $(format_duration "$duration")

----------------------------------------------------------------
  System (post-install snapshot)
----------------------------------------------------------------
  OS (declared) : ${os_line}
  Kernel        : ${kernel_line}
  See full details in:  system_info_end.txt

----------------------------------------------------------------
  Targets (declared)
----------------------------------------------------------------
  ROCm version  : ${ROCM_VERSION}
  AMDGPU pkg    : ${AMDGPU_URL}
  Checksum      : ${checksum_line}

----------------------------------------------------------------
  Phases
----------------------------------------------------------------
${phases_section}
${fails_section}----------------------------------------------------------------
  Validation Results
----------------------------------------------------------------
  This run includes a "Post-install validation" phase that fails the run if:
    - rocminfo cannot enumerate a gfx GPU agent
    - hipconfig --full errors out
    - rocblas-bench (1024x1024 SGEMM) returns non-zero
    - RVS gpup_single.conf returns non-zero
  See validation.txt for a structured PASS/FAIL summary with excerpts.
  See run.log for full output and exit codes.

  Heavier RVS suites are NOT run by this script; to run them manually:
      sudo /opt/rocm/bin/rvs -c /opt/rocm/share/rocm-validation-suite/conf/MI300X_single.conf

----------------------------------------------------------------
  File Index
----------------------------------------------------------------
  run.log                   Full transcript of the script
  commands_executed.sh      Annotated record of every remote command
                            (do NOT run locally — these were SSH'd to the remote)
  system_info_start.txt     System info captured BEFORE installation
                            (only commands that work pre-install are run)
  system_info_end.txt       System info captured AFTER installation
                            (full set, including ROCm-only tooling)
  validation.txt            Structured pass/fail of validation checks
  rocblas-bench.txt         Full captured output of the rocblas-bench SGEMM
                            check (preserved as a regression baseline)
  env_variables.txt         Filtered remote environment variables
  ${SCRIPT_NAME}            Verbatim copy of this script as run
  journalctl.txt            journalctl -b 0/-1/-2 from the remote
  dmesg.txt                 Output of \`dmesg -T\` on the remote
  summary.txt               This file

  outputs/latest/           Fresh copy of this output dir (updated each run)

----------------------------------------------------------------
  Next Steps
----------------------------------------------------------------
  - Inspect summary.txt and validation.txt for results at a glance.
  - Inspect run.log for full transcript and any [exit: N] markers.
  - Review system_info_end.txt to confirm ROCm version, GPU detected,
    and kernel modules loaded.
  - Run the heavier RVS MI300X validation suite manually (see above).
  - To rebuild rocBLAS tests after a change (use the auto-detected arch):
      cd ~/rocBLAS && ./install.sh --clients-only -a \$(/opt/rocm/bin/rocminfo | awk '/^  Name:[[:space:]]+gfx/ {print \$2; exit}')

================================================================
  Generated ${end_time_utc} by ${SCRIPT_NAME}
================================================================
EOF

    echo ""
    info "Summary written to: $SUMMARY_FILE"
}

# ---------- Update outputs/latest as a COPY of this run ----------
update_latest_copy() {
    local latest_dir="${OUTPUT_BASE_DIR}/latest"
    if [[ ! -d "$OUTPUT_DIR" ]]; then
        return 0
    fi
    rm -rf "$latest_dir" 2>/dev/null || true
    if cp -r "$OUTPUT_DIR" "$latest_dir" 2>/dev/null; then
        info "Latest-run copy: $latest_dir"
    else
        warn "could not copy $OUTPUT_DIR to $latest_dir"
    fi
}

# ============================================================
# ---------- Local-mode completion notification --------------
# ============================================================
#
# Broadcasts a wall(1) message and updates /etc/motd with a summary
# of the run. Only meaningful in local mode — in remote mode the
# user is at their workstation, not on the target VM.
notify_local_completion() {
    local rc="${1:-0}"

    # Only notify for local-mode runs
    [[ "${EXECUTION_MODE:-}" != "local" ]] && return 0

    # Compute duration if main execution didn't get to it (e.g. early failure)
    local end_time end_epoch duration duration_str
    end_time="${END_TIME:-$(date '+%Y-%m-%d %H:%M:%S')}"
    end_epoch="${END_EPOCH:-$(date +%s)}"
    duration="${DURATION:-$((end_epoch - START_EPOCH))}"
    duration_str="${DURATION_STR:-$(format_duration "$duration")}"

    # Determine overall status
    local status
    if [[ "$rc" -eq 0 && "${TOTAL_FAILED_COMMANDS:-0}" -eq 0 ]]; then
        status="✓ SUCCESS"
    else
        status="✗ FAILED (${TOTAL_FAILED_COMMANDS:-?} errors, exit=$rc)"
    fi

    # Build the summary block once, reuse for both wall and motd
    local summary_block
    summary_block=$(cat <<EOF

========================================
  ROCm Install Script - $status
========================================
  Script:     $(basename "$0")
  Mode:       $EXECUTION_MODE
  Host:       $(hostname)
  Started:    $START_TIME
  Completed:  $end_time
  Duration:   $duration_str
  Failed:     ${TOTAL_FAILED_COMMANDS:-0} command(s)
  Results:    $OUTPUT_DIR
========================================
  $([ "${TOTAL_FAILED_COMMANDS:-0}" -eq 0 ] \
      && echo "Review: $OUTPUT_DIR/validation.txt" \
      || echo "Check:  $OUTPUT_DIR/run.log")
========================================
EOF
)

    # Broadcast to all logged-in TTYs (gives audible beep + on-screen message)
    echo "$summary_block" | wall 2>/dev/null || true

    # Persist to /etc/motd so it greets the user on next SSH login
    # (uses sudo only if not already root)
    if [[ $EUID -eq 0 ]]; then
        echo "$summary_block" > /etc/motd 2>/dev/null || true
    else
        echo "$summary_block" | sudo tee /etc/motd > /dev/null 2>&1 || true
    fi
}

# ---------- Exit trap ----------
ON_EXIT_DONE=0
REBOOTING_FOR_RESUME=0
on_exit() {
    local rc=$?

    # If do_reboot in local mode is taking us down for a planned reboot,
    # skip summary generation — the resumed run will write the final summary.
    if (( REBOOTING_FOR_RESUME == 1 )); then
        echo "  on_exit: deferring summary; will be written on the resumed run."
        return 0
    fi

    if (( ON_EXIT_DONE == 0 )); then
        ON_EXIT_DONE=1
        generate_summary "$rc" 2>/dev/null || true
        update_latest_copy 2>/dev/null || true
        notify_local_completion "$rc" 2>/dev/null || true   # <-- added
    fi

    # ssh-agent is only relevant for remote mode; harmless no-op otherwise.
    if [[ "${EXECUTION_MODE:-}" == "remote" ]]; then
        ssh-agent -k >/dev/null 2>&1 || true
    fi
}
trap on_exit EXIT

# ============================================================
# ---------- Main Execution ----------------------------------
# ============================================================

write_example_config_if_missing

printf "\n${BOLD}${CYAN}═══════════════════════════════════════════════════════════════════${RESET}\n"
printf "${BOLD}${CYAN} ROCm Runtime / Repository / RVS / rocBLAS Installation${RESET}\n"
printf "${BOLD}${CYAN}═══════════════════════════════════════════════════════════════════${RESET}\n"
printf "${DIM} Script        :${RESET} %s\n" "$SCRIPT_NAME"
printf "${DIM} Mode          :${RESET} ${BOLD}%s${RESET}\n" "$EXECUTION_MODE"
if [[ "$EXECUTION_MODE" == "local" ]]; then
    printf "${DIM} Resume stage  :${RESET} %s\n" "$RESUME_STAGE"
fi
printf "${DIM} Started       :${RESET} %s\n" "$START_TIME"
printf "${DIM} Output Dir    :${RESET} %s\n" "$OUTPUT_DIR"
printf "${DIM} Run log       :${RESET} %s\n" "$RUN_LOG"
printf "${DIM} Commands file :${RESET} %s\n" "$COMMANDS_FILE"
if [[ -f "$CONFIG_FILE" ]]; then
    printf "${DIM} Config file   :${RESET} %s ${GREEN}(loaded)${RESET}\n" "$CONFIG_FILE"
else
    printf "${DIM} Config file   :${RESET} %s ${DIM}(not present — using defaults)${RESET}\n" "$CONFIG_FILE"
fi
printf "${BOLD}${CYAN}═══════════════════════════════════════════════════════════════════${RESET}\n"

# Tell the user how long the script typically takes so they don't bail in the
# middle thinking it's stuck. Bulk of the time is amdgpu-install (~5 min) +
# rocm-libs apt-get install (5 GB download, ~1 min on a fast link) + rocBLAS
# clients build (~5 min) + 2 reboots (~30s each).
printf "\n${BOLD}${YELLOW}Note:${RESET} The estimated duration for this script is ${BOLD}12 to 15 minutes${RESET}.\n"

gather_connection_details
setup_ssh_agent
verify_ssh_connectivity
get_remote_hostname

write_commands_header

detect_remote_os

section_header "Connection Details (Start)"
display_connection_details

# On a fresh run, install baseline tools (numactl, pciutils, lsb-release) so
# the "start" snapshot is reliable. On a --resume run we already passed this
# step in the original invocation; baseline is already installed and the
# start snapshot has already been written, so skip both.
if (( CLI_RESUME == 0 )); then
    ensure_baseline_packages
    # ----- Capture system info BEFORE installation -----
    collect_system_info "$SYSINFO_START_FILE" "start"
else
    echo ""
    info "Resume run: skipping baseline package install + start-snapshot"
    info "(both were performed in the original invocation; existing files preserved)."
fi

# ----- Run the install phases -----
section_header "Install ROCm Software Stack"
if [[ "$EXECUTION_MODE" == "local" ]]; then
    info "Resume stage: ${BOLD}${RESUME_STAGE}${RESET}"
fi

run_phase "ROCm runtime install"          install_rocm_runtime
run_phase "ROCm environment config"       configure_rocm_environment
run_phase "RVS install"                   install_rocm_validation_suite
run_phase "rocBLAS build"                 compile_rocm_benchmark_code
run_phase "Post-install validation"       validate_installation

# ----- Capture system info AFTER installation -----
collect_system_info "$SYSINFO_END_FILE" "end"

# ----- Capture remote env vars, journalctl, dmesg -----
collect_env_variables
collect_journalctl
collect_dmesg

# ----- End banner -----
section_header "Connection Details (End)"
display_connection_details

section_header "Done"
if [[ "$EXECUTION_MODE" == "local" ]]; then
    success "All ROCm installation steps completed locally on $REMOTE_HOSTNAME."
else
    success "All ROCm installation steps completed for $REMOTE_HOST."
fi
echo ""
printf "${BOLD}Output Directory${RESET}  : %s\n" "$OUTPUT_DIR"
echo "  run.log                : $RUN_LOG"
echo "  commands_executed.sh   : $COMMANDS_FILE"
echo "  system_info_start.txt  : $SYSINFO_START_FILE"
echo "  system_info_end.txt    : $SYSINFO_END_FILE"
echo "  validation.txt         : $VALIDATION_FILE"
echo "  rocblas-bench.txt      : $ROCBLAS_BENCH_FILE"
echo "  env_variables.txt      : $ENV_FILE"
echo "  journalctl.txt         : $JOURNAL_FILE"
echo "  dmesg.txt              : $DMESG_FILE"
echo "  script copy            : $SCRIPT_COPY"
echo "  summary.txt            : $SUMMARY_FILE  (written at exit)"
echo ""
printf "${BOLD}Latest-run copy${RESET}   : %s  (refreshed at exit)\n" "${OUTPUT_BASE_DIR}/latest"

END_TIME=$(date '+%Y-%m-%d %H:%M:%S')
END_EPOCH=$(date +%s)
DURATION=$((END_EPOCH - START_EPOCH))
DURATION_STR=$(format_duration "$DURATION")

echo ""
printf "${BOLD}Run Timing:${RESET}\n"
printf "    Start             : %s\n"   "$START_TIME"
printf "    Completed         : %s\n"   "$END_TIME"
printf "    Duration          : %s\n"   "$DURATION_STR"
if (( TOTAL_FAILED_COMMANDS == 0 )); then
    printf "    Failed cmds total : ${GREEN}%d${RESET}\n" "$TOTAL_FAILED_COMMANDS"
else
    printf "    Failed cmds total : ${RED}%d${RESET}\n"   "$TOTAL_FAILED_COMMANDS"
    # Per-failure breakdown — same content that gets embedded into summary.txt.
    if (( ${#FAILED_COMMANDS_DETAIL[@]} > 0 )); then
        echo ""
        printf "${BOLD}Fails:${RESET}\n"
        render_failed_commands_detail "color"
    fi
fi

# In local mode the user is sitting on the AMD Developer Cloud Ubuntu VM,
# but the outputs/ tree is on that VM and they almost always want to pull
# it back to a workstation for inspection / archival. Print a ready-to-paste
# scp command. We use the cached IP if we have it, otherwise a placeholder.
if [[ "$EXECUTION_MODE" == "local" ]]; then
    # Best-effort discovery of the VM's primary outbound IP for the hint.
    _local_ip=$(hostname -I 2>/dev/null | awk '{print $1}')
    [[ -z "$_local_ip" ]] && _local_ip="<vm-ip>"
    echo ""
    printf "${BOLD}To copy outputs to a workstation${RESET}, from the target directory on\n"
    printf "the workstation, run:\n\n"
    printf "  ${CYAN}scp -r -i %s root@%s:%s .${RESET}\n" \
        "${SSH_KEY:-/path/to/ssh-key}" "$_local_ip" "$OUTPUT_DIR"
    echo ""
    printf "  (Windows Git-Bash example:\n"
    printf "  ${DIM}scp -r -i /c/Users/<you>/.ssh/<key> root@%s:%s .${RESET})\n" \
        "$_local_ip" "$OUTPUT_DIR"
    unset _local_ip
fi

# Local-mode only: tear down the systemd resume service now that the install
# has run end-to-end. Done BEFORE the EXIT trap fires generate_summary so
# the summary doesn't claim the service is still installed.
if [[ "$EXECUTION_MODE" == "local" ]]; then
    section_header "Cleanup: remove systemd resume service"
    uninstall_systemd_resume_service
fi

# Summary + outputs/latest copy are generated by the EXIT trap (on_exit).
exit 0
