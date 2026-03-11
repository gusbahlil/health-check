#!/bin/bash

ALERT_STATE_FILE="${SCRIPT_DIR:-/tmp}/alert_state.json"
ALERT_LOG_FILE="${SCRIPT_DIR:-/tmp}/alerts.log"

load_alert_state() {
    if [[ -f "$ALERT_STATE_FILE" ]]; then
        cat "$ALERT_STATE_FILE" 2>/dev/null || echo '{}'
    else
        echo '{}'
    fi
}

save_alert_state() {
    local state="$1"
    echo "$state" > "$ALERT_STATE_FILE"
}

log_alert() {
    local level="$1"
    local message="$2"
    local timestamp=$(date '+%Y-%m-%d %H:%M:%S')
    
    echo "[$timestamp] [$level] $message" >> "$ALERT_LOG_FILE"
}

check_alert_cooldown() {
    local alert_key="$1"
    local cooldown_minutes="${2:-15}"
    
    if ! command -v jq &> /dev/null; then
        log_debug "jq not available, skipping cooldown check"
        return 0
    fi
    
    local state
    state=$(load_alert_state)
    
    local last_alert_time
    last_alert_time=$(echo "$state" | jq -r ".\"$alert_key\" // 0" 2>/dev/null || echo "0")
    
    local current_time
    current_time=$(date +%s)
    local cooldown_seconds=$((cooldown_minutes * 60))
    
    if [[ $((current_time - last_alert_time)) -lt $cooldown_seconds ]]; then
        log_debug "Alert $alert_key is in cooldown period"
        return 1
    fi
    
    return 0
}

update_alert_state() {
    local alert_key="$1"
    
    if ! command -v jq &> /dev/null; then
        log_debug "jq not available, skipping alert state update"
        return 0
    fi
    
    local state
    state=$(load_alert_state)
    
    local current_time
    current_time=$(date +%s)
    
    local updated_state
    updated_state=$(echo "$state" | jq -c ".\"$alert_key\" = $current_time" 2>/dev/null || echo '{}')
    
    save_alert_state "$updated_state"
}

send_telegram_alert() {
    local message="$1"
    local bot_token="${TELEGRAM_BOT_TOKEN:-}"
    local chat_id="${TELEGRAM_CHAT_ID:-}"
    
    if [[ -z "$bot_token" || -z "$chat_id" ]]; then
        log_debug "Telegram credentials not configured"
        return 1
    fi
    
    if ! command -v curl &> /dev/null; then
        log_debug "curl not available for Telegram alerts"
        return 1
    fi
    
    local url="https://api.telegram.org/bot${bot_token}/sendMessage"
    local response
    
    response=$(curl -s -X POST "$url" \
        -H "Content-Type: application/json" \
        -d "{\"chat_id\":\"$chat_id\",\"text\":\"$message\",\"parse_mode\":\"Markdown\"}" 2>/dev/null)
    
    if echo "$response" | grep -q '"ok":true'; then
        log_debug "Telegram alert sent successfully"
        return 0
    else
        log_debug "Failed to send Telegram alert: $response"
        return 1
    fi
}

send_zulip_alert() {
    local message="$1"
    local zulip_url="${ZULIP_URL:-}"
    local bot_email="${ZULIP_BOT_EMAIL:-}"
    local bot_token="${ZULIP_BOT_TOKEN:-}"
    local stream_id="${ZULIP_STREAM_ID:-}"
    local topic="${ZULIP_TOPIC:-Health Monitor Alert}"
    
    if [[ -z "$zulip_url" || -z "$bot_email" || -z "$bot_token" || -z "$stream_id" ]]; then
        log_debug "Zulip credentials not configured"
        return 1
    fi
    
    if ! command -v curl &> /dev/null; then
        log_debug "curl not available for Zulip alerts"
        return 1
    fi
    
    local response
    response=$(curl -s -X POST "$zulip_url" \
        -u "$bot_email:$bot_token" \
        -d "type=stream" \
        -d "to=$stream_id" \
        -d "topic=$topic" \
        -d "content=$message" 2>/dev/null)
    
    if echo "$response" | grep -q '"result":"success"'; then
        log_debug "Zulip alert sent successfully"
        return 0
    else
        log_debug "Failed to send Zulip alert: $response"
        return 1
    fi
}

