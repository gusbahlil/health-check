#!/bin/bash

# Layer 2: MinIO Service Monitoring
# Monitors MinIO object storage service health, performance, and utilization

set -euo pipefail

# Source shared utilities and configuration
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
LAYER2_DIR="$(cd "$SCRIPT_DIR/../.." && pwd)"
source "$LAYER2_DIR/../../shared/utils.sh"
source "$LAYER2_DIR/config/config-loader.sh"

check_minio_service_health() {
    local status=0
    
    log_debug "Checking MinIO service health..."
    
    # Check if MinIO monitoring is enabled
    if [[ "$(get_layer2_config_bool 'storage.minio.service_check_enabled' 'true')" != "true" ]]; then
        log_verbose "MinIO service monitoring disabled in configuration"
        return 0
    fi
    
    # Get MinIO API endpoints from configuration
    local api_endpoints
    api_endpoints=$(get_layer2_config_array 'endpoints.minio_api_endpoints')
    
    # If no endpoints configured, try to discover MinIO services
    if [[ "$api_endpoints" == "[]" ]]; then
        log_debug "No MinIO endpoints configured, attempting service discovery..."
        
        # Try to find MinIO services via Kubernetes
        if check_command "kubectl"; then
            local k8s_kubectl
            k8s_kubectl=$(get_k8s_kubectl)
            
            local minio_services
            if minio_services=$($k8s_kubectl get services -A -o jsonpath='{range .items[?(@.spec.ports[0].port==9000)]}{.metadata.namespace}/{.metadata.name}:{.spec.clusterIP}:9000{"\n"}{end}' 2>/dev/null); then
                if [[ -n "$minio_services" ]]; then
                    log_verbose "Discovered MinIO services: $minio_services"
                    # Use first discovered service for health check
                    local first_endpoint
                    first_endpoint=$(echo "$minio_services" | head -1 | cut -d: -f2-3)
                    api_endpoints="[\"http://$first_endpoint\"]"
                fi
            fi
        fi
        
        # If still no endpoints, try localhost
        if [[ "$api_endpoints" == "[]" ]]; then
            log_verbose "No MinIO services discovered, trying localhost"
            api_endpoints='["http://localhost:9000"]'
        fi
    fi
    
    # Parse endpoints JSON array
    local endpoints_list
    if ! endpoints_list=$(echo "$api_endpoints" | jq -r '.[]' 2>/dev/null); then
        log_verbose "No valid MinIO endpoints found"
        return 0
    fi
    
    local api_timeout
    api_timeout=$(get_layer2_config_int 'storage.minio.api_timeout_s' '10')
    
    local healthy_endpoints=0 total_endpoints=0
    
    # Test each endpoint
    while IFS= read -r endpoint; do
        [[ -z "$endpoint" ]] && continue
        ((total_endpoints++))
        
        log_debug "Testing MinIO endpoint: $endpoint"
        
        # Test MinIO health endpoint
        if check_command "curl"; then
            local health_url="${endpoint}/minio/health/live"
            
            if curl -sf --max-time "$api_timeout" "$health_url" >/dev/null 2>&1; then
                log_verbose "MinIO endpoint $endpoint is healthy"
                ((healthy_endpoints++))
            else
                log_verbose "MinIO endpoint $endpoint is not responding"
                
                # Try readiness check as fallback
                local ready_url="${endpoint}/minio/health/ready"
                if curl -sf --max-time "$api_timeout" "$ready_url" >/dev/null 2>&1; then
                    log_verbose "MinIO endpoint $endpoint is ready (fallback check)"
                    ((healthy_endpoints++))
                else
                    log_warning "MinIO endpoint $endpoint failed both health checks"
                fi
            fi
        else
            log_verbose "curl not available, skipping endpoint health check"
        fi
    done <<< "$endpoints_list"
    
    # Evaluate overall health
    if [[ $total_endpoints -eq 0 ]]; then
        log_verbose "No MinIO endpoints configured or discovered"
        return 0
    fi
    
    if [[ $healthy_endpoints -eq 0 ]]; then
        report_issue "layer2" "CRITICAL" "minio_service_health" \
            "Critical: All MinIO endpoints ($total_endpoints) are unhealthy or unreachable" \
            "Check MinIO service status and network connectivity"
        status=2
    elif [[ $healthy_endpoints -lt $total_endpoints ]]; then
        local unhealthy_count=$((total_endpoints - healthy_endpoints))
        report_issue "layer2" "WARNING" "minio_service_health" \
            "Warning: $unhealthy_count of $total_endpoints MinIO endpoints are unhealthy" \
            "Check failed MinIO instances and restore service"
        status=1
    fi
    
    log_verbose "MinIO service health: $healthy_endpoints/$total_endpoints endpoints healthy"
    return $status
}

