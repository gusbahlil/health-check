#!/bin/bash

# Layer 2: CNI Plugin Monitoring
# Monitors Container Network Interface plugin health and network performance

set -euo pipefail

# Source shared utilities and configuration
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
LAYER2_DIR="$(cd "$SCRIPT_DIR/../.." && pwd)"
source "$LAYER2_DIR/../../shared/utils.sh"
source "$LAYER2_DIR/config/config-loader.sh"

check_cni_plugin_health() {
    local status=0
    local k8s_kubectl
    
    log_debug "Checking CNI plugin health..."
    
    # Get kubectl command
    if ! k8s_kubectl=$(get_k8s_kubectl); then
        log_verbose "kubectl not available, skipping CNI plugin health check"
        return 0
    fi
    
    # Check for CNI-related pods (common CNI plugins)
    local cni_patterns=("flannel" "calico" "weave" "cilium" "antrea" "kube-proxy")
    local cni_found=false
    
    for pattern in "${cni_patterns[@]}"; do
        log_debug "Checking for $pattern CNI plugin..."
        
        local cni_pods
        if cni_pods=$($k8s_kubectl get pods --all-namespaces -o json 2>/dev/null | jq -r --arg pattern "$pattern" '.items[] | select(.metadata.name | test($pattern; "i")) | "\(.metadata.namespace)/\(.metadata.name):\(.status.phase):\(.status.containerStatuses[]?.restartCount // 0)"' 2>/dev/null); then
            
            if [[ -n "$cni_pods" ]]; then
                cni_found=true
                log_verbose "Found $pattern CNI pods"
                
                local unhealthy_pods high_restart_pods
                unhealthy_pods=""
                high_restart_pods=""
                
                # Check each CNI pod
                while IFS= read -r pod_line; do
                    [[ -z "$pod_line" ]] && continue
                    
                    local pod_name pod_phase restart_count
                    pod_name=$(echo "$pod_line" | cut -d: -f1)
                    pod_phase=$(echo "$pod_line" | cut -d: -f2)
                    restart_count=$(echo "$pod_line" | cut -d: -f3)
                    
                    log_verbose "CNI pod $pod_name: phase=$pod_phase, restarts=$restart_count"
                    
                    # Check pod health
                    if [[ "$pod_phase" != "Running" ]]; then
                        unhealthy_pods="$unhealthy_pods $pod_name($pod_phase)"
                    fi
                    
                    # Check restart count
                    if [[ "$restart_count" =~ ^[0-9]+$ && $restart_count -ge 3 ]]; then
                        high_restart_pods="$high_restart_pods $pod_name(${restart_count}x)"
                    fi
                    
                done <<< "$cni_pods"
                
                # Report CNI pod issues
                if [[ -n "$unhealthy_pods" ]]; then
                    report_issue "layer2" "CRITICAL" "cni_plugin_health" \
                        "Critical: CNI plugin ($pattern) pods unhealthy:$unhealthy_pods" \
                        "Check CNI plugin logs and restart unhealthy pods immediately"
                    status=2
                fi
                
                if [[ -n "$high_restart_pods" ]]; then
                    report_issue "layer2" "WARNING" "cni_plugin_restarts" \
                        "Warning: CNI plugin ($pattern) pods with high restarts:$high_restart_pods" \
                        "Investigate CNI plugin stability and check for configuration issues"
                    status=1
                fi
            fi
        fi
    done
    
    if [[ "$cni_found" == "false" ]]; then
        log_verbose "No common CNI plugin pods found, checking kube-proxy..."
        
        # Check kube-proxy as minimal network component
        local proxy_pods
        if proxy_pods=$($k8s_kubectl get pods --all-namespaces -l k8s-app=kube-proxy -o json 2>/dev/null | jq -r '.items[] | "\(.metadata.namespace)/\(.metadata.name):\(.status.phase)"' 2>/dev/null); then
            
            if [[ -n "$proxy_pods" ]]; then
                local unhealthy_proxy_pods
                unhealthy_proxy_pods=$(echo "$proxy_pods" | grep -v ":Running" || true)
                
                if [[ -n "$unhealthy_proxy_pods" ]]; then
                    report_issue "layer2" "CRITICAL" "kube_proxy_health" \
                        "Critical: kube-proxy pods unhealthy: $unhealthy_proxy_pods" \
                        "Check kube-proxy configuration and restart unhealthy pods"
                    status=2
                fi
            fi
        fi
    fi
    
    return $status
}

