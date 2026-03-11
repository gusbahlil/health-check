#!/bin/bash

check_memory_health() {
    log_debug "Starting memory health checks..."
    local status=0
    
    check_memory_usage || status=1
    check_swap_usage || status=1
    check_oom_killer || status=1
    check_memory_pressure || status=1
    
    return $status
}

check_memory_usage() {
    log_debug "Checking memory usage..."
    
    if [[ ! -r /proc/meminfo ]]; then
        log_debug "/proc/meminfo not readable, skipping memory check"
        return 0
    fi
    
    local mem_total mem_available mem_free mem_cached mem_buffers
    
    mem_total=$(grep "^MemTotal:" /proc/meminfo | awk '{print $2}')
    mem_available=$(grep "^MemAvailable:" /proc/meminfo | awk '{print $2}' 2>/dev/null)
    mem_free=$(grep "^MemFree:" /proc/meminfo | awk '{print $2}')
    mem_cached=$(grep "^Cached:" /proc/meminfo | awk '{print $2}')
    mem_buffers=$(grep "^Buffers:" /proc/meminfo | awk '{print $2}')
    
    if [[ -z "$mem_available" ]]; then
        mem_available=$((mem_free + mem_cached + mem_buffers))
    fi
    
    local mem_used_pct
    mem_used_pct=$(echo "scale=1; 100 * (1 - $mem_available / $mem_total)" | bc -l)
    
    local mem_total_gb mem_used_gb mem_available_gb
    mem_total_gb=$(echo "scale=1; $mem_total / 1024 / 1024" | bc -l)
    mem_used_gb=$(echo "scale=1; ($mem_total - $mem_available) / 1024 / 1024" | bc -l)
    mem_available_gb=$(echo "scale=1; $mem_available / 1024 / 1024" | bc -l)
    
    log_debug "Memory: ${mem_used_pct}% used (${mem_used_gb}GB used, ${mem_available_gb}GB available, ${mem_total_gb}GB total)"
    
    if [[ -n "$mem_used_pct" ]]; then
        check_threshold "$mem_used_pct" "${MEMORY_WARNING_THRESHOLD:-60}" "${MEMORY_CRITICAL_THRESHOLD:-75}" "Memory" "Usage" "%" || return 1
    fi
    
    return 0
}

check_swap_usage() {
    log_debug "Checking swap usage..."
    
    if [[ ! -r /proc/meminfo ]]; then
        log_debug "/proc/meminfo not readable, skipping swap check"
        return 0
    fi
    
    local swap_total swap_free
    swap_total=$(grep "^SwapTotal:" /proc/meminfo | awk '{print $2}')
    swap_free=$(grep "^SwapFree:" /proc/meminfo | awk '{print $2}')
    
    if [[ $swap_total -eq 0 ]]; then
        log_debug "No swap configured"
        return 0
    fi
    
    local swap_used_pct
    swap_used_pct=$(echo "scale=1; 100 * (1 - $swap_free / $swap_total)" | bc -l)
    
    local swap_total_gb swap_used_gb
    swap_total_gb=$(echo "scale=1; $swap_total / 1024 / 1024" | bc -l)
    swap_used_gb=$(echo "scale=1; ($swap_total - $swap_free) / 1024 / 1024" | bc -l)
    
    log_debug "Swap: ${swap_used_pct}% used (${swap_used_gb}GB used, ${swap_total_gb}GB total)"
    
    check_threshold "$swap_used_pct" "${SWAP_WARNING_THRESHOLD:-60}" "${SWAP_CRITICAL_THRESHOLD:-75}" "Memory" "Swap usage"
}

