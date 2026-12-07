# Unit tests for the module's own logic against the mock provider: the use_kms
# toggle, bucket names built from name_prefix, and how the resources point at
# each other. Fixed settings such as versioning and the public access block
# are left out, since asserting a literal only repeats the config.

mock_provider "aws" {}

variables {
  name_prefix = "test-prefix"
  tags = {
    Environment = "test"
  }
}

run "defaults_use_aes256" {
  command = plan

  assert {
    condition = alltrue([
      for sse in [
        aws_s3_bucket_server_side_encryption_configuration.this,
        aws_s3_bucket_server_side_encryption_configuration.this-logs,
      ] :
      one(sse.rule).apply_server_side_encryption_by_default[0].sse_algorithm == "AES256"
    ])
    error_message = "Without use_kms, both buckets should use AES256 encryption"
  }

  # kms_master_key_id is optional and computed, so a null in config is unknown
  # at plan and random after a mock apply. The key count stands in for it.
  assert {
    condition     = length(aws_kms_key.this) == 0
    error_message = "Without use_kms, the module should create no KMS key"
  }
}

run "bucket_names_derive_from_name_prefix" {
  command = plan

  assert {
    condition     = aws_s3_bucket.this.bucket_prefix == "test-prefix-tf-state"
    error_message = "The state bucket's prefix should be name_prefix followed by -tf-state"
  }

  assert {
    condition     = aws_s3_bucket.this-logs.bucket_prefix == "test-prefix-tf-state-logs"
    error_message = "The logs bucket's prefix should be name_prefix followed by -tf-state-logs"
  }
}

run "kms_requires_principal_arns" {
  command = plan

  variables {
    use_kms        = true
    principal_arns = []
  }

  expect_failures = [
    var.principal_arns,
  ]
}

run "logs_bucket_policy_requires_statement_list" {
  command = plan

  variables {
    logs_bucket_policy = jsonencode({
      Version   = "2012-10-17"
      Statement = { Effect = "Allow", Action = "s3:GetObject" }
    })
  }

  expect_failures = [
    var.logs_bucket_policy,
  ]
}

# The runs below apply against the mock provider and share state, so each run
# updates the backend the run before it left behind. The last one turns KMS
# off again, and the framework destroys everything when the file finishes.
run "apply_without_kms" {
  command = apply

  assert {
    condition     = output.kms_key_id == null
    error_message = "kms_key_id should be null when use_kms is false"
  }

  assert {
    condition = (
      aws_s3_bucket_logging.this.bucket == aws_s3_bucket.this.id &&
      aws_s3_bucket_logging.this.target_bucket == aws_s3_bucket.this-logs.id
    )
    error_message = "Access logs for the state bucket should go to the logs bucket"
  }

  # Buckets with ACLs turned off only take access logs when the bucket policy
  # lets the logging service write under the target prefix.
  assert {
    condition     = aws_s3_bucket_policy.this-logs.bucket == aws_s3_bucket.this-logs.id
    error_message = "The log delivery policy should attach to the logs bucket"
  }

  assert {
    condition = jsondecode(aws_s3_bucket_policy.this-logs.policy).Statement == [{
      Sid       = "AllowS3ServerAccessLogDelivery"
      Effect    = "Allow"
      Principal = { Service = "logging.s3.amazonaws.com" }
      Action    = "s3:PutObject"
      Resource  = "${aws_s3_bucket.this-logs.arn}/${aws_s3_bucket_logging.this.target_prefix}*"
      Condition = {
        ArnLike      = { "aws:SourceArn" = aws_s3_bucket.this.arn }
        StringEquals = { "aws:SourceAccount" = data.aws_caller_identity.current.account_id }
      }
    }]
    error_message = "The logs bucket policy should only let S3 log delivery for the state bucket, from this account, write objects under the logging target prefix"
  }
}

run "add_logs_bucket_statements_on_existing_backend" {
  command = apply

  variables {
    logs_bucket_policy = jsonencode({
      Version = "2012-10-17"
      Statement = [{
        Sid       = "AllowAuditorRead"
        Effect    = "Allow"
        Principal = { AWS = "arn:aws:iam::123456789012:role/auditor" }
        Action    = "s3:GetObject"
        Resource  = "*"
      }]
    })
  }

  assert {
    condition = [for s in jsondecode(aws_s3_bucket_policy.this-logs.policy).Statement : s.Sid] == [
      "AllowS3ServerAccessLogDelivery",
      "AllowAuditorRead",
    ]
    error_message = "The logs bucket policy should keep the log delivery statement and add the statements from logs_bucket_policy after it"
  }

  assert {
    condition = (
      jsondecode(aws_s3_bucket_policy.this-logs.policy).Statement[1] ==
      jsondecode(var.logs_bucket_policy).Statement[0]
    )
    error_message = "Statements from logs_bucket_policy should reach the logs bucket policy unchanged"
  }
}

run "enable_kms_on_existing_backend" {
  command = apply

  variables {
    use_kms        = true
    principal_arns = ["arn:aws:iam::123456789012:role/operator", "arn:aws:iam::123456789012:role/ci"]
  }

  assert {
    condition     = length(aws_kms_key.this) == 1
    error_message = "use_kms should create exactly one KMS key"
  }

  assert {
    condition = alltrue([
      for sse in [
        aws_s3_bucket_server_side_encryption_configuration.this,
        aws_s3_bucket_server_side_encryption_configuration.this-logs,
      ] :
      one(sse.rule).apply_server_side_encryption_by_default[0].sse_algorithm == "aws:kms" &&
      one(sse.rule).apply_server_side_encryption_by_default[0].kms_master_key_id == aws_kms_key.this[0].arn
    ])
    error_message = "With use_kms, both buckets should use aws:kms with the module's KMS key"
  }

  assert {
    condition = (
      jsondecode(aws_kms_key.this[0].policy).Statement[0].Principal.AWS ==
      "arn:aws:iam::${data.aws_caller_identity.current.account_id}:root"
    )
    error_message = "The KMS key policy should give the root of the caller's account full access"
  }

  assert {
    condition     = toset(jsondecode(aws_kms_key.this[0].policy).Statement[1].Principal.AWS) == toset(var.principal_arns)
    error_message = "The KMS key policy should grant access to every ARN in principal_arns"
  }

  assert {
    condition     = output.kms_key_id == [aws_kms_key.this[0].key_id]
    error_message = "kms_key_id should hold the created key's ID when use_kms is true"
  }
}

run "disable_kms_on_existing_backend" {
  command = apply

  assert {
    condition     = length(aws_kms_key.this) == 0
    error_message = "Turning use_kms off should remove the KMS key"
  }

  assert {
    condition = alltrue([
      for sse in [
        aws_s3_bucket_server_side_encryption_configuration.this,
        aws_s3_bucket_server_side_encryption_configuration.this-logs,
      ] :
      one(sse.rule).apply_server_side_encryption_by_default[0].sse_algorithm == "AES256"
    ])
    error_message = "Turning use_kms off should switch both buckets back to AES256"
  }
}
