# Image with Terraform, the OCI CLI, and the tools the scripts need.

ARG TERRAFORM_VERSION=1.17.3
FROM hashicorp/terraform:${TERRAFORM_VERSION} AS terraform

FROM python:3.12-slim

RUN apt-get update && apt-get install -y --no-install-recommends \
      bash \
      ca-certificates \
      curl \
      jq \
      openssh-client \
      openssl \
    && rm -rf /var/lib/apt/lists/*

COPY --from=terraform /bin/terraform /usr/local/bin/terraform

RUN pip install --no-cache-dir oci-cli==3.99.1

ENV HOME=/root \
    TF_PLUGIN_CACHE_DIR=/root/.terraform.d/plugin-cache \
    OCI_CLI_CONFIG_FILE=/root/.oci/config \
    OCI_CLI_SUPPRESS_FILE_PERMISSIONS_WARNING=True

RUN mkdir -p /root/.terraform.d/plugin-cache /root/.oci /root/.ssh /workspace

WORKDIR /workspace
