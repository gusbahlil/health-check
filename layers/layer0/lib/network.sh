#!/bin/bash

check_network_health() {
    log_debug "Starting network health checks..."
    local status=0
    
    check_network_interfaces || status=1
    check_packet_drops || status=1
    check_network_errors || status=1
    check_connection_limits || status=1
    
    return $status
}

check_network_interfaces() {
    log_debug "Checking network interface status..."
    
    local status=0
    local interfaces_to_check="${NETWORK_INTERFACES_TO_CHECK:-}"
    
    if [[ -z "$interfaces_to_check" ]]; then
        interfaces_to_check=$(ip link show | grep -E "^[0-9]+: (eth|ens|enp|wl)" | awk -F': ' '{print $2}' | awk '{print $1}')
    fi
    
    if [[ -z "$interfaces_to_check" ]]; then
        log_debug "No network interfaces found to check"
        return 0
    fi
    
    for interface in $interfaces_to_check; do
        if ! ip link show "$interface" &>/dev/null; then
            log_debug "Interface $interface not found, skipping"
            continue
        fi
        
        local interface_state
        interface_state=$(ip link show "$interface" | grep -oE "state [A-Z]+" | awk '{print $2}')
        
        if [[ "$interface_state" != "UP" ]]; then
            report_issue "WARNING" "Network" "Interface $interface is $interface_state" "Check network interface configuration" || status=1
        else
            log_debug "Interface $interface is UP"
        fi
        
        if ip addr show "$interface" | grep -q "inet "; then
            log_debug "Interface $interface has IP address"
        else
            report_issue "WARNING" "Network" "Interface $interface has no IP address" "Check network configuration" || status=1
        fi
    done
    
    return $status
}

check_packet_drops() {
    log_debug "Checking for packet drops..."
    
    local status=0
    local interfaces
    interfaces=$(cat /proc/net/dev | tail -n +3 | awk -F: '{print $1}' | tr -d ' ' | grep -E "^(eth|ens|enp|wl)")
    
    for interface in $interfaces; do
        if [[ ! -r /sys/class/net/$interface/statistics/rx_dropped ]] || [[ ! -r /sys/class/net/$interface/statistics/tx_dropped ]]; then
            continue
        fi
        
        local rx_dropped tx_dropped rx_packets tx_packets
        rx_dropped=$(cat "/sys/class/net/$interface/statistics/rx_dropped" 2>/dev/null || echo "0")
        tx_dropped=$(cat "/sys/class/net/$interface/statistics/tx_dropped" 2>/dev/null || echo "0")
        rx_packets=$(cat "/sys/class/net/$interface/statistics/rx_packets" 2>/dev/null || echo "0")
        tx_packets=$(cat "/sys/class/net/$interface/statistics/tx_packets" 2>/dev/null || echo "0")
        
        local total_packets=$((rx_packets + tx_packets))
        local total_dropped=$((rx_dropped + tx_dropped))
        
        if [[ $total_packets -gt 1000 && $total_dropped -gt 0 ]]; then
            local drop_percentage
            drop_percentage=$(echo "scale=3; 100 * $total_dropped / $total_packets" | bc -l)
            
            log_debug "Interface $interface: ${total_dropped} drops out of ${total_packets} packets (${drop_percentage}%)"
            
            if (( $(echo "$drop_percentage >= ${NETWORK_DROP_CRITICAL_THRESHOLD:-5}" | bc -l) )); then
                report_issue "CRITICAL" "Network" "High packet drop rate on $interface: ${drop_percentage}% ($total_dropped drops)" "Network performance severely degraded - investigate immediately" || status=1
            elif (( $(echo "$drop_percentage >= ${NETWORK_DROP_WARNING_THRESHOLD:-1}" | bc -l) )); then
                report_issue "WARNING" "Network" "Packet drops detected on $interface: ${drop_percentage}% ($total_dropped drops)" "Monitor network performance" || status=1
            fi
        fi
    done
    
    return $status
}

check_network_errors() {
    log_debug "Checking for network errors and CRC errors..."
    
    local status=0
    
    while read -r interface rx_bytes rx_packets rx_errs rx_drop rx_fifo rx_frame rx_compressed rx_multicast tx_bytes tx_packets tx_errs tx_drop tx_fifo tx_colls tx_carrier tx_compressed; do
        if [[ "$interface" == "Inter-|" ]] || [[ "$interface" == "face" ]] || [[ "$interface" =~ ^lo: ]]; then
            continue
        fi
        
        interface=$(echo "$interface" | tr -d ':')
        
        if [[ ! "$interface" =~ ^(eth|ens|enp|wl) ]]; then
            continue
        fi
        
        local total_errors=$((rx_errs + tx_errs))
        local total_packets=$((rx_packets + tx_packets))
        
        log_debug "Interface $interface: RX errors=$rx_errs, TX errors=$tx_errs, RX frames=$rx_frame, TX carrier=$tx_carrier"
        
        if [[ $total_packets -gt 1000 && $total_errors -gt 0 ]]; then
            local error_percentage
            error_percentage=$(echo "scale=3; 100 * $total_errors / $total_packets" | bc -l)
            
            if (( $(echo "$error_percentage >= ${NETWORK_ERROR_CRITICAL_THRESHOLD:-10}" | bc -l) )); then
                report_issue "CRITICAL" "Network" "High error rate on $interface: ${error_percentage}% ($total_errors errors)" "Network hardware or cable issues - replace components" || status=1
            elif (( $(echo "$error_percentage >= ${NETWORK_ERROR_WARNING_THRESHOLD:-1}" | bc -l) )); then
                report_issue "WARNING" "Network" "Network errors on $interface: ${error_percentage}% ($total_errors errors)" "Check network cables and hardware" || status=1
            fi
        fi
        
        if [[ $rx_frame -gt 100 ]]; then
            report_issue "WARNING" "Network" "Frame errors on $interface: $rx_frame" "Possible physical layer issues - check cables" || status=1
        fi
        
        if [[ $tx_carrier -gt 100 ]]; then
            report_issue "WARNING" "Network" "Carrier errors on $interface: $tx_carrier" "Network connectivity issues - check link status" || status=1
        fi
        
        if [[ $tx_colls -gt 1000 ]]; then
            report_issue "WARNING" "Network" "High collision count on $interface: $tx_colls" "Network contention issues - check for duplex mismatch" || status=1
        fi
        
    done < /proc/net/dev
    
    check_crc_errors || status=1
    
    return $status
}

