#!/bin/bash

# Layer 3: Debezium CDC Monitoring Module
# Monitors Debezium connector status, lag, offset progress, and error rates

# Get the kubernetes kubectl command (k0s or kubectl)
get_kubectl_cmd() {
    get_k8s_kubectl
}

# Check if Debezium is available
check_debezium_available() {
    log_debug "Checking if Debezium is available..."
    
    local kubectl_cmd
    kubectl_cmd=$(get_kubectl_cmd) || return 1
    
    local debezium_namespace
    debezium_namespace=$(get_layer3_config "debezium.kubernetes.namespace" "debezium")
    
    local debezium_pods
    debezium_pods=$($kubectl_cmd get pods -n "$debezium_namespace" --no-headers 2>/dev/null | grep -c debezium)
    
    if [[ $debezium_pods -eq 0 ]]; then
        log_debug "No Debezium pods found in namespace $debezium_namespace"
        return 1
    fi
    
    log_debug "Found $debezium_pods Debezium pods"
    return 0
}

# Check Debezium connector status
check_debezium_connector_status() {
    local status=0
    
    log_debug "Checking Debezium connector status..."
    
    if ! check_debezium_available; then
        log_debug "Debezium not available, skipping connector status check"
        return 0
    fi
    
    local kubectl_cmd debezium_namespace
    kubectl_cmd=$(get_kubectl_cmd)
    debezium_namespace=$(get_layer3_config "debezium.kubernetes.namespace" "debezium")
    
    # Check Kafka Connect pods (Debezium runs on Kafka Connect)
    local connect_pods
    connect_pods=$($kubectl_cmd get pods -n "$debezium_namespace" -l app=kafka-connect --no-headers 2>/dev/null | grep Running | wc -l)
    
    if [[ $connect_pods -eq 0 ]]; then
        report_issue "CRITICAL" "Debezium Connectors" \
            "No running Kafka Connect pods found for Debezium" \
            "Check Kafka Connect deployment and pod status" "3"
        status=2
    fi
    
    # Check for failed pods
    local failed_pods
    failed_pods=$($kubectl_cmd get pods -n "$debezium_namespace" --field-selector=status.phase=Failed --no-headers 2>/dev/null | wc -l)
    
    if [[ $failed_pods -gt 0 ]]; then
        report_issue "WARNING" "Debezium Pod Failures" \
            "Found $failed_pods failed Debezium-related pods" \
            "Investigate failed pods and check pod logs" "3"
        [[ $status -eq 0 ]] && status=1
    fi
    
    log_debug "Debezium connector status check completed"
    return $status
}

# Check Debezium lag monitoring
check_debezium_lag() {
    local status=0
    
    log_debug "Checking Debezium lag..."
    
    if ! check_debezium_available; then
        log_debug "Debezium not available, skipping lag check"
        return 0
    fi
    
    # This would typically involve querying Kafka Connect REST API for connector metrics
    # For now, this is a placeholder for lag monitoring
    local lag_warning lag_critical
    lag_warning=$(get_layer3_config_int "debezium.lag_warning_ms" "30000")
    lag_critical=$(get_layer3_config_int "debezium.lag_critical_ms" "300000")
    
    # Placeholder: In a real implementation, you would query the Kafka Connect REST API
    # or use JMX metrics to get actual lag information
    
    log_debug "Debezium lag check completed (placeholder implementation)"
    return $status
}

# Check Debezium offset progress
check_debezium_offsets() {
    local status=0
    
    log_debug "Checking Debezium offset progress..."
    
    if ! check_debezium_available; then
        log_debug "Debezium not available, skipping offset check"
        return 0
    fi
    
    # This would typically involve monitoring offset topics and connector progress
    # For now, this is a placeholder for offset monitoring
    
    log_debug "Debezium offset check completed (placeholder implementation)"
    return $status
}

# Monitor Debezium connectors
monitor_debezium_connectors() {
    local status=0
    
    log_verbose "Monitoring Debezium connectors..."
    
    local monitoring_enabled
    monitoring_enabled=$(get_layer3_config_bool "debezium.monitoring_enabled" "true")
    
    if [[ "$monitoring_enabled" != "true" ]]; then
        log_debug "Debezium monitoring is disabled"
        return 0
    fi
    
    check_debezium_connector_status || status=1
    
    log_debug "Debezium connectors monitoring completed with status: $status"
    return $status
}

# Monitor Debezium lag
monitor_debezium_lag() {
    local status=0
    
    log_verbose "Monitoring Debezium lag..."
    
    local monitoring_enabled
    monitoring_enabled=$(get_layer3_config_bool "debezium.monitoring_enabled" "true")
    
    if [[ "$monitoring_enabled" != "true" ]]; then
        log_debug "Debezium monitoring is disabled"
        return 0
    fi
    
    check_debezium_lag || status=1
    
    log_debug "Debezium lag monitoring completed with status: $status"
    return $status
}

# Monitor Debezium offsets
monitor_debezium_offsets() {
    local status=0
    
    log_verbose "Monitoring Debezium offsets..."
    
    local monitoring_enabled
    monitoring_enabled=$(get_layer3_config_bool "debezium.monitoring_enabled" "true")
    
    if [[ "$monitoring_enabled" != "true" ]]; then
        log_debug "Debezium monitoring is disabled"
        return 0
    fi
    
    check_debezium_offsets || status=1
    
    log_debug "Debezium offsets monitoring completed with status: $status"
    return $status
}