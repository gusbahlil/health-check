#!/bin/bash

check_k8s_storage_health() {
    log_debug "Starting Kubernetes storage health checks..."
    local status=0
    
    check_persistent_volumes || status=1
    check_persistent_volume_claims || status=1
    check_storage_classes || status=1
    check_volume_attachments || status=1
    
    return $status
}

check_persistent_volumes() {
    log_debug "Checking Persistent Volumes..."
    local status=0
    
    local kubectl_cmd
    if ! kubectl_cmd=$(get_k8s_kubectl); then
        report_issue "CRITICAL" "Storage" "Cannot access kubectl for PV checks" "Configure kubectl access" "layer1"
        return 2
    fi
    
    # Get all Persistent Volumes
    local pv_info
    if ! pv_info=$($kubectl_cmd get pv -o json 2>/dev/null); then
        log_debug "No Persistent Volumes found or cannot access PV information"
        return 0
    fi
    
    if command -v jq &>/dev/null; then
        local total_pvs
        total_pvs=$(echo "$pv_info" | jq -r '.items | length')
        
        if [[ $total_pvs -eq 0 ]]; then
            log_debug "No Persistent Volumes found"
            return 0
        fi
        
        log_debug "Found $total_pvs Persistent Volumes"
        
        # Check PV statuses
        check_pv_statuses "$pv_info" || status=1
        check_pv_capacity_usage "$pv_info" || status=1
        
    else
        # Fallback without jq
        local failed_pvs
        failed_pvs=$($kubectl_cmd get pv --no-headers 2>/dev/null | grep -E "Failed|Error" | wc -l)
        
        if [[ $failed_pvs -gt 0 ]]; then
            report_issue "CRITICAL" "Storage" "Found $failed_pvs failed Persistent Volumes" "Check PV configuration and storage backend" "layer1"
            status=2
        fi
    fi
    
    return $status
}

check_pv_statuses() {
    local pv_info="$1"
    local status=0
    
    if ! command -v jq &>/dev/null; then
        return 0
    fi
    
    # Count PVs by status
    local available_pvs bound_pvs released_pvs failed_pvs
    available_pvs=$(echo "$pv_info" | jq -r '.items[] | select(.status.phase == "Available") | .metadata.name' | wc -l)
    bound_pvs=$(echo "$pv_info" | jq -r '.items[] | select(.status.phase == "Bound") | .metadata.name' | wc -l)
    released_pvs=$(echo "$pv_info" | jq -r '.items[] | select(.status.phase == "Released") | .metadata.name' | wc -l)
    failed_pvs=$(echo "$pv_info" | jq -r '.items[] | select(.status.phase == "Failed") | .metadata.name' | wc -l)
    
    log_debug "PV Status: Available=$available_pvs, Bound=$bound_pvs, Released=$released_pvs, Failed=$failed_pvs"
    
    # Check for failed PVs
    if [[ $failed_pvs -gt 0 ]]; then
        local failed_pv_names
        failed_pv_names=$(echo "$pv_info" | jq -r '.items[] | select(.status.phase == "Failed") | .metadata.name' | head -5 | tr '\n' ' ')
        
        report_issue "CRITICAL" "Storage" "$failed_pvs Persistent Volumes in Failed state: $failed_pv_names" "Investigate storage backend issues" "layer1"
        status=2
    fi
    
    # Check for released PVs that might indicate cleanup issues
    if [[ $released_pvs -gt 3 ]]; then
        report_issue "WARNING" "Storage" "$released_pvs Persistent Volumes in Released state" "Consider cleaning up unused PVs" "layer1"
        status=1
    fi
    
    return $status
}

