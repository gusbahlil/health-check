#!/bin/bash

# Layer 2: Enhanced PV/PVC Monitoring
# Monitors Kubernetes Persistent Volume Claims and storage provisioning

set -euo pipefail

# Source shared utilities and configuration
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
LAYER2_DIR="$(cd "$SCRIPT_DIR/../.." && pwd)"
source "$LAYER2_DIR/../../shared/utils.sh"
source "$LAYER2_DIR/config/config-loader.sh"

check_pvc_utilization() {
    local status=0
    local k8s_kubectl
    
    log_debug "Checking PVC utilization..."
    
    # Get kubectl command
    if ! k8s_kubectl=$(get_k8s_kubectl); then
        log_verbose "kubectl not available, skipping PVC utilization check"
        return 0
    fi
    
    # Get PVC information
    local pvc_info
    if ! pvc_info=$($k8s_kubectl get pvc --all-namespaces -o json 2>/dev/null); then
        log_warning "Failed to retrieve PVC information"
        return 1
    fi
    
    # Parse PVC data
    local pvcs
    if ! pvcs=$(echo "$pvc_info" | jq -r '.items[] | select(.status.phase == "Bound") | "\(.metadata.namespace)/\(.metadata.name):\(.spec.resources.requests.storage):\(.status.capacity.storage // "unknown")"' 2>/dev/null); then
        log_verbose "No bound PVCs found or failed to parse PVC data"
        return 0
    fi
    
    local warning_threshold critical_threshold
    warning_threshold=$(get_layer2_config_int 'storage.kubernetes_storage.pvc_utilization_warning' '65')
    critical_threshold=$(get_layer2_config_int 'storage.kubernetes_storage.pvc_utilization_critical' '80')
    
    local high_util_pvcs critical_util_pvcs
    high_util_pvcs=""
    critical_util_pvcs=""
    
    # Check each PVC
    while IFS= read -r pvc_line; do
        [[ -z "$pvc_line" ]] && continue
        
        local pvc_name pvc_requested pvc_capacity
        pvc_name=$(echo "$pvc_line" | cut -d: -f1)
        pvc_requested=$(echo "$pvc_line" | cut -d: -f2)
        pvc_capacity=$(echo "$pvc_line" | cut -d: -f3)
        
        # Skip if capacity is unknown
        [[ "$pvc_capacity" == "unknown" ]] && continue
        
        # Try to get actual usage if possible (requires metrics-server or similar)
        local actual_usage
        if actual_usage=$($k8s_kubectl top pod --all-namespaces --no-headers 2>/dev/null | grep -v "error" | head -1); then
            # If we can get usage metrics, try to calculate utilization
            # This is a simplified approach - real implementation would need more sophisticated metrics
            local utilization
            utilization=$(calculate_pvc_utilization "$pvc_requested" "$pvc_capacity")
            
            if [[ -n "$utilization" ]]; then
                if [[ $utilization -ge $critical_threshold ]]; then
                    critical_util_pvcs="$critical_util_pvcs $pvc_name:${utilization}%"
                elif [[ $utilization -ge $warning_threshold ]]; then
                    high_util_pvcs="$high_util_pvcs $pvc_name:${utilization}%"
                fi
            fi
        fi
        
        log_verbose "PVC $pvc_name: requested=$pvc_requested, capacity=$pvc_capacity"
        
    done <<< "$pvcs"
    
    # Report issues
    if [[ -n "$critical_util_pvcs" ]]; then
        report_issue "layer2" "CRITICAL" "pvc_utilization" \
            "Critical: PVCs with high utilization (>=$critical_threshold%):$critical_util_pvcs" \
            "Expand PVC capacity or clean up data immediately"
        status=2
    elif [[ -n "$high_util_pvcs" ]]; then
        report_issue "layer2" "WARNING" "pvc_utilization" \
            "Warning: PVCs with high utilization (>=$warning_threshold%):$high_util_pvcs" \
            "Monitor PVC usage and plan for capacity expansion"
        status=1
    fi
    
    return $status
}

