#!/bin/bash

# Layer 4: Microservices SLO/SLI Monitoring (Golden Signals)
# Monitors latency, traffic, errors, and saturation for microservices

# Check if microservices monitoring is enabled
is_microservices_monitoring_enabled() {
    local enabled
    enabled=$(get_layer4_config_bool "microservices.monitoring_enabled" "true")
    [[ "$enabled" == "true" ]]
}

# Discover and get Prometheus endpoint with intelligent fallbacks
get_prometheus_endpoint() {
    # Use cached endpoint if available and valid (exported environment variable)
    if [[ -n "${LAYER4_PROMETHEUS_ENDPOINT_CACHE:-}" ]]; then
        echo "$LAYER4_PROMETHEUS_ENDPOINT_CACHE"
        return 0
    fi
    
    local configured_endpoint
    configured_endpoint=$(get_layer4_config "microservices.prometheus.endpoint" "")
    
    # If explicitly configured, use it
    if [[ -n "$configured_endpoint" ]]; then
        log_debug "Using configured Prometheus endpoint: $configured_endpoint"
        export LAYER4_PROMETHEUS_ENDPOINT_CACHE="$configured_endpoint"
        echo "$configured_endpoint"
        return 0
    fi
    
    # Try to discover Prometheus endpoint using Kubernetes service discovery
    local discovered_endpoint
    discovered_endpoint=$(discover_prometheus_endpoint)
    
    if [[ -n "$discovered_endpoint" ]]; then
        log_debug "Discovered Prometheus endpoint: $discovered_endpoint"
        export LAYER4_PROMETHEUS_ENDPOINT_CACHE="$discovered_endpoint"
        echo "$discovered_endpoint"
        return 0
    fi
    
    # Fallback to default
    local default_endpoint="http://prometheus:9090"
    log_debug "Using fallback Prometheus endpoint: $default_endpoint"
    export LAYER4_PROMETHEUS_ENDPOINT_CACHE="$default_endpoint"
    echo "$default_endpoint"
}

# Discover Prometheus endpoint using Kubernetes service discovery
discover_prometheus_endpoint() {
    log_debug "Starting Prometheus service discovery..."
    
    # Check if kubectl is available
    local kubectl_cmd
    if ! kubectl_cmd=$(get_k8s_kubectl 2>/dev/null); then
        log_debug "kubectl not available for Prometheus service discovery"
        return 1
    fi
    
    # Common Prometheus service patterns to search for
    local service_patterns=(
        "prometheus-server"
        "prometheus-kube-prometheus-prometheus"
        "prometheus"
        "prometheus-operated"
        "kube-prometheus-stack-prometheus"
    )
    
    # Common namespaces to search
    local namespaces=(
        "monitoring"
        "kube-prometheus"
        "prometheus"
        "default"
        "kube-system"
    )
    
    # Try to find Prometheus service in each namespace
    for namespace in "${namespaces[@]}"; do
        log_debug "Searching for Prometheus services in namespace: $namespace"
        
        for pattern in "${service_patterns[@]}"; do
            # Check if service exists
            if $kubectl_cmd get svc -n "$namespace" "$pattern" &>/dev/null; then
                local port cluster_ip
                port=$($kubectl_cmd get svc -n "$namespace" "$pattern" -o jsonpath='{.spec.ports[0].port}' 2>/dev/null)
                cluster_ip=$($kubectl_cmd get svc -n "$namespace" "$pattern" -o jsonpath='{.spec.clusterIP}' 2>/dev/null)
                
                if [[ -n "$port" && -n "$cluster_ip" ]]; then
                    # Try multiple endpoint formats in order of preference
                    local endpoints=(
                        "http://${pattern}.${namespace}.svc.cluster.local:${port}"
                        "http://${pattern}.${namespace}:${port}"
                        "http://${cluster_ip}:${port}"
                    )
                    
                    for endpoint in "${endpoints[@]}"; do
                        log_debug "Found potential Prometheus service: $endpoint"
                        
                        # Test connectivity
                        if test_prometheus_connectivity "$endpoint"; then
                            log_debug "✓ Prometheus service discovery successful: $endpoint"
                            echo "$endpoint"
                            return 0
                        else
                            log_debug "✗ Service found but connectivity test failed: $endpoint"
                        fi
                    done
                fi
            fi
        done
    done
    
    log_debug "Prometheus service discovery failed - no accessible services found"
    return 1
}

