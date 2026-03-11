#!/bin/bash

# Layer 2: Ingress Controller Monitoring
# Monitors Ingress Controller health, performance, and error rates

set -euo pipefail

# Source shared utilities and configuration
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
LAYER2_DIR="$(cd "$SCRIPT_DIR/../.." && pwd)"
source "$LAYER2_DIR/../../shared/utils.sh"
source "$LAYER2_DIR/config/config-loader.sh"

check_ingress_controller_health() {
    local status=0
    local k8s_kubectl
    
    log_debug "Checking Ingress Controller health..."
    
    # Get kubectl command
    if ! k8s_kubectl=$(get_k8s_kubectl); then
        log_verbose "kubectl not available, skipping Ingress Controller health check"
        return 0
    fi
    
    # Find Ingress Controller pods (common controllers)
    local ingress_patterns=("nginx-ingress" "traefik" "ingress-nginx" "haproxy-ingress" "envoy" "istio-proxy")
    local ingress_found=false
    
    for pattern in "${ingress_patterns[@]}"; do
        log_debug "Checking for $pattern Ingress Controller..."
        
        local ingress_pods
        if ingress_pods=$($k8s_kubectl get pods --all-namespaces -o json 2>/dev/null | jq -r --arg pattern "$pattern" '.items[] | select(.metadata.name | test($pattern; "i")) | "\(.metadata.namespace)/\(.metadata.name):\(.status.phase):\(.status.containerStatuses[]?.restartCount // 0)"' 2>/dev/null); then
            
            if [[ -n "$ingress_pods" ]]; then
                ingress_found=true
                log_verbose "Found $pattern Ingress Controller pods"
                
                local unhealthy_pods high_restart_pods
                unhealthy_pods=""
                high_restart_pods=""
                
                # Check each Ingress Controller pod
                while IFS= read -r pod_line; do
                    [[ -z "$pod_line" ]] && continue
                    
                    local pod_name pod_phase restart_count
                    pod_name=$(echo "$pod_line" | cut -d: -f1)
                    pod_phase=$(echo "$pod_line" | cut -d: -f2)
                    restart_count=$(echo "$pod_line" | cut -d: -f3)
                    
                    log_verbose "Ingress Controller pod $pod_name: phase=$pod_phase, restarts=$restart_count"
                    
                    # Check pod health
                    if [[ "$pod_phase" != "Running" ]]; then
                        unhealthy_pods="$unhealthy_pods $pod_name($pod_phase)"
                    fi
                    
                    # Check restart count
                    if [[ "$restart_count" =~ ^[0-9]+$ && $restart_count -ge 3 ]]; then
                        high_restart_pods="$high_restart_pods $pod_name(${restart_count}x)"
                    fi
                    
                done <<< "$ingress_pods"
                
                # Report Ingress Controller issues
                if [[ -n "$unhealthy_pods" ]]; then
                    report_issue "layer2" "CRITICAL" "ingress_controller_health" \
                        "Critical: Ingress Controller ($pattern) pods unhealthy:$unhealthy_pods" \
                        "Check Ingress Controller logs and restart unhealthy pods immediately"
                    status=2
                fi
                
                if [[ -n "$high_restart_pods" ]]; then
                    report_issue "layer2" "WARNING" "ingress_controller_restarts" \
                        "Warning: Ingress Controller ($pattern) pods with high restarts:$high_restart_pods" \
                        "Investigate Ingress Controller stability and configuration issues"
                    status=1
                fi
            fi
        fi
    done
    
    if [[ "$ingress_found" == "false" ]]; then
        log_verbose "No common Ingress Controller pods found"
        # This might be normal in some environments, so don't report as an error
    fi
    
    return $status
}

