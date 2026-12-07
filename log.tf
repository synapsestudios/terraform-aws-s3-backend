resource "aws_s3_bucket" "this-logs" {
  bucket_prefix = "${var.name_prefix}-tf-state-logs"
  tags          = var.tags
}

resource "aws_s3_bucket_public_access_block" "this-logs" {
  bucket = aws_s3_bucket.this-logs.id

  block_public_acls       = true
  block_public_policy     = true
  ignore_public_acls      = true
  restrict_public_buckets = true
}

resource "aws_s3_bucket_server_side_encryption_configuration" "this-logs" {
  bucket = aws_s3_bucket.this-logs.id

  rule {
    apply_server_side_encryption_by_default {
      kms_master_key_id = var.use_kms ? aws_kms_key.this[0].arn : null
      sse_algorithm     = var.use_kms ? "aws:kms" : "AES256"
    }
  }
}

locals {
  # With ACLs turned off, S3 server access logging needs this statement on
  # the target bucket's policy before it writes any logs.
  log_delivery_statement = {
    Sid       = "AllowS3ServerAccessLogDelivery"
    Effect    = "Allow"
    Principal = { Service = "logging.s3.amazonaws.com" }
    Action    = "s3:PutObject"
    Resource  = "${aws_s3_bucket.this-logs.arn}/${local.log_prefix}*"
    Condition = {
      ArnLike      = { "aws:SourceArn" = aws_s3_bucket.this.arn }
      StringEquals = { "aws:SourceAccount" = data.aws_caller_identity.current.account_id }
    }
  }
}

resource "aws_s3_bucket_policy" "this-logs" {
  bucket = aws_s3_bucket.this-logs.id

  policy = jsonencode({
    Version = "2012-10-17"
    Statement = concat(
      [local.log_delivery_statement],
      var.logs_bucket_policy == null ? [] : jsondecode(var.logs_bucket_policy).Statement,
    )
  })
}
