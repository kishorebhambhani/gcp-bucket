# GCP Bucket with Terraform

This repository uses Terraform to create a versioned Google Cloud Storage bucket with public access prevented. A GitHub Actions pipeline validates, plans and applies the configuration, authenticating to Google Cloud with Workload Identity Federation (no stored keys). Terraform state is kept in a separate Cloud Storage bucket.

> **Before you run anything:** complete the one-time setup in [pre-requisites.md](pre-requisites.md). It covers billing, APIs, the state bucket, the service account, Workload Identity Federation and the GitHub variables. The pipeline will not work until those exist.

The configuration creates:

- A GCS bucket named `<project_id>-demo-bucket`
- The bucket in the configured GCP region
- Object versioning
- Uniform bucket-level access
- Public access prevention
- Labels for environment and Terraform ownership
- A `bucket_url` Terraform output containing the bucket URL

The GitHub Actions workflow runs formatting, validation and planning for pull requests and pushes to `main`. It applies changes for pushes to `main` and for manual runs on any selected branch.

## Architecture and Flow

```mermaid
flowchart LR
    subgraph CI["GitHub Actions"]
        G["Pull request, push to main, or manual run"]
        G --> H["Authenticate with WIF"]
        H --> I["terraform init"]
        I --> J["terraform fmt -check"]
        J --> K["terraform validate"]
        K --> L["terraform plan"]
        L --> M{"Push to main or manual run on any branch?"}
        M -->|Yes| N["terraform apply"]
        M -->|No| O["Plan only"]
    end

    H -->|"OIDC token"| W["Workload Identity pool and provider"]
    W -->|"impersonates"| SA["Service account"]
    N --> B["Terraform"]
    B --> C["Google provider"]
    C --> D["Cloud Storage API"]
    D --> E["Bucket: project-id-demo-bucket"]
    B --> F["Remote state bucket: project-id-tfstate"]
```

## Prerequisites

Everything required before the first pipeline run is documented step by step, with the reason for each step, in **[pre-requisites.md](pre-requisites.md)**.

Summary of what must exist:

| # | Prerequisite | Why |
| --- | --- | --- |
| 1 | GCP project with billing linked; project ID and number known | Resources, IAM and billing boundary |
| 2 | APIs enabled: `storage`, `iam`, `iamcredentials`, `sts`, `cloudresourcemanager` | Buckets, service accounts, WIF and token exchange |
| 3 | State bucket created, with versioning, and its name set in `backend.tf` | Terraform needs somewhere to keep state |
| 4 | Service account with a storage role (for example `roles/storage.admin`) | The identity the pipeline runs as |
| 5 | Workload Identity pool and provider restricted to this repository | Keyless authentication from GitHub |
| 6 | `roles/iam.workloadIdentityUser` binding for this repository on the service account | Lets GitHub act as the service account |
| 7 | GitHub repository using SHA-1, with three Actions variables | The workflow reads these values |

For local runs you also need Terraform 1.5 or later, the Google Cloud CLI (`gcloud`) and Git.

The bucket name is generated as `<project_id>-demo-bucket`. It must be unique across Google Cloud and use only lowercase letters, numbers, dashes, underscores and dots.

## Repository Configuration

| File | Purpose |
| --- | --- |
| `main.tf` | Defines the Google provider, storage bucket, labels, versioning, access settings and output |
| `variables.tf` | Defines the required `project_id` and optional `region` variables |
| `backend.tf` | Configures Terraform 1.5+, the Google provider 6.x line and GCS remote state |
| `.github/workflows/terraform.yml` | Runs formatting, validation, planning and conditional apply through GitHub Actions |
| `pre-requisites.md` | One-time setup guide for Google Cloud and GitHub |

## Terraform Variables

| Variable | Required | Default | Description |
| --- | --- | --- | --- |
| `project_id` | Yes | None | Google Cloud project ID (not the project name) |
| `region` | No | `europe-west2` | Region/location for the bucket |

Example values:

```text
project_id = "my-gcp-project-123456"
region     = "europe-west2"
```

## Configure the Remote State Bucket