check_ingress_resources() {
    local status=0
    local k8s_kubectl
    
    log_debug "Checking Ingress resource configuration..."
    
    # Get kubectl command
    if ! k8s_kubectl=$(get_k8s_kubectl); then
        log_verbose "kubectl not available, skipping Ingress resource check"
        return 0
    fi
    
    # Check if Ingress resources are supported
    if ! $k8s_kubectl api-resources | grep -q "ingresses" 2>/dev/null; then
        log_verbose "Ingress resources not available in this cluster"
        return 0
    fi
    
    # Get Ingress resources
    local ingress_resources
    if ingress_resources=$($k8s_kubectl get ingress --all-namespaces -o json 2>/dev/null); then
        
        local ingress_count
        ingress_count=$(echo "$ingress_resources" | jq '.items | length' 2>/dev/null || echo "0")
        
        if [[ $ingress_count -gt 0 ]]; then
            log_verbose "Found $ingress_count Ingress resources"
            
            # Check for Ingress resources without load balancer IP
            local ingress_without_ip
            if ingress_without_ip=$(echo "$ingress_resources" | jq -r '.items[] | select(.status.loadBalancer.ingress == null or (.status.loadBalancer.ingress | length) == 0) | "\(.metadata.namespace)/\(.metadata.name)"' 2>/dev/null); then
                
                if [[ -n "$ingress_without_ip" ]]; then
                    local unready_count
                    unready_count=$(echo "$ingress_without_ip" | wc -l)
                    
                    log_verbose "Ingress resources without load balancer IP: $unready_count"
                    
                    # Check if these are recently created (may still be provisioning)
                    local old_ingress_without_ip=""
                    local current_time
                    current_time=$(date +%s)
                    
                    while IFS= read -r ingress_name; do
                        [[ -z "$ingress_name" ]] && continue
                        
                        local creation_time
                        creation_time=$(echo "$ingress_resources" | jq -r --arg name "$ingress_name" '.items[] | select((.metadata.namespace + "/" + .metadata.name) == $name) | .metadata.creationTimestamp' 2>/dev/null)
                        
                        if [[ -n "$creation_time" ]]; then
                            local creation_epoch
                            if creation_epoch=$(date -d "$creation_time" +%s 2>/dev/null); then
                                local age_seconds=$((current_time - creation_epoch))
                                
                                # Consider it old if it's been more than 5 minutes without IP
                                if [[ $age_seconds -gt 300 ]]; then
                                    old_ingress_without_ip="$old_ingress_without_ip $ingress_name"
                                fi
                            fi
                        fi
                    done <<< "$ingress_without_ip"
                    
                    if [[ -n "$old_ingress_without_ip" ]]; then
                        local old_count
                        old_count=$(echo "$old_ingress_without_ip" | wc -w)
                        
                        if [[ $old_count -ge 3 ]]; then
                            report_issue "layer2" "CRITICAL" "ingress_lb_provisioning" \
                                "Critical: Multiple Ingress resources without load balancer IP (>5min):$old_ingress_without_ip" \
                                "Check Ingress Controller and load balancer provisioning"
                            status=2
                        else
                            report_issue "layer2" "WARNING" "ingress_lb_provisioning" \
                                "Warning: Ingress resources without load balancer IP (>5min):$old_ingress_without_ip" \
                                "Check Ingress Controller configuration and load balancer status"
                            status=1
                        fi
                    fi
                fi
            fi
            
            # Check for invalid backend services
            check_ingress_backends "$ingress_resources" || status=1
            
        else
            log_verbose "No Ingress resources found in cluster"
        fi
    else
        log_verbose "Failed to retrieve Ingress resources"
    fi
    
    return $status
}

check_ingress_backends() {
    local ingress_resources="$1"
    local status=0
    local k8s_kubectl
    
    log_debug "Checking Ingress backend services..."
    
    k8s_kubectl=$(get_k8s_kubectl)
    
    # Extract backend services from Ingress rules
    local backend_services
    if backend_services=$(echo "$ingress_resources" | jq -r '.items[] | .spec.rules[]?.http.paths[]? | select(.backend.service != null) | "\(.backend.service.name):\(.backend.service.port.number // .backend.service.port.name)"' 2>/dev/null | sort -u); then
        
        if [[ -n "$backend_services" ]]; then
            local invalid_backends=""
            
            # Check each backend service
            while IFS= read -r backend_line; do
                [[ -z "$backend_line" ]] && continue
                
                local service_name service_port
                service_name=$(echo "$backend_line" | cut -d: -f1)
                service_port=$(echo "$backend_line" | cut -d: -f2)
                
                # Check if service exists (simplified check - would need namespace context for full accuracy)
                local service_check
                if ! service_check=$($k8s_kubectl get service "$service_name" --all-namespaces 2>/dev/null); then
                    invalid_backends="$invalid_backends $service_name"
                fi
                
            done <<< "$backend_services"
            
            if [[ -n "$invalid_backends" ]]; then
                local invalid_count
                invalid_count=$(echo "$invalid_backends" | wc -w)
                
                if [[ $invalid_count -ge 3 ]]; then
                    report_issue "layer2" "CRITICAL" "ingress_invalid_backends" \
                        "Critical: Multiple Ingress backend services not found:$invalid_backends" \
                        "Check Ingress configuration and ensure backend services exist"
                    status=2
                else
                    report_issue "layer2" "WARNING" "ingress_invalid_backends" \
                        "Warning: Ingress backend services not found:$invalid_backends" \
                        "Verify Ingress backend service names and namespaces"
                    status=1
                fi
            fi
        fi
    fi
    
    return $status
}

