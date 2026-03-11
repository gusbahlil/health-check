#!/bin/bash

# Layer 3: Redis / Redis Dapr Monitoring Module
# Monitors Redis instances, memory utilization, eviction rates, latency, replication, and persistence

# Get the kubernetes kubectl command (k0s or kubectl)
get_kubectl_cmd() {
    get_k8s_kubectl
}

# Check if Redis cluster is available
check_redis_cluster_available() {
    log_debug "Checking if Redis cluster is available..."
    
    local kubectl_cmd
    kubectl_cmd=$(get_kubectl_cmd) || return 1
    
    local redis_namespace
    redis_namespace=$(get_layer3_config "redis.kubernetes.namespace" "redis")
    
    # Check if Redis pods are running
    local redis_pods
    redis_pods=$($kubectl_cmd get pods -n "$redis_namespace" -l app=redis --no-headers 2>/dev/null | wc -l)
    
    if [[ $redis_pods -eq 0 ]]; then
        # Try alternative label patterns
        redis_pods=$($kubectl_cmd get pods -n "$redis_namespace" --field-selector=status.phase=Running --no-headers 2>/dev/null | grep -c redis)
    fi
    
    if [[ $redis_pods -eq 0 ]]; then
        log_debug "No Redis pods found in namespace $redis_namespace"
        return 1
    fi
    
    log_debug "Found $redis_pods Redis pods"
    return 0
}

# Execute Redis command (using kubectl exec)
exec_redis_command() {
    local cmd="$1"
    local redis_namespace
    redis_namespace=$(get_layer3_config "redis.kubernetes.namespace" "redis")
    
    local kubectl_cmd
    kubectl_cmd=$(get_kubectl_cmd) || return 1
    
    # Try to find a Redis pod to execute commands on
    local redis_pod
    redis_pod=$($kubectl_cmd get pods -n "$redis_namespace" -l app=redis --no-headers | head -1 | awk '{print $1}' 2>/dev/null)
    
    if [[ -z "$redis_pod" ]]; then
        # Try alternative selection
        redis_pod=$($kubectl_cmd get pods -n "$redis_namespace" --field-selector=status.phase=Running --no-headers | grep redis | head -1 | awk '{print $1}' 2>/dev/null)
    fi
    
    if [[ -z "$redis_pod" ]]; then
        log_debug "No Redis pod found for command execution"
        return 1
    fi
    
    log_debug "Executing Redis command in pod $redis_pod: $cmd"
    $kubectl_cmd exec -n "$redis_namespace" "$redis_pod" -- $cmd 2>/dev/null
}

# Get Redis info
get_redis_info() {
    local section="$1"
    local cmd="redis-cli INFO"
    
    if [[ -n "$section" ]]; then
        cmd="redis-cli INFO $section"
    fi
    
    exec_redis_command "$cmd"
}

