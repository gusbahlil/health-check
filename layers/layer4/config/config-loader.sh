#!/bin/bash

# Layer 4 Configuration Loader
# Handles YAML configuration loading and validation for Applications & Business Logic

# Global configuration storage
declare -A LAYER4_CONFIG=() 2>/dev/null || LAYER4_CONFIG=()

# Configuration file paths
CONFIG_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
DEFAULT_CONFIG_FILE="${CONFIG_DIR}/applications-thresholds.yaml"
LAYER4_CONFIG_FILE="${LAYER4_CONFIG_FILE:-$DEFAULT_CONFIG_FILE}"

# Load Layer 4 configuration
load_layer4_config() {
    if [[ ! -f "$LAYER4_CONFIG_FILE" ]]; then
        log_error "Layer 4 config file not found: $LAYER4_CONFIG_FILE"
        return 1
    fi

    local yq_cmd
    yq_cmd=$(get_yq_cmd)

    if ! command -v "$yq_cmd" &>/dev/null; then
        log_error "yq is required for YAML configuration parsing"
        return 1
    fi

    log_debug "Loading Layer 4 configuration from: $LAYER4_CONFIG_FILE"

    # Validate YAML syntax
    if ! "$yq_cmd" eval '.' "$LAYER4_CONFIG_FILE" >/dev/null 2>&1; then
        log_error "Invalid YAML syntax in Layer 4 config file"
        return 1
    fi

    log_verbose "Layer 4 configuration loaded successfully"
    return 0
}

# Get the correct yq command path
get_yq_cmd() {
    if [[ -x "/usr/local/bin/yq" ]]; then
        echo "/usr/local/bin/yq"
    else
        echo "yq"
    fi
}

# Get configuration value with dot notation support
get_layer4_config() {
    local key="$1"
    local default="$2"
    
    if [[ -z "$key" ]]; then
        echo "$default"
        return
    fi

    local yq_cmd
    yq_cmd=$(get_yq_cmd)

    local value
    if value=$("$yq_cmd" eval ".$key" "$LAYER4_CONFIG_FILE" 2>/dev/null); then
        if [[ "$value" == "null" || -z "$value" ]]; then
            echo "$default"
        else
            echo "$value"
        fi
    else
        echo "$default"
    fi
}

# Get integer configuration value
get_layer4_config_int() {
    local key="$1"
    local default="$2"
    local value
    
    value=$(get_layer4_config "$key" "$default")
    
    if [[ "$value" =~ ^[0-9]+$ ]]; then
        echo "$value"
    else
        echo "$default"
    fi
}

# Get float configuration value
get_layer4_config_float() {
    local key="$1"
    local default="$2"
    local value
    
    value=$(get_layer4_config "$key" "$default")
    
    if [[ "$value" =~ ^[0-9]+\.?[0-9]*$ ]]; then
        echo "$value"
    else
        echo "$default"
    fi
}

# Get boolean configuration value
get_layer4_config_bool() {
    local key="$1"
    local default="$2"
    local value
    
    value=$(get_layer4_config "$key" "$default")
    
    case "${value,,}" in
        true|yes|1|on|enabled)
            echo "true"
            ;;
        false|no|0|off|disabled)
            echo "false"
            ;;
        *)
            echo "$default"
            ;;
    esac
}

