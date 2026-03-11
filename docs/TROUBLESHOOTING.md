# Troubleshooting Guide

This guide helps resolve common issues with the Bare Metal Health Monitor.

## Installation Issues

### Dependencies Not Installing

#### Problem: Package installation fails
```
[ERROR] Failed to install dependencies
E: Unable to locate package sysstat
```

**Solution:**
```bash
# Update package cache first
sudo apt update

# Try manual installation
sudo apt install sysstat bc util-linux procps iproute2 ethtool smartmontools

# For older Ubuntu versions, some packages might have different names
sudo apt install sysstat bc util-linux procps iproute2 ethtool smartmontools
```

#### Problem: Permission denied during installation
```
[ERROR] This script requires root privileges or sudo to install packages
```

**Solution:**
```bash
# Run with sudo
sudo ./install/install-deps.sh --install

# Or run the main script with sudo
sudo ./health-check.sh
```

#### Problem: Unsupported OS error
```
[ERROR] Unsupported OS: centos
```

**Solution:**
This tool is designed for Ubuntu/Debian systems only. For other distributions:
- Use native package managers (yum, dnf, pacman)
- Manually install equivalent packages
- Adapt the installation script for your distribution

## Runtime Issues

### Script Execution Errors

#### Problem: Permission denied
```
bash: ./health-check.sh: Permission denied
```

**Solution:**
```bash
chmod +x health-check.sh
chmod +x install/install-deps.sh
```

#### Problem: "bc: command not found"
```
/home/manage/health-check/lib/cpu.sh: line 45: bc: command not found
```

**Solution:**
```bash
# Install bc calculator
sudo apt install bc

# Or run dependency installer
./install/install-deps.sh --install
```

#### Problem: Cannot read /proc files
```
[DEBUG] /proc/meminfo not readable, skipping memory check
```

**Solution:**
```bash
# Check if /proc is mounted
mount | grep proc

# If not mounted (unlikely), mount it
sudo mount -t proc proc /proc

# Check permissions
ls -la /proc/meminfo

# Run with elevated privileges if needed
sudo ./health-check.sh
```

### Monitoring Issues

#### Problem: No issues reported when problems exist
```
$ ./health-check.sh
[INFO] All health checks passed
```

**Solution:**
1. Run with verbose mode to see what's being checked:
```bash
./health-check.sh -v
```

2. Check if thresholds are too high:
```bash
# Lower thresholds temporarily
CPU_WARNING_THRESHOLD=30 ./health-check.sh -v
```

3. Check individual component status:
```bash
# Check current CPU usage
vmstat 1 2

# Check memory usage
free -h

# Check disk usage
df -h
```

#### Problem: Too many false positives
```
[WARNING] CPU: Utilization is 61% (threshold: 60%)
[WARNING] Memory: Usage is 61% (threshold: 60%)
```

**Solution:**
1. Adjust thresholds in `config/thresholds.conf`:
```bash
CPU_WARNING_THRESHOLD=70
MEMORY_WARNING_THRESHOLD=70
```

2. Or use environment variables:
```bash
CPU_WARNING_THRESHOLD=70 MEMORY_WARNING_THRESHOLD=70 ./health-check.sh
```

3. Check baseline performance:
```bash
# Monitor for a few minutes to see normal values
./health-check.sh -v 2>&1 | grep -E "(CPU|Memory).*%"
```

## Hardware-Specific Issues

### Storage Monitoring

#### Problem: SMART errors not detected
```
[DEBUG] smartctl not available, skipping SMART check
```

**Solution:**
```bash
# Install smartmontools
sudo apt install smartmontools

# Check if drives support SMART
sudo smartctl -i /dev/sda

# Enable SMART if disabled
sudo smartctl -s on /dev/sda
```

#### Problem: High disk latency false positives
```
[WARNING] Storage: High average disk latency for sda: 120ms
```

**Solution:**
1. Check if you're using HDDs (higher latency is normal):
```bash
# Check drive type
lsblk -d -o NAME,ROTA
# ROTA=1 means traditional HDD, ROTA=0 means SSD
```

2. Adjust thresholds for HDD systems:
```bash
# In config/thresholds.conf
DISK_LATENCY_WARNING_MS=100
DISK_LATENCY_CRITICAL_MS=200
```

#### Problem: Filesystem checks fail
```
[DEBUG] Cannot read log file: /var/log/syslog
```

**Solution:**
```bash
# Check if syslog exists and is readable
ls -la /var/log/syslog

# For systems using journald only
sudo mkdir -p /var/log
sudo journalctl > /tmp/syslog.tmp
```

### Network Monitoring

#### Problem: Network interface errors
```
[WARNING] Network: Interface eth0 is DOWN
```

**Solution:**
1. Check actual interface status:
```bash
ip link show
ip addr show
```

2. Exclude interfaces you don't want to monitor:
```bash
# In config/health-check.conf
NETWORK_INTERFACES_TO_CHECK="eth1 eth2"
```

3. Bring up interface if needed:
```bash
sudo ip link set eth0 up
```

#### Problem: CRC errors detected
```
[WARNING] Network: CRC errors detected on eth0: 50
```

**Solution:**
1. Check cable connections
2. Test with different cable
3. Check interface statistics:
```bash
ethtool -S eth0 | grep -i error
```

### Memory Monitoring

#### Problem: OOM killer false positives
```
[WARNING] Memory: 1 OOM killer events in last 24 hours
```

