#!/bin/bash

check_cpu_health() {
    log_debug "Starting CPU health checks..."
    local status=0
    
    check_load_average || status=1
    check_cpu_utilization || status=1
    check_per_core_usage || status=1
    check_iowait || status=1
    check_interrupt_rate || status=1
    check_cpu_throttling || status=1
    
    return $status
}

check_load_average() {
    log_debug "Checking load average..."
    
    local cpu_count
    cpu_count=$(get_cpu_count)
    
    local load_1min load_5min load_15min
    read load_1min load_5min load_15min _ < /proc/loadavg
    
    local warning_threshold critical_threshold
    warning_threshold=$(echo "$cpu_count * ${LOAD_WARNING_MULTIPLIER:-1.5}" | bc -l)
    critical_threshold=$(echo "$cpu_count * ${LOAD_CRITICAL_MULTIPLIER:-2.0}" | bc -l)
    
    log_debug "Load averages: 1min=$load_1min 5min=$load_5min 15min=$load_15min (CPU count: $cpu_count)"
    
    local status=0
    
    check_threshold "$load_1min" "$warning_threshold" "$critical_threshold" "CPU" "Load average (1min)" "" || status=1
    check_threshold "$load_5min" "$warning_threshold" "$critical_threshold" "CPU" "Load average (5min)" "" || status=1
    check_threshold "$load_15min" "$warning_threshold" "$critical_threshold" "CPU" "Load average (15min)" "" || status=1
    
    return $status
}

check_cpu_utilization() {
    log_debug "Checking overall CPU utilization..."
    
    if ! check_command "vmstat"; then
        log_debug "vmstat not available, skipping CPU utilization check"
        return 0
    fi
    
    local cpu_idle
    cpu_idle=$(vmstat 1 2 | tail -1 | awk '{print $(NF-2)}')
    
    local cpu_usage
    cpu_usage=$((100 - cpu_idle))
    
    log_debug "CPU utilization: ${cpu_usage}%"
    
    check_threshold "$cpu_usage" "${CPU_WARNING_THRESHOLD:-60}" "${CPU_CRITICAL_THRESHOLD:-75}" "CPU" "Utilization"
}

check_per_core_usage() {
    log_debug "Checking per-core CPU usage..."
    
    if [[ ! -r /proc/stat ]]; then
        log_debug "/proc/stat not readable, skipping per-core check"
        return 0
    fi
    
    local status=0
    local core_count=0
    
    while IFS= read -r line; do
        if [[ $line =~ ^cpu[0-9]+ ]]; then
            local core_id
            core_id=$(echo "$line" | awk '{print $1}' | sed 's/cpu//')
            
            local idle_time
            idle_time=$(echo "$line" | awk '{print $5}')
            local total_time
            total_time=$(echo "$line" | awk '{for(i=2;i<=NF;i++) sum+=$i} END {print sum}')
            
            if [[ $total_time -gt 0 ]]; then
                local usage
                usage=$(echo "scale=1; 100 * (1 - $idle_time / $total_time)" | bc -l)
                
                log_debug "Core $core_id usage: ${usage}%"
                
                if (( $(echo "$usage >= ${CPU_CRITICAL_THRESHOLD:-75}" | bc -l) )); then
                    report_issue "CRITICAL" "CPU" "Core $core_id usage is ${usage}%" "Check for CPU-intensive processes on this core" || status=1
                elif (( $(echo "$usage >= ${CPU_WARNING_THRESHOLD:-60}" | bc -l) )); then
                    report_issue "WARNING" "CPU" "Core $core_id usage is ${usage}%" "Monitor core-specific load" || status=1
                fi
            fi
            
            ((core_count++))
        fi
    done < /proc/stat
    
    log_debug "Checked $core_count CPU cores"
    return $status
}

check_iowait() {
    log_debug "Checking I/O wait..."
    
    if ! check_command "vmstat"; then
        log_debug "vmstat not available, skipping I/O wait check"
        return 0
    fi
    
    local iowait
    iowait=$(vmstat 1 2 | tail -1 | awk '{print $(NF-1)}')
    
    log_debug "I/O wait: ${iowait}%"
    
    check_threshold "$iowait" "${IOWAIT_WARNING_THRESHOLD:-20}" "${IOWAIT_CRITICAL_THRESHOLD:-40}" "CPU" "I/O wait"
}

check_interrupt_rate() {
    log_debug "Checking interrupt rate..."
    
    if [[ ! -r /proc/interrupts ]]; then
        log_debug "/proc/interrupts not readable, skipping interrupt check"
        return 0
    fi
    
    local total_interrupts
    total_interrupts=$(grep -E "^ *[0-9]+:" /proc/interrupts | awk '{for(i=2;i<=NF-2;i++) sum+=$i} END {print sum}')
    
    sleep 1
    
    local total_interrupts_after
    total_interrupts_after=$(grep -E "^ *[0-9]+:" /proc/interrupts | awk '{for(i=2;i<=NF-2;i++) sum+=$i} END {print sum}')
    
    local interrupt_rate
    interrupt_rate=$((total_interrupts_after - total_interrupts))
    
    local cpu_count
    cpu_count=$(get_cpu_count)
    local rate_per_cpu
    rate_per_cpu=$((interrupt_rate / cpu_count))
    
    log_debug "Interrupt rate: $interrupt_rate/sec (${rate_per_cpu}/sec per CPU)"
    
    if [[ $rate_per_cpu -gt 10000 ]]; then
        report_issue "CRITICAL" "CPU" "High interrupt rate: $interrupt_rate/sec" "Check for hardware issues or driver problems"
        return 1
    elif [[ $rate_per_cpu -gt 5000 ]]; then
        report_issue "WARNING" "CPU" "Elevated interrupt rate: $interrupt_rate/sec" "Monitor interrupt sources"
        return 1
    fi
    
    return 0
}

check_cpu_throttling() {
    log_debug "Checking CPU throttling..."
    
    if [[ ! -d /sys/devices/system/cpu ]]; then
        log_debug "CPU thermal info not available, skipping throttling check"
        return 0
    fi
    
    local status=0
    local throttle_count=0
    
    for cpudir in /sys/devices/system/cpu/cpu[0-9]*; do
        if [[ -r "$cpudir/thermal_throttle/core_throttle_count" ]]; then
            local count
            count=$(cat "$cpudir/thermal_throttle/core_throttle_count" 2>/dev/null || echo "0")
            
            if [[ $count -gt 0 ]]; then
                local cpu_id
                cpu_id=$(basename "$cpudir")
                report_issue "WARNING" "CPU" "$cpu_id has been thermally throttled $count times" "Check cooling system and CPU temperature" || status=1
                ((throttle_count += count))
            fi
        fi
    done
    
    if [[ $throttle_count -gt 10 ]]; then
        report_issue "CRITICAL" "CPU" "Total thermal throttling events: $throttle_count" "Immediate cooling system inspection required" || status=1
    fi
    
    return $status
}

check_cpu_health