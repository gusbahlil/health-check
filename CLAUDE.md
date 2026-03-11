# CLAUDE.md

This file provides guidance to Claude Code (claude.ai/code) when working with code in this repository.

## Project Overview

This is a **Layered Health Monitoring Framework v2.1** for bare metal servers and Kubernetes clusters with integrated MinIO S3 backup capabilities. The system uses a modular, layered architecture where each layer focuses on different infrastructure concerns:

- **Layer 0**: Infrastructure monitoring (CPU, memory, storage, network, system)
- **Layer 1**: Kubernetes platform monitoring (control plane, worker nodes, pods, networking, storage)
- **Layer 2**: Core Infrastructure Services monitoring (Ceph, MinIO, enhanced PV/PVC, CSI drivers, CoreDNS, CNI plugins, Ingress Controllers)
- **Layer 3**: Middleware & Application Runtimes monitoring (Kafka, Redis/Dapr, Citus, Keycloak, Debezium, Dapr)
- **Layer 4**: Applications & Business Logic monitoring (SLO/SLI golden signals, application health, data integrity)

The framework follows a "silent on success, report problems only" philosophy and provides structured JSON output for automation integration.

## Architecture

### Core Components

**Main Orchestrator** (`health-monitor.sh`):
- Coordinates execution of multiple monitoring layers
- Handles unified CLI interface and JSON output
- Integrates with existing k0s-monitoring alerting system
- Sources shared utilities and manages layer dependencies

**Shared Infrastructure** (`shared/`):
- `utils.sh`: Common utilities, logging, JSON output, k8s helper functions
- `alerting.sh`: Multi-channel alerting (Telegram, Zulip) with cooldown management

**Layer Architecture**:
Each layer follows the same structure pattern:
```
layers/layer{N}/
├── {layer}-health.sh     # Layer entry point
├── lib/                  # Monitoring modules 
├── config/               # Layer-specific configuration
└── install/              # Dependency management
```

### Key Design Patterns

**Modular Monitoring**: Each component (CPU, API Server, etc.) is implemented as a separate function that returns status codes (0=success, 1=warning, 2=critical).

**Configuration System**: 
- Layer 0: Bash configuration files with environment variable overrides
- Layer 1+: YAML configuration with structured thresholds and dot notation access
- All thresholds are configurable via environment variables or config files
- Configuration validation with `--check` flag across all layers
- Consistent configuration loader patterns for YAML-based layers (1, 2, 3, 4)

**Error Propagation**: Uses consistent return codes and the `report_issue` function to bubble up problems through the layer hierarchy.

**k0s Integration**: Native support for k0s single-node deployments using `sudo k0s kubectl` commands with fallback to standard kubectl.

**Hybrid Deployment Support**: Intelligent detection and monitoring of both traditional bare-metal services and Kubernetes-managed services (e.g., traditional Ceph vs. Rook-Ceph, bare-metal CSI vs. Kubernetes CSI drivers).

**Shared Utilities Architecture**: The `shared/utils.sh` provides critical functions used across all layers:
- `report_issue()`: Standardized problem reporting with severity, component, message, recommendation, and layer
- `get_k8s_kubectl()`: Intelligent kubectl command selection (k0s vs standard kubectl)
- `check_threshold()`: Unified threshold checking with warning/critical logic
- JSON output management for automation integration

**Testing Framework**: Comprehensive testing with function-level unit tests (<25 lines each) and integration tests, following the pattern in `tests/minio/` for new components.

## Common Development Commands