# Test connectivity to Prometheus endpoint
test_prometheus_connectivity() {
    local endpoint="$1"
    local timeout="${2:-5}"
    
    log_debug "Testing Prometheus connectivity to: $endpoint"
    
    # Test basic connectivity first
    if curl -s --max-time "$timeout" "${endpoint}/api/v1/status/config" >/dev/null 2>&1; then
        log_debug "Successfully connected to Prometheus at $endpoint"
        return 0
    fi
    
    # Try alternative health endpoints
    if curl -s --max-time "$timeout" "${endpoint}/-/healthy" >/dev/null 2>&1; then
        log_debug "Successfully connected to Prometheus health endpoint at $endpoint"
        return 0
    fi
    
    if curl -s --max-time "$timeout" "${endpoint}/api/v1/status/buildinfo" >/dev/null 2>&1; then
        log_debug "Successfully connected to Prometheus build info endpoint at $endpoint"
        return 0
    fi
    
    log_debug "Failed to connect to Prometheus at $endpoint"
    return 1
}

# Execute Prometheus query
query_prometheus() {
    local query="$1"
    local endpoint="${2:-}"
    local timeout="${3:-}"
    
    if [[ -z "$endpoint" ]]; then
        endpoint=$(get_prometheus_endpoint)
    fi
    
    if [[ -z "$timeout" ]]; then
        timeout=$(get_layer4_config_int "microservices.prometheus.timeout_seconds" "30")
    fi
    
    log_debug "Executing Prometheus query: $query"
    
    local response
    if response=$(curl -s --max-time "$timeout" "${endpoint}/api/v1/query" \
        --data-urlencode "query=${query}" 2>/dev/null); then
        
        # Check if query was successful
        local status
        status=$(echo "$response" | jq -r '.status' 2>/dev/null || echo "error")
        
        if [[ "$status" == "success" ]]; then
            echo "$response" | jq -r '.data.result' 2>/dev/null || echo "[]"
        else
            log_debug "Prometheus query failed: $response"
            echo "[]"
        fi
    else
        log_debug "Failed to connect to Prometheus endpoint: $endpoint"
        echo "[]"
    fi
}

