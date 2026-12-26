# Outputs of the platform stack, used to configure the workload stack.

output "workload_compartment_id" {
  description = "OCID of the cmp-home-workload compartment"
  value       = oci_identity_compartment.workload.id
}

output "terraform_user_id" {
  description = "OCID of terraform-user, for .oci/config"
  value       = oci_identity_user.terraform.id
}

output "tfstate_bucket" {
  description = "Name of the state bucket"
  value       = oci_objectstorage_bucket.tfstate.name
}

output "tfstate_namespace" {
  description = "Object Storage namespace of the state bucket"
  value       = data.oci_objectstorage_namespace.this.namespace
}
