#!/bin/bash

# Layer 3: Dapr Monitoring Module
# Monitors Dapr sidecars, component bindings, and actor performance

# Get the kubernetes kubectl command (k0s or kubectl)
get_kubectl_cmd() {
    get_k8s_kubectl
}

# Check if Dapr is available
check_dapr_available() {
    log_debug "Checking if Dapr is available..."
    
    local kubectl_cmd
    kubectl_cmd=$(get_kubectl_cmd) || return 1
    
    local dapr_namespace
    dapr_namespace=$(get_layer3_config "dapr.kubernetes.dapr_system_namespace" "dapr-system")
    
    # Check if Dapr control plane pods are running
    local dapr_pods
    dapr_pods=$($kubectl_cmd get pods -n "$dapr_namespace" --no-headers 2>/dev/null | grep -c Running)
    
    if [[ $dapr_pods -eq 0 ]]; then
        log_debug "No Dapr control plane pods found in namespace $dapr_namespace"
        return 1
    fi
    
    log_debug "Found $dapr_pods running Dapr control plane pods"
    return 0
}

# Check Dapr sidecar health
check_dapr_sidecar_health() {
    local status=0
    
    log_debug "Checking Dapr sidecar health..."
    
    if ! check_dapr_available; then
        log_debug "Dapr not available, skipping sidecar health check"
        return 0
    fi
    
    local kubectl_cmd
    kubectl_cmd=$(get_kubectl_cmd)
    
    # Get critical applications list
    local critical_apps
    critical_apps=$(get_layer3_config "dapr.critical_applications" "")
    
    if [[ -n "$critical_apps" ]]; then
        # Parse critical apps (this is simplified - would need better YAML array parsing)
        local apps_array
        IFS=',' read -ra apps_array <<< "$critical_apps"
        
        for app in "${apps_array[@]}"; do
            app=$(echo "$app" | tr -d ' "[]')
            [[ -z "$app" ]] && continue
            
            # Look for pods with Dapr sidecars for this app
            local app_pods
            app_pods=$($kubectl_cmd get pods --all-namespaces -l app="$app" --no-headers 2>/dev/null)
            
            if [[ -n "$app_pods" ]]; then
                while IFS= read -r line; do
                    [[ -z "$line" ]] && continue
                    
                    local namespace pod_name ready_status
                    namespace=$(echo "$line" | awk '{print $1}')
                    pod_name=$(echo "$line" | awk '{print $2}')
                    ready_status=$(echo "$line" | awk '{print $3}')
                    
                    # Check if pod has Dapr sidecar (indicated by 2+ containers)
                    local container_count
                    container_count=$($kubectl_cmd get pod "$pod_name" -n "$namespace" -o jsonpath='{.spec.containers[*].name}' 2>/dev/null | wc -w)
                    
                    if [[ $container_count -ge 2 ]]; then
                        # Check sidecar container health
                        local daprd_ready
                        daprd_ready=$($kubectl_cmd get pod "$pod_name" -n "$namespace" -o jsonpath='{.status.containerStatuses[?(@.name=="daprd")].ready}' 2>/dev/null)
                        
                        if [[ "$daprd_ready" != "true" ]]; then
                            report_issue "CRITICAL" "Dapr Sidecar" \
                                "Dapr sidecar not ready for critical app $app in pod $pod_name" \
                                "Check Dapr sidecar logs and container health" "3"
                            status=2
                        fi
                        
                        # Check restart count
                        local restart_count
                        restart_count=$($kubectl_cmd get pod "$pod_name" -n "$namespace" -o jsonpath='{.status.containerStatuses[?(@.name=="daprd")].restartCount}' 2>/dev/null || echo "0")
                        
                        local restart_warning
                        restart_warning=$(get_layer3_config_int "dapr.sidecar_restart_warning_count" "3")
                        
                        if [[ $restart_count -ge $restart_warning ]]; then
                            report_issue "WARNING" "Dapr Sidecar Restarts" \
                                "Dapr sidecar for $app has restarted $restart_count times" \
                                "Investigate sidecar stability and resource allocation" "3"
                            [[ $status -eq 0 ]] && status=1
                        fi
                    fi
                    
                done <<< "$app_pods"
            else
                log_debug "No pods found for critical application: $app"
            fi
        done
    fi
    
    log_debug "Dapr sidecar health check completed"
    return $status
}

