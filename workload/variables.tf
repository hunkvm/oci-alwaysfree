# Input variables of the workload stack.
# Only compartment_id and region are required.

# --- General ---

variable "compartment_id" {
  description = "OCID of the compartment: cmp-home-workload with the platform stack, otherwise usually the tenancy"
  type        = string
}

variable "region" {
  description = "Home region of the tenancy; free VMs and storage only exist there"
  type        = string
}

# --- VMs ---

variable "arm_instances" {
  description = "VM.Standard.A1.Flex VMs. ocpus and memory_in_gbs are per VM. Lowering count deletes the last VM and its disk."
  type = object({
    count         = optional(number, 1)
    ocpus         = optional(number, 2)
    memory_in_gbs = optional(number, 12)
  })
  default  = {}
  nullable = false

  validation {
    condition     = contains([0, 1, 2], var.arm_instances.count)
    error_message = "arm_instances.count must be 0, 1, or 2 (Always Free limit)."
  }

  validation {
    condition     = var.arm_instances.ocpus >= 1 && var.arm_instances.ocpus * var.arm_instances.count <= 2
    error_message = "arm_instances.ocpus must be at least 1, and ocpus x count at most 2 (Always Free limit)."
  }

  validation {
    condition     = var.arm_instances.memory_in_gbs >= 1 && var.arm_instances.memory_in_gbs * var.arm_instances.count <= 12
    error_message = "arm_instances.memory_in_gbs must be at least 1, and memory_in_gbs x count at most 12 (Always Free limit)."
  }
}

variable "amd_instances" {
  description = "VM.Standard.E2.1.Micro VMs (fixed 1/8 OCPU, 1 GB RAM). Lowering count deletes the last VM and its disk."
  type = object({
    count = optional(number, 0)
  })
  default  = {}
  nullable = false

  validation {
    condition     = contains([0, 1, 2], var.amd_instances.count)
    error_message = "amd_instances.count must be 0, 1, or 2 (Always Free limit)."
  }
}

variable "boot_volume_size_in_gbs" {
  description = "Boot volume size in GB per VM (Always Free max: 200 in total)"
  type        = number
  default     = 50

  validation {
    condition     = var.boot_volume_size_in_gbs >= 50 && var.boot_volume_size_in_gbs * (var.arm_instances.count + var.amd_instances.count) <= 200
    error_message = "boot_volume_size_in_gbs must be at least 50, and at most 200 in total across all VMs (Always Free limit)."
  }
}

variable "availability_domain_index" {
  description = "Index into the list of availability domains (0-based). Change if your preferred AD is full."
  type        = number
  default     = 0
}

variable "public_instances" {
  description = "Names of the VMs that get a public IP. Every other VM goes to the private subnet and reaches the Internet through a NAT gateway. Adding or removing an existing VM recreates it and wipes its disk."
  type        = set(string)
  default     = ["vm-a1-flex-01"]
  nullable    = false

  validation {
    # The default name is always allowed, so that arm_instances.count = 0 works without changing this list.
    condition     = length(setsubtract(var.public_instances, concat(["vm-a1-flex-01"], values(local.instances)[*].name))) == 0
    error_message = "public_instances may only list VMs that exist: ${join(", ", values(local.instances)[*].name)}."
  }
}

# --- Network ---

variable "network_cidr" {
  description = "IPv4 CIDR blocks. Both subnets must be inside the VCN and must not overlap. Changing the VCN recreates the network and every VM; do not change a subnet while it has VMs."
  type = object({
    vcn            = optional(string, "10.0.0.0/16")
    public_subnet  = optional(string, "10.0.1.0/24")
    private_subnet = optional(string, "10.0.2.0/24")
  })
  default  = {}
  nullable = false

  validation {
    condition     = alltrue([for cidr in values(var.network_cidr) : can(cidrnetmask(cidr))])
    error_message = "Every network_cidr value must be a valid IPv4 CIDR block."
  }
}

# --- SSH ---

variable "ssh_public_key" {
  description = "SSH public key string. If null, reads from ssh_public_key_path instead."
  type        = string
  default     = null
}

variable "ssh_public_key_path" {
  description = "Path to SSH public key file (used when ssh_public_key is null)"
  type        = string
  default     = "~/.ssh/id_ecdsa.pub"
}

variable "bootstrap_ssh_cidr" {
  description = "IPv4 CIDR block allowed to reach SSH (e.g. subnet CIDR); null closes SSH ingress"
  type        = string
  default     = null
  nullable    = true

  validation {
    condition     = var.bootstrap_ssh_cidr == null ? true : (!strcontains(var.bootstrap_ssh_cidr, ":") && try(cidrhost(var.bootstrap_ssh_cidr, 0) != null && cidrnetmask(var.bootstrap_ssh_cidr) != "0.0.0.0", false))
    error_message = "bootstrap_ssh_cidr must be null or a valid IPv4 CIDR block narrower than /0 (0.0.0.0/0 is not allowed)."
  }
}
