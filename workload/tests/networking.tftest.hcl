# Tests of the workload stack: network, SSH access, VM sizes, and input validation.
# Offline: the OCI provider is mocked.

mock_provider "oci" {}

override_data {
  target = data.oci_identity_availability_domains.ads
  values = {
    availability_domains = [{ name = "AD-1" }]
  }
}

override_data {
  target = data.oci_core_images.ubuntu
  values = {
    images = [{ id = "ocid1.image.oc1.example" }]
  }
}

variables {
  compartment_id     = "ocid1.tenancy.oc1..example"
  region             = "us-chicago-1"
  ssh_public_key     = "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAITest hermes-test"
  bootstrap_ssh_cidr = null

  # terraform test also loads terraform.tfvars, so reset what may be set there to really test the defaults.
  arm_instances           = {}
  amd_instances           = {}
  public_instances        = ["vm-a1-flex-01"]
  network_cidr            = {}
  boot_volume_size_in_gbs = 50
}

run "closed_bootstrap_access" {
  command = plan

  assert {
    condition     = length([for rule in oci_core_default_security_list.this[0].ingress_security_rules : rule if rule.protocol == "6"]) == 0
    error_message = "Null bootstrap_ssh_cidr must create no TCP ingress rule."
  }

  assert {
    condition     = length([for rule in oci_core_default_security_list.this[0].ingress_security_rules : rule if rule.protocol == "17"]) == 0
    error_message = "No UDP ingress rule must exist."
  }

  assert {
    condition     = length([for rule in oci_core_default_security_list.this[0].ingress_security_rules : rule if rule.protocol == "1"]) == 2
    error_message = "Both OCI default ICMP ingress rules must remain present."
  }

  assert {
    condition     = length(oci_core_default_security_list.this[0].egress_security_rules) == 1 && one(oci_core_default_security_list.this[0].egress_security_rules).destination == "0.0.0.0/0"
    error_message = "Unrestricted IPv4 egress must remain present."
  }

  assert {
    condition     = oci_core_instance.this["arm-1"].create_vnic_details[0].assign_public_ip
    error_message = "The reference deployment must retain its public IP."
  }

  assert {
    condition     = oci_core_instance.this["arm-1"].source_details[0].boot_volume_size_in_gbs == "50"
    error_message = "The default boot volume must meet OCI's 50 GB minimum."
  }

  assert {
    condition     = output.bootstrap_ssh_access.enabled == false && output.bootstrap_ssh_access.cidr == null
    error_message = "The bootstrap access output must report closed access without exposing sensitive data."
  }
}

run "open_bootstrap_access" {
  command = plan

  variables {
    bootstrap_ssh_cidr = "198.51.100.42/32"
  }

  assert {
    condition     = length([for rule in oci_core_default_security_list.this[0].ingress_security_rules : rule if rule.protocol == "6" && rule.source == "198.51.100.42/32"]) == 1
    error_message = "A valid bootstrap CIDR must create exactly one scoped TCP ingress rule."
  }

  assert {
    condition     = one(one([for rule in oci_core_default_security_list.this[0].ingress_security_rules : rule if rule.protocol == "6"]).tcp_options).min == 22 && one(one([for rule in oci_core_default_security_list.this[0].ingress_security_rules : rule if rule.protocol == "6"]).tcp_options).max == 22
    error_message = "The temporary TCP rule must allow only destination port 22."
  }

  assert {
    condition     = output.bootstrap_ssh_access.enabled == true && output.bootstrap_ssh_access.cidr == "198.51.100.42/32"
    error_message = "The bootstrap access output must report the active scoped CIDR."
  }
}

