# GCP Lab Cleanup

Use this guide when you have finished the lab and want to remove the resources it created. These commands assume the project was used only for this lab. If a resource or IAM role was already present or is shared with another workload, verify ownership before deleting it.

Set the project and repository in Cloud Shell:

```bash
export PROJECT_ID="<project-id>"
export GITHUB_REPOSITORY="<owner/repo>"
gcloud config set project "$PROJECT_ID"
```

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
gcloud storage rm --all-versions --recursive "gs://${PROJECT_ID}-tfstate"
gcloud storage buckets delete "gs://${PROJECT_ID}-tfstate" --quiet
```

### 4. Remove Workload Identity bindings, providers, and pool

Both workflows use `github-provider` in `github-pool`. Remove the service-account bindings, then the provider and pool:

```bash
PROJECT_NUMBER="$(gcloud projects describe "$PROJECT_ID" --format='value(projectNumber)')"
REPOSITORY_MEMBER="principalSet://iam.googleapis.com/projects/${PROJECT_NUMBER}/locations/global/workloadIdentityPools/github-pool/attribute.repository/${GITHUB_REPOSITORY}"
BOOTSTRAP_MEMBER="principalSet://iam.googleapis.com/projects/${PROJECT_NUMBER}/locations/global/workloadIdentityPools/github-pool/attribute.bootstrap_identity/bootstrap_workflow_dispatch_refs_heads_main"

gcloud iam service-accounts remove-iam-policy-binding \
  "github-terraform@${PROJECT_ID}.iam.gserviceaccount.com" \
  --project="$PROJECT_ID" \
  --role="roles/iam.workloadIdentityUser" \
  --member="$REPOSITORY_MEMBER"

gcloud iam service-accounts remove-iam-policy-binding \
  "github-bootstrap@${PROJECT_ID}.iam.gserviceaccount.com" \
  --project="$PROJECT_ID" \
  --role="roles/iam.workloadIdentityUser" \
  --member="$BOOTSTRAP_MEMBER"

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

If a resource was not created in your setup, skip its corresponding command. Do not delete the pool if it is used by any other provider or workload.

Workload Identity pools are soft-deleted, not immediately hard-deleted. A deleted pool ID cannot be recreated during its recovery period. To rerun the setup in the same project, keep the pool and recreate only the provider; if you already deleted the pool, undelete it instead.

### 5. Remove project roles and service accounts

The bootstrap service account was granted project roles during setup. The Terraform service account was granted `roles/storage.admin` by the bootstrap workflow. Remove those bindings only if they were added for this lab and are not shared:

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

Skip the commands for service accounts or bindings that were not created for this lab. Deleting the service accounts removes their own IAM policies.

### 6. Remove GitHub Actions configuration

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
