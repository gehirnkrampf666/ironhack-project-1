# Voting App on Three Servers

A voting web app (cats vs. dogs) running **5 services on 3 AWS servers**,
provisioned with Terraform and deployed with a single idempotent script.
Every service runs under systemd as a dedicated non-root user, and the network
is locked down so each server reaches only the ones it needs.

## Infrastructure

![Architecture](docs/votingapp_clean.png)


## Workflow

![Workflow](docs/votingapp_workflow.png)

### The servers

| Server | Services | Subnet | Why |
|---|---|---|---|
| **web-server** (t3.small) | vote (Python, :80), result (Node.js, :8080) + jump host | public | two small web apps facing the internet; only door into the private machines |
| **worker-server** (t3.medium) | worker (.NET) | private | only calls out, nobody calls it; the .NET build is memory-hungry |
| **data-server** (t3.small) | Redis (:6379), PostgreSQL (:5432) | private | holds data, must stay private |

### The services

| Service | Tech | Port | Runs on | Role |
|---|---|---|---|---|
| **vote** | Python | 80 | web-server | voting page; puts each vote into Redis |
| **result** | Node.js | 8080 | web-server | live totals page; reads from PostgreSQL |
| **worker** | .NET | — | worker-server | takes votes from Redis, writes them into PostgreSQL |
| **Redis** | — | 6379 | data-server | in-memory queue between vote and worker |
| **PostgreSQL** | — | 5432 | data-server | persistent store for the counted votes |

A vote's journey: `browser → vote → Redis → worker → PostgreSQL → result → browser`

## Firewall

One security group per server. Rules point at **other security groups**, not
CIDRs — except the public web ports and SSH from my own IP.

| Server | Inbound |
|---|---|
| web-server | :80, :8080 from `0.0.0.0/0`; :22 from my IP only |
| worker-server | :22 from the web security group (nothing else) |
| data-server | :6379, :5432 from web + worker security groups; :22 from the web security group |

## How to set up

**Prerequisites:** AWS admin user with AWS CLI v2 (`aws sts get-caller-identity`),
Terraform >= 1.10, `ssh`, `git`, `python3`. Work in your Linux home (`~`), not a
Windows/Mac shared folder.

1. Set your SSH source IP in `terraform/terraform.tfvars`:
   `my_ip = "<your-ip>/32"` — get it with `curl https://checkip.amazonaws.com`
2. Create the S3 state bucket once by hand (Terraform can't use one that
   doesn't exist yet): `votingapp-tfstate-<handle>-<account-id>`

## How to create the infrastructure (Terraform)

```bash
export AWS_DEFAULT_REGION=us-east-1
cd terraform
terraform init
terraform apply
```

This creates the VPC (`10.0.0.0/16`), a public and a private subnet in
`us-east-1a`, the Internet and NAT Gateways, the route tables, the three
security groups, the key pair, and the three servers (IMDSv2 required). The
private key is written to `votingapp.pem` in the repo root (gitignored).

> If your IP changes, update `my_ip` and run
> `terraform apply -target=aws_security_group.web`.

## How to deploy the services

```bash
./deploy.sh
```

Configures the data server first, then the worker, then the web server, all
through the jump host. The script is **idempotent** (run it twice, nothing
breaks), uses strict mode, waits for the NAT/package mirror, runs a health
check after each tier, and reads every address from `terraform output`.

Each service runs under systemd as its own non-root user with
`Restart=on-failure`. `vote` binds port 80 without root via
`CAP_NET_BIND_SERVICE`.

## Reaching the private servers

The worker and data servers have no public IP; reach them through the
web-server (jump host) with the included `ssh_config`:

```bash
ssh -F ssh_config votingapp-web
ssh -F ssh_config votingapp-worker   # ProxyJump over web
ssh -F ssh_config votingapp-data     # ProxyJump over web
```

After a destroy/rebuild the addresses change: update the `HostName` lines and
delete `.known_hosts`.

## Teardown

```bash
cd terraform && terraform destroy
./verify-teardown.sh   # must end with: TEARDOWN VERIFIED
```

## Notes & learnings

- **NAT Gateway timing:** private servers can't install packages until the NAT
  Gateway is `available`; `deploy.sh` waits for the mirror before installing.
- **Unpinned Availability Zone:** without an explicit AZ, AWS picks one, and a
  later rebuild can pick a different one — non-deterministic, breaks
  reproducibility across rebuilds. Fixed by pinning each subnet to
  `${var.region}a`.
- **vote on port 80 as non-root:** solved with `CAP_NET_BIND_SERVICE`, not by
  running as root.