check_network_connectivity() {
    local status=0
    local k8s_kubectl
    
    log_debug "Checking inter-pod network connectivity..."
    
    # Get kubectl command
    if ! k8s_kubectl=$(get_k8s_kubectl); then
        log_verbose "kubectl not available, skipping network connectivity check"
        return 0
    fi
    
    # Test connectivity by checking if pods can communicate
    # Get a sample of running pods from different namespaces
    local test_pods
    if test_pods=$($k8s_kubectl get pods --all-namespaces -o json 2>/dev/null | jq -r '.items[] | select(.status.phase == "Running") | select(.status.podIP != null) | "\(.metadata.namespace)/\(.metadata.name):\(.status.podIP)"' 2>/dev/null | head -5); then
        
        if [[ -n "$test_pods" ]]; then
            local connectivity_failures=0
            local total_tests=0
            
            # Test basic network reachability
            while IFS= read -r pod_line; do
                [[ -z "$pod_line" ]] && continue
                
                local pod_name pod_ip
                pod_name=$(echo "$pod_line" | cut -d: -f1)
                pod_ip=$(echo "$pod_line" | cut -d: -f2)
                
                ((total_tests++))
                
                # Simple ping test if possible (some environments block ICMP)
                if check_command "ping"; then
                    if ! ping -c 1 -W 2 "$pod_ip" >/dev/null 2>&1; then
                        ((connectivity_failures++))
                        log_verbose "Network connectivity test failed for pod $pod_name ($pod_ip)"
                    fi
                else
                    # Alternative: try nc (netcat) if available
                    if check_command "nc"; then
                        # Test common port (80 or any open port)
                        if ! timeout 2 nc -z "$pod_ip" 80 2>/dev/null && \
                           ! timeout 2 nc -z "$pod_ip" 8080 2>/dev/null && \
                           ! timeout 2 nc -z "$pod_ip" 443 2>/dev/null; then
                            ((connectivity_failures++))
                            log_verbose "Network connectivity test failed for pod $pod_name ($pod_ip)"
                        fi
                    fi
                fi
                
                # Limit test count to avoid excessive testing
                [[ $total_tests -ge 3 ]] && break
                
            done <<< "$test_pods"
            
            # Evaluate connectivity results
            if [[ $connectivity_failures -gt 0 && $total_tests -gt 0 ]]; then
                if [[ $connectivity_failures -eq $total_tests ]]; then
                    report_issue "layer2" "CRITICAL" "network_connectivity" \
                        "Critical: All network connectivity tests failed ($connectivity_failures/$total_tests)" \
                        "Check CNI plugin configuration and network infrastructure"
                    status=2
                else
                    report_issue "layer2" "WARNING" "network_connectivity_partial" \
                        "Warning: Some network connectivity tests failed ($connectivity_failures/$total_tests)" \
                        "Check CNI plugin health and network configuration"
                    status=1
                fi
            fi
        fi
    else
        log_verbose "No running pods found for network connectivity testing"
    fi
    
    return $status
}