calculate_pvc_utilization() {
    local requested="$1"
    local capacity="$2"
    
    # Simple calculation for storage units (simplified implementation)
    # In a real implementation, this would need more sophisticated parsing
    local req_bytes cap_bytes
    
    # Convert to bytes (simplified)
    req_bytes=$(convert_storage_to_bytes "$requested")
    cap_bytes=$(convert_storage_to_bytes "$capacity")
    
    if [[ -n "$req_bytes" && -n "$cap_bytes" && $cap_bytes -gt 0 ]] && command -v bc >/dev/null 2>&1; then
        echo "scale=0; ($req_bytes * 100) / $cap_bytes" | bc
    fi
}

convert_storage_to_bytes() {
    local storage="$1"
    
    case "$storage" in
        *Ti) echo "$storage" | sed 's/Ti//' | awk '{print int($1 * 1099511627776)}' ;;
        *Gi) echo "$storage" | sed 's/Gi//' | awk '{print int($1 * 1073741824)}' ;;
        *Mi) echo "$storage" | sed 's/Mi//' | awk '{print int($1 * 1048576)}' ;;
        *Ki) echo "$storage" | sed 's/Ki//' | awk '{print int($1 * 1024)}' ;;
        *TB) echo "$storage" | sed 's/TB//' | awk '{print int($1 * 1000000000000)}' ;;
        *GB) echo "$storage" | sed 's/GB//' | awk '{print int($1 * 1000000000)}' ;;
        *MB) echo "$storage" | sed 's/MB//' | awk '{print int($1 * 1000000)}' ;;
        *KB) echo "$storage" | sed 's/KB//' | awk '{print int($1 * 1000)}' ;;
        *)   echo "$storage" | grep -o '[0-9]\+' ;;
    esac
}

check_pvc_provisioning() {
    local status=0
    local k8s_kubectl
    
    log_debug "Checking PVC provisioning status..."
    
    # Get kubectl command
    if ! k8s_kubectl=$(get_k8s_kubectl); then
        log_verbose "kubectl not available, skipping PVC provisioning check"
        return 0
    fi
    
    # Get PVCs in pending state
    local pending_pvcs
    if pending_pvcs=$($k8s_kubectl get pvc --all-namespaces -o json 2>/dev/null | jq -r '.items[] | select(.status.phase == "Pending") | "\(.metadata.namespace)/\(.metadata.name):\(.metadata.creationTimestamp)"' 2>/dev/null); then
        
        if [[ -n "$pending_pvcs" ]]; then
            local warning_timeout critical_timeout
            warning_timeout=$(get_layer2_config_int 'storage.kubernetes_storage.pvc_provisioning_warning_s' '300')
            critical_timeout=$(get_layer2_config_int 'storage.kubernetes_storage.pvc_provisioning_critical_s' '600')
            
            local current_time
            current_time=$(date +%s)
            
            local long_pending_pvcs critical_pending_pvcs
            long_pending_pvcs=""
            critical_pending_pvcs=""
            
            # Check each pending PVC
            while IFS= read -r pvc_line; do
                [[ -z "$pvc_line" ]] && continue
                
                local pvc_name creation_timestamp
                pvc_name=$(echo "$pvc_line" | cut -d: -f1)
                creation_timestamp=$(echo "$pvc_line" | cut -d: -f2)
                
                # Convert timestamp to epoch
                local creation_epoch
                if creation_epoch=$(date -d "$creation_timestamp" +%s 2>/dev/null); then
                    local age_seconds=$((current_time - creation_epoch))
                    
                    if [[ $age_seconds -ge $critical_timeout ]]; then
                        critical_pending_pvcs="$critical_pending_pvcs $pvc_name(${age_seconds}s)"
                    elif [[ $age_seconds -ge $warning_timeout ]]; then
                        long_pending_pvcs="$long_pending_pvcs $pvc_name(${age_seconds}s)"
                    fi
                fi
                
            done <<< "$pending_pvcs"
            
            # Report issues
            if [[ -n "$critical_pending_pvcs" ]]; then
                report_issue "layer2" "CRITICAL" "pvc_provisioning" \
                    "Critical: PVCs pending for >$critical_timeout seconds:$critical_pending_pvcs" \
                    "Check StorageClass, CSI driver, and provisioner logs immediately"
                status=2
            elif [[ -n "$long_pending_pvcs" ]]; then
                report_issue "layer2" "WARNING" "pvc_provisioning" \
                    "Warning: PVCs pending for >$warning_timeout seconds:$long_pending_pvcs" \
                    "Check storage provisioning and resolve any blocking issues"
                status=1
            fi
        fi
    else
        log_verbose "Failed to retrieve pending PVC information"
    fi
    
    return $status
}

