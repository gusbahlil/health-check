# System Commands Reference

## Linux System Commands

### File Operations
```bash
ls -la                   # List all files with details
find . -name "pattern"   # Find files by name pattern
grep -r "pattern" dir/   # Search for pattern in files
cat filename            # Display file contents
head -n 20 filename     # Show first 20 lines
tail -f filename        # Follow file changes
chmod +x filename       # Make file executable
```

### Process Management
```bash
ps aux                  # List all processes
top                     # Show running processes
htop                    # Interactive process viewer (if available)
kill PID               # Terminate process
killall processname    # Kill all processes by name
jobs                   # Show background jobs
```

### System Information
```bash
uname -a               # System information
lsb_release -a         # OS version info
df -h                  # Disk space usage
free -h                # Memory usage
lscpu                  # CPU information
lsblk                  # Block devices
ip addr                # Network interfaces
```

### Package Management (Ubuntu/Debian)
```bash
apt-get update         # Update package lists
apt-get install pkg    # Install package
dpkg -l               # List installed packages
which command         # Find command location
command -v cmd        # Check if command exists
```

### Monitoring Commands
```bash
vmstat 1 5            # Virtual memory statistics
iostat 1 5            # I/O statistics
sar -u 1 5            # CPU usage statistics
ss -tuln              # Network connections
netstat -tuln         # Network connections (legacy)
dmesg | tail          # Kernel messages
journalctl -f         # Follow systemd logs
```

### Network Commands
```bash
ping hostname         # Test connectivity
traceroute hostname   # Trace network path
nslookup hostname     # DNS lookup
dig hostname          # DNS query
ip route show         # Routing table
ethtool eth0          # Ethernet interface info
```

### Git Commands (if using version control)
```bash
git status            # Repository status
git add filename      # Stage file
git add .             # Stage all changes
git commit -m "msg"   # Commit changes
git push              # Push to remote
git pull              # Pull from remote
git log --oneline     # View commit history
git diff              # Show changes
```

### Text Processing
```bash
awk '{print $1}'      # Print first column
sed 's/old/new/g'     # Replace text
sort filename         # Sort lines
uniq                  # Remove duplicates
wc -l filename        # Count lines
cut -d: -f1           # Cut by delimiter
```

### Archive Operations
```bash
tar -czf archive.tar.gz dir/  # Create compressed archive
tar -xzf archive.tar.gz       # Extract archive
zip -r archive.zip dir/       # Create ZIP archive
unzip archive.zip             # Extract ZIP archive
```

## Health Monitor Specific Commands

### System Health Checks
```bash
# CPU monitoring
cat /proc/loadavg     # Load averages
cat /proc/cpuinfo     # CPU information
vmstat                # Virtual memory stats

# Memory monitoring  
cat /proc/meminfo     # Memory information
free -h               # Human readable memory
swapon --show         # Swap information

# Storage monitoring
lsblk                 # Block devices
findmnt               # Mounted filesystems
smartctl -a /dev/sda  # SMART disk info

# Network monitoring
ip link show          # Network interfaces
ss -s                 # Socket statistics
cat /proc/net/dev     # Network device stats
```

### Log Analysis
```bash
grep -i error /var/log/syslog     # Search for errors
journalctl --since "1 hour ago"   # Recent systemd logs
dmesg | grep -i "out of memory"   # OOM events
tail -f /var/log/syslog          # Monitor logs live
```

### Service Management
```bash
systemctl status servicename     # Check service status
systemctl list-failed           # List failed services
systemctl restart servicename   # Restart service
```