format_layered_alert_message() {
    local alert_level="$1"
    local hostname="${2:-$(hostname)}"
    local layer="${3:-unknown}"
    local issues_summary="$4"
    local details="$5"
    
    cat << EOF
🚨 Layered Health Monitor Alert 🚨

**Host**: \`$hostname\`
**Time**: \`$(date '+%Y-%m-%d %H:%M:%S %Z')\`
**Layer**: $layer
**Level**: **$alert_level**

**Summary**: $issues_summary

**Details**:
$details

---
Layered Health Monitoring v2.0
EOF
}

send_layered_alert() {
    local alert_level="$1"
    local layer="$2"
    local issues_summary="$3"
    local details="$4"
    local alert_methods="${ALERT_METHODS:-telegram,zulip}"
    local alert_cooldown="${ALERT_COOLDOWN:-15}"
    local hostname
    hostname=$(hostname)
    
    # Create unique alert key based on level and layer
    local alert_key="${layer}_${alert_level}_$(echo "$issues_summary" | sha256sum | cut -c1-8)"
    
    # Check cooldown
    if ! check_alert_cooldown "$alert_key" "$alert_cooldown"; then
        log_debug "Alert $alert_key is in cooldown, skipping"
        return 0
    fi
    
    # Format message
    local message
    message=$(format_layered_alert_message "$alert_level" "$hostname" "$layer" "$issues_summary" "$details")
    
    # Log alert
    log_alert "$alert_level" "Layer $layer: $issues_summary"
    
    # Send to configured channels
    local alert_sent=false
    
    if [[ "$alert_methods" =~ telegram ]]; then
        if send_telegram_alert "$message"; then
            alert_sent=true
            log_debug "Alert sent via Telegram"
        fi
    fi
    
    if [[ "$alert_methods" =~ zulip ]]; then
        if send_zulip_alert "$message"; then
            alert_sent=true
            log_debug "Alert sent via Zulip"
        fi
    fi
    
    if [[ "$alert_methods" =~ log ]] || [[ "$alert_sent" == false ]]; then
        log_alert "$alert_level" "$message"
        log_debug "Alert logged to file"
    fi
    
    # Update alert state
    if [[ "$alert_sent" == true ]]; then
        update_alert_state "$alert_key"
    fi
    
    return 0
}

process_layer_alerts() {
    local layer="$1"
    local enable_alerts="${ENABLE_ALERTS:-false}"
    local alert_on_warning_only="${ALERT_ON_WARNING_ONLY:-true}"
    
    if [[ "$enable_alerts" != "true" ]]; then
        log_debug "Alerts disabled for layer $layer"
        return 0
    fi
    
    if [[ $ISSUE_COUNT -eq 0 ]]; then
        log_debug "No issues found for layer $layer, no alerts needed"
        return 0
    fi
    
    # Count issues by severity
    local critical_count=0
    local warning_count=0
    local info_count=0
    
    for ((i=0; i<ISSUE_COUNT; i++)); do
        local issue="${ISSUES[$i]}"
        if echo "$issue" | grep -q '"severity":"CRITICAL"'; then
            ((critical_count++))
        elif echo "$issue" | grep -q '"severity":"WARNING"'; then
            ((warning_count++))
        else
            ((info_count++))
        fi
    done
    
    # Determine alert level
    local alert_level=""
    local should_alert=false
    
    if [[ $critical_count -gt 0 ]]; then
        alert_level="CRITICAL"
        should_alert=true
    elif [[ $warning_count -gt 0 ]]; then
        alert_level="WARNING"
        if [[ "$alert_on_warning_only" == "true" ]]; then
            should_alert=true
        fi
    fi
    
    if [[ "$should_alert" != "true" ]]; then
        log_debug "Alert conditions not met for layer $layer"
        return 0
    fi
    
    # Build summary and details
    local issues_summary=""
    local details=""
    
    if [[ $critical_count -gt 0 && $warning_count -gt 0 ]]; then
        issues_summary="Layer $layer has $critical_count CRITICAL and $warning_count WARNING issues"
    elif [[ $critical_count -gt 0 ]]; then
        issues_summary="Layer $layer has $critical_count CRITICAL issues"
    elif [[ $warning_count -gt 0 ]]; then
        issues_summary="Layer $layer has $warning_count WARNING issues"
    fi
    
    # Build details from recent issues (limit to 5 most recent)
    local detail_count=0
    for ((i=$((ISSUE_COUNT-1)); i>=0 && detail_count<5; i--)); do
        local issue="${ISSUES[$i]}"
        if command -v jq &> /dev/null; then
            local severity component message
            severity=$(echo "$issue" | jq -r '.severity' 2>/dev/null || echo "UNKNOWN")
            component=$(echo "$issue" | jq -r '.component' 2>/dev/null || echo "Unknown")
            message=$(echo "$issue" | jq -r '.message' 2>/dev/null || echo "Unknown issue")
            details+="• $severity: $component - $message"$'\n'
            ((detail_count++))
        fi
    done
    
    # Send alert
    send_layered_alert "$alert_level" "Layer $layer" "$issues_summary" "$details"
}

load_alert_config() {
    local config_file="$1"
    
    if [[ ! -f "$config_file" ]]; then
        log_debug "Alert config file not found: $config_file"
        return 1
    fi
    
    # Load alerting configuration from ini file
    while IFS='=' read -r key value; do
        # Skip comments and empty lines
        [[ "$key" =~ ^[[:space:]]*# ]] && continue
        [[ -z "$key" ]] && continue
        
        # Remove section headers
        [[ "$key" =~ ^\[[[:space:]]*alerts[[:space:]]*\]$ ]] && continue
        
        # Clean up key and value
        key=$(echo "$key" | sed 's/^[[:space:]]*//;s/[[:space:]]*$//')
        value=$(echo "$value" | sed 's/^[[:space:]]*//;s/[[:space:]]*$//')
        
        # Export as environment variable
        case "$key" in
            enable_alerts) export ENABLE_ALERTS="$value" ;;
            alert_methods) export ALERT_METHODS="$value" ;;
            alert_on_warning_only) export ALERT_ON_WARNING_ONLY="$value" ;;
            alert_cooldown) export ALERT_COOLDOWN="$value" ;;
            telegram_bot_token) export TELEGRAM_BOT_TOKEN="$value" ;;
            telegram_chat_id) export TELEGRAM_CHAT_ID="$value" ;;
            zulip_url) export ZULIP_URL="$value" ;;
            zulip_bot_email) export ZULIP_BOT_EMAIL="$value" ;;
            zulip_bot_token) export ZULIP_BOT_TOKEN="$value" ;;
            zulip_stream_id) export ZULIP_STREAM_ID="$value" ;;
            zulip_topic) export ZULIP_TOPIC="$value" ;;
        esac
    done < "$config_file"
}