check_pv_capacity_usage() {
    local pv_info="$1"
    local status=0
    
    if ! command -v jq &>/dev/null; then
        return 0
    fi
    
    # Calculate total storage capacity
    local total_capacity=0
    local pv_capacities
    pv_capacities=$(echo "$pv_info" | jq -r '.items[] | .spec.capacity.storage // "0"')
    
    while IFS= read -r capacity; do
        if [[ -n "$capacity" && "$capacity" != "0" ]]; then
            # Convert capacity to bytes for calculation
            local capacity_bytes
            capacity_bytes=$(convert_storage_to_bytes "$capacity")
            total_capacity=$((total_capacity + capacity_bytes))
        fi
    done <<< "$pv_capacities"
    
    if [[ $total_capacity -gt 0 ]]; then
        local total_capacity_gb
        total_capacity_gb=$((total_capacity / 1024 / 1024 / 1024))
        log_debug "Total PV capacity: ${total_capacity_gb}GB"
    fi
    
    return $status
}

check_persistent_volume_claims() {
    log_debug "Checking Persistent Volume Claims..."
    local status=0
    
    local kubectl_cmd
    if ! kubectl_cmd=$(get_k8s_kubectl); then
        return 1
    fi
    
    # Get all PVCs
    local pvc_info
    if ! pvc_info=$($kubectl_cmd get pvc --all-namespaces -o json 2>/dev/null); then
        log_debug "Cannot access PVC information"
        return 0
    fi
    
    if command -v jq &>/dev/null; then
        local total_pvcs
        total_pvcs=$(echo "$pvc_info" | jq -r '.items | length')
        
        if [[ $total_pvcs -eq 0 ]]; then
            log_debug "No Persistent Volume Claims found"
            return 0
        fi
        
        log_debug "Found $total_pvcs Persistent Volume Claims"
        
        # Check PVC statuses
        check_pvc_statuses "$pvc_info" || status=1
        check_pending_pvcs "$pvc_info" || status=1
        
    else
        # Fallback without jq
        local pending_pvcs
        pending_pvcs=$($kubectl_cmd get pvc --all-namespaces --no-headers 2>/dev/null | grep "Pending" | wc -l)
        
        if [[ $pending_pvcs -gt 0 ]]; then
            report_issue "WARNING" "Storage" "Found $pending_pvcs pending PVCs" "Check storage availability and storage classes" "layer1"
            status=1
        fi
    fi
    
    return $status
}

check_pvc_statuses() {
    local pvc_info="$1"
    local status=0
    
    if ! command -v jq &>/dev/null; then
        return 0
    fi
    
    # Count PVCs by status
    local bound_pvcs pending_pvcs lost_pvcs
    bound_pvcs=$(echo "$pvc_info" | jq -r '.items[] | select(.status.phase == "Bound") | .metadata.name' | wc -l)
    pending_pvcs=$(echo "$pvc_info" | jq -r '.items[] | select(.status.phase == "Pending") | .metadata.name' | wc -l)
    lost_pvcs=$(echo "$pvc_info" | jq -r '.items[] | select(.status.phase == "Lost") | .metadata.name' | wc -l)
    
    log_debug "PVC Status: Bound=$bound_pvcs, Pending=$pending_pvcs, Lost=$lost_pvcs"
    
    # Check for lost PVCs
    if [[ $lost_pvcs -gt 0 ]]; then
        local lost_pvc_names
        lost_pvc_names=$(echo "$pvc_info" | jq -r '.items[] | select(.status.phase == "Lost") | "\(.metadata.namespace)/\(.metadata.name)"' | head -3 | tr '\n' ' ')
        
        report_issue "CRITICAL" "Storage" "$lost_pvcs PVCs in Lost state: $lost_pvc_names" "Investigate storage backend connectivity" "layer1"
        status=2
    fi
    
    return $status
}

