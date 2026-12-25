#!/usr/bin/env bash
#
# server-stats.sh - Report basic performance statistics of a Linux server.
#
# Usage: ./server-stats.sh [--interval SECONDS] [--disk PATH]
# Run ./server-stats.sh --help for details.

# -e is deliberately not used: a metric that cannot be read must be reported as
# "N/A" instead of aborting the whole report. Failures are handled explicitly.
set -uo pipefail

# Force the C locale so that every tool prints "." as the decimal separator and
# untranslated output, whatever the language of the server.
export LC_ALL=C

readonly VERSION="1.0.0"
readonly SCRIPT_NAME="server-stats.sh"
readonly REPORT_WIDTH=56
readonly TOP_PROCESS_COUNT=5
readonly NOT_AVAILABLE="N/A"

# Percentages from which an indicator turns yellow and red.
readonly WARNING_PERCENT=70
readonly CRITICAL_PERCENT=90

readonly EXIT_FAILURE=1
readonly EXIT_USAGE=2

# Data sources. The test suite sources this file and points these to fixtures.
PROC_DIR="/proc"
OS_RELEASE_FILES=(/etc/os-release /usr/lib/os-release)

# Options, overridden by the command line arguments.
CPU_INTERVAL="1"
DISK_PATH="/"

# Colors stay empty unless setup_colors enables them.
COLOR_RESET="" COLOR_TITLE="" COLOR_OK="" COLOR_WARNING="" COLOR_CRITICAL=""

# ------------------------------------------------------------------------------
# Messages and argument parsing
# ------------------------------------------------------------------------------

show_help() {
    cat <<HELP
Usage: ${SCRIPT_NAME} [OPTIONS]

Report CPU, memory, disk and process statistics of a Linux server.

Options:
  --interval SECONDS  CPU sampling interval, from 0.1 to 3600 (default: 1)
  --disk PATH         Mount point, or any path inside it, to analyze (default: /)
  --version           Show the script version and exit
  -h, --help          Show this help and exit

Environment:
  NO_COLOR            Disable colored output when set to a non-empty value

Exit codes:
  0  Report generated (metrics that could not be read are shown as N/A)
  1  Unsupported system or missing dependency
  2  Invalid command line argument
HELP
}

print_error() {
    printf '%s: error: %s\n' "$SCRIPT_NAME" "$1" >&2
}

fail_usage() {
    print_error "$1"
    printf "Try '%s --help' for more information.\n" "$SCRIPT_NAME" >&2
    exit "$EXIT_USAGE"
}

# Accept plain decimal numbers between 0.1 and 3600, with up to 3 decimals.
is_valid_interval() {
    local value="$1" fraction milliseconds

    [[ "$value" =~ ^([0-9]{1,4})(\.([0-9]{1,3}))?$ ]] || return 1
    fraction="${BASH_REMATCH[3]:-}000"
    # The 10# prefix keeps values such as "08" from being read as octal.
    milliseconds=$(( 10#${BASH_REMATCH[1]} * 1000 + 10#${fraction:0:3} ))
    (( milliseconds >= 100 && milliseconds <= 3600000 ))
}

parse_arguments() {
    while (( $# > 0 )); do
        case "$1" in
            -h|--help)
                show_help
                exit 0
                ;;
            --version)
                printf '%s %s\n' "$SCRIPT_NAME" "$VERSION"
                exit 0
                ;;
            --interval|--disk)
                [[ -n "${2:-}" ]] || fail_usage "option '$1' requires a value"
                if [[ "$1" == "--interval" ]]; then
                    CPU_INTERVAL="$2"
                else
                    DISK_PATH="$2"
                fi
                shift 2
                ;;
            *)
                fail_usage "unknown argument '$1'"
                ;;
        esac
    done

    is_valid_interval "$CPU_INTERVAL" ||
        fail_usage "invalid interval '${CPU_INTERVAL}': expected a number from 0.1 to 3600"
    [[ -e "$DISK_PATH" ]] ||
        fail_usage "disk path '${DISK_PATH}' does not exist or is not accessible"
}

# ------------------------------------------------------------------------------
# Environment checks
# ------------------------------------------------------------------------------

check_environment() {
    local command_name
    local missing=""

    if [[ ! -d "$PROC_DIR" ]]; then
        print_error "${PROC_DIR} not found: this script only runs on Linux"
        exit "$EXIT_FAILURE"
    fi

    for command_name in awk df ps sleep; do
        command -v "$command_name" >/dev/null 2>&1 || missing+=" ${command_name}"
    done

    if [[ -n "$missing" ]]; then
        print_error "missing required command(s):${missing}"
        printf '%s\n' \
            "Install them with your package manager. Usual packages:" \
            "  ps         procps (Debian, Ubuntu) or procps-ng (Fedora, RHEL family, Arch)" \
            "  df, sleep  coreutils" \
            "  awk        gawk or mawk" >&2
        exit "$EXIT_FAILURE"
    fi
}

