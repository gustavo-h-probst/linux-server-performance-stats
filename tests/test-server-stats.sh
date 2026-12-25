#!/usr/bin/env bash
#
# Test suite for server-stats.sh. It needs no test framework and no root access.
#
# Unit tests source the script, point its data sources to fixture files and
# replace system commands with shell functions, so the expected values never
# depend on the machine. End-to-end tests run the real script and only check
# properties that hold on any Linux server.
#
# Usage: ./tests/test-server-stats.sh

set -uo pipefail

TEST_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
SCRIPT="${TEST_DIR}/../server-stats.sh"
WORK_DIR="$(mktemp -d)" || exit 1
trap 'rm -rf "$WORK_DIR"' EXIT

passed=0
failed=0
skipped=0

# ------------------------------------------------------------------------------
# Test helpers
# ------------------------------------------------------------------------------

pass() {
    passed=$(( passed + 1 ))
    printf '  PASS  %s\n' "$1"
}

fail() {
    failed=$(( failed + 1 ))
    printf '  FAIL  %s\n' "$1"
    printf '        %s\n' "${@:2}"
}

skip() {
    skipped=$(( skipped + 1 ))
    printf '  SKIP  %s\n' "$1"
}

assert_equals() {
    local description="$1" expected="$2" actual="$3"

    if [[ "$actual" == "$expected" ]]; then
        pass "$description"
    else
        fail "$description" "expected: ${expected}" "actual:   ${actual}"
    fi
}

assert_contains() {
    local description="$1" expected="$2" actual="$3"

    if [[ "$actual" == *"$expected"* ]]; then
        pass "$description"
    else
        fail "$description" "expected to contain: ${expected}" "actual: ${actual}"
    fi
}

assert_matches() {
    local description="$1" pattern="$2" actual="$3"

    if [[ "$actual" =~ $pattern ]]; then
        pass "$description"
    else
        fail "$description" "expected to match: ${pattern}" "actual: ${actual}"
    fi
}

# Run the real script, storing its result in $output and $status.
run_script() {
    output="$(bash "$SCRIPT" "$@" 2>&1)"
    status=$?
}

# Print the value of a "Label:   value" row found in $output.
row_value() {
    awk -v label="$1" 'index($0, label) == 1 {
        sub(/^[^:]*:[ ]*/, ""); print; exit
    }' <<< "$output"
}

# Print the process rows of a report section found in $output.
section_processes() {
    awk -v title="$1" '
        $0 == title { inside = 1; next }
        inside && /^$/ { exit }
        inside && $1 ~ /^[0-9]+$/ { print }' <<< "$output"
}

# ------------------------------------------------------------------------------
# Fixtures: a fake /proc with known values
# ------------------------------------------------------------------------------

# shellcheck source=../server-stats.sh
source "$SCRIPT"

# The end-to-end tests need the same commands as the script: stop early if any
# of them is missing, instead of reporting misleading failures.
check_environment

PROC_DIR="${WORK_DIR}/proc"
OS_RELEASE_FILES=("${WORK_DIR}/missing-os-release" "${WORK_DIR}/os-release")

reset_fixtures() {
    rm -rf "$PROC_DIR"
    mkdir -p "${PROC_DIR}/sys/kernel"
    printf 'test-server\n' > "${PROC_DIR}/sys/kernel/hostname"
    printf '6.1.0-test\n' > "${PROC_DIR}/sys/kernel/osrelease"
    printf '442800.55 1000.00\n' > "${PROC_DIR}/uptime"
    printf 'NAME="Test"\nPRETTY_NAME="Test Linux 1.0"\n' > "${WORK_DIR}/os-release"
    cat > "${PROC_DIR}/meminfo" <<MEMINFO
MemTotal:        8000000 kB
MemFree:         1000000 kB
MemAvailable:    6000000 kB
Buffers:          500000 kB
Cached:          4000000 kB
SReclaimable:     300000 kB
Shmem:            200000 kB
MEMINFO
}

# Replace the CPU counters. The arguments are the fields of the "cpu" line.
write_cpu_ticks() {
    printf 'cpu  %s\ncpu0 1 1 1 1 1 1 1 1 1 1\n' "$*" > "${PROC_DIR}/stat"
}

# Compute the CPU usage between two samples: "sleep" writes the second one.
cpu_usage_between() {
    local second_sample="$2"

    write_cpu_ticks "$1"
    # shellcheck disable=SC2317,SC2329
    sleep() { write_cpu_ticks "$second_sample"; }
    get_cpu_usage
}

# ------------------------------------------------------------------------------
# Unit tests
# ------------------------------------------------------------------------------

