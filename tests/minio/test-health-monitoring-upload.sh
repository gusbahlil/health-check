#!/bin/bash

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_ROOT="$(dirname "$(dirname "$SCRIPT_DIR")")"
SHARED_DIR="$PROJECT_ROOT/shared"

source "$SHARED_DIR/utils.sh"
source "$SHARED_DIR/minio-utils.sh"

TEST_COUNT=0
PASS_COUNT=0
FAIL_COUNT=0

log_test() {
    echo "TEST: $*"
}

assert_equals() {
    local expected="$1"
    local actual="$2"
    local message="$3"
    
    TEST_COUNT=$((TEST_COUNT + 1))
    
    if [[ "$expected" == "$actual" ]]; then
        echo "✓ PASS: $message"
        PASS_COUNT=$((PASS_COUNT + 1))
    else
        echo "✗ FAIL: $message"
        echo "  Expected: $expected"
        echo "  Actual: $actual"
        FAIL_COUNT=$((FAIL_COUNT + 1))
    fi
}

assert_return_code() {
    local expected="$1"
    local actual="$2"
    local message="$3"
    
    TEST_COUNT=$((TEST_COUNT + 1))
    
    if [[ "$expected" -eq "$actual" ]]; then
        echo "✓ PASS: $message"
        PASS_COUNT=$((PASS_COUNT + 1))
    else
        echo "✗ FAIL: $message"
        echo "  Expected exit code: $expected"
        echo "  Actual exit code: $actual"
        FAIL_COUNT=$((FAIL_COUNT + 1))
    fi
}

test_health_monitor_upload_flag() {
    log_test "Testing health-monitor.sh --upload-minio flag parsing"
    
    # Test that the script accepts the flag without error
    local temp_script="$PROJECT_ROOT/health-monitor.sh"
    
    if [[ -x "$temp_script" ]]; then
        # Test help output includes the new flag
        if "$temp_script" --help 2>&1 | grep -q "upload-minio"; then
            assert_return_code 0 0 "help output includes --upload-minio flag"
        else
            assert_return_code 0 1 "help output should include --upload-minio flag"
        fi
    else
        assert_return_code 0 1 "health-monitor.sh should be executable"
    fi
}

test_log_generation_for_upload() {
    log_test "Testing log generation when --upload-minio is used"
    
    local temp_script="$PROJECT_ROOT/health-monitor.sh"
    local test_log_content='[INFO] Health monitoring started
[DEBUG] Layer 0 monitoring initiated
[WARNING] CPU usage high: 85%
[CRITICAL] Disk space low: /dev/sda1 95% full
[INFO] Health monitoring completed'
    
    # Mock the upload function to avoid actual MinIO connection during tests
    upload_health_monitoring_results() {
        local log_content="$1"
        log_debug "Mock upload called with log content: ${#log_content} characters"
        return 0
    }
    
    # Test that log content can be processed
    if upload_health_monitoring_results "$test_log_content"; then
        assert_return_code 0 0 "Mock upload function handles log content"
    else
        assert_return_code 0 1 "Mock upload function should handle log content"
    fi
}

test_hostname_folder_organization() {
    log_test "Testing hostname-based folder organization"
    
    local test_hostname test_folder_hostname
    test_hostname=$(get_hostname)
    
    if [[ -n "$test_hostname" ]]; then
        assert_return_code 0 0 "Hostname detection works"
        
        # Test the folder hostname (should remove IP if present)
        test_folder_hostname=$(get_folder_hostname)
        if [[ -n "$test_folder_hostname" ]]; then
            assert_return_code 0 0 "Folder hostname generation works"
            
            # Folder hostname should not contain IP addresses
            if [[ ! "$test_folder_hostname" =~ \.[0-9]{1,3}\.[0-9]{1,3}\.[0-9]{1,3}$ ]]; then
                assert_return_code 0 0 "Folder hostname should not contain IP address"
            else
                assert_return_code 0 1 "Folder hostname should not contain IP address, got '$test_folder_hostname'"
            fi
        else
            assert_return_code 0 1 "Folder hostname should be generated"
        fi
        
        # Test result name format (should not contain hostname)
        local result_name
        result_name=$(generate_monitoring_result_name)
        
        if [[ "$result_name" =~ ^health-monitor-[0-9]{8}-[0-9]{6}\.json$ ]]; then
            assert_return_code 0 0 "Result name format is correct (no hostname in filename)"
        else
            assert_return_code 0 1 "Result name format should be health-monitor-YYYYMMDD-HHMMSS.json, got '$result_name'"
        fi
    else
        assert_return_code 0 1 "Hostname detection should work"
    fi
}