run "accepts_subnet_cidr" {
  command = plan

  variables {
    bootstrap_ssh_cidr = "198.51.100.0/24"
  }

  assert {
    condition     = length([for rule in oci_core_default_security_list.this[0].ingress_security_rules : rule if rule.protocol == "6" && rule.source == "198.51.100.0/24"]) == 1
    error_message = "A valid IPv4 subnet CIDR must create exactly one TCP ingress rule."
  }

  assert {
    condition     = one(one([for rule in oci_core_default_security_list.this[0].ingress_security_rules : rule if rule.protocol == "6"]).tcp_options).min == 22 && one(one([for rule in oci_core_default_security_list.this[0].ingress_security_rules : rule if rule.protocol == "6"]).tcp_options).max == 22
    error_message = "The SSH rule must allow only destination port 22."
  }

  assert {
    condition     = output.bootstrap_ssh_access.enabled == true && output.bootstrap_ssh_access.cidr == "198.51.100.0/24"
    error_message = "The bootstrap access output must report the active subnet CIDR."
  }
}

run "rejects_open_cidr" {
  command = plan

  variables {
    bootstrap_ssh_cidr = "0.0.0.0/0"
  }

  expect_failures = [var.bootstrap_ssh_cidr]
}

run "rejects_ipv6" {
  command = plan

  variables {
    bootstrap_ssh_cidr = "2001:db8::1/128"
  }

  expect_failures = [var.bootstrap_ssh_cidr]
}

run "rejects_invalid_ipv4" {
  command = plan

  variables {
    bootstrap_ssh_cidr = "999.51.100.42/32"
  }

  expect_failures = [var.bootstrap_ssh_cidr]
}

run "rejects_whitespace" {
  command = plan

  variables {
    bootstrap_ssh_cidr = " 198.51.100.42/32"
  }

  expect_failures = [var.bootstrap_ssh_cidr]
}

run "rejects_boot_volume_below_oci_minimum" {
  command = plan

  variables {
    boot_volume_size_in_gbs = 49
  }

  expect_failures = [var.boot_volume_size_in_gbs]
}

run "rejects_sizes_above_always_free" {
  command = plan

  variables {
    arm_instances           = { ocpus = 3 }
    boot_volume_size_in_gbs = 201
  }

  expect_failures = [var.arm_instances]
}

run "network_names" {
  command = plan

  variables {
    public_instances = []
  }

  assert {
    condition = [
      oci_core_vcn.this[0].display_name,
      oci_core_internet_gateway.this[0].display_name,
      oci_core_nat_gateway.this[0].display_name,
      oci_core_default_security_list.this[0].display_name,
      oci_core_default_route_table.public[0].display_name,
      oci_core_route_table.private[0].display_name,
      oci_core_subnet.public[0].display_name,
      oci_core_subnet.private[0].display_name,
      ] == [
      "vcn-home-workload",
      "igw-home-workload",
      "nat-home-workload",
      "sl-home-workload",
      "rt-home-public",
      "rt-home-private",
      "sn-home-public",
      "sn-home-private",
    ]
    error_message = "Network resources must keep their fixed names."
  }

  assert {
    condition     = [oci_core_vcn.this[0].dns_label, oci_core_subnet.public[0].dns_label, oci_core_subnet.private[0].dns_label] == ["homeworkload", "public", "private"]
    error_message = "Changing a DNS label recreates the network and the VMs."
  }
}

run "default_is_one_full_size_arm_vm" {
  command = plan

  assert {
    condition     = keys(oci_core_instance.this) == ["arm-1"]
    error_message = "The default must be a single ARM VM."
  }

  assert {
    condition     = oci_core_instance.this["arm-1"].shape_config[0].ocpus == 2 && oci_core_instance.this["arm-1"].shape_config[0].memory_in_gbs == 12
    error_message = "The default ARM VM must have 2 OCPUs and 12 GB of memory."
  }
}

