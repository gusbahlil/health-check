#!/bin/bash

check_storage_health() {
    log_debug "Starting storage health checks..."
    local status=0
    
    check_disk_usage || status=1
    check_inode_usage || status=1
    check_disk_latency || status=1
    check_disk_errors || status=1
    check_filesystem_errors || status=1
    check_iowait_correlation || status=1
    
    return $status
}

check_disk_usage() {
    log_debug "Checking disk usage..."
    
    local status=0
    
    while read -r filesystem size used avail use_pct mountpoint; do
        if [[ "$filesystem" == "Filesystem" ]]; then
            continue
        fi
        
        if is_excluded_filesystem "$(get_filesystem_type "$mountpoint")" || is_excluded_mount_point "$mountpoint"; then
            log_debug "Skipping excluded filesystem: $mountpoint ($filesystem)"
            continue
        fi
        
        local usage_num
        usage_num=$(parse_percentage "$use_pct")
        
        log_debug "Disk usage for $mountpoint: ${usage_num}% ($used/$size used)"
        
        if [[ -n "$usage_num" ]]; then
            check_threshold "$usage_num" "${DISK_WARNING_THRESHOLD:-60}" "${DISK_CRITICAL_THRESHOLD:-75}" "Storage" "Disk usage for $mountpoint" "%" || status=1
        fi
        
    done < <(df -h | grep -E "^/dev/")
    
    return $status
}

check_inode_usage() {
    log_debug "Checking inode usage..."
    
    local status=0
    
    while read -r filesystem inodes used avail use_pct mountpoint; do
        if [[ "$filesystem" == "Filesystem" ]]; then
            continue
        fi
        
        if is_excluded_filesystem "$(get_filesystem_type "$mountpoint")" || is_excluded_mount_point "$mountpoint"; then
            continue
        fi
        
        local usage_num
        usage_num=$(parse_percentage "$use_pct")
        
        log_debug "Inode usage for $mountpoint: ${usage_num}% ($used/$inodes used)"
        
        if [[ -n "$usage_num" ]]; then
            check_threshold "$usage_num" "${INODE_WARNING_THRESHOLD:-60}" "${INODE_CRITICAL_THRESHOLD:-75}" "Storage" "Inode usage for $mountpoint" "%" || status=1
        fi
        
    done < <(df -i | grep -E "^/dev/")
    
    return $status
}

check_disk_latency() {
    log_debug "Checking disk latency..."
    
    if ! check_command "iostat"; then
        log_debug "iostat not available, skipping disk latency check"
        return 0
    fi
    
    local samples="${DISK_LATENCY_SAMPLES:-5}"
    local status=0
    
    local iostat_output
    iostat_output=$(iostat -x 1 $samples | tail -n +4)
    
    local devices
    devices=$(echo "$iostat_output" | grep -E "^[a-z]" | awk '{print $1}' | sort | uniq)
    
    for device in $devices; do
        if [[ "$device" =~ ^loop[0-9]+ ]] || [[ "$device" =~ ^ram[0-9]+ ]]; then
            continue
        fi
        
        local await_values
        await_values=$(echo "$iostat_output" | grep "^$device " | awk '{print $10}' | grep -E "^[0-9]+(\.[0-9]+)?$")
        
        if [[ -n "$await_values" ]]; then
            local max_await
            max_await=$(echo "$await_values" | sort -rn | head -1)
            local avg_await
            avg_await=$(echo "$await_values" | awk '{sum+=$1; count++} END {if(count>0) print sum/count; else print 0}')
            
            log_debug "Disk latency for $device: avg=${avg_await}ms max=${max_await}ms"
            
            if (( $(echo "$avg_await >= ${DISK_LATENCY_CRITICAL_MS:-100}" | bc -l) )); then
                report_issue "CRITICAL" "Storage" "High average disk latency for $device: ${avg_await}ms" "Check disk health and I/O subsystem" || status=1
            elif (( $(echo "$avg_await >= ${DISK_LATENCY_WARNING_MS:-50}" | bc -l) )); then
                report_issue "WARNING" "Storage" "Elevated disk latency for $device: ${avg_await}ms" "Monitor disk performance" || status=1
            fi
            
            if (( $(echo "$max_await >= 200" | bc -l) )); then
                report_issue "WARNING" "Storage" "Peak disk latency for $device: ${max_await}ms" "Investigate I/O spikes" || status=1
            fi
        fi
    done
    
    return $status
}

