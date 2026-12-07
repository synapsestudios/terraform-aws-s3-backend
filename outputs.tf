output "kms_key_id" {
  value       = length(aws_kms_key.this) > 0 ? aws_kms_key.this[*].key_id : null
  description = "The provisioned KMS key id"
}

output "s3_bucket_id" {
  value       = aws_s3_bucket.this.id
  description = "The name of the s3 terraform backend bucket"
}

output "logs_bucket_id" {
  value       = aws_s3_bucket.this-logs.id
  description = "The name of the s3 bucket that receives the backend bucket's access logs"
}

output "logs_bucket_arn" {
  value       = aws_s3_bucket.this-logs.arn
  description = "The ARN of the s3 bucket that receives the backend bucket's access logs. Use it to scope statements passed in logs_bucket_policy."
}
