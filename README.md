# OCI Always Free

Creates Always Free VMs on Oracle Cloud (OCI) with Terraform and keeps retrying until OCI has capacity. **Terraform** and the **OCI CLI** run in **one Docker image**, so Docker is all you need to install.

The project has two Terraform stacks:

| Stack | Creates | Profile in `.oci/config` | Guide |
|---|---|---|---|
| `platform` | Compartments, quota, `terraform-user`, state bucket, budget alerts | `[ADMIN]` | [platform/README.md](platform/README.md) |
| `workload` | ARM and AMD VMs and their network | `[DEFAULT]` | [workload/README.md](workload/README.md) |

The platform stack is recommended but optional. It caps what can be created at the Always Free limits, and lets the workload stack run without admin rights and keep its state in OCI.

## Quick start

Run every command from the repo root. On Linux, replace `.\tf.ps1` with `./tf.sh`. `.\tf.ps1 help` lists all commands.

1. Build the image and create the SSH key of the VMs:

   ```powershell
   .\tf.ps1 build
   .\tf.ps1 keygen ssh
   ```

2. Follow the numbered steps at the start of [platform/README.md](platform/README.md). The last one prepares the `[DEFAULT]` profile and `compartment_id` for the workload stack.
3. Optional: set up [Telegram](#telegram-optional).
4. Follow the numbered steps at the start of [workload/README.md](workload/README.md) to create the VMs.

To use only the workload stack, skip step 2; its guide explains what to do instead.

## Keys

Each key is separate, and an existing key is never overwritten:

| Command | Creates | Used for |
|---|---|---|
| `keygen ssh` | `.ssh/id_ecdsa`, `.ssh/id_ecdsa.pub` | SSH into the VMs |
| `keygen admin` | `.oci/admin_key.pem`, `.oci/admin_key_public.pem` | `[ADMIN]` profile, for the platform stack |
| `keygen default` | `.oci/default_key.pem`, `.oci/default_key_public.pem` | `[DEFAULT]` profile, for the workload stack |

The last two also print the `fingerprint` and `key_file` to set in `.oci/config`. With the platform stack, `platform setup-user` uploads the `default` key for you.

No command writes to `.env`, `.oci/config`, or `terraform.tfvars`. Copy each one from its example file and fill it in yourself; the commands print the values you need.

## Clean up local files

To start over, delete the keys, the local state files of both stacks, the settings, and the Terraform cache. Preview first with `--dry-run`; the real command lists what it deletes and asks for confirmation:

```powershell
.\tf.ps1 cleanup all --dry-run
.\tf.ps1 cleanup all
```

Or delete only one kind:

| Command | Deletes |
|---|---|
| `cleanup keys` | The SSH key and both API keys |
| `cleanup state` | The local state files of both stacks and their backups |
| `cleanup config` | `.env`, `.oci/config` and its backups, and `terraform.tfvars` and `*.auto.tfvars` of both stacks |
| `cleanup cache` | `.terraform/` of both stacks, the downloaded providers in the Docker volume `tf-plugin-cache`, and the `.succeeded` file of the watcher; run `init` again afterwards |

- **This is permanent.** Without `.ssh/id_ecdsa` you can no longer SSH into VMs created with it. Git does not keep the settings either; copy the values you still need first.
- **Destroy both stacks first.** Without the keys and settings, no command can reach OCI until you set them up again.
- It refuses while the watcher is running, because the watcher needs all of these: run `watcher stop` first.
- It refuses to delete a state that still lists resources: run `destroy` on that stack first. It cannot check a state in the bucket.
- It changes nothing in OCI. It prints the fingerprints of the deleted API keys, so that you can remove them in the Console. For the states in the bucket, see [Delete a folder with all its versions](platform/README.md#delete-a-folder-with-all-its-versions).
- The example files stay. Copy and fill them in again; `keygen admin` and `platform setup-user` print the new values.
- If you keep the settings but destroyed the platform stack, `compartment_id` will change in `workload/terraform.tfvars`: see [`compartment_id` is still the OCID from last time](platform/README.md#compartment_id-is-still-the-ocid-from-last-time).

## Telegram (optional)

Without Telegram everything still runs, only without messages.

1. Create a bot with `@BotFather` to get `TELEGRAM_BOT_TOKEN`, then get `TELEGRAM_CHAT_ID` (e.g. message the bot, then open `https://api.telegram.org/bot<TOKEN>/getUpdates`).
2. Copy `.env.example` to `.env` (gitignored) and fill it in:

   ```env
   TELEGRAM_BOT_TOKEN=123456:ABC...
   TELEGRAM_CHAT_ID=987654321
   RETRY_INTERVAL_SECONDS=300
   ```

3. Send a test message:

   ```powershell
   .\tf.ps1 telegram test
   ```

The [watcher](workload/README.md#watcher) then reports its result. `workload apply`, `workload destroy`, `platform apply`, and `platform destroy` send the resources they created, updated, or deleted, even when they fail partway. For an update, the message shows only the changed values, e.g. `ingress_security_rules.source: 10.0.0.0/24 → 10.0.0.0/25`; secrets are not shown. They send nothing if nothing changed or if `.env` has no Telegram settings.

Times in the messages and logs are in UTC.

## Directory structure

```text
oci-alwaysfree/
├── Dockerfile               # Image with Terraform + OCI CLI + OpenSSH + OpenSSL
├── compose.yml              # Mounts ., ./.oci, ./.ssh and the provider plugin cache
├── tf.ps1                   # PowerShell wrapper that runs every command through Docker
├── tf.sh                    # Linux counterpart of tf.ps1
├── scripts/
│   ├── run-command.sh       # Runs the commands of both wrappers inside the container
│   ├── help-text.txt        # The list of commands that both wrappers show
│   ├── fix-owner.sh         # Gives files created by the container back to the owner of the project
│   ├── keygen.sh            # Creates the SSH keypair, or the API keypair of one profile in .oci/config
│   ├── notify-telegram.sh   # Sends notifications through the Telegram Bot API
│   ├── notify-changes.sh    # Tells Telegram which resources an apply or destroy changed
│   ├── terraform-notify.sh  # Runs `apply` or `destroy` for the wrappers, then notify-changes.sh
│   ├── backup-platform.sh   # Uploads the platform state to the bucket
│   ├── restore-platform.sh  # Downloads the platform state from the bucket
│   ├── lock-state.sh        # Keeps two platform backups or restores from running at the same time
│   ├── list-versions.sh     # Shows the newest versions of each state in the bucket
│   ├── purge-states.sh      # Permanently deletes states and their versions from the bucket
│   ├── cleanup.sh           # Deletes the local keys, state files, settings, and Terraform cache
│   ├── setup-user.sh        # Uploads and tests the API key of terraform-user, then prints what to set
│   ├── preflight.sh         # Read-only checks for either stack: configuration, keys, OCI authentication
│   ├── run-watcher.sh       # Runs terraform apply until it succeeds and tells Telegram the result; never deletes a VM
│   └── test-watcher.sh      # Offline test of run-watcher.sh and the change notifications (run in `shell`: bash scripts/test-watcher.sh)
├── .env.example             # Example settings of the Telegram bot and the watcher
├── workload/                # Workload stack (`workload` commands)
│   ├── README.md            # Setup, watcher, VMs, SSH, state
│   ├── main.tf              # VMs and network
│   ├── backend.tf           # Keeps the state in the platform stack's bucket
│   ├── variables.tf         # Input variables (only compartment_id and region are required)
│   ├── outputs.tf           # IPs and OCIDs of the VMs and the network
│   ├── terraform.tfvars.example # Example variables
│   └── tests/networking.tftest.hcl # Offline tests
├── platform/                # Platform stack (`platform` commands), with the same kinds of files
│   └── README.md            # Setup, state backup and restore, terraform-user, quota
├── .oci/                    # Holds the *_key*.pem keys and config (gitignored)
└── .ssh/                    # Holds id_ecdsa and id_ecdsa.pub (gitignored)
```

## Security

- Do not commit or share `*_key.pem`, `id_ecdsa`, `.oci/config`, `.env`, `terraform.tfvars`, or `terraform.tfstate`.
- `.gitignore` already covers `.oci/` and `.ssh/` (except their example and `.gitkeep` files), `.env`, `terraform.tfvars`, `*.auto.tfvars`, the state files and their backups, `.terraform/`, and `.succeeded`.
