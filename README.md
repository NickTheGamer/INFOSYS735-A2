# AnyGroupLLC: AWS Cloud Migration

A highly available, three-tier AWS architecture for a case-study online retailer, designed to a client brief and deployed as a working prototype with CloudFormation.

![Production architecture](docs/architecture.png)
*Full production design. The prototype in this repo deploys a scaled-down version (see About).*

## Architecture

The prototype deploys the core of the design across three availability zones:

- **Network:** VPC with public, private app and isolated database subnets in each AZ, NAT gateways, network ACLs per tier and an S3 gateway endpoint
- **Web tier:** internet-facing Application Load Balancer in front of an auto scaling group of Apache/PHP web servers
- **App tier:** internal Application Load Balancer in front of an auto scaling group of PHP API servers
- **Scaling:** CPU-based step scaling on both tiers, with CloudWatch alarms and SNS notifications
- **Data tier:** primary and standby MariaDB instances with replication, credentials in Secrets Manager, and product images in an encrypted S3 bucket that moves to Glacier after 30 days
- **Stock feature:** a Lambda function, run every 5 minutes, that forecasts when items will run out from recent sales, stores the forecasts in DynamoDB and sends low-stock alerts through SNS

## Security & Monitoring

- **Layered network controls:** security groups chained tier to tier (public ALB → web → internal ALB → app → database), network ACLs per tier, and database subnets with no route to the internet
- **Web application firewall:** AWS WAF on the public load balancer with per-IP rate limiting, AWS's IP reputation list and common rule set
- **Threat detection and auditing:** GuardDuty, CloudTrail logging to CloudWatch, and VPC Flow Logs capturing all traffic
- **Security alerting:** CloudWatch alarms on WAF blocks, rejected traffic and unauthorised API calls, sent to a dedicated security SNS topic
- **Data protection:** encrypted S3 bucket with all public access blocked, and database credentials generated and stored in Secrets Manager

## Repository Layout

| Path | Contents |
|---|---|
| `templates/network.yaml` | VPC, subnets, routing, NAT gateways, network ACLs, security groups, flow logs |
| `templates/data.yaml` | Encrypted S3 bucket for catalogue images |
| `templates/app.yaml` | Load balancers, web and app auto scaling groups, database, WAF, stock Lambda, alarms |
| `templates/feature.yaml` | Security monitoring: CloudTrail, GuardDuty and security alarms |
| `scripts/` | Deploy, teardown and cost-check scripts |
| `docs/` | Network build guide and architecture diagram |
| `images/` | Product images for the store's S3 bucket (sourced from Unsplash) |

## Deploy & Teardown

Built for AWS Academy Learner Lab and run from CloudShell in `us-east-1`.

```bash
./scripts/deploy.sh              # deploy all stacks in order: network, data, app, feature
./scripts/deploy.sh app          # deploy a single stack
./scripts/teardown.sh --dry-run  # show what would be deleted
./scripts/teardown.sh            # delete all stacks in reverse order
./scripts/whats-running.sh       # list anything still costing money
```

## About

Group project for INFOSYS735 Cloud Computing Architecture, University of Auckland, 2026. The diagram is the full production design, including CloudFront, Shield Advanced, Multi-AZ RDS and disaster recovery to Sydney. Learner Lab restrictions meant the deployed prototype is scaled down, runs in `us-east-1` and hosts the database on EC2 instead of RDS.

Group members: Nicholas Coetzee, Karanbir Singh, Ibrahim Waheed
