# Layered Health Monitoring Framework v2.1.0

A comprehensive, scalable health monitoring system designed for bare metal servers and Kubernetes clusters. The framework uses a layered architecture to provide thorough monitoring across infrastructure and platform layers.

## Architecture Overview

```
Health Monitoring Framework
├── Layer 0: Infrastructure (Bare Metal/VM/OS)
│   ├── CPU, Memory, Storage monitoring
│   ├── Network and System health
│   └── Silent on success, reports problems only
├── Layer 1: Platform (Kubernetes)
│   ├── Control Plane monitoring
│   ├── Worker Node health
│   ├── Pod lifecycle management
│   ├── Network and Storage monitoring
│   └── Certificate expiration tracking
├── Layer 2: Core Infrastructure Services
│   ├── Storage: Ceph cluster, MinIO, PV/PVC, CSI drivers
│   ├── Network: CoreDNS, CNI plugins, Ingress Controllers
│   └── Advanced infrastructure service monitoring
├── Layer 3: Middleware & Application Runtimes
│   ├── Messaging: Kafka, Debezium CDC
│   ├── Data Storage: Redis/Dapr, Citus PostgreSQL
│   ├── Authentication: Keycloak
│   └── Application Framework: Dapr sidecars
├── Layer 4: Applications & Business Logic
│   ├── Microservices SLO/SLI: Golden Signals monitoring
│   ├── Application Health: Pod lifecycle, CPU throttling
│   └── Data Integrity: End-to-end latency, consistency validation
└── MinIO S3 Upload System
    ├── Health Monitoring Upload: Automatic debug log upload only
    ├── Smart Versioning: Automatic version detection and increment
    ├── Secure Upload: Encrypted S3 API communication
    └── Integrity Verification: SHA256 checksums for all uploads
```

## Quick Start

### Basic Usage

```bash
# Run all layers
./health-monitor.sh

# Run specific layer
./health-monitor.sh --layer0           # Bare metal only
./health-monitor.sh --layer1           # Kubernetes only
./health-monitor.sh --layer2           # Infrastructure services only
./health-monitor.sh --layer3           # Middleware & application runtimes only
./health-monitor.sh --layer4           # Applications & business logic only

# Health monitoring with MinIO upload
./health-monitor.sh --upload-minio     # Run monitoring and upload debug logs to MinIO
./health-monitor.sh --upload-minio -d  # Upload debug logs with verbose output

# MinIO S3 Upload System
./upload-to-minio.sh                  # Upload health-check directory to MinIO
./upload-to-minio.sh -v               # Verbose upload with progress
./upload-to-minio.sh --check          # Validate MinIO configuration

# Enable verbose output
./health-monitor.sh -v

# JSON output
./health-monitor.sh --json

# Install dependencies
./health-monitor.sh --install-deps
```

### Installation

1. **Clone and Setup**
   ```bash
   cd ~/health-check
   chmod +x health-monitor.sh
   chmod +x layers/layer*/install/*.sh
   ```

2. **Install Dependencies**
   ```bash
   ./health-monitor.sh --install-deps
   ```

3. **Validate Configuration**
   ```bash
   ./health-monitor.sh --check
   ```

## Layer 0: Infrastructure Monitoring

### What It Monitors

- **CPU Health**: Load average, utilization, I/O wait, thermal throttling
- **Memory Health**: Usage, swap, OOM events, memory pressure
- **Storage Health**: Disk space, latency, IOPS, SMART status, filesystem errors
- **Network Health**: Interface status, packet drops, connectivity
- **System Health**: Uptime, kernel messages, failed services

### Configuration

Edit `layers/layer0/config/thresholds.conf`:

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

## Layer 1: Kubernetes Platform Monitoring

### What It Monitors

#### Control Plane
- **API Server**: Request latency, error rates, connectivity
- **etcd**: Commit duration, database size, leader changes
- **Scheduler**: Pending pods, scheduling failures
- **Controller Manager**: Sync errors, work queue depth

#### Worker Nodes
- **Node Status**: Ready/NotReady conditions, resource pressure
- **Kubelet**: Operation duration, sync errors
- **Container Runtime**: containerd health, image pull times
- **Pod Monitoring**: Restarts, OOMKilled, CrashLoopBackOff detection