### Basic Operations
```bash
# Run all layers with verbose output
./health-monitor.sh -v

# Run specific layer only
./health-monitor.sh --layer0    # Infrastructure only
./health-monitor.sh --layer1    # Kubernetes only
./health-monitor.sh --layer2    # Infrastructure services only
./health-monitor.sh --layer3    # Middleware & application runtimes only
./health-monitor.sh --layer4    # Applications & business logic only

# Generate JSON output to console (not saved to file)
./health-monitor.sh --json

# Validate all configurations
./health-monitor.sh --check

# Install missing dependencies
./health-monitor.sh --install-deps

# MinIO S3 Upload System
./upload-to-minio.sh                 # Upload health-check directory to MinIO
./upload-to-minio.sh -v              # Verbose upload with progress
./upload-to-minio.sh --check         # Validate MinIO configuration
./upload-to-minio.sh --install-deps  # Install MinIO upload dependencies

# Health Monitoring Results Upload (Integrated)
./health-monitor.sh --upload-minio   # Run monitoring and upload debug logs only to MinIO
./health-monitor.sh --upload-minio -d # Upload debug logs with verbose output
                                     # - Uses 'monitoring' bucket automatically
                                     # - Creates hostname-based folders (IP addresses removed)
                                     # - Log files: health-monitor-YYYYMMDD-HHMMSS.log (UTC+7)
```

### Development Workflow
```bash
# 1. When adding new monitoring functions to any layer
./layers/layer{N}/lib/{component}-monitoring.sh  # Edit monitoring logic
./layers/layer{N}/config/{layer}-thresholds.yaml # Update thresholds

# 2. Test changes in isolation before integration
./layers/layer{N}/{layer}-health.sh -v           # Test layer directly
./layers/layer{N}/install/{layer}-deps.sh --check # Verify dependencies

# 3. Test integration with main orchestrator
./health-monitor.sh --layer{N} -v                # Test via main script
./health-monitor.sh --check                      # Validate configuration

# 4. Make all scripts executable after editing
chmod +x health-monitor.sh layers/layer*/install/*.sh layers/layer*/*.sh
```

### Testing Workflow
```bash
# Run comprehensive test suite (follow this pattern for new components)
./tests/minio/run-all-tests.sh                   # All tests with coverage report
./tests/minio/test-minio-utils.sh                # Unit tests only
./tests/minio/test-upload.sh                     # Integration tests only

# Test with debug output for troubleshooting
./health-monitor.sh --layer1 -d                  # Debug specific layer
./upload-to-minio.sh -d                          # Debug MinIO upload
```

### Layer-Specific Development
```bash
# Test individual layers
./layers/layer0/health-check.sh -v
./layers/layer1/k8s-health.sh -v
./layers/layer2/infra-services-health.sh -v
./layers/layer3/middleware-health.sh -v
./layers/layer4/applications-health.sh -v

# Check layer dependencies
./layers/layer1/install/k8s-deps.sh --check -v
./layers/layer2/install/infra-services-deps.sh --check -v
./layers/layer3/install/middleware-deps.sh --check -v
./layers/layer4/install/applications-deps.sh --check -v

# Test with debug output
./health-monitor.sh --layer1 -d
./health-monitor.sh --layer2 --verbose
./health-monitor.sh --layer3 --debug
./health-monitor.sh --layer4 --verbose
```

### Configuration Testing
```bash
# Override thresholds for testing
CPU_WARNING_THRESHOLD=80 ./health-monitor.sh --layer0 -v

# Use custom k8s config
K8S_CONFIG_FILE=/path/to/custom.yaml ./health-monitor.sh --layer1

# Use custom Layer 2 config  
LAYER2_CONFIG_FILE=/path/to/custom-infra.yaml ./health-monitor.sh --layer2

# Use custom Layer 3 config
LAYER3_CONFIG_FILE=/path/to/custom-middleware.yaml ./health-monitor.sh --layer3

# Use custom Layer 4 config
LAYER4_CONFIG_FILE=/path/to/custom-applications.yaml ./health-monitor.sh --layer4

# Test alerting integration
./health-monitor.sh --layer1 -v  # Uses /home/manage/k0s-monitoring/config.ini
./health-monitor.sh --layer2 --json
./health-monitor.sh --layer3 --verbose
./health-monitor.sh --layer4 --json

# Upload health monitoring results to MinIO
./health-monitor.sh --upload-minio              # Run all layers and upload debug logs to MinIO
./health-monitor.sh --upload-minio -d           # Run all layers and upload debug logs with verbose output
./health-monitor.sh --layer1 --upload-minio     # Run Layer 1 only and upload debug logs to MinIO
./health-monitor.sh --layer1 --upload-minio -d  # Run Layer 1 only and upload debug logs with verbose output
sudo ./health-monitor.sh --upload-minio         # Run as root with MinIO upload
```

