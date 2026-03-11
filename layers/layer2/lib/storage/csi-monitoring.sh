#!/bin/bash

# Layer 2: CSI Driver Monitoring
# Monitors Container Storage Interface (CSI) driver health and operations

set -euo pipefail

# Source shared utilities and configuration
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
LAYER2_DIR="$(cd "$SCRIPT_DIR/../.." && pwd)"
source "$LAYER2_DIR/../../shared/utils.sh"
source "$LAYER2_DIR/config/config-loader.sh"

check_csi_driver_health() {
    local status=0
    local k8s_kubectl
    
    log_debug "Checking CSI driver health..."
    
    # Check if CSI monitoring is enabled
    if [[ "$(get_layer2_config_bool 'storage.csi.driver_health_check_enabled' 'true')" != "true" ]]; then
        log_verbose "CSI driver monitoring disabled in configuration"
        return 0
    fi
    
    # Get kubectl command
    if ! k8s_kubectl=$(get_k8s_kubectl); then
        log_verbose "kubectl not available, skipping CSI driver health check"
        return 0
    fi
    
    # Check if CSIDriver resources are available
    if ! $k8s_kubectl api-resources | grep -q csidrivers; then
        log_verbose "CSI resources not available in this cluster"
        return 0
    fi
    
    # Get CSI driver information
    local csi_drivers
    if ! csi_drivers=$($k8s_kubectl get csidrivers -o json 2>/dev/null); then
        log_verbose "Failed to retrieve CSI driver information"
        return 1
    fi
    
    # Parse driver list
    local driver_names
    if driver_names=$(echo "$csi_drivers" | jq -r '.items[].metadata.name' 2>/dev/null); then
        if [[ -n "$driver_names" ]]; then
            log_verbose "Found CSI drivers: $(echo "$driver_names" | tr '\n' ' ')"
            
            # Check CSI driver pods for each driver
            while IFS= read -r driver_name; do
                [[ -z "$driver_name" ]] && continue
                check_csi_driver_pods "$driver_name" || status=1
            done <<< "$driver_names"
        else
            log_verbose "No CSI drivers found in cluster"
        fi
    else
        log_verbose "Failed to parse CSI driver information"
    fi
    
    return $status
}

check_csi_driver_pods() {
    local driver_name="$1"
    local status=0
    local k8s_kubectl
    
    log_debug "Checking CSI driver pods for: $driver_name"
    
    k8s_kubectl=$(get_k8s_kubectl)
    
    # Create specific mapping for known CSI drivers to their pod patterns
    local driver_patterns=()
    
    case "$driver_name" in
        "driver.longhorn.io")
            driver_patterns=(
                "longhorn-csi-plugin"
                "csi-attacher.*longhorn"
                "csi-provisioner.*longhorn"
                "csi-resizer.*longhorn"
                "csi-snapshotter.*longhorn"
            )
            ;;
        "rook-ceph.cephfs.csi.ceph.com")
            driver_patterns=(
                "csi-cephfsplugin"
                "csi-cephfsplugin-provisioner"
            )
            ;;
        "rook-ceph.rbd.csi.ceph.com")
            driver_patterns=(
                "csi-rbdplugin"
                "csi-rbdplugin-provisioner"
            )
            ;;
        *)
            # Generic fallback patterns for unknown drivers
            local clean_driver_name
            clean_driver_name=$(echo "$driver_name" | sed 's/[^a-zA-Z0-9]//g' | tr '[:upper:]' '[:lower:]')
            driver_patterns=(
                "csi.*$clean_driver_name"
                "$clean_driver_name.*csi"
                "${clean_driver_name}-controller"
                "${clean_driver_name}-node"
                "csi.*$(echo "$driver_name" | cut -d. -f1)"
            )
            ;;
    esac
    
    local found_pods=false
    local all_driver_pods=""
    
    # Search for pods using all patterns
    for pattern in "${driver_patterns[@]}"; do
        local driver_pods
        if driver_pods=$($k8s_kubectl get pods --all-namespaces -o json 2>/dev/null | jq -r --arg pattern "$pattern" '.items[] | select(.metadata.name | test($pattern; "i")) | "\(.metadata.namespace)/\(.metadata.name):\(.status.phase):\(.status.containerStatuses[]?.restartCount // 0)"' 2>/dev/null); then
            
            if [[ -n "$driver_pods" ]]; then
                found_pods=true
                all_driver_pods="$all_driver_pods$driver_pods"$'\n'
            fi
        fi
    done
    
    if [[ "$found_pods" == "true" && -n "$all_driver_pods" ]]; then
        # Remove duplicates and process pods
        all_driver_pods=$(echo "$all_driver_pods" | grep -v '^$' | sort -u)
        
        local restart_warning restart_critical
        restart_warning=$(get_layer2_config_int 'storage.csi.driver_pod_restart_warning' '3')
        restart_critical=$(get_layer2_config_int 'storage.csi.driver_pod_restart_critical' '10')
        
        local unhealthy_pods high_restart_pods
        unhealthy_pods=""
        high_restart_pods=""
        
        # Check each pod
        while IFS= read -r pod_line; do
            [[ -z "$pod_line" ]] && continue
            
            local pod_name pod_phase restart_count
            pod_name=$(echo "$pod_line" | cut -d: -f1)
            pod_phase=$(echo "$pod_line" | cut -d: -f2)
            restart_count=$(echo "$pod_line" | cut -d: -f3)
            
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
            
        done <<< "$all_driver_pods"
        
        # Count total pods found
        local pod_count
        pod_count=$(echo "$all_driver_pods" | wc -l)
        log_verbose "Found $pod_count CSI driver pods for $driver_name"
        
        # Report issues
        if [[ -n "$unhealthy_pods" ]]; then
            report_issue "layer2" "CRITICAL" "csi_driver_health" \
                "Critical: CSI driver $driver_name has unhealthy pods:$unhealthy_pods" \
                "Check CSI driver pod logs and restart unhealthy pods"
            status=2
        fi
        
        if [[ -n "$high_restart_pods" ]]; then
            local severity="WARNING"
            # Check if any pod has very high restart count (>= critical threshold)
            if echo "$high_restart_pods" | grep -qE '\([0-9]{2,}\)'; then
                severity="CRITICAL"
                status=2
            else
                status=1
            fi
            
            report_issue "layer2" "$severity" "csi_driver_restarts" \
                "$severity: CSI driver $driver_name pods with high restart counts:$high_restart_pods" \
                "Investigate CSI driver stability and check logs for errors"
        fi
    else
        log_verbose "No CSI driver pods found for $driver_name"
    fi
    
    return $status
}

