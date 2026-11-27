# migrate-replatform-ecommerce — Jumia Ghana

## What is this project?

**Mama style:** Jumia Ghana shop was in an old house on one small generator. We moved it to AWS, and while moving we changed the furniture to better furniture.

**Tech style:** Re-platform (not lift-and-shift) of self-hosted Magento from single-server EBS + MySQL 5.6 to AWS: S3 Intelligent-Tiering + Glacier + RDS MySQL 8.0 + EKS.

> This repo contains **TWO** Terraform stacks. Read this README first so you do not mix them up.

| Stack | Folder | Purpose | Cost |
|---|---|---|---|
| **Production** | `terraform/production/` | What a CTO should run in real Jumia. Real sizing, real Multi-AZ, real backup. | ~$415/mo + DataSync one-time ~$62.50 |
| **Lab / Portfolio** | `terraform/lab/` | What I actually ran to prove the path on Free Tier. Same architecture, smaller sizes, then destroyed. | ~$0 Free Tier, then destroyed |

**Do NOT run both at the same time. They use the same bucket / cluster names. Run one, destroy it, then run the other if you need to.**

---

## 1. Real-world scenario

### Before (Old Shop — PHASE A)

- Magento self-hosted on 1 EC2 / VM
- 5TB images on `D:\images` on EBS — $400/mo
- MySQL 5.6, 100GB, on the SAME box
- Single AZ, single point of failure, manual backup, manual patching
- If that one box dies, shop dies

### After (New Shop — PHASE C)

- Magento on **EKS** (pods, auto-scaling)
- Images on **S3 Intelligent-Tiering**, auto to **Glacier Flexible** after 90 days
- Database on **RDS MySQL 8.0 Multi-AZ**
- **KMS** encryption with rotation for S3 + RDS
- **SG least privilege:** RDS allows 3306 ONLY from EKS cluster SG
- **DataSync** moves files, **DMS Full-load + CDC** moves database

### What is Magento?

Magento (Adobe Commerce) is open-source e-commerce software on PHP + MySQL. It handles catalogue, images, cart, checkout, orders, customers, admin panel. We keep Magento. We do NOT change to Shopify. We change where it runs and where it stores things.

### What is DMS Full-load + CDC?

- **DMS = Database Migration Service** — AWS truck that moves database.
- **CDC = Change Data Capture** — full meaning.
- **Full-load:** First day, carry ALL old stock in one big truck to new house. That's 100GB.
- **CDC:** While we are carrying, customers are still buying in old shop. CDC is a boy standing at old shop writing down every new sale, running to new shop to update it. New shop never misses an order.

Without CDC, shop must close for hours. With CDC, shop stays open, cutover downtime is only 15 min.



## 2. Production design (what CTO should run)

### Architecture

```
Customer (phone / laptop)
  -> Types jumia.com.gh
  -> Route 53 DNS -> EKS ALB
  -> ALB -> healthy EKS Pod (Magento)
     -> Needs picture? -> S3 via CloudFront
     -> Needs order? -> RDS MySQL 8.0
  -> Customer sees shop + can checkout
```

### Production sizing

| Resource | Production value |
|---|---|
| VPC | 10.20.0.0/16, 3 AZs: eu-west-1a/b/c, public + private |
| VPC module | terraform-aws-modules/vpc/aws 5.0.0 |
| EKS | terraform-aws-modules/eks/aws 19.15.3, Kubernetes 1.33 |
| EKS nodes | t3.large, desired 2, min 2, max 4, ON_DEMAND |
| RDS | db.m6g.large, 100GB gp3, Multi-AZ true, backup 7 days, encrypted KMS |
| S3 | jumia-gh-images-atapo-2026, KMS, lifecycle to Glacier after 90 days |
| KMS | Rotation true, deletion window 7 days |
| HPA | CPU 65%, min 1, max 4, scale-down stabilization 300s |
| DataSync | Agent in VPC, task D:\images -> S3, bandwidth 100MB/s, 5TB ~14 hours |
| DMS | Replication instance dms.t3.medium, Source on-prem MySQL 5.6 at 192.168.0.10:3306, Target RDS 8.0, Task type = Migrate existing data and replicate ongoing changes (Full-load + CDC) |

