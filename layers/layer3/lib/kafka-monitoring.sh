#!/bin/bash

# Layer 3: Kafka Monitoring Module
# Monitors Kafka cluster health, under-replicated partitions, consumer lag, and broker resources

# Get the kubernetes kubectl command (k0s or kubectl)
get_kubectl_cmd() {
    get_k8s_kubectl
}

# Check if Kafka cluster is available
check_kafka_cluster_available() {
    log_debug "Checking if Kafka cluster is available..."
    
    local kubectl_cmd
    kubectl_cmd=$(get_kubectl_cmd) || return 1
    
    local kafka_namespace
    kafka_namespace=$(get_layer3_config "kafka.kubernetes.namespace" "kafka")
    
    # Check if Kafka pods are running
    local kafka_pods
    kafka_pods=$($kubectl_cmd get pods -n "$kafka_namespace" -l app=kafka --no-headers 2>/dev/null | wc -l)
    
    if [[ $kafka_pods -eq 0 ]]; then
        log_debug "No Kafka pods found in namespace $kafka_namespace"
        return 1
    fi
    
    log_debug "Found $kafka_pods Kafka pods"
    return 0
}

# Execute Kafka command (using kubectl exec or direct kafka tools)
exec_kafka_command() {
    local cmd="$1"
    local kafka_namespace
    kafka_namespace=$(get_layer3_config "kafka.kubernetes.namespace" "kafka")
    
    local kubectl_cmd
    kubectl_cmd=$(get_kubectl_cmd) || return 1
    
    # Try to find a Kafka pod to execute commands on
    local kafka_pod
    kafka_pod=$($kubectl_cmd get pods -n "$kafka_namespace" -l app=kafka --no-headers | head -1 | awk '{print $1}' 2>/dev/null)
    
    if [[ -z "$kafka_pod" ]]; then
        log_debug "No Kafka pod found for command execution"
        return 1
    fi
    
    log_debug "Executing Kafka command in pod $kafka_pod: $cmd"
    $kubectl_cmd exec -n "$kafka_namespace" "$kafka_pod" -- $cmd 2>/dev/null
}

# Check for under-replicated partitions (URP)
check_kafka_urp() {
    local status=0
    
    log_debug "Checking Kafka under-replicated partitions..."
    
    if ! check_kafka_cluster_available; then
        log_debug "Kafka cluster not available, skipping URP check"
        return 0
    fi
    
    # Get URP count using kafka-topics command
    local urp_output
    urp_output=$(exec_kafka_command "kafka-topics.sh --bootstrap-server localhost:9092 --describe --under-replicated-partitions" 2>/dev/null)
    
    if [[ $? -ne 0 ]]; then
        log_debug "Failed to get URP information"
        return 0
    fi
    
    local urp_count
    urp_count=$(echo "$urp_output" | grep -c "Topic:" 2>/dev/null || echo "0")
    
    local urp_warning
    urp_warning=$(get_layer3_config_int "kafka.urp_warning_count" "0")
    local urp_critical
    urp_critical=$(get_layer3_config_int "kafka.urp_critical_count" "5")
    
    if [[ $urp_count -gt $urp_critical ]]; then
        report_issue "CRITICAL" "Kafka URP" \
            "Found $urp_count under-replicated partitions (critical threshold: $urp_critical)" \
            "Check broker health, network connectivity, and replication factor settings" "3"
        status=2
    elif [[ $urp_count -gt $urp_warning ]]; then
        # Check duration - URP should persist for warning duration before alerting
        local warning_duration
        warning_duration=$(get_layer3_config_int "kafka.urp_warning_duration_minutes" "5")
        
        # Simple persistence check using timestamp files (could be enhanced with proper state management)
        local urp_timestamp_file="/tmp/kafka_urp_timestamp"
        local current_time
        current_time=$(date +%s)
        
        if [[ -f "$urp_timestamp_file" ]]; then
            local last_urp_time
            last_urp_time=$(cat "$urp_timestamp_file")
            local duration_minutes
            duration_minutes=$(( (current_time - last_urp_time) / 60 ))
            
            if [[ $duration_minutes -ge $warning_duration ]]; then
                report_issue "WARNING" "Kafka URP" \
                    "Found $urp_count under-replicated partitions persisting for $duration_minutes minutes" \
                    "Monitor broker health and investigate replication issues" "3"
                status=1
            fi
        else
            # First time seeing URP, record timestamp
            echo "$current_time" > "$urp_timestamp_file"
        fi
    else
        # No URP issues, remove timestamp file if it exists
        [[ -f "/tmp/kafka_urp_timestamp" ]] && rm -f "/tmp/kafka_urp_timestamp"
    fi
    
    log_debug "Kafka URP check completed: $urp_count under-replicated partitions"
    return $status
}

