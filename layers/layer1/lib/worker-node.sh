#!/bin/bash

check_worker_node_health() {
    log_debug "Starting Worker Node health checks..."
    local status=0
    
    check_node_status || status=1
    check_kubelet_health || status=1
    check_container_runtime_health || status=1
    check_pod_monitoring || status=1
    
    return $status
}

check_node_status() {
    log_debug "Checking node status and conditions..."
    local status=0
    
    local kubectl_cmd
    if ! kubectl_cmd=$(get_k8s_kubectl); then
        report_issue "CRITICAL" "Worker Node" "Cannot access kubectl for node status check" "Configure kubectl access" "layer1"
        return 2
    fi
    
    # Get node information
    local node_info
    if ! node_info=$($kubectl_cmd get nodes -o json 2>/dev/null); then
        report_issue "CRITICAL" "Worker Node" "Cannot retrieve node information" "Check API Server connectivity" "layer1"
        return 2
    fi
    
    # Parse node information using jq
    if command -v jq &>/dev/null; then
        local node_count
        node_count=$(echo "$node_info" | jq -r '.items | length')
        
        if [[ $node_count -eq 0 ]]; then
            report_issue "CRITICAL" "Worker Node" "No nodes found in cluster" "Check cluster configuration" "layer1"
            return 2
        fi
        
        # Check each node
        for ((i=0; i<node_count; i++)); do
            check_individual_node "$node_info" "$i" || status=1
        done
    else
        # Fallback without jq
        if ! echo "$node_info" | grep -q "Ready"; then
            report_issue "CRITICAL" "Worker Node" "No ready nodes found" "Check node conditions" "layer1"
            return 2
        fi
        log_debug "Basic node status check passed (jq not available for detailed analysis)"
    fi
    
    return $status
}

check_individual_node() {
    local node_info="$1"
    local node_index="$2"
    local status=0
    
    if ! command -v jq &>/dev/null; then
        return 0
    fi
    
    local node_name node_ready
    node_name=$(echo "$node_info" | jq -r ".items[$node_index].metadata.name")
    
    # Check node ready condition
    local ready_status ready_reason
    ready_status=$(echo "$node_info" | jq -r ".items[$node_index].status.conditions[] | select(.type==\"Ready\") | .status")
    ready_reason=$(echo "$node_info" | jq -r ".items[$node_index].status.conditions[] | select(.type==\"Ready\") | .reason // \"\"")
    
    if [[ "$ready_status" != "True" ]]; then
        # Check how long the node has been not ready
        local last_transition
        last_transition=$(echo "$node_info" | jq -r ".items[$node_index].status.conditions[] | select(.type==\"Ready\") | .lastTransitionTime")
        
        local not_ready_duration=0
        if [[ -n "$last_transition" ]]; then
            local current_time transition_time
            current_time=$(date +%s)
            transition_time=$(date -d "$last_transition" +%s 2>/dev/null || echo "$current_time")
            not_ready_duration=$((current_time - transition_time))
        fi
        
        local warning_threshold critical_threshold
        warning_threshold=$(get_k8s_config_int "nodes.not_ready_warning_s" 300)
        critical_threshold=$(get_k8s_config_int "nodes.not_ready_critical_s" 600)
        
        if [[ $not_ready_duration -ge $critical_threshold ]]; then
            report_issue "CRITICAL" "Worker Node" "Node $node_name not ready for $(format_duration $not_ready_duration) - $ready_reason" "Investigate node issues immediately" "layer1"
            status=2
        elif [[ $not_ready_duration -ge $warning_threshold ]]; then
            report_issue "WARNING" "Worker Node" "Node $node_name not ready for $(format_duration $not_ready_duration) - $ready_reason" "Monitor node closely" "layer1"
            status=1
        else
            log_debug "Node $node_name temporarily not ready (${not_ready_duration}s)"
        fi
    else
        log_debug "Node $node_name is ready"
    fi
    
    # Check for pressure conditions
    check_node_pressure_conditions "$node_info" "$node_index" "$node_name" || status=1
    
    # Check node resource usage
    check_node_resource_usage "$node_name" || status=1
    
    return $status
}