check_minio_storage_utilization() {
    local status=0
    
    log_debug "Checking MinIO storage utilization..."
    
    if ! check_command "mc"; then
        log_verbose "MinIO client (mc) not available, skipping storage utilization check"
        return 0
    fi
    
    # Try to get storage info using mc admin info
    local storage_info
    if storage_info=$(mc admin info local 2>/dev/null); then
        log_debug "Retrieved MinIO storage info"
        
        # Parse storage utilization from admin info
        local total_space used_space
        total_space=$(echo "$storage_info" | grep -i "total.*space" | grep -o '[0-9.]\+[KMGT]*B' | head -1)
        used_space=$(echo "$storage_info" | grep -i "used.*space" | grep -o '[0-9.]\+[KMGT]*B' | head -1)
        
        if [[ -n "$total_space" && -n "$used_space" ]]; then
            # Convert to bytes for calculation (simplified approach)
            local utilization_percent
            if utilization_percent=$(calculate_storage_utilization "$used_space" "$total_space"); then
                log_verbose "MinIO storage utilization: ${utilization_percent}%"
                
                # Check against thresholds
                local warning_threshold critical_threshold
                warning_threshold=$(get_layer2_config_int 'storage.minio.storage_utilization_warning' '65')
                critical_threshold=$(get_layer2_config_int 'storage.minio.storage_utilization_critical' '80')
                
                if [[ ${utilization_percent} -ge $critical_threshold ]]; then
                    report_issue "layer2" "CRITICAL" "minio_storage_utilization" \
                        "Critical: MinIO storage utilization is ${utilization_percent}% (threshold: $critical_threshold%)" \
                        "Free up space or add more storage capacity immediately"
                    status=2
                elif [[ ${utilization_percent} -ge $warning_threshold ]]; then
                    report_issue "layer2" "WARNING" "minio_storage_utilization" \
                        "Warning: MinIO storage utilization is ${utilization_percent}% (threshold: $warning_threshold%)" \
                        "Monitor storage usage and plan for capacity expansion"
                    status=1
                fi
            fi
        fi
    else
        log_verbose "Unable to retrieve MinIO storage information (mc admin info failed)"
    fi
    
    return $status
}

calculate_storage_utilization() {
    local used="$1"
    local total="$2"
    
    # Simple calculation for common units (simplified implementation)
    local used_bytes total_bytes
    
    case "$used" in
        *TB) used_bytes=$(echo "$used" | sed 's/TB//' | awk '{print int($1 * 1099511627776)}') ;;
        *GB) used_bytes=$(echo "$used" | sed 's/GB//' | awk '{print int($1 * 1073741824)}') ;;
        *MB) used_bytes=$(echo "$used" | sed 's/MB//' | awk '{print int($1 * 1048576)}') ;;
        *KB) used_bytes=$(echo "$used" | sed 's/KB//' | awk '{print int($1 * 1024)}') ;;
        *B)  used_bytes=$(echo "$used" | sed 's/B//') ;;
        *)   return 1 ;;
    esac
    
    case "$total" in
        *TB) total_bytes=$(echo "$total" | sed 's/TB//' | awk '{print int($1 * 1099511627776)}') ;;
        *GB) total_bytes=$(echo "$total" | sed 's/GB//' | awk '{print int($1 * 1073741824)}') ;;
        *MB) total_bytes=$(echo "$total" | sed 's/MB//' | awk '{print int($1 * 1048576)}') ;;
        *KB) total_bytes=$(echo "$total" | sed 's/KB//' | awk '{print int($1 * 1024)}') ;;
        *B)  total_bytes=$(echo "$total" | sed 's/B//') ;;
        *)   return 1 ;;
    esac
    
    if [[ $total_bytes -gt 0 ]] && command -v bc >/dev/null 2>&1; then
        echo "scale=0; ($used_bytes * 100) / $total_bytes" | bc
    else
        return 1
    fi
}

check_minio_performance() {
    local status=0
    
    log_debug "Checking MinIO performance metrics..."
    
    if ! check_command "mc"; then
        log_verbose "MinIO client (mc) not available, skipping performance check"
        return 0
    fi
    
    # Try to get performance info using mc admin info
    local admin_info
    if admin_info=$(mc admin info local 2>/dev/null); then
        # Look for performance indicators in the output
        local network_info
        network_info=$(echo "$admin_info" | grep -i "network\|bandwidth\|throughput" || echo "")
        
        if [[ -n "$network_info" ]]; then
            log_verbose "MinIO performance info: $network_info"
        fi
        
        # Check if there are any performance-related errors or warnings
        if echo "$admin_info" | grep -qi "error\|fail\|timeout"; then
            report_issue "layer2" "WARNING" "minio_performance" \
                "Warning: MinIO performance issues detected in admin info" \
                "Review MinIO cluster performance and network connectivity"
            status=1
        fi
    fi
    
    # Test basic connectivity performance with a simple operation
    if mc ls local/ >/dev/null 2>&1; then
        log_verbose "MinIO basic operations are responsive"
    else
        report_issue "layer2" "WARNING" "minio_performance" \
            "Warning: MinIO basic operations (ls) are slow or failing" \
            "Check MinIO service performance and resource availability"
        status=1
    fi
    
    return $status
}