test_formatting() {
    printf '\nFormatting helpers\n'
    assert_equals "percentage has one decimal" "23.5" "$(calculate_percent 235 1000)"
    assert_equals "percentage is rounded" "66.7" "$(calculate_percent 2 3)"
    assert_equals "percentage of zero total is N/A" "N/A" "$(calculate_percent 1 0)"
    assert_equals "percentage of missing value is N/A" "N/A" "$(calculate_percent "" 10)"
    assert_equals "size in KiB" "512.0 KiB" "$(format_size 512)"
    assert_equals "size in MiB" "1.5 MiB" "$(format_size 1536)"
    assert_equals "size in GiB" "7.6 GiB" "$(format_size 8000000)"
    assert_equals "size in TiB" "2.0 TiB" "$(format_size 2147483648)"
    assert_equals "missing size is N/A" "N/A" "$(format_size "")"
}

test_system_information() {
    printf '\nSystem information\n'
    reset_fixtures
    output="$(report_system)"
    assert_equals "hostname" "test-server" "$(row_value "Hostname:")"
    assert_equals "operating system, using the fallback file" "Test Linux 1.0" \
        "$(row_value "Operating System:")"
    assert_equals "kernel" "6.1.0-test" "$(row_value "Kernel:")"
    assert_equals "uptime in days" "5 days, 3 hours" "$(row_value "Uptime:")"

    printf '3660.00 0.00\n' > "${PROC_DIR}/uptime"
    assert_equals "uptime in hours, singular" "1 hour, 1 minute" "$(get_uptime)"

    # shellcheck disable=SC2016
    printf 'PRETTY_NAME="$(touch %s/executed)"\n' "$WORK_DIR" > "${WORK_DIR}/os-release"
    get_os_name > /dev/null
    if [[ -e "${WORK_DIR}/executed" ]]; then
        fail "os-release content is never executed" "the embedded command was run"
    else
        pass "os-release content is never executed"
    fi
}

test_cpu() {
    printf '\nCPU calculation\n'
    reset_fixtures
    # Fields: user nice system idle iowait irq softirq steal guest guest_nice
    assert_equals "usage comes from the difference between samples" "23.5" \
        "$(cpu_usage_between "1000 0 500 8000 0 0 0 0 0 0" "1200 0 535 8765 0 0 0 0 0 0")"
    assert_equals "iowait counts as idle time" "20.0" \
        "$(cpu_usage_between "0 0 0 0 0 0 0 0 0 0" "200 0 0 500 300 0 0 0 0 0")"
    assert_equals "guest time is not counted twice" "50.0" \
        "$(cpu_usage_between "0 0 0 0 0 0 0 0 0 0" "500 0 0 500 0 0 0 0 400 0")"
    assert_equals "all busy fields are counted" "60.0" \
        "$(cpu_usage_between "0 0 0 0 0 0 0 0 0 0" "10 10 10 40 0 10 10 10 0 0")"
    assert_equals "several busy cores never exceed 100%" "100.0" \
        "$(cpu_usage_between "0 0 0 0 0 0 0 0 0 0" "6400 0 0 0 0 0 0 0 0 0")"
    assert_equals "counters above 32 bits" "50.0" \
        "$(cpu_usage_between "9000000000 0 0 9000000000 0 0 0 0 0 0" \
            "9000000500 0 0 9000000500 0 0 0 0 0 0")"
    assert_equals "decreasing iowait stays within limits" "100.0" \
        "$(cpu_usage_between "0 0 0 100 50 0 0 0 0 0" "100 0 0 100 40 0 0 0 0 0")"
    assert_equals "unchanged counters give N/A" "N/A" \
        "$(cpu_usage_between "1 0 0 1 0 0 0 0 0 0" "1 0 0 1 0 0 0 0 0 0")"

    rm "${PROC_DIR}/stat"
    assert_equals "missing /proc/stat gives N/A" "N/A" "$(get_cpu_usage 2>&1)"
}

test_memory() {
    printf '\nMemory calculation\n'
    reset_fixtures
    output="$(report_memory)"
    assert_equals "total" "7.6 GiB" "$(row_value "Total:")"
    assert_equals "used is total minus available" "1.9 GiB" "$(row_value "Used:")"
    assert_equals "available" "5.7 GiB" "$(row_value "Available:")"
    assert_equals "free" "976.6 MiB" "$(row_value "Free:")"
    assert_equals "usage ignores reclaimable cache" "25.0%" "$(row_value "Usage:")"

    sed -i '/MemAvailable/d' "${PROC_DIR}/meminfo"
    assert_equals "available is estimated on old kernels" "8000000 5600000 1000000" \
        "$(read_memory)"

    rm "${PROC_DIR}/meminfo"
    output="$(report_memory 2>&1)"
    assert_equals "missing meminfo gives N/A total" "N/A" "$(row_value "Total:")"
    assert_equals "missing meminfo gives N/A usage" "N/A" "$(row_value "Usage:")"
}

