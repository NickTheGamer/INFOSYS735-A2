# INFOSYS735 A2: AnyGroupLLC on AWS

Learner Lab implementation of proposed AnyGroupLLC AWS migration : a 3-AZ, two-tier web store (public ALB → web ASG → internal ALB → app ASG → RDS), plus a serverless stock feature (Lambda → DynamoDB).

This repo is the scaled-down prototype in us-east-1 due to Learner Lab limitations on EC2 instances and strict IAM roles.

## Layout

| Folder | Contents |
|---|---|
| `templates/` | CloudFormation Yaml template files: `network`, `data`, `app`, `feature` |
| `scripts/` | Deploy, teardown and cost-check scripts |
| `docs/` | Build guides and the demo script |
| `images`| Images for S3 and Site hosting in deployment (sourced from Unsplash) |

## Workflow

1. Build or change something (console, or edit a template).
2. If built in the console, generate a template with **CloudFormation → IaC generator** and save it in `templates/`.
3. Commit and push from your laptop.
4. In CloudShell: `git pull`, then `./scripts/deploy.sh <stack>`.
5. End of session: `./scripts/teardown.sh`. It lists console edits and console-created resources in the VPC, asks once, deletes them, then deletes the stacks.

Templates are the master copy. Console changes not saved into a template are lost at teardown.

| Command | Does |
|---|---|
| `./scripts/teardown.sh --dry-run` | Shows what would be deleted, deletes nothing |
| `./scripts/teardown.sh` | Deletes all stacks, plus console-made resources in the stack VPC |
| `./scripts/teardown.sh app` | Deletes one stack |
| `./scripts/teardown.sh --vpc vpc-123` | Empties and deletes a VPC that no stack manages (e.g. a console build) |
| `./scripts/whats-running.sh` | Lists anything still costing money |

## CloudShell setup (once per lab)

```bash
ssh-keygen -t ed25519            # press Enter at each prompt
cat ~/.ssh/id_ed25519.pub        # copy this
```

GitHub → repo **Settings → Deploy keys → Add deploy key** → paste, leave "Allow write access" unticked. Then:

```bash
git clone git@github.com:NickTheGamer/INFOSYS735-A2.git
cd INFOSYS735-A2
```

## Rules

- Region **us-east-1** only. Use **LabRole** / **LabInstanceProfile**; the lab cannot create IAM roles.
- Tag everything `Project = anygroup-a2` and name it `anygroup-...` (see `docs/01-network-console-build.md`).
- Never commit AWS credentials (the keys under "AWS Details" in Learner Lab).
- Max 9 EC2 instances at once in the lab. Keep ASG maximums within that.
- Tear down or stop resources at the end of each session. ALBs, NAT Gateways, RDS and public IPs bill while idle.

## Contributors
- Nicholas Coetzee
- Karanbir Singh
