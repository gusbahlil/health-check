#!/bin/bash

# Layer 3: Middleware & Application Runtimes Health Monitor
# Main orchestrator for Layer 3 monitoring components

set -euo pipefail

# Get script directory and set paths
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
LAYER3_DIR="$SCRIPT_DIR"
ROOT_DIR="$(cd "$SCRIPT_DIR/../.." && pwd)"

# Source shared utilities and configuration
source "$ROOT_DIR/shared/utils.sh"
source "$LAYER3_DIR/config/config-loader.sh"

VERSION="2.0.0"
VERBOSE=false
DEBUG=false
JSON_OUTPUT=false
CHECK_ONLY=false
INSTALL_DEPS=false
KAFKA_ONLY=false
REDIS_ONLY=false
CITUS_ONLY=false
KEYCLOAK_ONLY=false
DEBEZIUM_ONLY=false
DAPR_ONLY=false

usage() {
    cat << EOF
Layer 3: Middleware & Application Runtimes Health Monitor v${VERSION}

USAGE:
    $0 [OPTIONS]

OPTIONS:
    --kafka             Monitor Kafka only
    --redis             Monitor Redis/Redis Dapr only
    --citus             Monitor Citus PostgreSQL only
    --keycloak          Monitor Keycloak only
    --debezium          Monitor Debezium CDC only
    --dapr              Monitor Dapr sidecars only
    --check             Check dependencies only (don't monitor)
    --install-deps      Install missing dependencies
    --json              Output results in JSON format
    -v, --verbose       Enable verbose output
    -d, --debug         Enable debug output
    -h, --help          Show this help message

DESCRIPTION:
    Layer 3 monitors Middleware & Application Runtimes in Kubernetes:
    
    Messaging & Event Streaming:
    - Kafka: Under-Replicated Partitions, offline partitions, consumer lag, broker resources
    - Debezium: CDC connector status, lag monitoring, offset progress
    
    Data Storage & Caching:
    - Redis/Redis Dapr: Memory utilization, eviction rates, latency, replication health
    - Citus PostgreSQL: Replication lag, connection monitoring, query performance
    
    Authentication & Authorization:
    - Keycloak: Login latency, error rates, database connectivity
    
    Application Framework:
    - Dapr: Sidecar health, component bindings, actor performance

EXAMPLES:
    $0                      # Monitor all middleware services
    $0 --kafka -v           # Monitor Kafka with verbose output
    $0 --redis --json       # Monitor Redis with JSON output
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
            --kafka)
                KAFKA_ONLY=true
                shift
                ;;
            --redis)
                REDIS_ONLY=true
                shift
                ;;
            --citus)
                CITUS_ONLY=true
                shift
                ;;
            --keycloak)
                KEYCLOAK_ONLY=true
                shift
                ;;
            --debezium)
                DEBEZIUM_ONLY=true
                shift
                ;;
            --dapr)
                DAPR_ONLY=true
                shift
                ;;
            --check|-c)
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
}

check_layer3_dependencies() {
    log_debug "Checking Layer 3 dependencies..."
    local deps_script="$LAYER3_DIR/install/middleware-deps.sh"
    
    if [[ ! -x "$deps_script" ]]; then
        log_error "Dependency script not found: $deps_script"
        return 1
    fi
    
    if ! "$deps_script" --check; then
        log_error "Layer 3 dependencies are not satisfied"
        return 1
    fi
    
    log_debug "Layer 3 dependencies satisfied"
    return 0
}

install_layer3_dependencies() {
    log_info "Installing Layer 3 dependencies..."
    local deps_script="$LAYER3_DIR/install/middleware-deps.sh"
    
    if [[ ! -x "$deps_script" ]]; then
        log_error "Dependency script not found: $deps_script"
        return 1
    fi
    
    "$deps_script" --install
}

# Individual component monitoring functions
monitor_kafka_services() {
    local status=0
    
    if [[ -f "$LAYER3_DIR/lib/kafka-monitoring.sh" ]]; then
        log_verbose "Monitoring Kafka services..."
        source "$LAYER3_DIR/lib/kafka-monitoring.sh"
        
        # Monitor Kafka cluster health
        monitor_kafka_cluster || status=1
        
        # Monitor consumer groups
        monitor_kafka_consumer_groups || status=1
        
        # Monitor broker resources
        monitor_kafka_broker_resources || status=1
    else
        log_debug "Kafka monitoring module not found, skipping..."
    fi
    
    return $status
}

monitor_redis_services() {
    local status=0
    
    if [[ -f "$LAYER3_DIR/lib/redis-monitoring.sh" ]]; then
        log_verbose "Monitoring Redis services..."
        source "$LAYER3_DIR/lib/redis-monitoring.sh"
        
        # Monitor Redis instances
        monitor_redis_instances || status=1
        
        # Monitor Redis performance
        monitor_redis_performance || status=1
        
        # Monitor replication
        monitor_redis_replication || status=1
    else
        log_debug "Redis monitoring module not found, skipping..."
    fi
    
    return $status
}

monitor_citus_services() {
    local status=0
    
    if [[ -f "$LAYER3_DIR/lib/citus-monitoring.sh" ]]; then
        log_verbose "Monitoring Citus PostgreSQL services..."
        source "$LAYER3_DIR/lib/citus-monitoring.sh"
        
        # Monitor Citus cluster
        monitor_citus_cluster || status=1
        
        # Monitor connection pools
        monitor_citus_connections || status=1
        
        # Monitor query performance
        monitor_citus_queries || status=1
    else
        log_debug "Citus monitoring module not found, skipping..."
    fi
    
    return $status
}