check_pending_pvcs() {
    local pvc_info="$1"
    local status=0
    
    if ! command -v jq &>/dev/null; then
        return 0
    fi
    
    local pending_timeout_warning pending_timeout_critical
    pending_timeout_warning=$(get_k8s_config_int "storage.pvc_pending_warning_s" 300)
    pending_timeout_critical=$(get_k8s_config_int "storage.pvc_pending_critical_s" 600)
    
    # Check each pending PVC for how long it has been pending
    local pending_pvcs
    pending_pvcs=$(echo "$pvc_info" | jq -r '.items[] | select(.status.phase == "Pending") | "\(.metadata.namespace)/\(.metadata.name)/\(.metadata.creationTimestamp)"')
    
    if [[ -n "$pending_pvcs" ]]; then
        local current_time
        current_time=$(date +%s)
        
        local warning_count=0
        local critical_count=0
        local pending_details=()
        
        while IFS='/' read -r namespace name creation_time; do
            if [[ -n "$creation_time" ]]; then
                local creation_timestamp
                creation_timestamp=$(date -d "$creation_time" +%s 2>/dev/null || echo "$current_time")
                local pending_duration=$((current_time - creation_timestamp))
                
                if [[ $pending_duration -ge $pending_timeout_critical ]]; then
                    ((critical_count++))
                    pending_details+=("$namespace/$name ($(format_duration $pending_duration))")
                elif [[ $pending_duration -ge $pending_timeout_warning ]]; then
                    ((warning_count++))
                    pending_details+=("$namespace/$name ($(format_duration $pending_duration))")
                fi
            fi
        done <<< "$pending_pvcs"
        
        if [[ $critical_count -gt 0 ]]; then
            report_issue "CRITICAL" "Storage" "$critical_count PVCs pending for >$(format_duration $pending_timeout_critical)" "Check storage provisioning and availability" "layer1"
            status=2
        elif [[ $warning_count -gt 0 ]]; then
            report_issue "WARNING" "Storage" "$warning_count PVCs pending for >$(format_duration $pending_timeout_warning)" "Monitor storage provisioning" "layer1"
            status=1
        fi
        
        # Show details if verbose
        if [[ "${VERBOSE:-false}" == "true" ]] && [[ ${#pending_details[@]} -gt 0 ]]; then
            log_verbose "Long-pending PVCs:"
            for detail in "${pending_details[@]:0:3}"; do
                log_verbose "  $detail"
            done
            if [[ ${#pending_details[@]} -gt 3 ]]; then
                log_verbose "  ... and $((${#pending_details[@]} - 3)) more"
            fi
        fi
    fi
    
    return $status
}

check_storage_classes() {
    log_debug "Checking Storage Classes..."
    local status=0
    
    local kubectl_cmd
    if ! kubectl_cmd=$(get_k8s_kubectl); then
        return 1
    fi
    
    # Get storage classes
    local sc_info
    if ! sc_info=$($kubectl_cmd get storageclass -o json 2>/dev/null); then
        log_debug "Cannot access Storage Class information"
        return 0
    fi
    
    if command -v jq &>/dev/null; then
        local total_scs
        total_scs=$(echo "$sc_info" | jq -r '.items | length')
        
        if [[ $total_scs -eq 0 ]]; then
            local storage_class_unavailable
            storage_class_unavailable=$(get_k8s_config_bool "storage.storage_class_unavailable_warning" true)
            
            if [[ "$storage_class_unavailable" == "true" ]]; then
                report_issue "WARNING" "Storage" "No Storage Classes found" "Configure storage provisioning" "layer1"
                status=1
            fi
        else
            log_debug "Found $total_scs Storage Classes"
            
            # Check for default storage class
            check_default_storage_class "$sc_info" || status=1
            
            # Validate storage class configurations
            validate_storage_classes "$sc_info" || status=1
        fi
    else
        # Fallback without jq
        local sc_count
        sc_count=$($kubectl_cmd get storageclass --no-headers 2>/dev/null | wc -l)
        
        if [[ $sc_count -eq 0 ]]; then
            report_issue "WARNING" "Storage" "No Storage Classes available" "Configure storage provisioning" "layer1"
            status=1
        fi
    fi
    
    return $status
}

check_default_storage_class() {
    local sc_info="$1"
    local status=0
    
    if ! command -v jq &>/dev/null; then
        return 0
    fi
    
    # Check for default storage class annotation
    local default_scs
    default_scs=$(echo "$sc_info" | jq -r '.items[] | select(.metadata.annotations["storageclass.kubernetes.io/is-default-class"] == "true") | .metadata.name')
    
    local default_count
    default_count=$(echo "$default_scs" | grep -c . || echo "0")
    
    if [[ $default_count -eq 0 ]]; then
        report_issue "WARNING" "Storage" "No default Storage Class configured" "Set a default storage class for dynamic provisioning" "layer1"
        status=1
    elif [[ $default_count -gt 1 ]]; then
        report_issue "WARNING" "Storage" "Multiple default Storage Classes found: $(echo "$default_scs" | tr '\n' ' ')" "Only one storage class should be marked as default" "layer1"
        status=1
    else
        log_debug "Default storage class: $(echo "$default_scs" | head -1)"
    fi
    
    return $status
}

validate_storage_classes() {
    local sc_info="$1"
    local status=0
    
    if ! command -v jq &>/dev/null; then
        return 0
    fi
    
    # Check each storage class for basic validation
    local sc_names
    sc_names=$(echo "$sc_info" | jq -r '.items[] | .metadata.name')
    
    while IFS= read -r sc_name; do
        if [[ -n "$sc_name" ]]; then
            # Check if provisioner is specified
            local provisioner
            provisioner=$(echo "$sc_info" | jq -r --arg name "$sc_name" '.items[] | select(.metadata.name == $name) | .provisioner // ""')
            
            if [[ -z "$provisioner" ]]; then
                report_issue "WARNING" "Storage" "Storage Class $sc_name has no provisioner specified" "Configure storage class provisioner" "layer1"
                status=1
            else
                log_debug "Storage Class $sc_name uses provisioner: $provisioner"
            fi
        fi
    done <<< "$sc_names"
    
    return $status
}

check_volume_attachments() {
    log_debug "Checking Volume Attachments..."
    local status=0
    
    local kubectl_cmd
    if ! kubectl_cmd=$(get_k8s_kubectl); then
        return 1
    fi
    
    # Check volume attachments (CSI)
    local va_info
    if va_info=$($kubectl_cmd get volumeattachments -o json 2>/dev/null); then
        if command -v jq &>/dev/null; then
            local total_vas
            total_vas=$(echo "$va_info" | jq -r '.items | length')
            
            if [[ $total_vas -gt 0 ]]; then
                log_debug "Found $total_vas Volume Attachments"
                
                # Check for failed attachments
                local failed_attachments
                failed_attachments=$(echo "$va_info" | jq -r '.items[] | select(.status.attached == false) | .metadata.name' | wc -l)
                
                if [[ $failed_attachments -gt 0 ]]; then
                    report_issue "WARNING" "Storage" "$failed_attachments volumes failed to attach" "Check CSI driver and node connectivity" "layer1"
                    status=1
                fi
            else
                log_debug "No Volume Attachments found"
            fi
        fi
    else
        log_debug "Volume Attachments not available (may not be using CSI)"
    fi
    
    return $status
}

# Helper function to convert storage units to bytes
convert_storage_to_bytes() {
    local storage_str="$1"
    local number unit
    
    # Extract number and unit
    if [[ "$storage_str" =~ ^([0-9]+)([A-Za-z]*)$ ]]; then
        number="${BASH_REMATCH[1]}"
        unit="${BASH_REMATCH[2]}"
    else
        echo "0"
        return
    fi
    
    # Convert to bytes based on unit
    case "${unit,,}" in
        ""|"b")
            echo "$number"
            ;;
        "k"|"ki"|"kb")
            echo $((number * 1024))
            ;;
        "m"|"mi"|"mb")
            echo $((number * 1024 * 1024))
            ;;
        "g"|"gi"|"gb")
            echo $((number * 1024 * 1024 * 1024))
            ;;
        "t"|"ti"|"tb")
            echo $((number * 1024 * 1024 * 1024 * 1024))
            ;;
        *)
            echo "$number"  # Default to treating as bytes
            ;;
    esac
}