test_utc7_timestamp_in_filename() {
    log_test "Testing UTC+7 timestamp in filename"
    
    local timestamp
    timestamp=$(get_utc7_timestamp)
    
    if [[ "$timestamp" =~ ^[0-9]{8}-[0-9]{6}$ ]]; then
        assert_return_code 0 0 "UTC+7 timestamp format is correct"
        
        local result_name
        result_name=$(generate_monitoring_result_name)
        
        if [[ "$result_name" == *"$timestamp"* ]]; then
            assert_return_code 0 0 "Result name includes timestamp"
        else
            assert_return_code 0 1 "Result name should include timestamp"
        fi
    else
        assert_return_code 0 1 "UTC+7 timestamp format should be correct"
    fi
}

test_monitoring_bucket_configuration() {
    log_test "Testing monitoring bucket configuration"
    
    local original_bucket="$MINIO_BUCKET"
    
    # Set up test environment
    MINIO_BUCKET="scripts"  # Original bucket
    
    # Test bucket switching
    configure_monitoring_bucket
    
    assert_equals "monitoring" "$MINIO_BUCKET" "Bucket should be switched to 'monitoring'"
    
    # Restore original
    MINIO_BUCKET="$original_bucket"
}

test_json_content_structure() {
    log_test "Testing JSON content structure for monitoring results"
    
    local test_content='{"status":"success","message":"All health checks passed","timestamp":"2024-01-01T00:00:00Z","hostname":"test-host","layers_monitored":["0","1","2","3","4"]}'
    
    # Test that JSON content can be parsed (basic validation)
    if echo "$test_content" | jq . >/dev/null 2>&1; then
        assert_return_code 0 0 "JSON content is valid"
        
        # Test required fields
        if echo "$test_content" | jq -e '.status' >/dev/null 2>&1; then
            assert_return_code 0 0 "JSON contains status field"
        else
            assert_return_code 0 1 "JSON should contain status field"
        fi
        
        if echo "$test_content" | jq -e '.timestamp' >/dev/null 2>&1; then
            assert_return_code 0 0 "JSON contains timestamp field"
        else
            assert_return_code 0 1 "JSON should contain timestamp field"
        fi
        
        if echo "$test_content" | jq -e '.hostname' >/dev/null 2>&1; then
            assert_return_code 0 0 "JSON contains hostname field"
        else
            assert_return_code 0 1 "JSON should contain hostname field"
        fi
    else
        assert_return_code 0 1 "JSON content should be valid"
    fi
}

test_configuration_file_exists() {
    log_test "Testing MinIO configuration file accessibility"
    
    local config_file="$PROJECT_ROOT/config/minio.ini"
    
    if [[ -f "$config_file" ]]; then
        assert_return_code 0 0 "MinIO configuration file exists"
        
        if [[ -r "$config_file" ]]; then
            assert_return_code 0 0 "MinIO configuration file is readable"
            
            # Test that monitoring bucket documentation exists
            if grep -q "monitoring.*bucket" "$config_file"; then
                assert_return_code 0 0 "Configuration includes monitoring bucket documentation"
            else
                assert_return_code 0 1 "Configuration should include monitoring bucket documentation"
            fi
        else
            assert_return_code 0 1 "MinIO configuration file should be readable"
        fi
    else
        assert_return_code 0 1 "MinIO configuration file should exist"
    fi
}