#### Networking & Storage
- **Services**: Endpoint availability, connectivity
- **DNS**: CoreDNS health, resolution testing
- **Storage**: PVC/PV status, StorageClass validation
- **Certificates**: Expiration monitoring

### Configuration

Edit `layers/layer1/config/k8s-thresholds.yaml`:

```yaml
api_server:
  latency_warning_ms: 500
  latency_critical_ms: 1000
  error_rate_warning: 1.0
  error_rate_critical: 2.0

etcd:
  commit_duration_warning_ms: 25
  commit_duration_critical_ms: 50

scheduler:
  pending_pods_warning: 5
  pending_pods_critical: 10

certificates:
  expiry_warning_days: 30
  expiry_critical_days: 7
```

## Layer 2: Core Infrastructure Services Monitoring

### What It Monitors

#### Storage Sub-Layer
- **Ceph Cluster**: Health status (HEALTH_OK/WARN/ERR), OSD utilization, pool utilization, placement group status
- **MinIO Service**: Service availability, performance monitoring, bucket operations
- **Enhanced PV/PVC**: Capacity monitoring, provisioning timeouts, binding issues, performance events
- **CSI Drivers**: Driver pod health, volume operations, timeouts, error rates (Longhorn, Rook-Ceph, etc.)

#### Network Sub-Layer
- **CoreDNS**: DNS resolution latency, error rates (NXDOMAIN/SERVFAIL), cache hit rates
- **CNI Plugins**: Plugin pod health, network connectivity, performance metrics, IP allocation
- **Ingress Controllers**: Controller health, resource validation, SSL certificate expiry

### Configuration

Edit `layers/layer2/config/infra-services-thresholds.yaml`:

```yaml
# Storage monitoring
storage:
  ceph:
    health_check_enabled: true
    osd_utilization_warning: 75
    osd_utilization_critical: 85
    pool_utilization_warning: 70
    pool_utilization_critical: 85

  csi:
    driver_pod_restart_warning: 3
    volume_operation_timeout_warning: 300
    volume_operation_timeout_critical: 600

# Network monitoring
network:
  coredns:
    query_latency_warning_ms: 100
    query_latency_critical_ms: 500
    error_rate_warning: 1.0
    error_rate_critical: 5.0

  ingress:
    ssl_cert_expiry_warning_days: 30
    ssl_cert_expiry_critical_days: 7
```

### Usage Examples

```bash
# Run all infrastructure services
./layers/layer2/infra-services-health.sh

# Storage sub-layer only
./layers/layer2/infra-services-health.sh --storage -v

# Network sub-layer only  
./layers/layer2/infra-services-health.sh --network --json

# Check dependencies
./layers/layer2/install/infra-services-deps.sh --check
```

## Layer 3: Middleware & Application Runtimes Monitoring

### What It Monitors

#### Messaging & Event Streaming
- **Kafka**: Under-Replicated Partitions (URP), offline partitions, consumer lag, broker resources
- **Debezium**: CDC connector status, lag monitoring, offset progress, error tracking

#### Data Storage & Caching
- **Redis/Redis Dapr**: Memory utilization, eviction rates, latency, replication health, persistence status
- **Citus PostgreSQL**: Replication lag, connection monitoring, query performance, lock contention

#### Authentication & Authorization
- **Keycloak**: Login latency, error rates, database connectivity, session management

#### Application Framework
- **Dapr**: Sidecar health, component bindings, actor performance, service invocation

### Configuration

Edit `layers/layer3/config/middleware-thresholds.yaml`:

