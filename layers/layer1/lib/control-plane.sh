#!/bin/bash

check_control_plane_health() {
    log_debug "Starting Control Plane health checks..."
    local status=0
    
    check_api_server_health || status=1
    check_etcd_health || status=1
    check_scheduler_health || status=1
    check_controller_manager_health || status=1
    check_certificate_health || status=1
    
    return $status
}

check_api_server_health() {
    log_debug "Checking API Server health..."
    local status=0
    
    check_api_server_connectivity || status=1
    check_api_server_metrics || status=1
    check_api_server_latency || status=1
    
    return $status
}

check_api_server_connectivity() {
    log_debug "Checking API Server connectivity..."
    
    local kubectl_cmd
    if ! kubectl_cmd=$(get_k8s_kubectl); then
        report_issue "CRITICAL" "API Server" "Cannot access kubectl command" "Install and configure kubectl or k0s" "layer1"
        return 2
    fi
    
    local start_time end_time duration
    start_time=$(date +%s.%3N)
    
    if ! $kubectl_cmd version --short &>/dev/null; then
        report_issue "CRITICAL" "API Server" "Cannot connect to Kubernetes API Server" "Check API Server status and network connectivity" "layer1"
        return 2
    fi
    
    end_time=$(date +%s.%3N)
    duration=$(echo "($end_time - $start_time) * 1000" | bc -l | cut -d. -f1)
    
    local warning_threshold critical_threshold
    warning_threshold=$(get_k8s_config_int "api_server.health_check_warning_s" 2)
    critical_threshold=$(get_k8s_config_int "api_server.health_check_critical_s" 5)
    
    warning_threshold=$((warning_threshold * 1000))
    critical_threshold=$((critical_threshold * 1000))
    
    check_threshold "$duration" "$warning_threshold" "$critical_threshold" "API Server" "Connection time" "ms" "layer1" || return $?
    
    log_debug "API Server connectivity check passed (${duration}ms)"
    return 0
}

check_api_server_metrics() {
    log_debug "Checking API Server metrics..."
    
    local kubectl_cmd
    if ! kubectl_cmd=$(get_k8s_kubectl); then
        return 1
    fi
    
    # Try to get API Server metrics
    local metrics
    if ! metrics=$($kubectl_cmd get --raw /metrics 2>/dev/null); then
        log_debug "API Server metrics endpoint not accessible"
        return 0  # Not critical, metrics might not be exposed
    fi
    
    # Check for error rates in metrics (if available)
    if command -v grep &>/dev/null; then
        local error_count total_count
        error_count=$(echo "$metrics" | grep -E 'apiserver_request_total.*code="[45][0-9][0-9]"' | grep -oE '[0-9]+$' | awk '{sum+=$1}END{print sum+0}')
        total_count=$(echo "$metrics" | grep -E 'apiserver_request_total' | grep -oE '[0-9]+$' | awk '{sum+=$1}END{print sum+0}')
        
        if [[ $total_count -gt 0 ]]; then
            local error_rate
            error_rate=$(echo "scale=2; ($error_count * 100) / $total_count" | bc -l)
            
            local warning_threshold critical_threshold
            warning_threshold=$(get_k8s_config_float "api_server.error_rate_warning" 1.0)
            critical_threshold=$(get_k8s_config_float "api_server.error_rate_critical" 2.0)
            
            check_threshold "$error_rate" "$warning_threshold" "$critical_threshold" "API Server" "Error rate" "%" "layer1" || return $?
            
            log_debug "API Server error rate: ${error_rate}%"
        fi
    fi
    
    return 0
}