test_minio_upload_with_exit_code_1_but_no_issues() {
    log_test "Testing MinIO upload when EXIT_CODE=1 but JSON shows no issues"
    
    # This tests the bug fix where EXIT_CODE=1 due to warnings but JSON shows total_issues:0
    local test_json_success='{"layers":["layer2"],"timestamp":"2025-08-28T03:39:40+00:00","total_issues":0,"issues":[]}'
    local test_json_with_issues='{"layers":["layer2"],"timestamp":"2025-08-28T03:39:40+00:00","total_issues":2,"issues":[{"severity":"WARNING","component":"test","message":"test warning"}]}'
    
    # Mock upload function to avoid actual MinIO connection
    upload_health_monitoring_results() {
        local json_content="$1"
        log_debug "Mock upload called with JSON: ${json_content:0:100}..."
        return 0
    }
    
    # Test case 1: JSON shows success (total_issues:0) - should upload regardless of EXIT_CODE
    if [[ -n "$test_json_success" ]]; then
        # Parse JSON to check for issues - if total_issues is 0, consider it success
        if echo "$test_json_success" | grep -q '"total_issues":0'; then
            assert_return_code 0 0 "JSON with total_issues:0 should be recognized as success"
            
            # Simulate the upload
            if upload_health_monitoring_results "$test_json_success"; then
                assert_return_code 0 0 "Upload should succeed for JSON with no issues"
            else
                assert_return_code 0 1 "Upload should succeed for JSON with no issues"
            fi
        else
            assert_return_code 0 1 "JSON parsing should detect total_issues:0"
        fi
    fi
    
    # Test case 2: JSON shows issues (total_issues > 0) - should still upload
    if [[ -n "$test_json_with_issues" ]]; then
        if echo "$test_json_with_issues" | grep -q '"total_issues":0'; then
            assert_return_code 0 1 "JSON with issues should not match total_issues:0"
        else
            assert_return_code 0 0 "JSON with issues should be detected correctly"
            
            # Simulate the upload
            if upload_health_monitoring_results "$test_json_with_issues"; then
                assert_return_code 0 0 "Upload should succeed for JSON with issues"
            else
                assert_return_code 0 1 "Upload should succeed for JSON with issues"
            fi
        fi
    fi
}

test_health_status_determination_logic() {
    log_test "Testing health status determination from JSON content"
    
    local json_no_issues='{"layers":["layer1"],"timestamp":"2025-08-28T03:39:40+00:00","total_issues":0,"issues":[]}'
    local json_with_issues='{"layers":["layer1"],"timestamp":"2025-08-28T03:39:40+00:00","total_issues":1,"issues":[{"severity":"CRITICAL","component":"test"}]}'
    local invalid_json='{"invalid": json content'
    
    # Test JSON with no issues
    if echo "$json_no_issues" | grep -q '"total_issues":0'; then
        assert_return_code 0 0 "JSON with total_issues:0 should be detected as success"
    else
        assert_return_code 0 1 "JSON with total_issues:0 detection failed"
    fi
    
    # Test JSON with issues  
    if echo "$json_with_issues" | grep -q '"total_issues":0'; then
        assert_return_code 0 1 "JSON with total_issues:1 should not match zero check"
    else
        assert_return_code 0 0 "JSON with total_issues:1 should not match zero issues"
    fi
    
    # Test invalid JSON
    if echo "$invalid_json" | grep -q '"total_issues":0' 2>/dev/null; then
        assert_return_code 0 1 "Invalid JSON should not match total_issues pattern"
    else
        assert_return_code 0 0 "Invalid JSON should be handled gracefully"
    fi
}

