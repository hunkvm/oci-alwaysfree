# Input variables of the platform stack.
# All are required except state_version_retention_days.

# --- General ---

variable "tenancy_id" {
  description = "OCID of the tenancy (root compartment)"
  type        = string

  validation {
    condition     = startswith(var.tenancy_id, "ocid1.tenancy.")
    error_message = "tenancy_id must be a tenancy OCID, not a compartment OCID."
  }
}

variable "region" {
  description = "Home region of the tenancy; IAM changes and free storage only work there"
  type        = string
}

# --- Emails ---

variable "alert_email" {
  description = "Address that receives budget alerts"
  type        = string
}

variable "terraform_user_email" {
  description = "Email of terraform-user. Must differ from every other user in the tenancy (e.g. a +terraform alias)."
  type        = string
}

# --- State bucket ---

variable "state_version_retention_days" {
  description = "Days to keep a state version after a newer one replaces it. The current state is never deleted."
  type        = number
  default     = 15

  validation {
    condition     = var.state_version_retention_days >= 1 && floor(var.state_version_retention_days) == var.state_version_retention_days
    error_message = "state_version_retention_days must be a whole number of at least 1."
  }
}