```yaml
# Kafka monitoring
kafka:
  monitoring_enabled: true
  urp_warning_duration_minutes: 5
  consumer_lag_warning_threshold: 1000
  consumer_lag_critical_threshold: 10000
  broker_cpu_warning: 85
  broker_cpu_critical: 90

# Redis monitoring  
redis:
  monitoring_enabled: true
  memory_utilization_warning: 85
  memory_utilization_critical: 90
  eviction_rate_warning: 100
  eviction_rate_critical: 500
  replication_lag_warning_ms: 1000

# Citus monitoring
citus:
  monitoring_enabled: true
  replication_lag_warning_ms: 5000
  connection_pool_warning_percent: 80
  slow_query_warning_ms: 5000

# Keycloak monitoring
keycloak:
  monitoring_enabled: true
  login_latency_warning_ms: 2000
  error_rate_warning_percent: 5.0
  failed_login_warning_count: 10

# Debezium monitoring
debezium:
  monitoring_enabled: true
  lag_warning_ms: 30000
  connector_restart_warning_count: 3

# Dapr monitoring
dapr:
  monitoring_enabled: true
  sidecar_restart_warning_count: 3
  component_binding_timeout_seconds: 30
  critical_applications:
    - "order-service"
    - "payment-service"
    - "user-service"
```

### Usage Examples

```bash
# Run all middleware monitoring
./layers/layer3/middleware-health.sh

# Specific component monitoring
./layers/layer3/middleware-health.sh --kafka -v
./layers/layer3/middleware-health.sh --redis --json
./layers/layer3/middleware-health.sh --dapr --verbose

# Check dependencies  
./layers/layer3/install/middleware-deps.sh --check
```

## Layer 4: Applications & Business Logic Monitoring

### What It Monitors

#### Microservices SLO/SLI (Golden Signals)
- **Latency Monitoring**: p95 and p99 percentile tracking with configurable SLO thresholds
- **Traffic Monitoring**: Requests per second (RPS) monitoring with baseline comparison
- **Error Rate Monitoring**: HTTP error rate percentage calculation with SLO violation detection
- **Saturation Monitoring**: Thread pool, connection pool, memory, and CPU utilization monitoring

#### Application & Pod Health
- **Readiness Probes**: Pod readiness status monitoring with failure duration tracking
- **Liveness Probes**: Pod restart monitoring due to liveness probe failures
- **CPU Throttling**: Monitors CPU throttling percentage over time
- **Pod Restart Analysis**: Comprehensive restart pattern analysis including OOMKilled detection

#### Data Integrity
- **End-to-End Latency**: Kafka produce to database commit latency tracking
- **Data Consistency**: Cross-replica consistency validation, data discrepancy detection
- **Message Processing**: Message acknowledgment vs. processing verification
- **Replication Lag**: Comprehensive replication lag tracking for databases

### Configuration

Edit `layers/layer4/config/applications-thresholds.yaml`:

```yaml
# Microservices SLO/SLI monitoring
microservices:
  slo_monitoring_enabled: true
  latency_p99_warning_ms: 500
  latency_p99_critical_ms: 1000
  error_rate_warning_percent: 1.0
  error_rate_critical_percent: 2.0
  traffic_drop_warning_percent: 30
  saturation_warning_percent: 80

# Application health monitoring
application_health:
  readiness_probe_monitoring: true
  liveness_probe_monitoring: true
  cpu_throttling_warning_percent: 25
  cpu_throttling_critical_percent: 50
  restart_pattern_analysis: true

# Data integrity monitoring
data_integrity:
  end_to_end_latency_monitoring: true
  latency_warning_ms: 5000
  latency_critical_ms: 15000
  consistency_check_enabled: true
  replication_lag_warning_ms: 10000
```

### Usage Examples

```bash
# Run all application monitoring
./layers/layer4/applications-health.sh

# Specific component monitoring
./layers/layer4/applications-health.sh --microservices -v
./layers/layer4/applications-health.sh --app-health --json
./layers/layer4/applications-health.sh --data-integrity --verbose

# Check dependencies  
./layers/layer4/install/applications-deps.sh --check
```

## MinIO S3 Upload System

A comprehensive backup and archiving solution for the health-check directory with intelligent versioning and secure upload to MinIO S3 storage.

### Key Features
- **Smart Versioning**: Automatically detects existing versions and increments appropriately (major.minor.patch format)
- **Configurable Archive Creation**: Excludes unnecessary files (logs, git history, temporary files) with customizable patterns
- **Integrity Verification**: SHA256 checksums for uploaded archives ensure data integrity
- **Security**: Secure credential handling and encrypted S3 API communication
- **Integration**: Follows project's logging, error handling, and architectural patterns