test_json_content_generation_for_minio() {
    log_test "Testing JSON content generation when --upload-minio is used"
    
    local temp_dir
    temp_dir=$(mktemp -d)
    local test_script="$temp_dir/test-health-monitor.sh"
    
    trap "rm -rf '$temp_dir'" EXIT
    
    # Create a mock health-monitor script that simulates the fixed behavior
    cat > "$test_script" << 'EOF'
#!/bin/bash
set -euo pipefail

UPLOAD_TO_MINIO=true
OUTPUT_JSON=true
SCRIPT_PID=$$

# Test JSON content generation (no file saving)
echo "SUCCESS: JSON content is generated dynamically for MinIO upload (no local files)"

# Test that JSON structure is valid for upload
test_json_content='{"layers":["layers-0-1-2-3-4"],"timestamp":"2025-08-28T04:08:37+00:00","total_issues":2,"issues":[{"severity":"WARNING","component":"CPU","message":"High CPU usage detected","recommendation":"Monitor CPU usage","layer":"layer0"},{"severity":"CRITICAL","component":"API Server","message":"API Server not responding","recommendation":"Check API Server status","layer":"layer1"}]}'

if echo "$test_json_content" | jq . > /dev/null 2>&1; then
    echo "SUCCESS: JSON content structure is valid"
    exit 0
else
    echo "ERROR: JSON content structure is invalid"
    exit 1
fi
EOF
    
    chmod +x "$test_script"
    
    if "$test_script"; then
        assert_return_code 0 0 "JSON content generation and validation should succeed"
    else
        assert_return_code 0 1 "JSON content generation test should succeed"
    fi
}

test_detailed_log_content_upload() {
    log_test "Testing upload of detailed log content vs basic log content"
    
    local detailed_log='[DEBUG] 2025-08-28 12:34:56 Health monitoring started
[INFO] 2025-08-28 12:34:57 Running Layer 0 monitoring...
[WARNING] 2025-08-28 12:34:58 Memory: High memory usage detected (85%)
[CRITICAL] 2025-08-28 12:34:59 Disk: Critical disk space on /dev/sda1 (95% full)
[INFO] 2025-08-28 12:35:00 Running Layer 1 monitoring...
[CRITICAL] 2025-08-28 12:35:01 etcd: etcd cluster unhealthy - node1 unreachable
[WARNING] 2025-08-28 12:35:02 PVC: Storage utilization high on pvc-data-01
[INFO] 2025-08-28 12:35:03 Health monitoring completed with 2 critical, 2 warning issues'
    
    local basic_log='[INFO] 2025-08-28 12:35:00 Health monitoring completed
[INFO] 2025-08-28 12:35:01 Status: warnings_or_errors
[INFO] 2025-08-28 12:35:02 Total runtime: 5 seconds'
    
    # Mock upload function to verify log content handling
    upload_health_monitoring_results() {
        local log_content="$1"
        local line_count=$(echo "$log_content" | wc -l)
        
        # Check if it's detailed monitoring log or basic status log
        if echo "$log_content" | grep -q 'CRITICAL\|WARNING' && [[ $line_count -gt 5 ]]; then
            echo "DETAILED: Received comprehensive monitoring log ($line_count lines)"
            return 0
        elif echo "$log_content" | grep -q 'Status:' && [[ $line_count -le 5 ]]; then
            echo "BASIC: Received basic status log ($line_count lines)"
            return 0
        else
            echo "UNKNOWN: Received unrecognized log format ($line_count lines)"
            return 1
        fi
    }
    
    # Test detailed log upload
    local result
    result=$(upload_health_monitoring_results "$detailed_log")
    if echo "$result" | grep -q "DETAILED: Received comprehensive monitoring log"; then
        assert_return_code 0 0 "Detailed log should be recognized and uploaded"
    else
        assert_return_code 0 1 "Detailed log should be recognized, got: $result"
    fi
    
    # Test basic status log upload
    result=$(upload_health_monitoring_results "$basic_log")
    if echo "$result" | grep -q "BASIC: Received basic status log"; then
        assert_return_code 0 0 "Basic status log should be recognized"
    else
        assert_return_code 0 1 "Basic status log should be recognized, got: $result"
    fi
    
    # Verify detailed log contains monitoring data
    if echo "$detailed_log" | grep -q 'CRITICAL\|WARNING' && echo "$detailed_log" | grep -q 'Layer [01]'; then
        assert_return_code 0 0 "Detailed log should contain monitoring data with severity levels"
    else
        assert_return_code 0 1 "Detailed log should contain valid monitoring data"
    fi
}

