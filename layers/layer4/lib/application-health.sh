#!/bin/bash

# Layer 4: Application & Pod Health Monitoring
# Monitors readiness/liveness probes, CPU throttling, and pod restarts

# Check if application health monitoring is enabled
is_application_health_monitoring_enabled() {
    local enabled
    enabled=$(get_layer4_config_bool "application_health.monitoring_enabled" "true")
    [[ "$enabled" == "true" ]]
}

# Get kubectl command for k8s operations
get_kubectl_cmd() {
    if command -v kubectl &>/dev/null; then
        echo "kubectl"
    else
        get_k8s_kubectl
    fi
}

# Get pods for application monitoring
get_application_pods() {
    local kubectl_cmd
    kubectl_cmd=$(get_kubectl_cmd)
    
    local namespaces
    mapfile -t namespaces < <(get_layer4_config_array "application_health.pod_discovery.namespaces")
    
    if [[ ${#namespaces[@]} -eq 0 ]]; then
        namespaces=("default" "apps" "microservices")
    fi
    
    local pod_patterns
    mapfile -t pod_patterns < <(get_layer4_config_array "application_health.pod_discovery.pod_patterns")
    
    if [[ ${#pod_patterns[@]} -eq 0 ]]; then
        pod_patterns=("*-app-*" "*-service-*" "*-worker-*")
    fi
    
    local all_pods=""
    
    for namespace in "${namespaces[@]}"; do
        if [[ -n "$namespace" ]]; then
            log_debug "Discovering application pods in namespace: $namespace"
            
            # Get all pods in the namespace
            local pods
            pods=$("$kubectl_cmd" get pods -n "$namespace" -o jsonpath='{.items[*].metadata.name}' 2>/dev/null || echo "")
            
            if [[ -n "$pods" ]]; then
                for pod in $pods; do
                    # Check if pod matches any pattern
                    for pattern in "${pod_patterns[@]}"; do
                        if [[ -n "$pattern" && "$pod" == $pattern ]]; then
                            all_pods="${all_pods}${namespace}/${pod} "
                            break
                        fi
                    done
                done
            fi
        fi
    done
    
    echo "$all_pods"
}

# Check readiness probe status
check_readiness_probes() {
    if ! is_application_health_monitoring_enabled; then
        log_debug "Application health monitoring disabled, skipping readiness probe checks"
        return 0
    fi
    
    log_verbose "Checking application readiness probe status"
    
    local status=0
    local kubectl_cmd
    kubectl_cmd=$(get_kubectl_cmd)
    
    local failure_warning_count
    local failure_critical_count
    local failure_duration_warning
    local failure_duration_critical
    
    failure_warning_count=$(get_layer4_config_int "application_health.readiness_probes.failure_warning_count" "1")
    failure_critical_count=$(get_layer4_config_int "application_health.readiness_probes.failure_critical_count" "3")
    failure_duration_warning=$(get_layer4_config_int "application_health.readiness_probes.failure_duration_warning_minutes" "2")
    failure_duration_critical=$(get_layer4_config_int "application_health.readiness_probes.failure_duration_critical_minutes" "5")
    
    local pods
    pods=$(get_application_pods)
    
    if [[ -n "$pods" ]]; then
        for pod_info in $pods; do
            local namespace
            local pod_name
            
            IFS='/' read -r namespace pod_name <<< "$pod_info"
            
            if [[ -n "$namespace" && -n "$pod_name" ]]; then
                log_debug "Checking readiness probe for pod: $namespace/$pod_name"
                
                # Get pod readiness status
                local ready_status
                ready_status=$("$kubectl_cmd" get pod "$pod_name" -n "$namespace" \
                    -o jsonpath='{.status.conditions[?(@.type=="Ready")].status}' 2>/dev/null || echo "Unknown")
                
                if [[ "$ready_status" == "False" ]]; then
                    # Pod is not ready, check how long and failure count
                    local last_transition_time
                    last_transition_time=$("$kubectl_cmd" get pod "$pod_name" -n "$namespace" \
                        -o jsonpath='{.status.conditions[?(@.type=="Ready")].lastTransitionTime}' 2>/dev/null || echo "")
                    
                    if [[ -n "$last_transition_time" ]]; then
                        local failure_duration_minutes
                        failure_duration_minutes=$(get_time_diff_minutes "$last_transition_time")
                        
                        # Get readiness probe failure details
                        local readiness_reason
                        readiness_reason=$("$kubectl_cmd" get pod "$pod_name" -n "$namespace" \
                            -o jsonpath='{.status.conditions[?(@.type=="Ready")].reason}' 2>/dev/null || echo "Unknown")
                        
                        if [[ $failure_duration_minutes -ge $failure_duration_critical ]]; then
                            report_issue "CRITICAL" "Application-ReadinessProbe" \
                                "Pod $namespace/$pod_name readiness probe failing for ${failure_duration_minutes} minutes (reason: $readiness_reason)" \
                                "URGENT: Pod not receiving traffic - investigate readiness probe failure in $namespace/$pod_name" "4"
                            status=2
                        elif [[ $failure_duration_minutes -ge $failure_duration_warning ]]; then
                            report_issue "WARNING" "Application-ReadinessProbe" \
                                "Pod $namespace/$pod_name readiness probe failing for ${failure_duration_minutes} minutes (reason: $readiness_reason)" \
                                "Monitor readiness probe - pod may stop receiving traffic in $namespace/$pod_name" "4"
                            [[ $status -eq 0 ]] && status=1
                        fi
                        
                        # Check probe failure events
                        check_probe_failure_events "$namespace" "$pod_name" "readiness" "$failure_warning_count" "$failure_critical_count" || status=1
                    fi
                fi
            fi
        done
    else
        log_debug "No application pods found for readiness monitoring"
    fi
    
    return $status
}

# Check liveness probe status and restart patterns
check_liveness_probes() {
    if ! is_application_health_monitoring_enabled; then
        log_debug "Application health monitoring disabled, skipping liveness probe checks"
        return 0
    fi
    
    log_verbose "Checking application liveness probe status"
    
    local status=0
    local kubectl_cmd
    kubectl_cmd=$(get_kubectl_cmd)
    
    local failure_warning_count
    local failure_critical_count
    local restart_warning_count
    local restart_critical_count
    local restart_window
    
    failure_warning_count=$(get_layer4_config_int "application_health.liveness_probes.failure_warning_count" "1")
    failure_critical_count=$(get_layer4_config_int "application_health.liveness_probes.failure_critical_count" "2")
    restart_warning_count=$(get_layer4_config_int "application_health.liveness_probes.restart_warning_count" "1")
    restart_critical_count=$(get_layer4_config_int "application_health.liveness_probes.restart_critical_count" "3")
    restart_window=$(get_layer4_config_int "application_health.liveness_probes.restart_window_minutes" "30")
    
    local pods
    pods=$(get_application_pods)
    
    if [[ -n "$pods" ]]; then
        for pod_info in $pods; do
            local namespace
            local pod_name
            
            IFS='/' read -r namespace pod_name <<< "$pod_info"
            
            if [[ -n "$namespace" && -n "$pod_name" ]]; then
                log_debug "Checking liveness probe for pod: $namespace/$pod_name"
                
                # Get pod restart count
                local restart_count
                restart_count=$("$kubectl_cmd" get pod "$pod_name" -n "$namespace" \
                    -o jsonpath='{.status.containerStatuses[0].restartCount}' 2>/dev/null || echo "0")
                
                if [[ -n "$restart_count" && "$restart_count" != "0" ]]; then
                    # Check if restarts occurred within the monitoring window
                    local recent_restarts
                    recent_restarts=$(get_recent_restarts "$namespace" "$pod_name" "$restart_window")
                    
                    if [[ $recent_restarts -ge $restart_critical_count ]]; then
                        report_issue "CRITICAL" "Application-LivenessProbe" \
                            "Pod $namespace/$pod_name has $recent_restarts restarts within ${restart_window} minutes (total: $restart_count)" \
                            "URGENT: Investigate frequent pod restarts due to liveness probe failures in $namespace/$pod_name" "4"
                        status=2
                    elif [[ $recent_restarts -ge $restart_warning_count ]]; then
                        report_issue "WARNING" "Application-LivenessProbe" \
                            "Pod $namespace/$pod_name has $recent_restarts restarts within ${restart_window} minutes (total: $restart_count)" \
                            "Monitor pod stability - investigate liveness probe issues in $namespace/$pod_name" "4"
                        [[ $status -eq 0 ]] && status=1
                    fi
                fi
                
                # Check current liveness probe status
                local last_probe_time
                last_probe_time=$("$kubectl_cmd" get events -n "$namespace" --field-selector involvedObject.name="$pod_name" \
                    --sort-by='.lastTimestamp' -o jsonpath='{.items[-1:].lastTimestamp}' 2>/dev/null || echo "")
                
                if [[ -n "$last_probe_time" ]]; then
                    check_probe_failure_events "$namespace" "$pod_name" "liveness" "$failure_warning_count" "$failure_critical_count" || status=1
                fi
            fi
        done
    else
        log_debug "No application pods found for liveness monitoring"
    fi
    
    return $status
}

# Check CPU throttling levels
check_cpu_throttling() {
    if ! is_application_health_monitoring_enabled; then
        log_debug "Application health monitoring disabled, skipping CPU throttling checks"
        return 0
    fi
    
    log_verbose "Checking application CPU throttling"
    
    local status=0
    local kubectl_cmd
    kubectl_cmd=$(get_kubectl_cmd)
    
    local warning_percent
    local critical_percent
    local monitoring_window
    
    warning_percent=$(get_layer4_config_int "application_health.cpu_throttling.warning_percent" "25")
    critical_percent=$(get_layer4_config_int "application_health.cpu_throttling.critical_percent" "50")
    monitoring_window=$(get_layer4_config_int "application_health.cpu_throttling.monitoring_window_minutes" "10")
    
    local pods
    pods=$(get_application_pods)
    
    if [[ -n "$pods" ]]; then
        for pod_info in $pods; do
            local namespace
            local pod_name
            
            IFS='/' read -r namespace pod_name <<< "$pod_info"
            
            if [[ -n "$namespace" && -n "$pod_name" ]]; then
                log_debug "Checking CPU throttling for pod: $namespace/$pod_name"
                
                # Get CPU throttling metrics from cgroup stats
                local throttling_percent
                throttling_percent=$(get_cpu_throttling_percent "$namespace" "$pod_name" "$monitoring_window")
                
                if [[ -n "$throttling_percent" && "$throttling_percent" != "0" ]]; then
                    if (( $(echo "$throttling_percent >= $critical_percent" | bc -l 2>/dev/null || echo "0") )); then
                        report_issue "CRITICAL" "Application-CPUThrottling" \
                            "Pod $namespace/$pod_name CPU throttled ${throttling_percent}% of time in last ${monitoring_window} minutes" \
                            "URGENT: Scale pod or increase CPU limits for $namespace/$pod_name to prevent performance degradation" "4"
                        status=2
                    elif (( $(echo "$throttling_percent >= $warning_percent" | bc -l 2>/dev/null || echo "0") )); then
                        report_issue "WARNING" "Application-CPUThrottling" \
                            "Pod $namespace/$pod_name CPU throttled ${throttling_percent}% of time in last ${monitoring_window} minutes" \
                            "Monitor CPU usage and consider scaling $namespace/$pod_name if throttling continues" "4"
                        [[ $status -eq 0 ]] && status=1
                    fi
                fi
            fi
        done
    else
        log_debug "No application pods found for CPU throttling monitoring"
    fi
    
    return $status
}

# Check pod restart patterns and reasons
check_pod_restarts() {
    if ! is_application_health_monitoring_enabled; then
        log_debug "Application health monitoring disabled, skipping pod restart checks"
        return 0
    fi
    
    log_verbose "Checking application pod restart patterns"
    
    local status=0
    local kubectl_cmd
    kubectl_cmd=$(get_kubectl_cmd)
    
    local warning_count
    local critical_count
    local monitoring_window
    local crash_loop_detection
    local oomkilled_detection
    
    warning_count=$(get_layer4_config_int "application_health.pod_restarts.warning_count" "2")
    critical_count=$(get_layer4_config_int "application_health.pod_restarts.critical_count" "5")
    monitoring_window=$(get_layer4_config_int "application_health.pod_restarts.monitoring_window_minutes" "60")
    crash_loop_detection=$(get_layer4_config_bool "application_health.pod_restarts.crash_loop_detection" "true")
    oomkilled_detection=$(get_layer4_config_bool "application_health.pod_restarts.oomkilled_detection" "true")
    
    local pods
    pods=$(get_application_pods)
    
    if [[ -n "$pods" ]]; then
        for pod_info in $pods; do
            local namespace
            local pod_name
            
            IFS='/' read -r namespace pod_name <<< "$pod_info"
            
            if [[ -n "$namespace" && -n "$pod_name" ]]; then
                log_debug "Checking restart patterns for pod: $namespace/$pod_name"
                
                # Get recent restart count
                local recent_restarts
                recent_restarts=$(get_recent_restarts "$namespace" "$pod_name" "$monitoring_window")
                
                if [[ $recent_restarts -ge $critical_count ]]; then
                    report_issue "CRITICAL" "Application-PodRestarts" \
                        "Pod $namespace/$pod_name has $recent_restarts restarts within ${monitoring_window} minutes" \
                        "URGENT: Investigate frequent pod restarts in $namespace/$pod_name" "4"
                    status=2
                elif [[ $recent_restarts -ge $warning_count ]]; then
                    report_issue "WARNING" "Application-PodRestarts" \
                        "Pod $namespace/$pod_name has $recent_restarts restarts within ${monitoring_window} minutes" \
                        "Monitor pod stability and investigate causes of restarts in $namespace/$pod_name" "4"
                    [[ $status -eq 0 ]] && status=1
                fi
                
                # Check for CrashLoopBackOff pattern
                if [[ "$crash_loop_detection" == "true" ]]; then
                    local pod_status
                    pod_status=$("$kubectl_cmd" get pod "$pod_name" -n "$namespace" \
                        -o jsonpath='{.status.containerStatuses[0].state.waiting.reason}' 2>/dev/null || echo "")
                    
                    if [[ "$pod_status" == "CrashLoopBackOff" ]]; then
                        report_issue "CRITICAL" "Application-CrashLoop" \
                            "Pod $namespace/$pod_name is in CrashLoopBackOff state" \
                            "URGENT: Pod continuously crashing - check logs and fix application issues in $namespace/$pod_name" "4"
                        status=2
                    fi
                fi
                
                # Check for OOMKilled events
                if [[ "$oomkilled_detection" == "true" ]]; then
                    local oomkilled_count
                    oomkilled_count=$(get_oomkilled_events "$namespace" "$pod_name" "$monitoring_window")
                    
                    if [[ $oomkilled_count -gt 0 ]]; then
                        report_issue "CRITICAL" "Application-OOMKilled" \
                            "Pod $namespace/$pod_name has been OOMKilled $oomkilled_count times within ${monitoring_window} minutes" \
                            "URGENT: Increase memory limits or investigate memory leaks in $namespace/$pod_name" "4"
                        status=2
                    fi
                fi
            fi
        done
    else
        log_debug "No application pods found for restart pattern monitoring"
    fi
    
    return $status
}

# Helper function: Get time difference in minutes from ISO timestamp
get_time_diff_minutes() {
    local timestamp="$1"
    
    if [[ -z "$timestamp" ]]; then
        echo "0"
        return
    fi
    
    local current_epoch
    local timestamp_epoch
    
    current_epoch=$(date +%s)
    timestamp_epoch=$(date -d "$timestamp" +%s 2>/dev/null || echo "$current_epoch")
    
    local diff_seconds=$((current_epoch - timestamp_epoch))
    local diff_minutes=$((diff_seconds / 60))
    
    echo "$diff_minutes"
}

# Helper function: Get recent restart count within time window
get_recent_restarts() {
    local namespace="$1"
    local pod_name="$2"
    local window_minutes="$3"
    
    local kubectl_cmd
    kubectl_cmd=$(get_kubectl_cmd)
    
    # Get restart events within the time window
    local since_time=$(date -d "${window_minutes} minutes ago" --iso-8601=seconds 2>/dev/null || date --iso-8601=seconds)
    
    local restart_events
    restart_events=$("$kubectl_cmd" get events -n "$namespace" \
        --field-selector involvedObject.name="$pod_name",reason=Started \
        --since-time="$since_time" -o json 2>/dev/null || echo '{"items":[]}')
    
    local count
    count=$(echo "$restart_events" | jq '.items | length' 2>/dev/null || echo "0")
    
    echo "$count"
}

# Helper function: Get CPU throttling percentage
get_cpu_throttling_percent() {
    local namespace="$1"
    local pod_name="$2"
    local window_minutes="$3"
    
    # This would typically query Prometheus or cAdvisor for CPU throttling metrics
    # For now, return a placeholder that can be extended with actual metrics collection
    local kubectl_cmd
    kubectl_cmd=$(get_kubectl_cmd)
    
    # Try to get throttling info from pod metrics if available
    local cpu_throttling
    cpu_throttling=$("$kubectl_cmd" top pod "$pod_name" -n "$namespace" 2>/dev/null | awk 'NR>1 {print $2}' | grep -o '[0-9]*' || echo "0")
    
    # This is a simplified approach - in production, you would query:
    # rate(container_cpu_cfs_throttled_seconds_total[${window_minutes}m]) * 100
    # from Prometheus or similar metrics system
    
    echo "0"  # Placeholder - implement with actual metrics
}

# Helper function: Check probe failure events
check_probe_failure_events() {
    local namespace="$1"
    local pod_name="$2"
    local probe_type="$3"
    local warning_count="$4"
    local critical_count="$5"
    
    local kubectl_cmd
    kubectl_cmd=$(get_kubectl_cmd)
    
    # Get recent probe failure events
    local failure_reason
    if [[ "$probe_type" == "readiness" ]]; then
        failure_reason="Unhealthy"
    else
        failure_reason="Unhealthy"
    fi
    
    local failure_events
    failure_events=$("$kubectl_cmd" get events -n "$namespace" \
        --field-selector involvedObject.name="$pod_name",reason="$failure_reason" \
        -o json 2>/dev/null || echo '{"items":[]}')
    
    local failure_count
    failure_count=$(echo "$failure_events" | jq '.items | length' 2>/dev/null || echo "0")
    
    if [[ $failure_count -ge $critical_count ]]; then
        return 2
    elif [[ $failure_count -ge $warning_count ]]; then
        return 1
    fi
    
    return 0
}

# Helper function: Get OOMKilled events count
get_oomkilled_events() {
    local namespace="$1"
    local pod_name="$2"
    local window_minutes="$3"
    
    local kubectl_cmd
    kubectl_cmd=$(get_kubectl_cmd)
    
    local since_time=$(date -d "${window_minutes} minutes ago" --iso-8601=seconds 2>/dev/null || date --iso-8601=seconds)
    
    local oom_events
    oom_events=$("$kubectl_cmd" get events -n "$namespace" \
        --field-selector involvedObject.name="$pod_name",reason=OOMKilling \
        --since-time="$since_time" -o json 2>/dev/null || echo '{"items":[]}')
    
    local count
    count=$(echo "$oom_events" | jq '.items | length' 2>/dev/null || echo "0")
    
    echo "$count"
}