check_oom_killer() {
    log_debug "Checking for OOM killer activity..."
    
    local oom_count
    local hours_to_check="${OOM_CHECK_HOURS:-24}"
    
    if check_command "journalctl"; then
        oom_count=$(journalctl --since="${hours_to_check} hours ago" --no-pager -q | grep -c "Out of memory" 2>/dev/null || echo "0")
        oom_count=$(echo "$oom_count" | tr -d '\n')
    else
        oom_count=$(dmesg | grep -c "Out of memory" 2>/dev/null || echo "0")
        oom_count=$(echo "$oom_count" | tr -d '\n')
    fi
    
    if [[ $oom_count -gt 0 ]]; then
        local recent_oom
        if check_command "journalctl"; then
            recent_oom=$(journalctl --since="${hours_to_check} hours ago" --no-pager -q | grep "Out of memory" | tail -1 2>/dev/null || echo "")
        else
            recent_oom=$(dmesg | grep "Out of memory" | tail -1 2>/dev/null || echo "")
        fi
        
        if [[ $oom_count -ge 3 ]]; then
            report_issue "CRITICAL" "Memory" "$oom_count OOM killer events in last ${hours_to_check} hours" "System running out of memory repeatedly - add more RAM or reduce memory usage"
        else
            report_issue "WARNING" "Memory" "$oom_count OOM killer events in last ${hours_to_check} hours" "Monitor memory usage and consider adding more RAM"
        fi
        
        if [[ -n "$recent_oom" ]]; then
            log_debug "Recent OOM event: $recent_oom"
        fi
        
        return 1
    fi
    
    return 0
}

check_memory_pressure() {
    log_debug "Checking memory pressure indicators..."
    
    local status=0
    
    if [[ -r /proc/vmstat ]]; then
        local pgmajfault pgmajfault_rate
        pgmajfault=$(grep "^pgmajfault " /proc/vmstat | awk '{print $2}')
        
        sleep 1
        
        local pgmajfault_after
        pgmajfault_after=$(grep "^pgmajfault " /proc/vmstat | awk '{print $2}')
        pgmajfault_rate=$((pgmajfault_after - pgmajfault))
        
        log_debug "Major page faults per second: $pgmajfault_rate"
        
        if [[ $pgmajfault_rate -gt 100 ]]; then
            report_issue "WARNING" "Memory" "High major page fault rate: $pgmajfault_rate/sec" "System may be under memory pressure - check for memory leaks or increase RAM" || status=1
        fi
    fi
    
    if [[ -d /proc/pressure ]]; then
        if [[ -r /proc/pressure/memory ]]; then
            local memory_pressure
            memory_pressure=$(grep "^some avg10=" /proc/pressure/memory | awk -F'=' '{print $2}' | awk '{print $1}' 2>/dev/null || echo "0")
            
            if [[ -n "$memory_pressure" ]] && (( $(echo "$memory_pressure > 10" | bc -l 2>/dev/null) )); then
                report_issue "WARNING" "Memory" "Memory pressure detected: ${memory_pressure}%" "System experiencing memory contention" || status=1
            fi
            
            log_debug "Memory pressure (10min avg): ${memory_pressure}%"
        fi
    fi
    
    local active_anon inactive_anon
    if [[ -r /proc/meminfo ]]; then
        active_anon=$(grep "^Active(anon):" /proc/meminfo | awk '{print $2}' 2>/dev/null || echo "0")
        inactive_anon=$(grep "^Inactive(anon):" /proc/meminfo | awk '{print $2}' 2>/dev/null || echo "0")
        
        if [[ $active_anon -gt 0 && $inactive_anon -gt 0 ]]; then
            local anon_ratio
            anon_ratio=$(echo "scale=2; $active_anon / ($active_anon + $inactive_anon)" | bc -l 2>/dev/null || echo "0")
            
            if (( $(echo "$anon_ratio > 0.8" | bc -l 2>/dev/null) )); then
                report_issue "WARNING" "Memory" "High active anonymous memory ratio: $(echo "$anon_ratio * 100" | bc -l | cut -d. -f1)%" "Possible memory leak or high memory pressure" || status=1
            fi
            
            log_debug "Active/Inactive anon ratio: $anon_ratio"
        fi
    fi
    
    return $status
}

check_memory_health