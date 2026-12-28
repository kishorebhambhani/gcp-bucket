# GCP Bucket with Terraform

This repository uses Terraform to create a versioned Google Cloud Storage bucket with public access prevented. Both the main GitHub Actions pipeline and the manual bootstrap workflow authenticate using Workload Identity Federation, without stored service-account keys.

> **Before the main Terraform pipeline can run:** create or select a dedicated GCP project with billing enabled, configure the restricted bootstrap identity, and run the manual [bootstrap workflow](.github/workflows/bootstrap.yml). Bootstrap creates or configures the `<project-id>-tfstate` state bucket and `github-terraform` service account; Terraform creates the demo bucket later. It reuses existing resources, applies the required bucket settings and IAM bindings, and does not delete bucket data. After bootstrap, configure the Terraform service-account Actions variable from its workflow summary. The Terraform workflow supplies the state bucket name to `terraform init` based on `GCP_PROJECT_ID`; no bucket edit in `backend.tf` is needed. See the [setup and post-bootstrap checklist](pre-requisites.md).

The configuration creates:

- A GCS bucket named `<project_id>-demo-bucket`
- The bucket in the configured GCP region
- Object versioning
- Uniform bucket-level access
- Public access prevention
- Labels for environment and Terraform ownership
- A `bucket_url` Terraform output containing the bucket URL

The Terraform workflow runs formatting, validation and planning for pull requests. It has no standalone push trigger; pull-request updates still run the plan. After bootstrap has succeeded, start it manually from `main` to apply changes. The bootstrap workflow runs only when manually dispatched from `main`.

## Architecture and Flow