### Architecture
```
health-check/
├── upload-to-minio.sh           # Main orchestrator script
├── shared/minio-utils.sh        # Core MinIO functionality  
├── config/minio.ini             # Configuration settings
├── install/minio-deps.sh        # Dependency installer
├── tests/minio/                 # Comprehensive test suite
│   ├── test-minio-utils.sh          # Unit tests (48 tests, 100% coverage)
│   ├── test-upload.sh               # Upload integration tests
│   ├── test-health-monitoring-upload.sh  # Health monitoring integration tests (41 tests)
│   └── run-all-tests.sh             # Test runner
└── docs/MINIO_UPLOAD.md         # Complete documentation
```

### Usage Examples
```bash
# Install dependencies (AWS CLI, jq, etc.)
./upload-to-minio.sh --install-deps

# Basic upload with smart versioning
./upload-to-minio.sh

# Verbose upload with progress tracking  
./upload-to-minio.sh -v

# Debug mode for troubleshooting
./upload-to-minio.sh -d

# Validate configuration and connectivity
./upload-to-minio.sh --check

# Use custom configuration file
./upload-to-minio.sh --config /path/to/custom.ini -v

# Run comprehensive test suite
./tests/minio/run-all-tests.sh
```

### Configuration

The MinIO system uses INI-format configuration in `config/minio.ini`:

```ini
[minio]
url=https://login-production.backup-minio.andalsoftware.com
access_key=EpLpXZzEUpJTPTMkcmSK
secret_key=7o2mu6omaMyOwUnSRF2jnFQDdtBaxLmjXtvwtrOl
bucket=scripts
region=auto

# Health monitoring results use 'monitoring' bucket automatically
# Uploads to: monitoring/{hostname-without-ip}/health-monitor-{UTC+7-timestamp}.{json|log}

[versioning]
major_increment=false    # 1.0.0 → 2.0.0
minor_increment=true     # 1.0.0 → 1.1.0
patch_increment=false    # 1.0.0 → 1.0.1
# Directory organization follows source directory structure

[archive]
compression_level=6
exclude_patterns=*.log,tmp/*,.git
include_checksums=true
```

### Health Monitoring Results Upload

The framework includes integrated MinIO upload functionality for monitoring results:

```bash
# Direct monitoring upload (recommended)
./health-monitor.sh --upload-minio     # Debug log upload only
./health-monitor.sh --upload-minio -d  # Debug log upload with verbose output

# Layer-specific monitoring upload
./health-monitor.sh --layer0 --upload-minio -v
./health-monitor.sh --layer1 --layer2 --upload-minio -d

# File naming convention (uploads to 'monitoring' bucket)
# Folder: {hostname-without-ip}/
# Files: health-monitor-{UTC+7-timestamp}.json
#        health-monitor-{UTC+7-timestamp}.log (with -d flag)
```

### Traditional Archive Upload
```bash
# Upload after successful health check
./health-monitor.sh --all && ./upload-to-minio.sh -v

# Upload with specific layers
./health-monitor.sh --layer1 --layer2 && ./upload-to-minio.sh -v

# Automated daily backup via cron
0 2 * * * cd /home/manage/health-check && ./upload-to-minio.sh >/dev/null 2>&1
```

### Archive Versioning
Archives are created with smart versioning and organized in directories:
- **Format**: `{directory-name}/{directory-name}-v{major}.{minor}.{patch}.tar.gz`
- **Example**: `health-check/health-check-v1.2.3.tar.gz`
- **Increment Strategy**: Configurable major/minor/patch versioning
- **Directory Organization**: Automatically creates directories matching the source directory name
- **Integrity Checks**: SHA256 checksums for all uploads

## Monitoring Flow & Layer Dependencies

### Layer Execution Order

When running `./health-monitor.sh` (all layers), the framework executes in the following order:

1. **Layer 0 (Infrastructure)**: Validates bare metal/VM health foundation
2. **Layer 1 (Kubernetes)**: Ensures platform stability and readiness
3. **Layer 2 (Infrastructure Services)**: Verifies core services (storage, networking)
4. **Layer 3 (Middleware)**: Monitors application-level services and runtimes
5. **Layer 4 (Applications)**: Validates business logic and SLO compliance

### Layer Dependencies