# Check Redis memory utilization
check_redis_memory() {
    local status=0
    
    log_debug "Checking Redis memory utilization..."
    
    if ! check_redis_cluster_available; then
        log_debug "Redis cluster not available, skipping memory check"
        return 0
    fi
    
    # Get memory info
    local memory_info
    memory_info=$(get_redis_info "memory")
    
    if [[ $? -ne 0 || -z "$memory_info" ]]; then
        log_debug "Failed to get Redis memory information"
        return 0
    fi
    
    # Parse memory usage
    local used_memory_rss maxmemory
    used_memory_rss=$(echo "$memory_info" | grep "used_memory_rss:" | cut -d':' -f2 | tr -d '\r\n')
    maxmemory=$(echo "$memory_info" | grep "maxmemory:" | cut -d':' -f2 | tr -d '\r\n')
    
    # Handle cases where maxmemory is 0 (no limit set)
    if [[ -z "$used_memory_rss" || "$used_memory_rss" == "0" ]]; then
        log_debug "Could not determine Redis memory usage"
        return 0
    fi
    
    local memory_percent
    if [[ -z "$maxmemory" || "$maxmemory" == "0" ]]; then
        # No memory limit set, check against available system memory
        log_debug "No Redis memory limit set, checking against system memory"
        
        # Get pod memory limits instead
        local kubectl_cmd redis_namespace redis_pod
        kubectl_cmd=$(get_kubectl_cmd)
        redis_namespace=$(get_layer3_config "redis.kubernetes.namespace" "redis")
        redis_pod=$($kubectl_cmd get pods -n "$redis_namespace" -l app=redis --no-headers | head -1 | awk '{print $1}' 2>/dev/null)
        
        if [[ -n "$redis_pod" ]]; then
            local memory_limit
            memory_limit=$($kubectl_cmd get pod "$redis_pod" -n "$redis_namespace" -o jsonpath='{.spec.containers[0].resources.limits.memory}' 2>/dev/null)
            
            if [[ -n "$memory_limit" ]]; then
                # Convert memory limit to bytes (simplified conversion)
                local limit_bytes
                if [[ "$memory_limit" =~ Mi$ ]]; then
                    limit_bytes=$((${memory_limit%Mi} * 1024 * 1024))
                elif [[ "$memory_limit" =~ Gi$ ]]; then
                    limit_bytes=$((${memory_limit%Gi} * 1024 * 1024 * 1024))
                else
                    limit_bytes="$memory_limit"
                fi
                
                memory_percent=$((used_memory_rss * 100 / limit_bytes))
            fi
        fi
    else
        memory_percent=$((used_memory_rss * 100 / maxmemory))
    fi
    
    if [[ -n "$memory_percent" ]]; then
        local memory_warning memory_critical
        memory_warning=$(get_layer3_config_int "redis.memory_utilization_warning" "85")
        memory_critical=$(get_layer3_config_int "redis.memory_utilization_critical" "90")
        
        if [[ $memory_percent -ge $memory_critical ]]; then
            report_issue "CRITICAL" "Redis Memory" \
                "Critical memory utilization: ${memory_percent}% ($(($used_memory_rss / 1024 / 1024))MB)" \
                "Increase memory limits, optimize data structures, or implement data expiration policies" "3"
            status=2
        elif [[ $memory_percent -ge $memory_warning ]]; then
            report_issue "WARNING" "Redis Memory" \
                "High memory utilization: ${memory_percent}% ($(($used_memory_rss / 1024 / 1024))MB)" \
                "Monitor memory usage and consider memory optimization" "3"
            status=1
        fi
    fi
    
    # Check memory fragmentation
    local mem_fragmentation_ratio
    mem_fragmentation_ratio=$(echo "$memory_info" | grep "mem_fragmentation_ratio:" | cut -d':' -f2 | tr -d '\r\n')
    
    if [[ -n "$mem_fragmentation_ratio" ]]; then
        local fragmentation_warning fragmentation_critical
        fragmentation_warning=$(get_layer3_config_float "redis.memory_fragmentation_warning" "1.5")
        fragmentation_critical=$(get_layer3_config_float "redis.memory_fragmentation_critical" "2.0")
        
        # Use bc for float comparison if available
        if command -v bc &>/dev/null; then
            if (( $(echo "$mem_fragmentation_ratio >= $fragmentation_critical" | bc -l) )); then
                report_issue "CRITICAL" "Redis Memory Fragmentation" \
                    "Critical memory fragmentation ratio: $mem_fragmentation_ratio" \
                    "Consider restarting Redis instance or implementing memory defragmentation" "3"
                [[ $status -lt 2 ]] && status=2
            elif (( $(echo "$mem_fragmentation_ratio >= $fragmentation_warning" | bc -l) )); then
                report_issue "WARNING" "Redis Memory Fragmentation" \
                    "High memory fragmentation ratio: $mem_fragmentation_ratio" \
                    "Monitor fragmentation and consider memory optimization" "3"
                [[ $status -eq 0 ]] && status=1
            fi
        fi
    fi
    
    log_debug "Redis memory check completed"
    return $status
}

