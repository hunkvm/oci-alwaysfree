# Keeps the state of the workload stack in the platform stack's bucket.
# Holds no secrets, but is specific to this tenancy (see workload/README.md).

terraform {
  backend "oci" {
    bucket              = "bucket-home-tfstate"
    namespace           = "ax59cpn2xlu4"
    key                 = "workload-state/terraform.tfstate"
    region              = "ap-singapore-1"
    config_file_profile = "DEFAULT"
  }
}
