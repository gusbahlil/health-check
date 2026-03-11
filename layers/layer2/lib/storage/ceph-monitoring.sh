#!/bin/bash

# Layer 2: Ceph Cluster Monitoring
# Monitors Ceph distributed storage health, OSD status, and pool utilization

set -euo pipefail

# Source shared utilities and configuration
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
LAYER2_DIR="$(cd "$SCRIPT_DIR/../.." && pwd)"
source "$LAYER2_DIR/../../shared/utils.sh"
source "$LAYER2_DIR/config/config-loader.sh"

# Check if Ceph cluster is actually configured and accessible
check_ceph_cluster_available() {
    local config_file="/etc/ceph/ceph.conf"
    
    # First check for traditional Ceph config file
    if [[ -f "$config_file" ]]; then
        log_debug "Traditional Ceph config file found at $config_file"
        # Test basic ceph connectivity with a quick timeout
        local test_output
        if ! test_output=$(timeout 5 ceph status 2>&1); then
            log_debug "Traditional Ceph cluster connection test failed: $test_output"
            return 1
        fi
        return 0
    fi
    
    # Check for Rook-managed Ceph cluster
    local k8s_kubectl
    k8s_kubectl=$(get_k8s_kubectl)
    
    if [[ -n "$k8s_kubectl" ]]; then
        log_debug "Checking for Rook-managed Ceph cluster..."
        
        # Check if rook-ceph namespace exists and has running pods
        if $k8s_kubectl get namespace rook-ceph &>/dev/null; then
            log_debug "Found rook-ceph namespace"
            
            # Check if rook-ceph-tools pod is available and ready
            if $k8s_kubectl get pod -n rook-ceph -l app=rook-ceph-tools --field-selector=status.phase=Running &>/dev/null; then
                log_debug "Found running rook-ceph-tools pod"
                
                # Test connectivity through rook-ceph-tools
                local rook_test_output
                if rook_test_output=$($k8s_kubectl exec -n rook-ceph deployment/rook-ceph-tools -- timeout 5 ceph status 2>&1); then
                    log_debug "Rook-Ceph cluster connection test successful"
                    return 0
                else
                    log_debug "Rook-Ceph cluster connection test failed: $rook_test_output"
                    return 1
                fi
            else
                log_debug "rook-ceph-tools pod not found or not running"
            fi
        else
            log_debug "rook-ceph namespace not found"
        fi
    fi
    
    log_debug "No Ceph cluster configuration found (neither traditional nor Rook-managed)"
    return 1
}

# Execute ceph commands through appropriate method (traditional or Rook)
exec_ceph_command() {
    local cmd="$1"
    local config_file="/etc/ceph/ceph.conf"
    
    # Use traditional ceph command if config exists
    if [[ -f "$config_file" ]]; then
        eval "$cmd"
        return $?
    fi
    
    # Use Rook-managed cluster through tools pod
    local k8s_kubectl
    k8s_kubectl=$(get_k8s_kubectl)
    
    if [[ -n "$k8s_kubectl" ]] && $k8s_kubectl get namespace rook-ceph &>/dev/null; then
        if $k8s_kubectl get pod -n rook-ceph -l app=rook-ceph-tools --field-selector=status.phase=Running &>/dev/null; then
            $k8s_kubectl exec -n rook-ceph deployment/rook-ceph-tools -- $cmd
            return $?
        fi
    fi
    
    return 1
}

check_ceph_health() {
    local status=0
    
    log_debug "Checking Ceph cluster health..."
    
    # Check if Ceph command is available (for traditional setups)
    if ! check_command "ceph"; then
        log_verbose "Ceph command not available, skipping cluster health check"
        return 0
    fi
    
    # Check if Ceph cluster is actually configured and accessible
    if ! check_ceph_cluster_available; then
        log_verbose "Ceph cluster not configured or accessible, skipping health check"
        return 0
    fi
    
    # Check if Ceph monitoring is enabled
    if [[ "$(get_layer2_config_bool 'storage.ceph.health_check_enabled' 'true')" != "true" ]]; then
        log_verbose "Ceph health monitoring disabled in configuration"
        return 0
    fi
    
    # Get cluster health status
    local health_status
    if ! health_status=$(exec_ceph_command "ceph health" 2>/dev/null | head -1 | cut -d' ' -f1); then
        log_warning "Failed to retrieve Ceph cluster health status"
        return 1
    fi
    
    log_verbose "Ceph cluster health status: $health_status"
    
    # Check health status against thresholds
    local warning_status critical_status
    warning_status=$(get_layer2_config 'storage.ceph.health_status_warning' 'HEALTH_WARN')
    critical_status=$(get_layer2_config 'storage.ceph.health_status_critical' 'HEALTH_ERR')
    
    case "$health_status" in
        "HEALTH_OK")
            log_verbose "Ceph cluster is healthy"
            ;;
        "$critical_status")
            report_issue "layer2" "CRITICAL" "ceph_health" \
                "Ceph cluster status is CRITICAL: $health_status" \
                "Check Ceph cluster logs and resolve critical issues immediately"
            status=2
            ;;
        "$warning_status"|*)
            # Get detailed health information
            local health_detail
            health_detail=$(exec_ceph_command "ceph health detail" 2>/dev/null | head -5 | tr '\n' '; ' || echo "Unable to get health details")
            
            report_issue "layer2" "WARNING" "ceph_health" \
                "Ceph cluster status is WARNING: $health_status - $health_detail" \
                "Review Ceph cluster health details and address any warnings"
            status=1
            ;;
    esac
    
    return $status
}

