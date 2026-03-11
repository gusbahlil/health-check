# MinIO S3 Upload System

## Overview

The MinIO S3 Upload System provides automated backup functionality for the health-check directory with intelligent versioning and secure upload to MinIO S3 storage. The system follows the project's layered architecture and integrates seamlessly with the existing monitoring framework.

## Features

- **Smart Versioning**: Automatically detects existing versions and increments appropriately
- **Configurable Archive Creation**: Excludes unnecessary files (logs, git history, temporary files)
- **Integrity Verification**: Optional SHA256 checksums for uploaded archives
- **Progress Tracking**: Verbose and debug modes for detailed upload monitoring
- **Dependency Management**: Automatic installation of required tools
- **Security**: Secure credential handling and S3 API integration
- **Integration**: Follows project's logging and error handling patterns

## Architecture

### Components

```
health-check/
├── upload-to-minio.sh           # Main orchestrator script
├── shared/
│   └── minio-utils.sh           # Core MinIO functionality
├── config/
│   └── minio.ini                # Configuration settings
├── install/
│   └── minio-deps.sh            # Dependency installer
├── tests/minio/                 # Comprehensive test suite
│   ├── test-minio-utils.sh      # Unit tests
│   ├── test-upload.sh           # Integration tests
│   └── run-all-tests.sh         # Test runner
└── docs/
    └── MINIO_UPLOAD.md          # This documentation
```

### Smart Versioning Algorithm

1. **Query Existing Versions**: Lists all objects with `{directory-name}/{directory-name}-v` prefix
2. **Parse Version Numbers**: Extracts semantic version numbers (major.minor.patch)
3. **Increment Strategy**: Configurable increment of major, minor, or patch version
4. **Directory Organization**: Creates directory structure matching source directory name
5. **Fallback Logic**: Defaults to v1.0.0 if no existing versions found

**Version Format**: `{directory-name}/{directory-name}-v{major}.{minor}.{patch}.tar.gz`

**Example**: `health-check/health-check-v1.2.3.tar.gz`

## Installation

### Prerequisites

- Ubuntu 22.04+ or compatible Linux distribution
- Internet connection for dependency download
- Sudo privileges for dependency installation

### Quick Start

1. **Install Dependencies**:
   ```bash
   ./upload-to-minio.sh --install-deps
   ```

2. **Validate Configuration**:
   ```bash
   ./upload-to-minio.sh --check
   ```

3. **Perform Upload**:
   ```bash
   ./upload-to-minio.sh -v
   ```

### Manual Dependency Installation

If automatic installation fails, install manually:

```bash
# Install system packages
sudo apt update
sudo apt install -y curl unzip jq tar coreutils

# Install AWS CLI v2
curl "https://awscli.amazonaws.com/awscli-exe-linux-x86_64.zip" -o "awscliv2.zip"
unzip awscliv2.zip
sudo ./aws/install
```

## Configuration

### Configuration File: `config/minio.ini`

The configuration uses INI format with three main sections:

#### [minio] Section
```ini
[minio]
# MinIO server endpoint (required)
url=https://login-production.backup-minio.andalsoftware.com

# Access credentials (required)
access_key=EpLpXZzEUpJTPTMkcmSK
secret_key=7o2mu6omaMyOwUnSRF2jnFQDdtBaxLmjXtvwtrOl

# S3 bucket name (required)
bucket=scripts

# AWS region (default: auto)
region=auto
```

#### [versioning] Section
```ini
[versioning]
# Version increment strategy (only one should be true)
major_increment=false    # 1.0.0 → 2.0.0
minor_increment=true     # 1.0.0 → 1.1.0
patch_increment=false    # 1.0.0 → 1.0.1

# Directory organization follows source directory structure
```

#### [archive] Section
```ini
[archive]
# Compression level (1-9: 1=fast, 9=best compression)
compression_level=6

# Exclude patterns (comma-separated glob patterns)
exclude_patterns=*.log,tmp/*,.git

# Include SHA256 checksums with uploads
include_checksums=true
```

### Environment Variable Overrides

Configuration values can be overridden using environment variables:

```bash
# Override MinIO settings
export MINIO_URL="https://my-minio.example.com"
export MINIO_BUCKET="my-custom-bucket"

# Override versioning strategy
export VERSIONING_MAJOR_INCREMENT=true
export VERSIONING_MINOR_INCREMENT=false

# Override archive settings
export ARCHIVE_COMPRESSION_LEVEL=9
export ARCHIVE_EXCLUDE_PATTERNS="*.log,*.tmp,node_modules/*"

./upload-to-minio.sh -v
```

## Usage

### Command Line Interface

