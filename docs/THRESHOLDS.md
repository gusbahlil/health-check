# Threshold Configuration Guide

This document explains how to configure thresholds for the Bare Metal Health Monitor and provides recommendations for different server types and workloads.

## Configuration Files

### Primary Threshold File
`config/thresholds.conf` - Main threshold configuration

### Environment Variables
All thresholds can be overridden using environment variables with the same names.

## Threshold Categories

### CPU Thresholds

#### CPU_WARNING_THRESHOLD / CPU_CRITICAL_THRESHOLD
- **Default**: 60% / 75%
- **Description**: Overall CPU utilization across all cores
- **Recommendations**:
  - **Web servers**: 70% / 85%
  - **Database servers**: 50% / 70%
  - **Compute-intensive**: 80% / 90%
  - **Development**: 80% / 95%

#### LOAD_WARNING_MULTIPLIER / LOAD_CRITICAL_MULTIPLIER  
- **Default**: 1.5 / 2.0
- **Description**: Load average multiplied by CPU count
- **Recommendations**:
  - **I/O intensive**: 2.0 / 3.0
  - **CPU intensive**: 1.2 / 1.8
  - **Interactive systems**: 1.0 / 1.5

#### IOWAIT_WARNING_THRESHOLD / IOWAIT_CRITICAL_THRESHOLD
- **Default**: 20% / 40%
- **Description**: Percentage of time CPU waits for I/O
- **Recommendations**:
  - **SSD-based systems**: 10% / 25%
  - **HDD-based systems**: 30% / 50%
  - **Database servers**: 15% / 35%

### Memory Thresholds

#### MEMORY_WARNING_THRESHOLD / MEMORY_CRITICAL_THRESHOLD
- **Default**: 60% / 75%
- **Description**: Physical memory usage percentage
- **Recommendations**:
  - **Database servers**: 70% / 85%
  - **Application servers**: 65% / 80%
  - **Web servers**: 60% / 75%
  - **Cache-heavy workloads**: 80% / 90%

#### SWAP_WARNING_THRESHOLD / SWAP_CRITICAL_THRESHOLD
- **Default**: 60% / 75%  
- **Description**: Swap space usage percentage
- **Recommendations**:
  - **Production servers**: 30% / 50%
  - **Development**: 70% / 85%
  - **High-memory systems**: 10% / 25%

### Storage Thresholds

#### DISK_WARNING_THRESHOLD / DISK_CRITICAL_THRESHOLD
- **Default**: 60% / 75%
- **Description**: Filesystem space usage percentage
- **Recommendations**:
  - **Root filesystem**: 70% / 85%
  - **Log directories**: 80% / 90%
  - **Database storage**: 75% / 85%
  - **Backup storage**: 85% / 95%

#### INODE_WARNING_THRESHOLD / INODE_CRITICAL_THRESHOLD
- **Default**: 60% / 75%
- **Description**: Inode usage percentage
- **Recommendations**:
  - **Log-heavy systems**: 70% / 85%
  - **Systems with many small files**: 75% / 85%
  - **Standard usage**: 60% / 75%

#### DISK_LATENCY_WARNING_MS / DISK_LATENCY_CRITICAL_MS
- **Default**: 50ms / 100ms
- **Description**: Disk response time in milliseconds
- **Recommendations**:
  - **NVMe SSDs**: 5ms / 15ms
  - **SATA SSDs**: 15ms / 35ms
  - **HDDs (7200 RPM)**: 50ms / 100ms
  - **HDDs (5400 RPM)**: 80ms / 150ms

### Network Thresholds

#### NETWORK_DROP_WARNING_THRESHOLD / NETWORK_DROP_CRITICAL_THRESHOLD
- **Default**: 1% / 5%
- **Description**: Packet drop rate percentage
- **Recommendations**:
  - **High-throughput networks**: 0.1% / 0.5%
  - **Standard networks**: 1% / 5%
  - **Wireless connections**: 2% / 10%

#### NETWORK_ERROR_WARNING_THRESHOLD / NETWORK_ERROR_CRITICAL_THRESHOLD
- **Default**: 1% / 10%
- **Description**: Network error rate percentage
- **Recommendations**:
  - **Critical networks**: 0.1% / 1%
  - **Standard networks**: 1% / 10%
  - **Development/test**: 5% / 20%

## Workload-Specific Configurations

### High-Performance Database Server
```bash
# config/thresholds.conf for database servers
CPU_WARNING_THRESHOLD=50
CPU_CRITICAL_THRESHOLD=70
MEMORY_WARNING_THRESHOLD=70
MEMORY_CRITICAL_THRESHOLD=85
DISK_WARNING_THRESHOLD=75
DISK_CRITICAL_THRESHOLD=85
IOWAIT_WARNING_THRESHOLD=15
IOWAIT_CRITICAL_THRESHOLD=35
DISK_LATENCY_WARNING_MS=25
DISK_LATENCY_CRITICAL_MS=50
```