check_node_pressure_conditions() {
    local node_info="$1"
    local node_index="$2"
    local node_name="$3"
    local status=0
    
    if ! command -v jq &>/dev/null; then
        return 0
    fi
    
    local pressure_types=("MemoryPressure" "DiskPressure" "PIDPressure")
    
    for pressure_type in "${pressure_types[@]}"; do
        local pressure_status pressure_reason
        pressure_status=$(echo "$node_info" | jq -r ".items[$node_index].status.conditions[] | select(.type==\"$pressure_type\") | .status // \"Unknown\"")
        pressure_reason=$(echo "$node_info" | jq -r ".items[$node_index].status.conditions[] | select(.type==\"$pressure_type\") | .reason // \"\"")
        
        if [[ "$pressure_status" == "True" ]]; then
            case "$pressure_type" in
                "MemoryPressure")
                    report_issue "WARNING" "Worker Node" "Node $node_name experiencing memory pressure - $pressure_reason" "Free up memory or add resources" "layer1"
                    status=1
                    ;;
                "DiskPressure")
                    report_issue "WARNING" "Worker Node" "Node $node_name experiencing disk pressure - $pressure_reason" "Clean up disk space or add storage" "layer1"
                    status=1
                    ;;
                "PIDPressure")
                    report_issue "WARNING" "Worker Node" "Node $node_name experiencing PID pressure - $pressure_reason" "Check for process leaks or increase PID limits" "layer1"
                    status=1
                    ;;
            esac
        else
            log_debug "Node $node_name: $pressure_type = $pressure_status"
        fi
    done
    
    return $status
}

check_node_resource_usage() {
    local node_name="$1"
    local status=0
    
    local kubectl_cmd
    if ! kubectl_cmd=$(get_k8s_kubectl); then
        return 1
    fi
    
    # Get node metrics if available
    local node_metrics
    if node_metrics=$($kubectl_cmd top node "$node_name" --no-headers 2>/dev/null); then
        local cpu_usage memory_usage
        cpu_usage=$(echo "$node_metrics" | awk '{print $2}' | sed 's/%//')
        memory_usage=$(echo "$node_metrics" | awk '{print $4}' | sed 's/%//')
        
        if [[ -n "$cpu_usage" && "$cpu_usage" =~ ^[0-9]+$ ]]; then
            local cpu_warning cpu_critical
            cpu_warning=$(get_k8s_config_int "nodes.cpu_usage_warning" 70)
            cpu_critical=$(get_k8s_config_int "nodes.cpu_usage_critical" 90)
            
            check_threshold "$cpu_usage" "$cpu_warning" "$cpu_critical" "Worker Node" "Node $node_name CPU usage" "%" "layer1" || status=1
        fi
        
        if [[ -n "$memory_usage" && "$memory_usage" =~ ^[0-9]+$ ]]; then
            local memory_warning memory_critical
            memory_warning=$(get_k8s_config_int "nodes.memory_usage_warning" 80)
            memory_critical=$(get_k8s_config_int "nodes.memory_usage_critical" 95)
            
            check_threshold "$memory_usage" "$memory_warning" "$memory_critical" "Worker Node" "Node $node_name memory usage" "%" "layer1" || status=1
        fi
        
        log_debug "Node $node_name resource usage: CPU=${cpu_usage}%, Memory=${memory_usage}%"
    else
        log_debug "Node metrics not available for $node_name"
    fi
    
    return $status
}

check_kubelet_health() {
    log_debug "Checking Kubelet health..."
    local status=0
    
    check_kubelet_process || status=1
    check_kubelet_api || status=1
    
    return $status
}