# Validate Layer 4 configuration
validate_layer4_config() {
    local yq_cmd
    yq_cmd=$(get_yq_cmd)
    
    if [[ ! -f "$LAYER4_CONFIG_FILE" ]]; then
        log_error "Configuration file not found: $LAYER4_CONFIG_FILE"
        return 1
    fi

    log_debug "Validating Layer 4 configuration..."
    
    local validation_errors=0
    
    # Check for required top-level sections
    local app_sections
    app_sections=$("$yq_cmd" eval 'keys | .[]' "$LAYER4_CONFIG_FILE" 2>/dev/null || echo "")
    
    if [[ ! "$app_sections" =~ microservices|application_health|data_integrity ]]; then
        log_error "Configuration must contain at least one application monitoring section"
        validation_errors=$((validation_errors + 1))
    fi
    
    # Validate critical thresholds exist and are numeric
    local critical_thresholds=(
        "microservices.latency.p99_warning_ms"
        "microservices.errors.error_rate_critical_percent"
        "microservices.traffic.rps_warning_threshold"
        "microservices.saturation.thread_pool_warning_percent"
        "application_health.readiness_probes.failure_warning_count"
        "application_health.liveness_probes.restart_critical_count"
        "application_health.cpu_throttling.warning_percent"
        "data_integrity.end_to_end_latency.kafka_to_db_warning_ms"
        "data_integrity.data_consistency.replica_lag_warning_ms"
        "data_integrity.message_processing.processing_timeout_warning_minutes"
    )
    
    for threshold in "${critical_thresholds[@]}"; do
        local value
        value=$("$yq_cmd" eval ".$threshold" "$LAYER4_CONFIG_FILE" 2>/dev/null || echo "null")
        if [[ "$value" == "null" || -z "$value" ]]; then
            log_debug "Optional threshold not set: $threshold"
        elif ! [[ "$value" =~ ^[0-9]+\.?[0-9]*$ ]]; then
            log_error "Invalid threshold value for $threshold: $value"
            validation_errors=$((validation_errors + 1))
        fi
    done
    
    # Validate Prometheus configuration if microservices monitoring is enabled
    if layer4_config_exists "microservices.monitoring_enabled"; then
        local prometheus_enabled
        prometheus_enabled=$(get_layer4_config_bool "microservices.monitoring_enabled" "true")
        if [[ "$prometheus_enabled" == "true" ]]; then
            local prometheus_endpoint
            prometheus_endpoint=$(get_layer4_config "microservices.prometheus.endpoint" "")
            if [[ -z "$prometheus_endpoint" ]]; then
                log_error "Prometheus endpoint must be configured when microservices monitoring is enabled"
                validation_errors=$((validation_errors + 1))
            fi
        fi
    fi
    
    # Validate SLO thresholds are reasonable
    local p99_warning
    local p99_critical
    p99_warning=$(get_layer4_config_int "microservices.latency.p99_warning_ms" "500")
    p99_critical=$(get_layer4_config_int "microservices.latency.p99_critical_ms" "1000")
    
    if [[ $p99_warning -ge $p99_critical ]]; then
        log_error "p99 warning threshold ($p99_warning) must be less than critical threshold ($p99_critical)"
        validation_errors=$((validation_errors + 1))
    fi
    
    local error_warning
    local error_critical
    error_warning=$(get_layer4_config_float "microservices.errors.error_rate_warning_percent" "0.5")
    error_critical=$(get_layer4_config_float "microservices.errors.error_rate_critical_percent" "1.0")
    
    if (( $(echo "$error_warning >= $error_critical" | bc -l) )); then
        log_error "Error rate warning threshold ($error_warning) must be less than critical threshold ($error_critical)"
        validation_errors=$((validation_errors + 1))
    fi
    
    if [[ $validation_errors -eq 0 ]]; then
        log_verbose "Layer 4 configuration validation passed"
        return 0
    else
        log_error "Layer 4 configuration validation failed with $validation_errors errors"
        return 1
    fi
}

# Show configuration summary
show_layer4_config_summary() {
    log_info "=== Layer 4 Configuration Summary ==="
    log_info "Config file: $LAYER4_CONFIG_FILE"
    
    # Microservices configuration
    if layer4_config_exists "microservices"; then
        log_info "Microservices SLO/SLI monitoring enabled:"
        log_info "  p99 Latency SLO: $(get_layer4_config_int 'microservices.latency.p99_warning_ms' '500')ms warning, $(get_layer4_config_int 'microservices.latency.p99_critical_ms' '1000')ms critical"
        log_info "  Error Rate SLO: $(get_layer4_config_float 'microservices.errors.error_rate_warning_percent' '0.5')% warning, $(get_layer4_config_float 'microservices.errors.error_rate_critical_percent' '1.0')% critical"
        log_info "  Traffic RPS: $(get_layer4_config_int 'microservices.traffic.rps_warning_threshold' '1000') warning threshold"
        log_info "  Thread Pool Saturation: $(get_layer4_config_int 'microservices.saturation.thread_pool_warning_percent' '70')% warning"
    fi
    
    # Application health configuration
    if layer4_config_exists "application_health"; then
        log_info "Application & Pod Health monitoring enabled:"
        log_info "  Readiness probe failures: $(get_layer4_config_int 'application_health.readiness_probes.failure_warning_count' '1') warning count"
        log_info "  Liveness probe restarts: $(get_layer4_config_int 'application_health.liveness_probes.restart_critical_count' '3') critical count"
        log_info "  CPU throttling warning: $(get_layer4_config_int 'application_health.cpu_throttling.warning_percent' '25')%"
    fi
    
    # Data integrity configuration
    if layer4_config_exists "data_integrity"; then
        log_info "Data Integrity monitoring enabled:"
        log_info "  Kafka->DB E2E latency: $(get_layer4_config_int 'data_integrity.end_to_end_latency.kafka_to_db_warning_ms' '1000')ms warning"
        log_info "  Replica lag: $(get_layer4_config_int 'data_integrity.data_consistency.replica_lag_warning_ms' '1000')ms warning"
        log_info "  Processing timeout: $(get_layer4_config_int 'data_integrity.message_processing.processing_timeout_warning_minutes' '10')min warning"
    fi
    
    log_info "======================================="
}

# Get array of values from configuration
get_layer4_config_array() {
    local key="$1"
    local yq_cmd
    yq_cmd=$(get_yq_cmd)
    
    "$yq_cmd" eval ".$key | .[]" "$LAYER4_CONFIG_FILE" 2>/dev/null || echo ""
}

# Check if a configuration key exists
layer4_config_exists() {
    local key="$1"
    local yq_cmd
    yq_cmd=$(get_yq_cmd)
    
    local value
    value=$("$yq_cmd" eval ".$key" "$LAYER4_CONFIG_FILE" 2>/dev/null || echo "null")
    [[ "$value" != "null" && -n "$value" ]]
}

