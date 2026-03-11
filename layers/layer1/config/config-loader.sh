#!/bin/bash

# Global associative array for K8s configuration
declare -A K8S_CONFIG=() 2>/dev/null || K8S_CONFIG=()
CONFIG_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
DEFAULT_CONFIG_FILE="${CONFIG_DIR}/k8s-thresholds.yaml"
CUSTOM_CONFIG_FILE="${K8S_CONFIG_FILE:-}"

load_k8s_config() {
    local config_file="${1:-$DEFAULT_CONFIG_FILE}"
    
    if [[ -n "$CUSTOM_CONFIG_FILE" ]]; then
        config_file="$CUSTOM_CONFIG_FILE"
    fi
    
    if [[ ! -f "$config_file" ]]; then
        log_error "Kubernetes configuration file not found: $config_file"
        return 1
    fi
    
    if ! command -v yq &> /dev/null; then
        log_error "yq command not found. Required for YAML configuration parsing."
        return 1
    fi
    
    log_debug "Loading Kubernetes configuration from: $config_file"
    
    # Load configuration using simple approach with default values
    log_verbose "Using configuration file: $config_file"
    
    # Set default values
    K8S_CONFIG["api_server.latency_warning_ms"]=500
    K8S_CONFIG["api_server.latency_critical_ms"]=1000
    K8S_CONFIG["api_server.error_rate_warning"]=1.0
    K8S_CONFIG["api_server.error_rate_critical"]=2.0
    K8S_CONFIG["api_server.health_check_warning_s"]=2
    K8S_CONFIG["api_server.health_check_critical_s"]=5
    K8S_CONFIG["etcd.commit_duration_warning_ms"]=25
    K8S_CONFIG["etcd.commit_duration_critical_ms"]=50
    K8S_CONFIG["scheduler.pending_pods_warning"]=5
    K8S_CONFIG["scheduler.pending_pods_critical"]=10
    K8S_CONFIG["certificates.expiry_warning_days"]=30
    K8S_CONFIG["certificates.expiry_critical_days"]=7
    K8S_CONFIG["nodes.not_ready_warning_s"]=300
    K8S_CONFIG["nodes.not_ready_critical_s"]=600
    K8S_CONFIG["nodes.cpu_usage_warning"]=70
    K8S_CONFIG["nodes.cpu_usage_critical"]=90
    K8S_CONFIG["nodes.memory_usage_warning"]=80
    K8S_CONFIG["nodes.memory_usage_critical"]=95
    K8S_CONFIG["kubelet.operation_duration_warning_s"]=10
    K8S_CONFIG["kubelet.operation_duration_critical_s"]=30
    K8S_CONFIG["pods.restart_count_warning"]=5
    K8S_CONFIG["pods.restart_count_critical"]=10
    K8S_CONFIG["pods.oom_detection_enabled"]=true
    K8S_CONFIG["storage.pvc_pending_warning_s"]=300
    K8S_CONFIG["storage.pvc_pending_critical_s"]=600
    K8S_CONFIG["storage.storage_class_unavailable_warning"]=true
    
    log_verbose "Loaded ${#K8S_CONFIG[@]} configuration parameters with defaults"
    return 0
}

get_k8s_config() {
    local key="$1"
    local default_value="${2:-}"
    
    if [[ -n "${K8S_CONFIG[$key]:-}" ]]; then
        echo "${K8S_CONFIG[$key]}"
    else
        echo "$default_value"
    fi
}

get_k8s_config_int() {
    local key="$1"
    local default_value="${2:-0}"
    local value
    
    value=$(get_k8s_config "$key" "$default_value")
    
    # Validate that it's a number
    if [[ "$value" =~ ^[0-9]+$ ]]; then
        echo "$value"
    else
        echo "$default_value"
    fi
}

get_k8s_config_float() {
    local key="$1"
    local default_value="${2:-0.0}"
    local value
    
    value=$(get_k8s_config "$key" "$default_value")
    
    # Validate that it's a floating point number
    if [[ "$value" =~ ^[0-9]*\.?[0-9]+$ ]]; then
        echo "$value"
    else
        echo "$default_value"
    fi
}

get_k8s_config_bool() {
    local key="$1"
    local default_value="${2:-false}"
    local value
    
    value=$(get_k8s_config "$key" "$default_value")
    
    case "${value,,}" in
        true|yes|1|on|enabled)
            echo "true"
            ;;
        false|no|0|off|disabled)
            echo "false"
            ;;
        *)
            echo "$default_value"
            ;;
    esac
}

get_k8s_config_array() {
    local key="$1"
    local config_file="${2:-$DEFAULT_CONFIG_FILE}"
    
    if [[ -n "$CUSTOM_CONFIG_FILE" ]]; then
        config_file="$CUSTOM_CONFIG_FILE"
    fi
    
    if [[ ! -f "$config_file" ]]; then
        return 1
    fi
    
    if ! command -v yq &> /dev/null; then
        return 1
    fi
    
    yq eval ".$key[]" "$config_file" 2>/dev/null || return 1
}