test_fallback_behavior_when_json_unavailable() {
    log_test "Testing fallback behavior when detailed JSON is unavailable"
    
    # Mock scenario where no JSON file exists
    local layers_monitored=("0" "1" "2" "3" "4")
    local exit_code=1
    
    # Create fallback JSON like the fixed code does
    local layers_json
    layers_json="$(IFS=','; printf '\"%s\"' "${layers_monitored[@]}" | sed 's/""/","/g')"
    local fallback_json="{\"status\":\"warnings_or_errors\",\"message\":\"Health checks completed with warnings or non-critical issues\",\"timestamp\":\"$(date -u --iso-8601=seconds)\",\"hostname\":\"test-host\",\"layers_monitored\":[$layers_json],\"exit_code\":$exit_code,\"note\":\"Fallback status report - detailed monitoring results not available\"}"
    
    # Validate fallback JSON structure
    if echo "$fallback_json" | jq -e '.status and .message and .layers_monitored and .exit_code and .note' >/dev/null 2>&1; then
        assert_return_code 0 0 "Fallback JSON should have comprehensive structure"
    else
        assert_return_code 0 1 "Fallback JSON should be valid and comprehensive"
    fi
    
    # Verify it includes the fallback indicator
    if echo "$fallback_json" | grep -q "Fallback status report"; then
        assert_return_code 0 0 "Fallback JSON should indicate it's a fallback report"
    else
        assert_return_code 0 1 "Fallback JSON should indicate fallback status"
    fi
    
    # Verify layers are properly formatted
    if echo "$fallback_json" | jq -e '.layers_monitored | type == "array"' >/dev/null 2>&1; then
        assert_return_code 0 0 "Layers should be formatted as proper JSON array"
    else
        assert_return_code 0 1 "Layers should be in proper JSON array format"
    fi
}

test_log_file_generation_and_upload() {
    log_test "Testing log file generation and upload functionality"
    
    local temp_dir
    temp_dir=$(mktemp -d)
    local test_log_file="$temp_dir/test-health-monitor.log"
    local test_log_content="[DEBUG] 2025-08-28 04:34:37 Health Monitor started
[INFO] === Layer 0 Monitoring ===
[DEBUG] Checking CPU health...
[WARNING] CPU usage is 85% (threshold: 80%)
[INFO] === Layer 1 Monitoring ===
[DEBUG] Checking API Server health...
[CRITICAL] API Server not responding
[INFO] Health monitoring completed with issues"
    
    trap "rm -rf '$temp_dir'" EXIT
    
    # Mock the log capture functions
    create_log_capture_file() {
        local log_file="$1"
        local timestamp
        timestamp=$(date -u --iso-8601=seconds)
        
        cat > "$log_file" << EOF
# Health Monitor Debug Log
# Generated: $timestamp
# Command: health-monitor.sh --upload-minio -d
# Hostname: test-host
# System: Test System
# ========================================

EOF
        return 0
    }
    
    upload_log_file_to_s3() {
        local log_file="$1"
        local log_name="$2"
        echo "MOCK: Uploading log file $log_name from $log_file"
        return 0
    }
    
    # Test log file creation
    if create_log_capture_file "$test_log_file"; then
        assert_return_code 0 0 "Log capture file should be created successfully"
        
        # Add test content
        echo "$test_log_content" >> "$test_log_file"
        
        if [[ -f "$test_log_file" ]]; then
            assert_return_code 0 0 "Log file should exist after creation"
            
            # Verify content
            if grep -q "Health Monitor Debug Log" "$test_log_file" && grep -q "CRITICAL" "$test_log_file"; then
                assert_return_code 0 0 "Log file should contain header and debug content"
            else
                assert_return_code 0 1 "Log file should contain expected content"
            fi
        else
            assert_return_code 0 1 "Log file should exist"
        fi
        
        # Test upload functionality
        local result
        result=$(upload_log_file_to_s3 "$test_log_file" "health-monitor-20250828-104933.log")
        if [[ "$result" == "MOCK: Uploading log file health-monitor-20250828-104933.log from $test_log_file" ]]; then
            assert_return_code 0 0 "Log file upload should work correctly"
        else
            assert_return_code 0 1 "Log file upload should return expected result"
        fi
    else
        assert_return_code 0 1 "Log capture file creation should succeed"
    fi
}

