#!/bin/bash

# Layer 2: CoreDNS Monitoring with Advanced Metrics
# Monitors CoreDNS DNS resolution performance, error rates, and cache efficiency

set -euo pipefail

# Source shared utilities and configuration
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
LAYER2_DIR="$(cd "$SCRIPT_DIR/../.." && pwd)"
source "$LAYER2_DIR/../../shared/utils.sh"
source "$LAYER2_DIR/config/config-loader.sh"

check_coredns_pods() {
    local status=0
    local k8s_kubectl
    
    log_debug "Checking CoreDNS pod health..."
    
    # Get kubectl command
    if ! k8s_kubectl=$(get_k8s_kubectl); then
        log_verbose "kubectl not available, skipping CoreDNS pod check"
        return 0
    fi
    
    # Find CoreDNS pods
    local coredns_pods
    if ! coredns_pods=$($k8s_kubectl get pods --all-namespaces -l k8s-app=kube-dns -o json 2>/dev/null); then
        if ! coredns_pods=$($k8s_kubectl get pods --all-namespaces -o json 2>/dev/null | jq '.items[] | select(.metadata.name | test("coredns"; "i"))' 2>/dev/null | jq -s '.'); then
            log_verbose "No CoreDNS pods found"
            return 0
        fi
    fi
    
    # Parse pod information
    local pod_info
    if pod_info=$(echo "$coredns_pods" | jq -r '.items[] | "\(.metadata.namespace)/\(.metadata.name):\(.status.phase):\(.status.containerStatuses[]?.restartCount // 0)"' 2>/dev/null); then
        
        if [[ -n "$pod_info" ]]; then
            local unhealthy_pods high_restart_pods
            unhealthy_pods=""
            high_restart_pods=""
            
            local restart_warning restart_critical
            restart_warning=$(get_layer2_config_int 'network.coredns.coredns_pod_restart_warning' '2')
            restart_critical=$(get_layer2_config_int 'network.coredns.coredns_pod_restart_critical' '5')
            
            # Check each CoreDNS pod
            while IFS= read -r pod_line; do
                [[ -z "$pod_line" ]] && continue
                
                local pod_name pod_phase restart_count
                pod_name=$(echo "$pod_line" | cut -d: -f1)
                pod_phase=$(echo "$pod_line" | cut -d: -f2)
                restart_count=$(echo "$pod_line" | cut -d: -f3)
                
                log_verbose "CoreDNS pod $pod_name: phase=$pod_phase, restarts=$restart_count"
                
                # Check pod phase
                if [[ "$pod_phase" != "Running" ]]; then
                    unhealthy_pods="$unhealthy_pods $pod_name($pod_phase)"
                fi
                
                # Check restart count
                if [[ "$restart_count" =~ ^[0-9]+$ ]]; then
                    if [[ $restart_count -ge $restart_critical ]]; then
                        high_restart_pods="$high_restart_pods $pod_name(${restart_count}x)"
                    elif [[ $restart_count -ge $restart_warning ]]; then
                        high_restart_pods="$high_restart_pods $pod_name(${restart_count}x)"
                    fi
                fi
                
            done <<< "$pod_info"
            
            # Report issues
            if [[ -n "$unhealthy_pods" ]]; then
                report_issue "layer2" "CRITICAL" "coredns_pod_health" \
                    "Critical: CoreDNS pods unhealthy:$unhealthy_pods" \
                    "Check CoreDNS pod logs and restart unhealthy pods immediately"
                status=2
            fi
            
            if [[ -n "$high_restart_pods" ]]; then
                local severity="WARNING"
                if [[ "$high_restart_pods" =~ \([0-9]*[5-9]|[0-9]{2,}\) ]]; then
                    severity="CRITICAL"
                    status=2
                else
                    status=1
                fi
                
                report_issue "layer2" "$severity" "coredns_pod_restarts" \
                    "$severity: CoreDNS pods with high restart counts:$high_restart_pods" \
                    "Investigate CoreDNS stability and check logs for recurring errors"
            fi
        else
            log_verbose "No CoreDNS pods found or failed to parse pod information"
        fi
    else
        log_verbose "Failed to retrieve CoreDNS pod information"
    fi
    
    return $status
}

