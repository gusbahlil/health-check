#!/bin/bash

declare -a ISSUES
ISSUE_COUNT=0
JSON_LAYERS=()

log_debug() {
    if [[ "${DEBUG:-false}" == true ]]; then
        echo "[DEBUG] $(date '+%Y-%m-%d %H:%M:%S') $*" >&2
    fi
}

log_verbose() {
    if [[ "${VERBOSE:-false}" == true ]]; then
        echo "[INFO] $*" >&2
    fi
}

log_info() {
    echo "[INFO] $*" >&2
}

log_warning() {
    echo "[WARNING] $*" >&2
}

log_error() {
    echo "[ERROR] $*" >&2
}

report_issue() {
    local severity="$1"
    local component="$2"
    local message="$3" 
    local recommendation="${4:-}"
    local layer="${5:-unknown}"
    
    # Always use [XXX] format for console output
    echo "[$severity] $component: $message"
    if [[ -n "$recommendation" ]]; then
        echo "  → Recommendation: $recommendation"
    fi
    
    # Still store in ISSUES array for alerting system integration
    ISSUES[$ISSUE_COUNT]="{\"layer\":\"$layer\",\"severity\":\"$severity\",\"component\":\"$component\",\"message\":\"$message\",\"recommendation\":\"$recommendation\",\"timestamp\":\"$(date -Iseconds)\"}"
    
    ((ISSUE_COUNT++))
    return 1
}

init_json_output() {
    if [[ "${OUTPUT_JSON:-false}" == true ]]; then
        log_debug "Initializing JSON output"
        ISSUE_COUNT=0
        ISSUES=()
    fi
}

finalize_json_output() {
    # Function deprecated - JSON console output removed
    # JSON data still collected internally for alerting system
    log_debug "JSON output disabled - using [XXX] format only"
    return 0
}

check_threshold() {
    local current="$1"
    local warning="$2"
    local critical="$3"
    local component="$4"
    local metric="$5"
    local unit="${6:-%}"
    local layer="${7:-layer0}"
    
    if (( $(echo "$current >= $critical" | bc -l) )); then
        report_issue "CRITICAL" "$component" "$metric is ${current}${unit} (threshold: ${critical}${unit})" "Immediate attention required" "$layer"
        return 2
    elif (( $(echo "$current >= $warning" | bc -l) )); then
        report_issue "WARNING" "$component" "$metric is ${current}${unit} (threshold: ${warning}${unit})" "Monitor closely" "$layer"
        return 1
    fi
    
    return 0
}

get_cpu_count() {
    nproc
}

get_uptime_seconds() {
    awk '{print int($1)}' /proc/uptime
}

check_command() {
    local cmd="$1"
    if ! command -v "$cmd" &> /dev/null; then
        log_debug "Command not found: $cmd"
        return 1
    fi
    return 0
}

parse_percentage() {
    local value="$1"
    echo "$value" | sed 's/%//g'
}

convert_to_mb() {
    local value="$1"
    local unit="$2"
    
    case "$unit" in
        "kB"|"K")
            echo "scale=2; $value / 1024" | bc -l
            ;;
        "MB"|"M")
            echo "$value"
            ;;
        "GB"|"G")
            echo "scale=2; $value * 1024" | bc -l
            ;;
        "TB"|"T")
            echo "scale=2; $value * 1024 * 1024" | bc -l
            ;;
        *)
            echo "scale=2; $value / 1024 / 1024" | bc -l
            ;;
    esac
}

is_excluded_filesystem() {
    local fs_type="$1"
    local exclude_list="${EXCLUDE_FILESYSTEMS:-tmpfs devtmpfs sysfs proc}"
    
    for excluded in $exclude_list; do
        if [[ "$fs_type" == "$excluded" ]]; then
            return 0
        fi
    done
    return 1
}

is_excluded_mount_point() {
    local mount_point="$1"
    local exclude_list="${EXCLUDE_MOUNT_POINTS:-/dev /proc /sys /run}"
    
    for excluded in $exclude_list; do
        if [[ "$mount_point" == "$excluded"* ]]; then
            return 0
        fi
    done
    return 1
}

