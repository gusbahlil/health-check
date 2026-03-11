#!/bin/bash

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
SHARED_DIR="${SCRIPT_DIR}/shared"
LAYER0_DIR="${SCRIPT_DIR}/layers/layer0"
LAYER1_DIR="${SCRIPT_DIR}/layers/layer1"
LAYER2_DIR="${SCRIPT_DIR}/layers/layer2"
LAYER3_DIR="${SCRIPT_DIR}/layers/layer3"
LAYER4_DIR="${SCRIPT_DIR}/layers/layer4"

VERSION="2.0.0"
VERBOSE=false
DEBUG=false
CHECK_CONFIG=false
OUTPUT_JSON=false
LAYER=""
INSTALL_DEPS=false
UPLOAD_TO_MINIO=false
EXIT_CODE=0

source "${SHARED_DIR}/utils.sh"

usage() {
    cat << EOF
Layered Health Monitoring Framework v${VERSION}

USAGE:
    $0 [OPTIONS]

OPTIONS:
    --layer0            Run Layer 0 (Bare Metal/OS) monitoring only
    --layer1            Run Layer 1 (Kubernetes) monitoring only
    --layer2            Run Layer 2 (Core Infrastructure Services) monitoring only
    --layer3            Run Layer 3 (Middleware & Application Runtimes) monitoring only
    --layer4            Run Layer 4 (Applications & Business Logic) monitoring only
    -v, --verbose       Enable verbose output
    -d, --debug         Enable debug output
    -c, --check         Check configuration only
    -j, --json          Output in JSON format
    --install-deps      Install missing dependencies
    --upload-minio      Upload results to MinIO (monitoring bucket)
    -h, --help          Show this help message

DESCRIPTION:
    Multi-layered health monitoring system for bare metal and Kubernetes.
    
    Layer 0: Infrastructure (Bare Metal/VM/OS)
    - CPU, Memory, Storage, Network, System monitoring
    - Silent on success, reports problems only
    
    Layer 1: Platform (Kubernetes)
    - Control Plane: API Server, etcd, Scheduler, Controller Manager
    - Worker Nodes: Kubelet, Container Runtime, Pod monitoring
    - Networking: Services, Ingress, DNS monitoring
    - Storage: PVC/PV, StorageClass monitoring
    
    Layer 2: Core Infrastructure Services
    - Storage: Ceph cluster, MinIO, enhanced PV/PVC, CSI drivers
    - Network: CoreDNS, CNI plugins, Ingress Controllers
    
    Layer 3: Middleware & Application Runtimes
    - Kafka: URP, offline partitions, consumer lag, broker resources
    - Redis/Dapr: Memory, eviction, latency, replication, persistence
    - Citus: Replication lag, connections, queries, locks
    - Keycloak: Login latency, errors, DB connectivity
    - Debezium: Connector status, lag, offset progress
    - Dapr: Sidecar health, component bindings, actor performance
    
    Layer 4: Applications & Business Logic
    - Microservices SLO/SLI: Latency (p95, p99), Traffic (RPS), Error Rate (%), Saturation
    - Application & Pod Health: Readiness/Liveness probes, CPU throttling, restart patterns
    - Data Integrity: End-to-end latency, data consistency, message processing, replication lag
    
    Default behavior: Run all layers in sequence

EXAMPLES:
    $0                     # Run all layers
    $0 --layer0 -v         # Verbose bare metal monitoring only
    $0 --layer1 --json     # Kubernetes monitoring with JSON output
    $0 --layer2 --verbose  # Infrastructure services monitoring
    $0 --layer3 --verbose  # Middleware monitoring
    $0 --layer4 --verbose  # Applications & Business Logic monitoring
    $0 --install-deps      # Install missing dependencies
    $0 --check             # Validate all configurations
    $0 --upload-minio      # Run monitoring and upload results to MinIO

EOF
}

parse_args() {
    while [[ $# -gt 0 ]]; do
        case $1 in
            --layer0)
                LAYER="0"
                shift
                ;;
            --layer1)
                LAYER="1"
                shift
                ;;
            --layer2)
                LAYER="2"
                shift
                ;;
            --layer3)
                LAYER="3"
                shift
                ;;
            --layer4)
                LAYER="4"
                shift
                ;;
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
            --install-deps)
                INSTALL_DEPS=true
                shift
                ;;
            --upload-minio)
                UPLOAD_TO_MINIO=true
                OUTPUT_JSON=true  # Force JSON output for MinIO upload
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

