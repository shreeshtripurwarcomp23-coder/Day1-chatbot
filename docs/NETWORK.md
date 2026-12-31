# Architecture and network plan

## User path and deployment path

```mermaid
flowchart LR
  subgraph Staff["ShopEase staff network (one allowed IP)"]
    U([Browser])
  end
  subgraph GH["GitHub"]
    PR[Pull request<br/>CI checks] --> M[merge to main] --> R[Release:<br/>build, scan, SBOM]
    R -->|push :sha| GHCR[(GHCR image<br/>tag = commit SHA)]
    R --> A{{production<br/>approval}} --> D[Deploy job]
  end
  subgraph AWS["AWS (one region)"]
    subgraph VPC["VPC 10.20.0.0/16"]
      subgraph PUB["Public subnet 10.20.1.0/24"]
        EC2["EC2 Ubuntu 24.04<br/>no key pair, IMDSv2<br/>Docker: container :8501"]
      end
      subgraph PRIV["Private subnet 10.20.2.0/24"]
        EMPTY[(empty, no internet route)]
      end
    end
    IGW[Internet gateway]
    SSM[Systems Manager]
    PS[(Parameter Store<br/>SecureString + KMS)]
    CW[CloudWatch alarms -> SNS e-mail]
  end
  U -->|TCP 8501 only, from allowed IP| IGW --> EC2
  D -->|OIDC -> STS 1h role| SSM -->|Run Command: deploy.sh| EC2
  EC2 -->|pull image| GHCR
  EC2 -->|GetParameter, decrypt| PS
  EC2 -->|HTTPS| GROQ[Groq API]
  EC2 -.status checks.-> CW
```

**User path:** browser → internet gateway → security group (8501 from one /32) →
EC2 → container. Nothing else is reachable from the internet.

**Deployment path:** merge → GitHub builds and pushes the image → approval →
GitHub gets 1-hour AWS credentials via OIDC → `ssm:SendCommand` → the SSM agent
(outbound HTTPS from the server) runs `deploy.sh` → the script pulls from GHCR,
reads the key from Parameter Store, starts and verifies the container.
No inbound port is needed for deployment, and nobody logs in.

## CIDR plan

| Range | Size | Use | Route table |
|---|---|---|---|
| `10.20.0.0/16` | 65,536 | VPC | — |
| `10.20.1.0/24` | 251 usable | **public** subnet, AZ a: the EC2 instance | `shopease-public-rt`: `10.20.0.0/16 → local`, `0.0.0.0/0 → igw` |
| `10.20.2.0/24` | 251 usable | **private** subnet, AZ a: empty | `shopease-private-rt`: `10.20.0.0/16 → local` only |
| `10.20.3.0/24`… | | reserved for a second AZ / growth | |

AWS reserves 5 addresses per subnet (network, router, DNS, future, broadcast).

**What makes a subnet public:** its route table has a route `0.0.0.0/0` to an
internet gateway (and the instance has a public IP). The private subnet has no
such route, so nothing in it can be reached from, or reach, the internet.

**What would go in the private subnet:** things that must never be reachable
from the internet — a database (RDS), a cache (ElastiCache), or the app itself
behind a load balancer in the public subnets (with VPC endpoints or a NAT
gateway for outbound calls).

## Security group `shopease-app-sg`

| Direction | Protocol | Port | Source / destination | Why |
|---|---|---|---|---|
| Inbound | TCP | 8501 | `<your IP>/32` | the app has no login, so only one IP |
| Outbound | TCP | 443 | `0.0.0.0/0` | Groq API, GHCR, SSM/KMS/STS endpoints |
| Outbound | TCP | 80 | `0.0.0.0/0` | Ubuntu package mirrors |

No inbound 22. No key pair. `sshd` disabled by the bootstrap script.

## IAM

| Principal | Can do | Cannot do |
|---|---|---|
| EC2 instance role `shopease-ec2-role-<region>` | Session Manager (`AmazonSSMManagedInstanceCore`), `ssm:GetParameter(s)` on `/shopease/prod/*`, `kms:Decrypt` via SSM | anything else |
| GitHub deploy role `shopease-github-deploy` | `ssm:SendCommand` with `AWS-RunShellScript` to **this instance only**, read command results | read parameters, touch EC2/IAM, run elsewhere |
| Trust of the deploy role | `sts:AssumeRoleWithWebIdentity` only when `aud = sts.amazonaws.com` and `sub = repo:<owner>@<owner-id>/<repo>@<repo-id>:environment:production` (immutable subject of this fork) | other repositories, other branches/environments, pull requests |
| KMS key `alias/shopease-groq` | admins: manage + encrypt; instance role: decrypt via SSM | admins cannot decrypt the Groq key |

## Public IP after stop/start

The instance gets an auto-assigned public IPv4. It **survives a reboot** but
**changes after a stop and start** (it is released on stop). Update `APP_URL`
then, or attach an Elastic IP if a fixed address is needed.
