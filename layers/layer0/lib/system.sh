#!/bin/bash

check_system_health() {
    log_debug "Starting system health checks..."
    local status=0
    
    check_uptime || status=1
    check_unexpected_reboots || status=1
    check_kernel_messages || status=1
    check_syslog_errors || status=1
    check_host_reachability || status=1
    check_system_load || status=1
    
    return $status
}

check_uptime() {
    log_debug "Checking system uptime..."
    
    local uptime_seconds
    uptime_seconds=$(get_uptime_seconds)
    
    local min_uptime="${MIN_UPTIME_SECONDS:-300}"
    
    if [[ $uptime_seconds -lt $min_uptime ]]; then
        local uptime_minutes
        uptime_minutes=$((uptime_seconds / 60))
        report_issue "WARNING" "System" "Recent boot detected: system uptime is ${uptime_minutes} minutes" "Check for unexpected reboots or system instability"
        return 1
    fi
    
    local uptime_hours
    uptime_hours=$((uptime_seconds / 3600))
    log_debug "System uptime: ${uptime_hours} hours"
    
    return 0
}

check_unexpected_reboots() {
    log_debug "Checking for unexpected reboots..."
    
    local status=0
    local reboot_check_hours="${REBOOT_CHECK_HOURS:-1}"
    
    if check_command "journalctl"; then
        local recent_boots
        recent_boots=$(journalctl --since="${reboot_check_hours} hours ago" --no-pager -q | grep -c "systemd.*Starting" 2>/dev/null || echo "0")
        recent_boots=$(echo "$recent_boots" | tr -d '\n')
        
        if [[ $recent_boots -gt 1 ]]; then
            report_issue "WARNING" "System" "$recent_boots boot sequences detected in last ${reboot_check_hours} hours" "System may be experiencing instability or unexpected reboots" || status=1
        fi
    fi
    
    if [[ -r /var/log/syslog ]]; then
        local reboot_entries
        reboot_entries=$(grep -c "kernel:.*Linux version" /var/log/syslog 2>/dev/null || echo "0")
        reboot_entries=$(echo "$reboot_entries" | tr -d '\n')
        
        if [[ $reboot_entries -gt 1 ]]; then
            local last_reboot
            last_reboot=$(grep "kernel:.*Linux version" /var/log/syslog | tail -1 | awk '{print $1, $2, $3}' 2>/dev/null || echo "unknown")
            log_debug "Last reboot detected at: $last_reboot"
        fi
    fi
    
    local last_msgs
    if [[ -r /var/log/dmesg ]]; then
        last_msgs=$(grep -E "(panic|oops|segfault|killed|reboot)" /var/log/dmesg 2>/dev/null | tail -3)
        if [[ -n "$last_msgs" ]]; then
            log_debug "Recent critical messages found in dmesg"
        fi
    fi
    
    return $status
}

check_kernel_messages() {
    log_debug "Checking kernel messages for critical issues..."
    
    local status=0
    local critical_patterns="(panic|oops|bug|fatal|segfault|call trace|kernel.*killed|hardware error|machine check exception|NMI|MCE)"
    
    if ! check_command "dmesg"; then
        log_debug "dmesg not available, skipping kernel message check"
        return 0
    fi
    
    local critical_msgs
    critical_msgs=$(dmesg | grep -iE "$critical_patterns" | tail -5 | wc -l)
    
    if [[ $critical_msgs -gt 0 ]]; then
        local latest_critical
        latest_critical=$(dmesg | grep -iE "$critical_patterns" | tail -1)
        
        if [[ $critical_msgs -ge 3 ]]; then
            report_issue "CRITICAL" "System" "$critical_msgs critical kernel messages found" "System stability issues detected - investigate immediately" || status=1
        else
            report_issue "WARNING" "System" "$critical_msgs critical kernel messages found" "Monitor system stability" || status=1
        fi
        
        log_debug "Latest critical kernel message: $latest_critical"
    fi
    
    local hardware_error_patterns="(Hardware Error|Machine check events|EDAC|thermal.*critical|temperature.*critical)"
    local hw_errors
    hw_errors=$(dmesg | grep -iE "$hardware_error_patterns" | wc -l)
    
    if [[ $hw_errors -gt 0 ]]; then
        report_issue "CRITICAL" "System" "$hw_errors hardware error messages in kernel log" "Hardware malfunction detected - check system health" || status=1
    fi
    
    return $status
}