monitor_keycloak_services() {
    local status=0
    
    if [[ -f "$LAYER3_DIR/lib/keycloak-monitoring.sh" ]]; then
        log_verbose "Monitoring Keycloak services..."
        source "$LAYER3_DIR/lib/keycloak-monitoring.sh"
        
        # Monitor Keycloak instances
        monitor_keycloak_instances || status=1
        
        # Monitor authentication performance
        monitor_keycloak_auth_performance || status=1
        
        # Monitor database connectivity
        monitor_keycloak_db_connectivity || status=1
    else
        log_debug "Keycloak monitoring module not found, skipping..."
    fi
    
    return $status
}

monitor_debezium_services() {
    local status=0
    
    if [[ -f "$LAYER3_DIR/lib/debezium-monitoring.sh" ]]; then
        log_verbose "Monitoring Debezium CDC services..."
        source "$LAYER3_DIR/lib/debezium-monitoring.sh"
        
        # Monitor CDC connectors
        monitor_debezium_connectors || status=1
        
        # Monitor CDC lag
        monitor_debezium_lag || status=1
        
        # Monitor offset progress
        monitor_debezium_offsets || status=1
    else
        log_debug "Debezium monitoring module not found, skipping..."
    fi
    
    return $status
}

monitor_dapr_services() {
    local status=0
    
    if [[ -f "$LAYER3_DIR/lib/dapr-monitoring.sh" ]]; then
        log_verbose "Monitoring Dapr services..."
        source "$LAYER3_DIR/lib/dapr-monitoring.sh"
        
        # Monitor Dapr sidecars
        monitor_dapr_sidecars || status=1
        
        # Monitor component bindings
        monitor_dapr_components || status=1
        
        # Monitor actor performance
        monitor_dapr_actors || status=1
    else
        log_debug "Dapr monitoring module not found, skipping..."
    fi
    
    return $status
}

monitor_layer3_services() {
    local overall_status=0
    
    log_info "Starting Layer 3: Middleware & Application Runtimes monitoring..."
    
    # Initialize JSON output if requested
    if [[ "$JSON_OUTPUT" == "true" ]]; then
        init_json_output
    fi
    
    # Load Layer 3 configuration
    if ! load_layer3_config; then
        log_error "Failed to load Layer 3 configuration"
        return 2
    fi
    
    # Show configuration summary if verbose
    if [[ "$VERBOSE" == "true" ]]; then
        show_layer3_config_summary
    fi
    
    # Monitor specific services based on flags
    if [[ "$KAFKA_ONLY" == "true" ]]; then
        monitor_kafka_services || overall_status=1
    elif [[ "$REDIS_ONLY" == "true" ]]; then
        monitor_redis_services || overall_status=1
    elif [[ "$CITUS_ONLY" == "true" ]]; then
        monitor_citus_services || overall_status=1
    elif [[ "$KEYCLOAK_ONLY" == "true" ]]; then
        monitor_keycloak_services || overall_status=1
    elif [[ "$DEBEZIUM_ONLY" == "true" ]]; then
        monitor_debezium_services || overall_status=1
    elif [[ "$DAPR_ONLY" == "true" ]]; then
        monitor_dapr_services || overall_status=1
    else
        # Monitor all services
        monitor_kafka_services || overall_status=1
        monitor_redis_services || overall_status=1
        monitor_citus_services || overall_status=1
        monitor_keycloak_services || overall_status=1
        monitor_debezium_services || overall_status=1
        monitor_dapr_services || overall_status=1
    fi
    
    # Summary - use ISSUE_COUNT instead of array length
    local issue_count=${ISSUE_COUNT:-0}
    
    if [[ $issue_count -eq 0 ]]; then
        log_info "Layer 3: All Middleware & Application Runtime services are healthy"
    else
        log_info "Layer 3: Detected $issue_count middleware service issues"
    fi
    
    return $overall_status
}

output_results() {
    local exit_code=$1
    
    if [[ "$JSON_OUTPUT" == "true" ]]; then
        finalize_json_output
    fi
    
    if [[ $exit_code -eq 0 ]]; then
        log_verbose "Layer 3 monitoring completed successfully"
    else
        log_info "Layer 3 monitoring completed with issues (exit code: $exit_code)"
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
        if check_layer3_dependencies; then
            echo "All Layer 3 dependencies are available"
            exit 0
        else
            echo "Missing Layer 3 dependencies"
            exit 1
        fi
    fi
    
    # Handle dependency installation
    if [[ "$INSTALL_DEPS" == "true" ]]; then
        install_layer3_dependencies
        exit $?
    fi
    
    # Initialize issue counter (ISSUES array is already declared in utils.sh)
    declare -g ISSUE_COUNT=0
    
    # Run Layer 3 monitoring
    local exit_code=0
    monitor_layer3_services || exit_code=$?
    
    # Output results
    output_results $exit_code
    
    exit $exit_code
}

# Run main function if script is executed directly
if [[ "${BASH_SOURCE[0]}" == "${0}" ]]; then
    main "$@"
fi