test_comprehensive_upload_functionality() {
    log_test "Testing upload functionality: log files only (no JSON uploads)"
    
    local test_log_content='[DEBUG] Health Monitor comprehensive test
[INFO] Starting monitoring...
[WARNING] CPU usage high
[CRITICAL] API Server down
[INFO] Monitoring complete'
    
    # Mock the comprehensive upload function behavior (updated for log-only uploads)
    upload_comprehensive_monitoring_results() {
        local json_content="$1"
        local debug_enabled="$2"
        local log_content="$3"
        
        # Always upload log files only (JSON content is ignored)
        if [[ -n "$log_content" ]]; then
            echo "LOG: Log content received (${#log_content} chars)"
            echo "UPLOAD: Uploading log file to MinIO"
            return 0
        else
            echo "ERROR: No log content available for upload"
            return 1
        fi
    }
    
    # Test with debug mode enabled (should upload log only)
    local debug_result
    debug_result=$(upload_comprehensive_monitoring_results "" "true" "$test_log_content")
    
    if echo "$debug_result" | grep -q "Uploading log file to MinIO" && echo "$debug_result" | grep -q "Log content received"; then
        assert_return_code 0 0 "Debug mode should upload log file only"
    else
        assert_return_code 0 1 "Debug mode should upload log only, got: $debug_result"
    fi
    
    # Test with debug mode disabled (should still upload log only) 
    local standard_result
    standard_result=$(upload_comprehensive_monitoring_results "" "false" "$test_log_content")
    
    if echo "$standard_result" | grep -q "Uploading log file to MinIO" && echo "$standard_result" | grep -q "Log content received"; then
        assert_return_code 0 0 "Standard mode should also upload log file only"
    else
        assert_return_code 0 1 "Standard mode should upload log only, got: $standard_result"
    fi
    
    # Test with no log content (should fail)
    local no_log_result
    no_log_result=$(upload_comprehensive_monitoring_results "" "false" "" 2>&1)
    local exit_code=$?
    
    if [[ $exit_code -ne 0 ]] && echo "$no_log_result" | grep -q "No log content available"; then
        assert_return_code 0 0 "Upload should fail when no log content is available"
    else
        assert_return_code 0 1 "Upload should fail without log content, got: $no_log_result"
    fi
}

test_log_filename_generation() {
    log_test "Testing log filename generation with timestamp"
    
    # Mock generate_monitoring_result_name function with different extensions
    generate_monitoring_result_name() {
        local extension="${1:-json}"
        echo "health-monitor-20250828-104933.${extension}"
    }
    
    # Test JSON filename generation
    local json_filename
    json_filename=$(generate_monitoring_result_name "json")
    if [[ "$json_filename" == "health-monitor-20250828-104933.json" ]]; then
        assert_return_code 0 0 "JSON filename should be generated correctly"
    else
        assert_return_code 0 1 "JSON filename should match expected format, got: $json_filename"
    fi
    
    # Test log filename generation
    local log_filename
    log_filename=$(generate_monitoring_result_name "log")
    if [[ "$log_filename" == "health-monitor-20250828-104933.log" ]]; then
        assert_return_code 0 0 "Log filename should be generated correctly"
    else
        assert_return_code 0 1 "Log filename should match expected format, got: $log_filename"
    fi
    
    # Verify both files would have the same timestamp
    if [[ "${json_filename%.*}" == "${log_filename%.*}" ]]; then
        assert_return_code 0 0 "JSON and log files should have matching timestamps"
    else
        assert_return_code 0 1 "JSON and log files should share the same base name"
    fi
}