check_layer_dependencies() {
    local layer="$1"
    log_debug "Checking dependencies for Layer $layer..."
    
    case "$layer" in
        "0")
            if [[ ! -x "${LAYER0_DIR}/install/install-deps.sh" ]]; then
                log_error "Layer 0 dependency installer not found"
                return 1
            fi
            
            if ! "${LAYER0_DIR}/install/install-deps.sh" --check; then
                log_info "Installing Layer 0 dependencies..."
                if ! "${LAYER0_DIR}/install/install-deps.sh" --install; then
                    log_error "Failed to install Layer 0 dependencies"
                    return 1
                fi
            fi
            ;;
        "1")
            if [[ ! -x "${LAYER1_DIR}/install/k8s-deps.sh" ]]; then
                log_error "Layer 1 dependency installer not found"
                return 1
            fi
            
            if ! "${LAYER1_DIR}/install/k8s-deps.sh" --check; then
                log_info "Installing Layer 1 dependencies..."
                if ! "${LAYER1_DIR}/install/k8s-deps.sh" --install; then
                    log_error "Failed to install Layer 1 dependencies"
                    return 1
                fi
            fi
            ;;
        "2")
            if [[ ! -x "${LAYER2_DIR}/install/infra-services-deps.sh" ]]; then
                log_error "Layer 2 dependency installer not found"
                return 1
            fi
            
            if ! "${LAYER2_DIR}/install/infra-services-deps.sh" --check; then
                log_info "Installing Layer 2 dependencies..."
                if ! "${LAYER2_DIR}/install/infra-services-deps.sh" --install; then
                    log_error "Failed to install Layer 2 dependencies"
                    return 1
                fi
            fi
            ;;
        "3")
            if [[ ! -x "${LAYER3_DIR}/install/middleware-deps.sh" ]]; then
                log_error "Layer 3 dependency installer not found"
                return 1
            fi
            
            if ! "${LAYER3_DIR}/install/middleware-deps.sh" --check; then
                log_info "Installing Layer 3 dependencies..."
                if ! "${LAYER3_DIR}/install/middleware-deps.sh" --install; then
                    log_error "Failed to install Layer 3 dependencies"
                    return 1
                fi
            fi
            ;;
        "4")
            if [[ ! -x "${LAYER4_DIR}/install/applications-deps.sh" ]]; then
                log_error "Layer 4 dependency installer not found"
                return 1
            fi
            
            if ! "${LAYER4_DIR}/install/applications-deps.sh" --check; then
                log_info "Installing Layer 4 dependencies..."
                if ! "${LAYER4_DIR}/install/applications-deps.sh" --install; then
                    log_error "Failed to install Layer 4 dependencies"
                    return 1
                fi
            fi
            ;;
    esac
    
    return 0
}

load_layer_configuration() {
    local layer="$1"
    log_debug "Loading configuration for Layer $layer..."
    
    case "$layer" in
        "0")
            if [[ -f "${LAYER0_DIR}/config/health-check.conf" ]]; then
                source "${LAYER0_DIR}/config/health-check.conf"
            fi
            if [[ -f "${LAYER0_DIR}/config/thresholds.conf" ]]; then
                source "${LAYER0_DIR}/config/thresholds.conf"
            fi
            ;;
        "1")
            if [[ -f "${LAYER1_DIR}/config/k8s-thresholds.yaml" ]]; then
                # YAML configuration will be loaded by the k8s monitoring script
                log_debug "Layer 1 YAML configuration available"
            fi
            ;;
        "2")
            if [[ -f "${LAYER2_DIR}/config/infra-services-thresholds.yaml" ]]; then
                # YAML configuration will be loaded by the infra services monitoring script
                log_debug "Layer 2 YAML configuration available"
            fi
            ;;
        "3")
            if [[ -f "${LAYER3_DIR}/config/middleware-thresholds.yaml" ]]; then
                # YAML configuration will be loaded by the middleware monitoring script
                log_debug "Layer 3 YAML configuration available"
            fi
            ;;
        "4")
            if [[ -f "${LAYER4_DIR}/config/applications-thresholds.yaml" ]]; then
                # YAML configuration will be loaded by the applications monitoring script
                log_debug "Layer 4 YAML configuration available"
            fi
            ;;
    esac
}

