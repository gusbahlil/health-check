# Bare Metal Health Monitor

A comprehensive health monitoring system designed specifically for Ubuntu bare metal servers. This tool focuses on problem detection rather than status reporting - it only shows unhealthy conditions that require attention.

## Features

- **Silent Success**: Only reports problems, not normal operation
- **One-Click Execution**: Single command to check entire system health  
- **Auto-Installation**: Automatically installs missing monitoring tools
- **Problem-Focused**: Only surfaces actionable issues
- **Configurable Thresholds**: Customizable warning and critical levels
- **Multiple Output Modes**: Regular text and JSON output support

## Quick Start

```bash
# Run basic health check (silent if all is well)
./health-check.sh

# Run with verbose output to see what's being checked
./health-check.sh -v

# Get help
./health-check.sh -h
```

## Installation

1. Clone or download this repository
2. Make the script executable: `chmod +x health-check.sh`
3. Run the health check - dependencies will be installed automatically

The system will automatically install required packages:
- `sysstat` (iostat, sar, vmstat)
- `bc` (calculator for threshold comparisons)
- `util-linux` (lsblk, findmnt)
- `procps` (ps, top, free)
- `iproute2` (ip, ss)
- `ethtool` (network interface stats)
- `smartmontools` (disk health checking)

## What It Monitors

### CPU Health
- Load average (per CPU core)
- Overall CPU utilization
- Per-core CPU usage
- I/O wait percentage
- Interrupt rate
- CPU thermal throttling

### Memory Health
- Memory usage percentage
- Swap usage
- Out-of-Memory (OOM) killer activity
- Memory pressure indicators
- Major page fault rates

### Storage Health
- Disk space utilization (bytes and inodes)
- Disk latency (await times)
- IOPS monitoring
- Disk hardware errors
- Filesystem read/write errors
- SMART health status
- I/O wait correlation with disk latency

### System Health
- System uptime (detects unexpected reboots)
- Kernel panic/oops messages
- Critical system log entries
- Failed systemd services
- Host network reachability
- System resource limits

### Network Health
- Network interface status
- Packet drop rates
- Network error rates (CRC, frame, carrier errors)
- Connection limits and socket usage
- Network connectivity tests

## Default Thresholds

| Metric | Warning | Critical |
|--------|---------|----------|
| CPU Usage | 60% | 75% |
| Memory Usage | 60% | 75% |
| Disk Usage | 60% | 75% |
| Swap Usage | 60% | 75% |
| I/O Wait | 20% | 40% |
| Disk Latency | 50ms | 100ms |

## Configuration

### Threshold Configuration
Edit `config/thresholds.conf` to customize warning and critical levels:

```bash
# CPU thresholds
CPU_WARNING_THRESHOLD=60
CPU_CRITICAL_THRESHOLD=75

# Memory thresholds  
MEMORY_WARNING_THRESHOLD=60
MEMORY_CRITICAL_THRESHOLD=75

# Storage thresholds
DISK_WARNING_THRESHOLD=60
DISK_CRITICAL_THRESHOLD=75
```

### General Configuration
Edit `config/health-check.conf` for general settings:

```bash
# Check timeout
HEALTH_CHECK_TIMEOUT=300

# Log patterns to monitor
SYSLOG_PATTERN="(error|critical|alert|emerg|fail|panic|fatal)"

# Filesystems to exclude from monitoring
EXCLUDE_FILESYSTEMS="tmpfs devtmpfs sysfs proc"
```

### Environment Variables
You can override any configuration value with environment variables:

```bash
# Override thresholds for a single run
CPU_WARNING_THRESHOLD=80 ./health-check.sh

# Set custom network interfaces to check
NETWORK_INTERFACES_TO_CHECK="eth0 eth1" ./health-check.sh -v
```

## Command Line Options

```
-v, --verbose       Enable verbose output (shows what's being checked)
-d, --debug         Enable debug output (maximum detail)
-c, --check         Check configuration only (validate settings)
-j, --json          Output results in JSON format
-h, --help          Show help message
```

## Output Examples

### Normal Operation (Silent)
```bash
$ ./health-check.sh
$ echo $?
0
```

### Problems Detected
```bash
$ ./health-check.sh
[WARNING] CPU: I/O wait is 25% (threshold: 20%)
  → Recommendation: Monitor closely
[CRITICAL] Memory: Usage is 80% (threshold: 75%)
  → Recommendation: Immediate attention required
$ echo $?
1
```

### JSON Output
```bash
$ ./health-check.sh -j
{
  "issues": [
    {
      "severity": "WARNING",
      "component": "Storage",
      "message": "Disk usage for / is 65% (threshold: 60%)",
      "recommendation": "Monitor closely",
      "timestamp": "2024-01-15T10:30:00Z"
    }
  ]
}
```

## Exit Codes

- `0`: All health checks passed
- `1`: Issues detected (warnings or critical)

## Automation Integration

### Cron Job
```bash
# Check every 5 minutes, only get notified of problems
*/5 * * * * /path/to/health-check.sh || mail -s "Server Health Alert" admin@company.com < /dev/null
```

### Systemd Service
```bash
# Add to systemd for regular monitoring
sudo systemctl enable --now health-monitor.timer
```

### Monitoring Integration  
```bash
# JSON output works well with monitoring systems
./health-check.sh -j | jq '.issues[] | select(.severity == "CRITICAL")'
```

## Troubleshooting

### Missing Dependencies
```bash
# Check what's missing
./install/install-deps.sh --check

# Install missing packages  
./install/install-deps.sh --install
```

### Permission Issues
```bash
# Some checks require specific permissions
sudo ./health-check.sh
```

### High Resource Usage
The health check is designed to be lightweight but some operations (like disk I/O testing) may briefly impact performance. Use the timeout setting to limit execution time.

## Contributing

This tool is designed for Ubuntu bare metal servers. When extending:

1. Follow the "problem-only" philosophy
2. Use configurable thresholds
3. Provide actionable recommendations
4. Test on bare metal (not VMs)
5. Maintain compatibility with Ubuntu 20.04+

## License

This project is provided as-is for system monitoring purposes.