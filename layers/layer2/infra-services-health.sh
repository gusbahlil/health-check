#!/bin/bash

# Layer 2: Core Infrastructure Services Health Monitor
# Main orchestrator for Layer 2 monitoring components

set -euo pipefail

# Get script directory and set paths
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
LAYER2_DIR="$SCRIPT_DIR"
ROOT_DIR="$(cd "$SCRIPT_DIR/../.." && pwd)"

# Source shared utilities and configuration
source "$ROOT_DIR/shared/utils.sh"
source "$LAYER2_DIR/config/config-loader.sh"

VERSION="2.0.0"
VERBOSE=false
DEBUG=false
JSON_OUTPUT=false
CHECK_ONLY=false
INSTALL_DEPS=false
STORAGE_ONLY=false
NETWORK_ONLY=false

usage() {
    cat << EOF
Layer 2: Core Infrastructure Services Health Monitor v${VERSION}

USAGE:
    $0 [OPTIONS]

OPTIONS:
    --storage           Monitor storage sub-layer only (Ceph, MinIO, PV/PVC, CSI)
    --network           Monitor network sub-layer only (CoreDNS, CNI, Ingress)
    --check             Check dependencies only (don't monitor)
    --install-deps      Install missing dependencies
    --json              Output results in JSON format
    -v, --verbose       Enable verbose output
    -d, --debug         Enable debug output
    -h, --help          Show this help message

DESCRIPTION:
    Layer 2 monitors Core Infrastructure Services with two sub-layers:
    
    Storage Sub-Layer:
    - Ceph cluster health and utilization monitoring
    - MinIO service monitoring and performance
    - Enhanced PV/PVC capacity and provisioning monitoring
    - CSI driver health and operation monitoring
    
    Network Sub-Layer:
    - CoreDNS monitoring with advanced DNS metrics
    - CNI plugin monitoring and network performance
    - Ingress Controller monitoring and SSL certificate checks

EXAMPLES:
    $0                      # Monitor all infrastructure services
    $0 --storage -v         # Monitor storage sub-layer with verbose output
    $0 --network --json     # Monitor network sub-layer with JSON output
    $0 --check              # Check dependencies
    $0 --install-deps -v    # Install missing dependencies

EXIT CODES:
    0 - All services healthy
    1 - Warning conditions detected
    2 - Critical conditions detected

EOF
}

parse_args() {
    while [[ $# -gt 0 ]]; do
        case $1 in
            --storage)
                STORAGE_ONLY=true
                shift
                ;;
            --network)
                NETWORK_ONLY=true
                shift
                ;;
            --check)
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
                shift
                ;;
            -d|--debug)
                DEBUG=true
                VERBOSE=true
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
    
    # Validate mutually exclusive options
    if [[ "$STORAGE_ONLY" == "true" && "$NETWORK_ONLY" == "true" ]]; then
        echo "Error: --storage and --network options are mutually exclusive" >&2
        exit 1
    fi
}

check_layer2_dependencies() {
    log_info "Checking Layer 2 dependencies..."
    
    local deps_script="$LAYER2_DIR/install/infra-services-deps.sh"
    
    if [[ ! -x "$deps_script" ]]; then
        log_error "Dependencies script not found or not executable: $deps_script"
        return 1
    fi
    
    if [[ "$VERBOSE" == "true" ]]; then
        "$deps_script" --check -v
    else
        "$deps_script" --check
    fi
}

install_layer2_dependencies() {
    log_info "Installing Layer 2 dependencies..."
    
    local deps_script="$LAYER2_DIR/install/infra-services-deps.sh"
    
    if [[ ! -x "$deps_script" ]]; then
        log_error "Dependencies script not found or not executable: $deps_script"
        return 1
    fi
    
    if [[ "$VERBOSE" == "true" ]]; then
        "$deps_script" --install -v
    else
        "$deps_script" --install
    fi
}

monitor_storage_sublayer() {
    local status=0
    
    log_info "Starting Storage Sub-Layer monitoring..."
    
    # Ceph cluster monitoring
    log_debug "Running Ceph cluster monitoring..."
    if source "$LAYER2_DIR/lib/storage/ceph-monitoring.sh" && monitor_ceph_storage; then
        log_verbose "Ceph monitoring completed successfully"
    else
        local ceph_status=$?
        log_verbose "Ceph monitoring completed with status: $ceph_status"
        [[ $ceph_status -gt $status ]] && status=$ceph_status
    fi
    
    # Enhanced PV/PVC monitoring
    log_debug "Running enhanced PV/PVC monitoring..."
    if source "$LAYER2_DIR/lib/storage/pvc-monitoring.sh" && monitor_pvc_storage; then
        log_verbose "PV/PVC monitoring completed successfully"
    else
        local pvc_status=$?
        log_verbose "PV/PVC monitoring completed with status: $pvc_status"
        [[ $pvc_status -gt $status ]] && status=$pvc_status
    fi
    
    # CSI driver monitoring
    log_debug "Running CSI driver monitoring..."
    if source "$LAYER2_DIR/lib/storage/csi-monitoring.sh" && monitor_csi_storage; then
        log_verbose "CSI driver monitoring completed successfully"
    else
        local csi_status=$?
        log_verbose "CSI driver monitoring completed with status: $csi_status"
        [[ $csi_status -gt $status ]] && status=$csi_status
    fi
    
    log_info "Storage Sub-Layer monitoring completed with overall status: $status"
    return $status
}