# Check for offline partitions
check_kafka_offline_partitions() {
    local status=0
    
    log_debug "Checking Kafka offline partitions..."
    
    if ! check_kafka_cluster_available; then
        log_debug "Kafka cluster not available, skipping offline partition check"
        return 0
    fi
    
    # Get offline partitions using kafka-topics command
    local offline_output
    offline_output=$(exec_kafka_command "kafka-topics.sh --bootstrap-server localhost:9092 --describe --unavailable-partitions" 2>/dev/null)
    
    if [[ $? -ne 0 ]]; then
        log_debug "Failed to get offline partition information"
        return 0
    fi
    
    local offline_count
    offline_count=$(echo "$offline_output" | grep -c "Topic:" 2>/dev/null || echo "0")
    
    local offline_critical
    offline_critical=$(get_layer3_config_int "kafka.offline_partitions_critical_count" "1")
    
    if [[ $offline_count -ge $offline_critical ]]; then
        report_issue "CRITICAL" "Kafka Offline Partitions" \
            "Found $offline_count offline partitions" \
            "Investigate broker failures, check leader election, and verify partition assignments" "3"
        status=2
    fi
    
    log_debug "Kafka offline partitions check completed: $offline_count offline partitions"
    return $status
}

# Check consumer group lag
check_kafka_consumer_lag() {
    local status=0
    
    log_debug "Checking Kafka consumer group lag..."
    
    if ! check_kafka_cluster_available; then
        log_debug "Kafka cluster not available, skipping consumer lag check"
        return 0
    fi
    
    # Get consumer group list
    local consumer_groups
    consumer_groups=$(exec_kafka_command "kafka-consumer-groups.sh --bootstrap-server localhost:9092 --list" 2>/dev/null)
    
    if [[ $? -ne 0 || -z "$consumer_groups" ]]; then
        log_debug "No consumer groups found or failed to list groups"
        return 0
    fi
    
    local lag_warning
    lag_warning=$(get_layer3_config_int "kafka.consumer_lag_warning_threshold" "1000")
    local lag_critical
    lag_critical=$(get_layer3_config_int "kafka.consumer_lag_critical_threshold" "10000")
    local lag_growth_threshold
    lag_growth_threshold=$(get_layer3_config_int "kafka.consumer_lag_growth_threshold" "1000")
    
    local high_lag_groups=()
    local critical_lag_groups=()
    
    while IFS= read -r group; do
        [[ -z "$group" ]] && continue
        
        # Get consumer group details
        local group_details
        group_details=$(exec_kafka_command "kafka-consumer-groups.sh --bootstrap-server localhost:9092 --describe --group '$group'" 2>/dev/null)
        
        if [[ $? -ne 0 ]]; then
            log_debug "Failed to get details for consumer group: $group"
            continue
        fi
        
        # Parse lag information (skip header line)
        local max_lag=0
        local total_lag=0
        
        while IFS= read -r line; do
            [[ "$line" =~ ^GROUP || -z "$line" ]] && continue
            
            local lag
            lag=$(echo "$line" | awk '{print $5}' | grep -E '^[0-9]+$' || echo "0")
            
            if [[ $lag -gt $max_lag ]]; then
                max_lag=$lag
            fi
            total_lag=$((total_lag + lag))
        done <<< "$group_details"
        
        # Check lag thresholds
        if [[ $max_lag -ge $lag_critical ]]; then
            critical_lag_groups+=("$group:$max_lag")
        elif [[ $max_lag -ge $lag_warning ]]; then
            high_lag_groups+=("$group:$max_lag")
        fi
        
    done <<< "$consumer_groups"
    
    # Report issues
    if [[ ${#critical_lag_groups[@]} -gt 0 ]]; then
        local critical_groups_info=$(printf "%s " "${critical_lag_groups[@]}")
        report_issue "CRITICAL" "Kafka Consumer Lag" \
            "Critical consumer lag detected: $critical_groups_info" \
            "Check consumer health, increase consumer instances, or optimize message processing" "3"
        status=2
    elif [[ ${#high_lag_groups[@]} -gt 0 ]]; then
        local warning_groups_info=$(printf "%s " "${high_lag_groups[@]}")
        report_issue "WARNING" "Kafka Consumer Lag" \
            "High consumer lag detected: $warning_groups_info" \
            "Monitor consumer performance and consider scaling consumers" "3"
        status=1
    fi
    
    log_debug "Kafka consumer lag check completed"
    return $status
}

# Check broker resource utilization
check_kafka_broker_resources() {
    local status=0
    
    log_debug "Checking Kafka broker resource utilization..."
    
    if ! check_kafka_cluster_available; then
        log_debug "Kafka cluster not available, skipping broker resource check"
        return 0
    fi
    
    local kubectl_cmd
    kubectl_cmd=$(get_kubectl_cmd) || return 1
    
    local kafka_namespace
    kafka_namespace=$(get_layer3_config "kafka.kubernetes.namespace" "kafka")
    
    # Get broker pod patterns
    local broker_pattern
    broker_pattern=$(get_layer3_config "kafka.kubernetes.broker_pod_pattern" "kafka-*")
    
    # Get Kafka pods with resource usage
    local kubectl_output
    kubectl_output=$($kubectl_cmd top pods -n "$kafka_namespace" --no-headers 2>/dev/null)
    
    if [[ $? -ne 0 ]]; then
        log_debug "Failed to get pod resource usage (metrics-server may not be available)"
        return 0
    fi
    
    local cpu_warning
    cpu_warning=$(get_layer3_config_int "kafka.broker_cpu_warning" "85")
    local cpu_critical
    cpu_critical=$(get_layer3_config_int "kafka.broker_cpu_critical" "90")
    local memory_warning
    memory_warning=$(get_layer3_config_int "kafka.broker_memory_warning" "85")
    local memory_critical
    memory_critical=$(get_layer3_config_int "kafka.broker_memory_critical" "90")
    
    local high_cpu_brokers=()
    local critical_cpu_brokers=()
    local high_memory_brokers=()
    local critical_memory_brokers=()
    
    while IFS= read -r line; do
        [[ -z "$line" ]] && continue
        
        local pod_name cpu_usage memory_usage
        pod_name=$(echo "$line" | awk '{print $1}')
        cpu_usage=$(echo "$line" | awk '{print $2}' | sed 's/m$//')  # Remove 'm' suffix
        memory_usage=$(echo "$line" | awk '{print $3}' | sed 's/Mi$//')  # Remove 'Mi' suffix
        
        # Check if this is a Kafka broker pod (basic pattern matching)
        if [[ ! "$pod_name" =~ kafka ]]; then
            continue
        fi
        
        # Get pod resource limits for percentage calculation
        local pod_spec
        pod_spec=$($kubectl_cmd get pod "$pod_name" -n "$kafka_namespace" -o json 2>/dev/null)
        
        if [[ $? -eq 0 ]]; then
            # Extract CPU and memory limits (simplified - could be enhanced)
            local cpu_limit_m memory_limit_mi
            cpu_limit_m=$(echo "$pod_spec" | jq -r '.spec.containers[0].resources.limits.cpu // "1000m"' | sed 's/m$//')
            memory_limit_mi=$(echo "$pod_spec" | jq -r '.spec.containers[0].resources.limits.memory // "1Gi"' | sed 's/Mi$//' | sed 's/Gi$/000/')
            
            # Calculate usage percentages
            local cpu_percent memory_percent
            cpu_percent=$((cpu_usage * 100 / cpu_limit_m))
            memory_percent=$((memory_usage * 100 / memory_limit_mi))
            
            # Check CPU thresholds
            if [[ $cpu_percent -ge $cpu_critical ]]; then
                critical_cpu_brokers+=("$pod_name:${cpu_percent}%")
            elif [[ $cpu_percent -ge $cpu_warning ]]; then
                high_cpu_brokers+=("$pod_name:${cpu_percent}%")
            fi
            
            # Check memory thresholds
            if [[ $memory_percent -ge $memory_critical ]]; then
                critical_memory_brokers+=("$pod_name:${memory_percent}%")
            elif [[ $memory_percent -ge $memory_warning ]]; then
                high_memory_brokers+=("$pod_name:${memory_percent}%")
            fi
        fi
        
    done <<< "$kubectl_output"
    
    # Report CPU issues
    if [[ ${#critical_cpu_brokers[@]} -gt 0 ]]; then
        local critical_cpu_info=$(printf "%s " "${critical_cpu_brokers[@]}")
        report_issue "CRITICAL" "Kafka Broker CPU" \
            "Critical CPU usage on brokers: $critical_cpu_info" \
            "Scale brokers horizontally, optimize JVM settings, or increase CPU limits" "3"
        status=2
    elif [[ ${#high_cpu_brokers[@]} -gt 0 ]]; then
        local warning_cpu_info=$(printf "%s " "${high_cpu_brokers[@]}")
        report_issue "WARNING" "Kafka Broker CPU" \
            "High CPU usage on brokers: $warning_cpu_info" \
            "Monitor broker performance and consider resource optimization" "3"
        status=1
    fi
    
    # Report memory issues
    if [[ ${#critical_memory_brokers[@]} -gt 0 ]]; then
        local critical_memory_info=$(printf "%s " "${critical_memory_brokers[@]}")
        report_issue "CRITICAL" "Kafka Broker Memory" \
            "Critical memory usage on brokers: $critical_memory_info" \
            "Increase memory limits, optimize JVM heap settings, or scale brokers" "3"
        [[ $status -lt 2 ]] && status=2
    elif [[ ${#high_memory_brokers[@]} -gt 0 ]]; then
        local warning_memory_info=$(printf "%s " "${high_memory_brokers[@]}")
        report_issue "WARNING" "Kafka Broker Memory" \
            "High memory usage on brokers: $warning_memory_info" \
            "Monitor memory usage and consider memory optimization" "3"
        [[ $status -eq 0 ]] && status=1
    fi
    
    log_debug "Kafka broker resource check completed"
    return $status
}

# Main Kafka cluster monitoring function
monitor_kafka_cluster() {
    local status=0
    
    log_verbose "Monitoring Kafka cluster health..."
    
    # Check if monitoring is enabled
    local monitoring_enabled
    monitoring_enabled=$(get_layer3_config_bool "kafka.monitoring_enabled" "true")
    
    if [[ "$monitoring_enabled" != "true" ]]; then
        log_debug "Kafka monitoring is disabled"
        return 0
    fi
    
    # Check under-replicated partitions
    check_kafka_urp || status=1
    
    # Check offline partitions
    check_kafka_offline_partitions || status=1
    
    log_debug "Kafka cluster monitoring completed with status: $status"
    return $status
}

# Consumer groups monitoring function
monitor_kafka_consumer_groups() {
    local status=0
    
    log_verbose "Monitoring Kafka consumer groups..."
    
    # Check if monitoring is enabled
    local monitoring_enabled
    monitoring_enabled=$(get_layer3_config_bool "kafka.monitoring_enabled" "true")
    
    if [[ "$monitoring_enabled" != "true" ]]; then
        log_debug "Kafka monitoring is disabled"
        return 0
    fi
    
    # Check consumer group lag
    check_kafka_consumer_lag || status=1
    
    log_debug "Kafka consumer groups monitoring completed with status: $status"
    return $status
}

# Broker resources monitoring function
monitor_kafka_broker_resources() {
    local status=0
    
    log_verbose "Monitoring Kafka broker resources..."
    
    # Check if monitoring is enabled
    local monitoring_enabled
    monitoring_enabled=$(get_layer3_config_bool "kafka.monitoring_enabled" "true")
    
    if [[ "$monitoring_enabled" != "true" ]]; then
        log_debug "Kafka monitoring is disabled"
        return 0
    fi
    
    # Check broker resource utilization
    check_kafka_broker_resources || status=1
    
    log_debug "Kafka broker resources monitoring completed with status: $status"
    return $status
}