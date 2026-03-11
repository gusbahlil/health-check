#!/bin/bash

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
SHARED_DIR="${SCRIPT_DIR}/../../shared"
LIB_DIR="${SCRIPT_DIR}/lib"
CONFIG_DIR="${SCRIPT_DIR}/config"
INSTALL_DIR="${SCRIPT_DIR}/install"

VERSION="2.0.0"
VERBOSE=false
DEBUG=false
CHECK_CONFIG=false
OUTPUT_JSON=false
EXIT_CODE=0

source "${SHARED_DIR}/utils.sh"
source "${SHARED_DIR}/alerting.sh"
source "${CONFIG_DIR}/config-loader.sh"

usage() {
    cat << EOF
Kubernetes Health Monitor (Layer 1) v${VERSION}

USAGE:
    $0 [OPTIONS]

OPTIONS:
    -v, --verbose       Enable verbose output
    -d, --debug         Enable debug output
    -c, --check         Check configuration only
    -j, --json          Output in JSON format
    -h, --help          Show this help message

DESCRIPTION:
    Comprehensive Kubernetes cluster health monitoring for k0s single-node deployments.
    
    Monitors:
    - Control Plane: API Server, etcd, Scheduler, Controller Manager
    - Worker Nodes: Node status, Kubelet, Container Runtime
    - Pod Lifecycle: Restarts, OOMKilled, CrashLoopBackOff detection
    - Networking: Services, DNS, Connectivity
    - Storage: PV/PVC, StorageClasses, Volume Attachments
    - Certificates: Expiration monitoring
    
    Exit Codes:
    - 0: All health checks passed
    - 1: Issues detected (warnings or critical)

EXAMPLES:
    $0                  # Run all Kubernetes health checks
    $0 -v               # Run with verbose output
    $0 -j               # Output results in JSON format
    $0 -c               # Validate configuration only

EOF
}

parse_args() {
    while [[ $# -gt 0 ]]; do
        case $1 in
            -v|--verbose)
                VERBOSE=true
                shift
                ;;
            -d|--debug)
                DEBUG=true
                VERBOSE=true
                shift
                ;;
            -c|--check)
                CHECK_CONFIG=true
                shift
                ;;
            -j|--json)
                OUTPUT_JSON=true
                shift
                ;;
            -h|--help)
                usage
                exit 0
                ;;
            *)
                echo "Unknown option: $1" >&2
                usage
                exit 1
                ;;
        esac
    done
}

check_dependencies() {
    log_debug "Checking Layer 1 dependencies..."
    
    if [[ ! -x "${INSTALL_DIR}/k8s-deps.sh" ]]; then
        log_error "Kubernetes dependency installer not found"
        return 1
    fi
    
    if ! "${INSTALL_DIR}/k8s-deps.sh" --check; then
        log_info "Installing missing Kubernetes dependencies..."
        if ! "${INSTALL_DIR}/k8s-deps.sh" --install; then
            log_error "Failed to install Kubernetes dependencies"
            return 1
        fi
    fi
    
    return 0
}

load_configuration() {
    log_debug "Loading Kubernetes configuration..."
    
    # Load configuration using the config loader
    if ! load_k8s_config; then
        log_error "Failed to load Kubernetes configuration"
        return 1
    fi
    
    # Validate configuration
    if ! validate_k8s_config; then
        log_error "Kubernetes configuration validation failed"
        return 1
    fi
    
    # Show configuration summary if verbose
    show_k8s_config_summary
    
    return 0
}

run_kubernetes_health_checks() {
    local issues_found=false
    
    log_info "Starting Kubernetes cluster health checks..."
    
    # Initialize JSON output if requested
    if [[ "$OUTPUT_JSON" == true ]]; then
        init_json_output
    fi
    
    # Source all monitoring modules
    source "${LIB_DIR}/control-plane.sh"
    source "${LIB_DIR}/worker-node.sh"
    source "${LIB_DIR}/k8s-networking.sh"
    source "${LIB_DIR}/k8s-storage.sh"
    
    # Run Control Plane checks
    log_verbose "=== Control Plane Health ==="
    if ! check_control_plane_health; then
        EXIT_CODE=1
        issues_found=true
    fi
    
    # Run Worker Node checks
    log_verbose "=== Worker Node Health ==="
    if ! check_worker_node_health; then
        EXIT_CODE=1
        issues_found=true
    fi
    
    # Run Networking checks
    log_verbose "=== Networking Health ==="
    if ! check_k8s_networking_health; then
        EXIT_CODE=1
        issues_found=true
    fi
    
    # Run Storage checks
    log_verbose "=== Storage Health ==="
    if ! check_k8s_storage_health; then
        EXIT_CODE=1
        issues_found=true
    fi
    
    # Process alerts if enabled
    process_layer_alerts "Layer 1 (Kubernetes)"
    
    # Finalize JSON output if requested
    if [[ "$OUTPUT_JSON" == true ]]; then
        finalize_json_output
    fi
    
    return $EXIT_CODE
}