check_kubelet_process() {
    log_debug "Checking Kubelet process..."
    
    # Check if kubelet process is running
    if pgrep -f kubelet >/dev/null 2>&1; then
        log_debug "Kubelet process is running"
        
        # Check kubelet resource usage
        local kubelet_pid kubelet_cpu kubelet_mem
        kubelet_pid=$(pgrep -f kubelet | head -1)
        
        if [[ -n "$kubelet_pid" ]] && [[ -f "/proc/$kubelet_pid/stat" ]]; then
            # Get CPU and memory usage
            local proc_stat
            proc_stat=$(cat "/proc/$kubelet_pid/stat" 2>/dev/null)
            if [[ -n "$proc_stat" ]]; then
                # Calculate CPU percentage (simplified)
                local utime stime
                utime=$(echo "$proc_stat" | awk '{print $14}')
                stime=$(echo "$proc_stat" | awk '{print $15}')
                
                # Get memory usage
                if [[ -f "/proc/$kubelet_pid/status" ]]; then
                    kubelet_mem=$(grep "VmRSS" "/proc/$kubelet_pid/status" 2>/dev/null | awk '{print $2}')
                    if [[ -n "$kubelet_mem" ]]; then
                        kubelet_mem=$((kubelet_mem / 1024))  # Convert to MB
                        log_debug "Kubelet memory usage: ${kubelet_mem}MB"
                    fi
                fi
            fi
        fi
    else
        # For k0s, kubelet might be embedded in the main k0s process
        if pgrep -f "k0s.*controller\|k0s.*worker" >/dev/null 2>&1; then
            log_debug "k0s process is running (includes kubelet)"
        else
            report_issue "CRITICAL" "Kubelet" "Kubelet process not found" "Check kubelet or k0s service status" "layer1"
            return 2
        fi
    fi
    
    return 0
}

check_kubelet_api() {
    log_debug "Checking Kubelet API responsiveness..."
    
    local kubectl_cmd
    if ! kubectl_cmd=$(get_k8s_kubectl); then
        return 1
    fi
    
    # Test kubelet functionality by checking node status
    local start_time end_time duration
    start_time=$(date +%s.%3N)
    
    if $kubectl_cmd get nodes --no-headers &>/dev/null; then
        end_time=$(date +%s.%3N)
        duration=$(echo "($end_time - $start_time) * 1000" | bc -l | cut -d. -f1)
        
        local warning_threshold critical_threshold
        warning_threshold=$(get_k8s_config_int "kubelet.operation_duration_warning_s" 10)
        critical_threshold=$(get_k8s_config_int "kubelet.operation_duration_critical_s" 30)
        
        # Convert to milliseconds
        warning_threshold=$((warning_threshold * 1000))
        critical_threshold=$((critical_threshold * 1000))
        
        check_threshold "$duration" "$warning_threshold" "$critical_threshold" "Kubelet" "API response time" "ms" "layer1" || return $?
        
        log_debug "Kubelet API response time: ${duration}ms"
    else
        report_issue "WARNING" "Kubelet" "Cannot verify kubelet API responsiveness" "Check kubelet service health" "layer1"
        return 1
    fi
    
    return 0
}

check_container_runtime_health() {
    log_debug "Checking Container Runtime health..."
    local status=0
    
    check_containerd_process || status=1
    check_runtime_functionality || status=1
    
    return $status
}

check_containerd_process() {
    log_debug "Checking containerd process..."
    
    # Check if containerd is running
    if pgrep containerd >/dev/null 2>&1; then
        log_debug "containerd process is running"
        
        # Check containerd socket
        if [[ -S "/run/containerd/containerd.sock" ]]; then
            log_debug "containerd socket is available"
        else
            report_issue "WARNING" "Container Runtime" "containerd socket not found" "Check containerd service status" "layer1"
            return 1
        fi
    else
        report_issue "CRITICAL" "Container Runtime" "containerd process not running" "Start containerd service" "layer1"
        return 2
    fi
    
    return 0
}

check_runtime_functionality() {
    log_debug "Checking container runtime functionality..."
    
    local kubectl_cmd
    if ! kubectl_cmd=$(get_k8s_kubectl); then
        return 1
    fi
    
    # Check if we can list containers through Kubernetes
    local running_pods
    if running_pods=$($kubectl_cmd get pods --all-namespaces --field-selector=status.phase=Running --no-headers 2>/dev/null | wc -l); then
        log_debug "Container runtime functional: $running_pods running pods"
        
        # Check for image pull issues
        check_image_pull_issues || return 1
    else
        report_issue "WARNING" "Container Runtime" "Cannot verify container runtime functionality" "Check container runtime health" "layer1"
        return 1
    fi
    
    return 0
}