# Check service latency metrics (p95, p99)
check_service_latency() {
    if ! is_microservices_monitoring_enabled; then
        log_debug "Microservices monitoring disabled, skipping latency checks"
        return 0
    fi
    
    log_verbose "Checking microservices latency SLI"
    
    local status=0
    local monitoring_window
    monitoring_window=$(get_layer4_config_int "microservices.latency.monitoring_window_minutes" "5")
    
    local p95_warning
    local p95_critical
    local p99_warning
    local p99_critical
    
    p95_warning=$(get_layer4_config_int "microservices.latency.p95_warning_ms" "200")
    p95_critical=$(get_layer4_config_int "microservices.latency.p95_critical_ms" "500")
    p99_warning=$(get_layer4_config_int "microservices.latency.p99_warning_ms" "500")
    p99_critical=$(get_layer4_config_int "microservices.latency.p99_critical_ms" "1000")
    
    # Query p95 latency across all services
    local p95_query="histogram_quantile(0.95, sum(rate(http_request_duration_seconds_bucket{job=~\".*service.*\"}[${monitoring_window}m])) by (le, service))"
    local p95_results
    p95_results=$(query_prometheus "$p95_query")
    
    if [[ "$p95_results" != "[]" && -n "$p95_results" ]]; then
        echo "$p95_results" | jq -c '.[]' 2>/dev/null | while IFS= read -r result; do
            local service
            local latency_seconds
            local latency_ms
            
            service=$(echo "$result" | jq -r '.metric.service // .metric.job // "unknown"' 2>/dev/null || echo "unknown")
            latency_seconds=$(echo "$result" | jq -r '.value[1]' 2>/dev/null || echo "0")
            latency_ms=$(echo "scale=0; $latency_seconds * 1000 / 1" | bc -l 2>/dev/null || echo "0")
            
            if [[ -n "$latency_ms" && "$latency_ms" != "0" ]]; then
                if (( $(echo "$latency_ms >= $p95_critical" | bc -l 2>/dev/null || echo "0") )); then
                    report_issue "CRITICAL" "Microservices-Latency" \
                        "Service $service p95 latency (${latency_ms}ms) exceeds critical threshold (${p95_critical}ms)" \
                        "Investigate performance bottlenecks in $service" "4"
                    status=2
                elif (( $(echo "$latency_ms >= $p95_warning" | bc -l 2>/dev/null || echo "0") )); then
                    report_issue "WARNING" "Microservices-Latency" \
                        "Service $service p95 latency (${latency_ms}ms) exceeds warning threshold (${p95_warning}ms)" \
                        "Monitor $service performance and investigate if latency continues to increase" "4"
                    [[ $status -eq 0 ]] && status=1
                fi
            fi
        done
    else
        log_debug "No p95 latency metrics available"
    fi
    
    # Query p99 latency across all services (key SLO metric)
    local p99_query="histogram_quantile(0.99, sum(rate(http_request_duration_seconds_bucket{job=~\".*service.*\"}[${monitoring_window}m])) by (le, service))"
    local p99_results
    p99_results=$(query_prometheus "$p99_query")
    
    if [[ "$p99_results" != "[]" && -n "$p99_results" ]]; then
        echo "$p99_results" | jq -c '.[]' 2>/dev/null | while IFS= read -r result; do
            local service
            local latency_seconds
            local latency_ms
            
            service=$(echo "$result" | jq -r '.metric.service // .metric.job // "unknown"' 2>/dev/null || echo "unknown")
            latency_seconds=$(echo "$result" | jq -r '.value[1]' 2>/dev/null || echo "0")
            latency_ms=$(echo "scale=0; $latency_seconds * 1000 / 1" | bc -l 2>/dev/null || echo "0")
            
            if [[ -n "$latency_ms" && "$latency_ms" != "0" ]]; then
                if (( $(echo "$latency_ms >= $p99_critical" | bc -l 2>/dev/null || echo "0") )); then
                    report_issue "CRITICAL" "Microservices-Latency" \
                        "Service $service p99 latency (${latency_ms}ms) violates SLO (${p99_critical}ms)" \
                        "URGENT: Investigate performance issues in $service - SLO violation" "4"
                    status=2
                elif (( $(echo "$latency_ms >= $p99_warning" | bc -l 2>/dev/null || echo "0") )); then
                    report_issue "WARNING" "Microservices-Latency" \
                        "Service $service p99 latency (${latency_ms}ms) approaching SLO violation (${p99_warning}ms threshold)" \
                        "Investigate $service performance before SLO violation occurs" "4"
                    [[ $status -eq 0 ]] && status=1
                fi
            fi
        done
    else
        log_debug "No p99 latency metrics available"
    fi
    
    # Check key transaction latencies with stricter thresholds
    check_key_transaction_latencies || status=1
    
    return $status
}