check_api_server_latency() {
    log_debug "Checking API Server latency..."
    
    local kubectl_cmd
    if ! kubectl_cmd=$(get_k8s_kubectl); then
        return 1
    fi
    
    # Perform a simple API call and measure latency
    local start_time end_time latency
    start_time=$(date +%s.%3N)
    
    if $kubectl_cmd get nodes --no-headers &>/dev/null; then
        end_time=$(date +%s.%3N)
        latency=$(echo "($end_time - $start_time) * 1000" | bc -l | cut -d. -f1)
        
        local warning_threshold critical_threshold
        warning_threshold=$(get_k8s_config_int "api_server.latency_warning_ms" 500)
        critical_threshold=$(get_k8s_config_int "api_server.latency_critical_ms" 1000)
        
        check_threshold "$latency" "$warning_threshold" "$critical_threshold" "API Server" "Response latency" "ms" "layer1" || return $?
        
        log_debug "API Server latency: ${latency}ms"
    else
        report_issue "WARNING" "API Server" "Cannot perform latency test" "Check API Server responsiveness" "layer1"
        return 1
    fi
    
    return 0
}

check_etcd_health() {
    log_debug "Checking etcd health..."
    local status=0
    
    check_etcd_connectivity || status=1
    check_etcd_metrics || status=1
    
    return $status
}

check_etcd_connectivity() {
    log_debug "Checking etcd connectivity..."
    
    local kubectl_cmd
    if ! kubectl_cmd=$(get_k8s_kubectl); then
        return 1
    fi
    
    # Check etcd health through API Server
    if ! $kubectl_cmd get componentstatuses 2>/dev/null | grep -q "etcd.*Healthy"; then
        # Try alternative method - check if we can access cluster info
        if $kubectl_cmd cluster-info &>/dev/null; then
            log_debug "etcd appears healthy (indirect check via cluster-info)"
        else
            report_issue "CRITICAL" "etcd" "etcd connectivity issues detected" "Check etcd cluster health" "layer1"
            return 2
        fi
    else
        log_debug "etcd health confirmed via component status"
    fi
    
    return 0
}

check_etcd_metrics() {
    log_debug "Checking etcd metrics..."
    
    # For k0s, etcd metrics might not be directly accessible
    # We'll check indirectly through API Server responsiveness
    local kubectl_cmd
    if ! kubectl_cmd=$(get_k8s_kubectl); then
        return 1
    fi
    
    # Test etcd responsiveness by doing operations that require etcd
    local start_time end_time duration
    start_time=$(date +%s.%3N)
    
    if $kubectl_cmd get namespaces --no-headers &>/dev/null; then
        end_time=$(date +%s.%3N)
        duration=$(echo "($end_time - $start_time) * 1000" | bc -l | cut -d. -f1)
        
        # Use etcd commit duration thresholds for this test
        local warning_threshold critical_threshold
        warning_threshold=$(get_k8s_config_int "etcd.commit_duration_warning_ms" 25)
        critical_threshold=$(get_k8s_config_int "etcd.commit_duration_critical_ms" 50)
        
        # Scale thresholds for namespace list operation (typically slower)
        warning_threshold=$((warning_threshold * 4))
        critical_threshold=$((critical_threshold * 4))
        
        check_threshold "$duration" "$warning_threshold" "$critical_threshold" "etcd" "Operation latency" "ms" "layer1" || return $?
        
        log_debug "etcd operation latency: ${duration}ms"
    else
        report_issue "WARNING" "etcd" "Cannot perform etcd health test" "Check etcd cluster status" "layer1"
        return 1
    fi
    
    return 0
}

check_scheduler_health() {
    log_debug "Checking Scheduler health..."
    local status=0
    
    check_pending_pods || status=1
    check_scheduler_component || status=1
    
    return $status
}

