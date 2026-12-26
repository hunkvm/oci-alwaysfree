# Workload stack: Always Free ARM and AMD VMs, with their public and private network.
# Runs with the DEFAULT profile. Finds the availability domain and the newest Ubuntu image by itself.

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
  config_file_profile = "DEFAULT"
}

# --- Data sources ---

data "oci_identity_availability_domains" "ads" {
  compartment_id = var.compartment_id
}

data "oci_core_images" "ubuntu" {
  for_each = toset(values(local.instances)[*].shape)

  compartment_id           = var.compartment_id
  operating_system         = "Canonical Ubuntu"
  operating_system_version = "24.04"
  shape                    = each.key
  sort_by                  = "TIMECREATED"
  sort_order               = "DESC"
}

# --- Locals ---

locals {
  availability_domain = data.oci_identity_availability_domains.ads.availability_domains[var.availability_domain_index].name
  ssh_public_key      = var.ssh_public_key != null ? var.ssh_public_key : file(pathexpand(var.ssh_public_key_path))

  # Fixed keys, so changing one count never touches the VMs of the other shape.
  instances = merge(
    { for n in range(1, var.arm_instances.count + 1) : "arm-${n}" => {
      shape = "VM.Standard.A1.Flex"
      name  = format("vm-a1-flex-%02d", n)
    } },
    { for n in range(1, var.amd_instances.count + 1) : "amd-${n}" => {
      shape = "VM.Standard.E2.1.Micro"
      name  = format("vm-e2-micro-%02d", n)
    } },
  )

  has_instances         = length(local.instances) > 0
  has_private_instances = length(setsubtract(values(local.instances)[*].name, var.public_instances)) > 0
}

# --- Network ---
# Exists only while there is a VM, so without VMs an apply creates nothing.

resource "oci_core_vcn" "this" {
  count = local.has_instances ? 1 : 0

  compartment_id = var.compartment_id
  cidr_block     = var.network_cidr.vcn
  display_name   = "vcn-home-workload"
  # Letters and digits only. Changing a DNS label recreates the network and every VM.
  dns_label = "homeworkload"
}

resource "oci_core_internet_gateway" "this" {
  count = local.has_instances ? 1 : 0

  compartment_id = var.compartment_id
  vcn_id         = oci_core_vcn.this[0].id
  display_name   = "igw-home-workload"
  enabled        = true
}

resource "oci_core_default_route_table" "public" {
  count = local.has_instances ? 1 : 0

  manage_default_resource_id = oci_core_vcn.this[0].default_route_table_id
  display_name               = "rt-home-public"

  route_rules {
    destination       = "0.0.0.0/0"
    destination_type  = "CIDR_BLOCK"
    network_entity_id = oci_core_internet_gateway.this[0].id
  }
}

resource "oci_core_default_security_list" "this" {
  count = local.has_instances ? 1 : 0

  manage_default_resource_id = oci_core_vcn.this[0].default_security_list_id
  display_name               = "sl-home-workload"

  egress_security_rules {
    destination      = "0.0.0.0/0"
    destination_type = "CIDR_BLOCK"
    protocol         = "all"
    stateless        = false
    description      = "Allow outbound IPv4 traffic"
  }

  ingress_security_rules {
    source      = "0.0.0.0/0"
    source_type = "CIDR_BLOCK"
    protocol    = "1"
    stateless   = false
    description = "Path MTU discovery"

    icmp_options {
      type = 3
      code = 4
    }
  }

  ingress_security_rules {
    source      = oci_core_vcn.this[0].cidr_block
    source_type = "CIDR_BLOCK"
    protocol    = "1"
    stateless   = false
    description = "ICMP destination unreachable within the VCN"

    icmp_options {
      type = 3
    }
  }

  dynamic "ingress_security_rules" {
    for_each = var.bootstrap_ssh_cidr == null ? [] : [var.bootstrap_ssh_cidr]

    content {
      source      = ingress_security_rules.value
      source_type = "CIDR_BLOCK"
      protocol    = "6"
      stateless   = false
      description = "Temporary bootstrap SSH access"

      tcp_options {
        min = 22
        max = 22
      }
    }
  }
}