The state bucket must already exist, because Terraform does not create it through this configuration. Create it as described in [pre-requisites.md, Step 4](pre-requisites.md#step-4-terraform-state-bucket), then set its exact name in `backend.tf`:

```hcl
backend "gcs" {
  bucket = "<project-id>-tfstate"
  prefix = "terraform/state"
}
```

Backend blocks cannot use variables, so the name must be written out literally. A wrong or placeholder name makes `terraform init` fail with `bucket doesn't exist` (404).

## Usage

### Run through the pipeline (recommended)

1. Complete [pre-requisites.md](pre-requisites.md).
2. Push your change to a branch and open a pull request into `main`. The workflow runs `init`, `fmt`, `validate` and `plan` so you can review the plan.
3. Merge to `main`. The workflow runs again and applies the plan.
4. To run it without a new commit, open **Actions**, select **terraform** in the left sidebar, click **Run workflow**, and choose the branch to run (manual runs apply from the selected branch; `workflow_dispatch:` must be present on the default branch).

Use a new commit rather than **Re-run jobs** when you have fixed code, because a re-run reuses the old commit.

### Run locally

Authenticate with Application Default Credentials:

```bash
gcloud auth application-default login
```

Set the required project ID and optional region:

```bash
export TF_VAR_project_id="<project-id>"
export TF_VAR_region="europe-west2"
```

Initialize, inspect and apply:

```bash
terraform init
terraform fmt
terraform validate
terraform plan
terraform apply
```

On Windows PowerShell, set variables with:

```powershell
$env:TF_VAR_project_id = "<project-id>"
$env:TF_VAR_region = "europe-west2"
```

After a successful apply, get the bucket URL with:

```bash
terraform output bucket_url
```

Your own account needs storage permissions on the project and access to the state bucket when running locally.

## GitHub Actions Usage

The workflow authenticates to Google Cloud using Workload Identity Federation and has no long-lived GCP key stored in the repository.

### Configure GitHub repository variables

Add these **Actions variables** under **Settings > Secrets and variables > Actions > Variables**:

| Variable | Description |
| --- | --- |
| `GCP_PROJECT_ID` | GCP project ID; exposed to Terraform as `TF_VAR_project_id` |
| `GCP_WIF_PROVIDER` | Full Workload Identity Provider resource name |
| `GCP_SERVICE_ACCOUNT` | Google Cloud service account that runs Terraform |

> **Verification:** if `GCP_PROJECT_ID`, `GCP_WIF_PROVIDER`, and `GCP_SERVICE_ACCOUNT` are set in the repository's Actions variables and their values match the GCP project and WIF setup, the workflow should authenticate successfully and pass the project ID to Terraform.

Example WIF provider value:

```text
projects/<project-number>/locations/global/workloadIdentityPools/<pool-id>/providers/<provider-id>
```

The provider's attribute condition and the service account's `workloadIdentityUser` binding must both name this exact repository (`owner/repo`, case-sensitive). See [pre-requisites.md, Steps 6 and 7](pre-requisites.md#step-6-workload-identity-pool-and-provider).

### Workflow requirements

- `permissions` must include `id-token: write` (required to obtain the OIDC token) and `contents: read`.
- Triggers: `pull_request` and `push` on `main`, plus `workflow_dispatch` for manual runs.
- The apply step runs on pushes to `main` and on manual runs from any selected branch.

### Workflow behavior

1. Checks out the repository.
2. Authenticates with Google Cloud through OIDC and WIF.
3. Initializes the GCS backend.
4. Checks Terraform formatting (`terraform fmt -check`).
5. Validates the Terraform configuration.
6. Creates a Terraform plan.
7. Applies the plan for a push to `main` or a manual run on any selected branch.

Pull requests and pushes to branches other than `main` produce a plan but do not apply changes. A manual run applies the plan for the selected branch.

## Verify the Result

Console: **Cloud Storage > Buckets** shows `<project-id>-tfstate` and `<project-id>-demo-bucket`. Open the demo bucket's **Configuration** tab to see the location, public access prevention, versioning and labels.

Command line:

```bash
gcloud storage buckets list --project=<project-id> --format="table(name,location,labels)"
gcloud storage ls gs://<project-id>-tfstate/terraform/state/
gcloud storage buckets describe gs://<project-id>-demo-bucket
```

The state file is named `default.tfstate`. A successful run ends with `Apply complete! Resources: 1 added` and prints `bucket_url`.

## Bucket Behavior

- Public access is blocked by setting `public_access_prevention = "enforced"`.
- Bucket-level IAM is used consistently by enabling `uniform_bucket_level_access`.
- Every new or overwritten object version is preserved by object versioning.
- No lifecycle policy is defined, so object versions are kept until deleted.
- The bucket carries these Terraform-managed labels:
  - `env = learning`
  - `managed = terraform`

## Troubleshooting

| Symptom | Likely cause | Fix |
| --- | --- | --- |
| Checkout: `couldn't find remote ref` with a 64-character ID | Repository uses SHA-256, which GitHub does not support | Recreate it as SHA-1 |
| Auth: `rejected by the attribute condition` | Provider condition does not match the running repository (rename or wrong case) | Update the condition and add a new binding |
| Auth: permission denied on `getAccessToken` | Missing binding, missing `id-token: write`, or required API disabled | See pre-requisites Steps 3, 7 and 9 |
| Init: `bucket doesn't exist` | Wrong or placeholder bucket name in `backend.tf` | Use the exact state bucket name |
| fmt exit code 3 | Files not formatted | Run `terraform fmt` and push |
| No **Run workflow** button | Missing `workflow_dispatch:` or the workflow file is not on the default branch | Add it and push to `main` |

More detail is in the troubleshooting table of [pre-requisites.md](pre-requisites.md#troubleshooting).

## Cleanup

### Remove the managed bucket

Locally:

```bash
terraform destroy
```

Or through the pipeline: remove the `google_storage_bucket` resource and the `bucket_url` output from `main.tf` and push to `main`.

`force_destroy = true` lets Terraform delete the bucket even when it contains objects and object versions. This suits learning and disposable environments. Remove it or set it to `false` for data that must not be deleted, and check the bucket contents before destroying.

### Full teardown

**Option A: delete the project.** This removes everything inside it.

```bash
gcloud projects delete <project-id>
```

The project stays in a 30-day pending deletion period (restorable under **IAM & Admin > Manage resources > Resources pending deletion**) and is then purged. The project ID cannot be reused.

**Option B: delete resources individually, in this order.**

1. Destroy the managed bucket (see above).
2. Delete the state bucket: `gcloud storage rm --recursive gs://<project-id>-tfstate`
3. Delete the Workload Identity provider, then the pool:
   ```bash
   gcloud iam workload-identity-pools providers delete github-provider --location=global --workload-identity-pool=github-pool
   gcloud iam workload-identity-pools delete github-pool --location=global
   ```
4. Delete the service account: `gcloud iam service-accounts delete github-terraform@<project-id>.iam.gserviceaccount.com`
5. Verify: `gcloud storage buckets list` and `gcloud iam service-accounts list`.

**Outside the project:** delete or disable the GitHub repository and workflow (otherwise pushes trigger failing runs), remove the three Actions variables, and remove or reuse any billing budget, which lives on the billing account.
