# Suggested Commands for Bare Metal Health Monitor

## Core Usage Commands

### Basic Health Check
```bash
# Run basic health check (silent if all is well)
./health-check.sh

# Run with verbose output to see what's being checked
./health-check.sh -v

# Run with debug output for maximum detail
./health-check.sh -d

# Output results in JSON format
./health-check.sh -j

# Check configuration only (validate settings)
./health-check.sh -c

# Show help message
./health-check.sh -h
```

### Dependency Management
```bash
# Check if all dependencies are installed
./install/install-deps.sh --check

# Install missing dependencies
./install/install-deps.sh --install

# Verbose dependency check
./install/install-deps.sh --check -v
```

## Development Commands

### Testing the Script
```bash
# Test with custom thresholds
CPU_WARNING_THRESHOLD=80 ./health-check.sh -v

# Test with specific network interfaces
NETWORK_INTERFACES_TO_CHECK="eth0 eth1" ./health-check.sh -v

# Test configuration validation
./health-check.sh --check
```

### File Operations
```bash
# Make script executable (if needed)
chmod +x health-check.sh
chmod +x install/install-deps.sh

# Check script syntax (if shellcheck is available)
shellcheck health-check.sh lib/*.sh install/*.sh
```

### System Integration
```bash
# Test with cron (dry run)
echo "*/5 * * * * /path/to/health-check.sh || mail -s 'Server Health Alert' admin@company.com"

# Test JSON output with jq
./health-check.sh -j | jq '.issues[] | select(.severity == "CRITICAL")'
```

## Useful System Commands for Development

### File Exploration
```bash
ls -la                    # List all files with permissions
find . -name "*.sh" -type f  # Find all shell scripts
grep -r "function_name" lib/  # Search for functions in lib directory
```

### Git Operations (if using git)
```bash
git status               # Check repository status
git add .                # Stage all changes
git commit -m "message"  # Commit changes
git log --oneline        # View commit history
```

### Log Analysis
```bash
tail -f /var/log/syslog  # Monitor system logs
journalctl -f            # Follow systemd logs
dmesg | tail             # Check kernel messages
```

## Configuration Override Examples
```bash
# Override specific thresholds for testing
CPU_CRITICAL_THRESHOLD=90 MEMORY_WARNING_THRESHOLD=50 ./health-check.sh -v

# Set custom timeout
HEALTH_CHECK_TIMEOUT=600 ./health-check.sh

# Custom filesystem exclusions
EXCLUDE_FILESYSTEMS="tmpfs devtmpfs sysfs proc squashfs" ./health-check.sh -v
```