# Use colors only on interactive terminals, so pipes and log files stay clean.
setup_colors() {
    [[ -t 1 && -z "${NO_COLOR:-}" && "${TERM:-dumb}" != "dumb" ]] || return 0

    COLOR_RESET=$'\033[0m'
    COLOR_TITLE=$'\033[1;36m'
    COLOR_OK=$'\033[32m'
    COLOR_WARNING=$'\033[33m'
    COLOR_CRITICAL=$'\033[1;31m'
}

# ------------------------------------------------------------------------------
# Formatting helpers
# ------------------------------------------------------------------------------

is_integer() {
    [[ "$1" =~ ^[0-9]+$ ]]
}

# Print PART as a percentage of TOTAL, rounded to one decimal place.
# Bash has no floating point, so the calculation is done in tenths of a percent.
calculate_percent() {
    local part="$1" total="$2" tenths

    if ! is_integer "$part" || ! is_integer "$total" || (( total == 0 )); then
        printf '%s' "$NOT_AVAILABLE"
        return
    fi

    tenths=$(( (part * 1000 + total / 2) / total ))
    printf '%d.%d' "$(( tenths / 10 ))" "$(( tenths % 10 ))"
}

# Convert KiB to the largest suitable binary unit (1 GiB = 1024 MiB).
format_size() {
    local kib="$1" unit="KiB" divisor=1 tenths

    if ! is_integer "$kib"; then
        printf '%s' "$NOT_AVAILABLE"
        return
    fi

    if (( kib >= 1024 ** 3 )); then
        unit="TiB" divisor=$(( 1024 ** 3 ))
    elif (( kib >= 1024 ** 2 )); then
        unit="GiB" divisor=$(( 1024 ** 2 ))
    elif (( kib >= 1024 )); then
        unit="MiB" divisor=1024
    fi

    tenths=$(( (kib * 10 + divisor / 2) / divisor ))
    printf '%d.%d %s' "$(( tenths / 10 ))" "$(( tenths % 10 ))" "$unit"
}

# Print "N unit" or "N units".
pluralize() {
    if (( $1 == 1 )); then
        printf '%d %s' "$1" "$2"
    else
        printf '%d %ss' "$1" "$2"
    fi
}

print_line() {
    local line
    printf -v line '%*s' "$REPORT_WIDTH" ''
    printf '%s\n' "${line// /$1}"
}