check_csi_volume_operations() {
    local status=0
    local k8s_kubectl
    
    log_debug "Checking CSI volume operation performance..."
    
    # Get kubectl command
    if ! k8s_kubectl=$(get_k8s_kubectl); then
        log_verbose "kubectl not available, skipping CSI volume operations check"
        return 0
    fi
    
    # Check for CSI-related events indicating operation timeouts or failures
    local csi_events
    if csi_events=$($k8s_kubectl get events --all-namespaces --field-selector reason=FailedMount,reason=FailedAttachVolume,reason=VolumeResizeFailed,reason=ProvisioningFailed -o json 2>/dev/null); then
        
        # Look for recent CSI-related events (last 10 minutes)
        local recent_csi_events
        if recent_csi_events=$(echo "$csi_events" | jq -r --arg cutoff "$(date -d '10 minutes ago' -u +%Y-%m-%dT%H:%M:%SZ)" '.items[] | select(.lastTimestamp > $cutoff and (.message | test("csi|CSI"; "i"))) | "\(.involvedObject.namespace // "default")/\(.involvedObject.name):\(.reason):\(.message)"' 2>/dev/null); then
            
            if [[ -n "$recent_csi_events" ]]; then
                local event_count
                event_count=$(echo "$recent_csi_events" | wc -l)
                
                # Check against thresholds
                local error_rate_warning error_rate_critical
                error_rate_warning=$(get_layer2_config_float 'storage.csi.operation_error_rate_warning' '2.0')
                error_rate_critical=$(get_layer2_config_float 'storage.csi.operation_error_rate_critical' '10.0')
                
                # Get total operations for rate calculation (simplified approach)
                local total_operations
                total_operations=$($k8s_kubectl get pods --all-namespaces --no-headers | wc -l 2>/dev/null || echo "100")
                
                if command -v bc >/dev/null 2>&1 && [[ $total_operations -gt 0 ]]; then
                    local error_rate
                    error_rate=$(echo "scale=1; ($event_count * 100) / $total_operations" | bc -l)
                    
                    local sample_events
                    sample_events=$(echo "$recent_csi_events" | head -3 | cut -d: -f3 | tr '\n' '; ')
                    
                    if (( $(echo "$error_rate >= $error_rate_critical" | bc -l) )); then
                        report_issue "layer2" "CRITICAL" "csi_operation_errors" \
                            "Critical: CSI operation error rate is ${error_rate}% (threshold: ${error_rate_critical}%): $sample_events" \
                            "Investigate CSI driver issues and resolve volume operation failures"
                        status=2
                    elif (( $(echo "$error_rate >= $error_rate_warning" | bc -l) )); then
                        report_issue "layer2" "WARNING" "csi_operation_errors" \
                            "Warning: CSI operation error rate is ${error_rate}% (threshold: ${error_rate_warning}%): $sample_events" \
                            "Monitor CSI operations and investigate if errors persist"
                        status=1
                    fi
                fi
            fi
        fi
    else
        log_verbose "Failed to retrieve CSI operation events"
    fi
    
    return $status
}