run_layer_monitoring() {
    local layer="$1"
    log_info "Running Layer $layer monitoring..."
    
    local layer_args=""
    if [[ "$VERBOSE" == true ]]; then
        layer_args="$layer_args -v"
    fi
    if [[ "$DEBUG" == true ]]; then
        layer_args="$layer_args -d"
    fi
    if [[ "$CHECK_CONFIG" == true ]]; then
        layer_args="$layer_args -c"
    fi
    if [[ "$OUTPUT_JSON" == true ]]; then
        layer_args="$layer_args -j"
    fi
    
    case "$layer" in
        "0")
            if ! "${LAYER0_DIR}/health-check.sh" $layer_args; then
                EXIT_CODE=1
            fi
            ;;
        "1")
            if ! "${LAYER1_DIR}/k8s-health.sh" $layer_args; then
                EXIT_CODE=1
            fi
            ;;
        "2")
            if ! "${LAYER2_DIR}/infra-services-health.sh" $layer_args; then
                EXIT_CODE=1
            fi
            ;;
        "3")
            if ! "${LAYER3_DIR}/middleware-health.sh" $layer_args; then
                EXIT_CODE=1
            fi
            ;;
        "4")
            if ! "${LAYER4_DIR}/applications-health.sh" $layer_args; then
                EXIT_CODE=1
            fi
            ;;
    esac
}

install_all_dependencies() {
    log_info "Installing dependencies for all layers..."
    
    local overall_status=0
    
    if ! check_layer_dependencies "0"; then
        log_error "Failed to install Layer 0 dependencies"
        overall_status=1
    fi
    
    if ! check_layer_dependencies "1"; then
        log_error "Failed to install Layer 1 dependencies"
        overall_status=1
    fi
    
    if ! check_layer_dependencies "2"; then
        log_error "Failed to install Layer 2 dependencies"
        overall_status=1
    fi
    
    if ! check_layer_dependencies "3"; then
        log_error "Failed to install Layer 3 dependencies"
        overall_status=1
    fi
    
    if ! check_layer_dependencies "4"; then
        log_error "Failed to install Layer 4 dependencies"
        overall_status=1
    fi
    
    if [[ $overall_status -eq 0 ]]; then
        log_info "All dependencies installed successfully"
    else
        log_error "Some dependencies failed to install"
    fi
    
    return $overall_status
}

check_all_configurations() {
    log_info "Checking configurations for all layers..."
    
    local overall_status=0
    
    # Check Layer 0 configuration
    load_layer_configuration "0"
    if [[ ! -f "${LAYER0_DIR}/health-check.sh" ]]; then
        log_error "Layer 0 monitoring script not found"
        overall_status=1
    fi
    
    # Check Layer 1 configuration
    load_layer_configuration "1"
    if [[ ! -f "${LAYER1_DIR}/k8s-health.sh" ]]; then
        log_error "Layer 1 monitoring script not found"
        overall_status=1
    fi
    
    # Check Layer 2 configuration
    load_layer_configuration "2"
    if [[ ! -f "${LAYER2_DIR}/infra-services-health.sh" ]]; then
        log_error "Layer 2 monitoring script not found"
        overall_status=1
    fi
    
    # Check Layer 3 configuration
    load_layer_configuration "3"
    if [[ ! -f "${LAYER3_DIR}/middleware-health.sh" ]]; then
        log_error "Layer 3 monitoring script not found"
        overall_status=1
    fi
    
    # Check Layer 4 configuration
    load_layer_configuration "4"
    if [[ ! -f "${LAYER4_DIR}/applications-health.sh" ]]; then
        log_error "Layer 4 monitoring script not found"
        overall_status=1
    fi
    
    if [[ $overall_status -eq 0 ]]; then
        log_info "All configurations are valid"
    else
        log_error "Configuration validation failed"
    fi
    
    return $overall_status
}