print_banner() {
    local text="$1"
    local padding=$(( (REPORT_WIDTH - ${#text}) / 2 ))

    print_line "="
    printf '%*s%s%s%s\n' "$padding" '' "$COLOR_TITLE" "$text" "$COLOR_RESET"
    print_line "="
}

print_section() {
    printf '\n%s%s%s\n' "$COLOR_TITLE" "$1" "$COLOR_RESET"
    print_line "-"
}

print_row() {
    printf '%-18s%s\n' "$1" "$2"
}

# Print a percentage colored by severity. Expects a number without the % sign.
print_percent_row() {
    local label="$1" percent="$2" color="$COLOR_OK"
    local whole="${percent%%.*}"

    if ! is_integer "$whole"; then
        print_row "$label" "$NOT_AVAILABLE"
        return
    fi

    if (( whole >= CRITICAL_PERCENT )); then
        color="$COLOR_CRITICAL"
    elif (( whole >= WARNING_PERCENT )); then
        color="$COLOR_WARNING"
    fi
    print_row "$label" "${color}${percent}%${COLOR_RESET}"
}

# ------------------------------------------------------------------------------
# Data collection
# ------------------------------------------------------------------------------

# Print the first line of a file, or fail if it is unreadable or empty.
read_first_line() {
    local line=""

    [[ -r "$1" ]] || return 1
    IFS= read -r line < "$1" 2>/dev/null
    [[ -n "$line" ]] || return 1
    printf '%s' "$line"
}

get_os_name() {
    local file name

    for file in "${OS_RELEASE_FILES[@]}"; do
        [[ -r "$file" ]] || continue
        # The file is parsed, not sourced, so its content is never executed.
        name="$(awk '
            /^PRETTY_NAME=/ {
                sub(/^PRETTY_NAME=/, "")
                gsub(/^["\047]|["\047]$/, "")
                print
                exit
            }' "$file")"
        if [[ -n "$name" ]]; then
            printf '%s' "$name"
            return
        fi
    done
    printf '%s' "$NOT_AVAILABLE"
}

get_uptime() {
    local seconds days hours minutes

    seconds="$(read_first_line "${PROC_DIR}/uptime")"
    seconds="${seconds%%.*}"
    if ! is_integer "$seconds"; then
        printf '%s' "$NOT_AVAILABLE"
        return
    fi

    days=$(( seconds / 86400 ))
    hours=$(( seconds % 86400 / 3600 ))
    minutes=$(( seconds % 3600 / 60 ))

    if (( days > 0 )); then
        printf '%s, %s' "$(pluralize "$days" day)" "$(pluralize "$hours" hour)"
    elif (( hours > 0 )); then
        printf '%s, %s' "$(pluralize "$hours" hour)" "$(pluralize "$minutes" minute)"
    else
        pluralize "$minutes" minute
    fi
}

# Print "IDLE TOTAL", in clock ticks accumulated since boot.
# The first line of /proc/stat already adds up every CPU core.
read_cpu_ticks() {
    local label user nice system idle iowait irq softirq steal _

    # Fields 9 and 10 (guest, guest_nice) are ignored on purpose: the kernel
    # already includes them in user and nice.
    read -r label user nice system idle iowait irq softirq steal _ \
        <<< "$(read_first_line "${PROC_DIR}/stat")"
    [[ "$label" == "cpu" ]] && is_integer "$idle" || return 1

    printf '%d %d' \
        "$(( idle + ${iowait:-0} ))" \
        "$(( user + nice + system + idle + ${iowait:-0} + ${irq:-0} + ${softirq:-0} + ${steal:-0} ))"
}

# The counters only grow since boot, so the current usage is the difference
# between two samples taken CPU_INTERVAL seconds apart.
get_cpu_usage() {
    local first second first_idle first_total second_idle second_total
    local idle_delta total_delta

    if ! first="$(read_cpu_ticks)" || ! sleep "$CPU_INTERVAL" ||
        ! second="$(read_cpu_ticks)"; then
        printf '%s' "$NOT_AVAILABLE"
        return
    fi

    read -r first_idle first_total <<< "$first"
    read -r second_idle second_total <<< "$second"
    idle_delta=$(( second_idle - first_idle ))
    total_delta=$(( second_total - first_total ))

    if (( total_delta <= 0 )); then
        printf '%s' "$NOT_AVAILABLE"
        return
    fi

    # iowait is not strictly monotonic, so keep the result between 0 and 100%.
    (( idle_delta < 0 )) && idle_delta=0
    (( idle_delta > total_delta )) && idle_delta=$total_delta

    calculate_percent "$(( total_delta - idle_delta ))" "$total_delta"
}

# Print "TOTAL AVAILABLE FREE" in KiB. Unknown values are printed as N/A.
read_memory() {
    awk -v na="$NOT_AVAILABLE" '
        { value[$1] = $2 }
        END {
            total = ("MemTotal:" in value) ? value["MemTotal:"] : na
            free = ("MemFree:" in value) ? value["MemFree:"] : na
            available = na
            if ("MemAvailable:" in value) {
                available = value["MemAvailable:"]
            } else if (free != na) {
                # Kernels older than 3.14 do not report MemAvailable: estimate it.
                available = free + value["Buffers:"] + value["Cached:"] \
                    + value["SReclaimable:"] - value["Shmem:"]
                available = sprintf("%.0f", available < free ? free : available)
            }
            print total, available, free
        }' "${PROC_DIR}/meminfo" 2>/dev/null
}

# Print "TOTAL USED AVAILABLE PERCENT MOUNT_POINT" (sizes in KiB) for a path.
# Taking the path as a parameter allows reporting several disks in the future.
read_disk() {
    # -P keeps each filesystem on one line. Columns are located relative to the
    # capacity column, so device names and mount points may contain spaces.
    df -Pk -- "$1" 2>/dev/null | awk '
        NR == 2 {
            for (i = 5; i <= NF; i++) {
                if ($i ~ /^([0-9]+%|-)$/) {
                    mount = $(i + 1)
                    for (j = i + 2; j <= NF; j++) mount = mount " " $j
                    sub(/%/, "", $i)
                    print $(i - 3), $(i - 2), $(i - 1), $i, mount
                    exit
                }
            }
        }'
}

# Print the processes using most of a ps column (pcpu or pmem), one per line,
# as "PID USER VALUE COMMAND".
read_top_processes() {
    local metric="$1"
    # The subshell running this function, parent of the ps and awk below.
    local collector_pid="$BASHPID"

    # The script and its helpers are left out: a process that has just started
    # shows a misleadingly high CPU percentage. Other children of the script are
    # kept, because in a container it may be PID 1, the ancestor of everything.
    ps -eo "pid=,ppid=,user:32=,${metric}=,comm=" --sort="-${metric}" 2>/dev/null |
        awk -v script="$$" -v collector="$collector_pid" -v limit="$TOP_PROCESS_COUNT" '
            function belongs_to_script(pid,    depth) {
                if (pid == script) return 1
                for (depth = 0; depth < 8; depth++) {
                    if (pid == collector) return 1
                    if (!(pid in parent)) return 0
                    pid = parent[pid]
                }
                return 0
            }
            {
                parent[$1] = $2
                pids[NR] = $1
                command = $0
                for (i = 1; i <= 4; i++) sub(/^[ \t]*[^ \t]+[ \t]+/, "", command)
                rows[NR] = $1 " " $3 " " $4 " " command
            }
            END {
                for (i = 1; i <= NR && printed < limit; i++) {
                    if (belongs_to_script(pids[i])) continue
                    print rows[i]
                    printed++
                }
            }'
}

# ------------------------------------------------------------------------------
# Report sections
# ------------------------------------------------------------------------------

report_system() {
    local host_name kernel

    # Read from /proc because the hostname command is not installed everywhere.
    host_name="$(read_first_line "${PROC_DIR}/sys/kernel/hostname")" ||
        host_name="$NOT_AVAILABLE"
    kernel="$(read_first_line "${PROC_DIR}/sys/kernel/osrelease")" ||
        kernel="$NOT_AVAILABLE"

    print_section "SYSTEM INFORMATION"
    print_row "Hostname:" "$host_name"
    print_row "Operating System:" "$(get_os_name)"
    print_row "Kernel:" "$kernel"
    print_row "Uptime:" "$(get_uptime)"
}

report_cpu() {
    print_section "CPU USAGE"
    print_percent_row "Total CPU Usage:" "$(get_cpu_usage)"
}

report_memory() {
    local total available free
    local used="$NOT_AVAILABLE"

    read -r total available free <<< "$(read_memory)"

    # "Used" is what applications cannot get back. Cache and buffers are not
    # counted, because the kernel releases them when memory is needed.
    if is_integer "$total" && is_integer "$available" && (( total >= available )); then
        used=$(( total - available ))
    fi

    print_section "MEMORY USAGE"
    print_row "Total:" "$(format_size "$total")"
    print_row "Used:" "$(format_size "$used")"
    print_row "Available:" "$(format_size "$available")"
    print_row "Free:" "$(format_size "$free")"
    print_percent_row "Usage:" "$(calculate_percent "$used" "$total")"
}

report_disk() {
    local path="$1" total used available percent mount_point

    read -r total used available percent mount_point <<< "$(read_disk "$path")"

    print_section "DISK USAGE"
    print_row "Filesystem:" "${mount_point:-$NOT_AVAILABLE}"
    [[ "$path" == "$mount_point" ]] || print_row "Requested path:" "$path"
    print_row "Total:" "$(format_size "$total")"
    print_row "Used:" "$(format_size "$used")"
    print_row "Available:" "$(format_size "$available")"
    print_percent_row "Usage:" "$percent"
}

report_top_processes() {
    local title="$1" column="$2" metric="$3"
    local processes pid user value command_name

    print_section "$title"
    processes="$(read_top_processes "$metric")"
    if [[ -z "$processes" ]]; then
        printf '%s\n' "$NOT_AVAILABLE"
        return
    fi

    printf '%-9s%-17s%-9s%s\n' "PID" "USER" "$column" "COMMAND"
    while read -r pid user value command_name; do
        printf '%-9s%-17.16s%-9s%s\n' "$pid" "$user" "$value" "$command_name"
    done <<< "$processes"
}

main() {
    parse_arguments "$@"
    check_environment
    setup_colors

    print_banner "LINUX SERVER PERFORMANCE STATS"
    report_system
    report_cpu
    report_memory
    report_disk "$DISK_PATH"
    report_top_processes "TOP ${TOP_PROCESS_COUNT} PROCESSES BY CPU" "CPU%" pcpu
    report_top_processes "TOP ${TOP_PROCESS_COUNT} PROCESSES BY MEMORY" "MEM%" pmem
    printf '\n'
    print_banner "END OF REPORT"
}

# Run only when executed, not when sourced by the test suite.
if [[ "${BASH_SOURCE[0]:-$0}" == "$0" ]]; then
    main "$@"
fi