# Check key transaction latencies with stricter SLO thresholds
check_key_transaction_latencies() {
    local status=0
    local monitoring_window
    monitoring_window=$(get_layer4_config_int "microservices.latency.monitoring_window_minutes" "5")
    
    # Get key transaction patterns from configuration
    local yq_cmd
    yq_cmd=$(get_yq_cmd)
    
    "$yq_cmd" eval '.microservices.latency.key_transactions[]' "$LAYER4_CONFIG_FILE" 2>/dev/null | while IFS= read -r transaction; do
        if [[ -n "$transaction" && "$transaction" != "null" ]]; then
            local pattern
            local p99_warning
            local p99_critical
            
            pattern=$(echo "$transaction" | "$yq_cmd" eval '.pattern' - 2>/dev/null || echo "")
            p99_warning=$(echo "$transaction" | "$yq_cmd" eval '.p99_warning_ms' - 2>/dev/null || echo "300")
            p99_critical=$(echo "$transaction" | "$yq_cmd" eval '.p99_critical_ms' - 2>/dev/null || echo "500")
            
            if [[ -n "$pattern" ]]; then
                log_debug "Checking key transaction latency for pattern: $pattern"
                
                # Query latency for this specific transaction pattern
                local transaction_query="histogram_quantile(0.99, sum(rate(http_request_duration_seconds_bucket{handler=~\"$pattern\"}[${monitoring_window}m])) by (le, service, handler))"
                local transaction_results
                transaction_results=$(query_prometheus "$transaction_query")
                
                if [[ "$transaction_results" != "[]" && -n "$transaction_results" ]]; then
                    echo "$transaction_results" | jq -c '.[]' 2>/dev/null | while IFS= read -r result; do
                        local service
                        local handler
                        local latency_seconds
                        local latency_ms
                        
                        service=$(echo "$result" | jq -r '.metric.service // "unknown"' 2>/dev/null || echo "unknown")
                        handler=$(echo "$result" | jq -r '.metric.handler // "unknown"' 2>/dev/null || echo "unknown")
                        latency_seconds=$(echo "$result" | jq -r '.value[1]' 2>/dev/null || echo "0")
                        latency_ms=$(echo "scale=0; $latency_seconds * 1000 / 1" | bc -l 2>/dev/null || echo "0")
                        
                        if [[ -n "$latency_ms" && "$latency_ms" != "0" ]]; then
                            if (( $(echo "$latency_ms >= $p99_critical" | bc -l 2>/dev/null || echo "0") )); then
                                report_issue "CRITICAL" "Microservices-KeyTransaction" \
                                    "Key transaction $handler in $service p99 latency (${latency_ms}ms) violates strict SLO (${p99_critical}ms)" \
                                    "URGENT: Key transaction SLO violation - investigate $handler in $service immediately" "4"
                                status=2
                            elif (( $(echo "$latency_ms >= $p99_warning" | bc -l 2>/dev/null || echo "0") )); then
                                report_issue "WARNING" "Microservices-KeyTransaction" \
                                    "Key transaction $handler in $service p99 latency (${latency_ms}ms) approaching SLO violation (${p99_warning}ms threshold)" \
                                    "Monitor key transaction $handler performance in $service closely" "4"
                                [[ $status -eq 0 ]] && status=1
                            fi
                        fi
                    done
                fi
            fi
        fi
    done
    
    return $status
}

# Check service traffic metrics (RPS)
check_service_traffic() {
    if ! is_microservices_monitoring_enabled; then
        log_debug "Microservices monitoring disabled, skipping traffic checks"
        return 0
    fi
    
    log_verbose "Checking microservices traffic SLI"
    
    local status=0
    local monitoring_window
    monitoring_window=$(get_layer4_config_int "microservices.traffic.monitoring_window_minutes" "5")
    
    local rps_warning
    local rps_critical
    local rps_drop_warning
    local rps_drop_critical
    
    rps_warning=$(get_layer4_config_int "microservices.traffic.rps_warning_threshold" "1000")
    rps_critical=$(get_layer4_config_int "microservices.traffic.rps_critical_threshold" "5000")
    rps_drop_warning=$(get_layer4_config_int "microservices.traffic.rps_drop_warning_percent" "50")
    rps_drop_critical=$(get_layer4_config_int "microservices.traffic.rps_drop_critical_percent" "80")
    
    # Query current RPS across all services
    local rps_query="sum(rate(http_requests_total{job=~\".*service.*\"}[${monitoring_window}m])) by (service)"
    local rps_results
    rps_results=$(query_prometheus "$rps_query")
    
    if [[ "$rps_results" != "[]" && -n "$rps_results" ]]; then
        echo "$rps_results" | jq -c '.[]' 2>/dev/null | while IFS= read -r result; do
            local service
            local current_rps
            
            service=$(echo "$result" | jq -r '.metric.service // .metric.job // "unknown"' 2>/dev/null || echo "unknown")
            current_rps=$(echo "$result" | jq -r '.value[1]' 2>/dev/null || echo "0")
            
            if [[ -n "$current_rps" && "$current_rps" != "0" ]]; then
                current_rps=$(echo "scale=1; $current_rps / 1" | bc -l 2>/dev/null || echo "0")
                
                if (( $(echo "$current_rps >= $rps_critical" | bc -l 2>/dev/null || echo "0") )); then
                    report_issue "CRITICAL" "Microservices-Traffic" \
                        "Service $service RPS (${current_rps}) exceeds critical threshold (${rps_critical})" \
                        "Check $service capacity and consider scaling or load balancing" "4"
                    status=2
                elif (( $(echo "$current_rps >= $rps_warning" | bc -l 2>/dev/null || echo "0") )); then
                    report_issue "WARNING" "Microservices-Traffic" \
                        "Service $service RPS (${current_rps}) exceeds warning threshold (${rps_warning})" \
                        "Monitor $service load and prepare for scaling if trend continues" "4"
                    [[ $status -eq 0 ]] && status=1
                fi
                
                # Check for traffic drops compared to baseline
                check_traffic_drop "$service" "$current_rps" "$rps_drop_warning" "$rps_drop_critical" || status=1
            fi
        done
    else
        log_debug "No RPS traffic metrics available"
    fi
    
    return $status
}

