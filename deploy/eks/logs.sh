#!/usr/bin/env bash
set -euo pipefail

usage() {
    cat <<'EOF'
Usage: deploy/eks/logs.sh [all|freeswitch|event-publisher|lead-service|postgres] [kubectl logs options]

Default: follow the FreeSWITCH, event-publisher and lead-service logs together.
Examples:
  deploy/eks/logs.sh
  deploy/eks/logs.sh event-publisher
  deploy/eks/logs.sh lead-service --since=30m --tail=-1 --follow=false
  deploy/eks/logs.sh postgres --tail=100 --follow=false

Set TELEPHONY_STATE_DIR to use a different private state directory.
Ctrl+C stops the live log stream.
EOF
}

case "${1:-}" in
    -h|--help) usage; exit 0 ;;
esac

target=all
if [[ $# -gt 0 && "$1" != -* ]]; then
    target=$1
    shift
fi

case "$target" in
    all)
        log_target=(-l 'app in (telephony-voice,telephony-lead-service)' --all-containers=true --max-log-requests=10)
        ;;
    freeswitch|event-publisher)
        log_target=(deployment/voice -c "$target")
        ;;
    lead-service)
        log_target=(deployment/lead-service -c lead-service)
        ;;
    postgres)
        log_target=(statefulset/postgres -c postgres)
        ;;
    *)
        echo "Unknown log target: $target" >&2
        usage >&2
        exit 2
        ;;
esac

state_dir=${TELEPHONY_STATE_DIR:-"$HOME/.local/state/telephony-infrastructure/eks-develop-mumbai"}
kubeconfig="$state_dir/kubeconfig"
if [[ ! -r "$kubeconfig" ]]; then
    echo "Mumbai kubeconfig is missing or unreadable: $kubeconfig" >&2
    exit 1
fi

exec kubectl --kubeconfig "$kubeconfig" --context telephony-develop-mumbai -n telephony \
    logs "${log_target[@]}" --follow=true --timestamps=true --prefix=true --tail=100 "$@"
