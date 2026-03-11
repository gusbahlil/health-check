# Code Style and Conventions

## Shell Scripting Standards

### Script Headers
- All shell scripts start with `#!/bin/bash`
- Use `set -euo pipefail` for strict error handling
- Define script directory with `SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"`

### Variable Conventions
- **Global variables**: ALL_CAPS with underscores (e.g., `CPU_WARNING_THRESHOLD`)
- **Local variables**: lowercase with underscores (e.g., `cpu_count`, `status`)
- **Constants**: ALL_CAPS (e.g., `VERSION="1.0.0"`)
- **Arrays**: lowercase with descriptive names (e.g., `missing_packages=()`)

### Function Naming
- Use descriptive snake_case names (e.g., `check_cpu_health`, `log_debug`)
- Prefix check functions with `check_` (e.g., `check_threshold`, `check_dependencies`)
- Prefix logging functions with `log_` (e.g., `log_info`, `log_error`, `log_verbose`)
- Prefix utility functions appropriately (e.g., `get_cpu_count`, `is_excluded_filesystem`)

### Error Handling
- Use return codes: 0 for success, 1 for warnings, 2 for critical issues
- Combine status codes with `|| status=1` pattern
- Use `report_issue` function for consistent problem reporting
- Always check command availability with `check_command` before use

### Logging and Output
- Use structured logging levels: DEBUG, VERBOSE, INFO, WARNING, ERROR
- Support both text and JSON output modes
- Use `log_debug` for internal debugging information
- Use `log_verbose` for user-visible operational details
- Use `log_info` for important status messages
- Use `report_issue` for health check problems

### Configuration Management
- Support environment variable overrides for all thresholds
- Use default values with `${VAR:-default}` syntax
- Load configuration files with `source` command
- Validate configuration before use

### Code Organization
- Modular design: separate files for different monitoring areas
- Shared utilities in `lib/utils.sh`
- Configuration in separate `.conf` files
- Installation logic separated from monitoring logic

### Comments and Documentation
- Use `#` for single-line comments
- Document complex logic and calculations
- Include usage examples in help text
- Explain threshold calculations and comparisons

### String Handling
- Quote variables to prevent word splitting: `"$variable"`
- Use arrays for multiple values: `array=("item1" "item2")`
- Use parameter expansion for string manipulation
- Escape special characters in patterns

### Arithmetic Operations
- Use `bc -l` for floating-point calculations
- Use `(( ))` for integer comparisons when possible
- Store numeric results in variables for reuse
- Handle division by zero cases

### File and Path Handling
- Use absolute paths where possible
- Check file readability before access: `[[ -r "$file" ]]`
- Use proper directory traversal: `cd "$(dirname "${BASH_SOURCE[0]}")"`
- Exclude filesystem types and mount points appropriately

### Testing and Validation
- Check command availability before use
- Validate input parameters
- Test with various threshold configurations
- Support dry-run/check-only modes