### Production cost

- S3 Intelligent-Tiering 5TB ~$115/mo + Glacier after 90d ~$20/mo
- RDS Multi-AZ db.m6g.large ~$280/mo
- EKS cluster $73/mo + nodes
- DataSync $0.0125/GB one-time ~$62.50 for 5TB
- **Total ~$415/mo** — saving is not monthly, saving is no downtime + managed + scalable.

### RTO / RPO / Cutover

- **RTO 15 min = How long shop is closed max.** Shop closed 15 min during cutover.
- **RPO 5 min = How much data we can afford to lose max.** With CDC lag near 0, real loss near 0.
- **Cutover:** 1) Stop old writes 15 min = Magento maintenance mode, no new orders. 2) Final DataSync delta = move only files changed since last run, not all 5TB again. 3) Wait DMS CDC lag = 0 = new DB caught up. 4) Flip DNS to EKS ALB = Route 53 A-record jumia.com.gh from old EC2 IP to EKS ALB DNS. 5) Start Magento on EKS.
- **Rollback:** Flip DNS back to old EC2 IP. Old shop kept 1 week, not deleted on cutover day.
- **Tradeoff:** 15 min downtime for clean cutover vs risky zero-downtime.
- **Failure story:** DataSync throttled at 100MB/s because on-prem upload shared. Fix: run at night, set 100MB/s, verify with S3 inventory. DMS CDC lagged because MySQL 5.6 binlog_format was STATEMENT. Fix: set to ROW, restart in window, restart task.

---

## 3. Lab design (what was actually run in this portfolio)

Same architecture, same code shape, smaller sizes to stay in Free Tier and to run on a 4GB laptop. **Lab proves the path, production is the real design.**

### What changed and WHY — full limitation table

| # | Production | Lab (this repo) | Why it changed |
|---|---|---|---|
| 1 | RDS db.m6g.large, 100GB gp3, Multi-AZ true, backup 7 | RDS db.t3.micro, 20GB gp2, Multi-AZ false, backup 0 | db.m6g.large is NOT Free Tier. Free Tier RDS = t3.micro 20GB Single-AZ only. Backup 7 gave `FreeTierRestrictionError`. Lab uses backup 0 to pass Free Tier. |
| 2 | EKS nodes t3.large, 2-4 nodes, 3 AZs | EKS nodes t3.small, 1-2 nodes, 2 AZs | t3.large + 3 AZs costs more, lab uses smallest that proves EKS + HPA. |
| 3 | VPC 3 AZs | VPC 2 AZs (eu-west-1a/b) | 2 AZs enough to prove private/public + NAT + RDS subnet group, saves cost. |
| 4 | EKS Kubernetes 1.28 (original brief) | EKS Kubernetes 1.33 | AWS removed 1.28, then removed 1.30. 1.33 is supported in eu-west-1 in 2026. Module stays 19.15.3, only cluster_version changes. |
| 5 | S3 lifecycle rule without filter | S3 lifecycle rule with `filter {}` | Provider now requires `filter` or `prefix` in lifecycle rule, otherwise warning / future error. |
| 6 | DataSync real task 5TB | S3 Sync as lab equivalent | **DataSync is NOT in Free Tier.** It charges $0.0125/GB. Lab uses `aws s3 sync` — same bucket, same KMS, same lifecycle. Production still uses DataSync. |
| 7 | DMS live task from on-prem 192.168.0.10 | DMS design documented, live task not run from a file | DMS is applicable on Free Tier, but DMS needs a **live MySQL Server** (mysqld on 3306). In lab old DB is only a file `old-shop/old-magento.sql`, not a live server. DMS cannot connect to a file. So we document source/target/task, we do NOT pretend S3 file = DMS. No Python, no mysql client needed — DMS is server-to-server. |
| 8 | Full Magento 2GB+ install | Magento demo: index.php + Dockerfile + HPA yaml | Full Magento needs Composer, PHP 8.1, Elasticsearch, 2GB+. It would kill 4GB laptop and fail apply. Demo proves EKS -> S3 and EKS -> RDS paths. |
| 9 | YAML with short list syntax | YAML with explicit list indentation | YAML error `line 16: did not find expected key` came from wrong spaces before `- name:` / `- containerPort:`. Fixed indentation in this repo. |