check_csi_volume_timeouts() {
    local status=0
    local k8s_kubectl
    
    log_debug "Checking CSI volume operation timeouts..."
    
    # Get kubectl command
    if ! k8s_kubectl=$(get_k8s_kubectl); then
        log_verbose "kubectl not available, skipping CSI timeout check"
        return 0
    fi
    
    # Check for long-running volume operations (stuck operations)
    local current_time
    current_time=$(date +%s)
    
    # Check VolumeAttachment resources for stuck operations
    if $k8s_kubectl api-resources | grep -q volumeattachments; then
        local volume_attachments
        if volume_attachments=$($k8s_kubectl get volumeattachments -o json 2>/dev/null); then
            
            local stuck_attachments
            if stuck_attachments=$(echo "$volume_attachments" | jq -r --arg current "$current_time" '.items[] | select(.status.attached == false) | select((now - (.metadata.creationTimestamp | fromdateiso8601)) > 300) | "\(.metadata.name):\(.metadata.creationTimestamp)"' 2>/dev/null); then
                
                if [[ -n "$stuck_attachments" ]]; then
                    local attach_warning attach_critical
                    attach_warning=$(get_layer2_config_int 'storage.csi.attach_volume_timeout_warning_s' '60')
                    attach_critical=$(get_layer2_config_int 'storage.csi.attach_volume_timeout_critical_s' '180')
                    
                    local warning_attachments critical_attachments
                    warning_attachments=""
                    critical_attachments=""
                    
                    # Check each stuck attachment
                    while IFS= read -r attachment_line; do
                        [[ -z "$attachment_line" ]] && continue
                        
                        local attachment_name creation_timestamp
                        attachment_name=$(echo "$attachment_line" | cut -d: -f1)
                        creation_timestamp=$(echo "$attachment_line" | cut -d: -f2)
                        
                        # Calculate age
                        local creation_epoch age_seconds
                        if creation_epoch=$(date -d "$creation_timestamp" +%s 2>/dev/null); then
                            age_seconds=$((current_time - creation_epoch))
                            
                            if [[ $age_seconds -ge $attach_critical ]]; then
                                critical_attachments="$critical_attachments $attachment_name(${age_seconds}s)"
                            elif [[ $age_seconds -ge $attach_warning ]]; then
                                warning_attachments="$warning_attachments $attachment_name(${age_seconds}s)"
                            fi
                        fi
                        
                    done <<< "$stuck_attachments"
                    
                    # Report timeout issues
                    if [[ -n "$critical_attachments" ]]; then
                        report_issue "layer2" "CRITICAL" "csi_attach_timeout" \
                            "Critical: CSI volume attachments timeout (>${attach_critical}s):$critical_attachments" \
                            "Check CSI driver health and node connectivity immediately"
                        status=2
                    elif [[ -n "$warning_attachments" ]]; then
                        report_issue "layer2" "WARNING" "csi_attach_timeout" \
                            "Warning: CSI volume attachments slow (>${attach_warning}s):$warning_attachments" \
                            "Monitor CSI driver performance and check for resource constraints"
                        status=1
                    fi
                fi
            fi
        fi
    fi
    
    return $status
}

