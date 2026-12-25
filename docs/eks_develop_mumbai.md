# Mumbai development deployment

`telephony-develop-mumbai` runs Telephony-Service `develop` in `ap-south-1`.
It has a dedicated VPC named `telephony-develop`, plus its own EKS cluster,
IAM roles, ECR repositories, gateway,
Kubernetes context, and Terraform state. The shared Jenkins controller runs
the manual `telephony-develop-eks` job. In Mumbai, use the development
gateway address from Terraform for the Plivo pilot. Editable AWS display
tags use the prefix `telephony-develop`.
Keep `cluster_name = "telephony-develop-mumbai"` in the existing private
configuration. The cluster name also identifies dependent IAM and ECR resources.
The `display_name` variable controls editable tags independently of that name.

The private worker is a single `t3.xlarge`. The `t3.small` gateway handles
NAT, SIP on 5060 TCP/UDP, and RTP on UDP 16384–32768. The gateway and worker
permit the 14 published Plivo Zentrunk signalling CIDRs on port 5060. Inbound
RTP is restricted to the three India media CIDRs. Test calls have used different
Plivo signalling regions, so retain the complete signalling allowlist. The EBS
CSI add-on uses IRSA.
Bootstrap creates separate gp3 claims for PostgreSQL (10 GiB),
recordings (5 GiB), and events (5 GiB).
[Plivo signalling and media ranges](https://www.plivo.com/docs/sip-trunking#signaling-media-ip-addresses)

## Existing deployment and state

The active deployment uses `allocate_gateway_eip = false` while the Mumbai
Elastic IP quota is occupied. Keep the existing private `mumbai.tfvars`,
Terraform state and kubeconfig in the following directory, outside Git:

```bash
state_dir="$HOME/.local/state/telephony-infrastructure/eks-develop-mumbai"
```

Run Terraform from the repository root with that state's backend path. When
reconciling an existing deployment, initialise the backend and review a plan
for the same stack before applying any changes. State, saved plans, private
variable files and credentials belong in the private state directory.

```bash
terraform -chdir=infra/eks/develop init -reconfigure \
  -backend-config="path=$state_dir/terraform.tfstate"
terraform -chdir=infra/eks/develop plan -var-file="$state_dir/mumbai.tfvars" \
  -out="$state_dir/mumbai.tfplan"
```

A repository-only reconciliation should have an empty plan against the existing
state and its current variables.

## Provision and bootstrap a new environment

Use a private `mumbai.tfvars` based on
`infra/eks/develop/mumbai.tfvars.example`. Confirm the AWS account,
Jenkins credential principal, the operator and Jenkins egress CIDRs, and
the regional VPC and Elastic IP quotas. Count each existing VPC, including
VPCs that share the same CIDR. Before retiring a deployment in another region,
verify at least one VPC slot in Mumbai. The quota code is `L-F678F1CE`.
Set `allocate_gateway_eip` to `true` when a dedicated allocation is available.
[AWS VPC quotas](https://docs.aws.amazon.com/vpc/latest/userguide/amazon-vpc-limits.html)

```bash
umask 077
state_dir="$HOME/.local/state/telephony-infrastructure/eks-develop-mumbai"
mkdir -p -m 700 "$state_dir"
terraform -chdir=infra/eks/develop init -reconfigure \
  -backend-config="path=$state_dir/terraform.tfstate"
terraform -chdir=infra/eks/develop plan -var-file="$state_dir/mumbai.tfvars" \
  -out="$state_dir/mumbai.tfplan"
```

On the first deployment, review that every proposed change creates a Mumbai
development resource before applying the saved plan.

```bash
terraform -chdir=infra/eks/develop apply "$state_dir/mumbai.tfplan"
aws eks update-kubeconfig --region ap-south-1 --name telephony-develop-mumbai \
  --alias telephony-develop-mumbai --kubeconfig "$state_dir/kubeconfig"
kubectl --kubeconfig "$state_dir/kubeconfig" --context telephony-develop-mumbai \
  -n kube-system rollout status deployment/ebs-csi-controller --timeout=180s
kubectl --kubeconfig "$state_dir/kubeconfig" --context telephony-develop-mumbai \
  apply -f deploy/eks/bootstrap.yaml
terraform -chdir=infra/eks/develop output -json jenkins_environment
```

Configure the existing job with the five Terraform outputs and new
PostgreSQL, ESL, and recording upload secrets. Run it after bootstrap and
verify `release.json`, pod readiness, bound PVCs, and the FreeSWITCH ESL
subscription. Then select the Mumbai gateway as the primary URI on the
Plivo pilot inbound trunk, using `<gateway-ip>:5060` and UDP. Confirm that
the purchased number is attached to that inbound trunk. Place a synthetic
test call and verify audio in both directions, DTMF, the event, and the
intended downstream result. The pilot downstream URLs are in the US.
Use synthetic caller data and recorded audio for those endpoints.

## Gateway public address changes

An automatically assigned public IPv4 address can change if the gateway
is stopped and restarted or replaced. Changes to the gateway user data,
including the SIP or RTP allowlist, cause Terraform to replace the gateway.
Review any replacement plan before applying it. After a gateway or address
change:

1. Read `jenkins_environment` from Terraform and confirm the worker's default
   route points to the new gateway.
2. Update `TELEPHONY_EKS_PUBLIC_IP` on the existing Jenkins controller and
   start `telephony-develop-eks`. Wait for the build to succeed.
3. Verify that FreeSWITCH advertises the new IP for both SIP and RTP and that
   the pods and persistent volumes are ready.
4. Update the existing Plivo inbound trunk primary URI to the new public IP
   on port 5060 with UDP and repeat the call test.

```bash
terraform -chdir=infra/eks/develop output -json jenkins_environment
kubectl --kubeconfig "$state_dir/kubeconfig" --context telephony-develop-mumbai \
  -n telephony get pods,pvc
kubectl --kubeconfig "$state_dir/kubeconfig" --context telephony-develop-mumbai \
  -n telephony exec deployment/voice -c freeswitch -- sh -c \
  'fs_cli -H 127.0.0.1 -p "$FREESWITCH_ESL_PASSWORD" -x "sofia status profile external"' |
  awk '$1 == "Ext-SIP-IP" || $1 == "Ext-RTP-IP"'
```

[AWS EC2 public IPv4 addresses](https://docs.aws.amazon.com/AWSEC2/latest/UserGuide/using-instance-addressing.html#concepts-public-addresses)

## View logs and submission records

From the repository root, use the log script to follow the three application
services together or select an individual service. Ctrl+C stops the stream.

```bash
./deploy/eks/logs.sh
./deploy/eks/logs.sh freeswitch
./deploy/eks/logs.sh event-publisher
./deploy/eks/logs.sh lead-service
./deploy/eks/logs.sh postgres --since=30m --tail=-1 --follow=false
```

Use the call ID across the service logs and the PostgreSQL `call_event_log`
and `telephony_call_lead_ingest_log` tables to trace a submission.

For local pgAdmin access, run the tunnel script from a separate terminal. It
opens pgAdmin on macOS and binds the tunnel to localhost. Keep the terminal
open while using pgAdmin. Ctrl+C closes the tunnel.

```bash
./deploy/eks/pgadmin.sh
```

Use `./deploy/eks/pgadmin.sh --no-open` to run only the tunnel. Both scripts use
the Mumbai private state directory by default. Set `TELEPHONY_STATE_DIR` for a
different directory containing the Mumbai kubeconfig.

Connect to `127.0.0.1:15432`, database `lead_db`, username `lead_user`, with
the existing `postgres-password` key in the `telephony-runtime` Kubernetes
Secret. If pgAdmin prompts for the password, copy it to the macOS clipboard
from another terminal as needed.

```bash
state_dir="${TELEPHONY_STATE_DIR:-$HOME/.local/state/telephony-infrastructure/eks-develop-mumbai}"
kubectl --kubeconfig "$state_dir/kubeconfig" --context telephony-develop-mumbai \
  -n telephony get secret telephony-runtime \
  -o jsonpath='{.data.postgres-password}' | base64 -D | pbcopy
```

Grievance submissions use the same database. The following query
shows delivery status and recording receipt details:

```sql
SELECT call_unique_id, created_at, sent_at, processing_status,
       recording_id, external_response_snippet
FROM telephony_call_lead_ingest_log
WHERE service_id = 'access-to-grievance'
ORDER BY created_at DESC;
```

The downstream grievance service retains the acknowledged WAV in its audio
storage and returns its reference in the receipt. Use authorized access to
that storage to review recordings.