### What S3 Sync did NOT do

S3 Sync moved `old-magento.sql` as a **file** to S3. It did NOT load rows into RDS. S3 = files (images). RDS = rows (orders). Different. DMS moves rows. Do not confuse file copy with database migration.



## 4. Folder structure

```
migrate-replatform-ecommerce/
  README.md
  terraform/
    production/
      main.tf
      outputs.tf
    lab/
      main.tf
      outputs.tf
  app/
    index.php
    Dockerfile
    magento-hpa.yaml
  old-shop/
    image1.jpg
    image2.jpg
    old-magento.sql
```

---

## 5. How to run — Lab (Free Tier)

From project root in VS Code PowerShell:

```powershell
cd terraform/lab
```

```powershell
terraform init
```

```powershell
terraform fmt -recursive
```

```powershell
terraform validate
```

```powershell
terraform apply -auto-approve
```

Outputs:

```
eks_cluster_name = "jumia-ecommerce-eks"
rds_endpoint = "jumia-magento-mysql8.cvioc8kw2928.eu-west-1.rds.amazonaws.com"
s3_images_bucket = "jumia-gh-images-atapo-2026"
```

Then:

```powershell
cd ../..
```

```powershell
aws s3 sync old-shop s3://jumia-gh-images-atapo-2026 --region eu-west-1
```

If you are inside `old-shop`, use `.` not `old-shop`:

```powershell
aws s3 sync . s3://jumia-gh-images-atapo-2026 --region eu-west-1
```

```powershell
aws s3 ls s3://jumia-gh-images-atapo-2026 --region eu-west-1
```

EKS deploy:

```powershell
aws eks update-kubeconfig --name jumia-ecommerce-eks --region eu-west-1
```

```powershell
kubectl apply -f app/magento-hpa.yaml
```

```powershell
kubectl get pods
```

```powershell
kubectl get hpa
```

Expected: `magento-xxxx 1/1 Running`, `magento-hpa 1-4 65%`.

## 6. How to run — Production (do NOT run on Free Tier account without approval)

```powershell
cd terraform/production
```

```powershell
terraform init
```

```powershell
terraform fmt -recursive
```

```powershell
terraform validate
```

```powershell
terraform apply -auto-approve
```

Then in AWS Console: DataSync Agent + Task + DMS Replication Instance + Endpoints + Task (Full-load + CDC). See Section 2 for exact values. Then deploy `app/` to EKS, test, cutover, hypercare 7 days.

## 7. Proof it works

- S3 ls shows image1.jpg, image2.jpg
- RDS status available
- kubectl get pods shows magento Running
- kubectl get hpa shows 1-4, 65%
- In production: ALB URL loads, image loads from S3, test order appears in RDS

## 8. Destroy (after push)

```powershell
cd terraform/lab
```

```powershell
terraform destroy -auto-approve
```

Or for production:

```powershell
cd terraform/production
```

```powershell
terraform destroy -auto-approve
```

## 9. SA day-to-day after re-platforming

- Monitor: CloudWatch ALB latency, EKS CPU, RDS connections, S3 errors, DMS lag
- Cost: S3 to Glacier after 90 days, RDS not over-provisioned
- Patch: EKS, RDS, Magento rolling updates, no downtime
- Backup/DR: RDS restore test, RTO 15 / RPO 5 drill quarterly
- Security: KMS rotation, SG audit 3306 only from EKS, IAM for DataSync/DMS
- Incidents: Black Friday checkout fail = SA first call
- Improve: CloudFront caching, WAF, RDS autoscaling, Graviton

SA designs, operates, improves — does not just watch.

## 10. Errors fixed in this project

See PDF `migrate-replatform-ecommerce.pdf` for full errors / meanings / troubleshooting table.

---

**Author:** Atapoayi Ishmael Kwame — Solutions Architect | AWS, Terraform, EKS
**Project:** 04 in SA Portfolio (10 projects, 7 buckets)