# Check Dapr component health
check_dapr_component_health() {
    local status=0
    
    log_debug "Checking Dapr component health..."
    
    if ! check_dapr_available; then
        log_debug "Dapr not available, skipping component health check"
        return 0
    fi
    
    local kubectl_cmd
    kubectl_cmd=$(get_kubectl_cmd)
    
    # Check Dapr components across all namespaces
    local components
    components=$($kubectl_cmd get components --all-namespaces --no-headers 2>/dev/null)
    
    if [[ -n "$components" ]]; then
        while IFS= read -r line; do
            [[ -z "$line" ]] && continue
            
            local namespace component_name
            namespace=$(echo "$line" | awk '{print $1}')
            component_name=$(echo "$line" | awk '{print $2}')
            
            # Basic component health check (this could be enhanced with actual component testing)
            log_debug "Found Dapr component: $component_name in namespace $namespace"
            
        done <<< "$components"
    else
        log_debug "No Dapr components found"
    fi
    
    # Check Dapr control plane health
    local dapr_namespace
    dapr_namespace=$(get_layer3_config "dapr.kubernetes.dapr_system_namespace" "dapr-system")
    
    # Check operator health
    local operator_status
    operator_status=$($kubectl_cmd get pods -n "$dapr_namespace" -l app=dapr-operator --no-headers 2>/dev/null | grep -c Running)
    
    if [[ $operator_status -eq 0 ]]; then
        report_issue "CRITICAL" "Dapr Operator" \
            "Dapr operator is not running" \
            "Check Dapr operator deployment and logs" "3"
        status=2
    fi
    
    # Check placement service health
    local placement_status
    placement_status=$($kubectl_cmd get pods -n "$dapr_namespace" -l app=dapr-placement-server --no-headers 2>/dev/null | grep -c Running)
    
    if [[ $placement_status -eq 0 ]]; then
        report_issue "WARNING" "Dapr Placement" \
            "Dapr placement service is not running" \
            "Check Dapr placement service deployment for actor-enabled applications" "3"
        [[ $status -eq 0 ]] && status=1
    fi
    
    log_debug "Dapr component health check completed"
    return $status
}

# Monitor Dapr sidecars
monitor_dapr_sidecars() {
    local status=0
    
    log_verbose "Monitoring Dapr sidecars..."
    
    local monitoring_enabled
    monitoring_enabled=$(get_layer3_config_bool "dapr.monitoring_enabled" "true")
    
    if [[ "$monitoring_enabled" != "true" ]]; then
        log_debug "Dapr monitoring is disabled"
        return 0
    fi
    
    check_dapr_sidecar_health || status=1
    
    log_debug "Dapr sidecars monitoring completed with status: $status"
    return $status
}

# Monitor Dapr components
monitor_dapr_components() {
    local status=0
    
    log_verbose "Monitoring Dapr components..."
    
    local monitoring_enabled
    monitoring_enabled=$(get_layer3_config_bool "dapr.monitoring_enabled" "true")
    
    if [[ "$monitoring_enabled" != "true" ]]; then
        log_debug "Dapr monitoring is disabled"
        return 0
    fi
    
    check_dapr_component_health || status=1
    
    log_debug "Dapr components monitoring completed with status: $status"
    return $status
}

# Monitor Dapr actors (placeholder)
monitor_dapr_actors() {
    local status=0
    
    log_verbose "Monitoring Dapr actors..."
    
    local monitoring_enabled
    monitoring_enabled=$(get_layer3_config_bool "dapr.monitoring_enabled" "true")
    
    if [[ "$monitoring_enabled" != "true" ]]; then
        log_debug "Dapr monitoring is disabled"
        return 0
    fi
    
    # Actor performance monitoring would typically involve metrics collection
    # This is a placeholder for more detailed actor monitoring
    
    log_debug "Dapr actors monitoring completed with status: $status"
    return $status
}