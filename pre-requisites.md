# Prerequisites for the GCP Bucket Terraform Pipeline

This guide covers everything that must exist in Google Cloud and GitHub **before** the Terraform pipeline in this repository can create a bucket. Each step explains what it does, why it is required, how to do it, and how to verify it.

Return to the [README](README.md) for the Terraform code and day-to-day usage.

## When do I need this?

| Situation | Do you need this guide? |
| --- | --- |
| First time using this repo with a GCP project | Yes, complete every step |
| Adding another bucket (or other resource) in the same project | No, just add Terraform code and push (new resource types may need an extra API or role, see [Extending later](#extending-later)) |
| New GCP project (for example separate dev and prod) | Yes, repeat Steps 1 to 8 for that project |
| New or renamed GitHub repository | Repeat Steps 6 to 8 (the WIF trust is tied to the exact repo name) |

## Summary checklist

- [ ] 1. GCP project exists, billing is linked, and you know the **project ID** and **project number**
- [ ] 2. Tools available (Cloud Shell, or `gcloud` and Terraform locally)
- [ ] 3. Required APIs enabled on the project
- [ ] 4. Terraform state bucket created, with versioning
- [ ] 5. Service account created and granted a storage role
- [ ] 6. Workload Identity pool and provider created, restricted to your repository
- [ ] 7. Service account allows your repository to impersonate it
- [ ] 8. GitHub repository (SHA-1) has the three Actions variables
- [ ] 9. `backend.tf` and the workflow file are configured correctly
- [ ] 10. Final verification passed

## How the pieces fit together

```mermaid
flowchart LR
    GH["GitHub Actions run"] -->|"1. presents OIDC token"| STS["Security Token Service"]
    STS -->|"2. checks provider and attribute condition"| WIF["Workload Identity pool and provider"]
    STS -->|"3. issues federated token"| IAMC["IAM Credentials API"]
    IAMC -->|"4. short-lived token for"| SA["Service account"]
    SA -->|"5. storage role"| GCS["Cloud Storage"]
    TF["Terraform"] --> STATE["State bucket"]
    TF --> DEMO["Managed bucket"]
```

In short: GitHub proves who it is with a short-lived OIDC token, GCP checks that the token comes from **your** repository, and the pipeline then acts as a service account. No long-lived keys are stored anywhere.

Azure equivalent: a service connection using workload identity federation, with Terraform state in a storage account.

## Who can do the setup

The person running these steps needs, on the project:

- **Owner** (simplest), or enough roles to enable APIs, create service accounts, manage IAM policy, create Workload Identity pools, and create buckets.
- If your Google account belongs to an organization, **organization policies** may restrict things such as service account creation or public access. If a command fails with a policy error, ask your organization administrator.

---

## Step 1: Project and billing

**What:** Create a Google Cloud project and link it to a billing account. Note its **project ID** (globally unique, for example `my-project-518122`) and **project number** (a numeric ID).

**Why:**

- The project is the boundary for resources, IAM, quotas and billing (the Azure subscription equivalent).
- Creating buckets and most other resources fails if billing is not linked.
- The project **ID** (not the display name) is used in Terraform, `gcloud` and GitHub variables. The two often differ because GCP appends numbers to make the ID unique.
- The project **number** is used to build the Workload Identity principal in Step 7.

**How:**

1. Go to https://console.cloud.google.com and sign in.
2. Project picker (top bar) > **New Project**, pick a name, and note the generated **Project ID**.
3. Link billing: **Billing > Account management**, or when prompted. Free-trial accounts need billing details.

**Verify:**

```bash
gcloud projects list
gcloud billing projects describe <project-id>     # expect billingEnabled: true
```

---

## Step 2: Tools

**What:** Use Cloud Shell (the `>_` icon in the console), which has `gcloud` and Terraform preinstalled. Alternatively install them locally.

**Why:** All bootstrap commands below use `gcloud`. Terraform is needed only if you plan to run it locally as well as in the pipeline.

**How (local install):** Install the Google Cloud CLI and Terraform 1.5 or later, then run `gcloud auth login`.

**Set shell variables.** Cloud Shell variables are lost when the session restarts, so re-run this block each session:

```bash
export PROJECT_ID="<your-project-id>"
export REGION="europe-west2"
export GITHUB_REPO="<github-owner>/<repo-name>"     # case-sensitive, exactly as in the repo URL

gcloud config set project $PROJECT_ID
export PROJECT_NUMBER=$(gcloud projects describe $PROJECT_ID --format="value(projectNumber)")
export STATE_BUCKET="${PROJECT_ID}-tfstate"
export SA_EMAIL="github-terraform@${PROJECT_ID}.iam.gserviceaccount.com"
```

**Verify:** `echo $PROJECT_ID $PROJECT_NUMBER $GITHUB_REPO` prints real values, not blanks or placeholders.

---

## Step 3: Enable APIs

**What:** Turn on the Google Cloud services this setup uses. Services are enabled **per project**.

**Why:** A call to a disabled API fails with an "API not enabled" error. Each API has a specific role:

| API | What it is used for |
| --- | --- |
| `storage.googleapis.com` (Cloud Storage) | Create and manage buckets and objects: the state bucket and the managed bucket |
| `iam.googleapis.com` (Identity and Access Management) | Create service accounts, Workload Identity pools and providers, and role bindings |
| `iamcredentials.googleapis.com` (IAM Service Account Credentials) | Issues the short-lived token when GitHub impersonates the service account |
| `sts.googleapis.com` (Security Token Service) | Exchanges the GitHub OIDC token for a Google federated token, the core of Workload Identity Federation |
| `cloudresourcemanager.googleapis.com` (Cloud Resource Manager) | Lets `gcloud` and the Terraform provider read project metadata and IAM policy |

**How:**

```bash
gcloud services enable \
  storage.googleapis.com \
  iam.googleapis.com \
  iamcredentials.googleapis.com \
  sts.googleapis.com \
  cloudresourcemanager.googleapis.com
```

**Verify:**

```bash
gcloud services list --enabled --filter="name:(storage OR iam OR iamcredentials OR sts OR cloudresourcemanager)"
```

---

## Step 4: Terraform state bucket

**What:** Create a separate bucket to hold Terraform state.

**Why:**

- Terraform records what it has created in a **state file**. In a pipeline, each run starts on a fresh machine, so state must live somewhere shared and durable.
- Terraform cannot create its own state bucket before it has a place to store state, so this one bucket is created by hand.
- **Versioning** lets you recover an earlier state file if one is corrupted or deleted. **Public access prevention** and **uniform bucket-level access** keep the state private and simply controlled.
- The GCS backend provides **state locking** automatically, so concurrent runs do not corrupt state.

**How:**

```bash
gcloud storage buckets create gs://$STATE_BUCKET \
  --location=$REGION \
  --uniform-bucket-level-access \
  --public-access-prevention

gcloud storage buckets update gs://$STATE_BUCKET --versioning
```

Bucket names are globally unique across all of Google Cloud. Using the project ID as a prefix avoids clashes.

**Then** put this **exact** name into `backend.tf`. Backend blocks cannot use variables, so it must be written out:

```hcl
backend "gcs" {
  bucket = "<your-project-id>-tfstate"
  prefix = "terraform/state"
}
```

**Verify:**

```bash
gcloud storage buckets describe gs://$STATE_BUCKET --format="value(name,location,versioning)"
```

Common mistake: leaving a placeholder bucket name in `backend.tf`. `terraform init` then fails with `bucket doesn't exist` (404).

---

## Step 5: Service account for the pipeline

**What:** Create a dedicated service account and grant it permission to manage Cloud Storage.

**Why:**

- The pipeline needs an identity inside GCP. A service account is that identity (the Azure service principal or managed identity equivalent).
- A dedicated account, rather than a default one, lets you apply least privilege and see exactly what the pipeline did in audit logs.
- `roles/storage.admin` allows creating and configuring buckets and reading and writing the state file. It is broad, which is acceptable for learning. For production, narrow it, for example by granting object access only on the state bucket plus a custom role for bucket creation.

**How:**

```bash
gcloud iam service-accounts create github-terraform \
  --display-name="GitHub Terraform deployer"

gcloud projects add-iam-policy-binding $PROJECT_ID \
  --member="serviceAccount:${SA_EMAIL}" \
  --role="roles/storage.admin"
```

**Verify:**

```bash
gcloud iam service-accounts list
gcloud projects get-iam-policy $PROJECT_ID \
  --flatten="bindings[].members" \
  --filter="bindings.members:${SA_EMAIL}" \
  --format="table(bindings.role)"
```

---

## Step 6: Workload Identity pool and provider

**What:** Create a Workload Identity **pool** and an OIDC **provider** that trusts GitHub, restricted to your repository.

**Why:**

- It lets GitHub Actions authenticate to GCP **without a stored service account key**. Keys are long-lived secrets that can leak, so keyless authentication is safer.
- The pool is a container for external identities. The provider defines which external issuer (GitHub) is trusted and how GitHub token claims map to Google attributes.
- The **attribute condition** is a security control. Without it, any GitHub repository could attempt to use your pool. With it, only tokens whose `repository` claim equals your `owner/repo` are accepted.

**How:**

```bash
# 1. Pool
gcloud iam workload-identity-pools create github-pool \
  --location="global" \
  --display-name="GitHub pool"

# 2. Provider trusting GitHub, restricted to your repository
gcloud iam workload-identity-pools providers create-oidc github-provider \
  --location="global" \
  --workload-identity-pool="github-pool" \
  --issuer-uri="https://token.actions.githubusercontent.com" \
  --attribute-mapping="google.subject=assertion.sub,attribute.repository=assertion.repository" \
  --attribute-condition="assertion.repository=='${GITHUB_REPO}'"
```

**Get the provider resource name**, which you need in Step 8:

```bash
gcloud iam workload-identity-pools providers describe github-provider \
  --location="global" \
  --workload-identity-pool="github-pool" \
  --format="value(name)"
```

It looks like `projects/<project-number>/locations/global/workloadIdentityPools/github-pool/providers/github-provider`.

**Verify the condition matches your repository exactly:**

```bash
gcloud iam workload-identity-pools providers describe github-provider \
  --location="global" --workload-identity-pool="github-pool" \
  --format="value(attributeCondition)"
```

Common mistakes:

- The repository name is **case-sensitive** and must be `owner/repo` exactly.
- If you rename the repository, the condition must be updated:
  ```bash
  gcloud iam workload-identity-pools providers update-oidc github-provider \
    --location="global" --workload-identity-pool="github-pool" \
    --attribute-condition="assertion.repository=='owner/new-repo-name'"
  ```
- Deleted pools and providers are **soft-deleted for 30 days**, so you cannot recreate the same ID during that time. Use a different name if you must rebuild immediately.

---

## Step 7: Let the repository impersonate the service account

**What:** Grant `roles/iam.workloadIdentityUser` on the service account to identities from your repository.

**Why:** The pool and provider only prove *who GitHub is*. This binding says *what that identity is allowed to do*: act as the `github-terraform` service account. Without it, authentication fails at the impersonation step with a permission error such as `iam.serviceAccounts.getAccessToken`.

**How:**

```bash
gcloud iam service-accounts add-iam-policy-binding $SA_EMAIL \
  --role="roles/iam.workloadIdentityUser" \
  --member="principalSet://iam.googleapis.com/projects/${PROJECT_NUMBER}/locations/global/workloadIdentityPools/github-pool/attribute.repository/${GITHUB_REPO}"
```

This uses the project **number** (not the ID) and the same `owner/repo` string as Step 6.

**Verify:**

```bash
gcloud iam service-accounts get-iam-policy $SA_EMAIL
```

Expect a `roles/iam.workloadIdentityUser` binding whose member ends in `attribute.repository/<owner>/<repo>`.

If you rename or move the repository, **add a new binding** for the new name.

---

## Step 8: GitHub repository and Actions variables

**What:** Create the GitHub repository and add three Actions variables.

**Why:** The workflow reads these values to know which project to target and how to authenticate. They are identifiers, not secrets, so plain variables are appropriate.

**Repository requirement:** The repository must use the **SHA-1** object format. GitHub does not support SHA-256 repositories, and Actions checkout fails with `couldn't find remote ref` followed by a 64-character commit ID. Check locally with:

```bash
git rev-parse --show-object-format      # must print sha1
```

If it prints `sha256`, create a new repository with `git init --object-format=sha1 -b main` and copy the files in.

**How:** Repository > **Settings > Secrets and variables > Actions > Variables tab > New repository variable**:

| Variable | Value |
| --- | --- |
| `GCP_PROJECT_ID` | Your real project ID (from Step 1) |
| `GCP_WIF_PROVIDER` | The provider resource name printed in Step 6 |
| `GCP_SERVICE_ACCOUNT` | `github-terraform@<project-id>.iam.gserviceaccount.com` |

Variables do not carry over to a new or copied repository, so re-add them if you create a new one.

**Verify:** All three variables appear on the Variables tab, with no typos and no leftover example values.

---

## Step 9: Repository configuration

**What:** Make sure the Terraform and workflow files match your environment.

**Why:** Several values cannot be discovered automatically and are the most common source of first-run failures.

Checklist:

- [ ] `backend.tf` has your **real** state bucket name from Step 4.
- [ ] The workflow has `permissions: id-token: write` and `contents: read`. Without `id-token: write`, GitHub cannot issue the OIDC token and authentication fails.
- [ ] The workflow passes `workload_identity_provider` and `service_account` from the GitHub variables.
- [ ] The workflow has `workflow_dispatch:` under `on:` to add the **Run workflow** button (the workflow file must be on the default branch; select any branch in the run form).
- [ ] Files are formatted. The pipeline runs `terraform fmt -check`, which fails with exit code 3 if formatting is off. Run `terraform fmt` before pushing.

---

## Step 10: Final verification

Before the first run, confirm each item:

| Check | Command or place | Expected |
| --- | --- | --- |
| Billing linked | `gcloud billing projects describe $PROJECT_ID` | `billingEnabled: true` |
| APIs enabled | `gcloud services list --enabled` | All five listed in Step 3 |
| State bucket exists | `gcloud storage buckets list --project=$PROJECT_ID` | `<project-id>-tfstate` |
| Service account exists | `gcloud iam service-accounts list` | `github-terraform@...` |
| Storage role granted | See Step 5 verify | `roles/storage.admin` |
| Provider condition correct | See Step 6 verify | `assertion.repository=='owner/repo'` |
| Impersonation binding | `gcloud iam service-accounts get-iam-policy $SA_EMAIL` | `workloadIdentityUser` for your repo |
| GitHub variables set | Repository settings | Three variables, real values |
| `backend.tf` bucket name | Open the file | Matches the state bucket exactly |

Then push to `main` or use **Run workflow** and select the branch to run. Pushes to `main` and manual runs from any selected branch apply the plan; pushes to other branches only plan. The apply sequence ends with `Apply complete!` and the `bucket_url` output.

---

## Troubleshooting

| Symptom | Likely cause | Fix |
| --- | --- | --- |
| Checkout: `couldn't find remote ref` with a 64-character ID | Repository created with SHA-256 | Recreate it as SHA-1 (Step 8) |
| Auth: `The given credential is rejected by the attribute condition` | Provider condition names a different repository than the running one (for example after a rename), or wrong case | Update the condition (Step 6) and add a new binding (Step 7), then wait a minute and re-run |
| Auth: permission denied on `getAccessToken` | Missing `workloadIdentityUser` binding, missing `id-token: write`, or `iamcredentials`/`sts` API not enabled | Check Steps 3, 7 and 9 |
| Init: `bucket doesn't exist` (404) | Placeholder or misspelled name in `backend.tf`, or state bucket in a different project | Use the exact name from Step 4 |
| Init or plan: 403 on the state bucket | Service account lacks storage access on this project | Check the role binding in Step 5 |
| `API ... not enabled` during plan or apply | Needed API is off in this project | Enable it (Step 3) |
| fmt: exit code 3 | Files not formatted | Run `terraform fmt -check -diff`, then `terraform fmt` |
| No **Run workflow** button | No `workflow_dispatch:` trigger, or the workflow file is not on the default branch | Add it and push to `main` |
| Bucket name already taken | Bucket names are global | Change the name or prefix |

Remember that IAM and WIF changes can take a minute or two to propagate.

---

## Extending later

When you add other resource types, two things commonly block the pipeline:

1. **The API is not enabled.** Enable it manually, or in Terraform:
   ```hcl
   resource "google_project_service" "run" {
     service            = "run.googleapis.com"
     disable_on_destroy = false
   }
   ```
2. **The service account lacks a role.** For example Cloud Run needs `roles/run.admin`, and `roles/iam.serviceAccountUser` if the service runs as another service account. Managing role bindings from the pipeline requires powerful permissions, so many teams grant roles in a separate, more privileged bootstrap step.

## Security notes

- Keep the `attribute-condition` on the provider. It is what stops other repositories from using your pool.
- Prefer narrower roles than `roles/storage.admin` outside of learning environments.
- Do not create service account keys. Workload Identity Federation makes them unnecessary.
- Keep the state bucket private. State can contain sensitive values.

## Tearing it all down

See the **Full teardown** section in the [README](README.md#full-teardown).
