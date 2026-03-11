# Bare Metal Health Monitor - Project Overview

## Purpose
A comprehensive health monitoring system designed specifically for Ubuntu bare metal servers. The tool focuses on problem detection rather than status reporting - it only shows unhealthy conditions that require attention.

## Key Features
- **Silent Success**: Only reports problems, not normal operation
- **One-Click Execution**: Single command to check entire system health
- **Auto-Installation**: Automatically installs missing monitoring tools
- **Problem-Focused**: Only surfaces actionable issues
- **Configurable Thresholds**: Customizable warning and critical levels
- **Multiple Output Modes**: Regular text and JSON output support

## Tech Stack
- **Language**: Bash shell scripting
- **Target OS**: Ubuntu/Debian Linux systems
- **Dependencies**: Standard Linux system monitoring tools (sysstat, bc, util-linux, procps, iproute2, ethtool, smartmontools)
- **Architecture**: Modular design with separate monitoring modules

## What It Monitors
1. **CPU Health**: Load average, utilization, per-core usage, I/O wait, interrupt rate, thermal throttling
2. **Memory Health**: Usage percentage, swap usage, OOM killer activity, memory pressure, page fault rates
3. **Storage Health**: Disk space, latency, IOPS, hardware errors, filesystem errors, SMART status
4. **System Health**: Uptime, kernel messages, systemd services, network reachability, resource limits
5. **Network Health**: Interface status, packet drops, error rates, connection limits, connectivity tests

## Project Structure
```
health-check/
├── health-check.sh        # Main entry point script
├── lib/                   # Core monitoring modules
│   ├── utils.sh          # Shared utilities and logging functions
│   ├── cpu.sh            # CPU monitoring functions
│   ├── memory.sh         # Memory monitoring functions
│   ├── storage.sh        # Storage monitoring functions
│   ├── system.sh         # System monitoring functions
│   └── network.sh        # Network monitoring functions
├── config/               # Configuration files
│   ├── health-check.conf # General configuration
│   └── thresholds.conf   # Warning/critical thresholds
├── install/              # Installation scripts
│   └── install-deps.sh   # Dependency management
└── docs/                 # Documentation
    ├── README.md
    ├── TROUBLESHOOTING.md
    └── THRESHOLDS.md
```

## Version
Current version: 1.0.0