# Check storage drivers and CSI components
check_storage_drivers() {
    log_debug "Checking storage drivers..."
    local status=0
    
    local kubectl_cmd
    if ! kubectl_cmd=$(get_k8s_kubectl); then
        return 1
    fi
    
    # Check for CSI drivers
    local csi_drivers
    if csi_drivers=$($kubectl_cmd get csidrivers -o json 2>/dev/null); then
        if command -v jq &>/dev/null; then
            local driver_count
            driver_count=$(echo "$csi_drivers" | jq -r '.items | length')
            
            if [[ $driver_count -gt 0 ]]; then
                log_debug "Found $driver_count CSI drivers"
                
                # Check CSI driver pods
                check_csi_driver_pods || status=1
            else
                log_debug "No CSI drivers found"
            fi
        fi
    else
        log_debug "CSI drivers not available"
    fi
    
    return $status
}

check_csi_driver_pods() {
    log_debug "Checking CSI driver pods..."
    local status=0
    
    local kubectl_cmd
    if ! kubectl_cmd=$(get_k8s_kubectl); then
        return 1
    fi
    
    # Look for common CSI component labels
    local csi_components=("csi-provisioner" "csi-attacher" "csi-resizer" "csi-snapshotter")
    
    for component in "${csi_components[@]}"; do
        local component_pods
        component_pods=$($kubectl_cmd get pods --all-namespaces -l "app=$component" -o json 2>/dev/null)
        
        if [[ -n "$component_pods" ]] && command -v jq &>/dev/null; then
            local total_pods running_pods
            total_pods=$(echo "$component_pods" | jq -r '.items | length')
            running_pods=$(echo "$component_pods" | jq -r '.items[] | select(.status.phase == "Running") | .metadata.name' | wc -l)
            
            if [[ $total_pods -gt 0 ]] && [[ $running_pods -lt $total_pods ]]; then
                report_issue "WARNING" "Storage" "CSI component $component has $running_pods/$total_pods pods running" "Check CSI driver deployment" "layer1"
                status=1
            elif [[ $total_pods -gt 0 ]]; then
                log_debug "CSI component $component: $running_pods/$total_pods pods running"
            fi
        fi
    done
    
    return $status
}