check_syslog_errors() {
    log_debug "Checking syslog for system errors..."
    
    local status=0
    local syslog_pattern="${SYSLOG_PATTERN:-(error|critical|alert|emerg|fail|panic|fatal)}"
    
    if [[ -r /var/log/syslog ]]; then
        check_recent_pattern "/var/log/syslog" "$syslog_pattern" 1 "System" || status=1
    fi
    
    if [[ -r /var/log/messages ]]; then
        check_recent_pattern "/var/log/messages" "$syslog_pattern" 1 "System" || status=1
    fi
    
    if check_command "journalctl"; then
        local journal_errors
        journal_errors=$(journalctl --since "1 hour ago" --priority=err --no-pager -q 2>/dev/null | wc -l || echo "0")
        
        if [[ $journal_errors -gt 5 ]]; then
            report_issue "WARNING" "System" "$journal_errors error-level entries in systemd journal (last hour)" "Check systemd service status and logs" || status=1
        fi
        
        local failed_services
        failed_services=$(systemctl --failed --no-pager --no-legend 2>/dev/null | wc -l || echo "0")
        
        if [[ $failed_services -gt 0 ]]; then
            local failed_list
            failed_list=$(systemctl --failed --no-pager --no-legend 2>/dev/null | awk '{print $1}' | head -3 | tr '\n' ' ' || echo "")
            report_issue "WARNING" "System" "$failed_services failed systemd services: $failed_list" "Check service status and restart if needed" || status=1
        fi
    fi
    
    return $status
}

check_host_reachability() {
    log_debug "Checking host reachability (network connectivity)..."
    
    local status=0
    
    if ! check_command "ping"; then
        log_debug "ping not available, skipping reachability check"
        return 0
    fi
    
    local test_hosts=("8.8.8.8" "1.1.1.1")
    local reachable_count=0
    
    for host in "${test_hosts[@]}"; do
        if ping -c 1 -W 3 "$host" &>/dev/null; then
            ((reachable_count++))
            log_debug "Successfully pinged $host"
        else
            log_debug "Failed to ping $host"
        fi
    done
    
    if [[ $reachable_count -eq 0 ]]; then
        report_issue "CRITICAL" "System" "Host appears unreachable - no external connectivity" "Check network configuration and connectivity" || status=1
    elif [[ $reachable_count -lt 2 ]]; then
        report_issue "WARNING" "System" "Limited network connectivity - only $reachable_count/$((${#test_hosts[@]})) test hosts reachable" "Check network stability" || status=1
    fi
    
    local interface_count
    interface_count=$(ip link show up | grep -c "state UP" 2>/dev/null || echo "0")
    
    if [[ $interface_count -eq 0 ]]; then
        report_issue "CRITICAL" "System" "No network interfaces are up" "Check network interface configuration" || status=1
    fi
    
    return $status
}

check_system_load() {
    log_debug "Checking overall system load indicators..."
    
    local status=0
    
    if [[ -r /proc/loadavg ]]; then
        local load_15min
        load_15min=$(awk '{print $3}' /proc/loadavg)
        local cpu_count
        cpu_count=$(get_cpu_count)
        
        local load_per_cpu
        load_per_cpu=$(echo "scale=2; $load_15min / $cpu_count" | bc -l)
        
        log_debug "15-min load average per CPU: $load_per_cpu"
        
        if (( $(echo "$load_per_cpu > 3.0" | bc -l) )); then
            report_issue "CRITICAL" "System" "Extremely high sustained load: ${load_15min} (${load_per_cpu} per CPU)" "System severely overloaded - investigate immediately" || status=1
        fi
    fi
    
    local process_count
    process_count=$(ps aux | wc -l 2>/dev/null || echo "0")
    
    if [[ $process_count -gt 2000 ]]; then
        report_issue "WARNING" "System" "High process count: $process_count processes" "Check for runaway processes or resource leaks" || status=1
    fi
    
    log_debug "Total process count: $process_count"
    
    if [[ -r /proc/sys/fs/file-nr ]]; then
        local open_files allocated_files max_files
        read open_files allocated_files max_files < /proc/sys/fs/file-nr
        
        local file_usage_pct
        file_usage_pct=$(echo "scale=1; 100 * $open_files / $max_files" | bc -l)
        
        log_debug "File descriptor usage: $open_files/$max_files (${file_usage_pct}%)"
        
        if (( $(echo "$file_usage_pct > 80" | bc -l) )); then
            report_issue "WARNING" "System" "High file descriptor usage: $open_files/$max_files (${file_usage_pct}%)" "Check for file descriptor leaks" || status=1
        fi
    fi
    
    return $status
}

check_system_health