check_ceph_osd_status() {
    local status=0
    
    log_debug "Checking Ceph OSD status..."
    
    if ! check_command "ceph"; then
        log_verbose "Ceph command not available, skipping OSD check"
        return 0
    fi
    
    # Check if Ceph cluster is actually configured and accessible
    if ! check_ceph_cluster_available; then
        log_verbose "Ceph cluster not configured or accessible, skipping OSD check"
        return 0
    fi
    
    # Get OSD tree information
    local osd_tree
    if ! osd_tree=$(exec_ceph_command "ceph osd tree" 2>/dev/null); then
        log_warning "Failed to retrieve Ceph OSD tree"
        return 1
    fi
    
    # Count total and down OSDs - look for lines with "osd." pattern
    local total_osds down_osds
    total_osds=$(echo "$osd_tree" | grep -c "osd\.")
    down_osds=$(echo "$osd_tree" | grep "osd\." | grep -c "down")
    
    # Ensure we have valid numbers
    [[ -z "$total_osds" || "$total_osds" == "" ]] && total_osds=0
    [[ -z "$down_osds" || "$down_osds" == "" ]] && down_osds=0
    
    log_verbose "Ceph OSDs: $total_osds total, $down_osds down"
    
    # Check against thresholds
    local down_warning down_critical
    down_warning=$(get_layer2_config_int 'storage.ceph.osd_down_warning_count' '1')
    down_critical=$(get_layer2_config_int 'storage.ceph.osd_down_critical_count' '2')
    
    if [[ $down_osds -ge $down_critical ]]; then
        report_issue "layer2" "CRITICAL" "ceph_osd_down" \
            "Critical: $down_osds OSDs are down (threshold: $down_critical)" \
            "Investigate and bring down OSDs back online immediately"
        status=2
    elif [[ $down_osds -ge $down_warning ]]; then
        report_issue "layer2" "WARNING" "ceph_osd_down" \
            "Warning: $down_osds OSDs are down (threshold: $down_warning)" \
            "Check OSD status and bring down OSDs back online"
        status=1
    fi
    
    return $status
}

check_ceph_osd_utilization() {
    local status=0
    
    log_debug "Checking Ceph OSD utilization..."
    
    if ! check_command "ceph"; then
        log_verbose "Ceph command not available, skipping OSD utilization check"
        return 0
    fi
    
    # Check if Ceph cluster is actually configured and accessible
    if ! check_ceph_cluster_available; then
        log_verbose "Ceph cluster not configured or accessible, skipping OSD utilization check"
        return 0
    fi
    
    # Get OSD utilization information
    local osd_df
    if ! osd_df=$(exec_ceph_command "ceph osd df" 2>/dev/null); then
        log_warning "Failed to retrieve Ceph OSD utilization"
        return 1
    fi
    
    # Parse utilization data and check against thresholds
    local warning_threshold critical_threshold
    warning_threshold=$(get_layer2_config_int 'storage.ceph.osd_utilization_warning' '75')
    critical_threshold=$(get_layer2_config_int 'storage.ceph.osd_utilization_critical' '85')
    
    local high_util_osds critical_util_osds
    high_util_osds=$(echo "$osd_df" | awk -v warn="$warning_threshold" 'NR>1 && $7 ~ /%/ {
        gsub(/%/, "", $7); 
        if ($7 >= warn) print $1 ":" $7 "%"
    }' | head -10)
    
    critical_util_osds=$(echo "$osd_df" | awk -v crit="$critical_threshold" 'NR>1 && $7 ~ /%/ {
        gsub(/%/, "", $7); 
        if ($7 >= crit) print $1 ":" $7 "%"
    }' | head -5)
    
    if [[ -n "$critical_util_osds" ]]; then
        report_issue "layer2" "CRITICAL" "ceph_osd_utilization" \
            "Critical: OSDs with high utilization (>=$critical_threshold%): $(echo "$critical_util_osds" | tr '\n' ' ')" \
            "Free up space on high-utilization OSDs or add more storage capacity"
        status=2
    elif [[ -n "$high_util_osds" ]]; then
        report_issue "layer2" "WARNING" "ceph_osd_utilization" \
            "Warning: OSDs with high utilization (>=$warning_threshold%): $(echo "$high_util_osds" | tr '\n' ' ')" \
            "Monitor OSD utilization and plan for additional storage capacity"
        status=1
    fi
    
    log_verbose "Ceph OSD utilization check completed"
    return $status
}

