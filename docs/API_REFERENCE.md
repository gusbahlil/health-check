# API Reference - Layered Health Monitoring Framework

## JSON Output Schema

The framework provides structured JSON output for integration with monitoring systems and automation tools.

### Root Schema

```json
{
  "layers": ["layer0", "layer1"],
  "timestamp": "2025-08-25T06:35:49+00:00",
  "total_issues": 5,
  "issues": [
    {
      "layer": "layer0",
      "severity": "CRITICAL",
      "component": "Storage",
      "message": "Disk usage for / is 81% (threshold: 75%)",
      "recommendation": "Immediate attention required",
      "timestamp": "2025-08-25T06:34:40+00:00"
    }
  ]
}
```

### Field Definitions

| Field | Type | Description |
|-------|------|-------------|
| `layers` | Array[String] | List of monitoring layers executed |
| `timestamp` | ISO 8601 String | Completion timestamp |
| `total_issues` | Integer | Total number of issues found across all layers |
| `issues` | Array[Issue] | List of detected issues |

### Issue Object Schema

```json
{
  "layer": "layer1",
  "severity": "WARNING",
  "component": "API Server",
  "message": "Response latency is 750ms (threshold: 500ms)",
  "recommendation": "Monitor closely",
  "timestamp": "2025-08-25T06:34:40+00:00"
}
```

### Issue Field Definitions

| Field | Type | Description |
|-------|------|-------------|
| `layer` | String | Monitoring layer (layer0, layer1) |
| `severity` | String | Alert severity (WARNING, CRITICAL) |
| `component` | String | Component that triggered the alert |
| `message` | String | Detailed issue description |
| `recommendation` | String | Suggested remediation action |
| `timestamp` | ISO 8601 String | When the issue was detected |

## Exit Codes

| Code | Meaning | Description |
|------|---------|-------------|
| 0 | Success | All health checks passed |
| 1 | Issues Found | Warning or critical issues detected |
| 2 | System Error | Configuration or dependency failures |

## Components by Layer

### Layer 0: Infrastructure

| Component | Description | Possible Issues |
|-----------|-------------|-----------------|
| `CPU` | Processor monitoring | High load, I/O wait, throttling |
| `Memory` | RAM and swap usage | High utilization, OOM events |
| `Storage` | Disk space and performance | Space usage, latency, errors |
| `Network` | Network interfaces | Packet drops, errors |
| `System` | OS and services | Log errors, failed services |

### Layer 1: Kubernetes

| Component | Description | Possible Issues |
|-----------|-------------|-----------------|
| `API Server` | Kubernetes API health | Latency, errors, connectivity |
| `etcd` | Key-value store | Commit latency, leader changes |
| `Scheduler` | Pod scheduling | Pending pods, failures |
| `Controller Manager` | Resource controllers | Sync errors, queue depth |
| `Worker Node` | Node health | NotReady, pressure conditions |
| `Kubelet` | Node agent | Operation duration, errors |
| `Container Runtime` | containerd/Docker | Process health, image pulls |
| `Pod Monitoring` | Pod lifecycle | Restarts, OOMKilled, crashes |
| `Networking` | Cluster networking | DNS, services, connectivity |
| `Storage` | Persistent volumes | PVC status, provisioning |

## Severity Levels

### CRITICAL
- Immediate attention required
- Service disruption likely or confirmed
- Automated alerting recommended
- Examples: API Server down, disk full, certificate expired

### WARNING  
- Monitor closely
- Potential future issues
- Trending toward critical thresholds
- Examples: High resource usage, pending pods, network errors

## Threshold Configuration

### Layer 0 Configuration (`layers/layer0/config/thresholds.conf`)

```bash
# CPU thresholds (percentage)
CPU_WARNING_THRESHOLD=60
CPU_CRITICAL_THRESHOLD=75

# Memory thresholds (percentage)
MEMORY_WARNING_THRESHOLD=60
MEMORY_CRITICAL_THRESHOLD=75

# Disk thresholds (percentage)
DISK_WARNING_THRESHOLD=60
DISK_CRITICAL_THRESHOLD=75

# Load average multipliers (per CPU core)
LOAD_WARNING_MULTIPLIER=1.5
LOAD_CRITICAL_MULTIPLIER=2.0

# I/O wait thresholds (percentage)
IOWAIT_WARNING_THRESHOLD=20
IOWAIT_CRITICAL_THRESHOLD=40

# Disk latency thresholds (milliseconds)
DISK_LATENCY_WARNING_MS=50
DISK_LATENCY_CRITICAL_MS=100
```

### Layer 1 Configuration (`layers/layer1/config/k8s-thresholds.yaml`)

```yaml
# API Server thresholds
api_server:
  latency_warning_ms: 500
  latency_critical_ms: 1000
  error_rate_warning: 1.0
  error_rate_critical: 2.0

# etcd thresholds
etcd:
  commit_duration_warning_ms: 25
  commit_duration_critical_ms: 50

# Scheduler thresholds
scheduler:
  pending_pods_warning: 5
  pending_pods_critical: 10

# Certificate expiration (days remaining)
certificates:
  expiry_warning_days: 30
  expiry_critical_days: 7

# Node health timeouts (seconds)
nodes:
  not_ready_warning_s: 300
  not_ready_critical_s: 600
  cpu_usage_warning: 70
  cpu_usage_critical: 90
  memory_usage_warning: 80
  memory_usage_critical: 95

# Pod monitoring
pods:
  restart_count_warning: 5
  restart_count_critical: 10
  oom_detection_enabled: true

# Storage timeouts (seconds)
storage:
  pvc_pending_warning_s: 300
  pvc_pending_critical_s: 600
```

## Environment Variable Overrides