check_ingress_performance_metrics() {
    local status=0
    
    log_debug "Checking Ingress Controller performance metrics..."
    
    # Check if we can access Ingress metrics via Prometheus
    local prometheus_endpoint
    prometheus_endpoint=$(get_layer2_config 'endpoints.prometheus_endpoint' 'http://localhost:9090')
    
    if check_command "curl"; then
        local metrics_url="${prometheus_endpoint}/api/v1/query"
        
        # Check request latency
        check_ingress_latency "$metrics_url" || status=1
        
        # Check error rates
        check_ingress_error_rates "$metrics_url" || status=1
        
        # Check rate limiting
        check_ingress_rate_limiting "$metrics_url" || status=1
        
    else
        log_verbose "curl not available, skipping Ingress performance metrics check"
    fi
    
    return $status
}

check_ingress_latency() {
    local metrics_url="$1"
    local status=0
    
    log_debug "Checking Ingress Controller latency metrics..."
    
    # Check P99 latency (nginx ingress controller metric)
    local latency_queries=(
        "histogram_quantile(0.99, rate(nginx_ingress_controller_request_duration_seconds_bucket[5m])):p99"
        "histogram_quantile(0.95, rate(nginx_ingress_controller_request_duration_seconds_bucket[5m])):p95"
    )
    
    for latency_query in "${latency_queries[@]}"; do
        local query="${latency_query%:*}"
        local percentile="${latency_query#*:}"
        
        local query_url="${metrics_url}?query=${query// /%20}"
        
        if curl -sf --max-time 10 "$query_url" >/dev/null 2>&1; then
            local latency_result
            if latency_result=$(curl -sf --max-time 10 "$query_url" 2>/dev/null | jq -r '.data.result[0].value[1] // "0"' 2>/dev/null); then
                
                if [[ "$latency_result" != "0" && "$latency_result" != "null" ]]; then
                    # Convert to milliseconds
                    local latency_ms
                    if command -v bc >/dev/null 2>&1; then
                        latency_ms=$(echo "$latency_result * 1000" | bc -l | cut -d. -f1)
                    else
                        latency_ms=$(printf "%.0f" "$(echo "$latency_result * 1000" | awk '{print $1}')")
                    fi
                    
                    log_verbose "Ingress Controller $percentile latency: ${latency_ms}ms"
                    
                    # Get thresholds based on percentile
                    local warning_threshold critical_threshold
                    case "$percentile" in
                        "p99")
                            warning_threshold=$(get_layer2_config_int 'network.ingress.request_latency_p99_warning_ms' '500')
                            critical_threshold=$(get_layer2_config_int 'network.ingress.request_latency_p99_critical_ms' '2000')
                            ;;
                        "p95")
                            warning_threshold=$(get_layer2_config_int 'network.ingress.request_latency_p95_warning_ms' '200')
                            critical_threshold=$(get_layer2_config_int 'network.ingress.request_latency_p95_critical_ms' '1000')
                            ;;
                    esac
                    
                    if [[ $latency_ms -ge $critical_threshold ]]; then
                        report_issue "layer2" "CRITICAL" "ingress_latency_${percentile}" \
                            "Critical: High Ingress $percentile latency: ${latency_ms}ms (threshold: ${critical_threshold}ms)" \
                            "Check Ingress Controller resources and backend service performance"
                        status=2
                    elif [[ $latency_ms -ge $warning_threshold ]]; then
                        report_issue "layer2" "WARNING" "ingress_latency_${percentile}" \
                            "Warning: Elevated Ingress $percentile latency: ${latency_ms}ms (threshold: ${warning_threshold}ms)" \
                            "Monitor Ingress performance and check for bottlenecks"
                        status=1
                    fi
                fi
            fi
        fi
    done
    
    return $status
}

