# Platform stack: compartments, quota, state bucket, Terraform user, and budget alerts.
# Runs with the ADMIN profile.
# The state stays local: run platform state backup after each apply (see platform/README.md).

terraform {
  required_providers {
    oci = {
      source  = "oracle/oci"
      version = "~> 6.0"
    }
  }
}

provider "oci" {
  region              = var.region
  config_file_profile = "ADMIN"
}

# --- Data sources ---

data "oci_objectstorage_namespace" "this" {
  compartment_id = var.tenancy_id
}

# --- Locals ---

locals {
  # A local, so the policy of terraform-runner does not depend on the bucket (see its depends_on).
  tfstate_bucket = "bucket-home-tfstate"
}

# --- Compartments ---
# Without enable_delete, destroy only forgets a compartment. OCI refuses to delete one that is not empty.

resource "oci_identity_compartment" "platform" {
  compartment_id = var.tenancy_id
  name           = "cmp-home-platform"
  description    = "Terraform state"
  enable_delete  = true
}

resource "oci_identity_compartment" "workload" {
  compartment_id = var.tenancy_id
  name           = "cmp-home-workload"
  description    = "VMs, network, and volumes"
  enable_delete  = true
}

# --- Quota ---
# A hard cap at the Always Free limits; the budget below only alerts.

resource "oci_limits_quota" "workload" {
  compartment_id = var.tenancy_id
  name           = "quota-home-workload"
  description    = "Caps compute and block storage in cmp-home-workload at the Always Free limits"
  # Evaluated in order, so the zero must come first: it blocks every shape, then the free ones are allowed back.
  # Each E2.1.Micro counts as 1 core, so 2 means two VMs.
  # A1 cores are checked per availability domain and per region, so both need a value.
  # The rest, except backup-count, apply per availability domain.
  statements = [
    "zero compute-core quotas in compartment ${oci_identity_compartment.workload.name}",
    "set compute-core quota standard-a1-core-count to 2 in compartment ${oci_identity_compartment.workload.name}",
    "set compute-core quota standard-a1-core-regional-count to 2 in compartment ${oci_identity_compartment.workload.name}",
    "set compute-core quota standard-e2-micro-core-count to 2 in compartment ${oci_identity_compartment.workload.name}",
    "set compute-memory quota standard-a1-memory-count to 12 in compartment ${oci_identity_compartment.workload.name}",
    "set block-storage quota total-storage-gb to 200 in compartment ${oci_identity_compartment.workload.name}",
    "set block-storage quota backup-count to 5 in compartment ${oci_identity_compartment.workload.name}",
  ]
}

# --- State bucket ---

resource "oci_objectstorage_bucket" "tfstate" {
  compartment_id = oci_identity_compartment.platform.id
  namespace      = data.oci_objectstorage_namespace.this.namespace
  name           = local.tfstate_bucket
  access_type    = "NoPublicAccess"
  versioning     = "Enabled"

  # On destroy, these wait for the bucket, and so for destroy_guard. Add new resources here too.
  depends_on = [
    oci_limits_quota.workload,
    oci_identity_policy.state_lifecycle,
    oci_identity_user_group_membership.terraform,
    oci_identity_policy.terraform,
    oci_budget_alert_rule.this,
  ]
}

# Lifecycle rules run as the Object Storage service, which has no access until granted.
resource "oci_identity_policy" "state_lifecycle" {
  compartment_id = var.tenancy_id
  name           = "policy-home-tfstate"
  description    = "Lets Object Storage delete old state versions"
  statements = [
    "Allow service objectstorage-${var.region} to manage object-family in compartment ${oci_identity_compartment.platform.name} where any {request.permission = 'BUCKET_INSPECT', request.permission = 'BUCKET_READ', request.permission = 'OBJECT_INSPECT', request.permission = 'OBJECT_DELETE', request.permission = 'OBJECT_VERSION_DELETE'}",
  ]

  # One at a time: changing two policies of the tenancy at once can fail with 412 NoEtagMatch.
  depends_on = [oci_identity_policy.terraform]
}