**Solution:**
1. Check if OOM event was legitimate:
```bash
# Check recent OOM events
journalctl --since "24 hours ago" | grep -i "out of memory"

# Check dmesg for OOM details
dmesg | grep -i "out of memory"
```

2. If false positive, adjust time window:
```bash
# In config/health-check.conf
OOM_CHECK_HOURS=1  # Only check last hour instead of 24
```

### CPU Monitoring

#### Problem: High interrupt rate warnings
```
[WARNING] CPU: Elevated interrupt rate: 8000/sec
```

**Solution:**
1. Check interrupt sources:
```bash
watch -n 1 'cat /proc/interrupts | head -20'
```

2. Look for problematic devices:
```bash
# Check for high interrupt devices
cat /proc/interrupts | awk '{print $1, $(NF-1), $NF}' | sort -rn -k2
```

3. Adjust thresholds if normal for your hardware:
```bash
# Modify cpu.sh or add to config
# Increase acceptable interrupt rate
```

## Performance Issues

### Script Taking Too Long

#### Problem: Health check times out
```
[ERROR] Health check timed out after 300 seconds
```

**Solution:**
1. Increase timeout in `config/health-check.conf`:
```bash
HEALTH_CHECK_TIMEOUT=600  # 10 minutes
```

2. Skip expensive checks temporarily:
```bash
# Comment out specific checks in health-check.sh
# source "${LIB_DIR}/storage.sh"  # Skip storage checks
```

3. Run components individually to identify slow ones:
```bash
time source lib/cpu.sh
time source lib/memory.sh
time source lib/storage.sh
```

#### Problem: High system load during check
```
Load average spikes to 3.0 during health check
```

**Solution:**
1. Reduce disk latency check samples:
```bash
# In config/health-check.conf
DISK_LATENCY_SAMPLES=2  # Reduce from default 5
```

2. Add nice priority:
```bash
nice -n 10 ./health-check.sh
```

3. Schedule during low-activity periods

## Configuration Issues

### Environment Variables Not Working

#### Problem: Custom thresholds ignored
```bash
CPU_WARNING_THRESHOLD=80 ./health-check.sh
# Still uses 60% threshold
```

**Solution:**
1. Check variable export:
```bash
export CPU_WARNING_THRESHOLD=80
./health-check.sh
```

2. Verify configuration loading:
```bash
./health-check.sh -d 2>&1 | grep -i threshold
```

### JSON Output Issues

#### Problem: Malformed JSON output
```bash
./health-check.sh -j
# Outputs mixed text and JSON
```

**Solution:**
1. Ensure only JSON is output to stdout:
```bash
./health-check.sh -j 2>/dev/null | jq .
```

2. Check for debug output in JSON mode:
```bash
# Disable debug/verbose when using JSON
./health-check.sh -j  # Don't use -v or -d with -j
```

## System-Specific Issues

### Virtual Machines

#### Problem: False thermal throttling alerts
```
[WARNING] CPU: cpu0 has been thermally throttled 5 times
```

**Solution:**
VMs may report false thermal events. Consider:
1. Adding VM detection to skip thermal checks
2. Using different thresholds for VMs
3. Running only on bare metal as designed

### Container Environments

#### Problem: Limited /proc access in containers
```
[DEBUG] /proc/vmstat not readable, skipping memory check
```

**Solution:**
1. Run with privileged mode:
```bash
docker run --privileged ...
```

2. Mount specific /proc entries:
```bash
docker run -v /proc/vmstat:/proc/vmstat:ro ...
```

Note: This tool is designed for bare metal servers, container support is limited.

## Debugging Steps

### General Debugging Process

1. **Enable Debug Mode**:
```bash
./health-check.sh -d
```

2. **Check Individual Components**:
```bash
# Test each module individually
bash -x lib/cpu.sh
bash -x lib/memory.sh
```

3. **Verify Prerequisites**:
```bash
./install/install-deps.sh --check -v
```

4. **Check System State**:
```bash
# Verify system is functioning normally
uptime
free -h
df -h
iostat -x 1 2
```

### Log Analysis

#### Enable Detailed Logging
```bash
# Redirect all output to log file
./health-check.sh -d > /tmp/health-check.log 2>&1

# Analyze the log
grep -E "(ERROR|WARNING|CRITICAL)" /tmp/health-check.log
```

#### Common Log Patterns
```bash
# Permission issues
grep "Permission denied" /tmp/health-check.log

# Missing tools
grep "command not found" /tmp/health-check.log

# Threshold issues
grep "threshold" /tmp/health-check.log
```

## Getting Help

### Information to Collect

When reporting issues, include:

1. **System Information**:
```bash
uname -a
lsb_release -a
free -h
df -h
```

2. **Health Check Output**:
```bash
./health-check.sh -d > debug-output.log 2>&1
```

3. **Dependency Status**:
```bash
./install/install-deps.sh --check -v
```

4. **Configuration**:
```bash
cat config/thresholds.conf
cat config/health-check.conf
```

### Common Solutions Summary

| Problem | Quick Fix |
|---------|-----------|
| Permission denied | `chmod +x health-check.sh` |
| Missing bc | `sudo apt install bc` |
| False positives | Increase thresholds in config |
| No output | Run with `-v` flag |
| Timeout | Increase `HEALTH_CHECK_TIMEOUT` |
| JSON issues | Don't mix `-j` with `-v` |
| High load | Use `nice` or reduce samples |