run "all_always_free_vms" {
  command = plan

  variables {
    arm_instances = { count = 2, ocpus = 1, memory_in_gbs = 6 }
    amd_instances = { count = 2 }
  }

  assert {
    condition = { for key, vm in oci_core_instance.this : key => "${vm.display_name} ${vm.shape}" } == {
      "arm-1" = "vm-a1-flex-01 VM.Standard.A1.Flex"
      "arm-2" = "vm-a1-flex-02 VM.Standard.A1.Flex"
      "amd-1" = "vm-e2-micro-01 VM.Standard.E2.1.Micro"
      "amd-2" = "vm-e2-micro-02 VM.Standard.E2.1.Micro"
    }
    error_message = "Each VM must have its own key, name, and shape."
  }

  assert {
    condition     = oci_core_instance.this["arm-2"].shape_config[0].memory_in_gbs == 6
    error_message = "Every ARM VM must use memory_in_gbs."
  }
}

run "allows_only_amd_vms" {
  command = plan

  variables {
    arm_instances    = { count = 0 }
    amd_instances    = { count = 1 }
    public_instances = ["vm-e2-micro-01"]
  }

  assert {
    condition     = keys(oci_core_instance.this) == ["amd-1"] && oci_core_instance.this["amd-1"].create_vnic_details[0].assign_public_ip
    error_message = "With no ARM VM, the AMD VM must still be created with its public IP."
  }

  assert {
    condition     = output.instance_id == null && output.instance_public_ip == null && output.instance_private_ip == null && output.image_id == null
    error_message = "The outputs of the first ARM VM must be null when there is none."
  }
}

run "allows_no_vms" {
  command = plan

  variables {
    arm_instances = { count = 0 }
  }

  assert {
    condition = sum([for r in [
      oci_core_instance.this, oci_core_vcn.this, oci_core_internet_gateway.this, oci_core_default_route_table.public, oci_core_default_security_list.this,
      oci_core_subnet.public, oci_core_nat_gateway.this, oci_core_route_table.private, oci_core_subnet.private,
    ] : length(r)]) == 0
    error_message = "With no VMs, nothing must be created, also with the default public_instances."
  }

  assert {
    condition     = output.vcn_id == null && output.public_subnet_id == null && output.instances == {}
    error_message = "With no VMs, the network outputs must be null."
  }
}

run "rejects_totals_above_always_free" {
  command = plan

  variables {
    arm_instances           = { count = 2, ocpus = 1, memory_in_gbs = 7 }
    boot_volume_size_in_gbs = 101
  }

  expect_failures = [var.arm_instances]
}

run "rejects_too_many_vms" {
  command = plan

  variables {
    arm_instances = { count = 3, ocpus = 0.5, memory_in_gbs = 4 }
    amd_instances = { count = 3 }
  }

  expect_failures = [var.arm_instances, var.amd_instances]
}

run "rejects_ocpus_total_above_always_free" {
  command = plan

  variables {
    arm_instances = { count = 2, ocpus = 2, memory_in_gbs = 6 }
  }

  expect_failures = [var.arm_instances]
}

run "rejects_memory_above_always_free" {
  command = plan

  variables {
    arm_instances = { memory_in_gbs = 13 }
  }

  expect_failures = [var.arm_instances]
}

run "rejects_boot_volume_total_above_always_free" {
  command = plan

  variables {
    amd_instances           = { count = 2 }
    boot_volume_size_in_gbs = 67
  }

  expect_failures = [var.boot_volume_size_in_gbs]
}

run "keeps_unset_sizes_at_their_defaults" {
  command = plan

  variables {
    arm_instances = { ocpus = 1 }
  }

  assert {
    condition     = oci_core_instance.this["arm-1"].shape_config[0].ocpus == 1 && oci_core_instance.this["arm-1"].shape_config[0].memory_in_gbs == 12
    error_message = "Leaving out a size must keep its default."
  }
}

run "no_private_network_without_private_vms" {
  command = plan

  assert {
    condition     = length(oci_core_nat_gateway.this) == 0 && length(oci_core_subnet.private) == 0
    error_message = "The private network must exist only when a VM needs it."
  }
}