### Development Validation
```bash
# Syntax checking (if shellcheck available)
shellcheck health-monitor.sh layers/layer*/lib/*.sh

# Make all scripts executable
chmod +x health-monitor.sh layers/layer*/install/*.sh layers/layer*/*.sh

# Test JSON output structure
./health-monitor.sh --json | jq '.issues[] | select(.severity == "CRITICAL")'
```

## Code Style Requirements

### Bash Scripting Standards
- All scripts use `#!/bin/bash` and `set -euo pipefail`
- Global variables: `ALL_CAPS_WITH_UNDERSCORES`
- Local variables: `lowercase_with_underscores`
- Functions: `snake_case` with descriptive prefixes (`check_`, `log_`, `get_`)

### Function Patterns
- Check functions return 0 (success), 1 (warning), 2 (critical)
- Use `report_issue` for consistent problem reporting
- Combine status codes: `check_something || status=1`
- Always validate command availability: `check_command "tool"`

### Configuration Management
- Support environment variable overrides: `${VAR:-default}`
- Load configuration files early in execution
- Validate configuration before running checks

### Adding New Monitoring Components
When implementing new monitoring functions, follow this pattern:

1. **Function Structure**: Return codes 0=success, 1=warning, 2=critical
2. **Error Reporting**: Use `report_issue "SEVERITY" "Component" "Message" "Recommendation" "Layer"`
3. **Configuration Access**: Use layer-specific config functions (e.g., `get_layer2_config_int`)
4. **Dependency Checks**: Always validate command availability with `check_command`
5. **Graceful Degradation**: Skip monitoring when dependencies are unavailable, don't fail

### Status Code Propagation
```bash
local status=0
check_component_health || status=1
check_another_component || status=1  # Don't overwrite higher severity
return $status
```

### Critical Implementation Patterns

**Configuration Loading**: Each layer (1-4) uses YAML configs with consistent loaders:
```bash
# Load config with dot notation: get_layer{N}_config "section.key"
source "./config/config-loader.sh"
load_layer_config "$config_file"
```

**k0s kubectl Integration**: Always use the helper for Kubernetes operations:
```bash
kubectl_cmd=$(get_k8s_kubectl)
$kubectl_cmd get nodes  # Automatically handles k0s vs standard kubectl
```

**Monitoring Function Template**: Each monitoring function should follow this pattern:
```bash
check_component() {
    local status=0
    
    # Check dependencies
    if ! check_command "required-tool"; then
        log_debug "Skipping component: required-tool not available"
        return 0  # Graceful degradation
    fi
    
    # Get configuration
    local warning_threshold=$(get_layer_config_int "component.warning")
    local critical_threshold=$(get_layer_config_int "component.critical")
    
    # Perform checks with threshold validation
    local current_value=$(get_current_value)
    check_threshold "$current_value" "$warning_threshold" "$critical_threshold" \
        "Component" "metric_name" "unit" "LayerN" || status=$?
    
    return $status
}
```

**MinIO Upload Integration Pattern**: When working with MinIO uploads, always remember:
```bash
# CRITICAL: MinIO uploads are LOG-ONLY (no JSON files)
upload_comprehensive_monitoring_results() {
    local json_content="$1"    # IGNORED - kept for API compatibility
    local debug_enabled="$2" 
    local log_content="$3"     # REQUIRED - must have log content
    
    # Always upload log files only, never JSON files
    if [[ -n "$log_content" ]]; then
        # Create and upload log file to MinIO
    else
        return 1  # Fail if no log content
    fi
}
```

## Layer 1 (Kubernetes) Specifics

### k0s Integration Requirements
- Always use `get_k8s_kubectl()` function for kubectl commands
- Check k0s service status before API calls
- Handle single-node deployment specifics (no leader elections, combined roles)
- Monitor k0s-specific certificate paths (`/var/lib/k0s/pki/`)