# The functions defined inside the subshells below replace the real commands.
# shellcheck disable=SC2317,SC2329
test_disk() {
    printf '\nDisk calculation\n'
    output="$(
        df() {
            printf 'Filesystem 1024-blocks Used Available Capacity Mounted on\n'
            printf '/dev/sda1 104857600 47185920 57671680 45%% /\n'
        }
        report_disk /
    )"
    assert_equals "filesystem" "/" "$(row_value "Filesystem:")"
    assert_equals "total" "100.0 GiB" "$(row_value "Total:")"
    assert_equals "used" "45.0 GiB" "$(row_value "Used:")"
    assert_equals "available" "55.0 GiB" "$(row_value "Available:")"
    assert_equals "usage" "45%" "$(row_value "Usage:")"

    output="$(
        df() {
            printf 'Filesystem 1024-blocks Used Available Capacity Mounted on\n'
            printf '//nas/my share 2048 1024 1024 50%% /mnt/my data\n'
        }
        report_disk "/mnt/my data/logs"
    )"
    assert_equals "names with spaces" "/mnt/my data" "$(row_value "Filesystem:")"
    assert_equals "requested path is shown when it is not a mount point" \
        "/mnt/my data/logs" "$(row_value "Requested path:")"
    assert_equals "total with spaces in the device name" "2.0 MiB" "$(row_value "Total:")"

    output="$(df() { return 1; }; report_disk / 2>&1)"
    assert_equals "df failure gives N/A" "N/A" "$(row_value "Usage:")"
}

# shellcheck disable=SC2317,SC2329
test_processes() {
    local expected

    printf '\nProcess lists\n'
    expected="$(printf '%s\n' "10 mysql 90.5 mysqld" "11 root 40.0 tmux: server" \
        "12 app 30.0 java" "13 app 20.0 python3" "14 root 10.0 nginx")"
    output="$(
        collector="$BASHPID"
        ps() {
            # The script and the helper it started (900) must be left out. Its
            # other children (10) are kept: it is their ancestor when it is PID 1.
            printf '%s\n' "$$ 0 root 99.9 bash" "900 ${collector} root 99.0 ps" \
                " 10 $$ mysql 90.5 mysqld" " 11 1 root 40.0 tmux: server" \
                " 12 1 app 30.0 java" " 13 1 app 20.0 python3" \
                " 14 1 root 10.0 nginx" " 15 1 root 5.0 cron"
        }
        read_top_processes pcpu
    )"
    assert_equals "five processes, without the script itself" "$expected" "$output"

    assert_contains "CPU list is sorted by CPU" "--sort=-pcpu" \
        "$(ps() { printf '1 0 root 0.0 %s\n' "$*"; }; read_top_processes pcpu)"
    assert_contains "memory list is sorted by memory" "--sort=-pmem" \
        "$(ps() { printf '1 0 root 0.0 %s\n' "$*"; }; read_top_processes pmem)"

    output="$(ps() { return 1; }; report_top_processes TITLE "CPU%" pcpu 2>&1)"
    assert_contains "ps failure gives N/A" "N/A" "$output"
}

test_severity_colors() {
    printf '\nSeverity colors\n'
    output="$(
        COLOR_OK="<ok>" COLOR_WARNING="<warning>" COLOR_CRITICAL="<critical>"
        print_percent_row "a" 69.9
        print_percent_row "b" 70
        print_percent_row "c" 90.0
    )"
    assert_contains "normal value" "<ok>69.9%" "$output"
    assert_contains "warning value" "<warning>70%" "$output"
    assert_contains "critical value" "<critical>90.0%" "$output"
}

# ------------------------------------------------------------------------------
# End-to-end tests
# ------------------------------------------------------------------------------

# Check that the rows in $1 are five and sorted by their third column.
check_process_section() {
    local title="$1" rows

    rows="$(section_processes "$title")"
    assert_equals "${title}: five rows" "5" "$(grep -c . <<< "$rows")"
    if awk 'NR > 1 && $3 + 0 > previous { exit 1 } { previous = $3 + 0 }' <<< "$rows"; then
        pass "${title}: descending order"
    else
        fail "${title}: descending order" "$rows"
    fi
}

