# GCP Lab Cleanup

This lab uses a dedicated GCP project. To remove all GCP resources created for the lab, delete that project. Project deletion also removes any other resources in the same project, so use this procedure only if the project contains nothing you need to keep.

## 1. Remove the GitHub Actions variables

These variables are stored in GitHub, not GCP, so deleting the project does not remove them. In the repository, open **Settings > Secrets and variables > Actions > Variables** and delete:

- `GCP_PROJECT_ID`
- `GCP_WIF_PROVIDER`
- `GCP_BOOTSTRAP_SERVICE_ACCOUNT`
- `GCP_SERVICE_ACCOUNT`

Removing the variables prevents future workflow runs from authenticating with these settings.

## 2. Confirm and delete the project

Open GCP Cloud Shell and verify the active account and project ID before deleting:

```bash
export PROJECT_ID="<project-id>"

gcloud auth list --filter="status:ACTIVE" --format="value(account)"
gcloud config set project "$PROJECT_ID"
gcloud projects describe "$PROJECT_ID" --format="value(projectId,projectNumber)"
```

If this account is not a project Owner or administrator, ask the project administrator to perform the deletion. Then run:

```bash
gcloud projects delete "$PROJECT_ID"
```

Confirm the project ID in the prompt. Google places the project in a pending-deletion period before permanent deletion. Until deletion is final, the project and its resources may be recoverable; cancel the deletion if it was started unintentionally.

No separate `terraform destroy`, state-bucket deletion, service-account deletion, Workload Identity deletion, or IAM-binding cleanup is needed. The project deletion removes those GCP resources together. It does not delete the GitHub repository or its workflow files.

The billing account is not deleted. Review any billing associated with the project and its resource usage. API enablement and project configuration do not normally add standalone charges, but enabled services or resources can incur costs.