### Kubernetes Monitoring Modules
- **Control Plane** (`control-plane.sh`): API Server, etcd, Scheduler, Controller Manager
- **Worker Nodes** (`worker-node.sh`): Node conditions, Kubelet, Container Runtime
- **Pod Lifecycle** (`worker-node.sh`): Restarts, OOMKilled, CrashLoopBackOff detection
- **Networking** (`k8s-networking.sh`): Services, DNS, connectivity testing
- **Storage** (`k8s-storage.sh`): PVC/PV monitoring, StorageClass validation

### Configuration Structure
Layer 1 uses YAML configuration (`layers/layer1/config/k8s-thresholds.yaml`) with nested sections for each component. The configuration loader (`config-loader.sh`) provides helper functions:
- `get_k8s_config()`: Get string values
- `get_k8s_config_int()`: Get integer values  
- `get_k8s_config_bool()`: Get boolean values

## Layer 2 (Core Infrastructure Services) Specifics

### Storage Sub-Layer Monitoring
- **Ceph Cluster** (`ceph-monitoring.sh`): Health status (HEALTH_OK/WARN/ERR), OSD utilization, pool utilization, placement group status. Supports both traditional Ceph installations and Rook-managed clusters in Kubernetes.
- **Enhanced PV/PVC** (`pvc-monitoring.sh`): Capacity monitoring, provisioning timeouts, binding issues, performance events
- **CSI Drivers** (`csi-monitoring.sh`): Driver pod health, volume operations, timeouts, error rates. Supports Longhorn, Rook-Ceph (CephFS/RBD), and other CSI implementations with intelligent pod pattern matching.

### Network Sub-Layer Monitoring  
- **CoreDNS** (`coredns-monitoring.sh`): DNS resolution latency, error rates (NXDOMAIN/SERVFAIL), cache hit rates, Prometheus metrics integration
- **CNI Plugins** (`cni-monitoring.sh`): Plugin pod health, network connectivity, performance metrics, IP allocation, network policies
- **Ingress Controllers** (`ingress-monitoring.sh`): Controller health, resource validation, performance metrics, SSL certificate expiry

### Layer 2 Configuration Structure
Layer 2 uses comprehensive YAML configuration (`layers/layer2/config/infra-services-thresholds.yaml`) with storage and network sub-sections. The configuration loader (`config-loader.sh`) provides:
- `get_layer2_config()`: Get string values with dot notation
- `get_layer2_config_int()`: Get integer thresholds
- `get_layer2_config_float()`: Get float thresholds  
- `get_layer2_config_bool()`: Get boolean toggles

## Layer 3 (Middleware & Application Runtimes) Specifics

### Middleware Components Monitoring
- **Kafka** (`kafka-monitoring.sh`): Under-Replicated Partitions (URP), offline partitions, consumer lag, broker resources. Supports persistence checking for URP alerts.
- **Redis/Redis Dapr** (`redis-monitoring.sh`): Memory utilization, eviction rate monitoring (cache thrashing detection), replication health, persistence status (RDB/AOF).
- **Citus PostgreSQL** (`citus-monitoring.sh`): Replication lag, connection pool monitoring, query performance, lock contention detection.
- **Keycloak** (`keycloak-monitoring.sh`): Authentication latency, error rates, database connectivity, session management.
- **Debezium CDC** (`debezium-monitoring.sh`): Connector status monitoring, lag tracking, offset progress, error rate monitoring.
- **Dapr** (`dapr-monitoring.sh`): Sidecar health for critical applications, component binding monitoring, control plane health.

### Layer 3 Configuration Structure
Layer 3 uses comprehensive YAML configuration (`layers/layer3/config/middleware-thresholds.yaml`) with individual sections for each middleware component. The configuration loader (`config-loader.sh`) provides:
- `get_layer3_config()`: Get string values with dot notation
- `get_layer3_config_int()`: Get integer thresholds
- `get_layer3_config_float()`: Get float thresholds
- `get_layer3_config_bool()`: Get boolean toggles

