# Deploy KubeShop on Google Cloud

This deployment uses Terraform, Ansible, Docker Compose, GitHub Actions, and Google Cloud Workload Identity Federation. The workflow is manual-only: opening a pull request or pushing code does not start a cloud deployment.

## Architecture

- One Ubuntu 24.04 Compute Engine VM runs the React/Nginx frontend and Node.js API.
- A second Ubuntu VM runs authenticated MongoDB 8. Its network interface has no external IP.
- Both instances share a private VPC. MongoDB TCP/27017 is allowed only from the application VM's network tag. Public traffic reaches only TCP/8080 on the application VM.
- The database VM has no external IP. Its package/image egress is routed through an idempotent, systemd-managed NAT rule on the application VM; only database-originated HTTP/HTTPS gateway traffic is allowed. This avoids a separate paid Cloud NAT service while keeping MongoDB private.
- SSH is allowed only through Google's IAP TCP forwarding range. OS Login is enabled; no SSH key or service-account JSON key is stored in the repository.
- MongoDB's data directory is mounted from its own persistent standard disk. The Compose restart/update process does not remove that disk.
- A private regional Cloud Storage bucket stores daily compressed backups. The VM service account can write backup objects only to that bucket. A lifecycle rule deletes backups after 30 days.
- A regional Docker Artifact Registry repository stores versioned API and frontend images. The GitHub deployer can publish images; the application VM's service account can pull them. The repository and images are retained when the demo infrastructure is destroyed and may incur storage charges.
- Terraform state is stored in a separate, pre-created, versioned GCS bucket. The bucket name is supplied to the workflow and is not managed or deleted by this Terraform project.

The default region and zone are `us-central1` and `us-central1-a`, and both VMs default to `e2-micro` (2 shared vCPUs and 1 GiB RAM each). The app and database use 10 GB boot disks each; MongoDB also has a separate 10 GB persistent data disk. These defaults minimize resources, but two VMs and a public IPv4 address are not guaranteed to be free.

```mermaid
flowchart LR
  Browser[Customer browser]
  Actions[GitHub Actions<br/>infrastructure workflow]
  IAP[IAP TCP forwarding<br/>temporary OS Login key]
  AppVM[Application VM<br/>public IPv4 :8080 HTTP<br/>Nginx + React + API]
  DBVM[Private database VM<br/>MongoDB :27017<br/>no public IP]
  DataDisk[(Persistent MongoDB disk)]
  Registry[(Artifact Registry<br/>versioned app images)]
  Backups[(Private GCS backup bucket<br/>30-day lifecycle)]
  State[(Separate versioned GCS<br/>Terraform state bucket)]
  AppPipeline[Manual release in Validate KubeShop]

  Browser -->|HTTP :8080| AppVM
  AppPipeline -->|tests pass, publish images| Registry
  AppPipeline -->|reusable deploy workflow| Actions
  Actions -->|Terraform plan/apply| AppVM
  Actions -->|Terraform plan/apply| DBVM
  Actions -->|Ansible over IAP| IAP
  IAP --> AppVM
  IAP --> DBVM
  Registry -->|VM service account pulls tagged images| AppVM
  AppVM -->|private VPC TCP :27017| DBVM
  DBVM --> DataDisk
  DBVM -->|scheduled and verified backups| Backups
  Actions --> State
  AppPipeline -.->|destination and credentials to be agreed| AppVM
```

The current user endpoint is the application VM's generated external IPv4 on port `8080`, using plain HTTP. No custom DNS name or TLS certificate is configured. This is documented as a classroom/demo limitation for fictitious orders, not a production security recommendation; production use should add a domain and HTTPS termination and account for their cost and operations. The original source repository currently has no GitHub Actions workflow. This repository now offers an opt-in manual release through `Validate KubeShop`; confirm with the instructor that this new release path is an acceptable substitute for the company CI/CD described in the academic scope.

MongoDB's init script creates the application account only when the data directory is first initialized. On later deployments, Ansible explicitly creates or updates that account using the mounted secret files before waiting for the database health check; it reads the files directly because the MongoDB image consumes its `_FILE` startup variables. This supports an already-persisted data disk without deleting its contents.

## One-time setup

### 1. Prepare GCP

