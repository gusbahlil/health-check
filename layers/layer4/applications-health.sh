#!/bin/bash

# Layer 4: Applications & Business Logic Health Monitor
# Main orchestrator for Layer 4 monitoring components

set -euo pipefail

# Get script directory and set paths
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
LAYER4_DIR="$SCRIPT_DIR"
ROOT_DIR="$(cd "$SCRIPT_DIR/../.." && pwd)"

# Source shared utilities and configuration
source "$ROOT_DIR/shared/utils.sh"
source "$LAYER4_DIR/config/config-loader.sh"

VERSION="2.0.0"
VERBOSE=false
DEBUG=false
JSON_OUTPUT=false
CHECK_ONLY=false
INSTALL_DEPS=false
MICROSERVICES_ONLY=false
APP_HEALTH_ONLY=false
DATA_INTEGRITY_ONLY=false

usage() {
    cat << EOF
Layer 4: Applications & Business Logic Health Monitor v${VERSION}

USAGE:
    $0 [OPTIONS]

OPTIONS:
    --microservices     Monitor microservices SLO/SLI only
    --app-health        Monitor application & pod health only
    --data-integrity    Monitor data integrity only
    --check             Check dependencies only (don't monitor)
    --install-deps      Install missing dependencies
    --json              Output results in JSON format
    -v, --verbose       Enable verbose output
    -d, --debug         Enable debug output
    -h, --help          Show this help message

DESCRIPTION:
    Layer 4 monitors Applications & Business Logic in Kubernetes:
    
    Microservices SLO/SLI (Golden Signals):
    - Latency: p95, p99 response times for key transactions
    - Traffic: Requests per second (RPS) monitoring
    - Errors: Error rate percentage tracking
    - Saturation: Thread pool utilization monitoring
    
    Application & Pod Health:
    - Readiness/Liveness probe status monitoring
    - CPU throttling detection and measurement
    - Pod restart analysis and trending
    
    Data Integrity:
    - End-to-end latency (Kafka produce to DB commit)
    - Cross-replica data consistency validation
    - Message acknowledgment vs processing verification
    - Citus shard replication lag monitoring

EXAMPLES:
    $0                          # Monitor all application services
    $0 --microservices -v       # Monitor SLO/SLI with verbose output
    $0 --app-health --json      # Monitor pod health with JSON output
    $0 --data-integrity -v      # Monitor data consistency
    $0 --check                  # Check dependencies
    $0 --install-deps -v        # Install missing dependencies

EXIT CODES:
    0 - All services healthy
    1 - Warning conditions detected
    2 - Critical conditions detected

EOF
}

parse_args() {
    while [[ $# -gt 0 ]]; do
        case $1 in
            --microservices)
                MICROSERVICES_ONLY=true
                shift
                ;;
            --app-health)
                APP_HEALTH_ONLY=true
                shift
                ;;
            --data-integrity)
                DATA_INTEGRITY_ONLY=true
                shift
                ;;
            -c|--check)
                CHECK_ONLY=true
                shift
                ;;
            --install-deps)
                INSTALL_DEPS=true
                shift
                ;;
            -j|--json)
                JSON_OUTPUT=true
                shift
                ;;
            -v|--verbose)
                VERBOSE=true
                LOG_LEVEL="VERBOSE"
                shift
                ;;
            -d|--debug)
                DEBUG=true
                VERBOSE=true
                LOG_LEVEL="DEBUG"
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

# Check Layer 4 dependencies
check_layer4_dependencies() {
    local deps_script="$LAYER4_DIR/install/applications-deps.sh"
    if [[ -x "$deps_script" ]]; then
        log_debug "Checking Layer 4 dependencies"
        "$deps_script" --check ${VERBOSE:+-v}
    else
        log_warning "Dependency check script not found: $deps_script"
        return 1
    fi
}

# Install Layer 4 dependencies
install_layer4_dependencies() {
    local deps_script="$LAYER4_DIR/install/applications-deps.sh"
    if [[ -x "$deps_script" ]]; then
        log_info "Installing Layer 4 dependencies"
        "$deps_script" --install ${VERBOSE:+-v}
    else
        log_error "Dependency installation script not found: $deps_script"
        return 1
    fi
}

