# Telephony deployment setup guide

First-time setup for the telephony pipelines: ECR repositories, Jenkins
credentials, and the jobs themselves. Day-to-day provisioning steps live in the
repository `README.md`.

This guide replaces the two `setup_guide.md` files that used to live on the
application branches. Those were duplicated, drifted apart, and referenced a
directory (`infra/helm/telephony`) that no longer exists.

---

## 1. ECR repositories

Nine repositories, three per deployment target. The suffix is what keeps the
variants apart — the missed-call Kubernetes images are unsuffixed.

```bash
AWS_REGION=ap-northeast-1

for suffix in -ec2 "" -ivr; do
  for svc in lead-service event-publisher freeswitch; do
    aws ecr create-repository \
      --repository-name "freeswitch-${svc}${suffix}" \
      --region "$AWS_REGION"
  done
done
```

| Target | Repositories |
|---|---|
| Standalone EC2 | `freeswitch-lead-service-ec2`, `freeswitch-event-publisher-ec2`, `freeswitch-freeswitch-ec2` |
| Kubernetes, missed-call | `freeswitch-lead-service`, `freeswitch-event-publisher`, `freeswitch-freeswitch` |
| Kubernetes, IVR | `freeswitch-lead-service-ivr`, `freeswitch-event-publisher-ivr`, `freeswitch-freeswitch-ivr` |

The Kubernetes names come from `deploy/helm/telephony/values-{missedcall,ivr}.yaml`
and the pipeline reads them from there, so changing a name in the values file is
enough — there is no second place to update.

---

## 2. Jenkins credentials

All of these are provisioned by JCasC in the **Jenkins** repository from its
`.env`. Nothing needs creating by hand in the UI.

| Credential ID | Kind | `.env` variable |
|---|---|---|
| `aws-credentials` | AWS | `AWS_ACCESS_KEY_ID`, `AWS_SECRET_ACCESS_KEY` |
| `github-credentials` | username/token | `GITHUB_USER`, `GITHUB_TOKEN` |
| `ssh-private-key` | SSH key (`ubuntu`) | `SSH_PRIVATE_KEY` |
| `kubeconfig` | secret file | `KUBECONFIG_CONTENT` (base64) |
| `postgres-password` | secret text | `TELEPHONY_POSTGRES_PASSWORD` |
| `pgadmin-password` | secret text | `TELEPHONY_PGADMIN_PASSWORD` |
| `freeswitch-esl-password` | secret text | `TELEPHONY_ESL_PASSWORD` |

The last three used to be created manually in the Jenkins UI and were absent
from JCasC, which meant they would disappear on a `jenkins_data` volume wipe.
The pipelines now **fail the build** if any is missing rather than falling back
to a default.

`SSH_PRIVATE_KEY` is the contents of `freeswitch-ec2/terraform/freeswitch-key.pem`.
`KUBECONFIG_CONTENT` is the base64 of the cluster kubeconfig — see
"Download Kubeconfig securely" in the README, then:

```bash
base64 -w0 kubeconfig.yaml   # macOS: base64 -i kubeconfig.yaml
```

Set `INFRA_REPO_URL` and `TELEPHONY_REPO_URL` in the Jenkins `.env` if the repos
are not under `${GITHUB_USER}`.

---

## 3. Jobs

The three jobs are provisioned by the Job DSL in `casc.yaml`; no manual job
creation is needed. Each points at **this** repository on `main`, with a
`scriptPath` of `jenkins/Jenkinsfile-ec2` or `jenkins/Jenkinsfile-k8s`.

The pipeline derives the deployment variant from the job name, so the jobs are
not pinned to any application branch:

| Job | App branch built | Chart values |
|---|---|---|
| `telephony-ec2` | `freeswitch` | — |
| `telephony-missed-call` | `freeswitch` | `values-missedcall.yaml` |
| `telephony-ivr` | `freeswitch-ivr` | `values-ivr.yaml` |

To add a variant, add an entry to the `VARIANTS` map in
`jenkins/Jenkinsfile-k8s`, add a values file, and add the job to `casc.yaml`.

After editing `casc.yaml`:

```bash
curl -X POST -u "<JENKINS_USER>:<JENKINS_API_TOKEN>" \
  "http://<JENKINS_PUBLIC_IP>:8080/configuration-as-code/reload"
```

A rebuild of the Jenkins image is only needed for `Dockerfile`, `plugins.txt`
or `docker-compose.yml` changes.

---

## 4. Per-target parameters

### `telephony-ec2`

Set these from `terraform -chdir=freeswitch-ec2/terraform output`:

| Parameter | Terraform output |
|---|---|
| `BASTION_IP` | `bastion_public_ip` |
| `PRIVATE_IP` | `freeswitch_private_ip` |
| `EXTERNAL_IP` | `proxy_public_ip` |

The pipeline reaches the private host with `ssh -J` through the bastion; the
deploy key stays on the Jenkins agent and is never copied onto the bastion.

### `telephony-missed-call` / `telephony-ivr`

Set `freeswitch.externalIp` in `deploy/helm/telephony/values.yaml` to the
Kubernetes stack's `proxy_public_ip`. FreeSWITCH advertises this address for
SIP and RTP, so if it does not match the EIP that actually terminates the
Twilio media, calls connect but carry no audio.

---

## 5. Twilio

Point the Elastic SIP Trunk's origination URI at the proxy Elastic IP on port
5060. The proxy DNATs 5060/udp, 5060/tcp and 16384-32768/udp to the private
host; the security groups admit those ports only from Twilio's published
signalling and media CIDR ranges (`sip_signalling_cidrs` and `sip_media_cidrs`
in `variables.tf`).

---

## 6. Verifying a deployment

```bash
# Kubernetes
kubectl get pods -A
kubectl logs deploy/event-publisher | tail -50
kubectl logs deploy/lead-service   | tail -50

# Standalone EC2, through the bastion
ssh -J ubuntu@<BASTION_IP> -i freeswitch-key.pem ubuntu@<PRIVATE_IP> \
  "cd /home/ubuntu/freeswitch && docker compose ps"
```

Place a call, then confirm both tables:

```sql
select event_type, ivr_language, ivr_selection
  from call_event_log order by id desc limit 5;

select processing_status, ivr_language, ivr_selection
  from telephony_call_lead_ingest_log order by id desc limit 5;
```

`ivr_language` and `ivr_selection` are populated on the IVR deployment and
empty on missed-call. `processing_status` should reach `SENT`.

---

## 7. Known operational notes

- **The nginx reverse proxy fix needs a new proxy instance.** The userdata
  template previously emitted an invalid nginx config, so `/pgadmin/` and
  `/leads/` have never worked. The template is fixed, but `user_data` only runs
  at first boot and does not force instance replacement — replace the proxy
  instance (`terraform taint`, or `-replace=aws_instance.proxy`) to pick it up,
  or apply the config by hand on the running host.
- **Terraform state is local and untracked.** There is one copy, on one
  machine, and it contains the RSA private keys in plaintext. Moving to an S3
  backend with DynamoDB locking is the obvious next step.
- **`allowed_k8s_api_cidrs` and `allowed_http_ingress_cidrs` default to
  `0.0.0.0/0`**, and bastion SSH is open to the world. Restrict these in a
  `terraform.tfvars` for anything beyond development.
