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

OMD detects capabilities at runtime and adapts. Not every feature is enabled
on every system.

| Capability | Detection | Behavior |
|---|---|---|
| Compositor | GPU generation, driver | Disabled or minimally configured on very old GPUs |
| Hardware acceleration | Driver presence | Falls back to software rendering |
| UEFI / BIOS | `/sys/firmware/efi` | Informational only; no boot modifications |
| RAM | `/proc/meminfo` | Adjusts swap/ZRAM recommendations |
| Display manager | Service detection | Preserves existing display manager |

## Explicit Non-Goals

- Modern hardware with discrete GPUs requiring proprietary drivers.
- Wayland (initial release targets X11 only).
- ARM, RISC-V, or other non-amd64 architectures.
- Systems with less than 2 GB of RAM.

## Reporting Hardware Issues

When reporting compatibility issues, **do not** include serial numbers,
usernames, MAC addresses, or hostnames. Use the diagnostics tool (planned) to
generate a sanitized report.