# Check for storage-related events
check_storage_events() {
    log_debug "Checking storage-related events..."
    local status=0
    
    local kubectl_cmd
    if ! kubectl_cmd=$(get_k8s_kubectl); then
        return 1
    fi
    
    # Get recent events related to storage
    local storage_events
    if storage_events=$($kubectl_cmd get events --all-namespaces --field-selector reason=FailedMount,reason=FailedAttach,reason=VolumeFailedMount -o json 2>/dev/null); then
        if command -v jq &>/dev/null; then
            local event_count
            event_count=$(echo "$storage_events" | jq -r '.items | length')
            
            if [[ $event_count -gt 0 ]]; then
                # Check if events are recent (within last hour)
                local recent_events=0
                local current_time
                current_time=$(date +%s)
                local hour_ago=$((current_time - 3600))
                
                local event_times
                event_times=$(echo "$storage_events" | jq -r '.items[] | .firstTimestamp // .eventTime')
                
                while IFS= read -r event_time; do
                    if [[ -n "$event_time" ]]; then
                        local event_timestamp
                        event_timestamp=$(date -d "$event_time" +%s 2>/dev/null || echo "0")
                        
                        if [[ $event_timestamp -gt $hour_ago ]]; then
                            ((recent_events++))
                        fi
                    fi
                done <<< "$event_times"
                
                if [[ $recent_events -gt 0 ]]; then
                    report_issue "WARNING" "Storage" "Found $recent_events recent storage failure events" "Check storage events: kubectl get events --sort-by='.lastTimestamp'" "layer1"
                    status=1
                fi
            fi
        fi
    fi
    
    return $status
}