# GCP Lab Cleanup

This lab is designed to run in a dedicated GCP project. Finish the lab by deleting that project. Project deletion removes the lab's buckets, Terraform state, service accounts, Workload Identity pool and provider, APIs, and IAM bindings in one operation.

Use this guide only for the dedicated lab project. Do not delete a shared project or a project that contains resources unrelated to the lab.

## 1. Stop further workflow runs

In the GitHub repository:

1. Stop running or scheduled workflows.
2. Open **Settings > Secrets and variables > Actions > Variables**.
3. Delete these lab variables:
   - `GCP_PROJECT_ID`
   - `GCP_WIF_PROVIDER`
   - `GCP_BOOTSTRAP_SERVICE_ACCOUNT`
   - `GCP_SERVICE_ACCOUNT`

Removing the variables prevents the workflows from being run or restarted with lab credentials after teardown.

## 2. Confirm the project

Open GCP Cloud Shell and verify the active account and project:

```bash
export PROJECT_ID="<project-id>"

gcloud auth list --filter="status:ACTIVE" --format="value(account)"
gcloud config set project "$PROJECT_ID"
gcloud projects describe "$PROJECT_ID" --format="value(projectId,projectNumber)"
```

Use the exact project ID. If this account did not create the project and is not a project Owner or administrator, ask the project administrator to perform deletion.

## 3. Delete the dedicated lab project

Run:

```bash
gcloud projects delete "$PROJECT_ID"
```

Confirm the project ID in the prompt. Google enters the project into a pending-deletion period before permanent deletion. The project, its resources, IAM bindings, and service accounts remain subject to recovery until final deletion; cancel project deletion if teardown was started unintentionally.

No separate `terraform destroy`, state-bucket deletion, service-account deletion, Workload Identity deletion, or IAM-binding cleanup is required after project deletion.

The billing account is not deleted. Review any billing associated with the project and its resource usage before deleting it. API enablement and project configuration do not normally add standalone charges, but enabled services or resources can incur cost.

## Optional: clean a project that must remain

Use this section only when the project is shared or must remain. Deleting it would remove unrelated resources.

### Stop workflows and save existing IAM state

Stop workflow runs and remove the GitHub Actions variables. If the project or resources may be shared, record existing IAM bindings before changing them:

```bash
gcloud projects get-iam-policy "$PROJECT_ID" \
  --flatten="bindings[].members" \
  --format="table(bindings.role,bindings.members)"
```

Do not remove an IAM binding that existed before this lab or is shared with another workload.

### Destroy the Terraform-managed bucket

From the repository, with Terraform and Google Cloud credentials configured:

```bash
terraform destroy
```

Review the plan and confirm destruction. The learning bucket uses `force_destroy = true` so Terraform can remove its objects and object versions. Do not reuse that setting for data that must be retained.

### Delete the Terraform state bucket

Only after Terraform has removed its managed resources:

```bash
gcloud storage rm --all-versions --recursive "gs://${PROJECT_ID}-tfstate"
gcloud storage buckets delete "gs://${PROJECT_ID}-tfstate" --quiet
```

### Remove Workload Identity bindings

Determine the project number and repository:

```bash
export GITHUB_REPOSITORY="<owner/repo>"
PROJECT_NUMBER="$(gcloud projects describe "$PROJECT_ID" --format='value(projectNumber)')"

REPOSITORY_MEMBER="principalSet://iam.googleapis.com/projects/${PROJECT_NUMBER}/locations/global/workloadIdentityPools/github-pool/attribute.repository/${GITHUB_REPOSITORY}"
BOOTSTRAP_MEMBER="principalSet://iam.googleapis.com/projects/${PROJECT_NUMBER}/locations/global/workloadIdentityPools/github-pool/attribute.bootstrap_identity/bootstrap_workflow_dispatch_refs_heads_main"
```

Remove only bindings added by this lab:

```bash
gcloud iam service-accounts remove-iam-policy-binding \
  "github-terraform@${PROJECT_ID}.iam.gserviceaccount.com" \
  --project="$PROJECT_ID" \
  --role="roles/iam.workloadIdentityUser" \
  --member="$REPOSITORY_MEMBER" \
  --quiet

gcloud iam service-accounts remove-iam-policy-binding \
  "github-bootstrap@${PROJECT_ID}.iam.gserviceaccount.com" \
  --project="$PROJECT_ID" \
  --role="roles/iam.workloadIdentityUser" \
  --member="$BOOTSTRAP_MEMBER" \
  --quiet
```

If a binding is absent, verify the exact policy first rather than assuming the command succeeded.

### Remove provider and pool

Delete the provider and pool only if this lab created them and no other workload uses them:

```bash
gcloud iam workload-identity-pools providers delete github-provider \
  --location="global" \
  --workload-identity-pool="github-pool" \
  --project="$PROJECT_ID" \
  --quiet

gcloud iam workload-identity-pools delete github-pool \
  --location="global" \
  --project="$PROJECT_ID" \
  --quiet
```

Workload Identity pools can have a recovery period after deletion. Do not recreate the pool with the same ID while that recovery period applies.

### Remove project IAM bindings and service accounts

Remove only the bootstrap and Terraform service-account bindings created for this lab:

```bash
for ROLE in \
  roles/serviceusage.serviceUsageAdmin \
  roles/storage.admin \
  roles/iam.serviceAccountAdmin \
  roles/resourcemanager.projectIamAdmin
do
  gcloud projects remove-iam-policy-binding "$PROJECT_ID" \
    --member="serviceAccount:github-bootstrap@${PROJECT_ID}.iam.gserviceaccount.com" \
    --role="$ROLE" \
    --quiet
done

gcloud projects remove-iam-policy-binding "$PROJECT_ID" \
  --member="serviceAccount:github-terraform@${PROJECT_ID}.iam.gserviceaccount.com" \
  --role="roles/storage.admin" \
  --quiet

gcloud iam service-accounts delete \
  "github-terraform@${PROJECT_ID}.iam.gserviceaccount.com" \
  --project="$PROJECT_ID" \
  --quiet

gcloud iam service-accounts delete \
  "github-bootstrap@${PROJECT_ID}.iam.gserviceaccount.com" \
  --project="$PROJECT_ID" \
  --quiet
```

Confirm each binding and service account is lab-owned before removal.

### Remove manually granted operator roles

This step applies only if a project administrator separately granted cleanup roles to a different Google account. Skip it if the project Owner used the account for cleanup. Remove only roles that were newly granted for the lab:

```bash
export OPERATOR_EMAIL="<active-gcloud-user-email>"

for ROLE in \
  roles/storage.admin \
  roles/iam.serviceAccountAdmin \
  roles/iam.workloadIdentityPoolAdmin \
  roles/resourcemanager.projectIamAdmin
do
  gcloud projects remove-iam-policy-binding "$PROJECT_ID" \
    --member="user:${OPERATOR_EMAIL}" \
    --role="$ROLE" \
    --quiet
done
```

Before running this block, remove any preexisting or shared role from the list.
