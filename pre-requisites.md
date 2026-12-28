# Prerequisites for the GCP Bootstrap Workflow

This document lists what must exist before you run [.github/workflows/bootstrap.yml](.github/workflows/bootstrap.yml) and what to configure afterward.

## Checklist

- [ ] You have a Google account and can sign in to the GCP Console.
- [ ] You have opened and authorized GCP Cloud Shell from the GCP Console.
- [ ] A dedicated GCP project has been created or selected and has billing enabled.
- [ ] You know the GCP project ID.
- [ ] The student account is a project Owner and can delete the dedicated lab project.
- [ ] The `GCP_PROJECT_ID` Actions variable is set.
- [ ] A dedicated GitHub bootstrap service account exists in the project.
- [ ] The bootstrap service account has the required GCP IAM roles.
- [ ] One Workload Identity provider can impersonate the bootstrap service account only from the `bootstrap` workflow on `main`.
- [ ] The `GCP_WIF_PROVIDER` and `GCP_BOOTSTRAP_SERVICE_ACCOUNT` Actions variables are set.
- [ ] The repository is pushed to `main`, so the workflow can be dispatched.
- [ ] The production environment exists and has a required reviewer.

Follow the sections in this order: confirm account and project access, record the project ID and billing status, create the bootstrap identities and provider in Cloud Shell, configure GitHub Actions variables, and then dispatch the workflow.

## Google Account and GCP Access

