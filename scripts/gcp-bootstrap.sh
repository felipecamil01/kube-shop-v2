#!/usr/bin/env bash
set -Eeuo pipefail

project="${GCP_PROJECT_ID:-}"
repository="${GITHUB_REPOSITORY:-}"
state_bucket="${GCP_TF_STATE_BUCKET:-}"
region="${GCP_REGION:-us-central1}"
zone="${GCP_ZONE:-${region}-a}"
pool="github-actions"
provider="github"
service_account_id="kubeshop-deployer"

if [[ -z "$project" || -z "$repository" || -z "$state_bucket" ]]; then
  echo "Set GCP_PROJECT_ID, GITHUB_REPOSITORY (owner/repo), and GCP_TF_STATE_BUCKET before running." >&2
  exit 1
fi
if [[ ! "$repository" =~ ^[A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+$ ]]; then
  echo "GITHUB_REPOSITORY must be owner/repository." >&2
  exit 1
fi
if [[ ! "$state_bucket" =~ ^[a-z0-9][a-z0-9.-]{1,61}[a-z0-9]$ ]]; then
  echo "GCP_TF_STATE_BUCKET must be a valid globally unique GCS bucket name." >&2
  exit 1
fi

gcloud config set project "$project" --quiet
gcloud services enable \
  cloudresourcemanager.googleapis.com \
  compute.googleapis.com \
  artifactregistry.googleapis.com \
  iam.googleapis.com \
  iamcredentials.googleapis.com \
  iap.googleapis.com \
  oslogin.googleapis.com \
  serviceusage.googleapis.com \
  sts.googleapis.com \
  storage.googleapis.com \
  --project "$project"

if ! gcloud artifacts repositories describe kubeshop \
  --project "$project" \
  --location "$region" \
  --quiet >/dev/null 2>&1; then
  gcloud artifacts repositories create kubeshop \
    --project "$project" \
    --location "$region" \
    --repository-format docker \
    --description "KubeShop application release images"
else
  repository_format="$(gcloud artifacts repositories describe kubeshop \
    --project "$project" \
    --location "$region" \
    --format='value(format)')"
  if [[ "$repository_format" != "DOCKER" ]]; then
    echo "Artifact Registry repository kubeshop exists but is not a Docker repository." >&2
    exit 1
  fi
fi

bucket_uri="gs://${state_bucket}"
if ! gcloud storage buckets describe "$bucket_uri" --project "$project" --quiet >/dev/null 2>&1; then
  gcloud storage buckets create "$bucket_uri" \
    --project "$project" \
    --location "$region" \
    --uniform-bucket-level-access \
    --public-access-prevention
fi
gcloud storage buckets update "$bucket_uri" --versioning

service_account="${service_account_id}@${project}.iam.gserviceaccount.com"
if ! gcloud iam service-accounts describe "$service_account" --project "$project" --quiet >/dev/null 2>&1; then
  gcloud iam service-accounts create "$service_account_id" \
    --project "$project" \
    --display-name "KubeShop GitHub Actions deployer"
fi

project_number="$(gcloud projects describe "$project" --format='value(projectNumber)')"
if [[ -z "$project_number" ]]; then
  echo "Could not retrieve the GCP project number." >&2
  exit 1
fi

roles=(
  roles/compute.admin
  roles/compute.osAdminLogin
  roles/iam.serviceAccountAdmin
  roles/iam.serviceAccountUser
  roles/serviceusage.serviceUsageAdmin
  roles/storage.admin
  roles/iap.tunnelResourceAccessor
)
for role in "${roles[@]}"; do
  gcloud projects add-iam-policy-binding "$project" \
    --member="serviceAccount:${service_account}" \
    --role="$role" \
    --quiet
done

pool_path="projects/${project_number}/locations/global/workloadIdentityPools/${pool}"
if ! gcloud iam workload-identity-pools describe "$pool" \
  --project "$project" --location global --quiet >/dev/null 2>&1; then
  gcloud iam workload-identity-pools create "$pool" \
    --project "$project" \
    --location global \
    --display-name "GitHub Actions"
fi

if ! gcloud iam workload-identity-pools providers describe "$provider" \
  --project "$project" --location global --workload-identity-pool "$pool" \
  --quiet >/dev/null 2>&1; then
  condition="assertion.repository == '${repository}' && assertion.ref == 'refs/heads/main'"
  gcloud iam workload-identity-pools providers create-oidc "$provider" \
    --project "$project" \
    --location global \
    --workload-identity-pool "$pool" \
    --display-name "GitHub Actions provider" \
    --issuer-uri "https://token.actions.githubusercontent.com" \
    --attribute-mapping "google.subject=assertion.sub,attribute.repository=assertion.repository" \
    --attribute-condition "$condition"
fi

principal="principalSet://iam.googleapis.com/${pool_path}/attribute.repository/${repository}"
gcloud iam service-accounts add-iam-policy-binding "$service_account" \
  --project "$project" \
  --role roles/iam.workloadIdentityUser \
  --member "$principal" \
  --quiet

gcloud artifacts repositories add-iam-policy-binding kubeshop \
  --project "$project" \
  --location "$region" \
  --member "serviceAccount:${service_account}" \
  --role roles/artifactregistry.admin \
  --quiet

printf '\nBootstrap complete. Configure these GitHub repository variables:\n'
printf 'GCP_PROJECT_ID=%s\n' "$project"
printf 'GCP_REGION=%s\n' "$region"
printf 'GCP_ZONE=%s\n' "$zone"
printf 'GCP_WIF_PROVIDER=projects/%s/locations/global/workloadIdentityPools/%s/providers/%s\n' "$project_number" "$pool" "$provider"
printf 'GCP_DEPLOYER_SERVICE_ACCOUNT=%s\n' "$service_account"
printf 'GCP_ARTIFACT_REGISTRY_REPOSITORY=%s-docker.pkg.dev/%s/kubeshop\n' "$region" "$project"
printf '\nConfigure these GitHub repository secrets:\n'
printf 'GCP_TF_STATE_BUCKET=%s\n' "$state_bucket"
printf 'MONGO_ROOT_PASSWORD=<random value, at least 32 characters>\n'
printf 'MONGO_APP_PASSWORD=<different random value, at least 32 characters>\n'
