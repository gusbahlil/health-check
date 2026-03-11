#!/bin/bash

declare -A ISSUES
ISSUE_COUNT=0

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
    
    # Always use [XXX] format for console output
    echo "[$severity] $component: $message"
    if [[ -n "$recommendation" ]]; then
        echo "  → Recommendation: $recommendation"
    fi
    
    # Still store in ISSUES array for internal processing/alerting
    if [[ "${OUTPUT_JSON:-false}" == true ]]; then
        ISSUES[$ISSUE_COUNT]="{\"severity\":\"$severity\",\"component\":\"$component\",\"message\":\"$message\",\"recommendation\":\"$recommendation\",\"timestamp\":\"$(date -Iseconds)\"}"
    fi
    
    ((ISSUE_COUNT++))
    return 1
}

output_json() {
    # Function deprecated - now using consistent [XXX] format via report_issue
    # JSON output only used internally for alerting system integration
    return 0
}

check_threshold() {
    local current="$1"
    local warning="$2"
    local critical="$3"
    local component="$4"
    local metric="$5"
    local unit="${6:-%}"
    
    if (( $(echo "$current >= $critical" | bc -l) )); then
        report_issue "CRITICAL" "$component" "$metric is ${current}${unit} (threshold: ${critical}${unit})" "Immediate attention required"
        return 2
    elif (( $(echo "$current >= $warning" | bc -l) )); then
        report_issue "WARNING" "$component" "$metric is ${current}${unit} (threshold: ${warning}${unit})" "Monitor closely"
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
    
    if [[ ! -r "$logfile" ]]; then
        log_debug "Cannot read log file: $logfile"
        return 0
    fi
    
    local since_time=$(date -d "$hours hours ago" "+%b %d %H:%M")
    local matches
    
    matches=$(grep -E "$pattern" "$logfile" 2>/dev/null | tail -20 | wc -l)
    
    if [[ $matches -gt 0 ]]; then
        report_issue "WARNING" "$component" "Found $matches recent log entries matching pattern: $pattern" "Check system logs for details"
        return 1
    fi
    
    return 0
}

trap 'output_json' EXIT