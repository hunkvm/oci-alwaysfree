# Outputs of the workload stack: names, IPs, and OCIDs.
# The instance_* outputs describe only the first ARM VM and are null without one; use instances for all VMs.

output "instances" {
  description = "Name, shape, and IPs of every VM"
  value = { for key, vm in oci_core_instance.this : key => {
    name       = vm.display_name
    shape      = vm.shape
    public_ip  = vm.public_ip
    private_ip = vm.private_ip
  } }
}

output "instance_id" {
  description = "OCID of the first ARM VM"
  value       = try(oci_core_instance.this["arm-1"].id, null)
}

output "instance_public_ip" {
  description = "Public IP of the first ARM VM (empty if it is not in public_instances)"
  value       = try(oci_core_instance.this["arm-1"].public_ip, null)
}

output "instance_private_ip" {
  description = "Private IP of the first ARM VM within the VCN"
  value       = try(oci_core_instance.this["arm-1"].private_ip, null)
}

output "image_id" {
  description = "OCID of the auto-selected Ubuntu image for ARM (null without an ARM VM)"
  value       = try(data.oci_core_images.ubuntu["VM.Standard.A1.Flex"].images[0].id, null)
}

output "vcn_id" {
  description = "OCID of the VCN (null without VMs)"
  value       = one(oci_core_vcn.this[*].id)
}

output "public_subnet_id" {
  description = "OCID of the public subnet (null without VMs)"
  value       = one(oci_core_subnet.public[*].id)
}

output "bootstrap_ssh_access" {
  description = "Whether SSH is open, and for which IPv4 range"
  sensitive   = false
  value = {
    enabled = var.bootstrap_ssh_cidr != null
    cidr    = var.bootstrap_ssh_cidr
  }
}
