#!/bin/bash

# Layer 2 Configuration Loader
# Handles YAML configuration loading and validation for Core Infrastructure Services

# Global configuration storage
declare -A LAYER2_CONFIG=() 2>/dev/null || LAYER2_CONFIG=()

# Configuration file paths
CONFIG_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
DEFAULT_CONFIG_FILE="${CONFIG_DIR}/infra-services-thresholds.yaml"
LAYER2_CONFIG_FILE="${LAYER2_CONFIG_FILE:-$DEFAULT_CONFIG_FILE}"

# Load Layer 2 configuration
load_layer2_config() {
    if [[ ! -f "$LAYER2_CONFIG_FILE" ]]; then
        log_error "Layer 2 config file not found: $LAYER2_CONFIG_FILE"
        return 1
    fi

    local yq_cmd
    yq_cmd=$(get_yq_cmd)

    if ! command -v "$yq_cmd" &>/dev/null; then
        log_error "yq is required for YAML configuration parsing"
        return 1
    fi

    log_debug "Loading Layer 2 configuration from: $LAYER2_CONFIG_FILE"

    # Validate YAML syntax
    if ! "$yq_cmd" eval '.' "$LAYER2_CONFIG_FILE" >/dev/null 2>&1; then
        log_error "Invalid YAML syntax in Layer 2 config file"
        return 1
    fi

    log_verbose "Layer 2 configuration loaded successfully"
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
get_layer2_config() {
    local key="$1"
    local default="$2"
    
    if [[ -z "$key" ]]; then
        echo "$default"
        return
    fi

    local yq_cmd
    yq_cmd=$(get_yq_cmd)

    local value
    if value=$("$yq_cmd" eval ".$key" "$LAYER2_CONFIG_FILE" 2>/dev/null); then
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
get_layer2_config_int() {
    local key="$1"
    local default="$2"
    local value
    
    value=$(get_layer2_config "$key" "$default")
    
    if [[ "$value" =~ ^[0-9]+$ ]]; then
        echo "$value"
    else
        echo "$default"
    fi
}

# Get float configuration value
get_layer2_config_float() {
    local key="$1"
    local default="$2"
    local value
    
    value=$(get_layer2_config "$key" "$default")
    
    if [[ "$value" =~ ^[0-9]+\.?[0-9]*$ ]]; then
        echo "$value"
    else
        echo "$default"
    fi
}

# Get boolean configuration value
get_layer2_config_bool() {
    local key="$1"
    local default="$2"
    local value
    
    value=$(get_layer2_config "$key" "$default")
    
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

# Validate Layer 2 configuration
validate_layer2_config() {
    log_debug "Validating Layer 2 configuration..."
    
    local yq_cmd
    yq_cmd=$(get_yq_cmd)
    local validation_errors=0
    
    # Validate storage configuration
    local storage_sections=("ceph" "minio" "kubernetes_storage" "csi")
    for section in "${storage_sections[@]}"; do
        if ! "$yq_cmd" eval ".storage.$section" "$LAYER2_CONFIG_FILE" >/dev/null 2>&1; then
            log_warning "Storage section missing: $section"
        fi
    done
    
    # Validate network configuration
    local network_sections=("coredns" "cni" "ingress")
    for section in "${network_sections[@]}"; do
        if ! "$yq_cmd" eval ".network.$section" "$LAYER2_CONFIG_FILE" >/dev/null 2>&1; then
            log_warning "Network section missing: $section"
        fi
    done
    
    # Validate critical numeric thresholds
    local critical_thresholds=(
        "storage.ceph.osd_utilization_critical"
        "storage.minio.storage_utilization_critical"
        "storage.kubernetes_storage.pvc_utilization_critical"
        "network.coredns.dns_latency_critical_ms"
        "network.ingress.request_latency_p99_critical_ms"
    )
    
    for threshold in "${critical_thresholds[@]}"; do
        local value
        value=$(get_layer2_config_int "$threshold" "")
        if [[ -z "$value" || $value -le 0 ]]; then
            log_error "Invalid or missing critical threshold: $threshold"
            ((validation_errors++))
        fi
    done
    
    # Validate endpoint configurations
    local prometheus_endpoint
    prometheus_endpoint=$(get_layer2_config "endpoints.prometheus_endpoint" "")
    if [[ -n "$prometheus_endpoint" && ! "$prometheus_endpoint" =~ ^https?:// ]]; then
        log_warning "Prometheus endpoint should start with http:// or https://"
    fi
    
    if [[ $validation_errors -gt 0 ]]; then
        log_error "Layer 2 configuration validation failed with $validation_errors errors"
        return 1
    fi
    
    log_verbose "Layer 2 configuration validation passed"
    return 0
}

# Show configuration summary
show_layer2_config_summary() {
    if [[ "${VERBOSE:-false}" != "true" ]]; then
        return 0
    fi
    
    echo ""
    echo "=== Layer 2 Configuration Summary ==="
    echo "Storage Sub-Layer:"
    echo "  Ceph OSD Utilization Warning: $(get_layer2_config_int 'storage.ceph.osd_utilization_warning' '75')%"
    echo "  Ceph OSD Utilization Critical: $(get_layer2_config_int 'storage.ceph.osd_utilization_critical' '85')%"
    echo "  MinIO Storage Warning: $(get_layer2_config_int 'storage.minio.storage_utilization_warning' '65')%"
    echo "  PVC Utilization Warning: $(get_layer2_config_int 'storage.kubernetes_storage.pvc_utilization_warning' '65')%"
    echo "Network Sub-Layer:"
    echo "  DNS Latency Warning: $(get_layer2_config_int 'network.coredns.dns_latency_warning_ms' '50')ms"
    echo "  DNS Error Rate Warning: $(get_layer2_config_float 'network.coredns.dns_error_rate_warning' '1.0')%"
    echo "  Ingress P99 Latency Warning: $(get_layer2_config_int 'network.ingress.request_latency_p99_warning_ms' '500')ms"
    echo "  Ingress 5xx Rate Warning: $(get_layer2_config_float 'network.ingress.http_5xx_rate_warning' '1.0')%"
    echo "Alert Configuration:"
    echo "  Storage Alerts: $(get_layer2_config_bool 'alerting.enable_storage_alerts' 'true')"
    echo "  Network Alerts: $(get_layer2_config_bool 'alerting.enable_network_alerts' 'true')"
    echo ""
}

# Get array values from YAML
get_layer2_config_array() {
    local key="$1"
    local yq_cmd
    yq_cmd=$(get_yq_cmd)
    
    if ! "$yq_cmd" eval ".$key | @json" "$LAYER2_CONFIG_FILE" 2>/dev/null; then
        echo "[]"
    fi
}

# Check if configuration key exists
layer2_config_exists() {
    local key="$1"
    local yq_cmd
    yq_cmd=$(get_yq_cmd)
    
    "$yq_cmd" eval "has(\"$key\")" "$LAYER2_CONFIG_FILE" 2>/dev/null | grep -q "true"
}

# Export configuration for environment variable access
export_layer2_config() {
    local prefix="${1:-LAYER2}"
    
    # Export key configuration values as environment variables
    export "${prefix}_CEPH_OSD_WARNING=$(get_layer2_config_int 'storage.ceph.osd_utilization_warning' '75')"
    export "${prefix}_CEPH_OSD_CRITICAL=$(get_layer2_config_int 'storage.ceph.osd_utilization_critical' '85')"
    export "${prefix}_MINIO_STORAGE_WARNING=$(get_layer2_config_int 'storage.minio.storage_utilization_warning' '65')"
    export "${prefix}_PVC_WARNING=$(get_layer2_config_int 'storage.kubernetes_storage.pvc_utilization_warning' '65')"
    export "${prefix}_DNS_LATENCY_WARNING=$(get_layer2_config_int 'network.coredns.dns_latency_warning_ms' '50')"
    export "${prefix}_INGRESS_P99_WARNING=$(get_layer2_config_int 'network.ingress.request_latency_p99_warning_ms' '500')"
    
    log_debug "Layer 2 configuration exported with prefix: $prefix"
}