# Check Redis eviction rates
check_redis_evictions() {
    local status=0
    
    log_debug "Checking Redis eviction rates..."
    
    if ! check_redis_cluster_available; then
        log_debug "Redis cluster not available, skipping eviction check"
        return 0
    fi
    
    # Get stats info
    local stats_info
    stats_info=$(get_redis_info "stats")
    
    if [[ $? -ne 0 || -z "$stats_info" ]]; then
        log_debug "Failed to get Redis stats information"
        return 0
    fi
    
    # Parse evicted keys
    local evicted_keys
    evicted_keys=$(echo "$stats_info" | grep "evicted_keys:" | cut -d':' -f2 | tr -d '\r\n')
    
    if [[ -z "$evicted_keys" ]]; then
        log_debug "Could not determine Redis eviction count"
        return 0
    fi
    
    # Simple eviction rate check (could be enhanced with historical tracking)
    local eviction_timestamp_file="/tmp/redis_eviction_check"
    local current_time
    current_time=$(date +%s)
    
    if [[ -f "$eviction_timestamp_file" ]]; then
        local prev_data
        prev_data=$(cat "$eviction_timestamp_file")
        local prev_time prev_evictions
        prev_time=$(echo "$prev_data" | cut -d':' -f1)
        prev_evictions=$(echo "$prev_data" | cut -d':' -f2)
        
        local time_diff eviction_diff eviction_rate
        time_diff=$((current_time - prev_time))
        eviction_diff=$((evicted_keys - prev_evictions))
        
        if [[ $time_diff -gt 0 ]]; then
            eviction_rate=$((eviction_diff / time_diff))
            
            local eviction_warning eviction_critical
            eviction_warning=$(get_layer3_config_int "redis.eviction_rate_warning" "100")
            eviction_critical=$(get_layer3_config_int "redis.eviction_rate_critical" "500")
            
            if [[ $eviction_rate -ge $eviction_critical ]]; then
                report_issue "CRITICAL" "Redis Evictions" \
                    "Critical eviction rate: $eviction_rate keys/second (cache thrashing detected)" \
                    "Increase memory limits, optimize TTL settings, or review caching strategy" "3"
                status=2
            elif [[ $eviction_rate -ge $eviction_warning ]]; then
                report_issue "WARNING" "Redis Evictions" \
                    "High eviction rate: $eviction_rate keys/second" \
                    "Monitor cache performance and consider memory optimization" "3"
                status=1
            fi
        fi
    fi
    
    # Update timestamp file
    echo "$current_time:$evicted_keys" > "$eviction_timestamp_file"
    
    log_debug "Redis eviction check completed"
    return $status
}

# Check Redis performance (latency, ops/sec)
check_redis_performance() {
    local status=0
    
    log_debug "Checking Redis performance..."
    
    if ! check_redis_cluster_available; then
        log_debug "Redis cluster not available, skipping performance check"
        return 0
    fi
    
    # Get server info for operations per second
    local stats_info
    stats_info=$(get_redis_info "stats")
    
    if [[ $? -ne 0 || -z "$stats_info" ]]; then
        log_debug "Failed to get Redis stats information"
        return 0
    fi
    
    # Parse total commands processed
    local total_commands_processed
    total_commands_processed=$(echo "$stats_info" | grep "total_commands_processed:" | cut -d':' -f2 | tr -d '\r\n')
    
    # Simple latency test using PING command
    local ping_start ping_end ping_latency
    ping_start=$(date +%s%N)
    if exec_redis_command "redis-cli PING" >/dev/null; then
        ping_end=$(date +%s%N)
        ping_latency=$(( (ping_end - ping_start) / 1000000 ))  # Convert to milliseconds
        
        local latency_warning latency_critical
        latency_warning=$(get_layer3_config_int "redis.latency_warning_ms" "10")
        latency_critical=$(get_layer3_config_int "redis.latency_critical_ms" "50")
        
        if [[ $ping_latency -ge $latency_critical ]]; then
            report_issue "CRITICAL" "Redis Latency" \
                "Critical response latency: ${ping_latency}ms" \
                "Check network connectivity, Redis load, and server resources" "3"
            status=2
        elif [[ $ping_latency -ge $latency_warning ]]; then
            report_issue "WARNING" "Redis Latency" \
                "High response latency: ${ping_latency}ms" \
                "Monitor Redis performance and investigate potential bottlenecks" "3"
            status=1
        fi
    fi
    
    # Check keyspace hit ratio
    local keyspace_hits keyspace_misses
    keyspace_hits=$(echo "$stats_info" | grep "keyspace_hits:" | cut -d':' -f2 | tr -d '\r\n')
    keyspace_misses=$(echo "$stats_info" | grep "keyspace_misses:" | cut -d':' -f2 | tr -d '\r\n')
    
    if [[ -n "$keyspace_hits" && -n "$keyspace_misses" && $((keyspace_hits + keyspace_misses)) -gt 0 ]]; then
        local hit_ratio
        hit_ratio=$(echo "scale=2; $keyspace_hits / ($keyspace_hits + $keyspace_misses)" | bc -l 2>/dev/null || echo "0")
        
        local hit_ratio_warning
        hit_ratio_warning=$(get_layer3_config_float "redis.hit_ratio_warning" "0.8")
        
        if command -v bc &>/dev/null && (( $(echo "$hit_ratio < $hit_ratio_warning" | bc -l) )); then
            report_issue "WARNING" "Redis Hit Ratio" \
                "Low cache hit ratio: ${hit_ratio} (${hit_ratio_warning} expected)" \
                "Review caching strategy, TTL settings, and data access patterns" "3"
            [[ $status -eq 0 ]] && status=1
        fi
    fi
    
    log_debug "Redis performance check completed"
    return $status
}