- **Layer 1** depends on **Layer 0**: Kubernetes requires healthy infrastructure
- **Layer 2** depends on **Layer 1**: Infrastructure services run on Kubernetes
- **Layer 3** depends on **Layer 2**: Middleware uses infrastructure services (storage, networking)
- **Layer 4** depends on **Layer 3**: Applications depend on middleware and runtime services

### Integration Points

- **k0s Integration**: All Kubernetes layers support both `k0s kubectl` and standard `kubectl`
- **Configuration Sharing**: Layers share alerting configuration from k0s-monitoring
- **JSON Output**: Consistent JSON schema across all layers for automation
- **Error Propagation**: Issues bubble up through layer hierarchy with appropriate severity

## Command Reference

### Main Orchestrator (`health-monitor.sh`)

```bash
# Layer selection
--layer0                    # Run Layer 0 (Bare Metal/OS) only
--layer1                    # Run Layer 1 (Kubernetes) only
--layer2                    # Run Layer 2 (Core Infrastructure Services) only
--layer3                    # Run Layer 3 (Middleware & Application Runtimes) only
--layer4                    # Run Layer 4 (Applications & Business Logic) only

# MinIO upload options
--upload-minio             # Run monitoring and upload JSON summary to MinIO
--upload-minio -d          # Upload comprehensive debug logs only (no JSON)

# Output options
-v, --verbose              # Enable verbose output
-d, --debug                # Enable debug output
-j, --json                 # JSON output format

# Configuration
-c, --check               # Validate configuration
--install-deps            # Install dependencies

# Help
-h, --help                # Show help message
```

### Layer-Specific Scripts

```bash
# Layer 0 (Bare Metal)
./layers/layer0/health-check.sh -v

# Layer 1 (Kubernetes)
./layers/layer1/k8s-health.sh -v

# Layer 2 (Core Infrastructure Services)
./layers/layer2/infra-services-health.sh --storage -v
./layers/layer2/infra-services-health.sh --network --json

# Layer 3 (Middleware & Application Runtimes)
./layers/layer3/middleware-health.sh --kafka -v
./layers/layer3/middleware-health.sh --redis --json

# Layer 4 (Applications & Business Logic)
./layers/layer4/applications-health.sh --microservices -v
./layers/layer4/applications-health.sh --app-health --json
./layers/layer4/applications-health.sh --data-integrity --verbose

# MinIO S3 Upload System
./upload-to-minio.sh -v
./upload-to-minio.sh --check
./upload-to-minio.sh --install-deps

# Dependency management
./layers/layer0/install/install-deps.sh --check
./layers/layer1/install/k8s-deps.sh --install
./layers/layer2/install/infra-services-deps.sh --check -v
./layers/layer3/install/middleware-deps.sh --install
./layers/layer4/install/applications-deps.sh --install
./install/minio-deps.sh --install
```

## Alert Conditions

### Critical Alerts

| Component | Condition | Action Required |
|-----------|-----------|-----------------|
| API Server | >1s latency or >2% 5xx errors | Check API Server status |
| etcd | Leader flapping, high fsync latency | Investigate etcd cluster |
| Certificates | <7 days until expiry | Renew certificates immediately |
| Nodes | NotReady >10min | Check node connectivity |
| Storage | Disk usage >90% | Free disk space urgently |
| Pods | CrashLoopBackOff detected | Fix pod startup issues |
| Ceph Cluster | HEALTH_ERR status | Investigate Ceph cluster health |
| Kafka | Offline partitions detected | Check broker health and leader election |
| Redis | Critical memory usage >90% | Increase memory limits or optimize data |
| Keycloak | Login latency >5s | Check authentication service and DB |
| Dapr | Critical app sidecar failed | Restore Dapr sidecar for critical apps |

### Warning Alerts

| Component | Condition | Monitoring Action |
|-----------|-----------|-------------------|
| API Server | >500ms latency or >1% errors | Monitor API performance |
| Scheduler | >5 pending pods for >5min | Check scheduling capacity |
| Nodes | Memory/Disk pressure | Monitor resource usage |
| Pods | >5 restarts or OOMKilled | Review resource limits |
| Storage | PVC pending >5min | Check storage provisioning |
| Networking | Service endpoint issues | Validate service configs |
| Ceph OSDs | Utilization >75% | Monitor OSD usage and rebalancing |
| CSI Drivers | Pod restarts >3 | Check CSI driver stability |
| Kafka Consumers | High lag >1000 messages | Scale consumers or optimize processing |
| Redis | High eviction rate | Monitor cache performance and memory |
| Citus | High connection pool usage | Review connection pooling settings |
| Debezium | CDC lag >30s | Check connector performance |