# Check for traffic drops compared to baseline
check_traffic_drop() {
    local service="$1"
    local current_rps="$2"
    local drop_warning_percent="$3"
    local drop_critical_percent="$4"
    
    local baseline_window
    baseline_window=$(get_layer4_config_int "microservices.traffic.baseline_window_minutes" "60")
    
    # Query baseline RPS for comparison (1 hour ago)
    local baseline_query="sum(rate(http_requests_total{service=\"$service\"}[5m])) by (service)"
    local baseline_time=$(($(date +%s) - baseline_window * 60))
    local baseline_results
    baseline_results=$(query_prometheus "$baseline_query&time=$baseline_time")
    
    if [[ "$baseline_results" != "[]" && -n "$baseline_results" ]]; then
        local baseline_rps
        baseline_rps=$(echo "$baseline_results" | jq -r '.[0].value[1]' 2>/dev/null || echo "0")
        
        if [[ -n "$baseline_rps" && "$baseline_rps" != "0" ]]; then
            baseline_rps=$(echo "scale=1; $baseline_rps / 1" | bc -l 2>/dev/null || echo "0")
            
            # Calculate percentage drop
            local drop_percent
            drop_percent=$(echo "scale=1; (($baseline_rps - $current_rps) / $baseline_rps) * 100" | bc -l 2>/dev/null || echo "0")
            
            if (( $(echo "$drop_percent >= $drop_critical_percent" | bc -l 2>/dev/null || echo "0") )); then
                report_issue "CRITICAL" "Microservices-TrafficDrop" \
                    "Service $service traffic dropped ${drop_percent}% from baseline (${baseline_rps} -> ${current_rps} RPS)" \
                    "URGENT: Investigate potential service outage or upstream issues for $service" "4"
                return 2
            elif (( $(echo "$drop_percent >= $drop_warning_percent" | bc -l 2>/dev/null || echo "0") )); then
                report_issue "WARNING" "Microservices-TrafficDrop" \
                    "Service $service traffic dropped ${drop_percent}% from baseline (${baseline_rps} -> ${current_rps} RPS)" \
                    "Monitor $service for potential issues causing traffic reduction" "4"
                return 1
            fi
        fi
    fi
    
    return 0
}