```mermaid
flowchart LR
    subgraph CI["GitHub Actions"]
        G["Pull request or manual run"]
        G --> H["Authenticate with WIF"]
        H --> I["terraform init"]
        I --> J["terraform fmt -check"]
        J --> K["terraform validate"]
        K --> L["terraform plan"]
        L --> M{"Manual run?"}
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

The remaining setup and how to run the manual bootstrap workflow are documented in **[pre-requisites.md](pre-requisites.md)**.

Summary of what must exist:

| # | Prerequisite | Why |
| --- | --- | --- |
| 1 | Dedicated GCP project with billing linked | Required for lab resources and project-level teardown |
| 2 | Shared WIF provider and bootstrap service-account Actions variable | Authenticate the manual bootstrap workflow without a key |
| 3 | Manual bootstrap workflow completed | Creates APIs, state bucket and Terraform service account |
| 4 | State bucket created by bootstrap | Terraform needs a shared GCS backend |
| 5 | Terraform service-account Actions variable configured from bootstrap summary | Allows the main workflow to impersonate the Terraform service account |
| 6 | GitHub repository using SHA-1 | Required by GitHub Actions checkout |

For local runs you also need Terraform 1.5 or later, the Google Cloud CLI (`gcloud`) and Git.

The bootstrap service account's IAM roles do not apply to the person running `gcloud` or local Terraform. When the project was created for this lab, its Owner account normally has the permissions needed for setup and cleanup.

The bucket name is generated as `<project_id>-demo-bucket`. It must be unique across Google Cloud and use only lowercase letters, numbers, dashes, underscores and dots.

## Repository Configuration

| File | Purpose |
| --- | --- |
| `main.tf` | Defines the Google provider, storage bucket, labels, versioning, access settings and output |
| `variables.tf` | Defines the required `project_id` and optional `region` variables |
| `backend.tf` | Configures Terraform 1.5+, the Google provider 6.x line and GCS remote state |
| `.github/workflows/terraform.yml` | Runs formatting, validation, planning and conditional apply through GitHub Actions |
| `.github/workflows/bootstrap.yml` | Manually provisions GCP APIs, Terraform state, service account and WIF |
| `pre-requisites.md` | Minimum prerequisites required before running the bootstrap workflow |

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

The state bucket must already exist, because Terraform does not create it through this configuration. The [bootstrap workflow](.github/workflows/bootstrap.yml) creates `<project-id>-tfstate`. `backend.tf` uses a partial backend configuration:

```hcl
backend "gcs" {
  prefix = "terraform/state"
}
```

The GitHub Actions workflow passes `${GCP_PROJECT_ID}-tfstate` to `terraform init`. This avoids hardcoding a project-specific bucket name in the repository, but the bootstrap workflow still needs to run first to create the bucket.

## Usage

### Run through the pipeline (recommended)

1. Complete the bootstrap and configuration steps in [pre-requisites.md](pre-requisites.md).
2. Open a pull request into `main`. The workflow runs `init`, `fmt`, `validate` and `plan` so you can review the plan.
3. After bootstrap has succeeded and `GCP_SERVICE_ACCOUNT` is configured, open **Actions**, select **terraform** in the left sidebar, click **Run workflow**, and choose `main`. The `apply` job then waits for approval in the `production` environment. Apply runs only from `main`; `workflow_dispatch:` must be present on the default branch.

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

Your active Google account needs access to the state bucket and project when running locally or cleaning up. Permissions granted to `github-bootstrap` do not transfer to your account.

## GitHub Actions Usage

The Terraform workflow authenticates to Google Cloud using Workload Identity Federation and has no long-lived deployment key.

### Bootstrap workflow

The [.github/workflows/bootstrap.yml](.github/workflows/bootstrap.yml) workflow provisions the one-time GCP infrastructure used by the Terraform workflow. It is a `workflow_dispatch` workflow and must be run from `main`. The run pauses after dispatch and waits for approval in the production environment before it changes anything. Both workflows use the same Workload Identity pool and provider, but separate service accounts retain least-privilege access. A custom provider attribute and service-account binding restrict the powerful bootstrap account to the `bootstrap` workflow on `main`; pull requests can authenticate only as the lower-privilege Terraform account.

Before dispatching it, complete [pre-requisites.md](pre-requisites.md), including the one-time Cloud Shell setup. The bootstrap identity needs:

- `roles/serviceusage.serviceUsageAdmin`
- `roles/storage.admin`
- `roles/iam.serviceAccountAdmin`
- `roles/resourcemanager.projectIamAdmin`
- `roles/iam.roleAdmin`

That setup creates the bootstrap service account, grants its roles, creates the shared WIF provider, and grants the `bootstrap` workflow on `main` permission to impersonate the bootstrap service account. Set these repository Actions variables to the values printed by the setup commands:

- `GCP_WIF_PROVIDER`: full resource name of `github-provider` (shared by both workflows)
- `GCP_BOOTSTRAP_SERVICE_ACCOUNT`: `github-bootstrap@<project-id>.iam.gserviceaccount.com`

The workflow configuration is provided by repository Actions variables and one workflow input:

| Setting | Required | Description |
| --- | --- | --- |
| `GCP_PROJECT_ID` | Yes | Dedicated GCP project ID with billing enabled |
| `GCP_WIF_PROVIDER` | Yes | Full resource name of the shared WIF provider |
| `GCP_BOOTSTRAP_SERVICE_ACCOUNT` | Yes | `github-bootstrap@<project-id>.iam.gserviceaccount.com` |
| `region` | Yes | Location for the Terraform state bucket; defaults to `europe-west2` |

When dispatched, the workflow:

1. Authenticates through the shared provider as the bootstrap service account, whose IAM binding accepts only the `bootstrap` workflow on `main`.
2. Verifies the project exists, enables the Cloud Billing API, and checks that billing is enabled.
3. Enables Cloud Storage, IAM, IAM Credentials, STS, and Cloud Resource Manager APIs.
4. Creates `${project_id}-tfstate` if needed and uses the Cloud Storage JSON API to apply and confirm uniform bucket-level access, public access prevention, and versioning.
5. Creates the `github-terraform` service account if needed. It grants a custom project role, `terraformBucketManager`, limited to bucket management, and `roles/storage.objectAdmin` on the state bucket only.
6. Grants this repository's GitHub identity permission to impersonate the Terraform service account.
7. Revalidates enabled APIs, state-bucket settings, service-account state, project IAM, and the Workload Identity binding before printing the Terraform configuration.

The workflow summary prints the exact values used by the Terraform workflow. Set the Terraform service-account Actions variable to the value shown. The project ID must match the workflow input; the shared WIF provider is already configured for bootstrap and is reused by Terraform. The Terraform workflow derives the backend bucket name from `GCP_PROJECT_ID`, so `backend.tf` does not need a project-specific bucket value.

| Variable | Value |
| --- | --- |
| `GCP_SERVICE_ACCOUNT` | `github-terraform@<project-id>.iam.gserviceaccount.com` |

The workflow can be rerun after a partial failure. It creates missing resources, reapplies the required state-bucket settings and IAM bindings, and reuses the existing Terraform service account. It does not delete or replace bucket data. The shared provider is created during the initial Cloud Shell setup and is not recreated by this workflow.

Both pipelines fail closed. Bootstrap fails before authentication when required Actions variables are missing or malformed, and fails afterward if the project, billing, identities, or WIF configuration do not match the expected setup. Terraform fails before planning if its project, WIF provider, or service account is missing or inconsistent; it also fails if the expected state bucket has not been created by bootstrap, is inaccessible, or lacks uniform access, public access prevention, or versioning.

### Configure the Terraform service account

Set `GCP_SERVICE_ACCOUNT` under **Settings > Secrets and variables > Actions > Variables** to the service account printed in the bootstrap summary:

| Variable | Description |
| --- | --- |
| `GCP_SERVICE_ACCOUNT` | Google Cloud service account that runs Terraform |

> **Verification:** the Terraform service-account variable must point to the service account created by bootstrap. The project ID and shared WIF provider are already configured for this repository and their expected values are shown in the bootstrap summary.

Example WIF provider value:

```text
projects/<project-number>/locations/global/workloadIdentityPools/<pool-id>/providers/<provider-id>
```

The provider's attribute condition and the Terraform service account's `workloadIdentityUser` binding must both name this exact repository (`owner/repo`, case-sensitive). The bootstrap service account binding instead uses the `bootstrap_identity` custom attribute, which must be `bootstrap_workflow_dispatch_refs_heads_main`.

### Workflow requirements

- `permissions` must include `id-token: write` (required to obtain the OIDC token) and `contents: read`.
- Triggers: `pull_request` on `main` and `workflow_dispatch` for manual runs. There is no standalone `push` trigger.
- The apply job runs only for a manual run on `main`, and only after a reviewer approves the `production` environment.

### Workflow behavior

1. Checks out the repository.
2. Authenticates with Google Cloud through OIDC and WIF.
3. Initializes the GCS backend.
4. Checks Terraform formatting (`terraform fmt -check`).
5. Validates the Terraform configuration.
6. Creates a Terraform plan.
7. Applies the plan only for a manual run on `main`, after approval in the `production` environment.

Pull requests produce a plan but do not apply changes. Updates to a pull request trigger that plan through `pull_request`; pushes without a pull request do not trigger Terraform. A manual run on `main` applies the plan after approval; run it only after the bootstrap workflow has completed successfully.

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
| Auth: `rejected by the attribute condition` | Provider condition does not match the running repository or has the wrong case | Update the condition and binding |
| Auth: permission denied on `getAccessToken` | Missing binding, missing `id-token: write`, or required API disabled | Re-run the bootstrap workflow after correcting the configuration |
| State bucket missing or `terraform init` reports `bucket doesn't exist` | The bootstrap workflow has not created `<project-id>-tfstate`, or `GCP_PROJECT_ID` does not match the bootstrapped project | Run the bootstrap workflow on `main` and verify `GCP_PROJECT_ID` |
| fmt exit code 3 | Files not formatted | Run `terraform fmt` and push |
| No **Run workflow** button | Missing `workflow_dispatch:` or the workflow file is not on the default branch | Add it and push to `main` |
| Cleanup: `iam.serviceAccounts.delete` denied | The active `gcloud` user lacks cleanup permissions; the bootstrap service account's roles do not transfer | Confirm that the active account has the required project roles or is the project Owner |
| Cleanup: IAM policy binding not found | Project, service account, role, or case-sensitive repository member does not match the binding | Inspect the exact policy and member in [cleanup.md](cleanup.md); skip shared-project cleanup only after confirming the binding is absent |