check_pending_pods() {
    log_debug "Checking for pending pods..."
    
    local kubectl_cmd
    if ! kubectl_cmd=$(get_k8s_kubectl); then
        return 1
    fi
    
    # Get pending pods count
    local pending_count
    pending_count=$($kubectl_cmd get pods --all-namespaces --field-selector=status.phase=Pending --no-headers 2>/dev/null | wc -l)
    
    if [[ $pending_count -gt 0 ]]; then
        local warning_threshold critical_threshold
        warning_threshold=$(get_k8s_config_int "scheduler.pending_pods_warning" 5)
        critical_threshold=$(get_k8s_config_int "scheduler.pending_pods_critical" 10)
        
        check_threshold "$pending_count" "$warning_threshold" "$critical_threshold" "Scheduler" "Pending pods count" "" "layer1" || return $?
        
        # Get details of pending pods
        if [[ "${VERBOSE:-false}" == "true" ]]; then
            local pending_pods
            pending_pods=$($kubectl_cmd get pods --all-namespaces --field-selector=status.phase=Pending -o custom-columns=NAMESPACE:.metadata.namespace,NAME:.metadata.name,AGE:.metadata.creationTimestamp --no-headers 2>/dev/null | head -5)
            if [[ -n "$pending_pods" ]]; then
                log_verbose "Recent pending pods:"
                echo "$pending_pods" | while IFS= read -r line; do
                    log_verbose "  $line"
                done
            fi
        fi
    else
        log_debug "No pending pods found"
    fi
    
    return 0
}

check_scheduler_component() {
    log_debug "Checking Scheduler component status..."
    
    local kubectl_cmd
    if ! kubectl_cmd=$(get_k8s_kubectl); then
        return 1
    fi
    
    # Check if scheduler component is healthy
    if $kubectl_cmd get componentstatuses 2>/dev/null | grep -q "scheduler.*Healthy"; then
        log_debug "Scheduler component is healthy"
    else
        # For k0s, componentstatuses might not be available, check indirectly
        if $kubectl_cmd get nodes &>/dev/null; then
            log_debug "Scheduler appears functional (nodes accessible)"
        else
            report_issue "WARNING" "Scheduler" "Cannot verify scheduler component status" "Check scheduler component health" "layer1"
            return 1
        fi
    fi
    
    return 0
}

check_controller_manager_health() {
    log_debug "Checking Controller Manager health..."
    local status=0
    
    check_controller_component || status=1
    check_failed_services || status=1
    
    return $status
}

check_controller_component() {
    log_debug "Checking Controller Manager component..."
    
    local kubectl_cmd
    if ! kubectl_cmd=$(get_k8s_kubectl); then
        return 1
    fi
    
    # Check controller manager component status
    if $kubectl_cmd get componentstatuses 2>/dev/null | grep -q "controller-manager.*Healthy"; then
        log_debug "Controller Manager component is healthy"
    else
        # For k0s, check indirectly by verifying controller functionality
        if $kubectl_cmd get deployments --all-namespaces &>/dev/null; then
            log_debug "Controller Manager appears functional (deployments accessible)"
        else
            report_issue "WARNING" "Controller Manager" "Cannot verify controller manager status" "Check controller manager component health" "layer1"
            return 1
        fi
    fi
    
    return 0
}

check_failed_services() {
    log_debug "Checking for failed services..."
    
    local kubectl_cmd
    if ! kubectl_cmd=$(get_k8s_kubectl); then
        return 1
    fi
    
    # Check for services without endpoints
    local services_without_endpoints
    services_without_endpoints=$($kubectl_cmd get endpoints --all-namespaces -o json 2>/dev/null | \
        jq -r '.items[] | select(.subsets == null or .subsets == []) | "\(.metadata.namespace)/\(.metadata.name)"' 2>/dev/null | wc -l)
    
    if [[ $services_without_endpoints -gt 0 ]]; then
        report_issue "WARNING" "Controller Manager" "Found $services_without_endpoints services without endpoints" "Check service endpoint management" "layer1"
        return 1
    else
        log_debug "All services have endpoints"
    fi
    
    return 0
}

check_certificate_health() {
    log_debug "Checking certificate health..."
    local status=0
    
    check_kubeconfig_certificates || status=1
    check_k0s_certificates || status=1
    
    return $status
}