# Check service error rates (SLO violation detection)
check_service_error_rates() {
    if ! is_microservices_monitoring_enabled; then
        log_debug "Microservices monitoring disabled, skipping error rate checks"
        return 0
    fi
    
    log_verbose "Checking microservices error rate SLI"
    
    local status=0
    local monitoring_window
    monitoring_window=$(get_layer4_config_int "microservices.errors.monitoring_window_minutes" "5")
    
    local error_warning
    local error_critical
    
    error_warning=$(get_layer4_config_float "microservices.errors.error_rate_warning_percent" "0.5")
    error_critical=$(get_layer4_config_float "microservices.errors.error_rate_critical_percent" "1.0")
    
    # Query error rate across all services
    local error_rate_query="(sum(rate(http_requests_total{job=~\".*service.*\",code=~\"4..|5..\"}[${monitoring_window}m])) by (service) / sum(rate(http_requests_total{job=~\".*service.*\"}[${monitoring_window}m])) by (service)) * 100"
    local error_results
    error_results=$(query_prometheus "$error_rate_query")
    
    if [[ "$error_results" != "[]" && -n "$error_results" ]]; then
        echo "$error_results" | jq -c '.[]' 2>/dev/null | while IFS= read -r result; do
            local service
            local error_rate
            
            service=$(echo "$result" | jq -r '.metric.service // .metric.job // "unknown"' 2>/dev/null || echo "unknown")
            error_rate=$(echo "$result" | jq -r '.value[1]' 2>/dev/null || echo "0")
            
            if [[ -n "$error_rate" && "$error_rate" != "0" ]]; then
                error_rate=$(echo "scale=2; $error_rate / 1" | bc -l 2>/dev/null || echo "0")
                
                if (( $(echo "$error_rate >= $error_critical" | bc -l 2>/dev/null || echo "0") )); then
                    report_issue "CRITICAL" "Microservices-ErrorRate" \
                        "Service $service error rate (${error_rate}%) violates SLO (${error_critical}% threshold)" \
                        "URGENT: SLO violation - investigate errors in $service immediately" "4"
                    status=2
                elif (( $(echo "$error_rate >= $error_warning" | bc -l 2>/dev/null || echo "0") )); then
                    report_issue "WARNING" "Microservices-ErrorRate" \
                        "Service $service error rate (${error_rate}%) approaching SLO violation (${error_warning}% threshold)" \
                        "Monitor $service errors closely to prevent SLO violation" "4"
                    [[ $status -eq 0 ]] && status=1
                fi
            fi
        done
    else
        log_debug "No error rate metrics available"
    fi
    
    # Check for critical error patterns (5xx errors)
    check_critical_errors || status=1
    
    return $status
}

# Check for critical error patterns (5xx errors)
check_critical_errors() {
    local status=0
    local monitoring_window
    monitoring_window=$(get_layer4_config_int "microservices.errors.monitoring_window_minutes" "5")
    
    # Query 5xx error rate specifically
    local critical_error_query="sum(rate(http_requests_total{job=~\".*service.*\",code=~\"5..\"}[${monitoring_window}m])) by (service, code)"
    local critical_results
    critical_results=$(query_prometheus "$critical_error_query")
    
    if [[ "$critical_results" != "[]" && -n "$critical_results" ]]; then
        echo "$critical_results" | jq -c '.[]' 2>/dev/null | while IFS= read -r result; do
            local service
            local code
            local error_rate
            
            service=$(echo "$result" | jq -r '.metric.service // .metric.job // "unknown"' 2>/dev/null || echo "unknown")
            code=$(echo "$result" | jq -r '.metric.code // "5xx"' 2>/dev/null || echo "5xx")
            error_rate=$(echo "$result" | jq -r '.value[1]' 2>/dev/null || echo "0")
            
            if [[ -n "$error_rate" && "$error_rate" != "0" ]]; then
                error_rate=$(echo "scale=3; $error_rate / 1" | bc -l 2>/dev/null || echo "0")
                
                if (( $(echo "$error_rate > 0" | bc -l 2>/dev/null || echo "0") )); then
                    report_issue "CRITICAL" "Microservices-CriticalErrors" \
                        "Service $service generating ${code} errors at ${error_rate}/sec rate" \
                        "URGENT: Investigate ${code} server errors in $service" "4"
                    status=2
                fi
            fi
        done
    fi
    
    return $status
}

# Check service saturation (thread pools, connections, resources)
check_service_saturation() {
    if ! is_microservices_monitoring_enabled; then
        log_debug "Microservices monitoring disabled, skipping saturation checks"
        return 0
    fi
    
    log_verbose "Checking microservices saturation SLI"
    
    local status=0
    
    # Check thread pool utilization
    check_thread_pool_saturation || status=1
    
    # Check connection pool utilization
    check_connection_pool_saturation || status=1
    
    # Check memory utilization
    check_memory_saturation || status=1
    
    # Check CPU utilization
    check_cpu_saturation || status=1
    
    return $status
}

