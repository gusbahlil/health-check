# Layer 1: Kubernetes Platform Monitoring

Comprehensive Kubernetes health monitoring designed specifically for k0s single-node deployments with controller+worker combined roles.

## Overview

Layer 1 provides deep monitoring of Kubernetes cluster components, ensuring optimal performance and early detection of issues that could impact workloads and cluster stability.

### Key Features

- **Control Plane Monitoring**: API Server, etcd, Scheduler, Controller Manager
- **Worker Node Health**: Node conditions, Kubelet, Container Runtime
- **Pod Lifecycle Management**: Restart tracking, OOMKilled detection, CrashLoopBackOff monitoring
- **Networking Health**: Service endpoints, DNS functionality, connectivity testing
- **Storage Monitoring**: PVC/PV status, StorageClass validation, provisioning health
- **Certificate Monitoring**: Automatic expiration detection and alerting
- **k0s Integration**: Native support for k0s kubectl commands and architecture

## Components Monitored

### 1. Control Plane Components

#### API Server
- **Request Latency**: Monitors p95/p99 response times
- **Error Rates**: Tracks 4xx/5xx HTTP responses
- **Connectivity**: Validates cluster API accessibility
- **Health Endpoints**: Checks readiness and liveness

**Default Thresholds:**
- Warning: >500ms latency or >1% error rate
- Critical: >1000ms latency or >2% error rate

#### etcd
- **Commit Duration**: Monitors transaction commit times
- **Database Size**: Tracks etcd database growth
- **Leader Changes**: Detects leadership instability
- **fsync Latency**: Storage backend performance

**Default Thresholds:**
- Warning: >25ms commit duration
- Critical: >50ms commit duration

#### Scheduler
- **Pending Pods**: Counts unschedulable pods
- **Scheduling Failures**: Tracks failed scheduling attempts
- **Scheduling Latency**: Measures decision times

**Default Thresholds:**
- Warning: >5 pending pods
- Critical: >10 pending pods

#### Controller Manager
- **Controller Sync Errors**: Monitors reconciliation failures
- **Work Queue Depth**: Tracks backlog of work items
- **Controller Lag**: Measures processing delays

### 2. Worker Node Components

#### Node Status
- **Ready Condition**: Monitors node readiness state
- **Pressure Conditions**: Memory, Disk, PID pressure detection
- **Resource Usage**: CPU and memory utilization tracking
- **Taints and Labels**: Configuration validation

**Monitored Conditions:**
- `Ready`: Node operational status
- `MemoryPressure`: Available memory low
- `DiskPressure`: Disk space critically low
- `PIDPressure`: Too many processes running

#### Kubelet Health
- **Operation Duration**: API call response times
- **Sync Errors**: Pod synchronization failures
- **Pod Lifecycle Events**: Container start/stop monitoring

#### Container Runtime (containerd)
- **Process Health**: Runtime daemon status
- **Socket Connectivity**: CRI socket availability
- **Image Pull Performance**: Container image retrieval times
- **Runtime Operations**: Container create/start/stop latency

### 3. Pod Monitoring

#### Restart Tracking
- **Restart Counts**: Per-pod restart frequency
- **Restart Reasons**: Failure cause identification
- **Backoff Analysis**: CrashLoopBackOff detection

#### Resource Issues
- **OOMKilled Events**: Out-of-memory terminations
- **CPU Throttling**: Resource limit enforcement
- **Memory Pressure**: Container memory usage

#### Lifecycle States
- **Pending Duration**: Time spent in pending state
- **Running Stability**: Continuous operation tracking
- **Termination Events**: Graceful vs. forced shutdowns

### 4. Networking

#### Service Health
- **Endpoint Availability**: Service backend readiness
- **Load Balancing**: Traffic distribution validation
- **Service Discovery**: DNS resolution functionality

#### DNS Monitoring
- **CoreDNS Status**: DNS pod health
- **Resolution Testing**: Live DNS query validation
- **Cache Performance**: DNS response times

#### Connectivity Testing
- **Pod-to-Pod**: Inter-pod network validation
- **Pod-to-Service**: Service network validation
- **External Connectivity**: Internet access validation

### 5. Storage

#### Persistent Volumes
- **Status Monitoring**: Available, Bound, Released, Failed states
- **Capacity Tracking**: Storage utilization
- **Performance Metrics**: I/O latency and throughput

#### Persistent Volume Claims
- **Binding Status**: PVC to PV association
- **Pending Analysis**: Provisioning failures
- **Access Mode Validation**: ReadWriteOnce, ReadOnlyMany checks

#### Storage Classes
- **Provisioner Health**: Dynamic provisioning status
- **Default Configuration**: Default storage class presence
- **Parameter Validation**: Storage class configuration

### 6. Certificate Management

#### Certificate Types Monitored
- **API Server Certificates**: Server authentication
- **Client Certificates**: kubectl authentication
- **Kubelet Certificates**: Node authentication
- **etcd Certificates**: Internal cluster communication

**Default Thresholds:**
- Warning: 30 days until expiry
- Critical: 7 days until expiry

## Configuration

### Threshold Configuration