check_pv_binding() {
    local status=0
    local k8s_kubectl
    
    log_debug "Checking PV binding status..."
    
    # Get kubectl command
    if ! k8s_kubectl=$(get_k8s_kubectl); then
        log_verbose "kubectl not available, skipping PV binding check"
        return 0
    fi
    
    # Get PVs in Available state (not bound)
    local available_pvs
    if available_pvs=$($k8s_kubectl get pv -o json 2>/dev/null | jq -r '.items[] | select(.status.phase == "Available") | "\(.metadata.name):\(.metadata.creationTimestamp)"' 2>/dev/null); then
        
        if [[ -n "$available_pvs" ]]; then
            local warning_timeout critical_timeout
            warning_timeout=$(get_layer2_config_int 'storage.kubernetes_storage.pv_binding_warning_s' '120')
            critical_timeout=$(get_layer2_config_int 'storage.kubernetes_storage.pv_binding_critical_s' '300')
            
            local current_time
            current_time=$(date +%s)
            
            local long_available_pvs critical_available_pvs
            long_available_pvs=""
            critical_available_pvs=""
            
            # Check each available PV
            while IFS= read -r pv_line; do
                [[ -z "$pv_line" ]] && continue
                
                local pv_name creation_timestamp
                pv_name=$(echo "$pv_line" | cut -d: -f1)
                creation_timestamp=$(echo "$pv_line" | cut -d: -f2)
                
                # Convert timestamp to epoch
                local creation_epoch
                if creation_epoch=$(date -d "$creation_timestamp" +%s 2>/dev/null); then
                    local age_seconds=$((current_time - creation_epoch))
                    
                    if [[ $age_seconds -ge $critical_timeout ]]; then
                        critical_available_pvs="$critical_available_pvs $pv_name(${age_seconds}s)"
                    elif [[ $age_seconds -ge $warning_timeout ]]; then
                        long_available_pvs="$long_available_pvs $pv_name(${age_seconds}s)"
                    fi
                fi
                
            done <<< "$available_pvs"
            
            # Report issues
            if [[ -n "$critical_available_pvs" ]]; then
                report_issue "layer2" "CRITICAL" "pv_binding" \
                    "Critical: PVs available but not bound for >$critical_timeout seconds:$critical_available_pvs" \
                    "Check PV/PVC matching criteria and binding issues"
                status=2
            elif [[ -n "$long_available_pvs" ]]; then
                report_issue "layer2" "WARNING" "pv_binding" \
                    "Warning: PVs available but not bound for >$warning_timeout seconds:$long_available_pvs" \
                    "Review PV/PVC binding and ensure proper resource matching"
                status=1
            fi
        fi
    else
        log_verbose "Failed to retrieve available PV information"
    fi
    
    return $status
}

check_storage_performance() {
    local status=0
    local k8s_kubectl
    
    log_debug "Checking storage performance metrics..."
    
    # Get kubectl command
    if ! k8s_kubectl=$(get_k8s_kubectl); then
        log_verbose "kubectl not available, skipping storage performance check"
        return 0
    fi
    
    # Check for storage-related events that might indicate performance issues
    local storage_events
    if storage_events=$($k8s_kubectl get events --all-namespaces --field-selector reason=FailedMount,reason=FailedAttachVolume,reason=VolumeResizeFailed -o json 2>/dev/null); then
        
        local recent_events
        if recent_events=$(echo "$storage_events" | jq -r '.items[] | select(.lastTimestamp > (now - 300 | strftime("%Y-%m-%dT%H:%M:%SZ"))) | "\(.involvedObject.namespace // "default")/\(.involvedObject.name):\(.reason):\(.message)"' 2>/dev/null); then
            
            if [[ -n "$recent_events" ]]; then
                local event_count
                event_count=$(echo "$recent_events" | wc -l)
                
                if [[ $event_count -gt 0 ]]; then
                    local sample_events
                    sample_events=$(echo "$recent_events" | head -3 | tr '\n' '; ')
                    
                    if [[ $event_count -ge 5 ]]; then
                        report_issue "layer2" "CRITICAL" "storage_performance" \
                            "Critical: $event_count storage performance issues in last 5 minutes: $sample_events" \
                            "Investigate storage infrastructure and resolve issues immediately"
                        status=2
                    else
                        report_issue "layer2" "WARNING" "storage_performance" \
                            "Warning: $event_count storage performance issues in last 5 minutes: $sample_events" \
                            "Monitor storage performance and investigate if issues persist"
                        status=1
                    fi
                fi
            fi
        fi
    else
        log_verbose "Failed to retrieve storage events"
    fi
    
    return $status
}

