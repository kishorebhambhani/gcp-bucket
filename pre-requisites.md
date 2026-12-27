# Prerequisites for the GCP Bootstrap Workflow

This document lists what must exist before you run [.github/workflows/bootstrap.yml](.github/workflows/bootstrap.yml) and what to configure afterward.

## Checklist

- [ ] You have a Google account and can sign in to the GCP Console.
- [ ] The target GCP project already exists and has billing enabled.
- [ ] You know the GCP project ID.
- [ ] A project administrator has granted the active operator the temporary cleanup permissions listed below.
- [ ] A dedicated GitHub bootstrap service account exists in the project.
- [ ] The bootstrap service account has the required GCP IAM roles.
- [ ] One Workload Identity provider can impersonate the bootstrap service account only from the `bootstrap` workflow on `main`.
- [ ] The `GCP_WIF_PROVIDER` and `GCP_BOOTSTRAP_SERVICE_ACCOUNT` Actions variables are set.
- [ ] The repository is pushed to `main`, so the workflow can be dispatched.

## Google Account and GCP Access

Sign in to the [Google Cloud Console](https://console.cloud.google.com/) with a Google account that can administer the existing project and grant the IAM roles needed for bootstrap. The account can be a personal Google Account or a Google Workspace account supplied by your organization.

The target project must already exist and have a billing account linked. The workflow enables the Cloud Billing API and verifies billing status, but does not create the project or link a billing account. Organization-managed accounts may require administrator approval for project IAM changes.

## Grant the Operator Temporary Cleanup Permissions

The bootstrap service account's roles do not transfer to the Google account that runs `gcloud` or local Terraform. To ensure that the same operator can later destroy the Terraform bucket, remove IAM bindings, and delete the service accounts and Workload Identity resources, grant the active operator these temporary project roles:

- `roles/storage.admin` — destroy the Terraform-managed bucket and delete the state bucket.
- `roles/iam.serviceAccountAdmin` — remove service-account IAM policies and delete the service accounts.
- `roles/iam.workloadIdentityPoolAdmin` — delete the Workload Identity provider and pool.
- `roles/resourcemanager.projectIamAdmin` — remove the project-level role bindings.

Have a project administrator grant the roles to the exact Google user who will perform cleanup. If that is your active Cloud Shell account, confirm its identity first:

```bash
gcloud auth list --filter="status:ACTIVE" --format="value(account)"
```

Then run the following as a project IAM administrator, replacing the email with that account. First inspect and record which of these roles the user already has; do not remove those pre-existing roles later. Do not grant these roles to `github-bootstrap` expecting the operator to inherit them. Remove only roles newly granted for the lab after teardown, as described in [cleanup.md](cleanup.md#6-revoke-temporary-operator-cleanup-roles).

```bash
export PROJECT_ID="<project-id>"
export OPERATOR_EMAIL="<active-gcloud-user-email>"

gcloud projects get-iam-policy "$PROJECT_ID" \
  --flatten="bindings[].members" \
  --filter="bindings.members=user:${OPERATOR_EMAIL}" \
  --format="table(bindings.role)"

for ROLE in \
  roles/storage.admin \
  roles/iam.serviceAccountAdmin \
  roles/iam.workloadIdentityPoolAdmin \
  roles/resourcemanager.projectIamAdmin
do
  gcloud projects add-iam-policy-binding "$PROJECT_ID" \
    --member="user:${OPERATOR_EMAIL}" \
    --role="$ROLE" \
    --quiet
done
```

These are administrative permissions; keep them only as long as needed for this lab cleanup. The optional whole-project deletion path requires project-deletion permission as well and may be restricted by organization policy.

## GCP Project

Use the existing project's ID when dispatching the bootstrap workflow. No manual API-enablement step is needed for Cloud Billing. The workflow enables the API before checking that billing is active:

```bash
gcloud services enable cloudbilling.googleapis.com --project="<project-id>"
```

The bootstrap service account therefore needs the documented `roles/serviceusage.serviceUsageAdmin` role.

Verify billing in GCP Cloud Shell:

```bash
gcloud billing projects describe "<project-id>"
```

The result must contain `billingEnabled: true`.

## Get Project ID

- In the Google Cloud Console, select the existing project.
- Copy its **Project ID** (not the project name); this ID is used when dispatching the bootstrap workflow.

![ProjectID](image-2.png)

## Enable APIs and Create the Bootstrap Service Account

The bootstrap workflow authenticates with Workload Identity Federation; it does not require a service-account key. Create a dedicated bootstrap service account and one Workload Identity pool/provider that both workflows can use. The Terraform service account remains separate and has fewer permissions.

Open **Cloud Shell** from the GCP Console and authorize it. Set the target project and the GitHub repository's exact `owner/repo` name:

![alt text](image-3.png)

```bash
export PROJECT_ID="<project-id>"
export GITHUB_REPOSITORY="<owner/repo>"
export BOOTSTRAP_SA="github-bootstrap@${PROJECT_ID}.iam.gserviceaccount.com"

gcloud config set project "$PROJECT_ID"
gcloud services enable \
  iam.googleapis.com \
  iamcredentials.googleapis.com \
  sts.googleapis.com \
  cloudresourcemanager.googleapis.com \
  --project="$PROJECT_ID"

gcloud iam service-accounts create github-bootstrap \
  --project="$PROJECT_ID" \
  --display-name="GitHub bootstrap"
```

Keep Cloud Shell open; the remaining commands use these variables.

![alt text](image-4.png)

## Grant the Bootstrap Service Account Project Roles

Grant the bootstrap service account these project roles:

- `roles/serviceusage.serviceUsageAdmin`
- `roles/storage.admin`
- `roles/iam.serviceAccountAdmin`
- `roles/resourcemanager.projectIamAdmin`

```bash
for ROLE in \
  roles/serviceusage.serviceUsageAdmin \
  roles/storage.admin \
  roles/iam.serviceAccountAdmin \
  roles/resourcemanager.projectIamAdmin
do
  gcloud projects add-iam-policy-binding "$PROJECT_ID" \
    --member="serviceAccount:${BOOTSTRAP_SA}" \
    --role="$ROLE"
done
```

Verify the service account and role bindings:

```bash
gcloud iam service-accounts describe "$BOOTSTRAP_SA" \
  --project="$PROJECT_ID"

gcloud projects get-iam-policy "$PROJECT_ID" \
  --flatten="bindings[].members" \
  --filter="bindings.members:${BOOTSTRAP_SA}" \
  --format="table(bindings.role)"
```

## Create the Shared Workload Identity Provider

Create one pool and provider for both GitHub workflows. The provider accepts this repository's GitHub tokens so Terraform can authenticate on pull requests; the bootstrap service-account binding below separately restricts its use to the `bootstrap` workflow on `main`.

`gcloud` treats commas as separators in `--attribute-mapping`. The comma inside CEL's `replace('/', '_')` therefore causes the “Bad syntax for dict arg” error. Do not use that comma-separated mapping; use the alternate `~` separator and the mapping below instead:

```bash
gcloud iam workload-identity-pools create github-pool \
  --location="global" \
  --project="$PROJECT_ID" \
  --display-name="GitHub pool"

gcloud iam workload-identity-pools providers create-oidc github-provider \
  --location="global" \
  --workload-identity-pool="github-pool" \
  --project="$PROJECT_ID" \
  --issuer-uri="https://token.actions.githubusercontent.com" \
  --attribute-mapping="^~^google.subject=assertion.sub~attribute.repository=assertion.repository~attribute.bootstrap_identity=assertion.workflow + '_' + assertion.event_name + '_' + (assertion.ref == 'refs/heads/main' ? 'refs_heads_main' : 'other')" \
  --attribute-condition="assertion.repository=='${GITHUB_REPOSITORY}'" \
  --display-name="GitHub provider"
```

If `github-pool` already exists, the pool creation command reports `ALREADY_EXISTS`; reuse the existing pool and continue with provider creation instead of trying to create it again.

Allow only a manual run of the `bootstrap` workflow from `main` to impersonate the bootstrap service account. For `refs/heads/main`, the mapping produces `bootstrap_workflow_dispatch_refs_heads_main`, matching the binding below; other refs map to `other` and cannot match it:

```bash
PROJECT_NUMBER="$(gcloud projects describe "$PROJECT_ID" --format='value(projectNumber)')"

gcloud iam service-accounts add-iam-policy-binding "$BOOTSTRAP_SA" \
  --project="$PROJECT_ID" \
  --role="roles/iam.workloadIdentityUser" \
  --member="principalSet://iam.googleapis.com/projects/${PROJECT_NUMBER}/locations/global/workloadIdentityPools/github-pool/attribute.bootstrap_identity/bootstrap_workflow_dispatch_refs_heads_main"

echo "GCP_WIF_PROVIDER=projects/${PROJECT_NUMBER}/locations/global/workloadIdentityPools/github-pool/providers/github-provider"
echo "GCP_BOOTSTRAP_SERVICE_ACCOUNT=${BOOTSTRAP_SA}"
```

## Configure the GitHub Actions Variables

Add the two printed values as **repository Actions variables** under **Settings > Secrets and variables > Actions > Variables**:

- `GCP_WIF_PROVIDER`
- `GCP_BOOTSTRAP_SERVICE_ACCOUNT`

The bootstrap identity is highly privileged. Keep its `workloadIdentityUser` binding restricted to `bootstrap_workflow_dispatch_refs_heads_main`. The Terraform service account is created by the bootstrap workflow and is authorized separately for the repository's Terraform runs.

## GitHub Repository

Push [.github/workflows/bootstrap.yml](.github/workflows/bootstrap.yml) to `main`; the workflow is manual and is dispatched only from that branch.

## Ready to Run

Open **Actions > bootstrap**, select `main`, and provide:

- **project_id:** existing GCP project ID
- **region:** state-bucket region, such as `europe-west2`

## After Bootstrap: Configure the Terraform Workflow

The bootstrap workflow prepares infrastructure for Terraform; it does **not** create the demo bucket. When bootstrap succeeds, its workflow summary reports the state bucket, Terraform service account, and Workload Identity provider.

Bootstrap creates or enables:

- The Cloud Storage, IAM, IAM Credentials, STS, Cloud Resource Manager, and Cloud Billing APIs.
- The `<project-id>-tfstate` bucket, with versioning, uniform bucket-level access, and public access prevention.
- The `github-terraform@<project-id>.iam.gserviceaccount.com` service account, its project storage role, and the binding that lets this GitHub repository impersonate it.

The final **Print Terraform configuration** step shows the exact backend bucket and variable values used by the Terraform workflow. Configure these two places:

1. In [`backend.tf`](backend.tf), replace the current `bucket` value with the exact state bucket name from the summary (for example, `<project-id>-tfstate`). Keep the existing `prefix` unless you intend to change where Terraform state is stored.
2. In the GitHub repository, open **Settings > Secrets and variables > Actions > Variables**. The shared WIF provider is already configured for bootstrap and is reused by Terraform. Verify the Terraform project ID matches the project supplied to bootstrap, then set or update `GCP_SERVICE_ACCOUNT` to the Terraform service account printed in the summary:

   | Variable | Value |
   | --- | --- |
   | `GCP_SERVICE_ACCOUNT` | The Terraform service account from the summary |

You do **not** need to edit [`.github/workflows/terraform.yml`](.github/workflows/terraform.yml). It already reads `GCP_WIF_PROVIDER` and `GCP_SERVICE_ACCOUNT` for authentication and passes `GCP_PROJECT_ID` to Terraform as `TF_VAR_project_id`.

Once configured, `terraform.yml` can initialize its remote state and authenticate to GCP. Its Terraform apply creates the `<project-id>-demo-bucket`. For the full workflow details, see [README.md](README.md#bootstrap-workflow).

The pipelines are designed to stop when configuration is incomplete:

- `bootstrap.yml` validates that `GCP_PROJECT_ID`, `GCP_WIF_PROVIDER`, and `GCP_BOOTSTRAP_SERVICE_ACCOUNT` exist and match the bootstrap identities, then verifies project access, billing, the shared provider, the bootstrap service account, and the provisioned APIs, bucket, Terraform service account, and IAM bindings.
- `terraform.yml` validates that `GCP_PROJECT_ID`, `GCP_WIF_PROVIDER`, and `GCP_SERVICE_ACCOUNT` exist and match the bootstrap project; it also verifies that `backend.tf` names the `${GCP_PROJECT_ID}-tfstate` bucket and that the authenticated Terraform identity can access a bucket with the required access controls and versioning.
- A missing variable, mismatched resource name, disabled identity, inaccessible project or bucket, or incompatible state-bucket setting causes the relevant workflow to fail rather than continuing to provision or apply resources.

When you have finished the lab, follow the [GCP lab cleanup guide](cleanup.md) to remove the resources created during setup and by the workflows.
