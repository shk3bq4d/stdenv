#!/usr/bin/env bash
# ex: set filetype=sh fenc=utf-8 expandtab ts=4 sw=4 :

set -Eeuo pipefail
shopt -s inherit_errexit
umask 027
export PATH=/usr/local/sbin:/sbin:/usr/local/bin:/bin:/usr/sbin:/usr/bin:~/bin
export PS4='+ ${BASH_SOURCE:-}:${LINENO:-}:${FUNCNAME[0]:-}: ';

export LC_ALL=C

# --- CPU ---------------------------------------------------------------------
# lscpu -p lists one line per logical CPU: CPU,CORE,SOCKET
cpu_topology="$(lscpu -p=CPU,CORE,SOCKET | grep -v '^#')"
logical_cpus="$(wc -l <<<"${cpu_topology}")"
sockets="$(cut -d, -f3 <<<"${cpu_topology}" | sort -u | wc -l)"
physical_cores="$(cut -d, -f2,3 <<<"${cpu_topology}" | sort -u | wc -l)"
threads_per_core=$(( logical_cpus / physical_cores ))
cpu_model="$(lscpu | sed -n 's/^Model name:[[:space:]]*//p' | head -n1)"

if (( threads_per_core > 1 )); then
    ht="yes (${threads_per_core} threads per core)"
else
    ht="no"
fi

echo "=== CPU ==="
echo "Model          : ${cpu_model:-unknown}"
echo "Sockets        : ${sockets}"
echo "Physical cores : ${physical_cores}"
echo "Logical CPUs   : ${logical_cpus}"
echo "Hyperthreading : ${ht}"
echo

# --- RAM ---------------------------------------------------------------------
echo "=== RAM ==="
awk '
    /^MemTotal:/  { total = $2 }
    /^SwapTotal:/ { swap  = $2 }
    END {
        printf "Total          : %.1f GiB\n", total / 1024 / 1024
        printf "Swap           : %.1f GiB\n", swap  / 1024 / 1024
    }
' /proc/meminfo
echo

# --- Disks -------------------------------------------------------------------
# Whole disks only (-d), excluding ram (1), loop (7) and cdrom (11) devices
echo "=== Disks ==="
lsblk -d -e 1,7,11 -o NAME,SIZE,TYPE,ROTA,TRAN,MODEL
lsblk -d -b -n -e 1,7,11 -o SIZE,TYPE \
    | awk '$2 == "disk" { sum += $1 } END { printf "Total          : %.1f GiB\n", sum / 1024 / 1024 / 1024 }'