1. Create a Google Cloud project, attach an active billing account, and ensure the project has no organization policy blocking Compute Engine, IAP, OS Login, service accounts, or Cloud Storage.
2. Open [Google Cloud Console](https://console.cloud.google.com/) in your browser and launch **Cloud Shell** using the terminal icon. Cloud Shell runs in Google Cloud; nothing needs to be installed on or downloaded to your computer. Sign in there as a user allowed to enable services, create a service account, grant IAM roles, and create a bucket.
3. In Cloud Shell, select the project and clone this repository:

   ```sh
   gcloud config set project YOUR_PROJECT_ID
   git clone https://github.com/felipecamil01/kube-shop-v2.git
   cd kube-shop-v2
   ```

   Replace `YOUR_PROJECT_ID` with the project's ID, not its display name. If the repository is private, authenticate Git in Cloud Shell before cloning.
4. Pick a globally unique bucket name for Terraform state. Do not use the backup bucket name; Terraform creates the backup bucket. Then run the Bash bootstrap helper in Cloud Shell:

   ```sh
   export GCP_PROJECT_ID="YOUR_PROJECT_ID"
   export GITHUB_REPOSITORY="felipecamil01/kube-shop-v2"
   export GCP_TF_STATE_BUCKET="YOUR_GLOBALLY_UNIQUE_TF_STATE_BUCKET"
   export GCP_REGION="us-central1"
   export GCP_ZONE="us-central1-a"
   bash scripts/gcp-bootstrap.sh
   ```

   The helper enables required APIs, creates a private/versioned state bucket and the regional Docker Artifact Registry repository `kubeshop`, configures a GitHub OIDC provider restricted to this repository's `main` branch, creates a deployment service account, and grants the roles required by Terraform, IAP, OS Login, and image publication. Artifact Registry administration is scoped to the `kubeshop` repository; it is not granted project-wide. It does **not** create a service-account key. The existing PowerShell helper remains available at `scripts/gcp-bootstrap.ps1` if you already have the Google Cloud CLI installed locally.

   If the project was bootstrapped before Artifact Registry support was added, rerun the updated helper once from the latest `main` checkout before using the release option. It is idempotent and adds the registry, API, and repository-scoped publication/IAM permission without changing the existing Terraform state bucket or MongoDB data.

   The service account needs broad project-level permissions to provision the resources in this teaching project. For a production environment, replace the listed predefined roles with reviewed, least-privilege custom roles and use a separate GCP project.

### 2. Configure GitHub repository variables and secrets

In **Repository → Settings → Secrets and variables → Actions**, create these repository variables from the bootstrap output:

| Variable | Example |
|---|---|
| `GCP_PROJECT_ID` | `my-kubeshop-project` |
| `GCP_REGION` | `us-central1` |
| `GCP_ZONE` | `us-central1-a` |
| `GCP_WIF_PROVIDER` | `projects/123456789/locations/global/workloadIdentityPools/github-actions/providers/github` |
| `GCP_DEPLOYER_SERVICE_ACCOUNT` | `kubeshop-deployer@my-kubeshop-project.iam.gserviceaccount.com` |

Create these repository secrets:

| Secret | Requirements |
|---|---|
| `GCP_TF_STATE_BUCKET` | Exact name of the pre-created Terraform state bucket |
| `MONGO_ROOT_PASSWORD` | Random value of at least 32 characters |
| `MONGO_APP_PASSWORD` | Different random value of at least 32 characters |

Generate each candidate password in Cloud Shell, then save the two different values directly as GitHub secrets:

```sh
node -e "console.log(require('crypto').randomBytes(32).toString('hex'))"
```

Do not put the password values in source files, workflow inputs, chat, or command-line arguments. Rotate both GitHub secrets together if they are ever exposed; changing them after MongoDB has initialized also requires a planned MongoDB user-password rotation.

### 3. Protect the GitHub Free account from unexpected usage

- The workflow uses a standard Ubuntu-hosted runner, has a 45-minute timeout, and creates no GitHub artifacts or caches.
- It runs only when manually dispatched. The default action is `plan`; choose `deploy` only when you intend to create/update GCP resources.
- In GitHub billing settings, review the account's included Actions allowance and set the Actions spending limit to **$0** if you want to prevent overage charges. For a private repository, included minutes can be consumed; a zero spending limit may stop Actions after the included allowance is exhausted. For a public repository, standard hosted runner usage is generally free under GitHub's published rules. Recheck the current plan limits before use.

## Deploy and update

1. Push the repository to GitHub and configure the variables/secrets above.
2. To publish an application release, open **Actions → Validate KubeShop → Run workflow**, select branch `main`, and set `publish_release=true`. The workflow runs tests/build first; only on success does it publish API/frontend images tagged with the commit and workflow attempt to Artifact Registry and call the deploy workflow with those images. Pushes and pull requests do not publish or deploy.
3. For an infrastructure-only review, open **Actions → Deploy KubeShop to GCP → Run workflow**.
4. Run `plan` first. Review the Terraform plan in the log; this does not create VMs.
5. To deploy directly from the infrastructure workflow, run `deploy` with the desired inputs:
   - `environment`, application and database VM names;
   - machine type (`e2-micro` is the least expensive option);
   - application image/version tag;
   - optional `image_repository`, restricted to the configured KubeShop Artifact Registry path; leave it empty to retain the source-build deployment;
   - whether to apply Ubuntu distribution updates;
   - optional comma-separated Ubuntu packages.
6. The workflow applies the saved Terraform plan, registers a temporary one-hour SSH key with OS Login, waits for SSH access through IAP to become ready, and runs Ansible. A direct infrastructure deploy builds from the checked-out source on the VM. A release-triggered deploy instead authenticates to Artifact Registry with the VM service account, pulls the selected commit-tagged images, and does not rebuild application images on the VM. Both paths configure hosts, preserve the MongoDB data disk, run a functional smoke test, create a backup, and test restoration into a temporary database.
7. The workflow prints the application URL, `http://<app-external-ip>:8080`.

The application release is opt-in and limited to `main`. The CI job uses Workload Identity Federation and pushes only to the `kubeshop` Docker repository in the configured region. The deploy workflow validates that any supplied image repository matches this exact project/region/repository; otherwise the legacy source-build deployment remains unchanged. Release runs use a separate concurrency group and are not canceled by ordinary push/PR validation runs.

The Terraform state is remote and locked by the GCS backend. Re-running `deploy` with the same settings does not replace VMs or rebuild application images when source/configuration have not changed. The `plan` and `deploy` actions can be used to demonstrate initial creation and subsequent configuration/application updates. Keep the same environment and VM names when updating an existing environment.

If resources already exist but the remote Terraform state is empty, do not run `deploy` repeatedly. Run the workflow once with `run_mode=recover_state` and the exact same environment, VM names, region, and zone used to create those resources. This imports the existing resources into the remote state and produces a plan without applying it. Review that plan before running `deploy`.

## Operations, backups, and restore

Use the GCP Console or authenticated `gcloud` commands to inspect VM status and logs. SSH is not open to the public internet:

```powershell
gcloud compute ssh kubeshop-app --zone=us-central1-a --tunnel-through-iap
gcloud compute ssh kubeshop-db --zone=us-central1-a --tunnel-through-iap
```

Use the actual VM names and zone if they differ from the defaults. On the app VM:

```sh
cd /opt/kubeshop
sudo docker compose --project-directory /opt/kubeshop --file /opt/kubeshop/deploy/compose.app.yaml ps
sudo docker compose --project-directory /opt/kubeshop --file /opt/kubeshop/deploy/compose.app.yaml logs --tail=100
sudo docker compose --project-directory /opt/kubeshop --file /opt/kubeshop/deploy/compose.app.yaml restart
curl -fsS http://127.0.0.1:8080/api/health/ready
```

On the database VM, use the same commands with `deploy/compose.database.yaml` to inspect logs or restart MongoDB. Its data is mounted from the separate persistent disk. The database VM runs a systemd timer at 02:15 UTC. Backups are uploaded to the private GCS bucket, retained there for 30 days, and kept locally for up to 7 days:

```sh
sudo systemctl status kubeshop-backup.timer
sudo journalctl -u kubeshop-backup.service --no-pager
sudo /usr/local/bin/kubeshop-backup
```

An application deployment also creates a backup and performs a restore check. The check restores the archive under a temporary database name, verifies that at least one order was recovered, and removes that temporary database; it does not overwrite the live database.

To restore a specific backup, first identify the exact object in the backup bucket and then run this on the database VM. **This replaces the live `kubeshop` database contents:**

```sh
sudo /usr/local/bin/kubeshop-restore \
  gs://YOUR_BACKUP_BUCKET/daily/kubeshop-YYYYMMDDTHHMMSSZ.archive.gz
```

The backup bucket name is available from the `backup_bucket` Terraform output and is printed in the workflow logs only as a resource name, not a credential.

## Teardown and data safety

The recommended classroom teardown removes the application and database VMs, their boot disks, the MongoDB data disk, and the private network, while preserving the database backup bucket and Terraform state. The Artifact Registry repository and its images are also retained because the repository is created by the bootstrap helper, outside this Terraform state. This keeps release images available for a later redeploy, but registry storage may continue to incur charges.

By default, the `destroy` workflow first creates a fresh backup and verifies that it can restore at least one order into a temporary database. If the database cannot authenticate and its current data is intentionally disposable, set `skip_final_backup=true` and type `DESTROY-WITHOUT-BACKUP` in the confirmation field. That mode skips the backup step and permanently deletes the MongoDB data disk. It must not be used when any current database contents need to be retained.

The workflow removes only the backup bucket resource from Terraform state, then plans and applies destruction of the remaining Terraform-managed environment. A cleanup step re-imports the backup bucket even if planning or destruction fails after the state removal; check that step's result before attempting another deployment. Afterward it verifies the still-existing backup bucket and its state entry. The bucket objects and separate Terraform state bucket are preserved. APIs enabled by the project remain enabled (`disable_on_destroy = false`), but VM-specific resources, including the VM service account and its bucket IAM binding, are removed.

To run this recommended teardown:

1. Open **Actions → Deploy KubeShop to GCP → Run workflow**.
2. Select `run_mode=destroy`.
3. Keep the same `environment` used for deployment (normally `demo`). The workflow uses that value to select the remote Terraform state.
4. Keep the deployed app/database VM names, region, and zone. The destroy plan is based on the saved state, but matching the original inputs avoids confusion.
5. To retain current MongoDB data, leave `skip_final_backup=false`, type exactly `DESTROY`, and start the workflow. The final-backup step must report an uploaded archive and passed restore verification.
6. Only if the current MongoDB data is disposable and you accept losing it, set `skip_final_backup=true` and type exactly `DESTROY-WITHOUT-BACKUP`. The workflow will not create a final archive.
7. In either mode, confirm the destroy plan/apply, backup-bucket re-import, and final retained-bucket verification succeed.

The MongoDB data disk is deleted, so the live database is gone after teardown. With the default mode, the backup bucket contains the final archive and earlier daily backups; with `skip_final_backup=true`, no final archive is created and only prior objects remain. Existing daily objects are subject to the 30-day lifecycle rule. Download any archive that must be kept longer. The retained bucket incurs Cloud Storage charges based on stored data and operations; the separate Terraform state bucket also remains. GitHub's deployer service account and Workload Identity Federation configuration are created by the separate bootstrap process and are not managed by this Terraform teardown; they remain available and carry no direct resource charge.

To redeploy later, use the same `environment` and select `deploy`; Terraform will recreate the VMs and network while the retained backup bucket remains tracked in state. To permanently discard backup data, first download anything required, then delete the objects and backup bucket separately in Cloud Console. This is a separate, irreversible data-deletion decision and is intentionally not part of the default `destroy` workflow.

Stopping the VMs reduces compute usage but retains disks, buckets, and other billable resources. An ephemeral public IP can change after restarting the app VM:

```powershell
gcloud compute instances stop kubeshop-app kubeshop-db --zone=us-central1-a
gcloud compute instances start kubeshop-app kubeshop-db --zone=us-central1-a
```

## Cost estimate and limits

This is a low-resource classroom design, **not a zero-cost guarantee**. GCP pricing is usage-, region-, currency-, and account-dependent; checked on **2026-11-25**, the following is a planning estimate in USD for 730 hours/month in `us-central1`, before taxes, credits, and discounts:

| Item | Default usage | Planning estimate |
|---|---|---:|
| Compute Engine | Two `e2-micro` VMs, 730 hours each; at most one eligible instance is covered by the Free Tier | About `$6/month` for the second VM, if the first qualifies |
| Public IPv4 | One in-use external IPv4 for the app VM, about 730 hours | About `$3.65/month` at `$0.005/hour` |
| Standard persistent disks | 10 GB app boot + 10 GB DB boot + 10 GB DB data | Potentially within the published 30 GB-month Free Tier allowance when all eligibility conditions are met |
| GCS backups and Terraform state | One regional backup bucket with a 30-day lifecycle; small versioned state bucket | Usage-based; a few GB of backups is typically cents, plus operations |
| Artifact Registry | Versioned API/frontend images retained across VM teardown | Usage-based storage and network charges; remove old images when no longer needed |
| Internet egress | User traffic and image/package downloads | First eligible free allowance may apply; usage above it is billed |

As an order-of-magnitude estimate, expect roughly **$10–15/month** while both default VMs run continuously, before unusually large egress, additional backups, taxes, and any ineligible Free Tier usage. Choosing `e2-small` or `e2-medium`, growing disks, using another region, or exceeding free network limits raises the bill. Eligible new GCP customers may have promotional credits, but those credits are temporary and are not assumed here. A GCP budget/alert is useful but does not stop resources automatically.

Pricing sources (check again immediately before deployment):

- [Compute Engine pricing](https://cloud.google.com/compute/vm-instance-pricing)
- [Google Cloud Free Tier limits](https://cloud.google.com/free/docs/free-cloud-features)
- [Disk and image pricing](https://cloud.google.com/compute/disks-image-pricing)
- [VPC network pricing](https://cloud.google.com/vpc/network-pricing)
- [Cloud Storage pricing](https://cloud.google.com/storage/pricing)
- [Google Cloud Pricing Calculator](https://cloud.google.com/products/calculator)
- [GitHub Actions billing](https://docs.github.com/en/billing/concepts/product-billing/github-actions)

## Requirements and evidence checklist

| Requirement | Implementation / evidence |
|---|---|
| Terraform infrastructure creation and safe updates | `infra/terraform/`; GCS remote state; workflow plan/apply |
| Separate app and database VMs | Compute Engine resources and private VPC |
| Database not publicly exposed | No external DB IP; firewall permits MongoDB only from the app network tag |
| Ansible idempotent host configuration | `infra/ansible/site.yml`; Docker, OS update toggle, extra packages, Compose |
| Configurable CI/CD parameters | Manual workflow inputs for environment, VM names/type, image tag, OS updates, packages |
| Persistent database | Dedicated persistent disk mounted at `/var/lib/kubeshop/mongodb` |
| Automated backup and tested restoration | Daily systemd timer, private GCS bucket, deployment restore verification |
| Operational checks | API readiness endpoint, Compose health checks, logs and smoke test |
| GitHub Free cost control | Manual-only runner, no artifact/cache use, timeout, spending-limit instructions |
| Latest cloud deployment | GitHub Actions Deploy #39 succeeded; smoke test passed and backup restore recovered one order. Plans #40/#41 reported no changes but did not run Ansible. This does not by itself prove clean-slate provisioning, a cloud infrastructure update, or idempotent re-execution. |
| Application image publication | Manual `Validate KubeShop` release option builds and publishes commit-tagged images, then calls the deploy workflow. This is a new pipeline in this repository, not a connection to a separate company pipeline. |
| Final academic submission | Still requires team names, demand analysis, architecture/cost, repository link, and captured evidence in one PDF |

Remaining acceptance evidence and handoff work:

- Capture ACE-01 evidence that Terraform and Ansible provision/configure a clean environment. Run 12 proves a successful deployment, but the infrastructure already existed after earlier attempts; do not describe it as a clean-slate creation unless an earlier successful run log proves that.
- Capture ACE-02/03 evidence from GCP: instance inventory showing both VMs and the DB's lack of an external IP; show the MongoDB firewall source restriction and the application readiness/smoke result proving private connectivity.
- Capture ACE-04 in a browser: open the public URL, load the catalog, create a fictitious order, reload the page, and show that the order remains in history. Run 12's automated smoke test is useful evidence but does not replace the browser/reload capture.
- Confirm with the instructor whether the new manual release in this repository is accepted as the existing company CI/CD integration. The provided original source repository has no GitHub Actions workflows; absent another company pipeline, the requested external integration cannot be demonstrated.
- Demonstrate a Terraform infrastructure change in GCP and verify that an existing order survives the VM update/restart; the persistent data disk and local Compose persistence are implemented, but this specific cloud acceptance scenario still needs evidence.
- Re-run with unchanged inputs and capture a no-change Terraform plan and Ansible's idempotent result. The application deployment intentionally creates a fresh backup on every run, so identify that expected side effect separately from configuration changes.
- Add pipeline-operated maintenance/log/health and restore routines, or obtain written acceptance that the documented IAP/SSH operations satisfy that part of the scope. The current workflow modes are `plan`, `recover_state`, `deploy`, and `destroy`; routine restart, log inspection, and restore are currently documented as host commands.
- Assemble and submit the required single PDF with team member names, demand-to-architecture mapping, decisions and limitations, cost estimate with current source/date, repository URL, and redacted evidence from the successful cloud and CI runs.

The GCP billing/IAM setup, repository variables/secrets, and real cloud deployment have been completed for the current environment. See `README.md` for local application tests.