### Middleware-Specific Usage Examples
```bash
# Run specific middleware components
./layers/layer3/middleware-health.sh --kafka -v
./layers/layer3/middleware-health.sh --redis --json
./layers/layer3/middleware-health.sh --dapr --verbose

# Test with component-specific configuration
KAFKA_MONITORING_ENABLED=false ./layers/layer3/middleware-health.sh --kafka
DAPR_CRITICAL_APPLICATIONS="order-service,payment-service" ./layers/layer3/middleware-health.sh --dapr
```

### Key Middleware Design Patterns
- **Persistence-Based Alerting**: URP alerts only trigger after persisting for configurable duration (5+ minutes by default)
- **Service Discovery**: Intelligent detection of middleware services in Kubernetes using configurable pod patterns
- **Graceful Degradation**: Skips monitoring when middleware services are not deployed, preventing false alerts
- **Critical Application Monitoring**: Special handling for critical applications in Dapr monitoring
- **Multi-Architecture Support**: Supports both traditional deployments and Kubernetes-managed middleware services

## Integration Points

### Alerting System
The framework integrates with existing k0s-monitoring alerting configuration (`/home/manage/k0s-monitoring/config.ini`) for:
- Telegram notifications
- Zulip integration  
- Alert cooldown management
- Multi-channel delivery

### JSON Output Schema
All layers produce consistent JSON with fields:
- `layer`: Monitoring layer identifier
- `severity`: WARNING or CRITICAL
- `component`: Component name
- `message`: Detailed issue description
- `recommendation`: Suggested action
- `timestamp`: ISO 8601 timestamp

### Dependency Management
Each layer has automated dependency installation:
- Layer 0: Standard Linux monitoring tools (sysstat, bc, etc.)
- Layer 1: Kubernetes tools (jq, yq v4, curl, openssl)
- Layer 2: Infrastructure service tools (jq, yq v4, curl, openssl, bc, dig, nmap, netcat-openbsd, ceph-common, mc, prometheus-node-exporter, Python packages: requests, prometheus-client)
- Layer 3: Middleware-specific tools (jq, yq v4, curl, openssl, bc, kcat/kafkacat, redis-cli, postgresql-client, Python packages: requests, prometheus-client)
- Automatic detection and installation of missing tools

## Testing Patterns

### Functional Testing
- Test individual monitoring functions in isolation
- Use debug mode (`-d`) for detailed execution tracing
- Validate configuration parsing with `--check` flag
- Test threshold overrides with environment variables

### Integration Testing  
- Verify layer orchestration through main script
- Test JSON output structure and completeness
- Validate alerting integration with k0s-monitoring
- Test dependency installation on clean systems

### Hybrid Environment Testing
- Test both traditional and Kubernetes-managed service detection
- Validate graceful degradation when services are not available
- Test CSI driver pod detection across different implementations
- Verify Ceph monitoring works with both traditional and Rook deployments

### Middleware Testing Patterns
- Test middleware service discovery with different pod naming patterns
- Validate persistence-based alerting (e.g., URP duration checks)
- Test component-specific monitoring flags (--kafka, --redis, etc.)
- Verify critical application monitoring for Dapr
- Test middleware configuration validation and threshold overrides

## Layer 4 (Applications & Business Logic) Specifics

### Microservices SLO/SLI Monitoring (Golden Signals)
- **Latency Monitoring** (`microservices-monitoring.sh`): p95 and p99 percentile tracking with configurable SLO thresholds. Key transactions have stricter thresholds (e.g., payment endpoints, authentication). Uses Prometheus histogram queries for accurate percentile calculations.
- **Traffic Monitoring** (`microservices-monitoring.sh`): Requests per second (RPS) monitoring with baseline comparison and traffic drop detection. Configurable warning/critical thresholds with percentage-based drop alerts.
- **Error Rate Monitoring** (`microservices-monitoring.sh`): HTTP error rate percentage calculation with SLO violation detection (default 1% critical threshold). Separate monitoring for critical 5xx errors requiring immediate attention.
- **Saturation Monitoring** (`microservices-monitoring.sh`): Thread pool, connection pool, memory, and CPU utilization monitoring. Prevents resource exhaustion through early warning thresholds.