test_real_execution() {
    printf '\nReal execution\n'
    run_script --interval 0.2
    assert_equals "exit code is 0" "0" "$status"
    assert_equals "hostname matches the system" "$(< /proc/sys/kernel/hostname)" \
        "$(row_value "Hostname:")"
    assert_equals "kernel matches uname" "$(uname -r)" "$(row_value "Kernel:")"
    assert_matches "CPU usage is a percentage with one decimal" \
        '^(100\.0|[0-9]{1,2}\.[0-9])%$' "$(row_value "Total CPU Usage:")"
    assert_contains "report is complete" "END OF REPORT" "$output"

    if [[ "$output" == *$'\033'* ]]; then
        fail "no color codes when the output is not a terminal"
    else
        pass "no color codes when the output is not a terminal"
    fi

    if (( $(ps -e -o pid= | wc -l) >= 12 )); then
        check_process_section "TOP 5 PROCESSES BY CPU"
        check_process_section "TOP 5 PROCESSES BY MEMORY"
    else
        skip "process sections (fewer than 12 processes, as in a container)"
    fi
}

test_arguments() {
    local value

    printf '\nCommand line arguments\n'
    run_script --help
    assert_equals "--help exits with 0" "0" "$status"
    assert_contains "--help shows the usage" "Usage: server-stats.sh" "$output"

    run_script --version
    assert_equals "--version shows the version" "server-stats.sh ${VERSION}" "$output"

    run_script --interval 0.1 --disk /proc
    assert_equals "--disk with a valid path exits with 0" "0" "$status"
    # In containers df may answer with a mount below /proc, such as /proc/sys.
    assert_matches "--disk selects the filesystem" '^/proc' "$(row_value "Filesystem:")"

    for value in 0 0.05 -1 abc 1.2.3 3601 "1;id"; do
        run_script --interval "$value"
        assert_equals "--interval '${value}' is rejected" "2" "$status"
    done
    assert_contains "invalid interval message" "invalid interval" "$output"

    for value in 0.1 08 3600; do
        if is_valid_interval "$value"; then
            pass "interval '${value}' is accepted"
        else
            fail "interval '${value}' is accepted"
        fi
    done

    run_script --interval
    assert_equals "--interval without a value is rejected" "2" "$status"
    assert_contains "missing value message" "requires a value" "$output"

    run_script --disk "${WORK_DIR}/does-not-exist"
    assert_equals "--disk with a missing path is rejected" "2" "$status"
    assert_contains "missing path message" "does not exist" "$output"

    run_script --unknown
    assert_equals "unknown argument is rejected" "2" "$status"
    assert_contains "unknown argument message" "unknown argument '--unknown'" "$output"
}

test_missing_dependencies() {
    local bash_path

    printf '\nEnvironment checks\n'
    bash_path="$(command -v bash)"
    mkdir -p "${WORK_DIR}/empty-path"

    output="$(PATH="${WORK_DIR}/empty-path" "$bash_path" "$SCRIPT" 2>&1)"
    status=$?
    assert_equals "missing commands exit with 1" "1" "$status"
    assert_contains "missing commands are listed" \
        "missing required command(s): awk df ps sleep" "$output"

    output="$(PROC_DIR="${WORK_DIR}/no-proc"; check_environment 2>&1)"
    status=$?
    assert_equals "missing /proc exits with 1" "1" "$status"
    assert_contains "missing /proc message" "only runs on Linux" "$output"
}

test_unprivileged_execution() {
    printf '\nExecution without root privileges\n'
    if (( EUID != 0 )); then
        run_script --interval 0.1
    elif command -v setpriv > /dev/null 2>&1; then
        # Read from stdin because the user may not have access to this directory.
        output="$(cd / && setpriv --reuid=65534 --regid=65534 --clear-groups \
            bash -s -- --interval 0.1 < "$SCRIPT" 2>&1)"
        status=$?
    else
        skip "running as root and setpriv is not installed"
        return
    fi
    assert_equals "exit code is 0" "0" "$status"
    assert_matches "CPU is reported" '^[0-9.]+%$' "$(row_value "Total CPU Usage:")"
    assert_matches "memory is reported" '^[0-9.]+%$' \
        "$(awk '/^MEMORY/ { m = 1 } m && /^Usage:/ { print $2; exit }' <<< "$output")"
    assert_matches "disk is reported" '^[0-9.]+%$' \
        "$(awk '/^DISK/ { d = 1 } d && /^Usage:/ { print $2; exit }' <<< "$output")"
}

printf 'Testing server-stats.sh %s\n' "$VERSION"
test_formatting
test_system_information
test_cpu
test_memory
test_disk
test_processes
test_severity_colors
test_real_execution
test_arguments
test_missing_dependencies
test_unprivileged_execution

printf '\nResult: %d passed, %d failed, %d skipped\n' "$passed" "$failed" "$skipped"
(( failed == 0 ))