check_kubeconfig_certificates() {
    log_debug "Checking kubeconfig certificates..."
    
    # Try to find kubeconfig file
    local kubeconfig_files=()
    
    # Check common kubeconfig locations
    if [[ -f "/home/manage/k0s/kubeconfig" ]]; then
        kubeconfig_files+=("/home/manage/k0s/kubeconfig")
    fi
    
    if [[ -f "$HOME/.kube/config" ]]; then
        kubeconfig_files+=("$HOME/.kube/config")
    fi
    
    if [[ -n "${KUBECONFIG:-}" ]] && [[ -f "$KUBECONFIG" ]]; then
        kubeconfig_files+=("$KUBECONFIG")
    fi
    
    if [[ ${#kubeconfig_files[@]} -eq 0 ]]; then
        log_debug "No kubeconfig files found for certificate checking"
        return 0
    fi
    
    local warning_days critical_days
    warning_days=$(get_k8s_config_int "certificates.expiry_warning_days" 30)
    critical_days=$(get_k8s_config_int "certificates.expiry_critical_days" 7)
    
    for kubeconfig_file in "${kubeconfig_files[@]}"; do
        log_debug "Checking certificates in: $kubeconfig_file"
        
        # Extract certificate data from kubeconfig and check expiry
        if command -v yq &>/dev/null && command -v openssl &>/dev/null; then
            local cert_data
            cert_data=$(yq eval '.users[0].user.client-certificate-data' "$kubeconfig_file" 2>/dev/null)
            
            if [[ -n "$cert_data" && "$cert_data" != "null" ]]; then
                local temp_cert
                temp_cert=$(mktemp)
                echo "$cert_data" | base64 -d > "$temp_cert" 2>/dev/null
                
                if [[ -s "$temp_cert" ]]; then
                    check_certificate_expiry "$temp_cert" "$warning_days" "Kubeconfig Client Certificate" "layer1"
                fi
                
                rm -f "$temp_cert"
            fi
        fi
    done
    
    return 0
}

check_k0s_certificates() {
    log_debug "Checking k0s certificates..."
    
    # Check k0s certificate directory
    local k0s_cert_dir="/var/lib/k0s/pki"
    
    if [[ ! -d "$k0s_cert_dir" ]]; then
        log_debug "k0s certificate directory not found: $k0s_cert_dir"
        return 0
    fi
    
    local warning_days critical_days
    warning_days=$(get_k8s_config_int "certificates.expiry_warning_days" 30)
    critical_days=$(get_k8s_config_int "certificates.expiry_critical_days" 7)
    
    # Check important k0s certificates
    local cert_files=(
        "$k0s_cert_dir/apiserver.crt"
        "$k0s_cert_dir/apiserver-kubelet-client.crt"
        "$k0s_cert_dir/etcd/ca.crt"
        "$k0s_cert_dir/etcd/server.crt"
    )
    
    for cert_file in "${cert_files[@]}"; do
        if [[ -f "$cert_file" ]]; then
            local cert_name
            cert_name=$(basename "$cert_file" .crt)
            check_certificate_expiry "$cert_file" "$warning_days" "k0s Certificate ($cert_name)" "layer1"
        fi
    done
    
    return 0
}

# Helper function to check component readiness
check_component_ready() {
    local component="$1"
    local kubectl_cmd
    
    if ! kubectl_cmd=$(get_k8s_kubectl); then
        return 1
    fi
    
    # Check if component pods are running (for k0s single node)
    local component_pods
    component_pods=$($kubectl_cmd get pods -n kube-system -l component="$component" --no-headers 2>/dev/null | wc -l)
    
    if [[ $component_pods -eq 0 ]]; then
        # For k0s, components might run as systemd services, not pods
        log_debug "No $component pods found, checking via other means"
        return 0
    fi
    
    local ready_pods
    ready_pods=$($kubectl_cmd get pods -n kube-system -l component="$component" --field-selector=status.phase=Running --no-headers 2>/dev/null | wc -l)
    
    if [[ $ready_pods -lt $component_pods ]]; then
        report_issue "WARNING" "Control Plane" "$component has $ready_pods/$component_pods pods ready" "Check $component pod status" "layer1"
        return 1
    fi
    
    log_debug "$component component has $ready_pods pods ready"
    return 0
}