Edit `layers/layer1/config/k8s-thresholds.yaml`:

```yaml
# API Server Configuration
api_server:
  latency_warning_ms: 500      # Response time warning threshold
  latency_critical_ms: 1000    # Response time critical threshold
  error_rate_warning: 1.0      # Error rate warning (percentage)
  error_rate_critical: 2.0     # Error rate critical (percentage)
  health_check_warning_s: 2    # Health check timeout warning
  health_check_critical_s: 5   # Health check timeout critical

# etcd Configuration
etcd:
  commit_duration_warning_ms: 25   # Transaction commit warning
  commit_duration_critical_ms: 50  # Transaction commit critical
  db_size_warning_mb: 2048         # Database size warning (MB)
  db_size_critical_mb: 4096        # Database size critical (MB)

# Scheduler Configuration
scheduler:
  pending_pods_warning: 5          # Pending pods warning count
  pending_pods_critical: 10        # Pending pods critical count
  scheduling_failure_rate_warning: 2.0    # Failure rate warning (%)
  scheduling_failure_rate_critical: 5.0   # Failure rate critical (%)

# Node Configuration
nodes:
  not_ready_warning_s: 300         # Node NotReady warning (seconds)
  not_ready_critical_s: 600        # Node NotReady critical (seconds)
  cpu_usage_warning: 70            # CPU usage warning (%)
  cpu_usage_critical: 90           # CPU usage critical (%)
  memory_usage_warning: 80         # Memory usage warning (%)
  memory_usage_critical: 95        # Memory usage critical (%)

# Pod Configuration
pods:
  restart_count_warning: 5         # Pod restart warning count
  restart_count_critical: 10       # Pod restart critical count
  oom_detection_enabled: true      # Enable OOM detection
  cpu_throttling_warning: 10       # CPU throttling warning (%)
  cpu_throttling_critical: 25      # CPU throttling critical (%)

# Storage Configuration
storage:
  pvc_pending_warning_s: 300       # PVC pending warning (seconds)
  pvc_pending_critical_s: 600      # PVC pending critical (seconds)
  pv_failed_detection: true        # Enable PV failure detection
  storage_class_unavailable_warning: true  # Alert on missing storage classes

# Certificate Configuration
certificates:
  expiry_warning_days: 30          # Certificate expiry warning (days)
  expiry_critical_days: 7          # Certificate expiry critical (days)
  renewal_threshold_days: 60       # Renewal recommendation threshold

# Network Configuration
networking:
  dns_resolution_warning_s: 5      # DNS resolution timeout warning
  dns_resolution_critical_s: 15    # DNS resolution timeout critical
  connectivity_warning_s: 10       # Network connectivity warning
  connectivity_critical_s: 30      # Network connectivity critical
```

### Environment Overrides

```bash
# Override configuration file location
export K8S_CONFIG_FILE=/path/to/custom-config.yaml
./layers/layer1/k8s-health.sh

# Override specific kubectl command (if not using k0s)
export KUBECTL_CMD="kubectl --kubeconfig=/path/to/config"
./layers/layer1/k8s-health.sh
```

## Usage Examples

### Basic Monitoring

```bash
# Run Kubernetes monitoring only
./health-monitor.sh --layer1

# Verbose output with configuration details
./health-monitor.sh --layer1 -v

# JSON output for automation
./health-monitor.sh --layer1 --json
```

### Configuration Management

```bash
# Validate configuration
./layers/layer1/k8s-health.sh --check

# Check with verbose configuration details
./layers/layer1/k8s-health.sh --check -v

# Test with custom configuration
K8S_CONFIG_FILE=/tmp/test-config.yaml ./layers/layer1/k8s-health.sh --check
```

### Dependency Management

```bash
# Check required tools
./layers/layer1/install/k8s-deps.sh --check

# Install missing dependencies
./layers/layer1/install/k8s-deps.sh --install

# Verbose dependency check
./layers/layer1/install/k8s-deps.sh --check -v
```

## Alert Scenarios

### Critical Alerts

#### API Server Unreachable
```
[CRITICAL] API Server: Cannot connect to Kubernetes API Server
→ Recommendation: Check API Server status and network connectivity
```

**Causes:**
- k0s service stopped
- Network connectivity issues  
- Certificate problems
- Resource exhaustion

**Resolution:**
```bash
# Check k0s service status
systemctl status k0s

# Check k0s logs
journalctl -u k0s -f

# Test API server manually
sudo k0s kubectl get nodes

# Check system resources
df -h
free -h
```

#### Certificate Expiration
```
[CRITICAL] Certificates: Certificate expires in 5 days
→ Recommendation: Renew certificate immediately
```

**Causes:**
- Certificates nearing expiration
- Automatic renewal failed
- Clock synchronization issues

**Resolution:**
```bash
# Check certificate status
sudo k0s kubectl get csr

# Renew certificates (k0s specific)
sudo k0s reset
# Reconfigure k0s with new certificates

# Check system time
timedatectl status
```

### Warning Alerts

#### High Pod Restart Rate
```
[WARNING] Pod Monitoring: Found 7 pods with >5 restarts
→ Recommendation: Monitor pod health closely
```