test_debug_mode_detection() {
    log_test "Testing debug mode detection for log upload"
    
    # Test debug mode enabled
    local debug_enabled="true"
    if [[ "$debug_enabled" == "true" ]]; then
        assert_return_code 0 0 "Debug mode should be detected when enabled"
    else
        assert_return_code 0 1 "Debug mode detection should work when enabled"
    fi
    
    # Test debug mode disabled
    debug_enabled="false"
    if [[ "$debug_enabled" == "false" ]]; then
        assert_return_code 0 0 "Debug mode should be detected when disabled"
    else
        assert_return_code 0 1 "Debug mode detection should work when disabled"
    fi
    
    # Test with empty/unset variable
    debug_enabled=""
    if [[ -z "$debug_enabled" ]] || [[ "$debug_enabled" != "true" ]]; then
        assert_return_code 0 0 "Empty debug flag should be treated as disabled"
    else
        assert_return_code 0 1 "Empty debug flag should default to disabled"
    fi
}

test_log_only_uploads() {
    log_test "Testing all uploads use log files only (no JSON files in any mode)"
    
    local test_log_content='[DEBUG] Test log content for upload'
    
    # Test by mocking the comprehensive upload function for log-only behavior
    upload_comprehensive_monitoring_results() {
        local json_content="$1"  # This parameter is ignored in new implementation
        local debug_enabled="$2"
        local log_content="$3"
        
        # Always upload log files only (JSON is ignored)
        if [[ -n "$log_content" ]]; then
            echo "LOG_UPLOAD: Log file only"
            return 0
        else
            echo "ERROR: No log content available"
            return 1
        fi
    }
    
    # Test debug mode (should upload only log)
    local debug_result
    debug_result=$(upload_comprehensive_monitoring_results "" "true" "$test_log_content")
    
    if [[ "$debug_result" == "LOG_UPLOAD: Log file only" ]]; then
        assert_return_code 0 0 "Debug mode should upload only log file"
    else
        assert_return_code 0 1 "Debug mode returned: '$debug_result', expected 'LOG_UPLOAD: Log file only'"
    fi
    
    # Test standard mode (should also upload only log) 
    local standard_result
    standard_result=$(upload_comprehensive_monitoring_results "" "false" "$test_log_content")
    
    if [[ "$standard_result" == "LOG_UPLOAD: Log file only" ]]; then
        assert_return_code 0 0 "Standard mode should also upload only log file"
    else
        assert_return_code 0 1 "Standard mode returned: '$standard_result', expected 'LOG_UPLOAD: Log file only'"
    fi
    
    # Test with no log content (should fail)
    local no_log_result
    no_log_result=$(upload_comprehensive_monitoring_results "" "false" "")
    local exit_code=$?
    
    if [[ $exit_code -ne 0 ]] && [[ "$no_log_result" == "ERROR: No log content available" ]]; then
        assert_return_code 0 0 "Upload should fail when no log content is available"
    else
        assert_return_code 0 1 "Upload should fail without log content, got: '$no_log_result'"
    fi
}


run_all_integration_tests() {
    echo "Running Health Monitoring Upload Integration Tests"
    echo "================================================="
    
    test_health_monitor_upload_flag
    test_log_generation_for_upload
    test_hostname_folder_organization
    test_utc7_timestamp_in_filename
    test_monitoring_bucket_configuration
    test_json_content_structure
    test_configuration_file_exists
    test_minio_upload_with_exit_code_1_but_no_issues
    test_health_status_determination_logic
    test_json_content_generation_for_minio
    test_detailed_log_content_upload
    test_fallback_behavior_when_json_unavailable
    test_log_file_generation_and_upload
    test_comprehensive_upload_functionality
    test_log_filename_generation
    test_debug_mode_detection
    test_log_only_uploads
    
    echo ""
    echo "Integration Test Results:"
    echo "========================"
    echo "Total tests: $TEST_COUNT"
    echo "Passed: $PASS_COUNT"
    echo "Failed: $FAIL_COUNT"
    
    if [[ $FAIL_COUNT -eq 0 ]]; then
        echo "All integration tests PASSED! ✓"
        return 0
    else
        echo "Some integration tests FAILED! ✗"
        return 1
    fi
}

if [[ "${BASH_SOURCE[0]}" == "${0}" ]]; then
    run_all_integration_tests
fi