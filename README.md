# Telephony-Infrastructure

The development deployment runs on Amazon EKS in Mumbai (`ap-south-1`) and
builds Telephony-Service `develop` through the existing Jenkins controller.
See the [Mumbai development runbook](docs/eks_develop_mumbai.md) and
[EKS deployment guide](docs/eks_develop.md). The EC2 and Kubespray sections
below describe the legacy deployments.

Everything needed to provision and deploy the FreeSWITCH telephony platform:
AWS infrastructure, Kubernetes bootstrapping, the Helm chart, the EC2 Compose
topology, and the Jenkins pipelines.

The companion repository **Telephony-Service** holds application source only —
the two Spring Boot services and the FreeSWITCH image with its call flow. It
contains no deployment configuration and knows nothing about AWS accounts,
clusters, registries or credentials. Everything about *how* and *where* the
system runs is here.

## Repository Structure

```
Telephony-Infrastructure/
├── deploy/
│   ├── compose/                # docker-compose.yml for the standalone EC2 target
│   └── helm/telephony/         # Helm chart for the Kubernetes targets
│       ├── values.yaml             # shared base (no image names, no secrets)
│       ├── values-missedcall.yaml  # missed-call variant
│       └── values-ivr.yaml         # multilingual IVR variant
├── jenkins/
│   ├── Jenkinsfile-ec2         # build + deploy to standalone EC2
│   └── Jenkinsfile-k8s         # build + deploy to Kubernetes (both variants)
├── docs/setup_guide.md         # first-time setup: ECR, credentials, Jenkins jobs
├── freeswitch-ec2/
│   └── terraform/              # EC2 stack (VMs pre-configured with Docker)
└── freeswitch-kubernetes/
    ├── terraform/              # Kubernetes stack (bare VMs for Kubespray)
    └── kubespray/              # Kubespray bootstrap wrappers
```

> The Jenkins **server** (image, JCasC, its own Terraform) lives in the standalone
> **Jenkins** repository — it is a shared, multi-project service. The telephony
> **pipelines** live here, in `jenkins/`, and that repo's jobs point at them.

## How a deployment is selected

There are three deployment targets, and each maps to one Jenkins job. The job
name is what selects the variant — the pipelines are not pinned to any
application branch.

| Jenkins job | Pipeline | App branch built | Chart values |
|---|---|---|---|
| `telephony-ec2` | `jenkins/Jenkinsfile-ec2` | `freeswitch` | — (Docker Compose) |
| `telephony-missed-call` | `jenkins/Jenkinsfile-k8s` | `freeswitch` | `values-missedcall.yaml` |
| `telephony-ivr` | `jenkins/Jenkinsfile-k8s` | `freeswitch-ivr` | `values-ivr.yaml` |

Image repository names are read out of the variant values file by the pipeline,
so the images that get pushed are by construction the ones the chart pulls.

## The FreeSWITCH image contract

The FreeSWITCH configuration, dialplan and audio prompts are baked into the
image, built from `freeswitch/` in the application repo. This repository never
contains call-flow content. Three environment variables bridge the two, read by
the image at start-up via `X-PRE-PROCESS env-set`:

| Variable | Supplied by | Meaning |
|---|---|---|
| `EXTERNAL_IP` | `freeswitch.externalIp` (Helm) / `EXTERNAL_IP` (compose) | Public address advertised in SDP — the proxy Elastic IP |
| `FREESWITCH_ESL_PASSWORD` | Jenkins credential `freeswitch-esl-password` | Event Socket password |
| `EVENT_PUBLISHER_TARGET` | derived from the release namespace (Helm) / defaults to `127.0.0.1:8084` (compose) | Where the dialplan opens its outbound ESL socket |

That indirection is why the same image runs unchanged on both targets.

---

## Deployment Styles

### 1. Standalone EC2 Deployment (`freeswitch-ec2/`)

This configuration provisions a Bastion host, an Nginx SIP/RTP Proxy, and a private FreeSWITCH instance automatically configured with Docker and Docker Compose. 

#### Provisioning via Terraform
Navigate to the `freeswitch-ec2/terraform/` directory and execute:
```bash
terraform init
terraform plan
terraform apply
```

This outputs the public and private IP addresses and writes the private key file `freeswitch-key.pem` locally. Feed `bastion_public_ip`, `freeswitch_private_ip` and `proxy_public_ip` into the `telephony-ec2` job's `BASTION_IP`, `PRIVATE_IP` and `EXTERNAL_IP` parameters; the pipeline then builds the images and brings the stack up on the private instance with `deploy/compose/docker-compose.yml`.

---

### 2. Kubernetes Deployment (`freeswitch-kubernetes/`)

This configuration provisions the identical VM infrastructure but leaves the FreeSWITCH private server unconfigured so that it can be bootstrapped as a Kubernetes node.

#### Step 1: Provision Cluster VMs
Navigate to the `freeswitch-kubernetes/terraform/` directory and execute:
```bash
terraform init
terraform plan
terraform apply
```

