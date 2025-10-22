# labgfuse_dep

## Langfuse Kubernetes Deployment Script

This repository contains a PowerShell script that provisions a complete Langfuse stack on an existing Kubernetes cluster.

### Prerequisites

- Windows PowerShell 5.1 or PowerShell 7+
- Access to a Kubernetes cluster with `kubectl` configured
- Cluster must provide a default `StorageClass` for the persistent volume claims used by PostgreSQL and ClickHouse

### Usage

```powershell
./deploy-langfuse.ps1 -Namespace fff
```

The `Namespace` parameter is optional and defaults to `fff`. Additional parameters are available for overriding the container images:

```powershell
./deploy-langfuse.ps1 `
  -Namespace demo `
  -LangfuseImage "langfuse/langfuse:2.26.0" `
  -PostgresImage "postgres:15-alpine" `
  -ClickhouseImage "clickhouse/clickhouse-server:23.8"
```

### What the script does

1. Validates that `kubectl` is installed and that the cluster is reachable.
2. Ensures the target namespace exists (default `fff`).
3. Creates strong secrets for Langfuse and PostgreSQL if they are not already present.
4. Deploys PostgreSQL and ClickHouse as stateful workloads with persistent storage.
5. Deploys the Langfuse application and exposes it via a `LoadBalancer` service.
6. Waits for all workloads to become ready and verifies Langfuse service connectivity from inside the cluster.

After a successful run, the Langfuse UI will be available through the `langfuse` service in the selected namespace. Use `kubectl get service langfuse -n <namespace>` to find the external endpoint supplied by your Kubernetes provider.