# Check Redis replication
check_redis_replication() {
    local status=0
    
    log_debug "Checking Redis replication..."
    
    if ! check_redis_cluster_available; then
        log_debug "Redis cluster not available, skipping replication check"
        return 0
    fi
    
    # Get replication info
    local replication_info
    replication_info=$(get_redis_info "replication")
    
    if [[ $? -ne 0 || -z "$replication_info" ]]; then
        log_debug "Failed to get Redis replication information"
        return 0
    fi
    
    # Check if this is a slave instance
    local role
    role=$(echo "$replication_info" | grep "role:" | cut -d':' -f2 | tr -d '\r\n')
    
    if [[ "$role" == "slave" ]]; then
        # Check master link status
        local master_link_status
        master_link_status=$(echo "$replication_info" | grep "master_link_status:" | cut -d':' -f2 | tr -d '\r\n')
        
        if [[ "$master_link_status" != "up" ]]; then
            report_issue "CRITICAL" "Redis Replication" \
                "Master link status is $master_link_status" \
                "Check network connectivity to master and investigate replication issues" "3"
            status=2
        fi
        
        # Check replication lag
        local master_repl_offset slave_repl_offset
        master_repl_offset=$(echo "$replication_info" | grep "master_repl_offset:" | cut -d':' -f2 | tr -d '\r\n')
        slave_repl_offset=$(echo "$replication_info" | grep "slave_repl_offset:" | cut -d':' -f2 | tr -d '\r\n')
        
        if [[ -n "$master_repl_offset" && -n "$slave_repl_offset" ]]; then
            local repl_lag
            repl_lag=$((master_repl_offset - slave_repl_offset))
            
            # Convert to approximate time lag (simplified calculation)
            local lag_warning lag_critical
            lag_warning=$(get_layer3_config_int "redis.replication_lag_warning_ms" "1000")
            lag_critical=$(get_layer3_config_int "redis.replication_lag_critical_ms" "5000")
            
            # Note: Redis offset lag is in bytes, not time. This is a simplified check.
            if [[ $repl_lag -gt 10000000 ]]; then  # ~10MB lag as critical
                report_issue "CRITICAL" "Redis Replication Lag" \
                    "High replication lag: $repl_lag bytes behind master" \
                    "Check network bandwidth, master load, and replication configuration" "3"
                [[ $status -lt 2 ]] && status=2
            elif [[ $repl_lag -gt 1000000 ]]; then  # ~1MB lag as warning
                report_issue "WARNING" "Redis Replication Lag" \
                    "Moderate replication lag: $repl_lag bytes behind master" \
                    "Monitor replication performance and investigate if lag increases" "3"
                [[ $status -eq 0 ]] && status=1
            fi
        fi
    elif [[ "$role" == "master" ]]; then
        # Check connected slaves
        local connected_slaves
        connected_slaves=$(echo "$replication_info" | grep "connected_slaves:" | cut -d':' -f2 | tr -d '\r\n')
        
        if [[ -n "$connected_slaves" && "$connected_slaves" -eq 0 ]]; then
            log_debug "Redis master has no connected slaves (may be expected)"
        fi
    fi
    
    log_debug "Redis replication check completed"
    return $status
}