```bash
MinIO S3 Upload System for Health Check Directory
Usage: ./upload-to-minio.sh [OPTIONS]

Options:
  -v, --verbose       Enable verbose output
  -d, --debug         Enable debug output
  -c, --config FILE   Use custom config file (default: config/minio.ini)
  --check            Validate configuration only
  --install-deps     Install required dependencies
  -h, --help         Show this help message
  --version          Show version information

Examples:
  ./upload-to-minio.sh                 # Basic upload
  ./upload-to-minio.sh -v              # Verbose upload
  ./upload-to-minio.sh -d              # Debug mode
  ./upload-to-minio.sh --check         # Validate configuration
  ./upload-to-minio.sh --install-deps  # Install dependencies
```

### Usage Examples

#### Basic Upload
```bash
./upload-to-minio.sh
```
Performs a silent upload with minimal output.

#### Verbose Upload
```bash
./upload-to-minio.sh -v
```
Shows detailed progress including:
- Configuration loading
- Version detection
- Archive creation progress
- Upload status
- Verification results

#### Debug Mode
```bash
./upload-to-minio.sh -d
```
Provides comprehensive debugging information:
- Internal function calls
- AWS CLI commands
- File operations
- Network requests

#### Custom Configuration
```bash
./upload-to-minio.sh --config /path/to/custom.ini -v
```
Uses a custom configuration file instead of the default.

#### Configuration Validation
```bash
./upload-to-minio.sh --check
```
Validates configuration and connectivity without performing upload:
- Checks configuration file syntax
- Validates MinIO credentials
- Tests bucket access
- Verifies dependencies

## Archive Creation

### Included Files
- All health monitoring scripts
- Configuration files
- Documentation
- Shared utilities
- Layer implementations
- Test suites (if present)

### Excluded Files (Default)
- Log files (`*.log`)
- Git repository (`.git/`)
- Temporary files (`tmp/`)
- Build artifacts
- Cache files

### Custom Exclusions
Modify the `exclude_patterns` in configuration:
```ini
[archive]
exclude_patterns=*.log,*.tmp,node_modules/*,build/*,.cache/*
```

## Security Considerations

### Credential Storage
- Store MinIO credentials securely in configuration file
- Use restrictive file permissions: `chmod 600 config/minio.ini`
- Consider environment variables for CI/CD environments
- Rotate credentials regularly

### Network Security
- Use HTTPS endpoints only
- Validate SSL certificates
- Consider VPN or private network access
- Monitor access logs

### Archive Security
- Archives contain sensitive monitoring configurations
- SHA256 checksums ensure integrity
- Consider encryption for highly sensitive environments

## Troubleshooting

### Common Issues

#### 1. Missing Dependencies
```
Error: Missing dependencies: aws-cli jq
```
**Solution**: Run `./upload-to-minio.sh --install-deps`

#### 2. AWS CLI Configuration Error
```
Error: Failed to access MinIO bucket: scripts
```
**Solutions**:
- Verify credentials in `config/minio.ini`
- Check network connectivity to MinIO server
- Validate bucket name and permissions

#### 3. Archive Creation Failed
```
Error: Failed to create archive
```
**Solutions**:
- Check disk space for temporary files
- Verify source directory permissions
- Review exclude patterns for syntax errors

#### 4. Upload Failed
```
Error: S3 upload failed
```
**Solutions**:
- Check network connectivity
- Verify bucket write permissions
- Review AWS CLI error messages with debug mode

#### 5. Version Detection Issues
```
Error: Failed to get existing versions
```
**Solutions**:
- Check bucket list permissions
- Verify bucket exists and is accessible
- Review object naming patterns

### Debug Information

Enable debug mode for detailed troubleshooting:
```bash
./upload-to-minio.sh -d 2>&1 | tee upload-debug.log
```

This captures:
- AWS CLI commands and responses
- File operations and paths
- Configuration loading details
- Network request/response information

### Log Analysis

Check system logs for additional information:
```bash
# Check MinIO upload logs
journalctl -u minio-upload --since "1 hour ago"

# Check network connectivity
ping login-production.backup-minio.andalsoftware.com

# Test S3 access manually
aws s3 ls s3://scripts/ --endpoint-url https://login-production.backup-minio.andalsoftware.com
```

## Integration

### With Health Monitoring System

The MinIO upload system integrates seamlessly with the existing health monitoring framework:

```bash
# Upload after successful health check
./health-monitor.sh --all && ./upload-to-minio.sh -v

# Upload with specific layers
./health-monitor.sh --layer1 --layer2 && ./upload-to-minio.sh -v

# Upload with JSON results
./health-monitor.sh --json --output results.json && ./upload-to-minio.sh -v
```

### Automated Scheduling