This generates `env.sh` and `hosts_k8s.yaml` inside the `terraform/` folder which are utilized by the Kubespray playbooks.

#### Step 2: Bootstrap Kubernetes Cluster
Bootstrap the Kubernetes cluster using Kubespray from WSL:
```bash
chmod +x freeswitch-kubernetes/kubespray/deploy_kubespray_wsl.sh
./freeswitch-kubernetes/kubespray/deploy_kubespray_wsl.sh
```

Once the cluster is bootstrapped, deployments are managed by the Helm chart in `deploy/helm/telephony/`, driven by the `telephony-missed-call` and `telephony-ivr` Jenkins jobs. Set `freeswitch.externalIp` to this stack's `proxy_public_ip` — FreeSWITCH advertises it for RTP, so a stale value breaks audio.

---

### 3. Jenkins CI/CD

Jenkins is now a shared, multi-project service maintained in the standalone **Jenkins**
repository (running on EC2 at `http://18.181.56.52:8080`). The Telephony pipelines
(`telephony-ec2`, `telephony-missed-call`, `telephony-ivr`) are defined there. See that
repository's README for setup and onboarding.

---

## ECR Registry Authentication

- **EC2 Standalone Environment**: The private FreeSWITCH instance is launched with the IAM instance profile `EC2-ECR-Read-Role` which automatically logs the Docker daemon into Amazon ECR.
- **Kubernetes Environment**: The Kubelet pulls private ECR images using an image pull secret named `regcred`, refreshed by `jenkins/Jenkinsfile-k8s` on every deployment, so it never has to be managed by hand.
- The `EC2-ECR-Read-Role` role is **not** created by Terraform by default, because it already exists out-of-band. For a from-scratch apply in a fresh account set `create_ecr_read_role = true`; to adopt the existing one, `terraform import` it (see `iam.tf`).

---

## Operational Administration Guide (Agnostic CLI Reference)

To support team sharing and tool-agnostic operations, no custom local `.sh` wrapper scripts are required. All administrative actions are executed using standard native commands.

### 1. Download Kubeconfig securely
To fetch the cluster `admin.conf` and configure your local `kubectl` to access the cluster securely via the Nginx NAT Proxy:
```bash
# 1. Fetch admin.conf from the master node (10.0.1.143) through the Bastion jump host
ssh -i ./freeswitch-key.pem -o StrictHostKeyChecking=no \
  -o ProxyCommand="ssh -i ./freeswitch-key.pem -o StrictHostKeyChecking=no -W %h:%p ubuntu@<BASTION_PUBLIC_IP>" \
  ubuntu@10.0.1.143 "sudo cat /etc/kubernetes/admin.conf" > kubeconfig.yaml

# 2. Modify the API Server endpoint to point to the Proxy public EIP
sed -i "s/127.0.0.1:6443/<PROXY_PUBLIC_IP>:6443/g" kubeconfig.yaml

# 3. Export for kubectl usage (with full TLS verification enabled)
export KUBECONFIG=$(pwd)/kubeconfig.yaml
```

### 2. Verify Infrastructure & System Status
To check the running status of your environments natively:
```bash
# Check Kubernetes Cluster Nodes & Pods
kubectl get nodes -o wide
kubectl get pods -A

# Check Standalone EC2 FreeSWITCH Containers (via Bastion tunnel)
ssh -i ./freeswitch-key.pem \
  -o ProxyCommand="ssh -i ./freeswitch-key.pem -W %h:%p ubuntu@<BASTION_PUBLIC_IP>" \
  ubuntu@10.0.1.143 "docker ps --format 'table {{.Names}}\t{{.Status}}\t{{.Image}}'"

# Check Jenkins CI/CD Status
# Send a query to the Jenkins API to check jobs
curl -s -u "<JENKINS_USER>:<JENKINS_API_TOKEN>" "http://<JENKINS_PUBLIC_IP>:8080/api/json"
```

### 3. Regenerate Kubernetes API Certificates (Add new Proxy EIP to SANs)
If the Proxy IP changes or is regenerated, you must update the certificate SANs so that `kubectl` can verify the TLS connection securely:
1. Update `supplementary_addresses_in_ssl_keys: [ "<NEW_PROXY_PUBLIC_IP>" ]` in `/home/rajan/Projects/kubespray/inventory/mycluster/group_vars/k8s_cluster/k8s-cluster.yml`.
2. Run the Kubespray certificate playbook from the Kubespray root directory:
```bash
ansible-playbook -i inventory/mycluster/hosts.yaml --become --become-user=root cluster.yml --tags=certs
```

### 4. Reload Jenkins Configuration-as-Code (JCasC)
To trigger an immediate reload of Jenkins JCasC settings after updating remote credentials:
```bash
curl -X POST -u "<JENKINS_USER>:<JENKINS_API_TOKEN>" "http://<JENKINS_PUBLIC_IP>:8080/configuration-as-code/reload"
```


