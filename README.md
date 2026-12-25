# Linux Server Performance Stats

**English** | [Português (Brasil)](README.pt-BR.md)

`server-stats.sh` is a single-file Bash script that reports the basic performance statistics of a Linux server in the terminal.

## Project Overview

The script answers the first questions of a server check: how busy is the CPU, how much memory and disk are left, and which processes use the most resources. It relies on tools that ship with most Linux distributions, does not need root, and installs nothing.

Project page: https://roadmap.sh/projects/server-stats, a project idea from roadmap.sh.

## Features

- Total CPU usage across all cores, measured over a configurable interval.
- Memory usage based on *available* memory, so cache is not mistaken for used memory.
- Disk usage of the root filesystem or of any path you choose.
- Top 5 processes by CPU and by memory.
- Hostname, operating system, kernel version and uptime.
- Percentages colored by severity: green below 70%, yellow from 70%, red from 90%. Colors are turned off when the output is not a terminal or when `NO_COLOR` is set.
- Metrics that cannot be read are shown as `N/A`, and the rest of the report is still generated.

## Requirements

- Linux with `/proc` mounted.
- Bash 4.0 or later. The oldest version tested is 5.1.
- `awk`, `df`, `ps` (from procps or procps-ng) and `sleep`.

Servers usually have all of these. Minimal container images often lack `ps`:

| Distribution | Command |
| --- | --- |
| Debian, Ubuntu | `sudo apt install procps` |
| Fedora, CentOS Stream, Rocky Linux, AlmaLinux | `sudo dnf install procps-ng` |
| Arch Linux | `sudo pacman -S procps-ng` |

The script checks its dependencies at startup and lists any that are missing.

## Supported Linux Distributions

The full test suite was run on these systems on December 25, 2026:

| Distribution | Environment | Bash | procps-ng | Result |
| --- | --- | --- | --- | --- |
| Ubuntu 24.04 | Virtual machine | 5.2 | 4.0.4 | Passed |
| Ubuntu 22.04 | Container | 5.1 | 3.3.17 | Passed |
| Debian 12 | Container | 5.2 | 4.0.2 | Passed |
| Rocky Linux 9 | Container | 5.1 | 3.3.17 | Passed |
| AlmaLinux 9 | Container | 5.1 | 3.3.17 | Passed |
| Arch Linux | Container | 5.3 | 4.0.8 | Passed |

Containers share the kernel of the host, so those runs validate the userland tools of each distribution, not its kernel.

Fedora and CentOS Stream provide the same tools and are expected to work, but the full suite has not been run on them yet. Alpine Linux is not supported by default, because its BusyBox `ps` lacks the required options.

## Installation

```bash
git clone https://github.com/gustavo-h-probst/linux-server-performance-stats.git
cd linux-server-performance-stats
chmod +x server-stats.sh
```

## Usage

```bash
# Full report with the default options
./server-stats.sh

# Measure CPU usage over 2 seconds
./server-stats.sh --interval 2

# Analyze the filesystem that contains /var
./server-stats.sh --disk /var

# Save a report without color codes
./server-stats.sh > report.log
```

## Command Line Options

| Option | Description | Default |
| --- | --- | --- |
| `--interval SECONDS` | CPU sampling interval, from 0.1 to 3600 | `1` |
| `--disk PATH` | Mount point, or any path inside it, to analyze | `/` |
| `--version` | Show the script version and exit | |
| `-h`, `--help` | Show the help and exit | |

| Exit code | Meaning |
| --- | --- |
| `0` | Report generated |
| `1` | Unsupported system or missing dependency |
| `2` | Invalid command line argument |

## Example Output

Output of `./server-stats.sh --interval 2` in a Debian 12 container running a few demo processes:

```text
========================================================
             LINUX SERVER PERFORMANCE STATS
========================================================

SYSTEM INFORMATION
--------------------------------------------------------
Hostname:         demo-server
Operating System: Debian GNU/Linux 12 (bookworm)
Kernel:           6.18.44-fc-v5705
Uptime:           6 minutes

CPU USAGE
--------------------------------------------------------
Total CPU Usage:  6.3%

MEMORY USAGE
--------------------------------------------------------
Total:            15.7 GiB
Used:             675.8 MiB
Available:        15.1 GiB
Free:             14.9 GiB
Usage:            4.2%

DISK USAGE
--------------------------------------------------------
Filesystem:       /
Total:            252.0 GiB
Used:             12.2 GiB
Available:        56.7 GiB
Usage:            18%

TOP 5 PROCESSES BY CPU
--------------------------------------------------------
PID      USER             CPU%     COMMAND
8        root             25.7     perl
13       nobody           0.7      python3
7        root             0.7      python3
9        root             0.0      tail
10       root             0.0      sleep

TOP 5 PROCESSES BY MEMORY
--------------------------------------------------------
PID      USER             MEM%     COMMAND
8        root             0.8      perl
13       nobody           0.1      python3
7        root             0.1      python3
11       root             0.0      su
9        root             0.0      tail

========================================================
                     END OF REPORT
========================================================
```

## Technical Implementation

### CPU

The first line of `/proc/stat` holds the time that all cores together have spent in each state since boot. A single reading would only give the average since boot, so the script takes two samples and compares them:

```text
idle  = idle + iowait
total = user + nice + system + idle + iowait + irq + softirq + steal
usage = 100 * (total_delta - idle_delta) / total_delta
```

The result always stays between 0% and 100%, whatever the number of cores. `guest` and `guest_nice` are left out because the kernel already includes them in `user` and `nice`.

### Memory

Values come from `/proc/meminfo`:

```text
used  = MemTotal - MemAvailable
usage = 100 * used / MemTotal
```

Linux uses idle memory as disk cache and releases it on demand. `MemAvailable` takes this into account, while `MemFree` does not. On kernels older than 3.14, which do not report `MemAvailable`, it is estimated from free memory, buffers, page cache and reclaimable slab.

### Disk

Values come from `df -Pk`, whose POSIX format keeps each filesystem on one line. The percentage is the one reported by `df`: used space divided by used plus available space, rounded up. Used plus available can be less than the total, because some filesystems reserve blocks for root.

### Processes

Both lists come from `ps`, sorted by `pcpu` or `pmem`. The script leaves itself and its helper commands out of the lists.

`ps` reports the CPU usage of a process as an average over its lifetime, not over the sampling interval. It is relative to one core, so a multithreaded process can exceed 100%.

### Design Decisions

- `set -uo pipefail` is used without `-e`, so one unreadable metric does not abort the report. Errors are handled explicitly.
- `LC_ALL=C` keeps number formats and command output consistent on servers in any language.
- Sizes use binary units (1 GiB = 1024 MiB), like `free -h` and `df -h`.
- `/etc/os-release` is parsed instead of sourced, so its content is never executed.

### Known Limitations

- Inside a container, CPU, memory and uptime describe the host, because `/proc` does not reflect container limits.
- One filesystem is analyzed per run.
- `ps` shows process names cut to 15 characters, a kernel limit. User names are cut to 16 to keep the columns aligned.

## Project Structure

```text
linux-server-performance-stats/
├── server-stats.sh             # The script
├── README.md                   # Documentation in English
├── README.pt-BR.md             # Documentation in Portuguese
├── LICENSE
├── .gitignore
└── tests/
    └── test-server-stats.sh    # Automated tests
```

## Testing

```bash
./tests/test-server-stats.sh
```

The suite is plain Bash and needs no framework or root access. It has two parts:

- **Unit tests** replace `/proc` with fixture files and mock `df`, `ps` and `sleep`, so calculations are checked against known values.
- **End-to-end tests** run the real script and check exit codes, arguments, missing dependencies, unprivileged execution and the order of the process lists.

Both scripts also pass [ShellCheck](https://www.shellcheck.net/):

```bash
shellcheck -x -P SCRIPTDIR server-stats.sh tests/test-server-stats.sh
```

## Future Improvements

- Report several disks in one run.
- Configurable alerts for CPU, memory and disk usage.
- JSON output.
- Metric history and scheduled runs with cron.
- Network statistics.
- Monitoring of specific processes.
- Integration with monitoring tools.

## License

Distributed under the MIT License. See [LICENSE](LICENSE).
