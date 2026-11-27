terraform {
  required_version = ">= 1.5.0"
  required_providers {
    aws = {
      source  = "hashicorp/ aws"
      version = "~> 5.0"
    }
  }
}

provider " aws" {
  region = "eu-west-1"
}

# PRODUCTION - Real Jumia sizing. Do NOT run on Free Tier without approval.
# RDS db.m6g.large Multi-AZ, EKS t3.large 2-4 nodes, 3 AZs, backup 7 days.

module "vpc" {
  source  = "terraform-aws-modules/vpc/aws"
  version = "5.0.0"
  name    = "jumia-ecommerce-vpc"
  cidr    = "10.20.0.0/16"
  azs             = ["eu-west-1a", "eu-west-1b", "eu-west-1c"]
  private_subnets = ["10.20.1.0/24", "10.20.2.0/24", "10.20.3.0/24"]
  public_subnets  = ["10.20.101.0/24", "10.20.102.0/24", "10.20.103.0/24"]
  enable_nat_gateway   = true
  single_nat_gateway   = true
  enable_dns_hostnames = true
  enable_dns_support   = true
  tags = { Project = "migrate-replatform-ecommerce-production" }
}

module "eks" {
  source  = "terraform-aws-modules/eks/aws"
  version = "19.15.3"
  cluster_name    = "jumia-ecommerce-eks"
  cluster_version = "1.33"
  vpc_id     = module.vpc.vpc_id
  subnet_ids = module.vpc.private_subnets
  cluster_endpoint_public_access = true
  eks_managed_node_groups = {
    magento = {
      desired_size   = 2
      min_size       = 2
      max_size       = 4
      instance_types = ["t3.large"]
      capacity_type  = "ON_DEMAND"
    }
  }
  tags = { Project = "migrate-replatform-ecommerce-production" }
}

resource "aws_kms_key" "ecommerce" {
  description             = "Ecommerce RDS and S3 encryption"
  deletion_window_in_days = 7
  enable_key_rotation     = true
}

resource "aws_s3_bucket" "images" {
  bucket = "jumia-gh-images-atapo-2026"
}

resource "aws_s3_bucket_server_side_encryption_configuration" "images" {
  bucket = aws_s3_bucket.images.id
  rule {
    apply_server_side_encryption_by_default {
      kms_master_key_id = aws_kms_key.ecommerce.arn
      sse_algorithm     = " aws:kms"
    }
  }
}

resource "aws_s3_bucket_lifecycle_configuration" "images" {
  bucket = aws_s3_bucket.images.id
  rule {
    id     = "to-glacier"
    status = "Enabled"
    filter {}
    transition {
      days          = 90
      storage_class = "GLACIER"
    }
  }
}

resource "aws_db_subnet_group" "rds" {
  name       = "jumia-rds-subnet-group"
  subnet_ids = module.vpc.private_subnets
}

resource "aws_security_group" "rds" {
  name        = "jumia-rds-sg"
  description = "RDS least privilege"
  vpc_id      = module.vpc.vpc_id
  ingress {
    description     = "MySQL from EKS only"
    from_port       = 3306
    to_port         = 3306
    protocol        = "tcp"
    security_groups = [module.eks.cluster_security_group_id]
  }
  egress {
    from_port   = 0
    to_port     = 0
    protocol    = "-1"
    cidr_blocks = ["0.0.0.0/0"]
  }
}

resource "aws_db_instance" "magento" {
  identifier             = "jumia-magento-mysql8"
  engine                 = "mysql"
  engine_version         = "8.0"
  instance_class         = "db.m6g.large"
  allocated_storage      = 100
  storage_type           = "gp3"
  storage_encrypted      = true
  kms_key_id             = aws_kms_key.ecommerce.arn
  multi_az               = true
  db_name                = "magento"
  username               = "magento_admin"
  password               = "ChangeMe12345Secure!"
  db_subnet_group_name   = aws_db_subnet_group.rds.name
  vpc_security_group_ids = [aws_security_group.rds.id]
  backup_retention_period = 7
  skip_final_snapshot    = true
  publicly_accessible    = false
}