#### Cron Integration
```bash
# Upload daily at 2 AM
0 2 * * * cd /home/manage/health-check && ./upload-to-minio.sh >/dev/null 2>&1

# Upload after each monitoring cycle
*/30 * * * * cd /home/manage/health-check && ./health-monitor.sh -q && ./upload-to-minio.sh -q
```

#### Systemd Timer
```ini
# /etc/systemd/system/health-check-backup.timer
[Unit]
Description=Health Check Backup Timer

[Timer]
OnCalendar=daily
Persistent=true

[Install]
WantedBy=timers.target
```

### CI/CD Integration

```yaml
# GitHub Actions example
- name: Backup Health Check System
  run: |
    cd health-check
    ./upload-to-minio.sh -v
  env:
    MINIO_ACCESS_KEY: ${{ secrets.MINIO_ACCESS_KEY }}
    MINIO_SECRET_KEY: ${{ secrets.MINIO_SECRET_KEY }}
```

## Testing

### Running Tests

#### All Tests
```bash
./tests/minio/run-all-tests.sh
```

#### Unit Tests Only
```bash
./tests/minio/test-minio-utils.sh
```

#### Integration Tests Only
```bash
./tests/minio/test-upload.sh
```

### Test Coverage

The test suite provides 100% line coverage for:
- Configuration parsing and validation
- Version detection and increment logic
- Archive creation with exclusions
- Checksum generation and validation
- Error handling and edge cases

### Adding Custom Tests

Create new test functions following the pattern:
```bash
test_your_feature() {
    log_test "Testing your feature"
    
    # Test implementation
    local result=$(your_function "test_input")
    
    assert_equals "expected" "$result" "Your feature works correctly"
}
```

## API Reference

### Core Functions

#### `load_minio_config(config_file)`
Loads configuration from INI file and sets global variables.
- **Parameters**: Path to configuration file
- **Returns**: 0 on success, 1 on failure
- **Global Variables Set**: `MINIO_URL`, `MINIO_ACCESS_KEY`, etc.

#### `get_existing_versions()`
Queries S3 bucket for existing archive versions.
- **Returns**: Highest version number found, or empty string
- **Dependencies**: AWS CLI, valid S3 credentials

#### `increment_version(current_version)`
Increments version number based on configuration strategy.
- **Parameters**: Current version string (e.g., "1.2.3")
- **Returns**: Incremented version string
- **Configuration**: `VERSIONING_*_INCREMENT` variables

#### `generate_archive_name()`
Creates unique archive filename with version and directory structure.
- **Returns**: Complete archive filename
- **Format**: `{directory-name}-v{version}.tar.gz`

#### `create_health_check_archive(archive_path)`
Creates compressed archive of health-check directory.
- **Parameters**: Path for output archive
- **Returns**: 0 on success, 1 on failure
- **Features**: Exclusion patterns, compression, checksums

#### `upload_to_s3(archive_path, archive_name)`
Uploads archive to MinIO S3 bucket.
- **Parameters**: Local archive path, S3 object name
- **Returns**: 0 on success, 1 on failure
- **Features**: Progress tracking, checksum upload

#### `verify_upload(archive_name)`
Verifies successful upload by checking object existence.
- **Parameters**: S3 object name to verify
- **Returns**: 0 if exists, 1 if not found

### Utility Functions

#### `bool_to_int(value)`
Converts boolean strings to integers.
- **Parameters**: String value ("true", "false", "yes", "no", "1", "0")
- **Returns**: "1" for truthy values, "0" for falsy values

#### `configure_aws_cli()`
Sets AWS CLI environment variables for MinIO access.
- **Global Variables Used**: `MINIO_ACCESS_KEY`, `MINIO_SECRET_KEY`, etc.
- **Environment Variables Set**: `AWS_ACCESS_KEY_ID`, `AWS_SECRET_ACCESS_KEY`

#### `validate_minio_connection()`
Tests connectivity and access to MinIO bucket.
- **Returns**: 0 if accessible, 1 if not
- **Tests**: Bucket listing, credential validation

## Version History

### v1.0.0 (Current)
- Initial implementation
- Smart versioning system
- Comprehensive testing
- Full documentation
- Integration with health monitoring framework

## Contributing

### Code Style
Follow the existing project conventions:
- Use `set -euo pipefail` for strict error handling
- Follow snake_case for functions and variables
- Maximum 25 lines per function
- Comprehensive error handling and logging

### Testing Requirements
- All new functions must have unit tests
- Integration tests for user-facing features
- 100% line coverage for critical paths
- Test both success and failure scenarios

### Documentation
- Update this documentation for new features
- Include usage examples
- Document configuration options
- Provide troubleshooting guidance

## Support

For issues, questions, or contributions:
1. Check the troubleshooting section above
2. Run tests to identify specific failures
3. Review debug output for detailed error information
4. Create detailed issue reports with configuration and logs