check_ceph_pool_utilization() {
    local status=0
    
    log_debug "Checking Ceph pool utilization..."
    
    if ! check_command "ceph"; then
        log_verbose "Ceph command not available, skipping pool utilization check"
        return 0
    fi
    
    # Check if Ceph cluster is actually configured and accessible
    if ! check_ceph_cluster_available; then
        log_verbose "Ceph cluster not configured or accessible, skipping pool utilization check"
        return 0
    fi
    
    # Get pool utilization information
    local pool_df
    if ! pool_df=$(exec_ceph_command "ceph df" 2>/dev/null); then
        log_warning "Failed to retrieve Ceph pool utilization"
        return 1
    fi
    
    # Parse pool data and check against thresholds
    local warning_threshold critical_threshold
    warning_threshold=$(get_layer2_config_int 'storage.ceph.pool_utilization_warning' '70')
    critical_threshold=$(get_layer2_config_int 'storage.ceph.pool_utilization_critical' '85')
    
    local high_util_pools critical_util_pools
    high_util_pools=$(echo "$pool_df" | awk -v warn="$warning_threshold" '
        /POOLS:/ {in_pools=1; next}
        in_pools && NF >= 7 {
            used = $3; avail = $4; total = used + avail;
            if (total > 0) {
                util = (used / total) * 100;
                if (util >= warn) print $1 ":" int(util) "%"
            }
        }' | head -10)
    
    critical_util_pools=$(echo "$pool_df" | awk -v crit="$critical_threshold" '
        /POOLS:/ {in_pools=1; next}
        in_pools && NF >= 7 {
            used = $3; avail = $4; total = used + avail;
            if (total > 0) {
                util = (used / total) * 100;
                if (util >= crit) print $1 ":" int(util) "%"
            }
        }' | head -5)
    
    if [[ -n "$critical_util_pools" ]]; then
        report_issue "layer2" "CRITICAL" "ceph_pool_utilization" \
            "Critical: Pools with high utilization (>=$critical_threshold%): $(echo "$critical_util_pools" | tr '\n' ' ')" \
            "Free up space in high-utilization pools or increase pool quotas"
        status=2
    elif [[ -n "$high_util_pools" ]]; then
        report_issue "layer2" "WARNING" "ceph_pool_utilization" \
            "Warning: Pools with high utilization (>=$warning_threshold%): $(echo "$high_util_pools" | tr '\n' ' ')" \
            "Monitor pool utilization and plan for capacity expansion"
        status=1
    fi
    
    log_verbose "Ceph pool utilization check completed"
    return $status
}

check_ceph_cluster_utilization() {
    local status=0
    
    log_debug "Checking Ceph cluster overall utilization..."
    
    if ! check_command "ceph"; then
        log_verbose "Ceph command not available, skipping cluster utilization check"
        return 0
    fi
    
    # Check if Ceph cluster is actually configured and accessible
    if ! check_ceph_cluster_available; then
        log_verbose "Ceph cluster not configured or accessible, skipping cluster utilization check"
        return 0
    fi
    
    # Get cluster utilization
    local cluster_df
    if ! cluster_df=$(exec_ceph_command "ceph df" 2>/dev/null); then
        log_warning "Failed to retrieve Ceph cluster utilization"
        return 1
    fi
    
    # Parse cluster utilization
    local total_used total_avail cluster_util
    if total_used=$(echo "$cluster_df" | awk '/RAW STORAGE:/ {getline; print $2}' | sed 's/[A-Za-z]//g') && \
       total_avail=$(echo "$cluster_df" | awk '/RAW STORAGE:/ {getline; print $3}' | sed 's/[A-Za-z]//g'); then
        
        if command -v bc >/dev/null 2>&1 && [[ -n "$total_used" && -n "$total_avail" ]]; then
            local total_capacity
            total_capacity=$(echo "$total_used + $total_avail" | bc -l)
            cluster_util=$(echo "scale=1; ($total_used / $total_capacity) * 100" | bc -l | cut -d. -f1)
            
            log_verbose "Ceph cluster utilization: ${cluster_util}%"
            
            # Check against thresholds
            local warning_threshold critical_threshold
            warning_threshold=$(get_layer2_config_int 'storage.ceph.cluster_utilization_warning' '65')
            critical_threshold=$(get_layer2_config_int 'storage.ceph.cluster_utilization_critical' '80')
            
            if [[ ${cluster_util} -ge $critical_threshold ]]; then
                report_issue "layer2" "CRITICAL" "ceph_cluster_utilization" \
                    "Critical: Ceph cluster utilization is ${cluster_util}% (threshold: $critical_threshold%)" \
                    "Urgent: Add more storage capacity or clean up unused data"
                status=2
            elif [[ ${cluster_util} -ge $warning_threshold ]]; then
                report_issue "layer2" "WARNING" "ceph_cluster_utilization" \
                    "Warning: Ceph cluster utilization is ${cluster_util}% (threshold: $warning_threshold%)" \
                    "Plan to add more storage capacity or clean up data"
                status=1
            fi
        else
            log_verbose "Unable to calculate cluster utilization (bc not available or invalid data)"
        fi
    else
        log_verbose "Unable to parse cluster utilization data"
    fi
    
    return $status
}

check_ceph_placement_groups() {
    local status=0
    
    log_debug "Checking Ceph placement group status..."
    
    if ! check_command "ceph"; then
        log_verbose "Ceph command not available, skipping PG check"
        return 0
    fi
    
    # Check if Ceph cluster is actually configured and accessible
    if ! check_ceph_cluster_available; then
        log_verbose "Ceph cluster not configured or accessible, skipping PG check"
        return 0
    fi
    
    # Get PG status
    local pg_stat
    if ! pg_stat=$(exec_ceph_command "ceph pg stat" 2>/dev/null); then
        log_warning "Failed to retrieve Ceph PG status"
        return 1
    fi
    
    # Parse PG statistics
    local total_pgs inactive_pgs degraded_pgs
    total_pgs=$(echo "$pg_stat" | grep -o '[0-9]\+ pgs' | cut -d' ' -f1 || echo "0")
    inactive_pgs=$(echo "$pg_stat" | grep -o '[0-9]\+ inactive' | cut -d' ' -f1 || echo "0")
    degraded_pgs=$(echo "$pg_stat" | grep -o '[0-9]\+ degraded' | cut -d' ' -f1 || echo "0")
    
    log_verbose "Ceph PGs: $total_pgs total, $inactive_pgs inactive, $degraded_pgs degraded"
    
    if [[ $total_pgs -gt 0 ]]; then
        # Calculate percentages
        local inactive_ratio degraded_ratio
        if command -v bc >/dev/null 2>&1; then
            inactive_ratio=$(echo "scale=2; ($inactive_pgs / $total_pgs) * 100" | bc -l | cut -d. -f1)
            degraded_ratio=$(echo "scale=2; ($degraded_pgs / $total_pgs) * 100" | bc -l | cut -d. -f1)
            
            # Check against thresholds
            local inactive_warn inactive_crit degraded_warn degraded_crit
            inactive_warn=$(get_layer2_config_int 'storage.ceph.pg_inactive_warning_ratio' '5')
            inactive_crit=$(get_layer2_config_int 'storage.ceph.pg_inactive_critical_ratio' '10')
            degraded_warn=$(get_layer2_config_int 'storage.ceph.pg_degraded_warning_ratio' '2')
            degraded_crit=$(get_layer2_config_int 'storage.ceph.pg_degraded_critical_ratio' '5')
            
            if [[ ${inactive_ratio} -ge $inactive_crit || ${degraded_ratio} -ge $degraded_crit ]]; then
                report_issue "layer2" "CRITICAL" "ceph_pg_status" \
                    "Critical: ${inactive_ratio}% PGs inactive, ${degraded_ratio}% degraded" \
                    "Investigate and resolve PG issues immediately"
                status=2
            elif [[ ${inactive_ratio} -ge $inactive_warn || ${degraded_ratio} -ge $degraded_warn ]]; then
                report_issue "layer2" "WARNING" "ceph_pg_status" \
                    "Warning: ${inactive_ratio}% PGs inactive, ${degraded_ratio}% degraded" \
                    "Monitor PG status and investigate if issues persist"
                status=1
            fi
        fi
    fi
    
    return $status
}

monitor_ceph_storage() {
    local overall_status=0
    
    log_debug "Starting Ceph storage monitoring..."
    
    # Run all Ceph checks
    check_ceph_health || overall_status=1
    check_ceph_osd_status || overall_status=1
    check_ceph_osd_utilization || overall_status=1
    check_ceph_pool_utilization || overall_status=1
    check_ceph_cluster_utilization || overall_status=1
    check_ceph_placement_groups || overall_status=1
    
    log_debug "Ceph storage monitoring completed with status: $overall_status"
    return $overall_status
}

# Main execution (when run directly)
if [[ "${BASH_SOURCE[0]}" == "${0}" ]]; then
    # Load Layer 2 configuration
    load_layer2_config || exit 1
    
    # Run Ceph monitoring
    monitor_ceph_storage
    exit $?
fi