# Check thread pool utilization
check_thread_pool_saturation() {
    local status=0
    local warning_threshold
    local critical_threshold
    
    warning_threshold=$(get_layer4_config_int "microservices.saturation.thread_pool_warning_percent" "70")
    critical_threshold=$(get_layer4_config_int "microservices.saturation.thread_pool_critical_percent" "85")
    
    # Query thread pool utilization
    local thread_pool_query="(thread_pool_active_threads / thread_pool_max_threads) * 100"
    local thread_results
    thread_results=$(query_prometheus "$thread_pool_query")
    
    if [[ "$thread_results" != "[]" && -n "$thread_results" ]]; then
        echo "$thread_results" | jq -c '.[]' 2>/dev/null | while IFS= read -r result; do
            local service
            local utilization
            
            service=$(echo "$result" | jq -r '.metric.service // .metric.job // "unknown"' 2>/dev/null || echo "unknown")
            utilization=$(echo "$result" | jq -r '.value[1]' 2>/dev/null || echo "0")
            
            if [[ -n "$utilization" && "$utilization" != "0" ]]; then
                utilization=$(echo "scale=1; $utilization / 1" | bc -l 2>/dev/null || echo "0")
                
                if (( $(echo "$utilization >= $critical_threshold" | bc -l 2>/dev/null || echo "0") )); then
                    report_issue "CRITICAL" "Microservices-ThreadPoolSaturation" \
                        "Service $service thread pool utilization (${utilization}%) exceeds critical threshold (${critical_threshold}%)" \
                        "Scale $service or optimize thread pool configuration to prevent request queuing" "4"
                    status=2
                elif (( $(echo "$utilization >= $warning_threshold" | bc -l 2>/dev/null || echo "0") )); then
                    report_issue "WARNING" "Microservices-ThreadPoolSaturation" \
                        "Service $service thread pool utilization (${utilization}%) exceeds warning threshold (${warning_threshold}%)" \
                        "Monitor $service thread pool and consider scaling if utilization continues to increase" "4"
                    [[ $status -eq 0 ]] && status=1
                fi
            fi
        done
    else
        log_debug "No thread pool metrics available"
    fi
    
    return $status
}

# Check connection pool utilization
check_connection_pool_saturation() {
    local status=0
    local warning_threshold
    local critical_threshold
    
    warning_threshold=$(get_layer4_config_int "microservices.saturation.connection_pool_warning_percent" "80")
    critical_threshold=$(get_layer4_config_int "microservices.saturation.connection_pool_critical_percent" "90")
    
    # Query connection pool utilization
    local conn_pool_query="(connection_pool_active_connections / connection_pool_max_connections) * 100"
    local conn_results
    conn_results=$(query_prometheus "$conn_pool_query")
    
    if [[ "$conn_results" != "[]" && -n "$conn_results" ]]; then
        echo "$conn_results" | jq -c '.[]' 2>/dev/null | while IFS= read -r result; do
            local service
            local utilization
            
            service=$(echo "$result" | jq -r '.metric.service // .metric.job // "unknown"' 2>/dev/null || echo "unknown")
            utilization=$(echo "$result" | jq -r '.value[1]' 2>/dev/null || echo "0")
            
            if [[ -n "$utilization" && "$utilization" != "0" ]]; then
                utilization=$(echo "scale=1; $utilization / 1" | bc -l 2>/dev/null || echo "0")
                
                if (( $(echo "$utilization >= $critical_threshold" | bc -l 2>/dev/null || echo "0") )); then
                    report_issue "CRITICAL" "Microservices-ConnectionPoolSaturation" \
                        "Service $service connection pool utilization (${utilization}%) exceeds critical threshold (${critical_threshold}%)" \
                        "Scale database connections for $service or optimize connection usage" "4"
                    status=2
                elif (( $(echo "$utilization >= $warning_threshold" | bc -l 2>/dev/null || echo "0") )); then
                    report_issue "WARNING" "Microservices-ConnectionPoolSaturation" \
                        "Service $service connection pool utilization (${utilization}%) exceeds warning threshold (${warning_threshold}%)" \
                        "Monitor $service database connections and consider pool tuning" "4"
                    [[ $status -eq 0 ]] && status=1
                fi
            fi
        done
    else
        log_debug "No connection pool metrics available"
    fi
    
    return $status
}