For cleanup-related IAM errors, use the cleanup entries above and the [GCP lab cleanup guide](cleanup.md).

## Upgrade an Existing Setup

Earlier versions of bootstrap granted the Terraform service account `roles/storage.admin` on the whole project. To move to the narrower setup:

1. Create the GitHub environment `production` under **Settings > Environments**. Add yourself as a required reviewer and restrict deployment branches to `main`.
2. In Cloud Shell, remove the old project-wide grant:

   ```bash
   gcloud projects remove-iam-policy-binding "$PROJECT_ID" \
     --member="serviceAccount:github-terraform@${PROJECT_ID}.iam.gserviceaccount.com" \
     --role="roles/storage.admin"
   ```

3. Run the bootstrap workflow from `main`. It creates the `terraformBucketManager` role and the state-bucket object grant, then validates both.
4. Run the **terraform** workflow again to confirm the plan still succeeds with the narrower permissions.

## Cleanup

This is a learning lab and should normally use a dedicated GCP project. When the lab is complete, delete that project to remove its buckets, state, service accounts, Workload Identity resources, APIs, and IAM bindings in one operation.

Stop workflow runs and remove the GitHub Actions variables, then run:

```bash
gcloud projects delete "<project-id>"
```

Do not use project deletion for a shared or production project. Use the individual cleanup procedure in [cleanup.md](cleanup.md) instead.