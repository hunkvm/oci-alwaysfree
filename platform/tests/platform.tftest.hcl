# Tests of the platform stack: access scope, state bucket, quota, and input validation.
# Offline: the OCI provider is mocked.

mock_provider "oci" {}

override_data {
  target = data.oci_objectstorage_namespace.this
  values = { namespace = "examplens" }
}

variables {
  tenancy_id           = "ocid1.tenancy.oc1..example"
  region               = "ap-singapore-1"
  alert_email          = "you@example.com"
  terraform_user_email = "you+terraform@example.com"
}

run "terraform_group_is_scoped" {
  command = plan

  assert {
    condition = alltrue([
      for s in oci_identity_policy.terraform.statements :
      !strcontains(s, "in tenancy") || strcontains(s, "to inspect tenancies in tenancy")
    ])
    error_message = "The terraform group must not get tenancy-wide access beyond inspect tenancies."
  }

  assert {
    condition = alltrue([
      for s in oci_identity_policy.terraform.statements :
      !strcontains(s, " objects in ") || strcontains(s, "where all {target.bucket.name = 'bucket-home-tfstate', target.object.name = 'workload-state/*'}") ||
      endswith(s, "to inspect objects in compartment cmp-home-platform where all {target.bucket.name = 'bucket-home-tfstate', request.operation = 'ListObjects'}")
    ])
    error_message = "Object access must be limited to workload-state/ in the state bucket, plus listing names."
  }
}

run "state_bucket_is_private_and_versioned" {
  command = plan

  assert {
    condition     = oci_objectstorage_bucket.tfstate.access_type == "NoPublicAccess" && oci_objectstorage_bucket.tfstate.versioning == "Enabled"
    error_message = "The state bucket must be private and versioned."
  }
}

run "rejects_compartment_ocid" {
  command = plan

  variables {
    tenancy_id = "ocid1.compartment.oc1..example"
  }

  expect_failures = [var.tenancy_id]
}

run "quota_caps_workload_at_always_free" {
  command = plan

  assert {
    condition     = oci_limits_quota.workload.statements[0] == "zero compute-core quotas in compartment cmp-home-workload"
    error_message = "The zero statement must come first, or it would override the free shapes."
  }

  assert {
    condition = toset(slice(oci_limits_quota.workload.statements, 1, length(oci_limits_quota.workload.statements))) == toset([
      "set compute-core quota standard-a1-core-count to 2 in compartment cmp-home-workload",
      "set compute-core quota standard-a1-core-regional-count to 2 in compartment cmp-home-workload",
      "set compute-core quota standard-e2-micro-core-count to 2 in compartment cmp-home-workload",
      "set compute-memory quota standard-a1-memory-count to 12 in compartment cmp-home-workload",
      "set block-storage quota total-storage-gb to 200 in compartment cmp-home-workload",
      "set block-storage quota backup-count to 5 in compartment cmp-home-workload",
    ])
    error_message = "Quotas must match the Always Free limits."
  }
}

run "lifecycle_deletes_only_old_state_versions" {
  command = plan

  assert {
    condition = alltrue([
      for r in oci_objectstorage_object_lifecycle_policy.tfstate.rules :
      r.is_enabled && r.action == "DELETE" && r.target == "previous-object-versions" && r.time_amount == "15" && r.time_unit == "DAYS"
    ]) && length(oci_objectstorage_object_lifecycle_policy.tfstate.rules) == 1
    error_message = "The only rule must delete previous versions after 15 days and never touch the live state."
  }

  assert {
    condition     = startswith(oci_identity_policy.state_lifecycle.statements[0], "Allow service objectstorage-ap-singapore-1 to manage object-family in compartment cmp-home-platform where any {")
    error_message = "Object Storage in the state bucket's region must be allowed to delete old versions, in cmp-home-platform only."
  }
}

run "state_retention_is_configurable" {
  command = plan

  variables {
    state_version_retention_days = 30
  }

  assert {
    condition     = one(oci_objectstorage_object_lifecycle_policy.tfstate.rules).time_amount == "30"
    error_message = "The lifecycle rule must use state_version_retention_days."
  }
}

run "rejects_zero_retention" {
  command = plan

  variables {
    state_version_retention_days = 0
  }

  expect_failures = [var.state_version_retention_days]
}

run "rejects_fractional_retention" {
  command = plan

  variables {
    state_version_retention_days = 1.5
  }

  expect_failures = [var.state_version_retention_days]
}
