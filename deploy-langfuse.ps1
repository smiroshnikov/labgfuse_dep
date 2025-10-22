<#!
.SYNOPSIS
    Deploys Langfuse and its dependencies to a Kubernetes cluster.
.DESCRIPTION
    Ensures the specified namespace exists, creates PostgreSQL and ClickHouse backends,
    deploys Langfuse, and performs health checks so the deployment is ready for use.
.PARAMETER Namespace
    Kubernetes namespace where resources will be created. Defaults to 'fff'.
.PARAMETER LangfuseImage
    Container image for the Langfuse application.
.PARAMETER PostgresImage
    Container image for PostgreSQL.
.PARAMETER ClickhouseImage
    Container image for ClickHouse.
.EXAMPLE
    ./deploy-langfuse.ps1 -Namespace demo
#>

[CmdletBinding()]
param(
    [string]$Namespace = "fff",
    [string]$LangfuseImage = "langfuse/langfuse:2.26.0",
    [string]$PostgresImage = "postgres:15-alpine",
    [string]$ClickhouseImage = "clickhouse/clickhouse-server:23.8"
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

function Test-Command {
    param([Parameter(Mandatory)][string]$Name)
    if (-not (Get-Command $Name -ErrorAction SilentlyContinue)) {
        throw "Required command '$Name' was not found in PATH."
    }
}

Test-Command -Name 'kubectl'

Write-Host "Deploying Langfuse to namespace '$Namespace'" -ForegroundColor Cyan

# Ensure namespace exists
$nsExists = kubectl get namespace $Namespace --ignore-not-found
if ($LASTEXITCODE -ne 0) {
    throw "Unable to query namespace information. Ensure your kubeconfig is configured."
}
if (-not $nsExists) {
    Write-Host "Creating namespace $Namespace" -ForegroundColor Cyan
    kubectl create namespace $Namespace | Out-Null
    if ($LASTEXITCODE -ne 0) {
        throw "Failed to create namespace $Namespace"
    }
} else {
    Write-Host "Namespace $Namespace already exists" -ForegroundColor Yellow
}

function Invoke-KubectlApply {
    param(
        [string]$Manifest,
        [string]$Description
    )

    Write-Host "Applying $Description" -ForegroundColor Cyan
    $Manifest | kubectl apply -f - | Out-String | Write-Host
    if ($LASTEXITCODE -ne 0) {
        throw "kubectl apply failed for $Description"
    }
}

function Get-OrCreateSecretValue {
    param(
        [string]$SecretName,
        [string]$Key,
        [int]$Length = 32
    )

    $existing = kubectl get secret $SecretName -n $Namespace -o jsonpath="{.data.$Key}" 2>$null
    if ($LASTEXITCODE -eq 0 -and $existing) {
        return [Text.Encoding]::UTF8.GetString([Convert]::FromBase64String($existing))
    }

    $bytes = New-Object byte[] $Length
    $rng = [System.Security.Cryptography.RandomNumberGenerator]::Create()
    try {
        $rng.GetBytes($bytes)
    }
    finally {
        $rng.Dispose()
    }

    return [Convert]::ToBase64String($bytes)
}

$postgresPassword = Get-OrCreateSecretValue -SecretName 'langfuse-postgres-secret' -Key 'POSTGRES_PASSWORD'
$nextAuthSecret = Get-OrCreateSecretValue -SecretName 'langfuse-app-secret' -Key 'NEXTAUTH_SECRET'
$encryptionKey = Get-OrCreateSecretValue -SecretName 'langfuse-app-secret' -Key 'ENCRYPTION_KEY'

# Apply secrets
Invoke-KubectlApply @"
apiVersion: v1
kind: Secret
metadata:
  name: langfuse-postgres-secret
  namespace: $Namespace
stringData:
  POSTGRES_PASSWORD: $postgresPassword
  POSTGRES_USER: langfuse
  POSTGRES_DB: langfuse
---
apiVersion: v1
kind: Secret
metadata:
  name: langfuse-app-secret
  namespace: $Namespace
stringData:
  NEXTAUTH_SECRET: $nextAuthSecret
  ENCRYPTION_KEY: $encryptionKey
"@ 'Langfuse secrets'

# Config map for shared environment
Invoke-KubectlApply @"
apiVersion: v1
kind: ConfigMap
metadata:
  name: langfuse-config
  namespace: $Namespace
  labels:
    app: langfuse
    component: config
    langfuse.io/managed-by: script
    langfuse.io/environment: production
    langfuse.io/version: "$($LangfuseImage.Split(':')[-1])"
data:
  NEXTAUTH_URL: "http://langfuse.$Namespace.svc.cluster.local"
  PORT: "3000"
"@ 'Langfuse configuration'

# PostgreSQL deployment
Invoke-KubectlApply @"
apiVersion: apps/v1
kind: StatefulSet
metadata:
  name: langfuse-postgres
  namespace: $Namespace
spec:
  serviceName: langfuse-postgres
  replicas: 1
  selector:
    matchLabels:
      app: langfuse-postgres
  template:
    metadata:
      labels:
        app: langfuse-postgres
    spec:
      containers:
      - name: postgres
        image: $PostgresImage
        imagePullPolicy: IfNotPresent
        ports:
        - containerPort: 5432
        env:
        - name: POSTGRES_PASSWORD
          valueFrom:
            secretKeyRef:
              name: langfuse-postgres-secret
              key: POSTGRES_PASSWORD
        - name: POSTGRES_USER
          valueFrom:
            secretKeyRef:
              name: langfuse-postgres-secret
              key: POSTGRES_USER
        - name: POSTGRES_DB
          valueFrom:
            secretKeyRef:
              name: langfuse-postgres-secret
              key: POSTGRES_DB
        volumeMounts:
        - name: data
          mountPath: /var/lib/postgresql/data
  volumeClaimTemplates:
  - metadata:
      name: data
    spec:
      accessModes: ["ReadWriteOnce"]
      resources:
        requests:
          storage: 10Gi
---
apiVersion: v1
kind: Service
metadata:
  name: langfuse-postgres
  namespace: $Namespace
spec:
  ports:
  - port: 5432
    targetPort: 5432
  selector:
    app: langfuse-postgres
"@ 'PostgreSQL workload'

# ClickHouse deployment
Invoke-KubectlApply @"
apiVersion: apps/v1
kind: StatefulSet
metadata:
  name: langfuse-clickhouse
  namespace: $Namespace
spec:
  serviceName: langfuse-clickhouse
  replicas: 1
  selector:
    matchLabels:
      app: langfuse-clickhouse
  template:
    metadata:
      labels:
        app: langfuse-clickhouse
    spec:
      containers:
      - name: clickhouse
        image: $ClickhouseImage
        imagePullPolicy: IfNotPresent
        ports:
        - containerPort: 9000
        - containerPort: 8123
        volumeMounts:
        - name: data
          mountPath: /var/lib/clickhouse
  volumeClaimTemplates:
  - metadata:
      name: data
    spec:
      accessModes: ["ReadWriteOnce"]
      resources:
        requests:
          storage: 10Gi
---
apiVersion: v1
kind: Service
metadata:
  name: langfuse-clickhouse
  namespace: $Namespace
spec:
  ports:
  - port: 9000
    name: native
    targetPort: 9000
  - port: 8123
    name: http
    targetPort: 8123
  selector:
    app: langfuse-clickhouse
"@ 'ClickHouse workload'

# Langfuse deployment and service
$encodedPgPassword = [System.Uri]::EscapeDataString($postgresPassword)
$databaseUrl = "postgres://langfuse:$encodedPgPassword@langfuse-postgres.$Namespace.svc.cluster.local:5432/langfuse"
$clickhouseDsn = "clickhouse://default:@langfuse-clickhouse.$Namespace.svc.cluster.local:9000/langfuse"

Invoke-KubectlApply @"
apiVersion: apps/v1
kind: Deployment
metadata:
  name: langfuse
  namespace: $Namespace
spec:
  replicas: 1
  selector:
    matchLabels:
      app: langfuse
  template:
    metadata:
      labels:
        app: langfuse
    spec:
      containers:
      - name: langfuse
        image: $LangfuseImage
        imagePullPolicy: IfNotPresent
        ports:
        - containerPort: 3000
        env:
        - name: DATABASE_URL
          value: "$databaseUrl"
        - name: CLICKHOUSE_MIGRATIONS_ENABLED
          value: "true"
        - name: CLICKHOUSE_URL
          value: "$clickhouseDsn"
        - name: LANGFUSE_CLICKHOUSE_MIGRATION_USER
          value: "default"
        - name: LANGFUSE_CLICKHOUSE_MIGRATION_PASSWORD
          value: ""
        - name: NEXTAUTH_URL
          valueFrom:
            configMapKeyRef:
              name: langfuse-config
              key: NEXTAUTH_URL
        - name: NEXTAUTH_SECRET
          valueFrom:
            secretKeyRef:
              name: langfuse-app-secret
              key: NEXTAUTH_SECRET
        - name: ENCRYPTION_KEY
          valueFrom:
            secretKeyRef:
              name: langfuse-app-secret
              key: ENCRYPTION_KEY
        - name: PORT
          valueFrom:
            configMapKeyRef:
              name: langfuse-config
              key: PORT
        readinessProbe:
          httpGet:
            path: /
            port: 3000
          initialDelaySeconds: 30
          periodSeconds: 10
        livenessProbe:
          httpGet:
            path: /
            port: 3000
          initialDelaySeconds: 60
          periodSeconds: 30
---
apiVersion: v1
kind: Service
metadata:
  name: langfuse
  namespace: $Namespace
spec:
  type: LoadBalancer
  ports:
  - port: 80
    targetPort: 3000
    protocol: TCP
    name: http
  selector:
    app: langfuse
"@ 'Langfuse application'

# Wait for pods to become ready
kubectl -n $Namespace rollout status statefulset/langfuse-postgres --timeout=300s
if ($LASTEXITCODE -ne 0) {
    throw "PostgreSQL rollout did not complete successfully"
}
kubectl -n $Namespace rollout status statefulset/langfuse-clickhouse --timeout=300s
if ($LASTEXITCODE -ne 0) {
    throw "ClickHouse rollout did not complete successfully"
}

Write-Host "Ensuring ClickHouse database exists" -ForegroundColor Cyan
& kubectl -n $Namespace exec langfuse-clickhouse-0 -- clickhouse-client --query "CREATE DATABASE IF NOT EXISTS langfuse" | Out-String | Write-Host
if ($LASTEXITCODE -ne 0) {
    throw "Failed to ensure ClickHouse database exists"
}

kubectl -n $Namespace rollout status deployment/langfuse --timeout=300s
if ($LASTEXITCODE -ne 0) {
    throw "Langfuse application rollout did not complete successfully"
}

# Connectivity check using ephemeral curl pod
$curlArgs = @(
    'run', 'langfuse-health',
    '--rm',
    '--restart=Never',
    '--image=curlimages/curl',
    '-n', $Namespace,
    '--command', '--',
    'curl', '-fsS', "langfuse.$Namespace.svc.cluster.local"
)
Write-Host "Running connectivity check..." -ForegroundColor Cyan
& kubectl @curlArgs | Out-String | Write-Host
if ($LASTEXITCODE -ne 0) {
    throw "Langfuse service connectivity check failed"
}

Write-Host "Langfuse deployment complete." -ForegroundColor Green
