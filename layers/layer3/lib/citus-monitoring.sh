#!/bin/bash

# Layer 3: Citus (PostgreSQL) Monitoring Module
# Monitors Citus cluster health, replication lag, connections, query performance, and locks

# Get the kubernetes kubectl command (k0s or kubectl)
get_kubectl_cmd() {
    get_k8s_kubectl
}

# Check if Citus cluster is available
check_citus_cluster_available() {
    log_debug "Checking if Citus cluster is available..."
    
    local kubectl_cmd
    kubectl_cmd=$(get_kubectl_cmd) || return 1
    
    local citus_namespace
    citus_namespace=$(get_layer3_config "citus.kubernetes.namespace" "citus")
    
    # Check if Citus coordinator pods are running
    local coordinator_pods
    coordinator_pods=$($kubectl_cmd get pods -n "$citus_namespace" -l app=citus-coordinator --no-headers 2>/dev/null | wc -l)
    
    if [[ $coordinator_pods -eq 0 ]]; then
        log_debug "No Citus coordinator pods found in namespace $citus_namespace"
        return 1
    fi
    
    log_debug "Found $coordinator_pods Citus coordinator pods"
    return 0
}

# Execute PostgreSQL/Citus command
exec_citus_command() {
    local cmd="$1"
    local citus_namespace
    citus_namespace=$(get_layer3_config "citus.kubernetes.namespace" "citus")
    
    local kubectl_cmd
    kubectl_cmd=$(get_kubectl_cmd) || return 1
    
    # Find coordinator pod
    local coordinator_pod
    coordinator_pod=$($kubectl_cmd get pods -n "$citus_namespace" -l app=citus-coordinator --no-headers | head -1 | awk '{print $1}' 2>/dev/null)
    
    if [[ -z "$coordinator_pod" ]]; then
        log_debug "No Citus coordinator pod found for command execution"
        return 1
    fi
    
    log_debug "Executing Citus command in pod $coordinator_pod: $cmd"
    $kubectl_cmd exec -n "$citus_namespace" "$coordinator_pod" -- $cmd 2>/dev/null
}

# Check Citus replication lag
check_citus_replication_lag() {
    local status=0
    
    log_debug "Checking Citus replication lag..."
    
    if ! check_citus_cluster_available; then
        log_debug "Citus cluster not available, skipping replication lag check"
        return 0
    fi
    
    # Query replication lag using pg_stat_replication
    local lag_query="SELECT COALESCE(EXTRACT(EPOCH FROM replay_lag), 0) * 1000 as lag_ms FROM pg_stat_replication WHERE state = 'streaming' ORDER BY lag_ms DESC LIMIT 1;"
    local lag_result
    lag_result=$(exec_citus_command "psql -t -c \"$lag_query\"" 2>/dev/null)
    
    if [[ $? -ne 0 || -z "$lag_result" ]]; then
        log_debug "Failed to get Citus replication lag information"
        return 0
    fi
    
    local lag_ms
    lag_ms=$(echo "$lag_result" | tr -d ' \n\r' | grep -E '^[0-9]+\.?[0-9]*$' || echo "0")
    
    if [[ -n "$lag_ms" && $(echo "$lag_ms > 0" | bc -l 2>/dev/null || echo "0") -eq 1 ]]; then
        local lag_warning lag_critical
        lag_warning=$(get_layer3_config_int "citus.replication_lag_warning_ms" "5000")
        lag_critical=$(get_layer3_config_int "citus.replication_lag_critical_ms" "10000")
        
        if [[ $(echo "$lag_ms >= $lag_critical" | bc -l 2>/dev/null || echo "0") -eq 1 ]]; then
            report_issue "CRITICAL" "Citus Replication Lag" \
                "Critical replication lag: ${lag_ms}ms" \
                "Check network connectivity, coordinator load, and worker node health" "3"
            status=2
        elif [[ $(echo "$lag_ms >= $lag_warning" | bc -l 2>/dev/null || echo "0") -eq 1 ]]; then
            report_issue "WARNING" "Citus Replication Lag" \
                "High replication lag: ${lag_ms}ms" \
                "Monitor replication performance and investigate if lag increases" "3"
            status=1
        fi
    fi
    
    log_debug "Citus replication lag check completed"
    return $status
}