resource "oci_objectstorage_object_lifecycle_policy" "tfstate" {
  namespace = data.oci_objectstorage_namespace.this.namespace
  bucket    = oci_objectstorage_bucket.tfstate.name

  rules {
    name       = "delete-old-state-versions"
    is_enabled = true
    action     = "DELETE"
    # Only replaced versions; "objects" here would delete the live state.
    target      = "previous-object-versions"
    time_amount = var.state_version_retention_days
    time_unit   = "DAYS"
  }

  depends_on = [oci_identity_policy.state_lifecycle]
}

# Destroyed before everything else, so a destroy blocked here deletes nothing.
# OCI refuses to delete a non-empty bucket too, but only after the lifecycle policy is gone.
resource "terraform_data" "destroy_guard" {
  input = {
    namespace = oci_objectstorage_bucket.tfstate.namespace
    bucket    = oci_objectstorage_bucket.tfstate.name
  }

  provisioner "local-exec" {
    when = destroy
    environment = {
      NAMESPACE              = self.output.namespace
      BUCKET                 = self.output.bucket
      SUPPRESS_LABEL_WARNING = "True"
    }
    # Old versions count too. --all avoids the CLI's pagination warning.
    # jq needs -s because an empty bucket may print nothing.
    command = <<-EOT
      versions=$(oci --profile ADMIN os object list-object-versions -ns "$NAMESPACE" -bn "$BUCKET" --all) || { echo "$versions" >&2; exit 1; }
      if ! printf '%s' "$versions" | jq -es 'all(.[]; (.data // []) == [])' >/dev/null; then
        echo "Destroy blocked: $BUCKET still holds objects or old versions. See platform/README.md." >&2
        exit 1
      fi
    EOT
  }

  depends_on = [oci_objectstorage_object_lifecycle_policy.tfstate]
}

# --- Terraform user ---
# platform setup-user adds its API key, so no private key reaches the state.

resource "oci_identity_user" "terraform" {
  compartment_id = var.tenancy_id
  name           = "terraform-user"
  description    = "Runs the workload stack"
  email          = var.terraform_user_email
}

resource "oci_identity_group" "terraform" {
  compartment_id = var.tenancy_id
  name           = "terraform-runner"
  description    = "Runs the workload stack"
}

resource "oci_identity_user_group_membership" "terraform" {
  user_id  = oci_identity_user.terraform.id
  group_id = oci_identity_group.terraform.id
}

resource "oci_identity_policy" "terraform" {
  compartment_id = var.tenancy_id
  name           = "policy-home-workload"
  description    = "Limits the terraform-runner group to cmp-home-workload and its own state folder"
  statements = [
    "Allow group ${oci_identity_group.terraform.name} to manage all-resources in compartment ${oci_identity_compartment.workload.name}",
    "Allow group ${oci_identity_group.terraform.name} to read buckets in compartment ${oci_identity_compartment.platform.name}",
    # platform-state/ in the same bucket holds this stack's state backup, which only admins may touch.
    "Allow group ${oci_identity_group.terraform.name} to manage objects in compartment ${oci_identity_compartment.platform.name} where all {target.bucket.name = '${local.tfstate_bucket}', target.object.name = 'workload-state/*'}",
    # terraform init lists the bucket root to look for workspaces. This shows object names, not contents.
    "Allow group ${oci_identity_group.terraform.name} to inspect objects in compartment ${oci_identity_compartment.platform.name} where all {target.bucket.name = '${local.tfstate_bucket}', request.operation = 'ListObjects'}",
    # preflight.sh reads the home region from the tenancy's region subscriptions.
    "Allow group ${oci_identity_group.terraform.name} to inspect tenancies in tenancy",
  ]
}

# --- Budget ---
# Alerts only; OCI does not stop spending.

resource "oci_budget_budget" "monthly" {
  compartment_id = var.tenancy_id
  display_name   = "budget-home-monthly"
  amount         = 1
  reset_period   = "MONTHLY"
  target_type    = "COMPARTMENT"
  targets        = [var.tenancy_id]
}

resource "oci_budget_alert_rule" "this" {
  for_each = { ACTUAL = 1, FORECAST = 100 }

  budget_id      = oci_budget_budget.monthly.id
  display_name   = "alert-home-${lower(each.key)}"
  type           = each.key
  threshold      = each.value
  threshold_type = "PERCENTAGE"
  recipients     = var.alert_email
}