monitor_network_sublayer() {
    local status=0
    
    log_info "Starting Network Sub-Layer monitoring..."
    
    # CoreDNS monitoring with advanced metrics
    log_debug "Running CoreDNS monitoring..."
    if source "$LAYER2_DIR/lib/network/coredns-monitoring.sh" && monitor_coredns; then
        log_verbose "CoreDNS monitoring completed successfully"
    else
        local coredns_status=$?
        log_verbose "CoreDNS monitoring completed with status: $coredns_status"
        [[ $coredns_status -gt $status ]] && status=$coredns_status
    fi
    
    # CNI plugin monitoring
    log_debug "Running CNI plugin monitoring..."
    if source "$LAYER2_DIR/lib/network/cni-monitoring.sh" && monitor_cni_plugin; then
        log_verbose "CNI plugin monitoring completed successfully"
    else
        local cni_status=$?
        log_verbose "CNI plugin monitoring completed with status: $cni_status"
        [[ $cni_status -gt $status ]] && status=$cni_status
    fi
    
    # Ingress Controller monitoring
    log_debug "Running Ingress Controller monitoring..."
    if source "$LAYER2_DIR/lib/network/ingress-monitoring.sh" && monitor_ingress_controller; then
        log_verbose "Ingress Controller monitoring completed successfully"
    else
        local ingress_status=$?
        log_verbose "Ingress Controller monitoring completed with status: $ingress_status"
        [[ $ingress_status -gt $status ]] && status=$ingress_status
    fi
    
    log_info "Network Sub-Layer monitoring completed with overall status: $status"
    return $status
}

monitor_layer2_services() {
    local overall_status=0
    
    log_info "Starting Layer 2: Core Infrastructure Services monitoring..."
    
    # Initialize JSON output if requested
    if [[ "$JSON_OUTPUT" == "true" ]]; then
        init_json_output
    fi
    
    # Load Layer 2 configuration
    if ! load_layer2_config; then
        log_error "Failed to load Layer 2 configuration"
        return 2
    fi
    
    # Show configuration summary if verbose
    if [[ "$VERBOSE" == "true" ]]; then
        show_layer2_config_summary
    fi
    
    # Monitor storage sub-layer
    if [[ "$NETWORK_ONLY" != "true" ]]; then
        monitor_storage_sublayer || overall_status=1
    fi
    
    # Monitor network sub-layer  
    if [[ "$STORAGE_ONLY" != "true" ]]; then
        monitor_network_sublayer || overall_status=1
    fi
    
    # Summary - use ISSUE_COUNT instead of array length
    local issue_count=${ISSUE_COUNT:-0}
    
    if [[ $issue_count -eq 0 ]]; then
        log_info "Layer 2: All Core Infrastructure Services are healthy"
    else
        log_info "Layer 2: Detected $issue_count infrastructure service issues"
    fi
    
    return $overall_status
}

output_results() {
    local exit_code=$1
    
    if [[ "$JSON_OUTPUT" == "true" ]]; then
        finalize_json_output "layer2"
    else
        # Text output already handled by logging and report_issue calls
        if [[ $exit_code -eq 0 ]]; then
            echo "Layer 2: Core Infrastructure Services - All systems healthy"
        elif [[ $exit_code -eq 1 ]]; then
            echo "Layer 2: Core Infrastructure Services - Warning conditions detected"
        else
            echo "Layer 2: Core Infrastructure Services - Critical conditions detected"
        fi
    fi
}

main() {
    # Parse command line arguments
    parse_args "$@"
    
    # Set logging levels
    if [[ "$DEBUG" == "true" ]]; then
        export LOG_LEVEL="DEBUG"
    elif [[ "$VERBOSE" == "true" ]]; then
        export LOG_LEVEL="VERBOSE"
    fi
    
    # Handle dependency checking
    if [[ "$CHECK_ONLY" == "true" ]]; then
        if check_layer2_dependencies; then
            echo "All Layer 2 dependencies are available"
            exit 0
        else
            echo "Missing Layer 2 dependencies"
            exit 1
        fi
    fi
    
    # Handle dependency installation
    if [[ "$INSTALL_DEPS" == "true" ]]; then
        install_layer2_dependencies
        exit $?
    fi
    
    # Initialize issue counter (ISSUES array is already declared in utils.sh)
    declare -g ISSUE_COUNT=0
    
    # Run Layer 2 monitoring
    local exit_code=0
    monitor_layer2_services || exit_code=$?
    
    # Output results
    output_results $exit_code
    
    exit $exit_code
}

# Only run main if script is executed directly
if [[ "${BASH_SOURCE[0]}" == "${0}" ]]; then
    main "$@"
fi