check_network_performance() {
    local status=0
    
    log_debug "Checking network performance metrics..."
    
    # Check network interface statistics for anomalies
    if check_command "ip" && [[ -r /proc/net/dev ]]; then
        local network_stats
        if network_stats=$(cat /proc/net/dev 2>/dev/null); then
            
            # Parse network interface statistics
            local high_error_interfaces high_drop_interfaces
            high_error_interfaces=""
            high_drop_interfaces=""
            
            # Check each network interface (skip loopback)
            while IFS= read -r interface_line; do
                [[ -z "$interface_line" || "$interface_line" =~ ^[[:space:]]*lo: ]] && continue
                
                # Parse interface name and stats
                local interface_name rx_packets rx_errors rx_dropped tx_packets tx_errors tx_dropped
                interface_name=$(echo "$interface_line" | awk '{gsub(/:/, "", $1); print $1}')
                rx_packets=$(echo "$interface_line" | awk '{print $2}')
                rx_errors=$(echo "$interface_line" | awk '{print $3}')
                rx_dropped=$(echo "$interface_line" | awk '{print $4}')
                tx_packets=$(echo "$interface_line" | awk '{print $10}')
                tx_errors=$(echo "$interface_line" | awk '{print $11}')
                tx_dropped=$(echo "$interface_line" | awk '{print $12}')
                
                # Skip if no significant traffic
                [[ $rx_packets -lt 1000 && $tx_packets -lt 1000 ]] && continue
                
                # Calculate error rates
                if command -v bc >/dev/null 2>&1 && [[ $rx_packets -gt 0 || $tx_packets -gt 0 ]]; then
                    local total_packets error_rate drop_rate
                    total_packets=$((rx_packets + tx_packets))
                    
                    if [[ $total_packets -gt 0 ]]; then
                        error_rate=$(echo "scale=2; (($rx_errors + $tx_errors) * 100) / $total_packets" | bc -l)
                        drop_rate=$(echo "scale=2; (($rx_dropped + $tx_dropped) * 100) / $total_packets" | bc -l)
                        
                        # Check against thresholds
                        local error_warning error_critical drop_warning drop_critical
                        error_warning=$(get_layer2_config_float 'network.cni.retransmit_rate_warning' '1.0')
                        error_critical=$(get_layer2_config_float 'network.cni.retransmit_rate_critical' '5.0')
                        drop_warning=$(get_layer2_config_float 'network.cni.packet_drop_rate_warning' '0.1')
                        drop_critical=$(get_layer2_config_float 'network.cni.packet_drop_rate_critical' '1.0')
                        
                        if (( $(echo "$error_rate >= $error_critical" | bc -l) )); then
                            high_error_interfaces="$high_error_interfaces $interface_name(${error_rate}%)"
                        elif (( $(echo "$error_rate >= $error_warning" | bc -l) )); then
                            high_error_interfaces="$high_error_interfaces $interface_name(${error_rate}%)"
                        fi
                        
                        if (( $(echo "$drop_rate >= $drop_critical" | bc -l) )); then
                            high_drop_interfaces="$high_drop_interfaces $interface_name(${drop_rate}%)"
                        elif (( $(echo "$drop_rate >= $drop_warning" | bc -l) )); then
                            high_drop_interfaces="$high_drop_interfaces $interface_name(${drop_rate}%)"
                        fi
                    fi
                fi
                
            done <<< "$(echo "$network_stats" | tail -n +3)"
            
            # Report network performance issues
            if [[ -n "$high_error_interfaces" ]]; then
                if [[ "$high_error_interfaces" =~ [5-9]\.[0-9]%|[0-9]{2,}\.[0-9]% ]]; then
                    report_issue "layer2" "CRITICAL" "network_error_rate" \
                        "Critical: High network error rates on interfaces:$high_error_interfaces" \
                        "Check network hardware and CNI plugin configuration"
                    status=2
                else
                    report_issue "layer2" "WARNING" "network_error_rate" \
                        "Warning: Elevated network error rates on interfaces:$high_error_interfaces" \
                        "Monitor network performance and check for hardware issues"
                    status=1
                fi
            fi
            
            if [[ -n "$high_drop_interfaces" ]]; then
                if [[ "$high_drop_interfaces" =~ [1-9]\.[0-9]%|[0-9]{2,}\.[0-9]% ]]; then
                    report_issue "layer2" "CRITICAL" "network_drop_rate" \
                        "Critical: High packet drop rates on interfaces:$high_drop_interfaces" \
                        "Check network capacity and CNI plugin resource limits"
                    status=2
                else
                    report_issue "layer2" "WARNING" "network_drop_rate" \
                        "Warning: Elevated packet drop rates on interfaces:$high_drop_interfaces" \
                        "Monitor network utilization and check for congestion"
                    status=1
                fi
            fi
        fi
    else
        log_verbose "Network statistics not available"
    fi
    
    return $status
}