check_dns_resolution() {
    local status=0
    
    log_debug "Checking DNS resolution performance..."
    
    # Test DNS resolution using dig if available
    if check_command "dig"; then
        local test_domains=("kubernetes.default.svc.cluster.local" "google.com" "github.com")
        local failed_resolutions=0
        local slow_resolutions=0
        local total_tests=0
        
        local warning_latency critical_latency
        warning_latency=$(get_layer2_config_int 'network.coredns.dns_latency_warning_ms' '50')
        critical_latency=$(get_layer2_config_int 'network.coredns.dns_latency_critical_ms' '200')
        
        for domain in "${test_domains[@]}"; do
            ((total_tests++))
            
            log_debug "Testing DNS resolution for: $domain"
            
            # Perform DNS lookup with timing
            local dig_output latency_ms
            if dig_output=$(dig +time=3 +tries=1 "$domain" 2>&1); then
                # Extract query time from dig output
                if latency_ms=$(echo "$dig_output" | grep "Query time:" | awk '{print $4}'); then
                    log_verbose "DNS resolution for $domain: ${latency_ms}ms"
                    
                    if [[ $latency_ms -ge $critical_latency ]]; then
                        ((slow_resolutions++))
                        log_verbose "Slow DNS resolution detected: $domain (${latency_ms}ms)"
                    elif [[ $latency_ms -ge $warning_latency ]]; then
                        ((slow_resolutions++))
                        log_verbose "DNS resolution warning: $domain (${latency_ms}ms)"
                    fi
                else
                    log_verbose "Could not extract timing from dig output for $domain"
                fi
            else
                ((failed_resolutions++))
                log_verbose "DNS resolution failed for: $domain"
            fi
        done
        
        # Evaluate results
        if [[ $failed_resolutions -gt 0 ]]; then
            if [[ $failed_resolutions -eq $total_tests ]]; then
                report_issue "layer2" "CRITICAL" "dns_resolution_failure" \
                    "Critical: All DNS resolution tests failed ($failed_resolutions/$total_tests)" \
                    "Check CoreDNS service and configuration immediately"
                status=2
            else
                report_issue "layer2" "WARNING" "dns_resolution_partial" \
                    "Warning: Some DNS resolutions failed ($failed_resolutions/$total_tests)" \
                    "Check CoreDNS configuration and upstream DNS servers"
                status=1
            fi
        fi
        
        if [[ $slow_resolutions -gt 0 && $status -eq 0 ]]; then
            report_issue "layer2" "WARNING" "dns_resolution_slow" \
                "Warning: Slow DNS resolutions detected ($slow_resolutions/$total_tests tests >${warning_latency}ms)" \
                "Check CoreDNS performance and upstream DNS server latency"
            status=1
        fi
        
    else
        log_verbose "dig command not available, skipping DNS resolution test"
    fi
    
    return $status
}

check_coredns_metrics() {
    local status=0
    
    log_debug "Checking CoreDNS metrics via Prometheus..."
    
    # Check if we can access CoreDNS metrics
    local prometheus_endpoint
    prometheus_endpoint=$(get_layer2_config 'endpoints.prometheus_endpoint' 'http://localhost:9090')
    
    if check_command "curl"; then
        # Try to get CoreDNS metrics from Prometheus
        local metrics_url="${prometheus_endpoint}/api/v1/query"
        
        # Check DNS query rate
        check_coredns_query_rate "$metrics_url" || status=1
        
        # Check DNS error rates
        check_coredns_error_rates "$metrics_url" || status=1
        
        # Check cache hit rate
        check_coredns_cache_performance "$metrics_url" || status=1
        
    else
        log_verbose "curl not available, skipping CoreDNS metrics check"
    fi
    
    return $status
}

check_coredns_query_rate() {
    local metrics_url="$1"
    local status=0
    
    log_debug "Checking CoreDNS query rate..."
    
    # Query for DNS request rate
    local query="rate(coredns_dns_requests_total[5m])"
    local query_url="${metrics_url}?query=${query// /%20}"
    
    if curl -sf --max-time 10 "$query_url" >/dev/null 2>&1; then
        local query_result
        if query_result=$(curl -sf --max-time 10 "$query_url" 2>/dev/null | jq -r '.data.result[0].value[1] // "0"' 2>/dev/null); then
            
            if [[ "$query_result" != "0" && "$query_result" != "null" ]]; then
                local queries_per_second
                queries_per_second=$(printf "%.0f" "$query_result")
                
                log_verbose "CoreDNS query rate: ${queries_per_second} queries/sec"
                
                local warning_threshold critical_threshold
                warning_threshold=$(get_layer2_config_int 'network.coredns.queries_per_second_warning' '1000')
                critical_threshold=$(get_layer2_config_int 'network.coredns.queries_per_second_critical' '5000')
                
                if [[ $queries_per_second -ge $critical_threshold ]]; then
                    report_issue "layer2" "CRITICAL" "coredns_query_rate" \
                        "Critical: Very high DNS query rate: ${queries_per_second} qps (threshold: $critical_threshold)" \
                        "Check for DNS query storms or potential DDoS attacks"
                    status=2
                elif [[ $queries_per_second -ge $warning_threshold ]]; then
                    report_issue "layer2" "WARNING" "coredns_query_rate" \
                        "Warning: High DNS query rate: ${queries_per_second} qps (threshold: $warning_threshold)" \
                        "Monitor DNS query patterns and CoreDNS resource usage"
                    status=1
                fi
            fi
        fi
    else
        log_verbose "Failed to query CoreDNS metrics from Prometheus"
    fi
    
    return $status
}