Sign in to the [Google Cloud Console](https://console.cloud.google.com/) with a Google account that can create or administer the dedicated lab project and grant the IAM roles needed for bootstrap. The account can be a personal Google Account or a Google Workspace account supplied by your organization.

## Create or Select the GCP Project

If the lab does not already provide a project, create a dedicated GCP project. In the Google Cloud Console:

1. Open the project selector at the top of the Console.
2. Select **New project**.
3. Enter a project name and, if required, select the parent organization or folder.
4. Create the project and wait for it to become active.

If a project already exists, use it instead of creating another project.

![Create or select a GCP project](image-1.png)

For a new project, enter the project name and select the billing account and resource location shown by the Console:

![Create a new GCP project with billing](image.png)

After creating or selecting the project, link an enabled billing account to it. This step requires billing permission and can require administrator approval. The workflow does not create or link the project billing account.

The target project must already exist and have a billing account linked. The workflow enables the Cloud Billing API and verifies billing status, but does not create the project or link a billing account. Organization-managed accounts may require administrator approval for project IAM changes.

## Command Environment

Run all `gcloud` commands in this document from **GCP Cloud Shell**. Before running any command, open [Google Cloud Shell](https://cloud.google.com/shell) from the Google Cloud Console and authorize it with the same Google account that has the required project access. Do not run these commands in a local terminal unless the document explicitly instructs you to configure local credentials.

When a command uses the active account, confirm the active identity in Cloud Shell:

```bash
gcloud auth list --filter="status:ACTIVE" --format="value(account)"
```

## Get Project ID

- In the Google Cloud Console, select the dedicated lab project.
- Copy its **Project ID** (not the project name); this ID is used when dispatching the bootstrap workflow.

![ProjectID](image-2.png)

Add it to the GitHub repository as the `GCP_PROJECT_ID` Actions variable. The workflow will fail if this variable is missing or if it does not match the configured Workload Identity provider and bootstrap service account.

Set the project ID once in Cloud Shell and reuse it throughout this guide:

```bash
export PROJECT_ID="<project-id>"
gcloud config set project "$PROJECT_ID"
```

## GCP Project

Use the dedicated lab project's ID for setup and for the workflow. Copying the ID into `PROJECT_ID` keeps the commands consistent. No manual API-enablement step is needed for Cloud Billing. The workflow enables the API before checking that billing is active:

```bash
gcloud services enable cloudbilling.googleapis.com --project="$PROJECT_ID"
```

The bootstrap service account therefore needs the documented `roles/serviceusage.serviceUsageAdmin` role.

Verify billing in GCP Cloud Shell:

```bash
gcloud billing projects describe "$PROJECT_ID"
```

The result must contain `billingEnabled: true`.

## Enable APIs and Create the Bootstrap Service Account

The bootstrap workflow authenticates with Workload Identity Federation; it does not require a service-account key. Create a dedicated bootstrap service account and one Workload Identity pool/provider that both workflows can use. The Terraform service account remains separate and has fewer permissions.

Continue in the Cloud Shell session opened earlier. Set the target project and the GitHub repository's exact `owner/repo` name:

![alt text](image-3.png)

```bash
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

Add all required project values as **repository Actions variables** under **Settings > Secrets and variables > Actions > Variables**:

- `GCP_PROJECT_ID`: the dedicated lab project ID
- `GCP_WIF_PROVIDER`
- `GCP_BOOTSTRAP_SERVICE_ACCOUNT`

The bootstrap identity is highly privileged. Keep its `workloadIdentityUser` binding restricted to `bootstrap_workflow_dispatch_refs_heads_main`. The Terraform service account is created by the bootstrap workflow and is authorized separately for the repository's Terraform runs.

## GitHub Repository

Push [.github/workflows/bootstrap.yml](.github/workflows/bootstrap.yml) to `main`; the workflow is manual and is dispatched only from that branch.

## Ready to Run

Bootstrap is safe to rerun after a partial failure. It creates the state bucket and Terraform service account if they do not exist, reapplies the required bucket settings and IAM bindings, and does not delete bucket data. Before dispatch, verify that an existing `<project-id>-tfstate` bucket belongs to the intended project and that you are comfortable retaining its contents; Terraform state in that bucket is preserved.

Open **Actions > bootstrap**, select `main`, and provide only the workflow input:

- **region:** state-bucket region, such as `europe-west2`

After you dispatch the run, it waits in production for your approval. Approve it once you have checked the inputs.

## After Bootstrap: Configure the Terraform Workflow

The bootstrap workflow prepares infrastructure for Terraform; it does **not** create the demo bucket. When bootstrap succeeds, its workflow summary reports the state bucket, Terraform service account, and Workload Identity provider.

Bootstrap creates or enables:

- The Cloud Storage, IAM, IAM Credentials, STS, Cloud Resource Manager, and Cloud Billing APIs.
- The `<project-id>-tfstate` bucket, with versioning, uniform bucket-level access, and public access prevention.
- The `github-terraform@<project-id>.iam.gserviceaccount.com` service account, its custom project role (bucket management only), object access on the state bucket, and the binding that lets this GitHub repository impersonate it.

If a previous bootstrap attempt created the bucket or service account but failed validation, rerun the workflow after correcting the reported issue. The workflow reuses those resources, applies and confirms the required bucket settings through the Cloud Storage API, reapplies IAM bindings, and preserves existing bucket objects.

The final **Print Terraform configuration** step shows the exact state bucket and variable values used by the Terraform workflow. Configure this repository setting:

1. In the GitHub repository, open **Settings > Secrets and variables > Actions > Variables**. The shared WIF provider is already configured for bootstrap and is reused by Terraform. Verify the Terraform project ID matches the project supplied to bootstrap, then set or update `GCP_SERVICE_ACCOUNT` to the Terraform service account printed in the summary:

   | Variable | Value |
   | --- | --- |
   | `GCP_SERVICE_ACCOUNT` | The Terraform service account from the summary |

You do **not** need to edit [`backend.tf`](backend.tf) or [`.github/workflows/terraform.yml`](.github/workflows/terraform.yml). Terraform derives the state bucket name (`<project-id>-tfstate`) from `GCP_PROJECT_ID` when initializing the backend. The bucket itself must already have been created by bootstrap.

Once configured, `terraform.yml` can initialize its remote state and authenticate to GCP. Its Terraform apply creates the `<project-id>-demo-bucket`. For the full workflow details, see [README.md](README.md#bootstrap-workflow).

The pipelines are designed to stop when configuration is incomplete:

- `bootstrap.yml` validates that `GCP_PROJECT_ID`, `GCP_WIF_PROVIDER`, and `GCP_BOOTSTRAP_SERVICE_ACCOUNT` exist and match the bootstrap identities, then verifies project access, billing, the shared provider, the bootstrap service account, and the provisioned APIs, bucket, Terraform service account, and IAM bindings.
- `terraform.yml` validates that `GCP_PROJECT_ID`, `GCP_WIF_PROVIDER`, and `GCP_SERVICE_ACCOUNT` exist and match the bootstrap project; it also verifies that the authenticated Terraform identity can access the `${GCP_PROJECT_ID}-tfstate` bucket with the required access controls and versioning.
- A missing variable, mismatched resource name, disabled identity, inaccessible project or bucket, or incompatible state-bucket setting causes the relevant workflow to fail rather than continuing to provision or apply resources.

When you have finished the lab, follow the [GCP lab cleanup guide](cleanup.md).

- If the project was created only for this lab and you will not reuse it, delete the project; individual resource cleanup is unnecessary.
- If the project must remain, use the individual cleanup steps to remove the lab resources and then remove the repository Actions variables.
