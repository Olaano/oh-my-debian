# Hardware Support

Oh My Debian (OMD) targets older, modest hardware. The project prioritizes
reliability and responsiveness over visual effects.

## Baseline Requirements

| Component | Minimum | Recommended | Notes |
|---|---|---|---|
| Distribution | Debian 13 (Trixie) | Debian 13 (Trixie) | amd64 architecture |
| RAM | 2 GB | 4 GB (up to 8 GB supported) | Optimized for 4 GB |
| CPU | Older Intel / AMD | Dual-core or better | 64-bit required |
| GPU | Integrated Intel / AMD | Integrated Intel / AMD | Older generations supported |
| Firmware | Legacy BIOS | UEFI | Both supported |
| Storage | HDD | SATA SSD | No NVMe requirement |
| Display | X11 | X11 with i3 | Initial stack |

## Capability Matrix

The matrix below describes intended behavior. The complete runtime capability
detection and adaptive behavior are planned; do not interpret this table as a
claim that these checks are already implemented. The current development
reference machine is an older Intel laptop with 4 GB RAM.

| Capability | Detection | Behavior |
|---|---|---|
| Compositor | GPU generation, driver | Planned: disable or minimize effects on very old GPUs |
| Hardware acceleration | Driver presence | Planned: use a safe fallback when acceleration is unavailable |
| UEFI / BIOS | `/sys/firmware/efi` | Planned: informational only; no boot modifications |
| RAM | `/proc/meminfo` | Planned: inform resource and swap/ZRAM recommendations |
| Display manager | Service detection | Required: preserve the existing display manager; full detection is pending |

## Explicit Non-Goals

- Modern hardware with discrete GPUs requiring proprietary drivers.
- Wayland (initial release targets X11 only).
- ARM, RISC-V, or other non-amd64 architectures.
- Systems with less than 2 GB of RAM.

## Reporting Hardware Issues

When reporting compatibility issues, **do not** include serial numbers,
usernames, MAC addresses, or hostnames. A sanitized diagnostics report
generator is planned and is not yet available.
