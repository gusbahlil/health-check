#!/bin/bash

# Layer 4: Data Integrity Monitoring
# Monitors end-to-end latency, data consistency, message processing, and replication lag

# Check if data integrity monitoring is enabled
is_data_integrity_monitoring_enabled() {
    local enabled
    enabled=$(get_layer4_config_bool "data_integrity.monitoring_enabled" "true")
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

# Get Prometheus endpoint for metrics queries with discovery
get_prometheus_endpoint() {
    # Use cached endpoint from microservices monitoring if available
    if [[ -n "${LAYER4_PROMETHEUS_ENDPOINT_CACHE:-}" ]]; then
        echo "$LAYER4_PROMETHEUS_ENDPOINT_CACHE"
        return 0
    fi
    
    local configured_endpoint
    configured_endpoint=$(get_layer4_config "microservices.prometheus.endpoint" "")
    
    # If explicitly configured, use it
    if [[ -n "$configured_endpoint" ]]; then
        export LAYER4_PROMETHEUS_ENDPOINT_CACHE="$configured_endpoint"
        echo "$configured_endpoint"
        return 0
    fi
    
    # Try simple discovery as fallback
    local discovered_endpoint
    discovered_endpoint=$(discover_prometheus_endpoint_simple)
    
    if [[ -n "$discovered_endpoint" ]]; then
        export LAYER4_PROMETHEUS_ENDPOINT_CACHE="$discovered_endpoint"
        echo "$discovered_endpoint"
        return 0
    fi
    
    # Fallback to default
    local default_endpoint="http://prometheus:9090"
    export LAYER4_PROMETHEUS_ENDPOINT_CACHE="$default_endpoint"
    echo "$default_endpoint"
}

# Simple Prometheus discovery for data integrity module
discover_prometheus_endpoint_simple() {
    # Use cached endpoint if available and valid
    if [[ -n "${PROMETHEUS_ENDPOINT_CACHE:-}" ]]; then
        echo "$PROMETHEUS_ENDPOINT_CACHE"
        return 0
    fi
    
    local kubectl_cmd
    if ! kubectl_cmd=$(get_k8s_kubectl 2>/dev/null); then
        return 1
    fi
    
    # Common Prometheus service patterns to search for
    local service_patterns=("prometheus-server" "prometheus")
    local namespaces=("monitoring" "default")
    
    # Try to find Prometheus service in each namespace
    for namespace in "${namespaces[@]}"; do
        for pattern in "${service_patterns[@]}"; do
            if $kubectl_cmd get svc -n "$namespace" "$pattern" &>/dev/null; then
                local port cluster_ip
                port=$($kubectl_cmd get svc -n "$namespace" "$pattern" -o jsonpath='{.spec.ports[0].port}' 2>/dev/null)
                cluster_ip=$($kubectl_cmd get svc -n "$namespace" "$pattern" -o jsonpath='{.spec.clusterIP}' 2>/dev/null)
                
                if [[ -n "$port" && -n "$cluster_ip" ]]; then
                    local endpoint="http://${cluster_ip}:${port}"
                    
                    # Test connectivity
                    if curl -s --max-time 3 "${endpoint}/api/v1/status/buildinfo" >/dev/null 2>&1; then
                        PROMETHEUS_ENDPOINT_CACHE="$endpoint"
                        echo "$endpoint"
                        return 0
                    fi
                fi
            fi
        done
    done
    
    return 1
}

# Execute Prometheus query with timeout
query_prometheus() {
    local query="$1"
    local endpoint="${2:-}"
    local timeout="${3:-}"
    
    if [[ -z "$endpoint" ]]; then
        endpoint=$(get_prometheus_endpoint)
    fi
    
    if [[ -z "$timeout" ]]; then
        timeout=30
    fi
    
    log_debug "Executing Prometheus query: $query"
    
    local response
    if response=$(curl -s --max-time "$timeout" "${endpoint}/api/v1/query" \
        --data-urlencode "query=${query}" 2>/dev/null); then
        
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

# Check end-to-end latency (Kafka produce to DB commit)
check_end_to_end_latency() {
    if ! is_data_integrity_monitoring_enabled; then
        log_debug "Data integrity monitoring disabled, skipping end-to-end latency checks"
        return 0
    fi
    
    log_verbose "Checking end-to-end data latency"
    
    local status=0
    local monitoring_window
    monitoring_window=$(get_layer4_config_int "data_integrity.end_to_end_latency.monitoring_window_minutes" "5")
    
    local kafka_to_db_warning
    local kafka_to_db_critical
    local api_to_db_warning
    local api_to_db_critical
    
    kafka_to_db_warning=$(get_layer4_config_int "data_integrity.end_to_end_latency.kafka_to_db_warning_ms" "1000")
    kafka_to_db_critical=$(get_layer4_config_int "data_integrity.end_to_end_latency.kafka_to_db_critical_ms" "5000")
    api_to_db_warning=$(get_layer4_config_int "data_integrity.end_to_end_latency.api_to_db_warning_ms" "500")
    api_to_db_critical=$(get_layer4_config_int "data_integrity.end_to_end_latency.api_to_db_critical_ms" "2000")
    
    # Check Kafka to database end-to-end latency
    check_kafka_to_db_latency "$kafka_to_db_warning" "$kafka_to_db_critical" "$monitoring_window" || status=1
    
    # Check API to database latency
    check_api_to_db_latency "$api_to_db_warning" "$api_to_db_critical" "$monitoring_window" || status=1
    
    return $status
}

# Check Kafka produce to DB commit latency
check_kafka_to_db_latency() {
    local warning_threshold="$1"
    local critical_threshold="$2"
    local window_minutes="$3"
    
    log_debug "Checking Kafka to database end-to-end latency"
    
    # Query end-to-end latency metrics from Prometheus
    local e2e_query="histogram_quantile(0.95, sum(rate(kafka_to_db_latency_seconds_bucket[${window_minutes}m])) by (le, service)) * 1000"
    local e2e_results
    e2e_results=$(query_prometheus "$e2e_query")
    
    local status=0
    
    if [[ "$e2e_results" != "[]" && -n "$e2e_results" ]]; then
        echo "$e2e_results" | jq -c '.[]' 2>/dev/null | while IFS= read -r result; do
            local service
            local latency_ms
            
            service=$(echo "$result" | jq -r '.metric.service // "unknown"' 2>/dev/null || echo "unknown")
            latency_ms=$(echo "$result" | jq -r '.value[1]' 2>/dev/null || echo "0")
            
            if [[ -n "$latency_ms" && "$latency_ms" != "0" ]]; then
                latency_ms=$(echo "scale=0; $latency_ms / 1" | bc -l 2>/dev/null || echo "0")
                
                if (( $(echo "$latency_ms >= $critical_threshold" | bc -l 2>/dev/null || echo "0") )); then
                    report_issue "CRITICAL" "DataIntegrity-E2ELatency" \
                        "Service $service Kafka->DB end-to-end latency (${latency_ms}ms) exceeds critical threshold (${critical_threshold}ms)" \
                        "URGENT: Investigate data pipeline performance bottlenecks in $service" "4"
                    status=2
                elif (( $(echo "$latency_ms >= $warning_threshold" | bc -l 2>/dev/null || echo "0") )); then
                    report_issue "WARNING" "DataIntegrity-E2ELatency" \
                        "Service $service Kafka->DB end-to-end latency (${latency_ms}ms) exceeds warning threshold (${warning_threshold}ms)" \
                        "Monitor data pipeline performance in $service" "4"
                    [[ $status -eq 0 ]] && status=1
                fi
            fi
        done
    else
        log_debug "No Kafka to DB end-to-end latency metrics available"
    fi
    
    return $status
}

# Check API to database latency
check_api_to_db_latency() {
    local warning_threshold="$1"
    local critical_threshold="$2"
    local window_minutes="$3"
    
    log_debug "Checking API to database latency"
    
    # Query API to database latency metrics
    local api_db_query="histogram_quantile(0.95, sum(rate(database_operation_duration_seconds_bucket{operation=\"write\"}[${window_minutes}m])) by (le, service)) * 1000"
    local api_db_results
    api_db_results=$(query_prometheus "$api_db_query")
    
    local status=0
    
    if [[ "$api_db_results" != "[]" && -n "$api_db_results" ]]; then
        echo "$api_db_results" | jq -c '.[]' 2>/dev/null | while IFS= read -r result; do
            local service
            local latency_ms
            
            service=$(echo "$result" | jq -r '.metric.service // "unknown"' 2>/dev/null || echo "unknown")
            latency_ms=$(echo "$result" | jq -r '.value[1]' 2>/dev/null || echo "0")
            
            if [[ -n "$latency_ms" && "$latency_ms" != "0" ]]; then
                latency_ms=$(echo "scale=0; $latency_ms / 1" | bc -l 2>/dev/null || echo "0")
                
                if (( $(echo "$latency_ms >= $critical_threshold" | bc -l 2>/dev/null || echo "0") )); then
                    report_issue "CRITICAL" "DataIntegrity-APIDBLatency" \
                        "Service $service API->DB write latency (${latency_ms}ms) exceeds critical threshold (${critical_threshold}ms)" \
                        "URGENT: Investigate database write performance issues in $service" "4"
                    status=2
                elif (( $(echo "$latency_ms >= $warning_threshold" | bc -l 2>/dev/null || echo "0") )); then
                    report_issue "WARNING" "DataIntegrity-APIDBLatency" \
                        "Service $service API->DB write latency (${latency_ms}ms) exceeds warning threshold (${warning_threshold}ms)" \
                        "Monitor database write performance in $service" "4"
                    [[ $status -eq 0 ]] && status=1
                fi
            fi
        done
    else
        log_debug "No API to DB latency metrics available"
    fi
    
    return $status
}

# Check data consistency across replicas
check_data_consistency() {
    if ! is_data_integrity_monitoring_enabled; then
        log_debug "Data integrity monitoring disabled, skipping data consistency checks"
        return 0
    fi
    
    log_verbose "Checking data consistency across replicas"
    
    local status=0
    
    local replica_lag_warning
    local replica_lag_critical
    local discrepancy_warning_threshold
    
    replica_lag_warning=$(get_layer4_config_int "data_integrity.data_consistency.replica_lag_warning_ms" "1000")
    replica_lag_critical=$(get_layer4_config_int "data_integrity.data_consistency.replica_lag_critical_ms" "5000")
    discrepancy_warning_threshold=$(get_layer4_config_int "data_integrity.data_consistency.discrepancy_warning_threshold" "1")
    
    # Check replica lag
    check_replica_lag "$replica_lag_warning" "$replica_lag_critical" || status=1
    
    # Check for data discrepancies
    check_data_discrepancies "$discrepancy_warning_threshold" || status=1
    
    # Check order integrity (business logic example)
    check_order_integrity || status=1
    
    return $status
}

# Check replica lag across data stores
check_replica_lag() {
    local warning_threshold="$1"
    local critical_threshold="$2"
    
    log_debug "Checking replica lag across data stores"
    
    # Check database replica lag
    local replica_lag_query="database_replica_lag_seconds * 1000"
    local replica_results
    replica_results=$(query_prometheus "$replica_lag_query")
    
    local status=0
    
    if [[ "$replica_results" != "[]" && -n "$replica_results" ]]; then
        echo "$replica_results" | jq -c '.[]' 2>/dev/null | while IFS= read -r result; do
            local database
            local lag_ms
            
            database=$(echo "$result" | jq -r '.metric.database // .metric.instance // "unknown"' 2>/dev/null || echo "unknown")
            lag_ms=$(echo "$result" | jq -r '.value[1]' 2>/dev/null || echo "0")
            
            if [[ -n "$lag_ms" && "$lag_ms" != "0" ]]; then
                lag_ms=$(echo "scale=0; $lag_ms / 1" | bc -l 2>/dev/null || echo "0")
                
                if (( $(echo "$lag_ms >= $critical_threshold" | bc -l 2>/dev/null || echo "0") )); then
                    report_issue "CRITICAL" "DataIntegrity-ReplicaLag" \
                        "Database $database replica lag (${lag_ms}ms) exceeds critical threshold (${critical_threshold}ms)" \
                        "URGENT: Investigate replication issues for database $database" "4"
                    status=2
                elif (( $(echo "$lag_ms >= $warning_threshold" | bc -l 2>/dev/null || echo "0") )); then
                    report_issue "WARNING" "DataIntegrity-ReplicaLag" \
                        "Database $database replica lag (${lag_ms}ms) exceeds warning threshold (${warning_threshold}ms)" \
                        "Monitor replication performance for database $database" "4"
                    [[ $status -eq 0 ]] && status=1
                fi
            fi
        done
    else
        log_debug "No replica lag metrics available"
    fi
    
    return $status
}

# Check for data discrepancies between replicas
check_data_discrepancies() {
    local warning_threshold="$1"
    
    log_debug "Checking for data discrepancies between replicas"
    
    # Query data consistency check results
    local consistency_query="data_consistency_check_failures_total"
    local consistency_results
    consistency_results=$(query_prometheus "$consistency_query")
    
    local status=0
    
    if [[ "$consistency_results" != "[]" && -n "$consistency_results" ]]; then
        echo "$consistency_results" | jq -c '.[]' 2>/dev/null | while IFS= read -r result; do
            local table
            local discrepancies
            
            table=$(echo "$result" | jq -r '.metric.table // "unknown"' 2>/dev/null || echo "unknown")
            discrepancies=$(echo "$result" | jq -r '.value[1]' 2>/dev/null || echo "0")
            
            if [[ -n "$discrepancies" && "$discrepancies" != "0" ]]; then
                discrepancies=$(echo "scale=0; $discrepancies / 1" | bc -l 2>/dev/null || echo "0")
                
                if (( $(echo "$discrepancies >= $warning_threshold" | bc -l 2>/dev/null || echo "0") )); then
                    report_issue "CRITICAL" "DataIntegrity-Discrepancy" \
                        "Data discrepancy detected in table $table ($discrepancies inconsistent records)" \
                        "URGENT: Investigate and resolve data inconsistency in table $table" "4"
                    status=2
                fi
            fi
        done
    else
        log_debug "No data consistency check metrics available"
    fi
    
    return $status
}

# Check order integrity (business logic example)
check_order_integrity() {
    log_debug "Checking order integrity (business logic validation)"
    
    local status=0
    local orphan_orders_warning
    local incomplete_orders_warning
    local order_timeout_minutes
    
    orphan_orders_warning=$(get_layer4_config_int "data_integrity.data_consistency.order_integrity_checks.orphan_orders_warning" "1")
    incomplete_orders_warning=$(get_layer4_config_int "data_integrity.data_consistency.order_integrity_checks.incomplete_orders_warning" "5")
    order_timeout_minutes=$(get_layer4_config_int "data_integrity.data_consistency.order_integrity_checks.order_timeout_minutes" "30")
    
    # Check for orphan orders (orders without customers)
    local orphan_query="orphan_orders_total"
    local orphan_results
    orphan_results=$(query_prometheus "$orphan_query")
    
    if [[ "$orphan_results" != "[]" && -n "$orphan_results" ]]; then
        echo "$orphan_results" | jq -c '.[]' 2>/dev/null | while IFS= read -r result; do
            local orphan_count
            orphan_count=$(echo "$result" | jq -r '.value[1]' 2>/dev/null || echo "0")
            
            if [[ -n "$orphan_count" && "$orphan_count" != "0" ]]; then
                orphan_count=$(echo "scale=0; $orphan_count / 1" | bc -l 2>/dev/null || echo "0")
                
                if (( $(echo "$orphan_count >= $orphan_orders_warning" | bc -l 2>/dev/null || echo "0") )); then
                    report_issue "CRITICAL" "DataIntegrity-OrphanOrders" \
                        "Found $orphan_count orphan orders without associated customers" \
                        "URGENT: Investigate data integrity issues - orders exist without customers" "4"
                    status=2
                fi
            fi
        done
    fi
    
    # Check for incomplete orders (orders stuck in processing)
    local incomplete_query="incomplete_orders_total"
    local incomplete_results
    incomplete_results=$(query_prometheus "$incomplete_query")
    
    if [[ "$incomplete_results" != "[]" && -n "$incomplete_results" ]]; then
        echo "$incomplete_results" | jq -c '.[]' 2>/dev/null | while IFS= read -r result; do
            local incomplete_count
            incomplete_count=$(echo "$result" | jq -r '.value[1]' 2>/dev/null || echo "0")
            
            if [[ -n "$incomplete_count" && "$incomplete_count" != "0" ]]; then
                incomplete_count=$(echo "scale=0; $incomplete_count / 1" | bc -l 2>/dev/null || echo "0")
                
                if (( $(echo "$incomplete_count >= $incomplete_orders_warning" | bc -l 2>/dev/null || echo "0") )); then
                    report_issue "WARNING" "DataIntegrity-IncompleteOrders" \
                        "Found $incomplete_count orders incomplete for more than ${order_timeout_minutes} minutes" \
                        "Investigate order processing pipeline - orders may be stuck" "4"
                    [[ $status -eq 0 ]] && status=1
                fi
            fi
        done
    fi
    
    return $status
}

# Check message processing (acknowledgment vs processing verification)
check_message_processing() {
    if ! is_data_integrity_monitoring_enabled; then
        log_debug "Data integrity monitoring disabled, skipping message processing checks"
        return 0
    fi
    
    log_verbose "Checking message processing integrity"
    
    local status=0
    
    local ack_without_processing_warning
    local ack_without_processing_critical
    local processing_timeout_warning
    local processing_timeout_critical
    local dlq_warning_count
    local dlq_critical_count
    
    ack_without_processing_warning=$(get_layer4_config_int "data_integrity.message_processing.ack_without_processing_warning" "1")
    ack_without_processing_critical=$(get_layer4_config_int "data_integrity.message_processing.ack_without_processing_critical" "10")
    processing_timeout_warning=$(get_layer4_config_int "data_integrity.message_processing.processing_timeout_warning_minutes" "10")
    processing_timeout_critical=$(get_layer4_config_int "data_integrity.message_processing.processing_timeout_critical_minutes" "30")
    dlq_warning_count=$(get_layer4_config_int "data_integrity.message_processing.dlq_message_warning_count" "1")
    dlq_critical_count=$(get_layer4_config_int "data_integrity.message_processing.dlq_message_critical_count" "100")
    
    # Check for acknowledged but unprocessed messages
    check_ack_without_processing "$ack_without_processing_warning" "$ack_without_processing_critical" || status=1
    
    # Check for message processing timeouts
    check_processing_timeouts "$processing_timeout_warning" "$processing_timeout_critical" || status=1
    
    # Check dead letter queue messages
    check_dead_letter_queue "$dlq_warning_count" "$dlq_critical_count" || status=1
    
    return $status
}

# Check for messages acknowledged but not processed
check_ack_without_processing() {
    local warning_threshold="$1"
    local critical_threshold="$2"
    
    log_debug "Checking for acknowledged but unprocessed messages"
    
    # Query metrics for messages acknowledged but not processed
    local ack_unprocessed_query="messages_acknowledged_total - messages_processed_total"
    local ack_unprocessed_results
    ack_unprocessed_results=$(query_prometheus "$ack_unprocessed_query")
    
    local status=0
    
    if [[ "$ack_unprocessed_results" != "[]" && -n "$ack_unprocessed_results" ]]; then
        echo "$ack_unprocessed_results" | jq -c '.[]' 2>/dev/null | while IFS= read -r result; do
            local consumer
            local unprocessed_count
            
            consumer=$(echo "$result" | jq -r '.metric.consumer_group // .metric.service // "unknown"' 2>/dev/null || echo "unknown")
            unprocessed_count=$(echo "$result" | jq -r '.value[1]' 2>/dev/null || echo "0")
            
            if [[ -n "$unprocessed_count" && "$unprocessed_count" != "0" ]]; then
                unprocessed_count=$(echo "scale=0; $unprocessed_count / 1" | bc -l 2>/dev/null || echo "0")
                
                if (( $(echo "$unprocessed_count >= $critical_threshold" | bc -l 2>/dev/null || echo "0") )); then
                    report_issue "CRITICAL" "DataIntegrity-AckWithoutProcessing" \
                        "Consumer $consumer has $unprocessed_count messages acknowledged but not processed" \
                        "URGENT: Messages may be lost - investigate processing pipeline in $consumer" "4"
                    status=2
                elif (( $(echo "$unprocessed_count >= $warning_threshold" | bc -l 2>/dev/null || echo "0") )); then
                    report_issue "WARNING" "DataIntegrity-AckWithoutProcessing" \
                        "Consumer $consumer has $unprocessed_count messages acknowledged but not processed" \
                        "Monitor message processing pipeline in $consumer for potential issues" "4"
                    [[ $status -eq 0 ]] && status=1
                fi
            fi
        done
    else
        log_debug "No acknowledged but unprocessed message metrics available"
    fi
    
    return $status
}

# Check for message processing timeouts
check_processing_timeouts() {
    local warning_minutes="$1"
    local critical_minutes="$2"
    
    log_debug "Checking for message processing timeouts"
    
    # Query metrics for messages stuck in processing
    local timeout_query="messages_processing_duration_seconds > ${warning_minutes}*60"
    local timeout_results
    timeout_results=$(query_prometheus "$timeout_query")
    
    local status=0
    
    if [[ "$timeout_results" != "[]" && -n "$timeout_results" ]]; then
        echo "$timeout_results" | jq -c '.[]' 2>/dev/null | while IFS= read -r result; do
            local consumer
            local processing_time_seconds
            local processing_time_minutes
            
            consumer=$(echo "$result" | jq -r '.metric.consumer_group // .metric.service // "unknown"' 2>/dev/null || echo "unknown")
            processing_time_seconds=$(echo "$result" | jq -r '.value[1]' 2>/dev/null || echo "0")
            processing_time_minutes=$(echo "scale=1; $processing_time_seconds / 60" | bc -l 2>/dev/null || echo "0")
            
            if [[ -n "$processing_time_minutes" && "$processing_time_minutes" != "0" ]]; then
                if (( $(echo "$processing_time_minutes >= $critical_minutes" | bc -l 2>/dev/null || echo "0") )); then
                    report_issue "CRITICAL" "DataIntegrity-ProcessingTimeout" \
                        "Consumer $consumer has messages processing for ${processing_time_minutes} minutes (critical threshold: ${critical_minutes}m)" \
                        "URGENT: Messages stuck in processing - investigate consumer $consumer" "4"
                    status=2
                elif (( $(echo "$processing_time_minutes >= $warning_minutes" | bc -l 2>/dev/null || echo "0") )); then
                    report_issue "WARNING" "DataIntegrity-ProcessingTimeout" \
                        "Consumer $consumer has messages processing for ${processing_time_minutes} minutes (warning threshold: ${warning_minutes}m)" \
                        "Monitor message processing time in consumer $consumer" "4"
                    [[ $status -eq 0 ]] && status=1
                fi
            fi
        done
    else
        log_debug "No message processing timeout metrics available"
    fi
    
    return $status
}

# Check dead letter queue messages
check_dead_letter_queue() {
    local warning_count="$1"
    local critical_count="$2"
    
    log_debug "Checking dead letter queue messages"
    
    # Query metrics for dead letter queue message count
    local dlq_query="dead_letter_queue_messages_total"
    local dlq_results
    dlq_results=$(query_prometheus "$dlq_query")
    
    local status=0
    
    if [[ "$dlq_results" != "[]" && -n "$dlq_results" ]]; then
        echo "$dlq_results" | jq -c '.[]' 2>/dev/null | while IFS= read -r result; do
            local queue
            local message_count
            
            queue=$(echo "$result" | jq -r '.metric.queue // .metric.topic // "unknown"' 2>/dev/null || echo "unknown")
            message_count=$(echo "$result" | jq -r '.value[1]' 2>/dev/null || echo "0")
            
            if [[ -n "$message_count" && "$message_count" != "0" ]]; then
                message_count=$(echo "scale=0; $message_count / 1" | bc -l 2>/dev/null || echo "0")
                
                if (( $(echo "$message_count >= $critical_count" | bc -l 2>/dev/null || echo "0") )); then
                    report_issue "CRITICAL" "DataIntegrity-DeadLetterQueue" \
                        "Dead letter queue $queue has $message_count messages (critical threshold: $critical_count)" \
                        "URGENT: Many messages failed processing - investigate dead letter queue $queue" "4"
                    status=2
                elif (( $(echo "$message_count >= $warning_count" | bc -l 2>/dev/null || echo "0") )); then
                    report_issue "WARNING" "DataIntegrity-DeadLetterQueue" \
                        "Dead letter queue $queue has $message_count messages (warning threshold: $warning_count)" \
                        "Monitor dead letter queue $queue - messages failed to process" "4"
                    [[ $status -eq 0 ]] && status=1
                fi
            fi
        done
    else
        log_debug "No dead letter queue metrics available"
    fi
    
    return $status
}

# Check replication lag (Citus shards, PostgreSQL, MongoDB)
check_replication_lag() {
    if ! is_data_integrity_monitoring_enabled; then
        log_debug "Data integrity monitoring disabled, skipping replication lag checks"
        return 0
    fi
    
    log_verbose "Checking database replication lag"
    
    local status=0
    
    # Check Citus shard replication lag
    check_citus_replication_lag || status=1
    
    # Check PostgreSQL replication lag
    check_postgres_replication_lag || status=1
    
    # Check MongoDB replica set lag
    check_mongodb_replication_lag || status=1
    
    return $status
}

# Check Citus shard replication lag
check_citus_replication_lag() {
    local warning_threshold
    local critical_threshold
    
    warning_threshold=$(get_layer4_config_int "data_integrity.replication_monitoring.citus_lag_warning_ms" "1000")
    critical_threshold=$(get_layer4_config_int "data_integrity.replication_monitoring.citus_lag_critical_ms" "5000")
    
    log_debug "Checking Citus shard replication lag"
    
    # Query Citus replication lag metrics
    local citus_query="citus_shard_replication_lag_seconds * 1000"
    local citus_results
    citus_results=$(query_prometheus "$citus_query")
    
    local status=0
    
    if [[ "$citus_results" != "[]" && -n "$citus_results" ]]; then
        echo "$citus_results" | jq -c '.[]' 2>/dev/null | while IFS= read -r result; do
            local shard
            local lag_ms
            
            shard=$(echo "$result" | jq -r '.metric.shard_id // .metric.instance // "unknown"' 2>/dev/null || echo "unknown")
            lag_ms=$(echo "$result" | jq -r '.value[1]' 2>/dev/null || echo "0")
            
            if [[ -n "$lag_ms" && "$lag_ms" != "0" ]]; then
                lag_ms=$(echo "scale=0; $lag_ms / 1" | bc -l 2>/dev/null || echo "0")
                
                if (( $(echo "$lag_ms >= $critical_threshold" | bc -l 2>/dev/null || echo "0") )); then
                    report_issue "CRITICAL" "DataIntegrity-CitusLag" \
                        "Citus shard $shard replication lag (${lag_ms}ms) exceeds critical threshold (${critical_threshold}ms)" \
                        "URGENT: Investigate Citus shard replication issues for shard $shard" "4"
                    status=2
                elif (( $(echo "$lag_ms >= $warning_threshold" | bc -l 2>/dev/null || echo "0") )); then
                    report_issue "WARNING" "DataIntegrity-CitusLag" \
                        "Citus shard $shard replication lag (${lag_ms}ms) exceeds warning threshold (${warning_threshold}ms)" \
                        "Monitor Citus shard replication performance for shard $shard" "4"
                    [[ $status -eq 0 ]] && status=1
                fi
            fi
        done
    else
        log_debug "No Citus replication lag metrics available"
    fi
    
    return $status
}

# Check PostgreSQL replication lag
check_postgres_replication_lag() {
    local warning_threshold
    local critical_threshold
    
    warning_threshold=$(get_layer4_config_int "data_integrity.replication_monitoring.postgres_lag_warning_mb" "100")
    critical_threshold=$(get_layer4_config_int "data_integrity.replication_monitoring.postgres_lag_critical_mb" "500")
    
    log_debug "Checking PostgreSQL replication lag"
    
    # Query PostgreSQL replication lag metrics
    local postgres_query="postgresql_replication_lag_bytes / (1024*1024)"
    local postgres_results
    postgres_results=$(query_prometheus "$postgres_query")
    
    local status=0
    
    if [[ "$postgres_results" != "[]" && -n "$postgres_results" ]]; then
        echo "$postgres_results" | jq -c '.[]' 2>/dev/null | while IFS= read -r result; do
            local replica
            local lag_mb
            
            replica=$(echo "$result" | jq -r '.metric.replica // .metric.instance // "unknown"' 2>/dev/null || echo "unknown")
            lag_mb=$(echo "$result" | jq -r '.value[1]' 2>/dev/null || echo "0")
            
            if [[ -n "$lag_mb" && "$lag_mb" != "0" ]]; then
                lag_mb=$(echo "scale=1; $lag_mb / 1" | bc -l 2>/dev/null || echo "0")
                
                if (( $(echo "$lag_mb >= $critical_threshold" | bc -l 2>/dev/null || echo "0") )); then
                    report_issue "CRITICAL" "DataIntegrity-PostgresLag" \
                        "PostgreSQL replica $replica lag (${lag_mb}MB) exceeds critical threshold (${critical_threshold}MB)" \
                        "URGENT: Investigate PostgreSQL replication issues for replica $replica" "4"
                    status=2
                elif (( $(echo "$lag_mb >= $warning_threshold" | bc -l 2>/dev/null || echo "0") )); then
                    report_issue "WARNING" "DataIntegrity-PostgresLag" \
                        "PostgreSQL replica $replica lag (${lag_mb}MB) exceeds warning threshold (${warning_threshold}MB)" \
                        "Monitor PostgreSQL replication performance for replica $replica" "4"
                    [[ $status -eq 0 ]] && status=1
                fi
            fi
        done
    else
        log_debug "No PostgreSQL replication lag metrics available"
    fi
    
    return $status
}

# Check MongoDB replica set lag
check_mongodb_replication_lag() {
    local warning_threshold
    local critical_threshold
    
    warning_threshold=$(get_layer4_config_int "data_integrity.replication_monitoring.mongodb_lag_warning_seconds" "10")
    critical_threshold=$(get_layer4_config_int "data_integrity.replication_monitoring.mongodb_lag_critical_seconds" "60")
    
    log_debug "Checking MongoDB replica set lag"
    
    # Query MongoDB replication lag metrics
    local mongodb_query="mongodb_replica_lag_seconds"
    local mongodb_results
    mongodb_results=$(query_prometheus "$mongodb_query")
    
    local status=0
    
    if [[ "$mongodb_results" != "[]" && -n "$mongodb_results" ]]; then
        echo "$mongodb_results" | jq -c '.[]' 2>/dev/null | while IFS= read -r result; do
            local replica
            local lag_seconds
            
            replica=$(echo "$result" | jq -r '.metric.replica // .metric.instance // "unknown"' 2>/dev/null || echo "unknown")
            lag_seconds=$(echo "$result" | jq -r '.value[1]' 2>/dev/null || echo "0")
            
            if [[ -n "$lag_seconds" && "$lag_seconds" != "0" ]]; then
                lag_seconds=$(echo "scale=0; $lag_seconds / 1" | bc -l 2>/dev/null || echo "0")
                
                if (( $(echo "$lag_seconds >= $critical_threshold" | bc -l 2>/dev/null || echo "0") )); then
                    report_issue "CRITICAL" "DataIntegrity-MongoLag" \
                        "MongoDB replica $replica lag (${lag_seconds}s) exceeds critical threshold (${critical_threshold}s)" \
                        "URGENT: Investigate MongoDB replication issues for replica $replica" "4"
                    status=2
                elif (( $(echo "$lag_seconds >= $warning_threshold" | bc -l 2>/dev/null || echo "0") )); then
                    report_issue "WARNING" "DataIntegrity-MongoLag" \
                        "MongoDB replica $replica lag (${lag_seconds}s) exceeds warning threshold (${warning_threshold}s)" \
                        "Monitor MongoDB replication performance for replica $replica" "4"
                    [[ $status -eq 0 ]] && status=1
                fi
            fi
        done
    else
        log_debug "No MongoDB replication lag metrics available"
    fi
    
    return $status
}