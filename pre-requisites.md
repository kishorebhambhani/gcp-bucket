# Prerequisites for the GCP Bootstrap Workflow

This document lists only what must exist before you run [.github/workflows/bootstrap.yml](.github/workflows/bootstrap.yml). Implementation details, resource names, IAM requirements, and verification are in [README.md](README.md).

## Checklist

- [ ] You have a Google account and can sign in to the GCP Console.
- [ ] A billing account exists and you can link it to projects.
- [ ] The target GCP project exists.
- [ ] Billing is enabled for the target project.
- [ ] You know the GCP project ID.
- [ ] A dedicated GitHub bootstrap service account exists in the project.
- [ ] The bootstrap service account has the required GCP IAM roles.
- [ ] One Workload Identity provider can impersonate the bootstrap service account only from the `bootstrap` workflow on `main`.
- [ ] The `GCP_WIF_PROVIDER` and `GCP_BOOTSTRAP_SERVICE_ACCOUNT` Actions variables are set.
- [ ] The repository is pushed to `main`, so the workflow can be dispatched.

## Google Account, Billing, and Sign-In

Sign in to the [Google Cloud Console](https://console.cloud.google.com/) with a Google account that can create or administer projects. The account can be a personal Google Account or a Google Workspace account supplied by your organization.

If you do not already have a Google account:

1. Open [Create a Google Account](https://accounts.google.com/signup).
2. Enter the required account information and complete verification.
3. Open the [Google Cloud Console](https://console.cloud.google.com/) and sign in.
4. Accept the Google Cloud terms when prompted.

Set up a Google Cloud billing account when prompted or from **Billing > Account management**. A billing account is shared with projects; not every GCP project must have billing enabled. Only projects that create chargeable resources need a billing account linked.

The account must have permission to enable billing and grant the IAM roles needed for bootstrap. Organization-managed accounts may require administrator approval.

The workflow does not create a Google account.

## GCP Project

Create the project and link a billing account before running the workflow. The workflow does not create the GCP project or enable billing for it.

No manual API-enablement step is needed for Cloud Billing. The bootstrap workflow runs this command automatically before checking the project's billing status:

```bash
gcloud services enable cloudbilling.googleapis.com --project="<project-id>"
```

The bootstrap service account therefore needs the documented `roles/serviceusage.serviceUsageAdmin` role.

Verify billing in GCP Cloud Shell:

```bash
gcloud billing projects describe "<project-id>"
```

The result must contain `billingEnabled: true`.

![Create New Project](image-1.png)
![Fill New Project Details](image.png)

## Get Project ID

- Go to 'MY Fisrt Project' and select your project created in earlier step to see project ID. If project not visible, refresh the browser.
- CLick on the project to see projectID and copy the ID. it will be used in later steps.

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

After the workflow succeeds, follow the post-bootstrap configuration in [README.md](README.md#bootstrap-workflow).

When you have finished the lab, follow the [GCP lab cleanup guide](cleanup.md) to remove the resources created during setup and by the workflows.