check_ingress_error_rates() {
    local metrics_url="$1"
    local status=0
    
    log_debug "Checking Ingress Controller error rates..."
    
    # Check different HTTP error rates
    local error_queries=(
        "rate(nginx_ingress_controller_requests_total{status=~\"5..\"}[5m]):5xx_rate"
        "rate(nginx_ingress_controller_requests_total{status=~\"4..\"}[5m]):4xx_rate"
    )
    
    for error_query in "${error_queries[@]}"; do
        local query="${error_query%:*}"
        local error_type="${error_query#*:}"
        
        local query_url="${metrics_url}?query=${query// /%20}"
        
        if curl -sf --max-time 10 "$query_url" >/dev/null 2>&1; then
            local error_result
            if error_result=$(curl -sf --max-time 10 "$query_url" 2>/dev/null | jq -r '.data.result[0].value[1] // "0"' 2>/dev/null); then
                
                if [[ "$error_result" != "0" && "$error_result" != "null" ]]; then
                    local error_rate
                    error_rate=$(printf "%.2f" "$error_result")
                    
                    log_verbose "Ingress Controller $error_type: ${error_rate}/sec"
                    
                    # Get thresholds based on error type
                    local warning_threshold critical_threshold
                    case "$error_type" in
                        "5xx_rate")
                            warning_threshold=$(get_layer2_config_float 'network.ingress.http_5xx_rate_warning' '1.0')
                            critical_threshold=$(get_layer2_config_float 'network.ingress.http_5xx_rate_critical' '5.0')
                            ;;
                        "4xx_rate")
                            warning_threshold=$(get_layer2_config_float 'network.ingress.http_4xx_rate_warning' '5.0')
                            critical_threshold=$(get_layer2_config_float 'network.ingress.http_4xx_rate_critical' '15.0')
                            ;;
                    esac
                    
                    if command -v bc >/dev/null 2>&1; then
                        if (( $(echo "$error_rate >= $critical_threshold" | bc -l) )); then
                            report_issue "layer2" "CRITICAL" "ingress_${error_type}" \
                                "Critical: High Ingress $error_type: ${error_rate}/sec (threshold: $critical_threshold)" \
                                "Check backend services and Ingress configuration immediately"
                            status=2
                        elif (( $(echo "$error_rate >= $warning_threshold" | bc -l) )); then
                            report_issue "layer2" "WARNING" "ingress_${error_type}" \
                                "Warning: Elevated Ingress $error_type: ${error_rate}/sec (threshold: $warning_threshold)" \
                                "Monitor error patterns and check application health"
                            status=1
                        fi
                    fi
                fi
            fi
        fi
    done
    
    return $status
}

check_ingress_rate_limiting() {
    local metrics_url="$1"
    local status=0
    
    log_debug "Checking Ingress rate limiting..."
    
    # Check rate limited requests (if available)
    local rate_limit_query="rate(nginx_ingress_controller_requests_rate_limited_total[5m])"
    local query_url="${metrics_url}?query=${rate_limit_query// /%20}"
    
    if curl -sf --max-time 10 "$query_url" >/dev/null 2>&1; then
        local rate_limit_result
        if rate_limit_result=$(curl -sf --max-time 10 "$query_url" 2>/dev/null | jq -r '.data.result[0].value[1] // "0"' 2>/dev/null); then
            
            if [[ "$rate_limit_result" != "0" && "$rate_limit_result" != "null" ]]; then
                local rate_limited_per_sec
                rate_limited_per_sec=$(printf "%.2f" "$rate_limit_result")
                
                log_verbose "Ingress Controller rate limited requests: ${rate_limited_per_sec}/sec"
                
                # Get total request rate for percentage calculation
                local total_request_query="rate(nginx_ingress_controller_requests_total[5m])"
                local total_query_url="${metrics_url}?query=${total_request_query// /%20}"
                
                if total_requests=$(curl -sf --max-time 10 "$total_query_url" 2>/dev/null | jq -r '.data.result[0].value[1] // "0"' 2>/dev/null); then
                    
                    if [[ "$total_requests" != "0" && "$total_requests" != "null" ]] && command -v bc >/dev/null 2>&1; then
                        local rate_limit_percentage
                        rate_limit_percentage=$(echo "scale=1; ($rate_limited_per_sec / $total_requests) * 100" | bc -l)
                        
                        log_verbose "Rate limited requests: ${rate_limit_percentage}% of total"
                        
                        local warning_threshold critical_threshold
                        warning_threshold=$(get_layer2_config_int 'network.ingress.rate_limited_requests_warning' '10')
                        critical_threshold=$(get_layer2_config_int 'network.ingress.rate_limited_requests_critical' '25')
                        
                        if (( $(echo "$rate_limit_percentage >= $critical_threshold" | bc -l) )); then
                            report_issue "layer2" "CRITICAL" "ingress_rate_limiting" \
                                "Critical: High rate limiting: ${rate_limit_percentage}% requests limited (threshold: ${critical_threshold}%)" \
                                "Review rate limiting configuration or increase limits"
                            status=2
                        elif (( $(echo "$rate_limit_percentage >= $warning_threshold" | bc -l) )); then
                            report_issue "layer2" "WARNING" "ingress_rate_limiting" \
                                "Warning: Elevated rate limiting: ${rate_limit_percentage}% requests limited (threshold: ${warning_threshold}%)" \
                                "Monitor traffic patterns and rate limiting effectiveness"
                            status=1
                        fi
                    fi
                fi
            fi
        fi
    else
        log_verbose "Rate limiting metrics not available"
    fi
    
    return $status
}