check_minio_replication() {
    local status=0
    
    log_debug "Checking MinIO replication status..."
    
    # Check if replication monitoring is enabled
    if [[ "$(get_layer2_config_bool 'storage.minio.replication_check_enabled' 'true')" != "true" ]]; then
        log_verbose "MinIO replication monitoring disabled in configuration"
        return 0
    fi
    
    if ! check_command "mc"; then
        log_verbose "MinIO client (mc) not available, skipping replication check"
        return 0
    fi
    
    # Try to get replication status
    local replication_info
    if replication_info=$(mc admin replicate info local 2>/dev/null); then
        log_verbose "MinIO replication info retrieved"
        
        # Check for replication issues
        if echo "$replication_info" | grep -qi "error\|fail\|lag\|behind"; then
            local lag_warning lag_critical
            lag_warning=$(get_layer2_config_int 'storage.minio.replication_lag_warning_s' '300')
            lag_critical=$(get_layer2_config_int 'storage.minio.replication_lag_critical_s' '900')
            
            # Parse lag information if available
            local lag_seconds
            lag_seconds=$(echo "$replication_info" | grep -o '[0-9]\+s\|[0-9]\+ seconds' | head -1 | grep -o '[0-9]\+' || echo "0")
            
            if [[ $lag_seconds -ge $lag_critical ]]; then
                report_issue "layer2" "CRITICAL" "minio_replication" \
                    "Critical: MinIO replication lag is ${lag_seconds}s (threshold: ${lag_critical}s)" \
                    "Investigate and resolve replication issues immediately"
                status=2
            elif [[ $lag_seconds -ge $lag_warning ]]; then
                report_issue "layer2" "WARNING" "minio_replication" \
                    "Warning: MinIO replication lag is ${lag_seconds}s (threshold: ${lag_warning}s)" \
                    "Monitor replication status and investigate if lag persists"
                status=1
            fi
        fi
    else
        log_verbose "MinIO replication info not available (may not be configured)"
    fi
    
    return $status
}

check_minio_uptime() {
    local status=0
    
    log_debug "Checking MinIO uptime..."
    
    # Check if uptime monitoring is enabled
    if [[ "$(get_layer2_config_bool 'storage.minio.uptime_check_enabled' 'true')" != "true" ]]; then
        log_verbose "MinIO uptime monitoring disabled in configuration"
        return 0
    fi
    
    if ! check_command "mc"; then
        log_verbose "MinIO client (mc) not available, skipping uptime check"
        return 0
    fi
    
    # Get server info to check uptime
    local server_info
    if server_info=$(mc admin info local 2>/dev/null); then
        # Look for uptime information
        local uptime_info
        uptime_info=$(echo "$server_info" | grep -i "uptime\|started\|running" || echo "")
        
        if [[ -n "$uptime_info" ]]; then
            log_verbose "MinIO uptime: $uptime_info"
            
            # Check if uptime indicates recent restarts
            if echo "$uptime_info" | grep -qE "seconds|[0-9]+s|minute|[0-9]+m"; then
                report_issue "layer2" "WARNING" "minio_uptime" \
                    "Warning: MinIO service appears to have restarted recently: $uptime_info" \
                    "Check MinIO logs for restart cause and ensure service stability"
                status=1
            fi
        fi
    fi
    
    return $status
}

monitor_minio_storage() {
    local overall_status=0
    
    log_debug "Starting MinIO storage monitoring..."
    
    # Run all MinIO checks
    check_minio_service_health || overall_status=1
    check_minio_storage_utilization || overall_status=1
    check_minio_performance || overall_status=1
    check_minio_replication || overall_status=1
    check_minio_uptime || overall_status=1
    
    log_debug "MinIO storage monitoring completed with status: $overall_status"
    return $overall_status
}

# Main execution (when run directly)
if [[ "${BASH_SOURCE[0]}" == "${0}" ]]; then
    # Load Layer 2 configuration
    load_layer2_config || exit 1
    
    # Run MinIO monitoring
    monitor_minio_storage
    exit $?
fi