check_crc_errors() {
    log_debug "Checking for CRC errors via ethtool..."
    
    if ! check_command "ethtool"; then
        log_debug "ethtool not available, skipping detailed CRC check"
        return 0
    fi
    
    local status=0
    local interfaces
    interfaces=$(ip link show | grep -E "^[0-9]+: (eth|ens|enp)" | awk -F': ' '{print $2}' | awk '{print $1}')
    
    for interface in $interfaces; do
        local ethtool_stats
        ethtool_stats=$(ethtool -S "$interface" 2>/dev/null | grep -iE "(crc|fcs).*error")
        
        if [[ -n "$ethtool_stats" ]]; then
            local crc_errors
            crc_errors=$(echo "$ethtool_stats" | awk '{sum += $NF} END {print sum+0}')
            
            if [[ $crc_errors -gt 0 ]]; then
                if [[ $crc_errors -gt 1000 ]]; then
                    report_issue "CRITICAL" "Network" "High CRC errors on $interface: $crc_errors" "Replace network cable or check hardware" || status=1
                else
                    report_issue "WARNING" "Network" "CRC errors detected on $interface: $crc_errors" "Monitor cable and connection quality" || status=1
                fi
                
                log_debug "CRC errors on $interface: $crc_errors"
            fi
        fi
        
        local link_status
        link_status=$(ethtool "$interface" 2>/dev/null | grep "Link detected:" | awk '{print $3}')
        
        if [[ "$link_status" == "no" ]]; then
            report_issue "WARNING" "Network" "No link detected on $interface" "Check network cable connection" || status=1
        fi
        
        local duplex_speed
        duplex_speed=$(ethtool "$interface" 2>/dev/null | grep -E "(Speed|Duplex):" | tr '\n' ' ')
        log_debug "Interface $interface: $duplex_speed"
        
    done
    
    return $status
}

check_connection_limits() {
    log_debug "Checking connection limits and network resource usage..."
    
    local status=0
    
    if [[ -r /proc/sys/net/core/somaxconn ]]; then
        local somaxconn
        somaxconn=$(cat /proc/sys/net/core/somaxconn)
        
        if [[ $somaxconn -lt 1024 ]]; then
            report_issue "WARNING" "Network" "Low socket listen backlog limit: $somaxconn" "Consider increasing net.core.somaxconn" || status=1
        fi
        
        log_debug "Socket listen backlog limit: $somaxconn"
    fi
    
    if check_command "ss"; then
        local established_connections
        established_connections=$(ss -t state established 2>/dev/null | wc -l)
        
        local listen_sockets
        listen_sockets=$(ss -tl 2>/dev/null | wc -l)
        
        log_debug "Network connections: $established_connections established, $listen_sockets listening"
        
        if [[ $established_connections -gt 10000 ]]; then
            report_issue "WARNING" "Network" "High number of established connections: $established_connections" "Monitor connection usage and timeouts" || status=1
        fi
        
        local time_wait_connections
        time_wait_connections=$(ss -t state time-wait 2>/dev/null | wc -l)
        
        if [[ $time_wait_connections -gt 5000 ]]; then
            report_issue "WARNING" "Network" "High number of TIME_WAIT connections: $time_wait_connections" "Consider adjusting TCP timeout settings" || status=1
        fi
        
        log_debug "TIME_WAIT connections: $time_wait_connections"
    fi
    
    if [[ -r /proc/net/sockstat ]]; then
        local tcp_inuse udp_inuse
        tcp_inuse=$(grep "^TCP:" /proc/net/sockstat | awk '{print $3}')
        udp_inuse=$(grep "^UDP:" /proc/net/sockstat | awk '{print $3}')
        
        log_debug "Sockets in use: TCP=$tcp_inuse, UDP=$udp_inuse"
        
        if [[ $tcp_inuse -gt 20000 ]]; then
            report_issue "WARNING" "Network" "High TCP socket usage: $tcp_inuse" "Monitor socket resource consumption" || status=1
        fi
    fi
    
    return $status
}

check_network_health