### Application & Pod Health Monitoring
- **Readiness Probes** (`application-health.sh`): Pod readiness status monitoring with failure duration tracking. Alerts when pods stop receiving traffic due to failed readiness probes.
- **Liveness Probes** (`application-health.sh`): Pod restart monitoring due to liveness probe failures. Tracks restart patterns and CrashLoopBackOff detection with configurable time windows.
- **CPU Throttling** (`application-health.sh`): Monitors CPU throttling percentage over time. Alerts when applications are throttled beyond acceptable thresholds (default 25% warning, 50% critical).
- **Pod Restart Analysis** (`application-health.sh`): Comprehensive restart pattern analysis including OOMKilled detection, crash loop identification, and restart frequency monitoring.

### Data Integrity Monitoring
- **End-to-End Latency** (`data-integrity-monitoring.sh`): Kafka produce to database commit latency tracking. API to database write operation latency monitoring. Critical for data pipeline performance.
- **Data Consistency** (`data-integrity-monitoring.sh`): Cross-replica consistency validation, data discrepancy detection, and business logic integrity checks (e.g., order-customer relationship validation).
- **Message Processing** (`data-integrity-monitoring.sh`): Message acknowledgment vs. processing verification, dead letter queue monitoring, and processing timeout detection.
- **Replication Lag Monitoring** (`data-integrity-monitoring.sh`): Comprehensive replication lag tracking for Citus shards, PostgreSQL replicas, and MongoDB replica sets.

### Layer 4 Configuration Structure
Layer 4 uses comprehensive YAML configuration (`layers/layer4/config/applications-thresholds.yaml`) with three main sections: microservices, application_health, and data_integrity. The configuration loader (`config-loader.sh`) provides:
- `get_layer4_config()`: Get string values with dot notation
- `get_layer4_config_int()`: Get integer thresholds
- `get_layer4_config_float()`: Get float thresholds for SLO percentages
- `get_layer4_config_bool()`: Get boolean toggles

### Key Layer 4 Design Patterns
- **SLO-Driven Alerting**: All microservices monitoring is based on SLO violations rather than arbitrary thresholds. Error rate > 1% within 5 minutes triggers critical alerts.
- **Golden Signals Framework**: Implements Google SRE's four golden signals (latency, traffic, errors, saturation) with Prometheus metrics integration.
- **Business Logic Validation**: Includes application-specific data integrity checks (e.g., orphan order detection, incomplete transaction monitoring).
- **Kubernetes-Native Monitoring**: Deep integration with Kubernetes pod lifecycle, probe status, and resource utilization monitoring.
- **Component-Specific Flags**: Supports targeted monitoring with `--microservices`, `--app-health`, and `--data-integrity` flags for focused troubleshooting.

### Layer 4 Usage Examples
```bash
# Run specific Layer 4 components
./layers/layer4/applications-health.sh --microservices -v
./layers/layer4/applications-health.sh --app-health --json
./layers/layer4/applications-health.sh --data-integrity --verbose

# Test with component-specific configuration
LAYER4_MICROSERVICES_P99_WARNING=300 ./layers/layer4/applications-health.sh --microservices
LAYER4_APP_CPU_THROTTLING_WARNING=20 ./layers/layer4/applications-health.sh --app-health
```

### Application Health Testing Patterns
- Test SLO/SLI threshold validation with Prometheus query integration
- Validate pod discovery patterns across different Kubernetes namespaces
- Test CPU throttling detection and measurement accuracy
- Verify readiness/liveness probe failure detection and alerting
- Test data integrity checks with business logic validation
- Validate end-to-end latency measurement across different data pipelines

## Recent Improvements