check_image_pull_issues() {
    log_debug "Checking for image pull issues..."
    
    local kubectl_cmd
    if ! kubectl_cmd=$(get_k8s_kubectl); then
        return 1
    fi
    
    # Look for ImagePullBackOff or ErrImagePull status
    local image_pull_errors
    image_pull_errors=$($kubectl_cmd get pods --all-namespaces -o wide 2>/dev/null | grep -E "ImagePullBackOff|ErrImagePull" | wc -l)
    
    if [[ $image_pull_errors -gt 0 ]]; then
        report_issue "WARNING" "Container Runtime" "Found $image_pull_errors pods with image pull issues" "Check image availability and registry access" "layer1"
        
        # Show details if verbose
        if [[ "${VERBOSE:-false}" == "true" ]]; then
            local problem_pods
            problem_pods=$($kubectl_cmd get pods --all-namespaces -o wide 2>/dev/null | grep -E "ImagePullBackOff|ErrImagePull" | head -3)
            if [[ -n "$problem_pods" ]]; then
                log_verbose "Pods with image pull issues:"
                echo "$problem_pods" | while IFS= read -r line; do
                    log_verbose "  $line"
                done
            fi
        fi
        
        return 1
    else
        log_debug "No image pull issues detected"
    fi
    
    return 0
}

check_pod_monitoring() {
    log_debug "Starting Pod monitoring checks..."
    local status=0
    
    check_pod_restarts || status=1
    check_oomkilled_pods || status=1
    check_crashloop_pods || status=1
    check_pod_resource_usage || status=1
    
    return $status
}

check_pod_restarts() {
    log_debug "Checking pod restart counts..."
    local status=0
    
    local kubectl_cmd
    if ! kubectl_cmd=$(get_k8s_kubectl); then
        return 1
    fi
    
    local restart_warning restart_critical
    restart_warning=$(get_k8s_config_int "pods.restart_count_warning" 5)
    restart_critical=$(get_k8s_config_int "pods.restart_count_critical" 10)
    
    # Get pods with high restart counts
    local high_restart_pods
    high_restart_pods=$($kubectl_cmd get pods --all-namespaces -o custom-columns=NAMESPACE:.metadata.namespace,NAME:.metadata.name,RESTARTS:.status.containerStatuses[0].restartCount --no-headers 2>/dev/null | \
        awk -v warning="$restart_warning" '$3 >= warning && $3 != "<none>" {print}' | head -10)
    
    if [[ -n "$high_restart_pods" ]]; then
        local critical_count=0
        local warning_count=0
        
        while IFS= read -r line; do
            local restarts
            restarts=$(echo "$line" | awk '{print $3}')
            
            # Skip non-numeric values
            if [[ "$restarts" =~ ^[0-9]+$ ]]; then
                if [[ $restarts -ge $restart_critical ]]; then
                    ((critical_count++))
                elif [[ $restarts -ge $restart_warning ]]; then
                    ((warning_count++))
                fi
            fi
        done <<< "$high_restart_pods"
        
        if [[ $critical_count -gt 0 ]]; then
            report_issue "CRITICAL" "Pod Monitoring" "Found $critical_count pods with >$restart_critical restarts" "Investigate pod stability issues" "layer1"
            status=2
        elif [[ $warning_count -gt 0 ]]; then
            report_issue "WARNING" "Pod Monitoring" "Found $warning_count pods with >$restart_warning restarts" "Monitor pod restart patterns" "layer1"
            status=1
        fi
        
        # Show detailed restart information in verbose mode
        if [[ "${VERBOSE:-false}" == "true" ]]; then
            log_info "High restart pods:"
            echo "$high_restart_pods" | while IFS= read -r line; do
                log_info "  $line"
            done
        fi
    else
        log_debug "No pods found with high restart counts"
    fi
    
    return $status
}