check_ssl_certificates() {
    local status=0
    local k8s_kubectl
    
    log_debug "Checking SSL certificate status..."
    
    # Get kubectl command
    if ! k8s_kubectl=$(get_k8s_kubectl); then
        log_verbose "kubectl not available, skipping SSL certificate check"
        return 0
    fi
    
    # Check for TLS secrets referenced in Ingress resources
    local tls_secrets
    if tls_secrets=$($k8s_kubectl get ingress --all-namespaces -o json 2>/dev/null | jq -r '.items[] | select(.spec.tls != null) | .spec.tls[] | "\(.secretName)"' 2>/dev/null | sort -u); then
        
        if [[ -n "$tls_secrets" ]]; then
            log_verbose "Found TLS secrets in Ingress: $(echo "$tls_secrets" | tr '\n' ' ')"
            
            local expiring_soon_secrets near_expiry_secrets
            expiring_soon_secrets=""
            near_expiry_secrets=""
            
            local warning_days critical_days
            warning_days=$(get_layer2_config_int 'network.ingress.ssl_cert_expiry_warning_days' '30')
            critical_days=$(get_layer2_config_int 'network.ingress.ssl_cert_expiry_critical_days' '7')
            
            # Check each TLS secret (simplified approach)
            while IFS= read -r secret_name; do
                [[ -z "$secret_name" ]] && continue
                
                # Try to get the secret and check certificate expiry
                local cert_data
                if cert_data=$($k8s_kubectl get secret "$secret_name" --all-namespaces -o json 2>/dev/null | jq -r '.data."tls.crt" // empty' 2>/dev/null); then
                    
                    if [[ -n "$cert_data" ]] && check_command "openssl"; then
                        local cert_expiry
                        if cert_expiry=$(echo "$cert_data" | base64 -d 2>/dev/null | openssl x509 -noout -enddate 2>/dev/null | cut -d= -f2); then
                            
                            local expiry_epoch current_epoch days_until_expiry
                            if expiry_epoch=$(date -d "$cert_expiry" +%s 2>/dev/null) && \
                               current_epoch=$(date +%s); then
                                
                                days_until_expiry=$(( (expiry_epoch - current_epoch) / 86400 ))
                                
                                log_verbose "SSL certificate $secret_name expires in $days_until_expiry days"
                                
                                if [[ $days_until_expiry -le $critical_days ]]; then
                                    near_expiry_secrets="$near_expiry_secrets $secret_name(${days_until_expiry}d)"
                                elif [[ $days_until_expiry -le $warning_days ]]; then
                                    expiring_soon_secrets="$expiring_soon_secrets $secret_name(${days_until_expiry}d)"
                                fi
                            fi
                        fi
                    fi
                fi
                
            done <<< "$tls_secrets"
            
            # Report certificate expiry issues
            if [[ -n "$near_expiry_secrets" ]]; then
                report_issue "layer2" "CRITICAL" "ssl_cert_expiry" \
                    "Critical: SSL certificates expire within $critical_days days:$near_expiry_secrets" \
                    "Renew SSL certificates immediately to avoid service disruption"
                status=2
            elif [[ -n "$expiring_soon_secrets" ]]; then
                report_issue "layer2" "WARNING" "ssl_cert_expiry" \
                    "Warning: SSL certificates expire within $warning_days days:$expiring_soon_secrets" \
                    "Plan SSL certificate renewal to avoid expiration"
                status=1
            fi
        else
            log_verbose "No TLS secrets found in Ingress resources"
        fi
    else
        log_verbose "No TLS configuration found in Ingress resources"
    fi
    
    return $status
}

monitor_ingress_controller() {
    local overall_status=0
    
    log_debug "Starting Ingress Controller monitoring..."
    
    # Run all Ingress checks
    check_ingress_controller_health || overall_status=1
    check_ingress_resources || overall_status=1
    check_ingress_performance_metrics || overall_status=1
    check_ssl_certificates || overall_status=1
    
    log_debug "Ingress Controller monitoring completed with status: $overall_status"
    return $overall_status
}

# Main execution (when run directly)
if [[ "${BASH_SOURCE[0]}" == "${0}" ]]; then
    # Load Layer 2 configuration
    load_layer2_config || exit 1
    
    # Run Ingress Controller monitoring
    monitor_ingress_controller
    exit $?
fi