# Check Citus connection pool usage
check_citus_connections() {
    local status=0
    
    log_debug "Checking Citus connection pool usage..."
    
    if ! check_citus_cluster_available; then
        log_debug "Citus cluster not available, skipping connection check"
        return 0
    fi
    
    # Query current connections
    local conn_query="SELECT count(*) as current_connections FROM pg_stat_activity WHERE state = 'active';"
    local conn_result
    conn_result=$(exec_citus_command "psql -t -c \"$conn_query\"" 2>/dev/null)
    
    if [[ $? -ne 0 || -z "$conn_result" ]]; then
        log_debug "Failed to get Citus connection information"
        return 0
    fi
    
    local current_connections
    current_connections=$(echo "$conn_result" | tr -d ' \n\r')
    
    # Get max connections setting
    local max_conn_query="SELECT setting as max_connections FROM pg_settings WHERE name = 'max_connections';"
    local max_conn_result
    max_conn_result=$(exec_citus_command "psql -t -c \"$max_conn_query\"" 2>/dev/null)
    
    if [[ $? -eq 0 && -n "$max_conn_result" ]]; then
        local max_connections
        max_connections=$(echo "$max_conn_result" | tr -d ' \n\r')
        
        local conn_percent
        conn_percent=$((current_connections * 100 / max_connections))
        
        local conn_warning conn_critical
        conn_warning=$(get_layer3_config_int "citus.connection_pool_warning_percent" "80")
        conn_critical=$(get_layer3_config_int "citus.connection_pool_critical_percent" "90")
        
        if [[ $conn_percent -ge $conn_critical ]]; then
            report_issue "CRITICAL" "Citus Connections" \
                "Critical connection pool usage: $conn_percent% ($current_connections/$max_connections)" \
                "Increase max_connections, optimize connection pooling, or scale the cluster" "3"
            status=2
        elif [[ $conn_percent -ge $conn_warning ]]; then
            report_issue "WARNING" "Citus Connections" \
                "High connection pool usage: $conn_percent% ($current_connections/$max_connections)" \
                "Monitor connection usage and consider connection pool optimization" "3"
            status=1
        fi
    fi
    
    log_debug "Citus connection check completed"
    return $status
}

# Check Citus query performance
check_citus_query_performance() {
    local status=0
    
    log_debug "Checking Citus query performance..."
    
    if ! check_citus_cluster_available; then
        log_debug "Citus cluster not available, skipping query performance check"
        return 0
    fi
    
    # Query slow queries (if pg_stat_statements extension is available)
    local slow_query="SELECT count(*) as slow_queries FROM pg_stat_statements WHERE mean_exec_time > 5000;"
    local slow_result
    slow_result=$(exec_citus_command "psql -t -c \"$slow_query\"" 2>/dev/null)
    
    if [[ $? -eq 0 && -n "$slow_result" ]]; then
        local slow_count
        slow_count=$(echo "$slow_result" | tr -d ' \n\r')
        
        local slow_warning slow_critical
        slow_warning=$(get_layer3_config_int "citus.slow_query_count_warning" "10")
        slow_critical=$(get_layer3_config_int "citus.slow_query_count_critical" "25")
        
        if [[ $slow_count -ge $slow_critical ]]; then
            report_issue "CRITICAL" "Citus Slow Queries" \
                "Critical number of slow queries: $slow_count" \
                "Optimize query performance, add indexes, or investigate query patterns" "3"
            status=2
        elif [[ $slow_count -ge $slow_warning ]]; then
            report_issue "WARNING" "Citus Slow Queries" \
                "High number of slow queries: $slow_count" \
                "Monitor query performance and consider optimization" "3"
            status=1
        fi
    fi
    
    # Check for long-running queries
    local long_query="SELECT count(*) as long_running FROM pg_stat_activity WHERE state = 'active' AND query_start < now() - interval '5 minutes';"
    local long_result
    long_result=$(exec_citus_command "psql -t -c \"$long_query\"" 2>/dev/null)
    
    if [[ $? -eq 0 && -n "$long_result" ]]; then
        local long_count
        long_count=$(echo "$long_result" | tr -d ' \n\r')
        
        if [[ $long_count -gt 0 ]]; then
            report_issue "WARNING" "Citus Long Running Queries" \
                "Found $long_count long-running queries (>5 minutes)" \
                "Investigate long-running queries and consider query optimization" "3"
            [[ $status -eq 0 ]] && status=1
        fi
    fi
    
    log_debug "Citus query performance check completed"
    return $status
}