### Ceph Monitoring Enhancements
- **Dual Architecture Support**: Automatically detects and monitors both traditional Ceph installations (`/etc/ceph/ceph.conf`) and Rook-managed Ceph clusters in Kubernetes
- **Intelligent Command Execution**: Uses `exec_ceph_command()` helper that routes commands through appropriate method (direct `ceph` CLI or `kubectl exec` into rook-ceph-tools pod)
- **Graceful Fallback**: Skips monitoring when neither traditional nor Rook-managed clusters are available, preventing false alerts

### CSI Driver Monitoring Improvements  
- **Pattern-Based Pod Detection**: Maps CSI driver names to actual pod naming patterns:
  - `driver.longhorn.io` → `longhorn-csi-plugin-*`, `csi-attacher-*longhorn*`, etc.
  - `rook-ceph.cephfs.csi.ceph.com` → `csi-cephfsplugin-*`, `csi-cephfsplugin-provisioner-*`
  - `rook-ceph.rbd.csi.ceph.com` → `csi-rbdplugin-*`, `csi-rbdplugin-provisioner-*`
- **Generic Fallback**: Provides fallback patterns for unknown CSI drivers
- **Comprehensive Health Monitoring**: Detects pod phases, restart counts, and provides appropriate warnings/critical alerts

### Layer 3: Middleware & Application Runtimes Implementation
- **Complete Middleware Layer**: Added comprehensive middleware monitoring as Layer 3, providing the foundation for application-level monitoring
- **Kafka Monitoring**: Advanced URP detection with persistence-based alerting, consumer lag tracking with growth detection, broker resource monitoring
- **Redis Monitoring**: Memory utilization with fragmentation detection, eviction rate monitoring for cache thrashing detection, replication health monitoring
- **Database Monitoring**: Citus PostgreSQL monitoring with replication lag, connection pool usage, query performance, and lock contention detection
- **Authentication Monitoring**: Keycloak monitoring with login latency, error rate tracking, and database connectivity checks
- **CDC Monitoring**: Debezium connector status monitoring, lag tracking, and offset progress validation
- **Application Framework**: Dapr sidecar monitoring for critical applications with component binding health checks
- **Intelligent Service Discovery**: Configurable pod patterns for different middleware deployments with graceful degradation when services are unavailable

### Layer 4: Applications & Business Logic Implementation
- **Complete 5-Layer Architecture**: Added comprehensive application and business logic monitoring as Layer 4, completing the full infrastructure-to-application monitoring stack
- **SLO/SLI Golden Signals**: Implementation of Google SRE's four golden signals (latency, traffic, errors, saturation) with Prometheus integration and configurable SLO thresholds
- **Application Health Monitoring**: Comprehensive Kubernetes pod health monitoring including readiness/liveness probes, CPU throttling detection, and restart pattern analysis
- **Data Integrity Validation**: End-to-end data pipeline monitoring, cross-replica consistency checks, and business logic validation with message processing verification
- **Key Transaction Monitoring**: Stricter SLO enforcement for critical business transactions (payments, authentication) with sub-500ms p99 latency requirements
- **SLO-Driven Alerting**: Alert thresholds based on actual SLO violations (1% error rate, 500ms p99 latency) rather than arbitrary infrastructure metrics
- **Business Logic Checks**: Application-specific data integrity validation including orphan order detection and incomplete transaction monitoring
- **Component-Specific Monitoring**: Targeted monitoring capabilities with `--microservices`, `--app-health`, and `--data-integrity` flags for focused troubleshooting

## Critical Implementation Notes

### Recent Breaking Change (v2.1+)
- **JSON File Uploads Removed**: The system NO LONGER creates or uploads JSON files to MinIO
- **Log-Only MinIO Upload**: `--upload-minio` flag now uploads ONLY log files in all modes
- **Console JSON Output**: `--json` flag still works for console output but never creates files
- **Backward Compatibility**: Previous JSON file upload behavior has been completely removed

### Script Requirements
- **Bash Version**: All scripts require `#!/bin/bash` and `set -euo pipefail`
- **Ubuntu Compatibility**: Designed for Ubuntu 22.04+ LTS
- **k0s Integration**: Native support for k0s v1.28+ with kubectl fallbacks
- **Defensive Programming**: Graceful degradation when tools/services unavailable

