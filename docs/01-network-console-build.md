# 01 Network: console build

Builds the lab network (2 AZs) in the console, then turns it into `templates/network.yaml`. Region **us-east-1**. About 30–45 min.

Names and CIDRs match the A2 diagram so the generated template lines up with it.

## Target

| Tier | AZ a (us-east-1a) | AZ b (us-east-1b) | Route table |
|---|---|---|---|
| Public | `anygroup-public-a` 10.0.1.0/24 | `anygroup-public-b` 10.0.2.0/24 | `anygroup-rt-public`: 0.0.0.0/0 → IGW |
| Private app | `anygroup-app-a` 10.0.11.0/24 | `anygroup-app-b` 10.0.12.0/24 | `anygroup-rt-app-a` / `-b`: 0.0.0.0/0 → NAT, S3 → endpoint |
| Isolated DB | `anygroup-db-a` 10.0.21.0/24 | `anygroup-db-b` 10.0.22.0/24 | `anygroup-rt-db`: local only |

Plus: VPC `anygroup-vpc` 10.0.0.0/16, one Internet Gateway, **one NAT Gateway** in `anygroup-public-a`, one S3 gateway endpoint.

Tag every resource `Project = anygroup-a2`. This makes them easy to pick out in the IaC generator.

## 1. VPC wizard

VPC console → **Create VPC** → **VPC and more**.

| Setting | Value |
|---|---|
| Name tag auto-generation | `anygroup` |
| IPv4 CIDR | 10.0.0.0/16 |
| Number of AZs | 2 (us-east-1a, us-east-1b) |
| Public subnets | 2 |
| Private subnets | 4 |
| Customize subnet CIDR blocks | public 10.0.1.0/24, 10.0.2.0/24; private 10.0.11.0/24, 10.0.12.0/24, 10.0.21.0/24, 10.0.22.0/24 |
| NAT gateways | In 1 AZ |
| VPC endpoints | S3 Gateway |
| Tags | add `Project = anygroup-a2` |

Check the preview: the first two private subnets (10.0.11/12) are app, the last two (10.0.21/22) are DB. Then **Create VPC**.

## 2. Fix-ups after the wizard

1. **Rename** the VPC, subnets, route tables, IGW and NAT Gateway to the names in the Target table (Name tag).
2. **DB route tables.** The wizard gives each private subnet its own route table with a NAT route. The DB tier must be isolated:
   - Rename one DB route table `anygroup-rt-db`, delete its 0.0.0.0/0 → NAT route and its S3 endpoint route.
   - Associate both DB subnets with it.
   - Delete the other, now unused, DB route table.
3. **App route tables**: keep both (`anygroup-rt-app-a`, `anygroup-rt-app-b`). Both point at the single NAT Gateway in AZ a. In production each AZ has its own NAT; we use one in the lab to save cost.

## 3. Network ACLs

VPC → Network ACLs → create three in `anygroup-vpc` and associate them with their subnets. NACLs are stateless, so return traffic needs the ephemeral range (1024–65535).

**`anygroup-nacl-public`** → `public-a`, `public-b`

| Direction | Rule | Type | Port | Source / Dest | Allow |
|---|---|---|---|---|---|
| In | 100 | HTTP | 80 | 0.0.0.0/0 | Allow |
| In | 110 | HTTPS | 443 | 0.0.0.0/0 | Allow |
| In | 120 | Custom TCP | 1024–65535 | 0.0.0.0/0 | Allow |
| Out | 100 | All traffic | All | 0.0.0.0/0 | Allow |

**`anygroup-nacl-app`** → `app-a`, `app-b`

| Direction | Rule | Type | Port | Source / Dest | Allow |
|---|---|---|---|---|---|
| In | 100 | HTTP | 80 | 10.0.0.0/16 | Allow (web → internal ALB) |
| In | 110 | Custom TCP | 8080 | 10.0.0.0/16 | Allow (internal ALB → app) |
| In | 120 | Custom TCP | 1024–65535 | 0.0.0.0/0 | Allow (return traffic) |
| Out | 100 | All traffic | All | 0.0.0.0/0 | Allow |

**`anygroup-nacl-db`** → `db-a`, `db-b`

| Direction | Rule | Type | Port | Source / Dest | Allow |
|---|---|---|---|---|---|
| In | 100 | MySQL | 3306 | 10.0.11.0/24 | Allow |
| In | 110 | MySQL | 3306 | 10.0.12.0/24 | Allow |
| In | 120 | MySQL | 3306 | 10.0.21.0/24 | Allow (RDS replication between DB subnets) |
| In | 130 | MySQL | 3306 | 10.0.22.0/24 | Allow (RDS replication between DB subnets) |
| In | 140 | Custom TCP | 1024–65535 | 10.0.0.0/16 | Allow (return traffic) |
| Out | 100 | All traffic | All | 10.0.0.0/16 | Allow |

The DB tier never talks to the internet, so its rules only cover the VPC.

## 4. Security groups

VPC → Security groups → create in `anygroup-vpc`. Leave outbound as the default (all). Create them in this order so each can reference the previous one.

| Name | Inbound | From |
|---|---|---|
| `anygroup-alb-sg` | HTTP 80 | 0.0.0.0/0 |
| `anygroup-web-sg` | HTTP 80 | `anygroup-alb-sg` |
| `anygroup-intalb-sg` | HTTP 80 | `anygroup-web-sg` |
| `anygroup-app-sg` | Custom TCP 8080 | `anygroup-intalb-sg` |
| `anygroup-db-sg` | MySQL 3306 | `anygroup-app-sg` |

No SSH (22) anywhere. Instances are reached through Systems Manager Session Manager.

Lab vs production: the public ALB takes HTTP 80 from anywhere because the lab has no domain or certificate. Production uses HTTPS from the CloudFront prefix list only.

## 5. Generate the template

CloudFormation → **IaC generator**:

1. **Start a new scan** (scan all resources). Wait for it to finish.
2. **Create template** → name `anygroup-network`.
3. Add the resources tagged `Project = anygroup-a2`: VPC, subnets, IGW (+ attachment), NAT Gateway, Elastic IP, route tables (+ routes, associations), S3 endpoint, NACLs (+ entries, associations), security groups (+ ingress rules).
4. Accept the suggested related resources, then create.
5. **Download** the YAML and save it as `templates/network.generated.yaml`. Commit and push.

The generated file will contain this account's IDs. It gets cleaned into a portable `templates/network.yaml` (Claude can do this), which is then tested with `./scripts/deploy.sh network` in another lab.

## 6. End of session

The NAT Gateway (~US$0.045/h) and its Elastic IP bill while idle. Once `network.yaml` deploys cleanly, delete the hand-built VPC and use the template from then on. Until then, run `./scripts/whats-running.sh` before you finish and delete the NAT Gateway if you are stopping for the day.
