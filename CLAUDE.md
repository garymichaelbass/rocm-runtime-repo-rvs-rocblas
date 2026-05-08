# CLAUDE.md

This file provides guidance to Claude Code (claude.ai/code) when working with code in this repository.

## What This Is

A single-file Bash installer script (`rocm-runtime-repo-rvs-rocblas_20260505_0614_CloseToFinalUpdates.sh`) that automates full ROCm stack setup on Ubuntu 22.04/24.04 targeting AMD MI-series GPUs (primarily MI300X / gfx942). It installs the ROCm runtime, configures the apt repository, installs the ROCm Validation Suite (RVS), compiles rocBLAS benchmarks from source, and runs end-to-end validation.

**GitHub:** https://github.com/garymichaelbass/rocm-runtime-repo-rvs-rocblas

## Running the Script

```bash
# Interactive (prompts for local vs. remote mode)
bash rocm-runtime-repo-rvs-rocblas_20260505_0614_CloseToFinalUpdates.sh

# Skip the mode prompt
bash rocm-runtime-repo-rvs-rocblas_20260505_0614_CloseToFinalUpdates.sh --mode=local
bash rocm-runtime-repo-rvs-rocblas_20260505_0614_CloseToFinalUpdates.sh --mode=remote

# Remove the systemd resume service without running anything (local mode cleanup)
bash rocm-runtime-repo-rvs-rocblas_20260505_0614_CloseToFinalUpdates.sh --cleanup-resume-service

# Override variables inline
ROCM_VERSION=7.2.1 bash rocm-runtime-repo-rvs-rocblas_20260505_0614_CloseToFinalUpdates.sh --mode=local
ROCBLAS_BUILD_TIMEOUT=1h bash rocm-runtime-repo-rvs-rocblas_20260505_0614_CloseToFinalUpdates.sh --mode=remote
```

## Configuration

Copy `.rocm-install.conf.example` to `.rocm-install.conf` (gitignored) and edit. Configuration precedence (highest wins):

1. Environment variables on the command line
2. `.rocm-install.conf`
3. Hard-coded defaults in the script

Key variables: `SSH_USER`, `SSH_KEY`, `REMOTE_IP`, `ROCM_VERSION` (`"latest"` or `"7.2.1"`), `AMDGPU_DEB_VERSION` (`"auto"` or pinned), `ROCBLAS_BUILD_TIMEOUT` (default `45m`), `EXPECTED_AMDGPU_DEB_SHA256` (optional).

## Execution Modes

**Remote mode** — runs on your workstation (Windows/Git-Bash), drives the Ubuntu VM via SSH. Handles both reboots by polling for the VM to come back online. Requires SSH key loaded in `ssh-agent` (`ssh-add ~/.ssh/your-key`).

**Local mode** — runs directly on the Ubuntu VM. Survives the two required reboots by installing a one-shot systemd service (`rocm-install-resume.service`) that re-launches the script with `--resume` after each boot. State persisted to `/var/lib/rocm-install-state/resume.env`. The service self-removes on completion.

## Installation Stages

| Stage | What happens |
|-------|-------------|
| STEP 1 | Install ROCm runtime + amdgpu-dkms; two reboots |
| STEP 2 | Add render/video groups; pin ROCm apt repo; persist PATH/LD_LIBRARY_PATH |
| STEP 3 | Install RVS and its dependencies |
| STEP 4 | Clone rocBLAS, auto-detect GPU arch via `rocminfo`, build rocblas-bench (wall-clock capped) |
| STEP 5 | Validate: `rocminfo`, `hipconfig`, `rocblas-bench` SGEMM, RVS `gpup_single.conf` |

Each stage writes a marker file; re-runs skip completed stages. Override with `SKIP_COMPLETED=false`.

## Output Structure

Each run writes to `outputs/<YYYYMMDD_HHMMSS>/` (also copied to `outputs/latest/`):

- `run.log` — full transcript
- `commands_executed.sh` — every command run on the target host, annotated
- `validation.txt` — structured pass/fail for STEP 5 checks
- `rocblas-bench.txt` — raw SGEMM output (regression baseline)
- `summary.txt` — mode, version, duration, overall PASS/FAIL
- `system_info_start.txt` / `system_info_end.txt` — before/after system snapshots
- `journalctl.txt` / `dmesg.txt` — kernel diagnostics

## Key Implementation Details

- All apt operations use `apt-get` with `DEBIAN_FRONTEND=noninteractive`
- GPU architecture (e.g., `gfx942`) is auto-detected at runtime via `rocminfo` — never hardcoded
- Ubuntu codename (`noble`/`jammy`) is auto-detected via `lsb_release -cs` to construct correct repo URLs
- GPG keys added via `gpg --dearmor` (modern pattern; avoids deprecated `apt-key`)
- Kitware cmake replaces the outdated system cmake for rocBLAS compilation
- ANSI color output; disable with `--no-color` for CI

## AMD Developer Cloud Setup

See `amd-developer-cloud-setup.md` for step-by-step: account creation, SSH key generation, droplet provisioning (MI300X, Ubuntu 24.04, ROCm image), and teardown. Always destroy (not just power off) the droplet when done to stop billing.