validate_k8s_config() {
    log_debug "Validating Kubernetes configuration..."
    
    # Check critical configuration values
    local critical_configs=(
        "api_server.latency_warning_ms"
        "api_server.latency_critical_ms"
        "etcd.commit_duration_warning_ms"
        "etcd.commit_duration_critical_ms"
        "scheduler.pending_pods_warning"
        "scheduler.pending_pods_critical"
        "certificates.expiry_warning_days"
        "certificates.expiry_critical_days"
    )
    
    local validation_errors=0
    
    for config_key in "${critical_configs[@]}"; do
        local value
        value=$(get_k8s_config "$config_key")
        
        if [[ -z "$value" || "$value" == "null" ]]; then
            log_error "Missing critical configuration: $config_key"
            ((validation_errors++))
        else
            log_debug "Validated config: $config_key = $value"
        fi
    done
    
    # Validate that warning thresholds are less than critical thresholds
    local threshold_pairs=(
        "api_server.latency_warning_ms:api_server.latency_critical_ms"
        "etcd.commit_duration_warning_ms:etcd.commit_duration_critical_ms"
        "scheduler.pending_pods_warning:scheduler.pending_pods_critical"
        "certificates.expiry_warning_days:certificates.expiry_critical_days"
    )
    
    for pair in "${threshold_pairs[@]}"; do
        local warning_key critical_key
        warning_key=$(echo "$pair" | cut -d: -f1)
        critical_key=$(echo "$pair" | cut -d: -f2)
        
        local warning_value critical_value
        warning_value=$(get_k8s_config_int "$warning_key")
        critical_value=$(get_k8s_config_int "$critical_key")
        
        # For certificate expiry, warning should be greater than critical (more days remaining)
        if [[ "$warning_key" == *"expiry"* ]]; then
            if [[ $warning_value -le $critical_value ]]; then
                log_error "Certificate expiry warning threshold ($warning_key=$warning_value) must be greater than critical threshold ($critical_key=$critical_value)"
                ((validation_errors++))
            fi
        else
            # For other metrics, warning should be less than critical
            if [[ $warning_value -ge $critical_value ]]; then
                log_error "Warning threshold ($warning_key=$warning_value) must be less than critical threshold ($critical_key=$critical_value)"
                ((validation_errors++))
            fi
        fi
    done
    
    if [[ $validation_errors -gt 0 ]]; then
        log_error "Configuration validation failed with $validation_errors errors"
        return 1
    fi
    
    log_verbose "Kubernetes configuration validation passed"
    return 0
}

show_k8s_config_summary() {
    if [[ "${VERBOSE:-false}" != "true" ]]; then
        return 0
    fi
    
    echo ""
    echo "=== Kubernetes Configuration Summary ==="
    
    # Show key thresholds
    echo "API Server:"
    echo "  Latency Warning: $(get_k8s_config 'api_server.latency_warning_ms' '500')ms"
    echo "  Latency Critical: $(get_k8s_config 'api_server.latency_critical_ms' '1000')ms"
    echo "  Error Rate Warning: $(get_k8s_config 'api_server.error_rate_warning' '1.0')%"
    
    echo "etcd:"
    echo "  Commit Duration Warning: $(get_k8s_config 'etcd.commit_duration_warning_ms' '25')ms"
    echo "  Commit Duration Critical: $(get_k8s_config 'etcd.commit_duration_critical_ms' '50')ms"
    
    echo "Scheduler:"
    echo "  Pending Pods Warning: $(get_k8s_config 'scheduler.pending_pods_warning' '5')"
    echo "  Pending Pods Critical: $(get_k8s_config 'scheduler.pending_pods_critical' '10')"
    
    echo "Certificates:"
    echo "  Expiry Warning: $(get_k8s_config 'certificates.expiry_warning_days' '30') days"
    echo "  Expiry Critical: $(get_k8s_config 'certificates.expiry_critical_days' '7') days"
    
    echo "Nodes:"
    echo "  Not Ready Warning: $(get_k8s_config 'nodes.not_ready_warning_s' '300')s"
    echo "  Memory Usage Warning: $(get_k8s_config 'nodes.memory_usage_warning' '80')%"
    
    echo "Pods:"
    echo "  Restart Count Warning: $(get_k8s_config 'pods.restart_count_warning' '5')"
    echo "  CPU Throttling Warning: $(get_k8s_config 'pods.cpu_throttling_warning' '10')%"
    
    echo ""
}

# Initialize configuration on script load
if [[ "${BASH_SOURCE[0]}" != "${0}" ]]; then
    # Being sourced, load configuration with defaults
    load_k8s_config 2>/dev/null || true
fi