check_coredns_error_rates() {
    local metrics_url="$1"
    local status=0
    
    log_debug "Checking CoreDNS error rates..."
    
    # Check different error types
    local error_queries=(
        "rate(coredns_dns_responses_total{rcode=\"NXDOMAIN\"}[5m]):nxdomain_rate"
        "rate(coredns_dns_responses_total{rcode=\"SERVFAIL\"}[5m]):servfail_rate"
        "rate(coredns_dns_responses_total{rcode!=\"NOERROR\"}[5m]):dns_error_rate"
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
                    
                    log_verbose "CoreDNS $error_type: ${error_rate}/sec"
                    
                    # Get thresholds based on error type
                    local warning_threshold critical_threshold
                    case "$error_type" in
                        "nxdomain_rate")
                            warning_threshold=$(get_layer2_config_float 'network.coredns.nxdomain_rate_warning' '2.0')
                            critical_threshold=$(get_layer2_config_float 'network.coredns.nxdomain_rate_critical' '10.0')
                            ;;
                        "servfail_rate")
                            warning_threshold=$(get_layer2_config_float 'network.coredns.servfail_rate_warning' '1.0')
                            critical_threshold=$(get_layer2_config_float 'network.coredns.servfail_rate_critical' '5.0')
                            ;;
                        "dns_error_rate")
                            warning_threshold=$(get_layer2_config_float 'network.coredns.dns_error_rate_warning' '1.0')
                            critical_threshold=$(get_layer2_config_float 'network.coredns.dns_error_rate_critical' '5.0')
                            ;;
                    esac
                    
                    if command -v bc >/dev/null 2>&1; then
                        if (( $(echo "$error_rate >= $critical_threshold" | bc -l) )); then
                            report_issue "layer2" "CRITICAL" "coredns_${error_type}" \
                                "Critical: High CoreDNS $error_type: ${error_rate}/sec (threshold: $critical_threshold)" \
                                "Check CoreDNS configuration and upstream DNS servers immediately"
                            status=2
                        elif (( $(echo "$error_rate >= $warning_threshold" | bc -l) )); then
                            report_issue "layer2" "WARNING" "coredns_${error_type}" \
                                "Warning: Elevated CoreDNS $error_type: ${error_rate}/sec (threshold: $warning_threshold)" \
                                "Monitor CoreDNS error patterns and check configuration"
                            status=1
                        fi
                    fi
                fi
            fi
        fi
    done
    
    return $status
}

check_coredns_cache_performance() {
    local metrics_url="$1"
    local status=0
    
    log_debug "Checking CoreDNS cache performance..."
    
    # Check cache hit rate
    local cache_hits_query="rate(coredns_cache_hits_total[5m])"
    local cache_misses_query="rate(coredns_cache_misses_total[5m])"
    
    local hits_url="${metrics_url}?query=${cache_hits_query// /%20}"
    local misses_url="${metrics_url}?query=${cache_misses_query// /%20}"
    
    local cache_hits cache_misses
    
    if cache_hits=$(curl -sf --max-time 10 "$hits_url" 2>/dev/null | jq -r '.data.result[0].value[1] // "0"' 2>/dev/null) && \
       cache_misses=$(curl -sf --max-time 10 "$misses_url" 2>/dev/null | jq -r '.data.result[0].value[1] // "0"' 2>/dev/null); then
        
        if [[ "$cache_hits" != "0" && "$cache_misses" != "0" ]] && command -v bc >/dev/null 2>&1; then
            local total_requests hit_rate
            total_requests=$(echo "$cache_hits + $cache_misses" | bc -l)
            
            if (( $(echo "$total_requests > 0" | bc -l) )); then
                hit_rate=$(echo "scale=1; ($cache_hits / $total_requests) * 100" | bc -l)
                
                log_verbose "CoreDNS cache hit rate: ${hit_rate}%"
                
                local warning_threshold critical_threshold
                warning_threshold=$(get_layer2_config_int 'network.coredns.cache_hit_rate_warning' '80')
                critical_threshold=$(get_layer2_config_int 'network.coredns.cache_hit_rate_critical' '60')
                
                if (( $(echo "$hit_rate < $critical_threshold" | bc -l) )); then
                    report_issue "layer2" "CRITICAL" "coredns_cache_hit_rate" \
                        "Critical: Low CoreDNS cache hit rate: ${hit_rate}% (threshold: $critical_threshold%)" \
                        "Review CoreDNS cache configuration and increase cache size"
                    status=2
                elif (( $(echo "$hit_rate < $warning_threshold" | bc -l) )); then
                    report_issue "layer2" "WARNING" "coredns_cache_hit_rate" \
                        "Warning: Low CoreDNS cache hit rate: ${hit_rate}% (threshold: $warning_threshold%)" \
                        "Monitor cache performance and consider tuning cache settings"
                    status=1
                fi
            fi
        fi
    else
        log_verbose "Failed to retrieve CoreDNS cache metrics"
    fi
    
    return $status
}