## Health Monitoring with MinIO Upload

### Automated Monitoring Upload

The framework now includes integrated MinIO upload functionality specifically for monitoring results:

```bash
# Basic monitoring with upload (JSON summary)
./health-monitor.sh --upload-minio

# Comprehensive monitoring with debug logs
./health-monitor.sh --upload-minio -d    # Creates .log files only (no JSON files)

# Layer-specific monitoring uploads
./health-monitor.sh --layer1 --layer2 --upload-minio -v
./health-monitor.sh --layer0 --upload-minio -d

# Example output in MinIO:
# monitoring/VM-REPLIKA-K8S-AK-PROD/health-monitor-20250828-114730.json
# monitoring/VM-REPLIKA-K8S-AK-PROD/health-monitor-20250828-114730.log
```

### Upload Content Types

1. **JSON Summary** (always created):
   - Structured data including severity, component, message, recommendations
   - Timestamp and layer information for tracking

2. **Debug Logs** (with `-d` flag):
   - Complete script execution output with all debug information
   - Comprehensive system analysis details
   - Full command execution traces and diagnostics

### MinIO Bucket Organization

- **Bucket Name**: `monitoring` (automatically configured)
- **Folder Structure**: `{hostname-without-ip}/` 
- **File Format**: `health-monitor-{YYYYMMDD-HHMMSS}.{json|log}` (UTC+7 timezone)
- **Example**: `monitoring/VM-REPLIKA-K8S-AK-PROD/health-monitor-20250828-114730.json`

## Integration Examples

### Automated Health Monitoring Upload

```bash
# Add to crontab for regular monitoring with upload
*/5 * * * * cd /home/manage/health-check && ./health-monitor.sh --upload-minio >/dev/null 2>&1

# Daily comprehensive debug upload
0 2 * * * cd /home/manage/health-check && ./health-monitor.sh --upload-minio -d >/dev/null 2>&1
```

### Cron Job

### Systemd Service

```bash
# Create monitoring service
sudo tee /etc/systemd/system/health-monitor.service << EOF
[Unit]
Description=Layered Health Monitor
After=network.target

[Service]
Type=oneshot
ExecStart=/home/manage/health-check/health-monitor.sh --json
User=manage
StandardOutput=journal
StandardError=journal

[Install]
WantedBy=multi-user.target
EOF

# Create timer for regular execution
sudo tee /etc/systemd/system/health-monitor.timer << EOF
[Unit]
Description=Run Health Monitor every 5 minutes
Requires=health-monitor.service

[Timer]
OnCalendar=*:0/5
Persistent=true

[Install]
WantedBy=timers.target
EOF

# Enable and start
sudo systemctl enable --now health-monitor.timer
```

### Monitoring System Integration

```bash
# JSON output for monitoring systems
./health-monitor.sh --json | jq '.issues[] | select(.severity == "CRITICAL")'

# Alert on critical issues only
./health-monitor.sh --json | jq -e '.issues[] | select(.severity == "CRITICAL")' > /dev/null && \
  echo "Critical issues detected!" | mail -s "CRITICAL Health Alert" ops@company.com
```

## Troubleshooting

### Common Issues

1. **Permission Denied**
   ```bash
   chmod +x health-monitor.sh
   chmod +x layers/layer*/install/*.sh
   ```

2. **Missing Dependencies**
   ```bash
   ./health-monitor.sh --install-deps
   ```

3. **k0s Access Issues**
   ```bash
   # Test k0s access
   sudo k0s kubectl get nodes
   
   # Check k0s service
   systemctl status k0s
   ```

4. **Configuration Errors**
   ```bash
   # Validate configuration
   ./health-monitor.sh --check
   
   # Check specific layer
   ./layers/layer1/k8s-health.sh --check -v
   ```

### Debug Mode

