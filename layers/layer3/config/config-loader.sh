#!/bin/bash

# Layer 3 Configuration Loader
# Handles YAML configuration loading and validation for Middleware & Application Runtimes

# Global configuration storage
declare -A LAYER3_CONFIG=() 2>/dev/null || LAYER3_CONFIG=()

# Configuration file paths
CONFIG_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
DEFAULT_CONFIG_FILE="${CONFIG_DIR}/middleware-thresholds.yaml"
LAYER3_CONFIG_FILE="${LAYER3_CONFIG_FILE:-$DEFAULT_CONFIG_FILE}"

# Load Layer 3 configuration
load_layer3_config() {
    if [[ ! -f "$LAYER3_CONFIG_FILE" ]]; then
        log_error "Layer 3 config file not found: $LAYER3_CONFIG_FILE"
        return 1
    fi

    local yq_cmd
    yq_cmd=$(get_yq_cmd)

    if ! command -v "$yq_cmd" &>/dev/null; then
        log_error "yq is required for YAML configuration parsing"
        return 1
    fi

    log_debug "Loading Layer 3 configuration from: $LAYER3_CONFIG_FILE"

    # Validate YAML syntax
    if ! "$yq_cmd" eval '.' "$LAYER3_CONFIG_FILE" >/dev/null 2>&1; then
        log_error "Invalid YAML syntax in Layer 3 config file"
        return 1
    fi

    log_verbose "Layer 3 configuration loaded successfully"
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
get_layer3_config() {
    local key="$1"
    local default="$2"
    
    if [[ -z "$key" ]]; then
        echo "$default"
        return
    fi

    local yq_cmd
    yq_cmd=$(get_yq_cmd)

    local value
    if value=$("$yq_cmd" eval ".$key" "$LAYER3_CONFIG_FILE" 2>/dev/null); then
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
get_layer3_config_int() {
    local key="$1"
    local default="$2"
    local value
    
    value=$(get_layer3_config "$key" "$default")
    
    if [[ "$value" =~ ^[0-9]+$ ]]; then
        echo "$value"
    else
        echo "$default"
    fi
}

# Get float configuration value
get_layer3_config_float() {
    local key="$1"
    local default="$2"
    local value
    
    value=$(get_layer3_config "$key" "$default")
    
    if [[ "$value" =~ ^[0-9]+\.?[0-9]*$ ]]; then
        echo "$value"
    else
        echo "$default"
    fi
}

# Get boolean configuration value
get_layer3_config_bool() {
    local key="$1"
    local default="$2"
    local value
    
    value=$(get_layer3_config "$key" "$default")
    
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

# Validate Layer 3 configuration
validate_layer3_config() {
    local yq_cmd
    yq_cmd=$(get_yq_cmd)
    
    if [[ ! -f "$LAYER3_CONFIG_FILE" ]]; then
        log_error "Configuration file not found: $LAYER3_CONFIG_FILE"
        return 1
    fi

    log_debug "Validating Layer 3 configuration..."
    
    local validation_errors=0
    
    # Check for required top-level sections
    local middleware_sections
    middleware_sections=$("$yq_cmd" eval 'keys | .[]' "$LAYER3_CONFIG_FILE" 2>/dev/null || echo "")
    
    if [[ ! "$middleware_sections" =~ kafka|redis|citus|keycloak|debezium|dapr ]]; then
        log_error "Configuration must contain at least one middleware service section"
        validation_errors=$((validation_errors + 1))
    fi
    
    # Validate critical thresholds exist and are numeric
    local critical_thresholds=(
        "kafka.urp_warning_duration_minutes"
        "kafka.consumer_lag_growth_threshold"
        "kafka.broker_cpu_warning"
        "redis.memory_utilization_warning"
        "redis.eviction_rate_warning"
        "citus.replication_lag_warning_ms"
        "keycloak.login_latency_warning_ms"
        "keycloak.error_rate_warning_percent"
        "debezium.lag_warning_ms"
        "dapr.sidecar_restart_warning_count"
    )
    
    for threshold in "${critical_thresholds[@]}"; do
        local value
        value=$("$yq_cmd" eval ".$threshold" "$LAYER3_CONFIG_FILE" 2>/dev/null || echo "null")
        if [[ "$value" == "null" || -z "$value" ]]; then
            log_debug "Optional threshold not set: $threshold"
        elif ! [[ "$value" =~ ^[0-9]+\.?[0-9]*$ ]]; then
            log_error "Invalid threshold value for $threshold: $value"
            validation_errors=$((validation_errors + 1))
        fi
    done
    
    if [[ $validation_errors -eq 0 ]]; then
        log_verbose "Layer 3 configuration validation passed"
        return 0
    else
        log_error "Layer 3 configuration validation failed with $validation_errors errors"
        return 1
    fi
}

# Show configuration summary
show_layer3_config_summary() {
    log_info "=== Layer 3 Configuration Summary ==="
    log_info "Config file: $LAYER3_CONFIG_FILE"
    
    # Kafka configuration
    if layer3_config_exists "kafka"; then
        log_info "Kafka monitoring enabled:"
        log_info "  URP warning duration: $(get_layer3_config_int 'kafka.urp_warning_duration_minutes' '5') minutes"
        log_info "  Consumer lag threshold: $(get_layer3_config_int 'kafka.consumer_lag_growth_threshold' '1000')"
        log_info "  Broker CPU warning: $(get_layer3_config_int 'kafka.broker_cpu_warning' '85')%"
    fi
    
    # Redis configuration
    if layer3_config_exists "redis"; then
        log_info "Redis monitoring enabled:"
        log_info "  Memory warning: $(get_layer3_config_int 'redis.memory_utilization_warning' '85')%"
        log_info "  Eviction rate warning: $(get_layer3_config_int 'redis.eviction_rate_warning' '100')/sec"
        log_info "  Replication lag warning: $(get_layer3_config_int 'redis.replication_lag_warning_ms' '1000')ms"
    fi
    
    # Citus configuration
    if layer3_config_exists "citus"; then
        log_info "Citus monitoring enabled:"
        log_info "  Replication lag warning: $(get_layer3_config_int 'citus.replication_lag_warning_ms' '5000')ms"
        log_info "  Connection pool warning: $(get_layer3_config_int 'citus.connection_pool_warning_percent' '80')%"
    fi
    
    # Keycloak configuration
    if layer3_config_exists "keycloak"; then
        log_info "Keycloak monitoring enabled:"
        log_info "  Login latency warning: $(get_layer3_config_int 'keycloak.login_latency_warning_ms' '2000')ms"
        log_info "  Error rate warning: $(get_layer3_config_float 'keycloak.error_rate_warning_percent' '5.0')%"
    fi
    
    # Debezium configuration
    if layer3_config_exists "debezium"; then
        log_info "Debezium monitoring enabled:"
        log_info "  Lag warning: $(get_layer3_config_int 'debezium.lag_warning_ms' '30000')ms"
        log_info "  Connector check interval: $(get_layer3_config_int 'debezium.check_interval_seconds' '60')s"
    fi
    
    # Dapr configuration
    if layer3_config_exists "dapr"; then
        log_info "Dapr monitoring enabled:"
        log_info "  Sidecar restart warning: $(get_layer3_config_int 'dapr.sidecar_restart_warning_count' '3')"
        log_info "  Component timeout: $(get_layer3_config_int 'dapr.component_timeout_seconds' '30')s"
    fi
    
    log_info "======================================="
}

# Get array of values from configuration
get_layer3_config_array() {
    local key="$1"
    local yq_cmd
    yq_cmd=$(get_yq_cmd)
    
    "$yq_cmd" eval ".$key | .[]" "$LAYER3_CONFIG_FILE" 2>/dev/null || echo ""
}

# Check if a configuration key exists
layer3_config_exists() {
    local key="$1"
    local yq_cmd
    yq_cmd=$(get_yq_cmd)
    
    local value
    value=$("$yq_cmd" eval ".$key" "$LAYER3_CONFIG_FILE" 2>/dev/null || echo "null")
    [[ "$value" != "null" && -n "$value" ]]
}

# Export configuration values as environment variables
export_layer3_config() {
    local prefix="${1:-LAYER3}"
    
    log_debug "Exporting Layer 3 configuration with prefix: $prefix"
    
    # Export key configuration values as environment variables
    export "${prefix}_KAFKA_URP_WARNING_DURATION"="$(get_layer3_config_int 'kafka.urp_warning_duration_minutes' '5')"
    export "${prefix}_KAFKA_CONSUMER_LAG_THRESHOLD"="$(get_layer3_config_int 'kafka.consumer_lag_growth_threshold' '1000')"
    export "${prefix}_KAFKA_BROKER_CPU_WARNING"="$(get_layer3_config_int 'kafka.broker_cpu_warning' '85')"
    
    export "${prefix}_REDIS_MEMORY_WARNING"="$(get_layer3_config_int 'redis.memory_utilization_warning' '85')"
    export "${prefix}_REDIS_EVICTION_WARNING"="$(get_layer3_config_int 'redis.eviction_rate_warning' '100')"
    export "${prefix}_REDIS_REPLICATION_LAG_WARNING"="$(get_layer3_config_int 'redis.replication_lag_warning_ms' '1000')"
    
    export "${prefix}_CITUS_REPLICATION_LAG_WARNING"="$(get_layer3_config_int 'citus.replication_lag_warning_ms' '5000')"
    export "${prefix}_CITUS_CONNECTION_POOL_WARNING"="$(get_layer3_config_int 'citus.connection_pool_warning_percent' '80')"
    
    export "${prefix}_KEYCLOAK_LOGIN_LATENCY_WARNING"="$(get_layer3_config_int 'keycloak.login_latency_warning_ms' '2000')"
    export "${prefix}_KEYCLOAK_ERROR_RATE_WARNING"="$(get_layer3_config_float 'keycloak.error_rate_warning_percent' '5.0')"
    
    export "${prefix}_DEBEZIUM_LAG_WARNING"="$(get_layer3_config_int 'debezium.lag_warning_ms' '30000')"
    export "${prefix}_DEBEZIUM_CHECK_INTERVAL"="$(get_layer3_config_int 'debezium.check_interval_seconds' '60')"
    
    export "${prefix}_DAPR_RESTART_WARNING"="$(get_layer3_config_int 'dapr.sidecar_restart_warning_count' '3')"
    export "${prefix}_DAPR_COMPONENT_TIMEOUT"="$(get_layer3_config_int 'dapr.component_timeout_seconds' '30')"
    
    log_debug "Layer 3 configuration exported successfully"
}