check_recent_pattern() {
    local logfile="$1"
    local pattern="$2"
    local hours="${3:-1}"
    local component="$4"
    local layer="${5:-layer0}"
    
    if [[ ! -r "$logfile" ]]; then
        log_debug "Cannot read log file: $logfile"
        return 0
    fi
    
    local since_time=$(date -d "$hours hours ago" "+%b %d %H:%M")
    local matches
    
    matches=$(grep -E "$pattern" "$logfile" 2>/dev/null | tail -20 | wc -l)
    
    if [[ $matches -gt 0 ]]; then
        report_issue "WARNING" "$component" "Found $matches recent log entries matching pattern: $pattern" "Check system logs for details" "$layer"
        return 1
    fi
    
    return 0
}

get_k8s_kubectl() {
    local kubectl_cmd=""
    
    if check_command "k0s"; then
        kubectl_cmd="sudo k0s kubectl"
    elif check_command "kubectl"; then
        kubectl_cmd="kubectl"
    else
        log_error "Neither k0s nor kubectl command found"
        return 1
    fi
    
    echo "$kubectl_cmd"
}

k8s_api_call() {
    local endpoint="$1"
    local kubectl_cmd
    
    if ! kubectl_cmd=$(get_k8s_kubectl); then
        return 1
    fi
    
    $kubectl_cmd get --raw "$endpoint" 2>/dev/null || return 1
}

k8s_get_resource() {
    local resource="$1"
    local namespace="${2:-}"
    local output_format="${3:-json}"
    local kubectl_cmd
    
    if ! kubectl_cmd=$(get_k8s_kubectl); then
        return 1
    fi
    
    local cmd="$kubectl_cmd get $resource"
    if [[ -n "$namespace" ]]; then
        cmd="$cmd -n $namespace"
    fi
    cmd="$cmd -o $output_format"
    
    $cmd 2>/dev/null || return 1
}

parse_k8s_age() {
    local age_str="$1"
    local age_seconds=0
    
    if [[ "$age_str" =~ ^([0-9]+)d ]]; then
        ((age_seconds += ${BASH_REMATCH[1]} * 86400))
    fi
    
    if [[ "$age_str" =~ ([0-9]+)h ]]; then
        ((age_seconds += ${BASH_REMATCH[1]} * 3600))
    fi
    
    if [[ "$age_str" =~ ([0-9]+)m ]]; then
        ((age_seconds += ${BASH_REMATCH[1]} * 60))
    fi
    
    if [[ "$age_str" =~ ([0-9]+)s ]]; then
        ((age_seconds += ${BASH_REMATCH[1]}))
    fi
    
    echo "$age_seconds"
}

check_certificate_expiry() {
    local cert_file="$1"
    local warning_days="${2:-30}"
    local component="$3"
    local layer="${4:-layer1}"
    
    if [[ ! -f "$cert_file" ]]; then
        log_debug "Certificate file not found: $cert_file"
        return 0
    fi
    
    if ! check_command "openssl"; then
        log_debug "OpenSSL not available for certificate checking"
        return 0
    fi
    
    local expiry_date
    expiry_date=$(openssl x509 -in "$cert_file" -noout -enddate 2>/dev/null | cut -d= -f2)
    
    if [[ -z "$expiry_date" ]]; then
        log_debug "Could not parse certificate expiry date"
        return 0
    fi
    
    local expiry_epoch
    expiry_epoch=$(date -d "$expiry_date" +%s 2>/dev/null || echo "0")
    local current_epoch
    current_epoch=$(date +%s)
    local days_until_expiry
    days_until_expiry=$(( (expiry_epoch - current_epoch) / 86400 ))
    
    if [[ $days_until_expiry -lt 7 ]]; then
        report_issue "CRITICAL" "$component" "Certificate expires in $days_until_expiry days" "Renew certificate immediately" "$layer"
        return 2
    elif [[ $days_until_expiry -lt $warning_days ]]; then
        report_issue "WARNING" "$component" "Certificate expires in $days_until_expiry days" "Plan certificate renewal" "$layer"
        return 1
    fi
    
    log_debug "Certificate valid for $days_until_expiry days"
    return 0
}

format_duration() {
    local seconds="$1"
    local days=$((seconds / 86400))
    local hours=$(((seconds % 86400) / 3600))
    local mins=$(((seconds % 3600) / 60))
    local secs=$((seconds % 60))
    
    if [[ $days -gt 0 ]]; then
        echo "${days}d${hours}h${mins}m"
    elif [[ $hours -gt 0 ]]; then
        echo "${hours}h${mins}m"
    elif [[ $mins -gt 0 ]]; then
        echo "${mins}m${secs}s"
    else
        echo "${secs}s"
    fi
}

trap 'finalize_json_output' EXIT