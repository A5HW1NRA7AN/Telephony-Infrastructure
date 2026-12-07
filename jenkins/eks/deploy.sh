#!/usr/bin/env bash
set -euo pipefail
umask 077

: "${CI_RUN_ID:?Set CI_RUN_ID}"
: "${TELEPHONY_EKS_REGION:?Set TELEPHONY_EKS_REGION}"
: "${TELEPHONY_EKS_ACCOUNT_ID:?Set TELEPHONY_EKS_ACCOUNT_ID}"
: "${TELEPHONY_EKS_CLUSTER:?Set TELEPHONY_EKS_CLUSTER}"
: "${TELEPHONY_EKS_ROLE_ARN:?Set TELEPHONY_EKS_ROLE_ARN}"
: "${TELEPHONY_EKS_PUBLIC_IP:?Set TELEPHONY_EKS_PUBLIC_IP}"

export AWS_REGION="$TELEPHONY_EKS_REGION" AWS_DEFAULT_REGION="$TELEPHONY_EKS_REGION" AWS_PAGER=""
scratch=$(mktemp -d)
trap 'rm -rf "$scratch"' EXIT
export KUBECONFIG="$scratch/kubeconfig" DOCKER_CONFIG="$scratch/docker"
mkdir -p "$DOCKER_CONFIG"
alias_name=telephony-develop-eks
namespace=telephony
chart=deploy/helm/telephony-eks
runtime_secret=telephony-runtime
destination_secret="telephony-destinations-${CI_RUN_ID}"
registry="${TELEPHONY_EKS_ACCOUNT_ID}.dkr.ecr.${AWS_REGION}.amazonaws.com"
app_sha=$(git -C app rev-parse HEAD)
image_tag="${app_sha}-${CI_RUN_ID}"

python3 jenkins/eks/secrets.py runtime "$runtime_secret" > "$scratch/runtime.json"
python3 jenkins/eks/secrets.py destinations "$destination_secret" > "$scratch/destinations.json"

credentials=$(aws sts assume-role --role-arn "$TELEPHONY_EKS_ROLE_ARN" \
    --role-session-name "telephony-${CI_RUN_ID}" --output json)
AWS_ACCESS_KEY_ID=$(jq -er '.Credentials.AccessKeyId' <<< "$credentials")
AWS_SECRET_ACCESS_KEY=$(jq -er '.Credentials.SecretAccessKey' <<< "$credentials")
AWS_SESSION_TOKEN=$(jq -er '.Credentials.SessionToken' <<< "$credentials")
export AWS_ACCESS_KEY_ID AWS_SECRET_ACCESS_KEY AWS_SESSION_TOKEN
unset credentials

account=$(aws sts get-caller-identity --query Account --output text)
if [[ "$account" != "$TELEPHONY_EKS_ACCOUNT_ID" ]]; then
    echo "Deployment role belongs to an unexpected AWS account." >&2
    exit 1
fi

aws eks update-kubeconfig --name "$TELEPHONY_EKS_CLUSTER" --alias "$alias_name" --kubeconfig "$KUBECONFIG"
kubectl_eks() { kubectl-telephony --context "$alias_name" -n "$namespace" "$@"; }
helm_eks() { helm --kube-context "$alias_name" -n "$namespace" "$@"; }

kubectl_eks get pvc telephony-postgres telephony-recordings telephony-events
kubectl_eks auth can-i patch deployments.apps --quiet

existing=$(kubectl_eks get secret "$runtime_secret" --ignore-not-found -o json)
if [[ -z "$existing" ]]; then
    kubectl_eks create -f "$scratch/runtime.json"
elif [[ "$(jq -cS .data <<< "$existing")" != "$(jq -cS .data "$scratch/runtime.json")" ]]; then
    echo "Runtime credentials differ from the existing cluster secret. Follow the rotation runbook." >&2
    exit 1
fi
unset existing

aws ecr get-login-password | docker login --username AWS --password-stdin "$registry"
declare -A images
for service in lead-service event-publisher freeswitch; do
    repository="${TELEPHONY_EKS_CLUSTER}-${service}"
    tagged_image="${registry}/${repository}:${image_tag}"
    docker tag "telephony-ci-${CI_RUN_ID}:${service}" "$tagged_image"
    docker push "$tagged_image"
    docker image rm "$tagged_image" >/dev/null
    digest=$(aws ecr describe-images --repository-name "$repository" \
        --image-ids "imageTag=$image_tag" --query 'imageDetails[0].imageDigest' --output text)
    if [[ ! "$digest" =~ ^sha256:[0-9a-f]{64}$ ]]; then
        echo "Missing ECR digest for ${repository}:${image_tag}." >&2
        exit 1
    fi
    images[$service]="${registry}/${repository}@${digest}"
done

jq -n --arg applicationCommit "$app_sha" --arg infrastructureCommit "$(git rev-parse HEAD)" \
    --arg leadService "${images[lead-service]}" --arg eventPublisher "${images[event-publisher]}" \
    --arg freeswitch "${images[freeswitch]}" \
    '{applicationCommit:$applicationCommit,infrastructureCommit:$infrastructureCommit,
      images:{leadService:$leadService,eventPublisher:$eventPublisher,freeswitch:$freeswitch}}' > release.json

core_args=(--set-string profile=core --set-string "images.leadService=${images[lead-service]}"
    --set-string "destinationSecret=$destination_secret")
voice_args=(--set-string profile=voice --set-string "images.eventPublisher=${images[event-publisher]}"
    --set-string "images.freeswitch=${images[freeswitch]}" --set-string "externalIp=$TELEPHONY_EKS_PUBLIC_IP")
helm lint "$chart" "${core_args[@]}"
helm lint "$chart" "${voice_args[@]}"

kubectl_eks create -f "$scratch/destinations.json"
helm_eks upgrade --install telephony-core "$chart" "${core_args[@]}" --wait --rollback-on-failure --timeout 10m
kubectl_eks rollout status deployment/lead-service --timeout=3m

prior_voice=$(helm_eks list --deployed --filter '^telephony-voice$' -o json | jq -r '.[0].revision // empty')
helm_eks upgrade --install telephony-voice "$chart" "${voice_args[@]}" --wait --rollback-on-failure --timeout 10m

for ((attempt = 1; attempt <= 30; attempt++)); do
    if kubectl_eks logs deployment/voice -c event-publisher | grep -F 'observing channel events' >/dev/null; then
        exit 0
    fi
    sleep 2
done

echo "The event publisher did not subscribe to FreeSWITCH." >&2
if [[ -n "$prior_voice" ]]; then
    helm_eks rollback telephony-voice "$prior_voice" --wait --timeout 10m
else
    helm_eks uninstall telephony-voice --wait --timeout 5m
fi
exit 1
