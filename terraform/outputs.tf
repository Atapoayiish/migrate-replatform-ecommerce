output "eks_cluster_name" {
  value = module.eks.cluster_name
}

output "rds_endpoint" {
  value = aws_db_instance.magento.address
}

output "s3_images_bucket" {
  value = aws_s3_bucket.images.id
}
