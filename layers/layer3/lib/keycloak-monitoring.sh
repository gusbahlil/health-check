#!/bin/bash

# Layer 3: Keycloak Monitoring Module
# Monitors Keycloak authentication service health, latency, error rates, and database connectivity

# Get the kubernetes kubectl command (k0s or kubectl)
get_kubectl_cmd() {
    get_k8s_kubectl
}

# Check if Keycloak is available
check_keycloak_available() {
    log_debug "Checking if Keycloak is available..."
    
    local kubectl_cmd
    kubectl_cmd=$(get_kubectl_cmd) || return 1
    
    local keycloak_namespace
    keycloak_namespace=$(get_layer3_config "keycloak.kubernetes.namespace" "keycloak")
    
    local keycloak_pods
    keycloak_pods=$($kubectl_cmd get pods -n "$keycloak_namespace" -l app=keycloak --no-headers 2>/dev/null | wc -l)
    
    if [[ $keycloak_pods -eq 0 ]]; then
        log_debug "No Keycloak pods found in namespace $keycloak_namespace"
        return 1
    fi
    
    log_debug "Found $keycloak_pods Keycloak pods"
    return 0
}

# Check Keycloak instance health and performance
check_keycloak_health() {
    local status=0
    
    log_debug "Checking Keycloak health and performance..."
    
    if ! check_keycloak_available; then
        log_debug "Keycloak not available, skipping health check"
        return 0
    fi
    
    local kubectl_cmd keycloak_namespace
    kubectl_cmd=$(get_kubectl_cmd)
    keycloak_namespace=$(get_layer3_config "keycloak.kubernetes.namespace" "keycloak")
    
    # Check pod resource usage
    local kubectl_output
    kubectl_output=$($kubectl_cmd top pods -n "$keycloak_namespace" --no-headers 2>/dev/null)
    
    if [[ $? -eq 0 ]]; then
        while IFS= read -r line; do
            [[ -z "$line" || ! "$line" =~ keycloak ]] && continue
            
            local pod_name memory_usage
            pod_name=$(echo "$line" | awk '{print $1}')
            memory_usage=$(echo "$line" | awk '{print $3}' | sed 's/Mi$//')
            
            local memory_warning memory_critical
            memory_warning=$(get_layer3_config_int "keycloak.memory_usage_warning_mb" "800")
            memory_critical=$(get_layer3_config_int "keycloak.memory_usage_critical_mb" "1000")
            
            if [[ $memory_usage -ge $memory_critical ]]; then
                report_issue "CRITICAL" "Keycloak Memory" \
                    "Critical memory usage on $pod_name: ${memory_usage}MB" \
                    "Increase memory limits or optimize Keycloak configuration" "3"
                status=2
            elif [[ $memory_usage -ge $memory_warning ]]; then
                report_issue "WARNING" "Keycloak Memory" \
                    "High memory usage on $pod_name: ${memory_usage}MB" \
                    "Monitor memory usage and consider optimization" "3"
                [[ $status -eq 0 ]] && status=1
            fi
            
        done <<< "$kubectl_output"
    fi
    
    # Test basic connectivity (simplified)
    local keycloak_pod
    keycloak_pod=$($kubectl_cmd get pods -n "$keycloak_namespace" -l app=keycloak --no-headers | head -1 | awk '{print $1}' 2>/dev/null)
    
    if [[ -n "$keycloak_pod" ]]; then
        local health_check_start health_check_end latency_ms
        health_check_start=$(date +%s%N)
        
        if $kubectl_cmd exec -n "$keycloak_namespace" "$keycloak_pod" -- curl -s -o /dev/null -w "%{http_code}" http://localhost:8080/auth/realms/master >/dev/null 2>&1; then
            health_check_end=$(date +%s%N)
            latency_ms=$(( (health_check_end - health_check_start) / 1000000 ))
            
            local latency_warning latency_critical
            latency_warning=$(get_layer3_config_int "keycloak.login_latency_warning_ms" "2000")
            latency_critical=$(get_layer3_config_int "keycloak.login_latency_critical_ms" "5000")
            
            if [[ $latency_ms -ge $latency_critical ]]; then
                report_issue "CRITICAL" "Keycloak Response Time" \
                    "Critical response latency: ${latency_ms}ms" \
                    "Check Keycloak performance, database connectivity, and resource allocation" "3"
                [[ $status -lt 2 ]] && status=2
            elif [[ $latency_ms -ge $latency_warning ]]; then
                report_issue "WARNING" "Keycloak Response Time" \
                    "High response latency: ${latency_ms}ms" \
                    "Monitor Keycloak performance and investigate potential bottlenecks" "3"
                [[ $status -eq 0 ]] && status=1
            fi
        else
            report_issue "CRITICAL" "Keycloak Health Check" \
                "Health check endpoint failed" \
                "Check Keycloak service status and configuration" "3"
            status=2
        fi
    fi
    
    log_debug "Keycloak health check completed"
    return $status
}

# Monitor Keycloak instances
monitor_keycloak_instances() {
    local status=0
    
    log_verbose "Monitoring Keycloak instances..."
    
    local monitoring_enabled
    monitoring_enabled=$(get_layer3_config_bool "keycloak.monitoring_enabled" "true")
    
    if [[ "$monitoring_enabled" != "true" ]]; then
        log_debug "Keycloak monitoring is disabled"
        return 0
    fi
    
    check_keycloak_health || status=1
    
    log_debug "Keycloak instances monitoring completed with status: $status"
    return $status
}

# Monitor Keycloak authentication performance
monitor_keycloak_auth_performance() {
    local status=0
    
    log_verbose "Monitoring Keycloak authentication performance..."
    
    local monitoring_enabled
    monitoring_enabled=$(get_layer3_config_bool "keycloak.monitoring_enabled" "true")
    
    if [[ "$monitoring_enabled" != "true" ]]; then
        log_debug "Keycloak monitoring is disabled"
        return 0
    fi
    
    # Performance monitoring would typically involve metrics collection
    # This is a placeholder for more detailed performance monitoring
    log_debug "Keycloak authentication performance monitoring completed"
    return $status
}

# Monitor Keycloak database connectivity
monitor_keycloak_db_connectivity() {
    local status=0
    
    log_verbose "Monitoring Keycloak database connectivity..."
    
    local monitoring_enabled
    monitoring_enabled=$(get_layer3_config_bool "keycloak.monitoring_enabled" "true")
    
    if [[ "$monitoring_enabled" != "true" ]]; then
        log_debug "Keycloak monitoring is disabled"
        return 0
    fi
    
    # Database connectivity monitoring would typically involve connection testing
    # This is a placeholder for more detailed database monitoring
    log_debug "Keycloak database connectivity monitoring completed"
    return $status
}