check_coredns_service() {
    local status=0
    local k8s_kubectl
    
    log_debug "Checking CoreDNS service configuration..."
    
    # Get kubectl command
    if ! k8s_kubectl=$(get_k8s_kubectl); then
        log_verbose "kubectl not available, skipping CoreDNS service check"
        return 0
    fi
    
    # Check CoreDNS/kube-dns service
    local dns_service
    if dns_service=$($k8s_kubectl get service -n kube-system kube-dns -o json 2>/dev/null); then
        
        # Check service endpoints
        local endpoints
        if endpoints=$($k8s_kubectl get endpoints -n kube-system kube-dns -o json 2>/dev/null); then
            
            local ready_endpoints
            if ready_endpoints=$(echo "$endpoints" | jq -r '.subsets[]?.addresses[]?.ip' 2>/dev/null | wc -l); then
                
                log_verbose "CoreDNS service has $ready_endpoints ready endpoints"
                
                if [[ $ready_endpoints -eq 0 ]]; then
                    report_issue "layer2" "CRITICAL" "coredns_service_endpoints" \
                        "Critical: CoreDNS service has no ready endpoints" \
                        "Check CoreDNS pod health and service selector"
                    status=2
                elif [[ $ready_endpoints -eq 1 ]]; then
                    report_issue "layer2" "WARNING" "coredns_service_endpoints" \
                        "Warning: CoreDNS service has only 1 ready endpoint (no redundancy)" \
                        "Consider scaling CoreDNS for high availability"
                    status=1
                fi
            fi
        fi
        
        # Check service cluster IP
        local cluster_ip
        if cluster_ip=$(echo "$dns_service" | jq -r '.spec.clusterIP' 2>/dev/null); then
            log_verbose "CoreDNS service cluster IP: $cluster_ip"
            
            # Verify this matches kubelet DNS configuration (if accessible)
            if [[ -f /var/lib/kubelet/config.yaml ]]; then
                local kubelet_dns
                if kubelet_dns=$(yq eval '.clusterDNS[0]' /var/lib/kubelet/config.yaml 2>/dev/null); then
                    if [[ "$kubelet_dns" != "$cluster_ip" ]]; then
                        report_issue "layer2" "WARNING" "coredns_service_config" \
                            "Warning: CoreDNS service IP ($cluster_ip) doesn't match kubelet DNS config ($kubelet_dns)" \
                            "Check kubelet and CoreDNS service configuration consistency"
                        status=1
                    fi
                fi
            fi
        fi
    else
        report_issue "layer2" "CRITICAL" "coredns_service_missing" \
            "Critical: CoreDNS/kube-dns service not found in kube-system namespace" \
            "Ensure CoreDNS is properly deployed and service exists"
        status=2
    fi
    
    return $status
}

monitor_coredns() {
    local overall_status=0
    
    log_debug "Starting CoreDNS monitoring with advanced metrics..."
    
    # Run all CoreDNS checks
    check_coredns_pods || overall_status=1
    check_dns_resolution || overall_status=1
    check_coredns_metrics || overall_status=1
    check_coredns_service || overall_status=1
    
    log_debug "CoreDNS monitoring completed with status: $overall_status"
    return $overall_status
}

# Main execution (when run directly)
if [[ "${BASH_SOURCE[0]}" == "${0}" ]]; then
    # Load Layer 2 configuration
    load_layer2_config || exit 1
    
    # Run CoreDNS monitoring
    monitor_coredns
    exit $?
fi