# Check memory saturation
check_memory_saturation() {
    local status=0
    local warning_threshold
    local critical_threshold
    
    warning_threshold=$(get_layer4_config_int "microservices.saturation.memory_warning_percent" "80")
    critical_threshold=$(get_layer4_config_int "microservices.saturation.memory_critical_percent" "90")
    
    # Query memory utilization for microservices
    local memory_query="(process_resident_memory_bytes{job=~\".*service.*\"} / container_spec_memory_limit_bytes{job=~\".*service.*\"}) * 100"
    local memory_results
    memory_results=$(query_prometheus "$memory_query")
    
    if [[ "$memory_results" != "[]" && -n "$memory_results" ]]; then
        echo "$memory_results" | jq -c '.[]' 2>/dev/null | while IFS= read -r result; do
            local service
            local utilization
            
            service=$(echo "$result" | jq -r '.metric.service // .metric.job // "unknown"' 2>/dev/null || echo "unknown")
            utilization=$(echo "$result" | jq -r '.value[1]' 2>/dev/null || echo "0")
            
            if [[ -n "$utilization" && "$utilization" != "0" ]]; then
                utilization=$(echo "scale=1; $utilization / 1" | bc -l 2>/dev/null || echo "0")
                
                if (( $(echo "$utilization >= $critical_threshold" | bc -l 2>/dev/null || echo "0") )); then
                    report_issue "CRITICAL" "Microservices-MemorySaturation" \
                        "Service $service memory utilization (${utilization}%) exceeds critical threshold (${critical_threshold}%)" \
                        "Scale $service or investigate memory leaks to prevent OOMKilled" "4"
                    status=2
                elif (( $(echo "$utilization >= $warning_threshold" | bc -l 2>/dev/null || echo "0") )); then
                    report_issue "WARNING" "Microservices-MemorySaturation" \
                        "Service $service memory utilization (${utilization}%) exceeds warning threshold (${warning_threshold}%)" \
                        "Monitor $service memory usage and consider scaling or optimization" "4"
                    [[ $status -eq 0 ]] && status=1
                fi
            fi
        done
    else
        log_debug "No memory utilization metrics available"
    fi
    
    return $status
}

# Check CPU saturation
check_cpu_saturation() {
    local status=0
    local warning_threshold
    local critical_threshold
    
    warning_threshold=$(get_layer4_config_int "microservices.saturation.cpu_warning_percent" "75")
    critical_threshold=$(get_layer4_config_int "microservices.saturation.cpu_critical_percent" "85")
    
    # Query CPU utilization for microservices
    local cpu_query="rate(process_cpu_seconds_total{job=~\".*service.*\"}[5m]) * 100"
    local cpu_results
    cpu_results=$(query_prometheus "$cpu_query")
    
    if [[ "$cpu_results" != "[]" && -n "$cpu_results" ]]; then
        echo "$cpu_results" | jq -c '.[]' 2>/dev/null | while IFS= read -r result; do
            local service
            local utilization
            
            service=$(echo "$result" | jq -r '.metric.service // .metric.job // "unknown"' 2>/dev/null || echo "unknown")
            utilization=$(echo "$result" | jq -r '.value[1]' 2>/dev/null || echo "0")
            
            if [[ -n "$utilization" && "$utilization" != "0" ]]; then
                utilization=$(echo "scale=1; $utilization / 1" | bc -l 2>/dev/null || echo "0")
                
                if (( $(echo "$utilization >= $critical_threshold" | bc -l 2>/dev/null || echo "0") )); then
                    report_issue "CRITICAL" "Microservices-CPUSaturation" \
                        "Service $service CPU utilization (${utilization}%) exceeds critical threshold (${critical_threshold}%)" \
                        "Scale $service or optimize CPU-intensive operations" "4"
                    status=2
                elif (( $(echo "$utilization >= $warning_threshold" | bc -l 2>/dev/null || echo "0") )); then
                    report_issue "WARNING" "Microservices-CPUSaturation" \
                        "Service $service CPU utilization (${utilization}%) exceeds warning threshold (${warning_threshold}%)" \
                        "Monitor $service CPU usage and consider scaling if trend continues" "4"
                    [[ $status -eq 0 ]] && status=1
                fi
            fi
        done
    else
        log_debug "No CPU utilization metrics available"
    fi
    
    return $status
}