check_oomkilled_pods() {
    log_debug "Checking for OOMKilled pods..."
    
    local kubectl_cmd
    if ! kubectl_cmd=$(get_k8s_kubectl); then
        return 1
    fi
    
    local oom_detection
    oom_detection=$(get_k8s_config_bool "pods.oom_detection_enabled" true)
    
    if [[ "$oom_detection" != "true" ]]; then
        log_debug "OOM detection disabled"
        return 0
    fi
    
    # Check for pods terminated due to OOM
    local oom_pods
    oom_pods=$($kubectl_cmd get pods --all-namespaces -o json 2>/dev/null | \
        jq -r '.items[] | select(.status.containerStatuses[]?.lastState.terminated.reason == "OOMKilled") | "\(.metadata.namespace)/\(.metadata.name)"' 2>/dev/null)
    
    if [[ -n "$oom_pods" ]]; then
        local oom_count
        oom_count=$(echo "$oom_pods" | wc -l)
        
        report_issue "WARNING" "Pod Monitoring" "Found $oom_count pods recently OOMKilled" "Review memory limits and usage patterns" "layer1"
        
        # Show details if verbose
        if [[ "${VERBOSE:-false}" == "true" ]]; then
            log_verbose "OOMKilled pods:"
            echo "$oom_pods" | while IFS= read -r line; do
                log_verbose "  $line"
            done
        fi
        
        return 1
    else
        log_debug "No OOMKilled pods detected"
    fi
    
    return 0
}

check_crashloop_pods() {
    log_debug "Checking for CrashLoopBackOff pods..."
    
    local kubectl_cmd
    if ! kubectl_cmd=$(get_k8s_kubectl); then
        return 1
    fi
    
    # Find pods in CrashLoopBackOff state
    local crashloop_pods
    crashloop_pods=$($kubectl_cmd get pods --all-namespaces --field-selector=status.phase=Running -o wide 2>/dev/null | grep "CrashLoopBackOff" | head -5)
    
    if [[ -n "$crashloop_pods" ]]; then
        local crashloop_count
        crashloop_count=$(echo "$crashloop_pods" | wc -l)
        
        report_issue "CRITICAL" "Pod Monitoring" "Found $crashloop_count pods in CrashLoopBackOff state" "Investigate pod startup issues" "layer1"
        
        # Show details if verbose
        if [[ "${VERBOSE:-false}" == "true" ]]; then
            log_verbose "CrashLoopBackOff pods:"
            echo "$crashloop_pods" | while IFS= read -r line; do
                log_verbose "  $line"
            done
        fi
        
        return 2
    else
        log_debug "No CrashLoopBackOff pods detected"
    fi
    
    return 0
}

check_pod_resource_usage() {
    log_debug "Checking pod resource usage..."
    
    local kubectl_cmd
    if ! kubectl_cmd=$(get_k8s_kubectl); then
        return 1
    fi
    
    # Get pod metrics if available
    local pod_metrics
    if pod_metrics=$($kubectl_cmd top pods --all-namespaces --no-headers 2>/dev/null); then
        log_debug "Pod metrics available, checking resource usage"
        
        # Look for pods with high CPU or memory usage
        local high_cpu_pods high_memory_pods
        high_cpu_pods=$(echo "$pod_metrics" | awk '{if ($3 ~ /[0-9]+/ && $3+0 > 1000) print $1 "/" $2 ": " $3}' | head -3)
        high_memory_pods=$(echo "$pod_metrics" | awk '{if ($4 ~ /[0-9]+/ && $4+0 > 1000) print $1 "/" $2 ": " $4}' | head -3)
        
        if [[ -n "$high_cpu_pods" ]]; then
            log_verbose "Pods with high CPU usage:"
            echo "$high_cpu_pods" | while IFS= read -r line; do
                log_verbose "  $line"
            done
        fi
        
        if [[ -n "$high_memory_pods" ]]; then
            log_verbose "Pods with high memory usage:"
            echo "$high_memory_pods" | while IFS= read -r line; do
                log_verbose "  $line"
            done
        fi
    else
        log_debug "Pod metrics not available"
    fi
    
    return 0
}