**Investigation:**
```bash
# Identify problematic pods
sudo k0s kubectl get pods --all-namespaces --sort-by='.status.containerStatuses[0].restartCount' | tail -10

# Check specific pod details
sudo k0s kubectl describe pod <pod-name> -n <namespace>

# Review pod logs
sudo k0s kubectl logs <pod-name> -n <namespace> --previous
```

#### Pending Pods
```
[WARNING] Scheduler: Pending pods count is 8 (threshold: 5)
→ Recommendation: Monitor closely
```

**Investigation:**
```bash
# List pending pods
sudo k0s kubectl get pods --all-namespaces --field-selector=status.phase=Pending

# Check scheduling failures
sudo k0s kubectl describe pod <pending-pod> -n <namespace>

# Check node resources
sudo k0s kubectl top nodes
sudo k0s kubectl describe nodes
```

## Integration with k0s

### k0s-Specific Features

#### Command Integration
The monitoring system automatically detects k0s and uses appropriate commands:

```bash
# Automatic k0s detection
if command -v k0s &> /dev/null; then
    KUBECTL_CMD="sudo k0s kubectl"
else
    KUBECTL_CMD="kubectl"
fi
```

#### Configuration Paths
Monitors k0s-specific certificate locations:

```bash
# k0s certificate directory
/var/lib/k0s/pki/
├── apiserver.crt
├── apiserver-kubelet-client.crt
├── etcd/ca.crt
└── etcd/server.crt
```

#### Service Integration
Integrates with k0s systemd service:

```bash
# Check k0s service health
systemctl is-active k0s

# Monitor k0s service logs
journalctl -u k0s --since "1 hour ago"
```

### Single-Node Considerations

#### Resource Monitoring
Adapted thresholds for single-node deployments:

- **CPU**: Accounts for both control plane and workload resources
- **Memory**: Monitors combined usage of system and workloads  
- **Storage**: Single storage backend for all components
- **Network**: Simplified networking model

#### Component Expectations
Adjusted expectations for single-node architecture:

- **etcd**: Single-member cluster (no leader elections)
- **Scheduler**: Single scheduler instance
- **Controller Manager**: Single controller instance
- **Kubelet**: Combined control plane and worker functionality

## Troubleshooting

### Common Issues

#### 1. kubectl Access Problems

**Symptoms:**
```
[CRITICAL] API Server: Cannot access kubectl command
```

**Resolution:**
```bash
# Verify k0s installation
sudo k0s version

# Check k0s service
systemctl status k0s

# Test kubectl access
sudo k0s kubectl version

# Check kubeconfig
ls -la ~/.kube/config
ls -la /home/manage/k0s/kubeconfig
```

#### 2. High Resource Usage Alerts

**Symptoms:**
```
[WARNING] Worker Node: Node vm-replika-k8s-ak-prod CPU usage is 85% (threshold: 70%)
```

**Resolution:**
```bash
# Check resource usage
sudo k0s kubectl top nodes
sudo k0s kubectl top pods --all-namespaces

# Identify resource-heavy pods
sudo k0s kubectl get pods --all-namespaces -o custom-columns=NAME:.metadata.name,CPU:.spec.containers[*].resources.requests.cpu,MEMORY:.spec.containers[*].resources.requests.memory

# Check for resource limits
sudo k0s kubectl describe nodes | grep -A 10 "Allocated resources"
```

#### 3. Network Connectivity Issues

**Symptoms:**
```
[WARNING] Networking: DNS resolution test timed out
```

**Resolution:**
```bash
# Check CoreDNS status
sudo k0s kubectl get pods -n kube-system -l k8s-app=kube-dns

# Test DNS resolution manually
sudo k0s kubectl run test-dns --image=busybox:1.35 --rm -it -- nslookup kubernetes.default.svc.cluster.local

# Check network policies
sudo k0s kubectl get networkpolicies --all-namespaces

# Verify service endpoints
sudo k0s kubectl get endpoints --all-namespaces
```

### Debug Mode

Enable detailed logging for troubleshooting:

```bash
# Enable debug mode
./layers/layer1/k8s-health.sh -d

# Check specific component
DEBUG=true ./layers/layer1/k8s-health.sh -v

# Test individual monitoring functions
source layers/layer1/lib/control-plane.sh
check_api_server_health
```

### Performance Tuning

#### Timeout Adjustments
For slower systems, adjust timeouts in configuration:

```yaml
kubernetes:
  api_timeout: 15          # Increase API timeout
  max_retries: 5           # Increase retry attempts
  retry_delay_s: 5         # Increase delay between retries

intervals:
  api_server_check_interval: 60   # Reduce check frequency
  etcd_check_interval: 120
  certificate_check_interval: 7200
```

#### Resource Limits
Limit monitoring scope for better performance:

```yaml
kubernetes:
  max_pods_per_check: 500      # Limit pod checks
  max_events_per_check: 100    # Limit event analysis
```

---

This comprehensive guide covers all aspects of Layer 1 Kubernetes monitoring, providing the information needed to effectively monitor and maintain k0s cluster health.