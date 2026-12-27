# GCP Lab Cleanup

Use this guide when you have finished the lab and want to remove the resources it created. These commands assume the project was used only for this lab. If a resource or IAM role was already present or is shared with another workload, verify ownership before deleting it.

Set the project and repository in Cloud Shell:

```bash
export PROJECT_ID="<project-id>"
export GITHUB_REPOSITORY="<owner/repo>"
gcloud config set project "$PROJECT_ID"
```

Use the exact project ID and case-sensitive GitHub `owner/repo` value configured during setup. Confirm the active account and project before proceeding:

```bash
gcloud auth list --filter="status:ACTIVE" --format="value(account)"
gcloud config get-value project
gcloud projects describe "$PROJECT_ID" --format="value(projectId,projectNumber)"
```

The IAM roles granted to `github-bootstrap` do not apply to this active `gcloud` account. Before cleanup, ensure the active account has the temporary cleanup roles described in [pre-requisites.md](pre-requisites.md#grant-the-operator-temporary-cleanup-permissions). Use Cloud Shell's user credentials for the `gcloud` commands and configure Application Default Credentials for local Terraform:

```bash
gcloud auth application-default login
```

If you cannot grant these roles yourself, ask a project administrator to grant them to the exact active account. Keep them until teardown is complete.

## Remove Resources Individually

### 1. Stop further workflow runs

Do not dispatch the bootstrap or Terraform workflow while cleaning up. If the repository will remain in use, keep it enabled and remove the Actions variables after teardown.

### 2. Destroy the Terraform-managed bucket

Destroy the demo bucket while the Terraform state bucket still exists. Run this from the repository with Terraform and Google Cloud credentials configured for the project:

```bash
terraform destroy
```

Review the plan and confirm before approving the destroy. The Terraform bucket has object versioning enabled and `force_destroy` set for this learning project, so Terraform can delete its objects and object versions. Do not use this setting for data that needs to be retained.

### 3. Delete the Terraform state bucket

Only do this after Terraform has finished destroying its managed resources. This permanently deletes the Terraform state and every object version in the bucket:

```bash
set -euo pipefail

gcloud storage rm --all-versions --recursive "gs://${PROJECT_ID}-tfstate"
gcloud storage buckets delete "gs://${PROJECT_ID}-tfstate" --quiet
```

### 4. Remove Workload Identity bindings, provider, and pool

Both workflows use `github-provider` in `github-pool`. Remove the service-account bindings, then the provider and pool:

```bash
set -euo pipefail

PROJECT_NUMBER="$(gcloud projects describe "$PROJECT_ID" --format='value(projectNumber)')"
REPOSITORY_MEMBER="principalSet://iam.googleapis.com/projects/${PROJECT_NUMBER}/locations/global/workloadIdentityPools/github-pool/attribute.repository/${GITHUB_REPOSITORY}"
BOOTSTRAP_MEMBER="principalSet://iam.googleapis.com/projects/${PROJECT_NUMBER}/locations/global/workloadIdentityPools/github-pool/attribute.bootstrap_identity/bootstrap_workflow_dispatch_refs_heads_main"

gcloud iam service-accounts describe "github-terraform@${PROJECT_ID}.iam.gserviceaccount.com" --project="$PROJECT_ID"
gcloud iam service-accounts describe "github-bootstrap@${PROJECT_ID}.iam.gserviceaccount.com" --project="$PROJECT_ID"

gcloud iam service-accounts get-iam-policy "github-terraform@${PROJECT_ID}.iam.gserviceaccount.com" \
  --project="$PROJECT_ID" \
  --flatten="bindings[].members" \
  --format="table(bindings.role,bindings.members,bindings.condition.expression)"

gcloud iam service-accounts get-iam-policy "github-bootstrap@${PROJECT_ID}.iam.gserviceaccount.com" \
  --project="$PROJECT_ID" \
  --flatten="bindings[].members" \
  --format="table(bindings.role,bindings.members,bindings.condition.expression)"

gcloud projects get-iam-policy "$PROJECT_ID" \
  --flatten="bindings[].members" \
  --filter="bindings.members:github-bootstrap@${PROJECT_ID}.iam.gserviceaccount.com OR bindings.members:github-terraform@${PROJECT_ID}.iam.gserviceaccount.com" \
  --format="table(bindings.role,bindings.members,bindings.condition.expression)"

gcloud iam workload-identity-pools describe github-pool --location="global" --project="$PROJECT_ID"
gcloud iam workload-identity-pools providers describe github-provider \
  --location="global" \
  --workload-identity-pool="github-pool" \
  --project="$PROJECT_ID"
```

Check the output before removing bindings. Confirm the project ID and project number, the exact service-account email, `roles/iam.workloadIdentityUser`, and the complete member string. `GITHUB_REPOSITORY` is case-sensitive: it must exactly match the GitHub `owner/repo` value used during setup. The Terraform member ends in `attribute.repository/<owner/repo>`; the bootstrap member ends in `attribute.bootstrap_identity/bootstrap_workflow_dispatch_refs_heads_main`. The setup creates these bindings without conditions. If a binding has a condition, inspect it and do not treat a failed unconditional removal as proof that it is absent.

Use the following checks to remove only bindings that the policy confirms exist. A `get-iam-policy` failure is surfaced; only an empty exact role/member result is skipped.

```bash
set -euo pipefail

remove_sa_binding_if_present() {
  local service_account="$1" role="$2" member="$3" matches
  matches="$(gcloud iam service-accounts get-iam-policy "$service_account" \
    --project="$PROJECT_ID" \
    --flatten="bindings[].members" \
    --filter="bindings.role=${role} AND bindings.members=${member}" \
    --format="value(bindings.members)")" || return 1
  if [[ -n "$matches" ]]; then
    gcloud iam service-accounts remove-iam-policy-binding "$service_account" \
      --project="$PROJECT_ID" \
      --role="$role" \
      --member="$member" \
      --condition=None \
      --quiet
  else
    printf 'Confirmed absent; skipping service-account binding: %s %s %s\n' "$service_account" "$role" "$member"
  fi
}

remove_sa_binding_if_present \
  "github-terraform@${PROJECT_ID}.iam.gserviceaccount.com" \
  "roles/iam.workloadIdentityUser" \
  "$REPOSITORY_MEMBER"
remove_sa_binding_if_present \
  "github-bootstrap@${PROJECT_ID}.iam.gserviceaccount.com" \
  "roles/iam.workloadIdentityUser" \
  "$BOOTSTRAP_MEMBER"
```

Delete the provider and pool only if the preceding `describe` commands confirmed they exist. Do not delete a pool used by any other provider or workload:

```bash
set -euo pipefail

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

Workload Identity pools are soft-deleted, not immediately hard-deleted. A deleted pool ID cannot be recreated during its recovery period. To rerun the setup in the same project, keep the pool and recreate only the provider; if you already deleted the pool, undelete it instead.

### 5. Remove project roles and service accounts

The bootstrap service account was granted project roles during setup. The Terraform service account was granted `roles/storage.admin` by the bootstrap workflow. Remove those bindings only if they were added for this lab and are not shared:

```bash
set -euo pipefail

remove_project_binding_if_present() {
  local member="$1" role="$2" matches
  matches="$(gcloud projects get-iam-policy "$PROJECT_ID" \
    --flatten="bindings[].members" \
    --filter="bindings.role=${role} AND bindings.members=${member}" \
    --format="value(bindings.members)")" || return 1
  if [[ -n "$matches" ]]; then
    gcloud projects remove-iam-policy-binding "$PROJECT_ID" \
      --member="$member" \
      --role="$role" \
      --condition=None \
      --quiet
  else
    printf 'Confirmed absent; skipping project binding: %s %s\n' "$member" "$role"
  fi
}

for ROLE in \
  roles/serviceusage.serviceUsageAdmin \
  roles/storage.admin \
  roles/iam.serviceAccountAdmin \
  roles/resourcemanager.projectIamAdmin
do
  remove_project_binding_if_present \
    "serviceAccount:github-bootstrap@${PROJECT_ID}.iam.gserviceaccount.com" "$ROLE"
done

remove_project_binding_if_present \
  "serviceAccount:github-terraform@${PROJECT_ID}.iam.gserviceaccount.com" \
  "roles/storage.admin"

gcloud iam service-accounts delete \
  "github-terraform@${PROJECT_ID}.iam.gserviceaccount.com" \
  --project="$PROJECT_ID" \
  --quiet

gcloud iam service-accounts delete \
  "github-bootstrap@${PROJECT_ID}.iam.gserviceaccount.com" \
  --project="$PROJECT_ID" \
  --quiet
```

The policy checks above skip only bindings confirmed absent. If a binding is present with an unexpected condition, the `--condition=None` removal fails visibly; review the policy and remove only the exact lab-created binding. Confirm a service account exists before deleting it. Deleting service accounts removes their own IAM policies.

### 6. Revoke temporary operator cleanup roles

If you added cleanup roles to your user for this lab, remove only the roles that were not already present before setup. Do not remove an existing or shared role binding. Set the exact user email that received the temporary roles:

```bash
set -euo pipefail

export OPERATOR_EMAIL="<active-gcloud-user-email>"

OPERATOR_ROLES_ADDED=(
  roles/storage.admin
  roles/iam.serviceAccountAdmin
  roles/iam.workloadIdentityPoolAdmin
  roles/resourcemanager.projectIamAdmin
)

for ROLE in "${OPERATOR_ROLES_ADDED[@]}"; do
  remove_project_binding_if_present "user:${OPERATOR_EMAIL}" "$ROLE"
done
```

Before running this block, remove from `OPERATOR_ROLES_ADDED` any roles that were already present before the lab. Keep any role you need for other project work. This revocation is last because the project IAM permissions are needed to remove the other lab bindings.

### 7. Remove GitHub Actions configuration

In **Settings > Secrets and variables > Actions**, delete the variables created for this project:

- `GCP_WIF_PROVIDER`
- `GCP_BOOTSTRAP_SERVICE_ACCOUNT`
- `GCP_PROJECT_ID`
- `GCP_SERVICE_ACCOUNT`

If you created any service-account keys separately, delete only the unused keys belonging to these lab service accounts. The documented setup uses Workload Identity Federation and does not create keys.

## Optional: Delete a Dedicated Lab Project

If this project was created solely for the lab and you want to remove everything in it, deleting the project is an alternative to the individual steps above. This is irreversible after Google's recovery period; confirm the project ID and ensure it contains no data or resources you need.

```bash
gcloud projects delete "$PROJECT_ID"
```

Project deletion enters a 30-day pending-deletion period. Billing-account configuration is separate and is not deleted by this command. If the project is shared, do not delete it; use the individual cleanup steps and leave shared APIs enabled as needed.

Enabling APIs does not itself incur charges. Avoid disabling APIs in a shared project; disable them only if you know no remaining workload depends on them.