### Layer 0 Overrides
```bash
# Override any threshold
CPU_WARNING_THRESHOLD=80 ./health-monitor.sh --layer0

# Multiple overrides
CPU_WARNING_THRESHOLD=80 MEMORY_CRITICAL_THRESHOLD=90 ./health-monitor.sh --layer0
```

### Layer 1 Overrides
```bash
# Use custom configuration file
K8S_CONFIG_FILE=/path/to/custom.yaml ./health-monitor.sh --layer1
```

## Command Line Interface

### Main Orchestrator

```bash
health-monitor.sh [OPTIONS]
```

#### Options

| Option | Description | Default |
|--------|-------------|---------|
| `--layer0` | Run Layer 0 only | Both layers |
| `--layer1` | Run Layer 1 only | Both layers |
| `-v, --verbose` | Enable verbose output | False |
| `-d, --debug` | Enable debug output | False |
| `-c, --check` | Configuration check only | False |
| `-j, --json` | JSON output format | Text |
| `--install-deps` | Install dependencies | False |
| `-h, --help` | Show help | - |

### Layer-Specific Scripts

#### Layer 0 (`layers/layer0/health-check.sh`)
```bash
layers/layer0/health-check.sh [OPTIONS]
```

#### Layer 1 (`layers/layer1/k8s-health.sh`)
```bash
layers/layer1/k8s-health.sh [OPTIONS]
```

Both support the same options as the main orchestrator except layer selection.

## Integration Examples

### Monitoring Systems

#### Prometheus Integration
```bash
#!/bin/bash
# Convert JSON to Prometheus metrics
./health-monitor.sh --json | jq -r '
  .issues[] | 
  "health_monitor_issue{layer=\"\(.layer)\",component=\"\(.component)\",severity=\"\(.severity)\"} 1"
' > /var/lib/node_exporter/textfile_collector/health_monitor.prom
```

#### Grafana Alerting
```bash
# Query for critical issues
./health-monitor.sh --json | jq -e '.issues[] | select(.severity == "CRITICAL")' > /dev/null
if [ $? -eq 0 ]; then
    echo "Critical health issues detected"
    exit 1
fi
```

### Notification Systems

#### Slack Integration
```bash
#!/bin/bash
SLACK_WEBHOOK="https://hooks.slack.com/services/YOUR/WEBHOOK/URL"

ISSUES=$(./health-monitor.sh --json | jq -r '.issues[] | select(.severity == "CRITICAL") | "• \(.component): \(.message)"')

if [ -n "$ISSUES" ]; then
    curl -X POST -H 'Content-type: application/json' \
        --data "{\"text\":\"🚨 Critical Health Issues Detected:\n$ISSUES\"}" \
        "$SLACK_WEBHOOK"
fi
```

#### Email Alerts
```bash
#!/bin/bash
OUTPUT=$(./health-monitor.sh)
EXIT_CODE=$?

if [ $EXIT_CODE -ne 0 ]; then
    echo "$OUTPUT" | mail -s "Health Monitor Alert - Exit Code: $EXIT_CODE" admin@company.com
fi
```

### Log Management

#### Structured Logging
```bash
#!/bin/bash
# Log with timestamp and hostname
{
    echo "timestamp=$(date -Iseconds)"
    echo "hostname=$(hostname)"
    echo "exit_code=$?"
    ./health-monitor.sh --json
} >> /var/log/health-monitor/$(date +%Y-%m).jsonl
```

#### Log Rotation
```bash
# /etc/logrotate.d/health-monitor
/var/log/health-monitor/*.jsonl {
    daily
    rotate 30
    compress
    delaycompress
    missingok
    notifempty
    create 644 monitor monitor
}
```

## Error Handling

### Common Error Messages

| Message | Cause | Resolution |
|---------|-------|------------|
| `Cannot access kubectl` | kubectl/k0s not available | Install k0s or kubectl |
| `Configuration file not found` | Missing config file | Check file path or use defaults |
| `Dependency check failed` | Missing system tools | Run `--install-deps` |
| `Permission denied` | Insufficient permissions | Check file permissions and sudo access |
| `API Server connectivity failed` | k0s cluster not accessible | Check cluster status |

### Debugging

```bash
# Enable debug mode for detailed logging
./health-monitor.sh -d

# Check configuration validity
./health-monitor.sh --check -v

# Test individual components
./layers/layer0/health-check.sh -d
./layers/layer1/k8s-health.sh -d

# Verify dependencies
./layers/layer1/install/k8s-deps.sh --check -v
```

## Performance Characteristics

### Execution Times

| Layer | Typical Duration | Max Duration |
|-------|------------------|--------------|
| Layer 0 | 5-15 seconds | 30 seconds |
| Layer 1 | 15-45 seconds | 120 seconds |
| Both Layers | 20-60 seconds | 150 seconds |

### Resource Usage

- **CPU**: Minimal impact (<5% during execution)
- **Memory**: <50MB peak usage
- **Disk**: Negligible I/O for health checks
- **Network**: Minimal (k0s API calls only)

### Scalability

- **Nodes**: Designed for single-node k0s deployments
- **Pods**: Handles up to 1000 pods efficiently  
- **Services**: Supports clusters with 100+ services
- **Storage**: Monitors unlimited PVs/PVCs

## Version Compatibility

| Component | Minimum Version | Tested Version |
|-----------|----------------|----------------|
| Ubuntu | 20.04 LTS | 22.04 LTS |
| k0s | 1.27.0 | 1.28.4 |
| Bash | 4.0 | 5.1 |
| jq | 1.5 | 1.6 |
| yq | 4.0 | 4.44.1 |

---

This API reference provides comprehensive documentation for integrating the Layered Health Monitoring Framework with external systems and automation tools.