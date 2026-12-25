#!/usr/bin/env bash
set -euo pipefail

usage() {
    cat <<'EOF'
Usage: deploy/eks/pgadmin.sh [--no-open]

Open a localhost-only PostgreSQL tunnel and launch pgAdmin on macOS.
Use --no-open to keep the tunnel in the terminal without opening pgAdmin.
Set TELEPHONY_STATE_DIR to use a different private state directory.
Ctrl+C closes the tunnel.
EOF
}

open_pgadmin=true
case "${1:-}" in
    -h|--help) usage; exit 0 ;;
    --no-open) open_pgadmin=false; shift ;;
    '') ;;
    *) usage >&2; exit 2 ;;
esac
if [[ $# -ne 0 ]]; then
    usage >&2
    exit 2
fi

state_dir=${TELEPHONY_STATE_DIR:-"$HOME/.local/state/telephony-infrastructure/eks-develop-mumbai"}
kubeconfig="$state_dir/kubeconfig"
if [[ ! -r "$kubeconfig" ]]; then
    echo "Mumbai kubeconfig is missing or unreadable: $kubeconfig" >&2
    exit 1
fi

# Keep ownership of the child process so Ctrl+C closes only this tunnel.
umask 077
tunnel_log=$(mktemp "${TMPDIR:-/tmp}/telephony-postgres.XXXXXXXX")
tunnel_pid=''
cleanup() {
    if [[ -n "$tunnel_pid" ]]; then
        kill "$tunnel_pid" 2>/dev/null || true
        wait "$tunnel_pid" 2>/dev/null || true
    fi
    rm -f "$tunnel_log"
}
trap cleanup EXIT
trap 'exit 130' INT
trap 'exit 143' TERM

kubectl --kubeconfig "$kubeconfig" --context telephony-develop-mumbai -n telephony \
    port-forward --address 127.0.0.1 svc/postgres 15432:5432 > "$tunnel_log" 2>&1 &
tunnel_pid=$!

for ((attempt=1; attempt<=60; attempt++)); do
    if ! kill -0 "$tunnel_pid" 2>/dev/null; then
        cat "$tunnel_log" >&2
        wait "$tunnel_pid" || exit $?
        echo 'PostgreSQL tunnel stopped before it became ready.' >&2
        exit 1
    fi
    if grep -Fq 'Forwarding from 127.0.0.1:15432 -> 5432' "$tunnel_log"; then
        break
    fi
    if [[ "$attempt" -eq 60 ]]; then
        cat "$tunnel_log" >&2
        echo 'Timed out waiting for the PostgreSQL tunnel.' >&2
        exit 1
    fi
    sleep 0.5
done

cat <<'EOF'
PostgreSQL tunnel is ready.
Host: 127.0.0.1
Port: 15432
Database: lead_db
Username: lead_user
Select Telephony develop (Mumbai) in pgAdmin.
Keep this terminal open. Press Ctrl+C to disconnect.
EOF

if [[ "$open_pgadmin" == true ]] && [[ "$(uname -s)" == Darwin ]]; then
    if ! open -a 'pgAdmin 4'; then
        echo 'Open pgAdmin manually. The database tunnel is active.' >&2
    fi
fi

if wait "$tunnel_pid"; then
    tunnel_pid=''
else
    status=$?
    tunnel_pid=''
    cat "$tunnel_log" >&2
    exit "$status"
fi