### Web/Application Server
```bash
# Balanced configuration for web servers
CPU_WARNING_THRESHOLD=70
CPU_CRITICAL_THRESHOLD=85
MEMORY_WARNING_THRESHOLD=65
MEMORY_CRITICAL_THRESHOLD=80
LOAD_WARNING_MULTIPLIER=1.8
LOAD_CRITICAL_MULTIPLIER=2.5
```

### Storage/File Server
```bash
# Optimized for storage workloads
DISK_WARNING_THRESHOLD=80
DISK_CRITICAL_THRESHOLD=90
INODE_WARNING_THRESHOLD=75
INODE_CRITICAL_THRESHOLD=85
IOWAIT_WARNING_THRESHOLD=40
IOWAIT_CRITICAL_THRESHOLD=60
DISK_LATENCY_WARNING_MS=80
DISK_LATENCY_CRITICAL_MS=150
```

### Development/Test Environment
```bash
# More relaxed thresholds for development
CPU_WARNING_THRESHOLD=80
CPU_CRITICAL_THRESHOLD=95
MEMORY_WARNING_THRESHOLD=80
MEMORY_CRITICAL_THRESHOLD=95
SWAP_WARNING_THRESHOLD=70
SWAP_CRITICAL_THRESHOLD=90
DISK_WARNING_THRESHOLD=85
DISK_CRITICAL_THRESHOLD=95
```

## Dynamic Threshold Adjustment

### Time-Based Thresholds
```bash
# Example: Different thresholds during business hours
HOUR=$(date +%H)
if [[ $HOUR -ge 9 && $HOUR -le 17 ]]; then
    # Business hours - stricter thresholds
    export CPU_WARNING_THRESHOLD=50
    export CPU_CRITICAL_THRESHOLD=70
else
    # Off hours - more relaxed
    export CPU_WARNING_THRESHOLD=70
    export CPU_CRITICAL_THRESHOLD=85
fi
```

### Load-Based Adjustment
```bash
# Adjust based on system load
LOAD_1MIN=$(uptime | awk '{print $(NF-2)}' | cut -d, -f1)
if (( $(echo "$LOAD_1MIN > 2.0" | bc -l) )); then
    # High load detected - adjust thresholds
    export MEMORY_WARNING_THRESHOLD=70
    export DISK_WARNING_THRESHOLD=70
fi
```

## Hardware-Specific Recommendations

### SSD-Based Systems
- Lower disk latency thresholds (5-15ms)
- Higher IOPS expectations
- Reduced I/O wait tolerance

### Traditional HDD Systems
- Higher disk latency thresholds (50-150ms)
- More tolerance for I/O wait
- Focus on sequential access patterns

### High-Memory Systems (>64GB)
- Higher memory usage thresholds
- Lower swap usage tolerance
- Monitor for memory leaks more aggressively

### Multi-Core Systems (>16 cores)
- Adjust load average multipliers
- Monitor per-core usage more carefully
- Consider NUMA effects

## Monitoring Integration

### Escalation Levels
```bash
# Example escalation based on severity
if [[ "$SEVERITY" == "CRITICAL" ]]; then
    # Page on-call engineer
    send_page "Critical health issue: $MESSAGE"
elif [[ "$SEVERITY" == "WARNING" ]]; then
    # Send email to operations team
    send_email "ops@company.com" "Health warning: $MESSAGE"
fi
```

### Threshold Trending
```bash
# Track threshold breaches over time
echo "$(date),CPU,$CPU_USAGE,$CPU_WARNING_THRESHOLD,$CPU_CRITICAL_THRESHOLD" >> /var/log/health-trends.csv
```

## Best Practices

### 1. Start Conservative
Begin with default thresholds and adjust based on observed baseline behavior.

### 2. Monitor Baseline
Run the health check in verbose mode during normal operations to understand typical values:
```bash
./health-check.sh -v >> /var/log/health-baseline.log
```

### 3. Gradual Adjustment
Change thresholds incrementally (5-10% at a time) to avoid alert fatigue.

### 4. Document Changes
Keep a changelog of threshold adjustments and their reasons:
```bash
# Example changelog entry
# 2024-01-15: Increased CPU_WARNING_THRESHOLD from 60% to 70%
# Reason: Baseline CPU usage consistently 65% during normal operations
```

### 5. Environment-Specific Configs
Use different threshold files for different environments:
```bash
# Production
cp config/thresholds-production.conf config/thresholds.conf

# Development  
cp config/thresholds-development.conf config/thresholds.conf
```

### 6. Regular Review
Review and adjust thresholds quarterly based on:
- System performance trends
- Hardware changes
- Application updates
- Business requirements

## Troubleshooting Threshold Issues

### False Positives
If getting too many warnings:
1. Check baseline performance during normal operations
2. Increase thresholds gradually
3. Consider workload-specific configurations

### Missed Issues
If real problems aren't being caught:
1. Lower thresholds for critical components
2. Add additional monitoring points
3. Review historical performance data

### Threshold Conflicts
When different components have conflicting needs:
1. Prioritize based on business impact
2. Use component-specific overrides
3. Consider separate monitoring for different services