check_pod_network_setup() {
    local status=0
    local k8s_kubectl
    
    log_debug "Checking pod network setup timing..."
    
    # Get kubectl command
    if ! k8s_kubectl=$(get_k8s_kubectl); then
        log_verbose "kubectl not available, skipping pod network setup check"
        return 0
    fi
    
    # Check for recent networking-related events
    local network_events
    if network_events=$($k8s_kubectl get events --all-namespaces --field-selector reason=FailedCreatePodSandBox,reason=NetworkNotReady,reason=CNINetworkConfig -o json 2>/dev/null); then
        
        # Look for recent network setup issues (last 15 minutes)
        local recent_network_issues
        if recent_network_issues=$(echo "$network_events" | jq -r --arg cutoff "$(date -d '15 minutes ago' -u +%Y-%m-%dT%H:%M:%SZ)" '.items[] | select(.lastTimestamp > $cutoff) | "\(.involvedObject.namespace // "default")/\(.involvedObject.name):\(.reason):\(.message)"' 2>/dev/null); then
            
            if [[ -n "$recent_network_issues" ]]; then
                local issue_count
                issue_count=$(echo "$recent_network_issues" | wc -l)
                
                local timeout_warning timeout_critical
                timeout_warning=$(get_layer2_config_int 'network.cni.pod_network_setup_warning_s' '30')
                timeout_critical=$(get_layer2_config_int 'network.cni.pod_network_setup_critical_s' '120')
                
                # Count issues that indicate timeouts
                local timeout_issues
                timeout_issues=$(echo "$recent_network_issues" | grep -i "timeout\|slow\|failed" | head -3 || true)
                
                if [[ -n "$timeout_issues" ]]; then
                    local sample_issues
                    sample_issues=$(echo "$timeout_issues" | cut -d: -f3 | tr '\n' '; ' | head -c 200)
                    
                    if [[ $issue_count -ge 5 ]]; then
                        report_issue "layer2" "CRITICAL" "pod_network_setup" \
                            "Critical: Multiple pod network setup issues ($issue_count in 15min): $sample_issues" \
                            "Check CNI plugin health and network configuration immediately"
                        status=2
                    else
                        report_issue "layer2" "WARNING" "pod_network_setup" \
                            "Warning: Pod network setup issues detected ($issue_count in 15min): $sample_issues" \
                            "Monitor CNI plugin performance and check for resource constraints"
                        status=1
                    fi
                fi
            fi
        fi
    else
        log_verbose "Failed to retrieve network setup events"
    fi
    
    return $status
}

check_ip_allocation() {
    local status=0
    local k8s_kubectl
    
    log_debug "Checking IP allocation status..."
    
    # Get kubectl command
    if ! k8s_kubectl=$(get_k8s_kubectl); then
        log_verbose "kubectl not available, skipping IP allocation check"
        return 0
    fi
    
    # Check for IP allocation failures in events
    local ip_events
    if ip_events=$($k8s_kubectl get events --all-namespaces --field-selector reason=FailedScheduling,reason=OutOfPods -o json 2>/dev/null); then
        
        # Look for IP/CIDR exhaustion messages
        local ip_exhaustion_events
        if ip_exhaustion_events=$(echo "$ip_events" | jq -r '.items[] | select(.message | test("IP|CIDR|address"; "i")) | "\(.involvedObject.namespace // "default")/\(.involvedObject.name):\(.message)"' 2>/dev/null); then
            
            if [[ -n "$ip_exhaustion_events" ]]; then
                local ip_issue_count
                ip_issue_count=$(echo "$ip_exhaustion_events" | wc -l)
                
                if [[ $ip_issue_count -gt 0 ]]; then
                    local sample_messages
                    sample_messages=$(echo "$ip_exhaustion_events" | head -2 | cut -d: -f2 | tr '\n' '; ')
                    
                    # Check failure rate threshold
                    local failure_warning failure_critical
                    failure_warning=$(get_layer2_config_float 'network.cni.ip_allocation_failure_rate_warning' '1.0')
                    failure_critical=$(get_layer2_config_float 'network.cni.ip_allocation_failure_rate_critical' '5.0')
                    
                    # Simplified evaluation based on count
                    if [[ $ip_issue_count -ge 10 ]]; then
                        report_issue "layer2" "CRITICAL" "ip_allocation_failure" \
                            "Critical: High IP allocation failure rate ($ip_issue_count issues): $sample_messages" \
                            "Check CNI plugin CIDR configuration and expand IP ranges"
                        status=2
                    elif [[ $ip_issue_count -ge 3 ]]; then
                        report_issue "layer2" "WARNING" "ip_allocation_failure" \
                            "Warning: IP allocation failures detected ($ip_issue_count issues): $sample_messages" \
                            "Monitor IP address usage and check CNI configuration"
                        status=1
                    fi
                fi
            fi
        fi
    else
        log_verbose "Failed to retrieve IP allocation events"
    fi
    
    return $status
}