### Layer Integration Points
- **Main Orchestrator**: `health-monitor.sh` coordinates all layer execution
- **Shared Utilities**: `shared/utils.sh` provides common functions across layers
- **Status Codes**: Consistent 0/1/2 return codes (success/warning/critical)
- **JSON Output**: Structured output via `report_issue` function for automation
- **Dependency Management**: Each layer has automated installer in `install/` directory

### Configuration Architecture
- **Layer 0**: Bash configuration files (`config/*.conf`)
- **Layers 1-4**: YAML configuration with dot notation (`config/*.yaml`)
- **Environment Overrides**: All thresholds support `LAYER{N}_VAR=value` format
- **Validation**: `--check` flag validates configuration syntax and dependencies

### Monitoring Philosophy
- **Silent Success**: Only reports problems, never "all good" messages
- **SLO-Based**: Layer 4 uses actual business SLO violations, not arbitrary metrics
- **Hybrid Detection**: Intelligent detection of traditional vs. Kubernetes-managed services
- **Problem-Focused**: Each alert includes specific remediation recommendations

The framework provides complete monitoring coverage from bare metal infrastructure through to application-level SLOs and business logic validation across 5 architectural layers.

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
└── docs/MINIO_UPLOAD.md         # Complete documentation
```

### Usage Examples
```bash
# Basic upload with smart versioning
./upload-to-minio.sh

# Verbose upload with progress tracking  
./upload-to-minio.sh -v

# Debug mode for troubleshooting
./upload-to-minio.sh -d

# Validate configuration and connectivity
./upload-to-minio.sh --check

# Install required dependencies (AWS CLI, jq, etc.)
./upload-to-minio.sh --install-deps

# Use custom configuration file
./upload-to-minio.sh --config /path/to/custom.ini -v
```

### Integration with Health Monitoring
```bash
# Upload after successful health check
./health-monitor.sh --all && ./upload-to-minio.sh -v

# Automated daily backup via cron
0 2 * * * cd /home/manage/health-check && ./upload-to-minio.sh >/dev/null 2>&1
```

### Health Monitoring Results Upload
The framework includes integrated MinIO upload for real-time health monitoring results:

**File Structure in MinIO**:
```
monitoring/
└── {hostname-without-ip}/
    └── health-monitor-YYYYMMDD-HHMMSS.json
```

**Example**:
- Original hostname: `VM-REPLIKA-K8S-AK-PROD.168.63.129.16`
- Folder created: `monitoring/VM-REPLIKA-K8S-AK-PROD/`  
- File uploaded: `health-monitor-20250828-104933.json`

**Key Features**:
- **Clean folder names**: IP addresses automatically removed from hostnames
- **Simplified filenames**: Only timestamp included, no hostname duplication
- **UTC+7 timestamps**: All times in UTC+7 timezone (YYYYMMDD-HHMMSS format)
- **Automatic upload**: Triggered with `--upload-minio` flag
- **Log-Only Upload Mode**: 
  - All modes: Upload debug logs only (`health-monitor-YYYYMMDD-HHMMSS.log`)
  - No JSON files are ever uploaded to MinIO
- **Log content**: Comprehensive debug output with full execution traces

### Configuration
The MinIO system uses INI-format configuration in `config/minio.ini`:
- **MinIO Connection**: URL, credentials, bucket configuration
- **Smart Versioning**: Increment strategy (major/minor/patch), timestamp format  
- **Archive Settings**: Compression level, exclusion patterns, checksum options

### Testing
Comprehensive test suite with 100% line coverage:
```bash
# Run all MinIO tests (3 test suites)
./tests/minio/run-all-tests.sh

# Unit tests only (48 tests)
./tests/minio/test-minio-utils.sh

# Standard upload integration tests  
./tests/minio/test-upload.sh

# Health monitoring upload tests (44 tests - validates log-only uploads)
./tests/minio/test-health-monitoring-upload.sh
```

The system provides automated, versioned backups of the entire health monitoring framework with secure, encrypted uploads to MinIO S3 storage.