```bash
# Enable debug output for troubleshooting
./health-monitor.sh -d

# Check specific component
./layers/layer1/k8s-health.sh -d
```

### Log Analysis

```bash
# Monitor system logs
tail -f /var/log/syslog | grep -E "(health|monitor)"

# Check k0s logs
journalctl -u k0s -f

# Review monitoring output
./health-monitor.sh -v 2>&1 | less
```

## Advanced Configuration

### Custom Thresholds

Layer 0 thresholds in `layers/layer0/config/thresholds.conf`:
```bash
# Override specific values
export CPU_WARNING_THRESHOLD=80
export MEMORY_CRITICAL_THRESHOLD=90
./health-monitor.sh --layer0
```

Layer 1 thresholds via environment:
```bash
# Override K8s configuration file
export K8S_CONFIG_FILE=/path/to/custom-thresholds.yaml
./health-monitor.sh --layer1
```

### Output Customization

```bash
# Output JSON to console
./health-monitor.sh --json

# Filter specific severity levels
./health-monitor.sh --json | jq '.issues[] | select(.severity == "WARNING")'

# Group by component
./health-monitor.sh --json | jq 'group_by(.component) | .[] | {component: .[0].component, count: length}'
```

## Security Considerations

- **File Permissions**: Ensure scripts have appropriate execute permissions
- **Sudo Access**: Layer 1 requires sudo access for k0s kubectl commands  
- **Log Rotation**: Implement log rotation for debug output files
- **Sensitive Data**: Configuration files may contain paths - secure appropriately
- **Network Access**: DNS tests and connectivity checks may require network access

## Contributing

When extending the framework:

1. **Follow Layer Architecture**: Keep infrastructure and platform concerns separated
2. **Use Configurable Thresholds**: All monitoring should use configurable limits
3. **Provide Actionable Recommendations**: Each alert should include remediation guidance
4. **Test on Target Systems**: Validate on actual k0s deployments
5. **Maintain Compatibility**: Ensure compatibility with Ubuntu 22.04+ and k0s 1.28+

## Support

- **Documentation**: See `docs/` directory for detailed component guides
- **Configuration**: Use `--check` flag to validate configurations
- **Debugging**: Enable debug mode with `-d` flag for detailed logging
- **Issues**: Test individual components in isolation before full system deployment

## Version History

- **v2.1.0**: Complete 5-layer architecture with integrated MinIO S3 upload system
  - Layer 0: Infrastructure (Bare Metal/VM/OS) monitoring
  - Layer 1: Kubernetes platform monitoring
  - Layer 2: Core Infrastructure Services (Ceph, MinIO, CSI, CoreDNS, CNI, Ingress)
  - Layer 3: Middleware & Application Runtimes (Kafka, Redis, Citus, Keycloak, Debezium, Dapr)
  - Layer 4: Applications & Business Logic (SLO/SLI, Application Health, Data Integrity)
  - **NEW**: MinIO S3 Upload System with smart versioning and secure backup functionality
  - **NEW**: Integrated health monitoring results upload with `--upload-minio` flag
  - **NEW**: Comprehensive debug log capture and upload functionality
  - **NEW**: Automatic log file generation with UTC+7 timestamps
- **v2.0.0**: Complete 4-layer architecture implementation
- **v1.0.0**: Basic bare metal health monitoring system

---

**System Requirements:**
- Ubuntu 22.04+ (Debian-based systems)
- k0s v1.28+ for Kubernetes monitoring
- Standard system utilities (ps, grep, awk, etc.)
- Network connectivity for Kubernetes API access

**Dependencies automatically installed:**
- Layer 0: sysstat, bc, util-linux, procfs, iproute2, ethtool, smartmontools
- Layer 1: jq, yq, curl, openssl, bc
- Layer 2: jq, yq, curl, openssl, bc, dig, nmap, netcat-openbsd, ceph-common, mc, prometheus-node-exporter
- Layer 3: jq, yq, curl, openssl, bc, kcat/kafkacat, redis-cli, postgresql-client, python3-requests
- Layer 4: jq, yq, curl, openssl, bc, python3-requests, prometheus-client
- MinIO Upload: AWS CLI v2, jq, tar, coreutils, curl, unzip