check_network_policies() {
    local status=0
    local k8s_kubectl
    
    log_debug "Checking network policy synchronization..."
    
    # Get kubectl command
    if ! k8s_kubectl=$(get_k8s_kubectl); then
        log_verbose "kubectl not available, skipping network policy check"
        return 0
    fi
    
    # Check if NetworkPolicy resources are supported
    if $k8s_kubectl api-resources | grep -q networkpolicies 2>/dev/null; then
        
        # Get network policies
        local network_policies
        if network_policies=$($k8s_kubectl get networkpolicies --all-namespaces -o json 2>/dev/null); then
            
            local policy_count
            policy_count=$(echo "$network_policies" | jq '.items | length' 2>/dev/null || echo "0")
            
            if [[ $policy_count -gt 0 ]]; then
                log_verbose "Found $policy_count network policies"
                
                # Check for policy sync issues in events
                local policy_events
                if policy_events=$($k8s_kubectl get events --all-namespaces --field-selector involvedObject.kind=NetworkPolicy -o json 2>/dev/null); then
                    
                    local recent_policy_issues
                    if recent_policy_issues=$(echo "$policy_events" | jq -r --arg cutoff "$(date -d '10 minutes ago' -u +%Y-%m-%dT%H:%M:%SZ)" '.items[] | select(.lastTimestamp > $cutoff and (.message | test("error|failed|timeout"; "i"))) | "\(.involvedObject.name):\(.message)"' 2>/dev/null); then
                        
                        if [[ -n "$recent_policy_issues" ]]; then
                            local sync_issue_count
                            sync_issue_count=$(echo "$recent_policy_issues" | wc -l)
                            
                            local latency_warning latency_critical
                            latency_warning=$(get_layer2_config_int 'network.cni.policy_sync_latency_warning_s' '10')
                            latency_critical=$(get_layer2_config_int 'network.cni.policy_sync_latency_critical_s' '60')
                            
                            local sample_issues
                            sample_issues=$(echo "$recent_policy_issues" | head -2 | cut -d: -f2 | tr '\n' '; ')
                            
                            if [[ $sync_issue_count -ge 5 ]]; then
                                report_issue "layer2" "CRITICAL" "network_policy_sync" \
                                    "Critical: Multiple network policy sync issues ($sync_issue_count in 10min): $sample_issues" \
                                    "Check CNI plugin network policy support and controller health"
                                status=2
                            elif [[ $sync_issue_count -ge 2 ]]; then
                                report_issue "layer2" "WARNING" "network_policy_sync" \
                                    "Warning: Network policy sync issues detected ($sync_issue_count in 10min): $sample_issues" \
                                    "Monitor network policy controller and CNI plugin logs"
                                status=1
                            fi
                        fi
                    fi
                fi
            else
                log_verbose "No network policies found in cluster"
            fi
        fi
    else
        log_verbose "NetworkPolicy resources not supported in this cluster"
    fi
    
    return $status
}

monitor_cni_plugin() {
    local overall_status=0
    
    log_debug "Starting CNI plugin monitoring..."
    
    # Run all CNI checks
    check_cni_plugin_health || overall_status=1
    check_network_connectivity || overall_status=1
    check_network_performance || overall_status=1
    check_pod_network_setup || overall_status=1
    check_ip_allocation || overall_status=1
    check_network_policies || overall_status=1
    
    log_debug "CNI plugin monitoring completed with status: $overall_status"
    return $overall_status
}

# Main execution (when run directly)
if [[ "${BASH_SOURCE[0]}" == "${0}" ]]; then
    # Load Layer 2 configuration
    load_layer2_config || exit 1
    
    # Run CNI monitoring
    monitor_cni_plugin
    exit $?
fi