check_disk_errors() {
    log_debug "Checking for disk errors in kernel messages..."
    
    local status=0
    local error_patterns="(I/O error|Medium error|critical medium error|UncorrectableError|sector.*error|ata.*error|end_request.*error)"
    
    local recent_errors
    recent_errors=$(dmesg | grep -iE "$error_patterns" | tail -10 | wc -l)
    
    if [[ $recent_errors -gt 0 ]]; then
        local latest_error
        latest_error=$(dmesg | grep -iE "$error_patterns" | tail -1)
        
        if [[ $recent_errors -ge 5 ]]; then
            report_issue "CRITICAL" "Storage" "$recent_errors disk errors found in kernel log" "Immediate disk replacement recommended" || status=1
        else
            report_issue "WARNING" "Storage" "$recent_errors disk errors found in kernel log" "Check disk health with SMART tools" || status=1
        fi
        
        log_debug "Latest disk error: $latest_error"
    fi
    
    if check_command "smartctl"; then
        log_debug "Checking SMART status..."
        
        local disks
        disks=$(lsblk -d -o NAME | grep -E "^(sd|nvme|hd)" | head -5)
        
        for disk in $disks; do
            local smart_status
            smart_status=$(smartctl -H "/dev/$disk" 2>/dev/null | grep -E "(SMART overall-health|overall-health)" | tail -1)
            
            if [[ "$smart_status" =~ FAILED ]]; then
                report_issue "CRITICAL" "Storage" "SMART health check failed for /dev/$disk" "Replace disk immediately" || status=1
            elif [[ "$smart_status" =~ (WARNING|CAUTION) ]]; then
                report_issue "WARNING" "Storage" "SMART health warning for /dev/$disk" "Monitor disk closely and consider replacement" || status=1
            fi
            
            log_debug "SMART status for /dev/$disk: $smart_status"
        done
    fi
    
    return $status
}

check_filesystem_errors() {
    log_debug "Checking for filesystem errors..."
    
    local status=0
    
    check_recent_pattern "/var/log/syslog" "(ext[234].*error|xfs.*error|filesystem.*error|remount.*read-only)" 24 "Storage" || status=1
    
    local ro_filesystems
    ro_filesystems=$(mount | grep -E "(^/dev/.*on.*\(.*,ro)" | wc -l)
    
    if [[ $ro_filesystems -gt 0 ]]; then
        local ro_mounts
        ro_mounts=$(mount | grep -E "(^/dev/.*on.*\(.*,ro)" | awk '{print $3}' | tr '\n' ' ')
        report_issue "CRITICAL" "Storage" "$ro_filesystems filesystems mounted read-only: $ro_mounts" "Filesystem errors detected - run fsck" || status=1
    fi
    
    return $status
}

check_iowait_correlation() {
    log_debug "Checking I/O wait correlation with disk latency..."
    
    if ! check_command "vmstat" || ! check_command "iostat"; then
        log_debug "Required tools not available for I/O correlation check"
        return 0
    fi
    
    local iowait
    iowait=$(vmstat 1 2 | tail -1 | awk '{print $(NF-1)}')
    
    if (( $(echo "$iowait >= ${IOWAIT_WARNING_THRESHOLD:-20}" | bc -l) )); then
        log_debug "High I/O wait detected (${iowait}%), checking disk latency correlation..."
        
        local high_latency_disks
        high_latency_disks=$(iostat -x 1 2 | tail -n +4 | grep -E "^[a-z]" | awk -v threshold="${DISK_LATENCY_WARNING_MS:-50}" '$10 > threshold {print $1}' | wc -l)
        
        if [[ $high_latency_disks -gt 0 ]]; then
            local problem_disks
            problem_disks=$(iostat -x 1 2 | tail -n +4 | grep -E "^[a-z]" | awk -v threshold="${DISK_LATENCY_WARNING_MS:-50}" '$10 > threshold {printf "%s(%.1fms) ", $1, $10}')
            
            report_issue "WARNING" "Storage" "High I/O wait (${iowait}%) correlated with disk latency: $problem_disks" "Investigate disk performance bottleneck"
            return 1
        fi
    fi
    
    return 0
}

get_filesystem_type() {
    local mountpoint="$1"
    
    if [[ -z "$mountpoint" ]]; then
        echo "unknown"
        return
    fi
    
    local fs_type
    fs_type=$(findmnt -n -o FSTYPE "$mountpoint" 2>/dev/null || echo "unknown")
    echo "$fs_type"
}

check_storage_health