# Check Redis persistence (RDB/AOF)
check_redis_persistence() {
    local status=0
    
    log_debug "Checking Redis persistence..."
    
    if ! check_redis_cluster_available; then
        log_debug "Redis cluster not available, skipping persistence check"
        return 0
    fi
    
    # Get persistence info
    local persistence_info
    persistence_info=$(get_redis_info "persistence")
    
    if [[ $? -ne 0 || -z "$persistence_info" ]]; then
        log_debug "Failed to get Redis persistence information"
        return 0
    fi
    
    # Check RDB save status
    local rdb_last_save_time rdb_last_bgsave_status
    rdb_last_save_time=$(echo "$persistence_info" | grep "rdb_last_save_time:" | cut -d':' -f2 | tr -d '\r\n')
    rdb_last_bgsave_status=$(echo "$persistence_info" | grep "rdb_last_bgsave_status:" | cut -d':' -f2 | tr -d '\r\n')
    
    if [[ -n "$rdb_last_save_time" ]]; then
        local current_time save_age_hours
        current_time=$(date +%s)
        save_age_hours=$(( (current_time - rdb_last_save_time) / 3600 ))
        
        local save_warning_hours save_critical_hours
        save_warning_hours=$(get_layer3_config_int "redis.rdb_last_save_time_warning_hours" "24")
        save_critical_hours=$(get_layer3_config_int "redis.rdb_last_save_time_critical_hours" "48")
        
        if [[ $save_age_hours -ge $save_critical_hours ]]; then
            report_issue "CRITICAL" "Redis RDB Persistence" \
                "RDB backup is $save_age_hours hours old (last status: $rdb_last_bgsave_status)" \
                "Check RDB configuration, disk space, and backup process" "3"
            status=2
        elif [[ $save_age_hours -ge $save_warning_hours ]]; then
            report_issue "WARNING" "Redis RDB Persistence" \
                "RDB backup is $save_age_hours hours old (last status: $rdb_last_bgsave_status)" \
                "Monitor backup process and verify RDB configuration" "3"
            status=1
        fi
    fi
    
    if [[ "$rdb_last_bgsave_status" == "err" ]]; then
        report_issue "CRITICAL" "Redis RDB Persistence" \
            "Last RDB background save failed" \
            "Check disk space, permissions, and Redis logs for errors" "3"
        status=2
    fi
    
    # Check AOF if enabled
    local aof_enabled aof_last_rewrite_time_sec aof_rewrite_in_progress
    aof_enabled=$(echo "$persistence_info" | grep "aof_enabled:" | cut -d':' -f2 | tr -d '\r\n')
    aof_last_rewrite_time_sec=$(echo "$persistence_info" | grep "aof_last_rewrite_time_sec:" | cut -d':' -f2 | tr -d '\r\n')
    aof_rewrite_in_progress=$(echo "$persistence_info" | grep "aof_rewrite_in_progress:" | cut -d':' -f2 | tr -d '\r\n')
    
    if [[ "$aof_enabled" == "1" ]]; then
        if [[ -n "$aof_last_rewrite_time_sec" && "$aof_last_rewrite_time_sec" != "-1" ]]; then
            local rewrite_warning rewrite_critical
            rewrite_warning=$(get_layer3_config_int "redis.aof_rewrite_time_warning_seconds" "300")
            rewrite_critical=$(get_layer3_config_int "redis.aof_rewrite_time_critical_seconds" "600")
            
            if [[ $aof_last_rewrite_time_sec -ge $rewrite_critical ]]; then
                report_issue "CRITICAL" "Redis AOF Persistence" \
                    "AOF rewrite took ${aof_last_rewrite_time_sec}s (in progress: $aof_rewrite_in_progress)" \
                    "Check disk I/O performance and AOF configuration" "3"
                [[ $status -lt 2 ]] && status=2
            elif [[ $aof_last_rewrite_time_sec -ge $rewrite_warning ]]; then
                report_issue "WARNING" "Redis AOF Persistence" \
                    "AOF rewrite took ${aof_last_rewrite_time_sec}s (in progress: $aof_rewrite_in_progress)" \
                    "Monitor AOF performance and disk I/O" "3"
                [[ $status -eq 0 ]] && status=1
            fi
        fi
    fi
    
    log_debug "Redis persistence check completed"
    return $status
}

# Main Redis instances monitoring function
monitor_redis_instances() {
    local status=0
    
    log_verbose "Monitoring Redis instances..."
    
    # Check if monitoring is enabled
    local monitoring_enabled
    monitoring_enabled=$(get_layer3_config_bool "redis.monitoring_enabled" "true")
    
    if [[ "$monitoring_enabled" != "true" ]]; then
        log_debug "Redis monitoring is disabled"
        return 0
    fi
    
    # Check memory utilization
    check_redis_memory || status=1
    
    # Check eviction rates
    check_redis_evictions || status=1
    
    log_debug "Redis instances monitoring completed with status: $status"
    return $status
}

# Redis performance monitoring function
monitor_redis_performance() {
    local status=0
    
    log_verbose "Monitoring Redis performance..."
    
    # Check if monitoring is enabled
    local monitoring_enabled
    monitoring_enabled=$(get_layer3_config_bool "redis.monitoring_enabled" "true")
    
    if [[ "$monitoring_enabled" != "true" ]]; then
        log_debug "Redis monitoring is disabled"
        return 0
    fi
    
    # Check performance metrics
    check_redis_performance || status=1
    
    log_debug "Redis performance monitoring completed with status: $status"
    return $status
}

# Redis replication monitoring function
monitor_redis_replication() {
    local status=0
    
    log_verbose "Monitoring Redis replication..."
    
    # Check if monitoring is enabled
    local monitoring_enabled
    monitoring_enabled=$(get_layer3_config_bool "redis.monitoring_enabled" "true")
    
    if [[ "$monitoring_enabled" != "true" ]]; then
        log_debug "Redis monitoring is disabled"
        return 0
    fi
    
    # Check replication health
    check_redis_replication || status=1
    
    # Check persistence
    check_redis_persistence || status=1
    
    log_debug "Redis replication monitoring completed with status: $status"
    return $status
}