# Check Citus lock waits and deadlocks
check_citus_locks() {
    local status=0
    
    log_debug "Checking Citus locks and deadlocks..."
    
    if ! check_citus_cluster_available; then
        log_debug "Citus cluster not available, skipping lock check"
        return 0
    fi
    
    # Check for lock waits
    local lock_query="SELECT count(*) as waiting_locks FROM pg_locks WHERE NOT granted;"
    local lock_result
    lock_result=$(exec_citus_command "psql -t -c \"$lock_query\"" 2>/dev/null)
    
    if [[ $? -eq 0 && -n "$lock_result" ]]; then
        local waiting_locks
        waiting_locks=$(echo "$lock_result" | tr -d ' \n\r')
        
        if [[ $waiting_locks -gt 0 ]]; then
            local lock_warning
            lock_warning=$(get_layer3_config_int "citus.lock_wait_warning_count" "5")
            
            if [[ $waiting_locks -ge $lock_warning ]]; then
                report_issue "WARNING" "Citus Lock Waits" \
                    "Found $waiting_locks waiting locks" \
                    "Investigate lock contention and optimize transaction handling" "3"
                status=1
            fi
        fi
    fi
    
    # Check deadlock count (simplified check)
    local deadlock_query="SELECT deadlocks FROM pg_stat_database WHERE datname = current_database();"
    local deadlock_result
    deadlock_result=$(exec_citus_command "psql -t -c \"$deadlock_query\"" 2>/dev/null)
    
    if [[ $? -eq 0 && -n "$deadlock_result" ]]; then
        local deadlocks
        deadlocks=$(echo "$deadlock_result" | tr -d ' \n\r')
        
        # Simple deadlock check (would need historical tracking for better monitoring)
        if [[ $deadlocks -gt 0 ]]; then
            log_debug "Database has experienced $deadlocks deadlocks (cumulative)"
        fi
    fi
    
    log_debug "Citus lock check completed"
    return $status
}

# Main Citus cluster monitoring function
monitor_citus_cluster() {
    local status=0
    
    log_verbose "Monitoring Citus cluster..."
    
    # Check if monitoring is enabled
    local monitoring_enabled
    monitoring_enabled=$(get_layer3_config_bool "citus.monitoring_enabled" "true")
    
    if [[ "$monitoring_enabled" != "true" ]]; then
        log_debug "Citus monitoring is disabled"
        return 0
    fi
    
    # Check replication lag
    check_citus_replication_lag || status=1
    
    log_debug "Citus cluster monitoring completed with status: $status"
    return $status
}

# Citus connections monitoring function
monitor_citus_connections() {
    local status=0
    
    log_verbose "Monitoring Citus connections..."
    
    # Check if monitoring is enabled
    local monitoring_enabled
    monitoring_enabled=$(get_layer3_config_bool "citus.monitoring_enabled" "true")
    
    if [[ "$monitoring_enabled" != "true" ]]; then
        log_debug "Citus monitoring is disabled"
        return 0
    fi
    
    # Check connection pool usage
    check_citus_connections || status=1
    
    log_debug "Citus connections monitoring completed with status: $status"
    return $status
}

# Citus queries monitoring function
monitor_citus_queries() {
    local status=0
    
    log_verbose "Monitoring Citus queries..."
    
    # Check if monitoring is enabled
    local monitoring_enabled
    monitoring_enabled=$(get_layer3_config_bool "citus.monitoring_enabled" "true")
    
    if [[ "$monitoring_enabled" != "true" ]]; then
        log_debug "Citus monitoring is disabled"
        return 0
    fi
    
    # Check query performance
    check_citus_query_performance || status=1
    
    # Check locks and deadlocks
    check_citus_locks || status=1
    
    log_debug "Citus queries monitoring completed with status: $status"
    return $status
}