check_csi_operation_rate() {
    local status=0
    local k8s_kubectl
    
    log_debug "Checking CSI operation rate..."
    
    # Get kubectl command
    if ! k8s_kubectl=$(get_k8s_kubectl); then
        log_verbose "kubectl not available, skipping CSI operation rate check"
        return 0
    fi
    
    # Check recent volume operations by examining events
    local volume_events
    if volume_events=$($k8s_kubectl get events --all-namespaces -o json --field-selector reason=Provisioning,reason=ExternalProvisioning,reason=VolumeResizing,reason=AttachVolume,reason=DetachVolume 2>/dev/null); then
        
        # Count operations in the last minute
        local recent_operations
        if recent_operations=$(echo "$volume_events" | jq -r --arg cutoff "$(date -d '1 minute ago' -u +%Y-%m-%dT%H:%M:%SZ)" '.items[] | select(.lastTimestamp > $cutoff) | .reason' 2>/dev/null); then
            
            local operation_count
            operation_count=$(echo "$recent_operations" | wc -l)
            
            if [[ $operation_count -gt 0 ]]; then
                log_verbose "CSI operations in last minute: $operation_count"
                
                # Check against rate limits
                local rate_warning rate_critical
                rate_warning=$(get_layer2_config_int 'storage.csi.volume_operations_per_minute_warning' '100')
                rate_critical=$(get_layer2_config_int 'storage.csi.volume_operations_per_minute_critical' '500')
                
                if [[ $operation_count -ge $rate_critical ]]; then
                    report_issue "layer2" "CRITICAL" "csi_operation_rate" \
                        "Critical: High CSI operation rate: $operation_count ops/min (threshold: $rate_critical)" \
                        "Check for runaway volume operations and CSI driver overload"
                    status=2
                elif [[ $operation_count -ge $rate_warning ]]; then
                    report_issue "layer2" "WARNING" "csi_operation_rate" \
                        "Warning: High CSI operation rate: $operation_count ops/min (threshold: $rate_warning)" \
                        "Monitor CSI operation rate and check for unusual activity"
                    status=1
                fi
            fi
        fi
    else
        log_verbose "Failed to retrieve CSI operation events"
    fi
    
    return $status
}

check_csi_storage_classes() {
    local status=0
    local k8s_kubectl
    
    log_debug "Checking CSI-related StorageClasses..."
    
    # Get kubectl command
    if ! k8s_kubectl=$(get_k8s_kubectl); then
        log_verbose "kubectl not available, skipping StorageClass check"
        return 0
    fi
    
    # Get StorageClasses
    local storage_classes
    if storage_classes=$($k8s_kubectl get storageclass -o json 2>/dev/null); then
        
        # Find CSI-based StorageClasses
        local csi_storage_classes
        if csi_storage_classes=$(echo "$storage_classes" | jq -r '.items[] | select(.provisioner | test("csi|CSI")) | "\(.metadata.name):\(.provisioner)"' 2>/dev/null); then
            
            if [[ -n "$csi_storage_classes" ]]; then
                log_verbose "Found CSI StorageClasses: $(echo "$csi_storage_classes" | tr '\n' ' ')"
                
                # Check if default StorageClass is CSI-based
                local default_sc
                default_sc=$(echo "$storage_classes" | jq -r '.items[] | select(.metadata.annotations["storageclass.kubernetes.io/is-default-class"] == "true") | .metadata.name' 2>/dev/null)
                
                if [[ -n "$default_sc" ]]; then
                    local default_provisioner
                    default_provisioner=$(echo "$storage_classes" | jq -r --arg name "$default_sc" '.items[] | select(.metadata.name == $name) | .provisioner' 2>/dev/null)
                    
                    log_verbose "Default StorageClass: $default_sc (provisioner: $default_provisioner)"
                    
                    # Check if default SC uses CSI
                    if [[ "$default_provisioner" =~ csi|CSI ]]; then
                        log_verbose "Default StorageClass uses CSI driver"
                    else
                        log_verbose "Default StorageClass does not use CSI driver"
                    fi
                fi
            else
                log_verbose "No CSI-based StorageClasses found"
            fi
        fi
    else
        log_verbose "Failed to retrieve StorageClass information"
    fi
    
    return $status
}

monitor_csi_storage() {
    local overall_status=0
    
    log_debug "Starting CSI driver monitoring..."
    
    # Run all CSI checks
    check_csi_driver_health || overall_status=1
    check_csi_volume_operations || overall_status=1
    check_csi_volume_timeouts || overall_status=1
    check_csi_operation_rate || overall_status=1
    check_csi_storage_classes || overall_status=1
    
    log_debug "CSI driver monitoring completed with status: $overall_status"
    return $overall_status
}

# Main execution (when run directly)
if [[ "${BASH_SOURCE[0]}" == "${0}" ]]; then
    # Load Layer 2 configuration
    load_layer2_config || exit 1
    
    # Run CSI monitoring
    monitor_csi_storage
    exit $?
fi