# Monitor microservices SLO/SLI (Golden Signals)
monitor_microservices_sli() {
    local status=0
    
    log_verbose "Monitoring microservices SLO/SLI metrics"
    source "$LAYER4_DIR/lib/microservices-monitoring.sh"
    
    # Check latency metrics (p95, p99)
    check_service_latency || status=1
    
    # Check traffic metrics (RPS)
    check_service_traffic || status=1
    
    # Check error rates
    check_service_error_rates || status=1
    
    # Check saturation (thread pools)
    check_service_saturation || status=1
    
    return $status
}

# Monitor application and pod health
monitor_application_health() {
    local status=0
    
    log_verbose "Monitoring application and pod health"
    source "$LAYER4_DIR/lib/application-health.sh"
    
    # Check readiness probes
    check_readiness_probes || status=1
    
    # Check liveness probes  
    check_liveness_probes || status=1
    
    # Check CPU throttling
    check_cpu_throttling || status=1
    
    # Check pod restart patterns
    check_pod_restarts || status=1
    
    return $status
}

# Monitor data integrity
monitor_data_integrity() {
    local status=0
    
    log_verbose "Monitoring data integrity"
    source "$LAYER4_DIR/lib/data-integrity-monitoring.sh"
    
    # Check end-to-end latency
    check_end_to_end_latency || status=1
    
    # Check data consistency
    check_data_consistency || status=1
    
    # Check message processing
    check_message_processing || status=1
    
    # Check replication lag
    check_replication_lag || status=1
    
    return $status
}

# Main monitoring function for Layer 4
monitor_layer4_services() {
    local overall_status=0
    
    # Determine which components to monitor
    if [[ "$MICROSERVICES_ONLY" == true ]]; then
        monitor_microservices_sli || overall_status=1
    elif [[ "$APP_HEALTH_ONLY" == true ]]; then
        monitor_application_health || overall_status=1
    elif [[ "$DATA_INTEGRITY_ONLY" == true ]]; then
        monitor_data_integrity || overall_status=1
    else
        # Monitor all components
        log_verbose "=== Microservices SLO/SLI Monitoring ==="
        monitor_microservices_sli || overall_status=1
        
        log_verbose "=== Application & Pod Health Monitoring ==="
        monitor_application_health || overall_status=1
        
        log_verbose "=== Data Integrity Monitoring ==="
        monitor_data_integrity || overall_status=1
    fi
    
    # Output summary
    local issue_count=${ISSUE_COUNT:-0}
    if [[ "$issue_count" -eq 0 ]]; then
        log_verbose "Layer 4: All application services healthy"
    else
        log_verbose "Layer 4: Found $issue_count application issues"
    fi
    
    return $overall_status
}

# Output results based on format preference
output_results() {
    local exit_code=$1
    
    if [[ "$JSON_OUTPUT" == true ]]; then
        finalize_json_output
    fi
    
    return $exit_code
}

# Main function
main() {
    parse_args "$@"
    
    # Set log level based on flags
    if [[ "$DEBUG" == true ]]; then
        LOG_LEVEL="DEBUG"
    elif [[ "$VERBOSE" == true ]]; then
        LOG_LEVEL="VERBOSE"
    fi
    
    # Initialize issue counter
    ISSUE_COUNT=0
    
    log_debug "Layer 4: Applications & Business Logic Health Monitor started"
    log_debug "Script directory: ${LAYER4_DIR}"
    
    if [[ "$INSTALL_DEPS" == true ]]; then
        install_layer4_dependencies
        exit $?
    fi
    
    if [[ "$CHECK_ONLY" == true ]]; then
        check_layer4_dependencies
        exit $?
    fi
    
    # Load Layer 4 configuration
    load_layer4_config
    
    # Initialize JSON output if requested
    if [[ "$JSON_OUTPUT" == true ]]; then
        init_json_output
    fi
    
    # Run monitoring
    local exit_code=0
    monitor_layer4_services || exit_code=1
    
    # Output results and exit
    output_results $exit_code
    exit $exit_code
}

# Execute main function if script is run directly
if [[ "${BASH_SOURCE[0]}" == "${0}" ]]; then
    main "$@"
fi