main() {
    parse_args "$@"
    
    log_debug "Layered Health Monitor started with PID: $$"
    log_debug "Script directory: ${SCRIPT_DIR}"
    
    # Set up comprehensive log capture for MinIO upload if requested
    local LOG_CAPTURE_FILE=""
    local COMPREHENSIVE_LOG_CONTENT=""
    if [[ "$UPLOAD_TO_MINIO" == true ]]; then
        LOG_CAPTURE_FILE="/tmp/health-monitor-capture-$$.log"
        
        # Start capturing all output to a log file
        exec > >(tee -a "$LOG_CAPTURE_FILE")
        exec 2> >(tee -a "$LOG_CAPTURE_FILE" >&2)
        
        log_debug "Started comprehensive log capture for MinIO upload: $LOG_CAPTURE_FILE"
    fi
    
    if [[ "$INSTALL_DEPS" == true ]]; then
        install_all_dependencies
        exit $?
    fi
    
    if [[ "$CHECK_CONFIG" == true ]]; then
        check_all_configurations
        exit $?
    fi
    
    # Determine which layers to run
    local layers_to_run=()
    if [[ -n "$LAYER" ]]; then
        layers_to_run=("$LAYER")
    else
        layers_to_run=("0" "1" "2" "3" "4")
    fi
    
    # Initialize JSON output if requested
    if [[ "$OUTPUT_JSON" == true ]]; then
        init_json_output
    fi
    
    # Load alert configuration from k0s-monitoring if available
    local k0s_monitoring_config="/home/manage/k0s-monitoring/config.ini"
    if [[ -f "$k0s_monitoring_config" ]]; then
        log_debug "Loading alerting configuration from k0s-monitoring"
        source "${SHARED_DIR}/alerting.sh"
        load_alert_config "$k0s_monitoring_config"
        
        # Override alert state and log file paths
        export ALERT_STATE_FILE="/home/manage/k0s-monitoring/logs/alert_state.json"
        export ALERT_LOG_FILE="/home/manage/k0s-monitoring/logs/alerts.log"
    fi
    
    # Run monitoring for each layer
    for layer in "${layers_to_run[@]}"; do
        log_verbose "=== Layer $layer Monitoring ==="
        
        check_layer_dependencies "$layer" || EXIT_CODE=1
        load_layer_configuration "$layer"
        run_layer_monitoring "$layer"
        
        log_verbose ""
    done
    
    # Finalize JSON output if requested (but not for MinIO upload)
    if [[ "$OUTPUT_JSON" == true ]] && [[ "$UPLOAD_TO_MINIO" != true ]]; then
        # Pass the appropriate layer name to finalize_json_output
        local layer_name="layer0"
        if [[ -n "$LAYER" ]]; then
            layer_name="layer$LAYER"
        else
            # For multiple layers, use a combined identifier
            layer_name="layers-$(IFS='-'; echo "${layers_to_run[*]}")"
        fi
        finalize_json_output "$layer_name"
    fi
    
    # Upload results to MinIO if requested
    if [[ "$UPLOAD_TO_MINIO" == true ]]; then
        log_info "Uploading comprehensive health monitoring results to MinIO..."
        
        local minio_upload_failed=false
        
        # Source MinIO utilities
        if [[ -f "${SHARED_DIR}/minio-utils.sh" ]]; then
            source "${SHARED_DIR}/minio-utils.sh"
        else
            log_error "MinIO utilities not found: ${SHARED_DIR}/minio-utils.sh"
            minio_upload_failed=true
        fi
        
        # Load MinIO configuration
        local minio_config="${SCRIPT_DIR}/config/minio.ini"
        if [[ -f "$minio_config" ]] && [[ "$minio_upload_failed" == false ]]; then
            if ! load_minio_config "$minio_config"; then
                log_error "Failed to load MinIO configuration"
                minio_upload_failed=true
            fi
        elif [[ "$minio_upload_failed" == false ]]; then
            log_error "MinIO configuration not found: $minio_config"
            minio_upload_failed=true
        fi
        
        # Upload results if configuration loaded successfully
        if [[ "$minio_upload_failed" == false ]]; then
            local upload_success=false
            
            log_debug "Preparing log file upload to MinIO (JSON files no longer uploaded)"
            
            # Read captured log content if available
            local log_content=""
            if [[ -f "$LOG_CAPTURE_FILE" ]]; then
                # Stop the output redirection to capture the log
                exec > /dev/tty
                exec 2> /dev/tty
                
                if log_content=$(cat "$LOG_CAPTURE_FILE" 2>/dev/null); then
                    log_debug "Successfully captured debug log content (${#log_content} characters)"
                else
                    log_warning "Failed to read captured log content"
                fi
            fi
            
            # Upload log file only (no JSON files)
            local debug_enabled="false"
            if [[ "${DEBUG:-false}" == true ]]; then
                debug_enabled="true"
            fi
            
            if upload_comprehensive_monitoring_results "" "$debug_enabled" "$log_content"; then
                log_info "Comprehensive health monitoring results uploaded successfully to MinIO"
                upload_success=true
            else
                log_error "Failed to upload comprehensive monitoring results to MinIO"
                EXIT_CODE=1
            fi
            
            # Clean up remaining temporary files
            if [[ -f "$LOG_CAPTURE_FILE" ]]; then
                rm -f "$LOG_CAPTURE_FILE" 2>/dev/null || true
                log_debug "Log capture file cleaned up: $LOG_CAPTURE_FILE"
            fi
        else
            log_error "MinIO upload configuration failed, skipping upload"
            EXIT_CODE=1
        fi
    fi
    
    if [[ "$EXIT_CODE" -eq 0 ]]; then
        log_verbose "All health checks passed"
    else
        log_debug "Health checks completed with issues (exit code: ${EXIT_CODE})"
    fi
    
    exit "$EXIT_CODE"
}

if [[ "${BASH_SOURCE[0]}" == "${0}" ]]; then
    main "$@"
fi