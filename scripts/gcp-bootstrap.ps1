$ErrorActionPreference = 'Stop'

function Invoke-Gcloud {
    param([string[]]$Arguments)
    & gcloud @Arguments
    if ($LASTEXITCODE -ne 0) {
        throw "gcloud command failed: gcloud $($Arguments -join ' ')"
    }
}

function Test-GcloudResource {
    param([string[]]$Arguments)
    & gcloud @Arguments --quiet 2>$null | Out-Null
    return ($LASTEXITCODE -eq 0)
}

$project = $env:GCP_PROJECT_ID
$repository = $env:GITHUB_REPOSITORY
$stateBucket = $env:GCP_TF_STATE_BUCKET
$region = if ($env:GCP_REGION) { $env:GCP_REGION } else { 'us-central1' }
$zone = if ($env:GCP_ZONE) { $env:GCP_ZONE } else { "$region-a" }
$pool = 'github-actions'
$provider = 'github'
$serviceAccountId = 'kubeshop-deployer'

if (-not $project -or -not $repository -or -not $stateBucket) {
    throw 'Set GCP_PROJECT_ID, GITHUB_REPOSITORY (owner/repo), and GCP_TF_STATE_BUCKET before running.'
}
if ($repository -notmatch '^[A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+$') {
    throw 'GITHUB_REPOSITORY must be owner/repository.'
}
if ($stateBucket -notmatch '^[a-z0-9][a-z0-9.-]{1,61}[a-z0-9]$') {
    throw 'GCP_TF_STATE_BUCKET must be a valid globally unique GCS bucket name.'
}

Invoke-Gcloud @('config', 'set', 'project', $project, '--quiet')
Invoke-Gcloud @('services', 'enable', 'artifactregistry.googleapis.com', 'cloudresourcemanager.googleapis.com', 'compute.googleapis.com', 'iam.googleapis.com', 'iamcredentials.googleapis.com', 'iap.googleapis.com', 'oslogin.googleapis.com', 'serviceusage.googleapis.com', 'sts.googleapis.com', 'storage.googleapis.com', '--project', $project)

if (-not (Test-GcloudResource @('artifacts', 'repositories', 'describe', 'kubeshop', '--project', $project, '--location', $region))) {
    Invoke-Gcloud @('artifacts', 'repositories', 'create', 'kubeshop', '--project', $project, '--location', $region, '--repository-format', 'docker', '--description', 'KubeShop application release images')
}
else {
    $repositoryFormat = (& gcloud artifacts repositories describe kubeshop --project $project --location $region --format='value(format)')
    if ($LASTEXITCODE -ne 0 -or $repositoryFormat -ne 'DOCKER') {
        throw 'Artifact Registry repository kubeshop exists but is not a Docker repository.'
    }
}

$bucketUri = "gs://$stateBucket"
if (-not (Test-GcloudResource @('storage', 'buckets', 'describe', $bucketUri, '--project', $project))) {
    Invoke-Gcloud @('storage', 'buckets', 'create', $bucketUri, '--project', $project, "--location=$region", '--uniform-bucket-level-access', '--public-access-prevention')
}
Invoke-Gcloud @('storage', 'buckets', 'update', $bucketUri, '--versioning')

$serviceAccount = "$serviceAccountId@$project.iam.gserviceaccount.com"
if (-not (Test-GcloudResource @('iam', 'service-accounts', 'describe', $serviceAccount, '--project', $project))) {
    Invoke-Gcloud @('iam', 'service-accounts', 'create', $serviceAccountId, '--project', $project, '--display-name', 'KubeShop GitHub Actions deployer')
}

$projectNumber = (& gcloud projects describe $project --format='value(projectNumber)')
if ($LASTEXITCODE -ne 0 -or -not $projectNumber) {
    throw 'Could not retrieve the GCP project number.'
}

$roles = @(
    'roles/compute.admin',
    'roles/compute.osAdminLogin',
    'roles/iam.serviceAccountAdmin',
    'roles/iam.serviceAccountUser',
    'roles/serviceusage.serviceUsageAdmin',
    'roles/storage.admin',
    'roles/iap.tunnelResourceAccessor'
)
foreach ($role in $roles) {
    Invoke-Gcloud @('projects', 'add-iam-policy-binding', $project, '--member', "serviceAccount:$serviceAccount", '--role', $role, '--quiet')
}

$poolPath = "projects/$projectNumber/locations/global/workloadIdentityPools/$pool"
if (-not (Test-GcloudResource @('iam', 'workload-identity-pools', 'describe', $pool, '--project', $project, '--location', 'global'))) {
    Invoke-Gcloud @('iam', 'workload-identity-pools', 'create', $pool, '--project', $project, '--location', 'global', '--display-name', 'GitHub Actions')
}

if (-not (Test-GcloudResource @('iam', 'workload-identity-pools', 'providers', 'describe', $provider, '--project', $project, '--location', 'global', '--workload-identity-pool', $pool))) {
    $condition = "assertion.repository == '$repository' && assertion.ref == 'refs/heads/main'"
    Invoke-Gcloud @('iam', 'workload-identity-pools', 'providers', 'create-oidc', $provider, '--project', $project, '--location', 'global', '--workload-identity-pool', $pool, '--display-name', 'GitHub Actions provider', '--issuer-uri', 'https://token.actions.githubusercontent.com', '--attribute-mapping', 'google.subject=assertion.sub,attribute.repository=assertion.repository', '--attribute-condition', $condition)
}

$principal = "principalSet://iam.googleapis.com/$poolPath/attribute.repository/$repository"
Invoke-Gcloud @('iam', 'service-accounts', 'add-iam-policy-binding', $serviceAccount, '--project', $project, '--role', 'roles/iam.workloadIdentityUser', '--member', $principal, '--quiet')
Invoke-Gcloud @('artifacts', 'repositories', 'add-iam-policy-binding', 'kubeshop', '--project', $project, '--location', $region, '--member', "serviceAccount:$serviceAccount", '--role', 'roles/artifactregistry.admin', '--quiet')

Write-Host ''
Write-Host 'Bootstrap complete. Configure these GitHub repository variables:'
Write-Host "GCP_PROJECT_ID=$project"
Write-Host "GCP_REGION=$region"
Write-Host "GCP_ZONE=$zone"
Write-Host "GCP_WIF_PROVIDER=projects/$projectNumber/locations/global/workloadIdentityPools/$pool/providers/$provider"
Write-Host "GCP_DEPLOYER_SERVICE_ACCOUNT=$serviceAccount"
Write-Host "GCP_ARTIFACT_REGISTRY_REPOSITORY=$region-docker.pkg.dev/$project/kubeshop"
Write-Host ''
Write-Host 'Configure these GitHub repository secrets:'
Write-Host "GCP_TF_STATE_BUCKET=$stateBucket"
Write-Host 'MONGO_ROOT_PASSWORD=<random value, at least 32 characters>'
Write-Host 'MONGO_APP_PASSWORD=<different random value, at least 32 characters>'