# Export configuration values as environment variables
export_layer4_config() {
    local prefix="${1:-LAYER4}"
    
    log_debug "Exporting Layer 4 configuration with prefix: $prefix"
    
    # Export key SLO/SLI configuration values
    export "${prefix}_MICROSERVICES_P99_WARNING"="$(get_layer4_config_int 'microservices.latency.p99_warning_ms' '500')"
    export "${prefix}_MICROSERVICES_P99_CRITICAL"="$(get_layer4_config_int 'microservices.latency.p99_critical_ms' '1000')"
    export "${prefix}_MICROSERVICES_ERROR_WARNING"="$(get_layer4_config_float 'microservices.errors.error_rate_warning_percent' '0.5')"
    export "${prefix}_MICROSERVICES_ERROR_CRITICAL"="$(get_layer4_config_float 'microservices.errors.error_rate_critical_percent' '1.0')"
    export "${prefix}_MICROSERVICES_RPS_WARNING"="$(get_layer4_config_int 'microservices.traffic.rps_warning_threshold' '1000')"
    export "${prefix}_MICROSERVICES_THREAD_POOL_WARNING"="$(get_layer4_config_int 'microservices.saturation.thread_pool_warning_percent' '70')"
    
    # Export application health configuration
    export "${prefix}_APP_READINESS_WARNING"="$(get_layer4_config_int 'application_health.readiness_probes.failure_warning_count' '1')"
    export "${prefix}_APP_LIVENESS_CRITICAL"="$(get_layer4_config_int 'application_health.liveness_probes.restart_critical_count' '3')"
    export "${prefix}_APP_CPU_THROTTLING_WARNING"="$(get_layer4_config_int 'application_health.cpu_throttling.warning_percent' '25')"
    export "${prefix}_APP_RESTART_WARNING"="$(get_layer4_config_int 'application_health.pod_restarts.warning_count' '2')"
    
    # Export data integrity configuration
    export "${prefix}_DATA_E2E_LATENCY_WARNING"="$(get_layer4_config_int 'data_integrity.end_to_end_latency.kafka_to_db_warning_ms' '1000')"
    export "${prefix}_DATA_REPLICA_LAG_WARNING"="$(get_layer4_config_int 'data_integrity.data_consistency.replica_lag_warning_ms' '1000')"
    export "${prefix}_DATA_PROCESSING_TIMEOUT_WARNING"="$(get_layer4_config_int 'data_integrity.message_processing.processing_timeout_warning_minutes' '10')"
    export "${prefix}_DATA_DLQ_WARNING"="$(get_layer4_config_int 'data_integrity.message_processing.dlq_message_warning_count' '1')"
    
    # Export Prometheus configuration
    export "${prefix}_PROMETHEUS_ENDPOINT"="$(get_layer4_config 'microservices.prometheus.endpoint' 'http://prometheus:9090')"
    export "${prefix}_PROMETHEUS_TIMEOUT"="$(get_layer4_config_int 'microservices.prometheus.timeout_seconds' '30')"
    
    log_debug "Layer 4 configuration exported successfully"
}

# Get key transaction patterns
get_key_transaction_patterns() {
    local yq_cmd
    yq_cmd=$(get_yq_cmd)
    
    "$yq_cmd" eval '.microservices.latency.key_transactions[].pattern' "$LAYER4_CONFIG_FILE" 2>/dev/null || echo ""
}

# Get namespaces for service discovery
get_service_discovery_namespaces() {
    local yq_cmd
    yq_cmd=$(get_yq_cmd)
    
    "$yq_cmd" eval '.microservices.service_discovery.namespaces[]' "$LAYER4_CONFIG_FILE" 2>/dev/null || echo "default"
}

# Get service patterns for discovery
get_service_discovery_patterns() {
    local yq_cmd
    yq_cmd=$(get_yq_cmd)
    
    "$yq_cmd" eval '.microservices.service_discovery.service_patterns[]' "$LAYER4_CONFIG_FILE" 2>/dev/null || echo "*-service"
}

# Get pod patterns for application health monitoring
get_pod_discovery_patterns() {
    local yq_cmd
    yq_cmd=$(get_yq_cmd)
    
    "$yq_cmd" eval '.application_health.pod_discovery.pod_patterns[]' "$LAYER4_CONFIG_FILE" 2>/dev/null || echo "*-app-*"
}

# Get error status codes to monitor
get_error_status_codes() {
    local yq_cmd
    yq_cmd=$(get_yq_cmd)
    
    "$yq_cmd" eval '.microservices.errors.error_status_codes[]' "$LAYER4_CONFIG_FILE" 2>/dev/null || echo "500 502 503 504"
}

# Get critical error status codes
get_critical_error_status_codes() {
    local yq_cmd
    yq_cmd=$(get_yq_cmd)
    
    "$yq_cmd" eval '.microservices.errors.critical_error_codes[]' "$LAYER4_CONFIG_FILE" 2>/dev/null || echo "500 502 503 504"
}