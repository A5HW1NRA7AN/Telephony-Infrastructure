# Telephony development on EKS

Telephony-Infrastructure `main` owns the deployment. The manual
`telephony-develop-eks` job checks out Telephony-Service `develop`. The
Telephony-Service `main` branch contains documentation, `freeswitch` is the
legacy runtime, and `staging` is reserved for a future deployment.

For the Mumbai Plivo development pilot, use the [Mumbai deployment runbook](eks_develop_mumbai.md).

## Original Tokyo topology and budget

EKS runs one private `t3.xlarge` worker in Tokyo. The `t3.small` gateway is
in the same Availability Zone and owns the new stack's only Elastic IP. It
forwards carrier SIP on 5060 TCP/UDP and RTP on UDP 16384–32768. The private
worker's default route also uses this gateway for egress. A systemd timer
discovers the worker and updates the inbound mapping after FreeSWITCH
starts accepting SIP. Use Systems Manager Session Manager for gateway
administration.

The cluster uses standard EKS support. The voice pod shares the host network,
with the FreeSWITCH event socket and event-publisher actuator bound to
loopback. Lead service and PostgreSQL use internal Services. Each workload
has one replica and uses its fixed resource values. The worker or gateway
being down interrupts service.

| Fixed item | Monthly USD at 730 hours |
|---|---:|
| EKS control plane | 73.00 |
| Private worker | 158.85 |
| Gateway instance | 19.86 |
| Elastic IP | 3.65 |
| 68 GiB of encrypted gp3, including both boot disks | 6.53 |
| **Estimated fixed total** | **262** |

Allow about $268/month at light AWS usage and $280/month for planning.
ECR storage, snapshots, network transfer, and surplus CPU credits vary by
usage. Twilio, taxes, and legacy overlap are separate. Keeping the new stack
online during the pilot adds about $8.61/day in fixed AWS costs to current
spend.

## Before provisioning

1. Verify the intended AWS account, the EKS version's standard support
   status, and room for one additional Elastic IP in the regional quota.
   Record the current carrier route as the rollback target.
2. Obtain the carrier's current signalling and media CIDRs, the operator
   and Jenkins egress CIDRs, and the IAM principal behind Jenkins's
   `aws-credentials`. The five deployment IAM roles and the gateway
   instance profile use `eks-<cluster-name>-*` names so the AWS
   provisioning identity can use its existing EKS IAM scope.
   Confirm the pilot number and both downstream
   test URLs. Keep destination credentials and runtime passwords in
   Jenkins credentials.
3. Keep each populated legacy state in its existing Terraform root. Back
   up `freeswitch-ec2/terraform/terraform.tfstate` and
   `freeswitch-kubernetes/terraform/terraform.tfstate` to separate
   encrypted local files, identify them by root, and verify the copies.
   The empty file directly under `freeswitch-ec2/` is not the EC2 root state.

From the checkout root, initialize EKS on the operator's machine. Fill
`infra/eks/develop/terraform.tfvars` from its example using the confirmed
values.

The EBS CSI add-on uses IAM Roles for Service Accounts (IRSA). Terraform
registers this cluster's OIDC issuer in IAM and limits the volume role to
`kube-system/ebs-csi-controller-sa`. The provisioning identity needs OIDC
provider creation and `iam:PassRole` on the storage role.

```bash
umask 077
state_dir="$HOME/.local/state/telephony-infrastructure/eks-develop"
mkdir -p -m 700 "$state_dir"
terraform -chdir=infra/eks/develop init -reconfigure \
  -backend-config="path=$state_dir/terraform.tfstate"
terraform -chdir=infra/eks/develop plan -out="$state_dir/develop.tfplan"
```

Review the saved plan. The initial plan must contain only the new EKS
resources, exactly one `aws_eip`, and zero destroys. Use one authoritative
local state directory and keep its encrypted backup off the checkout. Apply
the reviewed plan and configure the operator's EKS context using the named
cluster from `terraform output -json jenkins_environment`.

```bash
terraform -chdir=infra/eks/develop apply "$state_dir/develop.tfplan"
terraform -chdir=infra/eks/develop output -json jenkins_environment
aws eks update-kubeconfig --region ap-northeast-1 --name telephony-develop \
  --alias telephony-develop-eks
kubectl --context telephony-develop-eks -n kube-system rollout status deployment/ebs-csi-controller --timeout=180s
kubectl --context telephony-develop-eks apply -f deploy/eks/bootstrap.yaml
```

The bootstrap creates namespace-scoped deployment permissions and the
`10Gi` PostgreSQL, `5Gi` recording, and `5Gi` event claims. They belong
to the cluster bootstrap rather than either Helm release and can initially
show `Pending` until a pod uses them. The StorageClass uses `Retain`.
To expand a volume, update the corresponding PVC request and the bootstrap
manifest to the larger size. Check the filesystem and wait for resize to
finish. Review spool growth at 80% utilization.

## Jenkins first run

Publish the infrastructure changes on `main` before loading the Jenkins
configuration. The pilot job checks out `develop` from the Centre for
Open Societal Systems Telephony-Service repository. In the shared Jenkins
repo fill the target values from
`jenkins_environment`, the new EKS runtime credential values, and both
full test registry URLs using its `.env.example` as a template. Configure
each optional API key header along with its credential. The paths are
`/leads/v1/initiate` and `/grievance/v1/create`. If the downstream APIs
allowlist callers, add the new gateway's Elastic IP.
Generate the new runtime credentials with a command such as
`openssl rand -hex 32` for each value.

Build and restart only the Jenkins service using the existing persistent
Jenkins volume. Use the new manual job for the pilot. The job runs the
Java, PostgreSQL, Lua, Python, and asset checks, smoke-tests all application
images, pushes the exact images to ECR, and deploys their digests. The
`release.json` artifact records both Git commits and the images. The
pipeline deploys `telephony-core` first, then `telephony-voice`, and checks
for an ESL subscription. Legacy jobs remain available through cutover.

The runtime secret is immutable and shared by both releases. For password
rotation, drain traffic, back up the database, and stop voice and lead
service. Keep PostgreSQL running while changing the role password through
a private operator session. Update Jenkins credentials, recreate the
runtime secret with matching values, then restart and verify the workloads.
Change the database role password as well as the container configuration.
Destination secrets are versioned by build so Helm rollbacks can restore
prior endpoints.

## Pilot and cutover

- Verify Jenkins image pulls, PostgreSQL readiness and Flyway migration,
  claim bindings, and the publisher log line reporting ESL observation.
  On the gateway inspect `telephony-gateway.service` and
  `telephony-refresh-worker.service`. Confirm worker egress uses the
  advertised Elastic IP.
- Use the pilot number to verify English and Amharic, caller and dialled
  numbers, bidirectional audio, DTMF, early hangup callbacks, and audible
  and silent grievance recordings. Verify each downstream receipt. Test
  durable replay during an outage and across a restart, and restore a
  PostgreSQL backup into a disposable database. Replace the worker during
  the pilot and verify the gateway follows it and the three claims reattach.
- Drain pilot work and stop pilot calls before switching the destination
  configuration to live. Run the Jenkins deployment again with the live
  URLs and credentials. Switch Twilio to the new Elastic IP and verify
  live calls and both destinations. Keep the old route ready during
  verification. Roll back routing first if service fails and use call IDs
  and the cutover timestamp to reconcile requests across both databases.
- After the cutover is accepted, drain legacy work, archive the legacy
  database and Terraform states, and retire the old deployment through its
  own Terraform root. Disable the legacy Jenkins jobs and retain their
  build history. Review a separate teardown plan before applying it.
