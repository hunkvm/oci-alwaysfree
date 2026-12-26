# Platform stack

Creates the `cmp-home-platform` and `cmp-home-workload` compartments, the `terraform-user` user, the `terraform-runner` group and its policy, the `bucket-home-tfstate` state bucket, a quota for `cmp-home-workload`, and a budget of 1 currency unit per month. This stack does not touch any existing VMs and networks.

Run every command from the repo root. On Linux, replace `.\tf.ps1` with `./tf.sh`.

1. Set up the `[ADMIN]` profile, which this stack uses, with an admin user (a member of the `Administrators` group):

   - Run `.\tf.ps1 keygen admin`.
   - Upload `.oci/admin_key_public.pem` in the OCI Console, under **API Keys** of that user.
   - Copy `.oci/config.example` to `.oci/config` if you do not have one, and fill in `[ADMIN]`:
     - `fingerprint`, `key_file`: the values that `keygen admin` printed
     - `user`, `tenancy`: their OCIDs
     - `region`: your home region

   If `[DEFAULT]` is already the admin, you can copy that whole block and rename it to `[ADMIN]` instead. The order of the profiles does not matter.

2. Copy `platform/terraform.tfvars.example` to `platform/terraform.tfvars` and fill in the values.
3. Run:

   ```powershell
   .\tf.ps1 platform preflight
   .\tf.ps1 platform init
   .\tf.ps1 platform test
   .\tf.ps1 platform plan
   .\tf.ps1 platform apply
   .\tf.ps1 platform state backup
   ```

   On the first run, `preflight` warns that there is no state and no backup; that is expected. The last command backs up the state to the bucket; see [State](#state).

   If the first `apply` reports `InsufficientServicePermissions` on the lifecycle policy, wait a few minutes and run it again: the permission just granted to Object Storage has not taken effect yet.

4. Let the workload stack use `terraform-user` instead of the admin:

   ```powershell
   .\tf.ps1 keygen default
   .\tf.ps1 platform setup-user
   ```

   `setup-user` uploads the key, then prints the values to set in `.oci/config` under `[DEFAULT]` and in `workload/terraform.tfvars`. Fill them in, then check them:

   ```powershell
   .\tf.ps1 workload preflight
   ```

   If you already have VMs, move them and their state first: see [Run the workload stack as `terraform-user`](#run-the-workload-stack-as-terraform-user). If a command fails with 401 `NotAuthenticated` right after this, see [Delays after a new key or policy](#delays-after-a-new-key-or-policy).

Then create the VMs: see [workload/README.md](../workload/README.md).

## State

This stack's state lives on your machine, at `platform/terraform.tfstate`. You have to upload the backup to the bucket yourself. The `bucket-home-tfstate` bucket has two folders:

| Object | Contents | Who can access it |
|---|---|---|
| `platform-state/terraform.tfstate` | Backup of this stack's state | Admins only |
| `workload-state/terraform.tfstate` | State of the workload stack | Admins and `terraform-user` |

- Back up right after every state change (`apply`, even if it failed partway, a blocked `destroy`, `import`, `state rm`...):

  ```powershell
  .\tf.ps1 platform state backup
  ```

- Run this stack from one machine only. An outdated state makes `apply` recreate resources, and `apply` itself does not check. Run this before every `apply`; it fails if the backup in the bucket is newer than the local state:

  ```powershell
  .\tf.ps1 platform preflight
  ```

- `platform state backup` and `platform state restore` lock the state in the bucket while they run, with `platform-state/terraform.tfstate.lock`, so two of them never run at the same time. `platform apply` does not use this lock.
- Only `terraform.tfstate` is uploaded. `terraform.tfstate.backup` is the previous state that Terraform keeps on your machine; the bucket keeps its own old versions instead.
- Keep another copy outside OCI: losing access to the account means losing the backup too.

### Recover after losing the state or changing machines

**Do not run `apply` without the state**: Terraform would try to create everything again.

```powershell
.\tf.ps1 platform state restore
.\tf.ps1 platform init
.\tf.ps1 platform plan
```

`plan` must report no changes. `platform state restore` replaces a local state only if it is older or damaged, and keeps it as `platform/terraform.tfstate.<time>.backup`. It refuses if the local state is newer, has the same serial but different contents, or belongs to another stack.

If the latest copy in the bucket is damaged, find the version ID of an older one and download that version yourself. The list shows the 5 newest versions of each state; add `--all` for the rest. This overwrites the local state, so copy it first if you still need it:

```powershell
.\tf.ps1 platform state versions
.\tf.ps1 oci --profile ADMIN os object get -bn bucket-home-tfstate --name platform-state/terraform.tfstate --version-id <id> --file platform/terraform.tfstate
```

Once you are sure the older copy is right (`plan` reports no changes), upload it as the latest version. `platform state backup` refuses because the copy is older, so overwrite directly:

```powershell
.\tf.ps1 oci --profile ADMIN os object put -bn bucket-home-tfstate --name platform-state/terraform.tfstate --file platform/terraform.tfstate --force
```

### Remove a leftover lock

If a backup or restore was killed or lost its connection, its lock can stay behind and block the next one. `platform state versions` shows whether the state is locked and since when. Make sure no backup or restore is running on any machine, then delete the lock:

```powershell
.\tf.ps1 oci --profile ADMIN os object delete -bn bucket-home-tfstate --name platform-state/terraform.tfstate.lock
```

### Same serial but different contents

`platform state backup` and `platform preflight` report this when two machines ran `apply` from the same state. Do not run `apply` until you know which copy is right. Download the backup next to the local state and compare both with the real resources:

```powershell
.\tf.ps1 oci --profile ADMIN os object get -bn bucket-home-tfstate --name platform-state/terraform.tfstate --file platform/from-bucket.tfstate
.\tf.ps1 platform plan
.\tf.ps1 platform plan -state='from-bucket.tfstate'
```

The right copy is the one whose `plan` reports no changes:

- **Local copy:** upload it with the `os object put ... --force` command above.
- **Bucket copy:** replace `platform/terraform.tfstate` with `platform/from-bucket.tfstate`.
- **Neither:** each copy knows about resources the other does not. Keep both files and bring the missing resources into one of them with `platform import`.

### Move the workload stack's state to the bucket

1. Stop the watcher (`.\tf.ps1 watcher stop`), then copy `workload/terraform.tfstate` to somewhere off this machine.
2. Check `workload/backend.tf`: in another tenancy, change `namespace` and `region`. While this file exists, Terraform refuses to `plan` or `apply` the workload stack until step 3 is done. Take `namespace` from this stack's `tfstate_namespace` output:

   ```hcl
   terraform {
     backend "oci" {
       bucket              = "bucket-home-tfstate"
       namespace           = "<tfstate_namespace>"
       key                 = "workload-state/terraform.tfstate"
       region              = "<home region>"
       config_file_profile = "DEFAULT"
     }
   }
   ```

3. Move the state and answer `yes` when asked to copy it. `plan` must then report no changes:

   ```powershell
   .\tf.ps1 workload init -migrate-state
   .\tf.ps1 workload plan
   ```

   To undo, delete `workload/backend.tf` and run the `init -migrate-state` command again: the state is copied back to this machine.

### Run the workload stack as `terraform-user`

This way the workload stack no longer runs with admin rights. Without VMs, do it right after the first `platform apply`. With VMs, do it once they and their state have been moved.

1. Make sure the group's policy is up to date:

   ```powershell
   .\tf.ps1 platform preflight
   .\tf.ps1 platform apply
   .\tf.ps1 platform state backup
   ```

2. Create, upload, and test the API key:

   ```powershell
   .\tf.ps1 keygen default
   .\tf.ps1 platform setup-user
   ```

   `keygen default` creates the key of the `[DEFAULT]` profile, `.oci/default_key.pem`, or keeps the existing one. `setup-user` uploads its public key and waits up to about 5 minutes until it works. If it gives up, run it again later; it uses the same key. It also checks that `terraform-user` cannot read this stack's state.

3. Copy `.oci/config` to `.oci/config.backup`, then set the values that the command printed: all five fields under `[DEFAULT]` in `.oci/config`, and `compartment_id` in `workload/terraform.tfvars`. Leave `[ADMIN]` as it is.
4. Check the workload stack. If you already have VMs, `plan` must report no changes:

   ```powershell
   .\tf.ps1 workload preflight
   .\tf.ps1 workload init
   .\tf.ps1 workload plan
   ```

If something fails, copy `.oci/config.backup` back to `.oci/config` to run as admin again. Delete that copy once everything works.

### `compartment_id` is still the OCID from last time

Every time this stack is destroyed and created again, `cmp-home-workload` gets a new OCID, even though its name stays the same. `workload/terraform.tfvars` keeps the old one until you change it. `platform setup-user` prints the new one; to see only the OCID, run:

```powershell
.\tf.ps1 platform output -raw workload_compartment_id
```

Change `compartment_id` only if there are no VMs in the compartment that it points to now. Otherwise Terraform would plan to recreate them in the new one and wipe their disks; move them first.

### Delays after a new key or policy

OCI needs a few minutes to apply a new API key or policy everywhere. Until then the same command can succeed once and fail the next time, even after `platform setup-user` reported that the key works.

| Error | Usual cause after a change |
|---|---|
| 401 `NotAuthenticated` | The API key was just uploaded |
| 404 `NotAuthorizedOrNotFound`, `BucketNotFound` | The policy or the group membership was just created |
| `InsufficientServicePermissions` | The permission of Object Storage was just granted (first `platform apply`) |

Wait a few minutes and run the same command again. The watcher does not retry these errors: it stops, so run `workload preflight` successfully before `watcher start`.

If 401 lasts longer than about 10 minutes, run the operation that Terraform needs with both profiles:

```powershell
.\tf.ps1 oci --profile DEFAULT os object list -bn bucket-home-tfstate --query 'data[].name'
.\tf.ps1 oci --profile ADMIN os object list -bn bucket-home-tfstate --query 'data[].name'
```

- **Only `DEFAULT` fails:** `user`, `fingerprint`, and `key_file` do not belong together, or the public key is not uploaded. Run `platform setup-user` again; it uploads the key if needed and prints the right values.
- **Both fail:** check the clock first, because OCI rejects requests that are more than 5 minutes off. Compare `date -u` with the real UTC time. WSL can fall behind after the computer sleeps: run `sudo hwclock -s`, or `wsl --shutdown` in Windows. If the clock is right, check in the OCI Console that the `fingerprint` of `[ADMIN]` is listed under **API Keys** of that user.

### How long old versions are kept

An old state version is permanently deleted 15 days after a newer one replaces it; the current version is never deleted. Change this with `state_version_retention_days` in `platform/terraform.tfvars`. The rule covers both `platform-state/` and `workload-state/`. OCI runs it once a day, so deletion can happen later than that.

A state deleted by mistake can also only be recovered within this period.

### Delete a folder with all its versions

**This is permanent; versioning cannot bring anything back.** A folder disappears once it holds no objects.

Add `--dry-run` to preview what would be deleted:

```powershell
.\tf.ps1 platform state purge platform --dry-run
```

If the list is right, run the real command for the folder you want to delete (it lists what it deletes and asks for confirmation):

```powershell
# Backup of this stack: delete only while the local platform/terraform.tfstate is still good
.\tf.ps1 platform state purge platform

# State of the workload stack: move it back to local first, or it is lost
.\tf.ps1 platform state purge workload
```

## Quota

The quota is a hard cap in `cmp-home-workload`, while the budget only sends alerts:

| Resource | Maximum |
|---|---|
| ARM A1 VMs | 2 OCPU, 12 GB RAM |
| AMD `VM.Standard.E2.1.Micro` VMs | 2 VMs |
| Boot volumes + block volumes | 200 GB |
| Volume backups | 5 |
| Other shapes | 0 |

- Except for A1 OCPUs and the number of backups, quotas apply per availability domain: a region with 3 ADs allows 3 times the limits above.
- Resources outside `cmp-home-workload` (VMs still in the root compartment) are not capped by the quota but still share the Always Free limits.
- Other services such as load balancers and databases are not blocked yet.

## Notes

Do not switch the `[DEFAULT]` profile to `terraform-user` while any VMs and networks are still in the root compartment: that user only has access to `cmp-home-workload`.

Once all VMs and networks are in `cmp-home-workload` and `[DEFAULT]` is `terraform-user` (both `workload preflight` and `workload plan` work), delete the admin API key in the Console, the `[ADMIN]` profile, and the admin key file on your machine. Create a new admin key the next time you need to change this stack.

While the state bucket still holds objects or old versions, or cannot be read, `terraform_data.destroy_guard` blocks `destroy` before anything is deleted. This stack's own backup is in the bucket too, so the bucket has to be emptied first. The guard only works once it has been applied, and `destroy` has to run in the `tools` container. To recreate a single resource, use `.\tf.ps1 platform apply -replace="<address>"` and then back up the state; to delete the bucket as well, see [Delete everything and start over](#delete-everything-and-start-over-including-the-bucket).

## Delete everything and start over, including the bucket

**This permanently deletes every state in the bucket; versioning cannot bring them back.** VMs are not deleted because they belong to another stack. The compartments are deleted too; if `cmp-home-workload` still holds a VM or VCN, OCI refuses to delete it and `destroy` fails at the end, when the user, policies, quota, and bucket are already gone. Delete or move everything in it first. Commit all changes before you start.

1. Check what is in the bucket. If it holds `workload-state/terraform.tfstate`, move the VM state back to local first; **stop here until that is done**:

   ```powershell
   .\tf.ps1 platform state versions
   ```

2. Check the local state, then copy `platform/terraform.tfstate` to somewhere off this machine. `state list` must show every resource; stop if it is empty:

   ```powershell
   .\tf.ps1 platform state list
   ```

3. Empty the bucket, then destroy. OCI does not delete a bucket that still holds data, and a normal object delete leaves the old versions behind:

   ```powershell
   .\tf.ps1 platform state purge all
   .\tf.ps1 platform destroy
   ```

4. Create everything again as in the first run. If it reports that a compartment already exists, the old one is still being deleted; wait and run it again. The final `plan` must report no changes:

   ```powershell
   .\tf.ps1 platform apply
   .\tf.ps1 platform state backup
   .\tf.ps1 platform plan
   ```

5. The compartment and `terraform-user` have new OCIDs. Run `setup-user` and set the values it prints in `.oci/config` and `workload/terraform.tfvars`:

   ```powershell
   .\tf.ps1 keygen default      # Keeps the existing key
   .\tf.ps1 platform setup-user
   ```

   If you moved the VM state to local in step 1, move it back: see [Move the workload stack's state to the bucket](#move-the-workload-stacks-state-to-the-bucket).
