#!/usr/bin/env bash
# ex: set filetype=sh fenc=utf-8 expandtab ts=4 sw=4 :

set -Eeuo pipefail
shopt -s inherit_errexit
umask 027
export PATH=/usr/local/sbin:/sbin:/usr/local/bin:/bin:/usr/sbin:/usr/bin:~/bin
export PS4='+ ${BASH_SOURCE:-}:${LINENO:-}:${FUNCNAME[0]:-}: ';

TMPDIR=$(mktemp -d)
trap 'rm -rf "$TMPDIR"' EXIT

# --field-selector=spec.nodeName=NODENAME -A

if [[ $# -eq 0 ]]; then
    ARGS=( "--all-namespaces" )
else
    ARGS=( "$@" )
fi

kube_global_args() {
  local -A takes_value=(
    [--context]=1 [--kubeconfig]=1 [--cluster]=1 [--user]=1 [--as]=1
    [--as-group]=1 [--as-uid]=1 [--server]=1 [-s]=1 [--token]=1
    [--request-timeout]=1 [--certificate-authority]=1 [--tls-server-name]=1
    [--client-certificate]=1 [--client-key]=1 [--cache-dir]=1
  )
  local -A boolean=( [--insecure-skip-tls-verify]=1 [--disable-compression]=1 )
  local a name

  KUBE_GLOBAL=()
  while (( $# )); do
    a=$1; name=${a%%=*}
    if [[ -n ${takes_value[$name]:-} ]]; then
      if [[ $a == *=* ]]; then KUBE_GLOBAL+=("$a")
      else KUBE_GLOBAL+=("$a" "$2"); shift
      fi
    elif [[ -n ${boolean[$name]:-} ]]; then
      KUBE_GLOBAL+=("$a")
    fi
    shift
  done
}
kube_global_args "${ARGS[@]}"

# true if the caller already pinned a namespace scope
has_namespace_flag() {
  local a
  for a in "$@"; do
    case $a in
      -n|--namespace|-n=*|--namespace=*|-A|--all-namespaces|--all-namespaces=*)
        return 0 ;;
    esac
  done
  return 1
}

# Fetch once, reuse for all three views
kubectl get pods  "${ARGS[@]}"        -o json > "$TMPDIR/pods.json"
if ! has_namespace_flag "${ARGS[@]}" &&
   [[ $(jq '.items | length' "$TMPDIR/pods.json") -eq 0 ]]; then
  ARGS+=( --all-namespaces )
  kubectl get pods "${ARGS[@]}" -o json > "$TMPDIR/pods.json"
fi
kubectl get nodes "${KUBE_GLOBAL[@]}" -o json > "$TMPDIR/nodes.json"
# metrics-server is optional: degrade to "-" when the api is not served
kubectl get --raw /apis/metrics.k8s.io/v1beta1/nodes "${KUBE_GLOBAL[@]}" \
  > "$TMPDIR/nodeusage.json" 2>/dev/null || echo '{"items":[]}' > "$TMPDIR/nodeusage.json"

#cat $TMPDIR/pods.json
#cat $TMPDIR/nodes.json
#exit 0

# Usage: <tsv on stdin> | print_table "<comma-separated 1-based column indices to right-align>"
print_table() {
  awk -F'\t' -v rjust="$1" '
    BEGIN {
      n = split(rjust, r, ",")
      for (i = 1; i <= n; i++) rmap[r[i]] = 1
    }
    {
      for (i = 1; i <= NF; i++) {
        data[NR, i] = $i
        if (length($i) > w[i]) w[i] = length($i)
      }
      if (NF > maxnf) maxnf = NF
      nr = NR
    }
    END {
      for (row = 1; row <= nr; row++) {
        line = ""
        for (i = 1; i <= maxnf; i++) {
          cell = data[row, i]
          pad = w[i] - length(cell)
          if (rmap[i]) { for (j = 0; j < pad; j++) cell = " " cell }
          else         { for (j = 0; j < pad; j++) cell = cell " " }
          line = line (i > 1 ? "  " : "") cell
        }
        print line
      }
    }'
}

JQ_CONV='
# Parse a k8s resource.Quantity into units of 10^$exp10 (rounded up).
# Handles decimal SI (n u m k M G T P E), binary SI (Ki..Ei) and
# exponent notation (1e3); "1E" is exa, not an exponent.
def qty_to(exp10):
  if . == null then 0
  else
    tostring as $q
    | ($q | capture("^(?<num>[-+]?(?:[0-9]+\\.?[0-9]*|\\.[0-9]+)(?:[eE][-+]?[0-9]+)?)(?<suf>[a-zA-Z]*)$")
        // error("invalid quantity: \($q)")) as $p
    | ($p.num | tonumber) as $n
    | ({"n":-9,"u":-6,"m":-3,"":0,"k":3,"M":6,"G":9,"T":12,"P":15,"E":18}
       | .[$p.suf]) as $dec
    | ({"Ki":10,"Mi":20,"Gi":30,"Ti":40,"Pi":50,"Ei":60}
       | .[$p.suf]) as $bin
    | if $dec != null then
        ($dec - exp10) as $s
        | (if $s >= 0 then $n * pow(10; $s) else $n / pow(10; -$s) end)
      elif $bin != null then
        ($n * pow(2; $bin)) as $b
        | (if exp10 >= 0 then $b / pow(10; exp10) else $b * pow(10; -exp10) end)
      else error("unknown quantity suffix: \($q)")
      end
    | ceil
  end;

def cpu_to_m: qty_to(-3);
def mem_to_b: qty_to(0);

# approximates the STATUS column of "kubectl get pods"
def pod_status:
  (.status.phase // "-") as $phase
  # a successfully completed init container is not a status
  | ([ (.status.initContainerStatuses // [])[]
       | .state.waiting.reason
         // (if (.state.terminated.exitCode // 0) != 0
             then "Init:\(.state.terminated.reason)" else empty end) ] | first) as $init
  # likewise a sidecar that exited 0 while the pod still runs
  | ([ (.status.containerStatuses // [])[]
       | .state.waiting.reason
         // (if (.state.terminated.exitCode // 0) != 0 or $phase != "Running"
             then .state.terminated.reason else empty end) ] | first) as $main
  | if .metadata.deletionTimestamp then "Terminating"
    else ($init // $main // .status.reason // $phase) end;

def fmt_cpu_m: "\(.)m";
def fmt_mem_mi: "\((./1048576)|floor)Mi";
def fmt_cpu_m_opt: if . == null then "-" else fmt_cpu_m end;
def fmt_mem_mi_opt: if . == null then "-" else fmt_mem_mi end;
'

echo "### Per-container detail ###"
jq -r "
$JQ_CONV
[\"NAMESPACE\",\"PODNAME\",\"CONTAINER\",\"NODE\",\"STATUS\",\"CPU_REQ\",\"CPU_LIM\",\"MEM_REQ\",\"MEM_LIM\"],
((if .kind == \"List\" or .kind == \"PodList\" then .items else [.] end)[]
  | .metadata.namespace as \$ns
  | .metadata.name as \$pod
  | .spec.nodeName as \$node
  | pod_status as \$status
  | .spec.containers[]
  | [\$ns, \$pod, .name, (\$node // \"-\"), \$status,
     (.resources.requests.cpu // \"-\"),
     (.resources.limits.cpu // \"-\"),
     (.resources.requests.memory // \"-\"),
     (.resources.limits.memory // \"-\")]
) | @tsv" "$TMPDIR/pods.json" | print_table "6,7,8,9"


echo
echo "### Per-node totals ###"
#TAINT_EXCLUDE_REGEX="${TAINT_EXCLUDE_REGEX:-}"
#LABEL_EXCLUDE_REGEX="${LABEL_EXCLUDE_REGEX:-}"
TAINT_EXCLUDE_REGEX='kubernetes\.io'
LABEL_EXCLUDE_REGEX='kubernetes\.io'

jq -r --slurpfile nodes "$TMPDIR/nodes.json" \
      --slurpfile usage "$TMPDIR/nodeusage.json" \
      --arg taint_exclude "$TAINT_EXCLUDE_REGEX" \
      --arg label_exclude "$LABEL_EXCLUDE_REGEX" "
$JQ_CONV

def key_excluded(re):
  (re != \"\") and (.key | test(re));

def fmt_taints:
  map(select(key_excluded(\$taint_exclude) | not))
  | map(if (.value // \"\") != \"\"
        then \"\(.key)=\(.value):\(.effect)\"
        else \"\(.key):\(.effect)\"
        end)
  | join(\",\")
  | if . == \"\" then \"-\" else . end;

def fmt_labels:
  to_entries
  | map(select(key_excluded(\$label_exclude) | not))
  | map(\"\(.key)=\(.value)\")
  | join(\",\")
  | if . == \"\" then \"-\" else . end;

(\$nodes[0].items | map({
    key: .metadata.name,
    value: {
      alloc_cpu: (.status.allocatable.cpu | cpu_to_m),
      alloc_mem: (.status.allocatable.memory | mem_to_b),
      cap_cpu:   (.status.capacity.cpu | cpu_to_m),
      cap_mem:   (.status.capacity.memory | mem_to_b),
      taints:    (.spec.taints // [] | fmt_taints),
      labels:    (.metadata.labels // {} | fmt_labels)
    }
  }) | from_entries) as \$nodemap
| (\$usage[0].items | map({
    key: .metadata.name,
    value: {
      use_cpu: (.usage.cpu | cpu_to_m),
      use_mem: (.usage.memory | mem_to_b)
    }
  }) | from_entries) as \$usemap
| [(if .kind == \"List\" or .kind == \"PodList\" then .items else [.] end)[]
    | .metadata.name as \$pod
    | (.metadata.namespace // \"default\") as \$ns
    | .spec.nodeName as \$node
    | .spec.containers[]
    | {
        node: (\$node // \"PendingPods\"),
        pod: \$pod,
        ns: \$ns,
        cpu_req: (.resources.requests.cpu | cpu_to_m),
        cpu_lim: (.resources.limits.cpu | cpu_to_m),
        mem_req: (.resources.requests.memory | mem_to_b),
        mem_lim: (.resources.limits.memory | mem_to_b)
      }]
  | group_by(.node)
  | map({
      node: .[0].node,
      pods: (map(.pod) | unique | length),
      containers: length,
      cpu_req: (map(.cpu_req) | add),
      cpu_lim: (map(.cpu_lim) | add),
      mem_req: (map(.mem_req) | add),
      mem_lim: (map(.mem_lim) | add),
      use_cpu: (\$usemap[.[0].node].use_cpu),
      use_mem: (\$usemap[.[0].node].use_mem),
      alloc_cpu: (\$nodemap[.[0].node].alloc_cpu // 0),
      alloc_mem: (\$nodemap[.[0].node].alloc_mem // 0),
      cap_cpu:   (\$nodemap[.[0].node].cap_cpu // 0),
      cap_mem:   (\$nodemap[.[0].node].cap_mem // 0),
      taints: (if .[0].node == \"PendingPods\"
               then \"-\"
               else (\$nodemap[.[0].node].taints // \"-\") end),
      labels: (if .[0].node == \"PendingPods\"
               then (map(.ns + \"/\" + .pod) | unique | join(\",\"))
               else (\$nodemap[.[0].node].labels // \"-\") end)
    })
  | ([\"NODE\",\"PODS\",\"CONTAINERS\",\"CPU_REQ\",\"CPU_LIM\",\"CPU_USE\",\"MEM_REQ\",\"MEM_LIM\",\"MEM_USE\",\"ALLOC_CPU\",\"ALLOC_MEM\",\"CAP_CPU\",\"CAP_MEM\",\"TAINTS\",\"LABELS\"]),
    (.[] | [.node, (.pods|tostring), (.containers|tostring),
            (.cpu_req|fmt_cpu_m), (.cpu_lim|fmt_cpu_m), (.use_cpu|fmt_cpu_m_opt),
            (.mem_req|fmt_mem_mi), (.mem_lim|fmt_mem_mi), (.use_mem|fmt_mem_mi_opt),
            (.alloc_cpu|fmt_cpu_m), (.alloc_mem|fmt_mem_mi),
            (.cap_cpu|fmt_cpu_m), (.cap_mem|fmt_mem_mi),
            .taints, .labels])
  | @tsv" "$TMPDIR/pods.json" | print_table "2,3,4,5,6,7,8,9,10,11,12,13" |
      sed -E '
/^PendingPods/ s/^(PendingPods(\s+\S+){8}\s+)(\S+\s+){5}/\1/
s/ +$//
'

echo
echo "### Cluster total ###"
jq -r --slurpfile nodes "$TMPDIR/nodes.json" \
      --slurpfile usage "$TMPDIR/nodeusage.json" "
$JQ_CONV
([\$nodes[0].items[] | {
    alloc_cpu: (.status.allocatable.cpu | cpu_to_m),
    alloc_mem: (.status.allocatable.memory | mem_to_b),
    cap_cpu:   (.status.capacity.cpu | cpu_to_m),
    cap_mem:   (.status.capacity.memory | mem_to_b)
  }]) as \$nodetotals
| [(if .kind == \"List\" or .kind == \"PodList\" then .items else [.] end)[]
    | .metadata.name as \$pod
    | .spec.containers[]
    | {
        pod: \$pod,
        cpu_req: (.resources.requests.cpu | cpu_to_m),
        cpu_lim: (.resources.limits.cpu | cpu_to_m),
        mem_req: (.resources.requests.memory | mem_to_b),
        mem_lim: (.resources.limits.memory | mem_to_b)
      }] as \$c
| {
    pods: (\$c | map(.pod) | unique | length),
    containers: (\$c | length),
    cpu_req: (\$c | map(.cpu_req) | add),
    cpu_lim: (\$c | map(.cpu_lim) | add),
    mem_req: (\$c | map(.mem_req) | add),
    mem_lim: (\$c | map(.mem_lim) | add),
    use_cpu: (\$usage[0].items | map(.usage.cpu | cpu_to_m) | add),
    use_mem: (\$usage[0].items | map(.usage.memory | mem_to_b) | add),
    alloc_cpu: (\$nodetotals | map(.alloc_cpu) | add),
    alloc_mem: (\$nodetotals | map(.alloc_mem) | add),
    cap_cpu:   (\$nodetotals | map(.cap_cpu) | add),
    cap_mem:   (\$nodetotals | map(.cap_mem) | add)
  }
| ([\"PODS\",\"CONTAINERS\",\"CPU_REQ\",\"CPU_LIM\",\"CPU_USE\",\"MEM_REQ\",\"MEM_LIM\",\"MEM_USE\",\"ALLOC_CPU\",\"ALLOC_MEM\",\"CAP_CPU\",\"CAP_MEM\"]),
  ([(.pods|tostring), (.containers|tostring),
    (.cpu_req|fmt_cpu_m), (.cpu_lim|fmt_cpu_m), (.use_cpu|fmt_cpu_m_opt),
    (.mem_req|fmt_mem_mi), (.mem_lim|fmt_mem_mi), (.use_mem|fmt_mem_mi_opt),
    (.alloc_cpu|fmt_cpu_m), (.alloc_mem|fmt_mem_mi),
    (.cap_cpu|fmt_cpu_m), (.cap_mem|fmt_mem_mi)])
| @tsv" "$TMPDIR/pods.json" | print_table "1,2,3,4,5,6,7,8,9,10,11,12"



exit $?

set -Eeuo pipefail
shopt -s inherit_errexit
umask 027
export PATH=/usr/local/sbin:/sbin:/usr/local/bin:/bin:/usr/sbin:/usr/bin:~/bin
export PS4='+ ${BASH_SOURCE:-}:${LINENO:-}:${FUNCNAME[0]:-}: ';

if [[ $# -eq 0 ]]; then
    ARGS="--all-namespaces"
else
    ARGS="$@"
fi

kubectl get pods $ARGS -o json | jq -r '
["NAMESPACE","PODNAME","CONTAINER","CPU_REQ","CPU_LIM","MEM_REQ","MEM_LIM"],
(.items[]
  | .metadata.namespace as $ns
  | .metadata.name as $pod
  | .spec.containers[]
  | [$ns, $pod, .name,
     (.resources.requests.cpu // "-"),
     (.resources.limits.cpu // "-"),
     (.resources.requests.memory // "-"),
     (.resources.limits.memory // "-")]
) | @tsv' | column -t