run "only_listed_vms_are_public" {
  command = apply

  variables {
    amd_instances    = { count = 2 }
    public_instances = ["vm-a1-flex-01", "vm-e2-micro-02"]
  }

  assert {
    condition = { for key, vm in oci_core_instance.this : key => vm.create_vnic_details[0].assign_public_ip } == {
      "arm-1" = "true"
      "amd-1" = "false"
      "amd-2" = "true"
    }
    error_message = "Only the VMs in public_instances may get a public IP."
  }

  assert {
    condition = (
      oci_core_instance.this["arm-1"].create_vnic_details[0].subnet_id == oci_core_subnet.public[0].id &&
      oci_core_instance.this["amd-1"].create_vnic_details[0].subnet_id == oci_core_subnet.private[0].id &&
      oci_core_instance.this["amd-2"].create_vnic_details[0].subnet_id == oci_core_subnet.public[0].id
    )
    error_message = "Private VMs must be in the private subnet, public ones in the public subnet."
  }

  assert {
    condition     = one(oci_core_route_table.private[0].route_rules).network_entity_id == oci_core_nat_gateway.this[0].id && oci_core_subnet.private[0].prohibit_public_ip_on_vnic
    error_message = "The private subnet must use the NAT gateway and forbid public IPs."
  }
}

run "rejects_unknown_public_vm" {
  command = plan

  variables {
    public_instances = ["vm-a1-flex-1"]
  }

  expect_failures = [var.public_instances]
}

run "default_cidrs" {
  command = plan

  variables {
    public_instances = []
  }

  assert {
    condition     = [oci_core_vcn.this[0].cidr_block, oci_core_subnet.public[0].cidr_block, oci_core_subnet.private[0].cidr_block] == ["10.0.0.0/16", "10.0.1.0/24", "10.0.2.0/24"]
    error_message = "The VCN and both subnets must use the default CIDR blocks."
  }
}

run "custom_cidrs" {
  command = plan

  variables {
    public_instances = []
    network_cidr = {
      vcn            = "172.16.0.0/16"
      public_subnet  = "172.16.10.0/24"
      private_subnet = "172.16.20.0/24"
    }
  }

  assert {
    condition     = [oci_core_vcn.this[0].cidr_block, oci_core_subnet.public[0].cidr_block, oci_core_subnet.private[0].cidr_block] == ["172.16.0.0/16", "172.16.10.0/24", "172.16.20.0/24"]
    error_message = "The VCN and both subnets must use the configured CIDR blocks."
  }
}

run "rejects_invalid_cidr" {
  command = plan

  variables {
    network_cidr = { vcn = "10.0.0.0" }
  }

  expect_failures = [var.network_cidr]
}

run "rejects_ipv6_cidr" {
  command = plan

  variables {
    network_cidr = { public_subnet = "2001:db8::/64" }
  }

  expect_failures = [var.network_cidr]
}

# The next two runs belong together: create the VM, then change what would otherwise recreate it and wipe its disk.
run "create_vm" {
  command = apply
}

run "new_ssh_key_or_image_keeps_the_vm" {
  command = plan

  variables {
    ssh_public_key = "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIOther other-key"
  }

  override_data {
    target = data.oci_core_images.ubuntu
    values = {
      images = [{ id = "ocid1.image.oc1.newer" }]
    }
  }

  assert {
    condition     = output.image_id == "ocid1.image.oc1.newer"
    error_message = "This test must really offer a newer image."
  }

  assert {
    condition     = oci_core_instance.this["arm-1"].metadata["ssh_authorized_keys"] == "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAITest hermes-test"
    error_message = "A new SSH key must not recreate an existing VM."
  }

  assert {
    condition     = oci_core_instance.this["arm-1"].source_details[0].source_id == "ocid1.image.oc1.example"
    error_message = "A newer Ubuntu image must not recreate an existing VM."
  }
}

run "internal_ssh_needs_no_private_network" {
  command = plan

  variables {
    bootstrap_ssh_cidr = "10.0.1.0/24"
  }

  assert {
    condition     = length(oci_core_subnet.private) == 0 && length(oci_core_nat_gateway.this) == 0
    error_message = "Only public_instances decides whether the private network exists."
  }
}