check_volume_attachment() {
    local status=0
    local k8s_kubectl
    
    log_debug "Checking volume attachment status..."
    
    # Get kubectl command
    if ! k8s_kubectl=$(get_k8s_kubectl); then
        log_verbose "kubectl not available, skipping volume attachment check"
        return 0
    fi
    
    # Check for VolumeAttachment resources if available
    if $k8s_kubectl api-resources | grep -q volumeattachments; then
        local volume_attachments
        if volume_attachments=$($k8s_kubectl get volumeattachments -o json 2>/dev/null); then
            
            # Check for failed attachments
            local failed_attachments
            if failed_attachments=$(echo "$volume_attachments" | jq -r '.items[] | select(.status.attached == false) | "\(.metadata.name):\(.metadata.creationTimestamp)"' 2>/dev/null); then
                
                if [[ -n "$failed_attachments" ]]; then
                    local warning_timeout critical_timeout
                    warning_timeout=$(get_layer2_config_int 'storage.kubernetes_storage.volume_attach_timeout_warning_s' '60')
                    critical_timeout=$(get_layer2_config_int 'storage.kubernetes_storage.volume_attach_timeout_critical_s' '300')
                    
                    local current_time
                    current_time=$(date +%s)
                    
                    local stuck_attachments critical_attachments
                    stuck_attachments=""
                    critical_attachments=""
                    
                    # Check each failed attachment
                    while IFS= read -r attachment_line; do
                        [[ -z "$attachment_line" ]] && continue
                        
                        local attachment_name creation_timestamp
                        attachment_name=$(echo "$attachment_line" | cut -d: -f1)
                        creation_timestamp=$(echo "$attachment_line" | cut -d: -f2)
                        
                        # Convert timestamp to epoch
                        local creation_epoch
                        if creation_epoch=$(date -d "$creation_timestamp" +%s 2>/dev/null); then
                            local age_seconds=$((current_time - creation_epoch))
                            
                            if [[ $age_seconds -ge $critical_timeout ]]; then
                                critical_attachments="$critical_attachments $attachment_name(${age_seconds}s)"
                            elif [[ $age_seconds -ge $warning_timeout ]]; then
                                stuck_attachments="$stuck_attachments $attachment_name(${age_seconds}s)"
                            fi
                        fi
                        
                    done <<< "$failed_attachments"
                    
                    # Report issues
                    if [[ -n "$critical_attachments" ]]; then
                        report_issue "layer2" "CRITICAL" "volume_attachment" \
                            "Critical: Volume attachments failing for >$critical_timeout seconds:$critical_attachments" \
                            "Check node kubelet logs and storage driver status"
                        status=2
                    elif [[ -n "$stuck_attachments" ]]; then
                        report_issue "layer2" "WARNING" "volume_attachment" \
                            "Warning: Volume attachments failing for >$warning_timeout seconds:$stuck_attachments" \
                            "Monitor volume attachment and check driver health"
                        status=1
                    fi
                fi
            fi
        fi
    else
        log_verbose "VolumeAttachment resources not available in this cluster"
    fi
    
    return $status
}

monitor_pvc_storage() {
    local overall_status=0
    
    log_debug "Starting enhanced PV/PVC storage monitoring..."
    
    # Run all PVC/PV checks
    check_pvc_utilization || overall_status=1
    check_pvc_provisioning || overall_status=1
    check_pv_binding || overall_status=1
    check_storage_performance || overall_status=1
    check_volume_attachment || overall_status=1
    
    log_debug "Enhanced PV/PVC storage monitoring completed with status: $overall_status"
    return $overall_status
}

# Main execution (when run directly)
if [[ "${BASH_SOURCE[0]}" == "${0}" ]]; then
    # Load Layer 2 configuration
    load_layer2_config || exit 1
    
    # Run PVC/PV monitoring
    monitor_pvc_storage
    exit $?
fi