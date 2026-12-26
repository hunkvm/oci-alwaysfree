# Workload stack

Creates the Always Free VMs and their network: one ARM VM with 2 OCPU, 12 GB RAM, and a 50 GB boot volume by default, a VCN with a public subnet, and a private subnet with a NAT gateway if a VM needs it.

Run every command from the repo root. On Linux, replace `.\tf.ps1` with `./tf.sh`.

1. Build the image and create the SSH key, if you have not done so yet:

   ```powershell
   .\tf.ps1 build
   .\tf.ps1 keygen ssh
   ```

2. Set up the `[DEFAULT]` profile, which this stack uses, and `workload/terraform.tfvars`:

   - **With the platform stack (recommended):** finish the steps in [platform/README.md](../platform/README.md). `platform setup-user` prints the values to set in the profile and `compartment_id`.
   - **Without it:** follow [Set up without the platform stack](#set-up-without-the-platform-stack).

   In both cases check that `region` in `workload/terraform.tfvars` is your home region, the same as in `.oci/config`.

3. Choose the VMs and network ranges in `workload/terraform.tfvars`: see [VMs and network](#vms-and-network). Some of these choices cannot be changed later without wiping the disks.
4. Check everything:

   ```powershell
   .\tf.ps1 workload preflight
   .\tf.ps1 workload init
   .\tf.ps1 workload plan
   ```

5. Create the VMs. OCI is often out of capacity for ARM VMs, so let the watcher retry until it works:

   ```powershell
   .\tf.ps1 watcher start
   .\tf.ps1 watcher logs
   ```

   To try only once, run `.\tf.ps1 workload apply` instead.

6. Connect to the VM: see [SSH](#ssh).

### Set up without the platform stack

1. Delete `workload/backend.tf`, so that the state stays on your machine: see [State](#state).
2. Create the API key of the `[DEFAULT]` profile:

   ```powershell
   .\tf.ps1 keygen default
   ```

3. Open the OCI Console → **Identity & Security** → **Users** → select your user → **API Keys** → **Add API Key** → **Paste Public Key** → paste the contents of `.oci/default_key_public.pem`.
4. Copy `.oci/config.example` to `.oci/config` if you do not have one, and fill in `[DEFAULT]`:
   - `fingerprint`, `key_file`: the values that `keygen default` printed
   - `user`: OCID of the user (`ocid1.user.oc1..`)
   - `tenancy`: OCID of the tenancy (`ocid1.tenancy.oc1..`)
   - `region`: your home region (e.g. `ap-singapore-1`)
5. Copy `workload/terraform.tfvars.example` to `workload/terraform.tfvars` and fill in `compartment_id` (usually the tenancy OCID) and `region`.

A new API key can take a few minutes to work: see [Delays after a new key or policy](../platform/README.md#delays-after-a-new-key-or-policy).

> You can look these up with the OCI CLI in Docker (after filling in `.oci/config`):
> ```powershell
> .\tf.ps1 oci iam compartment list --query 'data[0]."compartment-id"' --raw-output
> .\tf.ps1 oci iam region-subscription list --output table   # The home region has is-home-region = True
> ```

## Watcher

The watcher runs in the background and repeats `apply` until OCI has capacity for the VMs:

```powershell
.\tf.ps1 watcher start
.\tf.ps1 watcher logs     # Follow the logs (Ctrl+C stops following; the watcher keeps running)
.\tf.ps1 watcher status   # Show the status
.\tf.ps1 watcher stop     # Stop it; waits up to 15 minutes for a running apply to finish
```

- Run `workload init` once before the first start; without it, `watcher start` stops with an error.
- It runs `preflight`, then plans and applies **without asking**, every `RETRY_INTERVAL_SECONDS` seconds (300 by default, set in `.env`).
- It only retries when OCI is out of capacity, the request is rate limited, the network connection fails, or the state changed after planning. On any other error it stops.
- **It never deletes or recreates a VM.** If the plan would do that, it changes nothing and stops; run `workload apply` yourself if you want that.
- When it succeeds or nothing needs to change, it writes the `.succeeded` file and stops. **Delete `.succeeded` before starting it again**, for example after adding a VM; until then `watcher start` stops with an error. `cleanup cache` deletes it too, but also the downloaded providers.
- If another command holds the state lock, such as a manual `workload plan`, it waits up to 5 minutes for it.
- With Telegram set up, it reports the result, the duration, the number of attempts, and what changed: see [Telegram](../README.md#telegram-optional). If `preflight` fails, it only writes to the log.
- If it is killed abruptly (power loss, Docker shut down), check the OCI Console for VMs missing from the state before running it again.

## VMs and network

Set these in `workload/terraform.tfvars`, then run `workload plan` and `workload apply`:

```hcl
arm_instances = {      # VM.Standard.A1.Flex
  count         = 1    # 0 to 2
  ocpus         = 2    # Per VM; at most 2 in total
  memory_in_gbs = 12   # Per VM; at most 12 in total
}

amd_instances = {      # VM.Standard.E2.1.Micro, 1 GB RAM
  count = 0            # 0 to 2
}

public_instances = [     # VMs with a public IP; the others are private
  "vm-a1-flex-01",
]

boot_volume_size_in_gbs = 50 # Per VM; at most 200 in total
```

These are the default sizes; anything you leave out keeps its default. Terraform ignores misspelled keys inside `{ }`, so check the plan.

- **Lowering a count deletes the last VM of that shape and its boot volume.** Check the plan first.
- To go from one full-size ARM VM to two, apply twice: first `ocpus = 1` and `memory_in_gbs = 6` (this restarts the VM), then `count = 2`. In one step the second VM can be rejected by the quota before the first one has shrunk.
- With both counts at 0 there are no VMs, so Terraform creates nothing, not even the network. If VMs exist, `workload apply` then deletes them, their disks, and the network.
- VMs are named after their shape and number: `vm-a1-flex-01`, `vm-e2-micro-01`.
- VMs not listed in `public_instances` go to a private subnet without a public IP and reach the Internet through a NAT gateway. The subnet and gateway exist only while such a VM exists.
- **Adding an existing VM to `public_instances`, or removing it, recreates the VM and wipes its disk.** Decide before you create it.
- To SSH into a private VM, use OCI Cloud Shell: see [below](#ssh-into-a-private-vm-with-oci-cloud-shell).
- `network_cidr` sets the ranges of the VCN and both subnets; the defaults are `vcn = "10.0.0.0/16"`, `public_subnet = "10.0.1.0/24"`, and `private_subnet = "10.0.2.0/24"`. Choose them before the first apply: changing `vcn` recreates the network and every VM (their disks are wiped), and a subnet must not change while it has VMs.

### Outputs

```powershell
.\tf.ps1 workload output              # All outputs
.\tf.ps1 workload output instances    # Name, shape, and IPs of every VM
```

| Output | Contents |
|---|---|
| `instances` | Name, shape, and IPs of every VM |
| `instance_id`, `instance_public_ip`, `instance_private_ip` | The first ARM VM only; empty without an ARM VM |
| `image_id` | Newest Ubuntu image for ARM; empty without an ARM VM |
| `vcn_id`, `public_subnet_id` | VCN and public subnet; empty without VMs |
| `bootstrap_ssh_access` | Whether SSH is open, and for which range |

## SSH

SSH is closed by default. `bootstrap_ssh_cidr` opens it to one IPv4 range:

| Value | Who can connect |
|---|---|
| `null` (default) | Nobody |
| `<your public IP>/32` | Your own computer, to VMs with a public IP |
| `10.0.2.0/24` | Only the private subnet, for [OCI Cloud Shell](#ssh-into-a-private-vm-with-oci-cloud-shell) |
| `10.0.0.0/16` (in `terraform.tfvars.example`) | The whole VCN: both subnets, but nothing from the Internet |

The last two are the default ranges; use yours if you changed `network_cidr`. `0.0.0.0/0` is rejected.

To connect from your own computer, open SSH to your public IP only:

```powershell
.\tf.ps1 workload apply -var='bootstrap_ssh_cidr=1.2.3.4/32'
ssh -i .\.ssh\id_ecdsa ubuntu@$(.\tf.ps1 workload output -raw instance_public_ip)
```

On Linux:

```bash
./tf.sh workload apply -var='bootstrap_ssh_cidr=1.2.3.4/32'
ssh -i .ssh/id_ecdsa ubuntu@"$(./tf.sh workload output -raw instance_public_ip)"
```

When you no longer need SSH, close it again. Remove `bootstrap_ssh_cidr` from `workload/terraform.tfvars` if you set it there, then run:

```powershell
.\tf.ps1 workload apply
```

OCI only reads the SSH key when it creates a VM. Changing the key later affects new VMs only; for an existing VM, add the new public key to `~/.ssh/authorized_keys` inside the VM.

### SSH into a private VM with OCI Cloud Shell

Cloud Shell is a terminal in the OCI Console. Attached to the private subnet, it reaches the VMs by their private IPs, so SSH stays closed to the Internet.

1. Allow SSH from the private subnet only, then note the VM's `private_ip`. If you changed `network_cidr.private_subnet`, use that range. Skip the `apply` if `bootstrap_ssh_cidr` is already the whole VCN:
   ```powershell
   .\tf.ps1 workload apply -var='bootstrap_ssh_cidr=10.0.2.0/24'
   .\tf.ps1 workload output instances
   ```
   `bootstrap_ssh_cidr` holds one range, so this replaces your own `/32` if it was open.
2. Sign in to the OCI Console as an admin user, select the region of the VMs, and open **Developer tools** → **Cloud Shell**.
3. Upload `.ssh/id_ecdsa` from this project with the Cloud Shell menu (**Upload**); it lands in your Cloud Shell home folder. Do this before switching networks.
4. In the **Network** menu at the top of the Cloud Shell window, choose **Ephemeral Private Network Setup**, then select the compartment of the VMs, the VCN `vcn-home-workload`, and the subnet `sn-home-private`. Wait until it is connected. Then connect:
   ```bash
   chmod 600 ~/id_ecdsa
   ssh -i ~/id_ecdsa ubuntu@<private_ip>
   ```
5. When you are done, delete the key, because Cloud Shell keeps your home folder between sessions:
   ```bash
   rm ~/id_ecdsa
   ```
   Then close SSH again (first remove `bootstrap_ssh_cidr` from `workload/terraform.tfvars` if you set it there):
   ```powershell
   .\tf.ps1 workload apply
   ```

If `ssh` times out, check that the Network menu still shows the private network and that `hostname -I` in Cloud Shell lists an IP inside the range from step 1. A user who is not an admin also needs the [Cloud Shell networking policies](https://docs.oracle.com/en-us/iaas/Content/API/Concepts/cloudshellintro_topic-Cloud_Shell_Networking.htm).

## State

`workload/backend.tf` keeps the state in the `bucket-home-tfstate` bucket, at `workload-state/terraform.tfstate`. The [platform stack](../platform/README.md) creates that bucket.

- **In another tenancy,** change `namespace` and `region` in that file, or delete it to keep the state at `workload/terraform.tfstate` on your machine. Do this before the first `workload init`.
- **If the state is still on your machine,** see [Move the workload stack's state to the bucket](../platform/README.md#move-the-workload-stacks-state-to-the-bucket).
- **Old versions** in the bucket are deleted after 15 days: see [How long old versions are kept](../platform/README.md#how-long-old-versions-are-kept).

## Notes

- Terraform rejects totals above the Always Free limits (2 OCPU and 12 GB RAM for ARM, 2 AMD VMs, 200 GB of disk) for the VMs in this stack. It does not count VMs or disks that already exist in the tenancy.
- Running `apply` again does not switch to a newer Ubuntu image, because that would wipe the disk. Update the operating system with `apt` inside the VM.
- `terraform-user` only has access to `cmp-home-workload`, so `compartment_id` must be that compartment once `[DEFAULT]` uses that user. Its OCID changes whenever the platform stack is created again: see [`compartment_id` is still the OCID from last time](../platform/README.md#compartment_id-is-still-the-ocid-from-last-time).

## Test and clean up

```powershell
.\tf.ps1 workload test      # Offline tests; creates nothing in OCI
.\tf.ps1 workload destroy   # Deletes every VM, its disk, and the network
```

`destroy` asks for confirmation first. The platform stack is not affected.

If it fails with `409-Conflict` because the subnet still references a VNIC, something is still attached to the subnet. If OCI Cloud Shell is connected to the private network, switch its **Network** menu back to **Public**. Then wait about 5 minutes and run `destroy` again; it continues where it stopped. If the error stays, look in the OCI Console for a VM that is missing from the state.