show_health_summary() {
    if [[ "${VERBOSE:-false}" != "true" ]]; then
        return 0
    fi
    
    echo ""
    echo "=== Kubernetes Health Summary ==="
    
    if [[ $EXIT_CODE -eq 0 ]]; then
        echo "✓ All Kubernetes health checks passed"
    else
        echo "⚠ Issues detected in Kubernetes cluster"
        
        if [[ $ISSUE_COUNT -gt 0 ]]; then
            echo "  Total issues found: $ISSUE_COUNT"
            
            # Count by severity
            local critical_count=0
            local warning_count=0
            
            for ((i=0; i<ISSUE_COUNT; i++)); do
                local issue="${ISSUES[$i]}"
                if echo "$issue" | grep -q '"severity":"CRITICAL"'; then
                    ((critical_count++))
                elif echo "$issue" | grep -q '"severity":"WARNING"'; then
                    ((warning_count++))
                fi
            done
            
            if [[ $critical_count -gt 0 ]]; then
                echo "  Critical issues: $critical_count"
            fi
            if [[ $warning_count -gt 0 ]]; then
                echo "  Warning issues: $warning_count"
            fi
        fi
    fi
    
    echo ""
    echo "Components checked:"
    echo "  ✓ Control Plane (API Server, etcd, Scheduler, Controller Manager)"
    echo "  ✓ Worker Nodes (Node status, Kubelet, Container Runtime)"
    echo "  ✓ Pod Monitoring (Restarts, OOMKilled, CrashLoopBackOff)"
    echo "  ✓ Networking (Services, DNS, Connectivity)"
    echo "  ✓ Storage (PV/PVC, StorageClasses, Volumes)"
    echo "  ✓ Certificates (Expiration monitoring)"
    
    echo ""
}

check_cluster_accessibility() {
    log_debug "Verifying cluster accessibility..."
    
    local kubectl_cmd
    if ! kubectl_cmd=$(get_k8s_kubectl); then
        report_issue "CRITICAL" "Cluster Access" "Cannot access kubectl command" "Install and configure kubectl or k0s" "layer1"
        return 2
    fi
    
    # Test basic cluster access
    if ! $kubectl_cmd cluster-info &>/dev/null; then
        report_issue "CRITICAL" "Cluster Access" "Cannot connect to Kubernetes cluster" "Check cluster status and connectivity" "layer1"
        return 2
    fi
    
    log_debug "Cluster accessibility verified"
    return 0
}

main() {
    parse_args "$@"
    
    log_debug "Kubernetes Health Monitor started with PID: $$"
    log_debug "Script directory: ${SCRIPT_DIR}"
    
    if [[ "$CHECK_CONFIG" == true ]]; then
        log_info "Checking Kubernetes configuration..."
        if load_configuration; then
            log_info "Kubernetes configuration is valid"
            exit 0
        else
            log_error "Kubernetes configuration check failed"
            exit 1
        fi
    fi
    
    # Check dependencies
    if ! check_dependencies; then
        log_error "Dependency check failed"
        exit 1
    fi
    
    # Load configuration
    if ! load_configuration; then
        log_error "Configuration loading failed"
        exit 1
    fi
    
    # Load alert configuration if available
    local k0s_monitoring_config="/home/manage/k0s-monitoring/config.ini"
    if [[ -f "$k0s_monitoring_config" ]]; then
        log_debug "Loading alerting configuration from k0s-monitoring"
        load_alert_config "$k0s_monitoring_config"
        
        # Override alert state and log file paths
        export ALERT_STATE_FILE="/home/manage/k0s-monitoring/logs/alert_state.json"
        export ALERT_LOG_FILE="/home/manage/k0s-monitoring/logs/alerts.log"
    fi
    
    # Check cluster accessibility first
    if ! check_cluster_accessibility; then
        exit 2
    fi
    
    # Run health checks
    run_kubernetes_health_checks
    
    # Show summary
    show_health_summary
    
    if [[ "$EXIT_CODE" -eq 0 ]]; then
        log_verbose "All Kubernetes health checks passed"
    else
        log_debug "Kubernetes health checks completed with issues (exit code: ${EXIT_CODE})"
    fi
    
    exit "$EXIT_CODE"
}

if [[ "${BASH_SOURCE[0]}" == "${0}" ]]; then
    main "$@"
fi