resource "oci_core_subnet" "public" {
  count = local.has_instances ? 1 : 0

  compartment_id = var.compartment_id
  vcn_id         = oci_core_vcn.this[0].id
  cidr_block     = var.network_cidr.public_subnet
  display_name   = "sn-home-public"
  dns_label      = "public"
  route_table_id = oci_core_vcn.this[0].default_route_table_id
}

# --- Private network ---
# Exists only while a VM has no public IP.

resource "oci_core_nat_gateway" "this" {
  count = local.has_private_instances ? 1 : 0

  compartment_id = var.compartment_id
  vcn_id         = oci_core_vcn.this[0].id
  display_name   = "nat-home-workload"
}

resource "oci_core_route_table" "private" {
  count = local.has_private_instances ? 1 : 0

  compartment_id = var.compartment_id
  vcn_id         = oci_core_vcn.this[0].id
  display_name   = "rt-home-private"

  route_rules {
    destination       = "0.0.0.0/0"
    destination_type  = "CIDR_BLOCK"
    network_entity_id = oci_core_nat_gateway.this[0].id
  }
}

# Uses the VCN's default security list, like the public subnet.
resource "oci_core_subnet" "private" {
  count = local.has_private_instances ? 1 : 0

  compartment_id             = var.compartment_id
  vcn_id                     = oci_core_vcn.this[0].id
  cidr_block                 = var.network_cidr.private_subnet
  display_name               = "sn-home-private"
  dns_label                  = "private"
  route_table_id             = oci_core_route_table.private[0].id
  prohibit_public_ip_on_vnic = true
}

# --- VMs ---

resource "oci_core_instance" "this" {
  for_each = local.instances

  compartment_id      = var.compartment_id
  availability_domain = local.availability_domain
  display_name        = each.value.name
  shape               = each.value.shape

  # Only the ARM shape has a configurable size.
  dynamic "shape_config" {
    for_each = each.value.shape == "VM.Standard.A1.Flex" ? [1] : []
    content {
      ocpus         = var.arm_instances.ocpus
      memory_in_gbs = var.arm_instances.memory_in_gbs
    }
  }

  source_details {
    source_type             = "image"
    source_id               = data.oci_core_images.ubuntu[each.value.shape].images[0].id
    boot_volume_size_in_gbs = var.boot_volume_size_in_gbs
    boot_volume_vpus_per_gb = 10
  }

  create_vnic_details {
    subnet_id                 = contains(var.public_instances, each.value.name) ? oci_core_subnet.public[0].id : oci_core_subnet.private[0].id
    assign_public_ip          = contains(var.public_instances, each.value.name)
    assign_private_dns_record = true
    assign_ipv6ip             = false
  }

  metadata = {
    ssh_authorized_keys = local.ssh_public_key
  }

  availability_config {
    recovery_action = "RESTORE_INSTANCE"
  }

  is_pv_encryption_in_transit_enabled = true

  instance_options {
    are_legacy_imds_endpoints_disabled = true
  }

  agent_config {
    is_management_disabled = false
    is_monitoring_disabled = false

    plugins_config {
      name          = "Compute Instance Monitoring"
      desired_state = "ENABLED"
    }
    plugins_config {
      name          = "Custom Logs Monitoring"
      desired_state = "ENABLED"
    }
    plugins_config {
      name          = "Cloud Guard Workload Protection"
      desired_state = "DISABLED"
    }
    plugins_config {
      name          = "Vulnerability Scanning"
      desired_state = "DISABLED"
    }
    plugins_config {
      name          = "Management Agent"
      desired_state = "DISABLED"
    }
    plugins_config {
      name          = "Bastion"
      desired_state = "DISABLED"
    }
    plugins_config {
      name          = "Block Volume Management"
      desired_state = "DISABLED"
    }
    plugins_config {
      name          = "Compute RDMA GPU Monitoring"
      desired_state = "DISABLED"
    }
    plugins_config {
      name          = "Compute HPC RDMA Auto-Configuration"
      desired_state = "DISABLED"
    }
    plugins_config {
      name          = "Compute HPC RDMA Authentication"
      desired_state = "DISABLED"
    }
  }

  lifecycle {
    # A newer Ubuntu image or another SSH key would otherwise recreate the VM and wipe its disk.
    # OCI only reads the SSH key when it creates the VM.
    ignore_changes = [source_details[0].source_id, metadata["ssh_authorized_keys"]]
  }
}
