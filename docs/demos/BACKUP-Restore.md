# Demo: Backup and Restore of Tanzu Valkey on Kubernetes (SeaweedFS as S3)

This demo backs up a Valkey instance to an in-cluster, S3-compatible object store (SeaweedFS), deletes the data, and restores it into a new instance.

References:
- [Backup](https://techdocs.broadcom.com/us/en/vmware-tanzu/data-solutions/tanzu-for-valkey-on-kubernetes/3-6/valkey-on-kubernetes/backup.html)
- [Restore a backup](https://techdocs.broadcom.com/us/en/vmware-tanzu/data-solutions/tanzu-for-valkey-on-kubernetes/3-6/valkey-on-kubernetes/restore.html)

## Prerequisites

- Kubernetes cluster (for example kind) with the Tanzu for Valkey operator installed and a default StorageClass.
- `kubectl` access. Optional: the `valkey-cli` client.
- All resources are created in the `tanzu-for-valkey-on-kubernetes` namespace.

```shell
kubectl config set-context --current --namespace=tanzu-for-valkey-on-kubernetes
```

> Restore only supports a target instance in the **same namespace** as the backup, and each namespace needs its own bucket or `bucketPath`.

## 1. Deploy an S3 backup target (SeaweedFS)

[SeaweedFS](https://github.com/seaweedfs/seaweedfs) (Apache 2.0) provides an S3-compatible API. MinIO is not used because its community images are no longer published on quay.io or Docker Hub, so pods fail with `ImagePullBackOff`.

Demo-only credentials, a single replica and an `emptyDir` volume. Use a PVC for anything longer-lived.

```shell
kubectl apply -f - <<'EOF'
apiVersion: v1
kind: Secret
metadata:
  name: s3-config
type: Opaque
stringData:
  s3.json: |
    {"identities":[{"name":"backup","credentials":[{"accessKey":"s3admin","secretKey":"s3admin-change-me"}],"actions":["Admin","Read","Write","List","Tagging"]}]}
---
apiVersion: apps/v1
kind: Deployment
metadata:
  name: s3
spec:
  replicas: 1
  selector:
    matchLabels: {app: s3}
  template:
    metadata:
      labels: {app: s3}
    spec:
      containers:
        - name: seaweedfs
          image: docker.io/chrislusf/seaweedfs:latest
          args: ["server", "-dir=/data", "-s3", "-s3.port=8333", "-s3.config=/etc/s3/s3.json", "-master.volumeSizeLimitMB=256"]
          ports:
            - {containerPort: 8333, name: s3}
          readinessProbe:
            tcpSocket: {port: 8333}
          volumeMounts:
            - {name: data, mountPath: /data}
            - {name: s3-config, mountPath: /etc/s3}
      volumes:
        - name: data
          emptyDir: {}
        - name: s3-config
          secret: {secretName: s3-config}
---
apiVersion: v1
kind: Service
metadata:
  name: s3
spec:
  selector: {app: s3}
  ports:
    - {name: s3, port: 8333, targetPort: 8333}
EOF
kubectl rollout status deployment/s3
```

Create the bucket with a one-off job using the AWS CLI:

```shell
kubectl apply -f - <<'EOF'
apiVersion: batch/v1
kind: Job
metadata:
  name: s3-create-bucket
spec:
  backoffLimit: 6
  template:
    spec:
      restartPolicy: OnFailure
      containers:
        - name: aws
          image: docker.io/amazon/aws-cli:latest
          env:
            - {name: AWS_ACCESS_KEY_ID, value: s3admin}
            - {name: AWS_SECRET_ACCESS_KEY, value: s3admin-change-me}
            - {name: AWS_DEFAULT_REGION, value: us-east-1}
          command: ["/bin/sh", "-c"]
          args:
            - aws --endpoint-url http://s3:8333 s3 mb s3://valkey-backups || aws --endpoint-url http://s3:8333 s3 ls s3://valkey-backups
EOF
kubectl wait --for=condition=complete job/s3-create-bucket --timeout=120s
```

## 2. Create the backup location

The secret holds the S3 credentials. TLS is off because the in-cluster S3 service speaks plain HTTP. If you enable TLS with a private CA you must keep `enableSsl: false` or the restore job fails with an x509 error.

```shell
kubectl apply -f - <<'EOF'
apiVersion: v1
kind: Secret
metadata:
  name: backup-credentials
type: Opaque
stringData:
  accessKeyId: s3admin
  secretAccessKey: s3admin-change-me
---
apiVersion: data.tanzu.vmware.com/v1
kind: ValkeyBackupLocation
metadata:
  name: valkey-backup-location
spec:
  storage:
    s3:
      bucket: valkey-backups
      bucketPath: /backups
      region: us-east-1
      endpoint: http://s3.tanzu-for-valkey-on-kubernetes.svc.cluster.local:8333
      enableSsl: false
      secret: backup-credentials
EOF
kubectl get valkeybackuplocation valkey-backup-location -o jsonpath='{.spec}'
```

## 3. Deploy a source Valkey with persistence and load data

Backups require persistence on the instance.

```shell
kubectl apply -f - <<'EOF'
apiVersion: data.tanzu.vmware.com/v1
kind: Valkey
metadata:
  name: valkey-source
spec:
  valkeyVersion:
    name: valkey-9.1.2
  persistence:
    storageSize: 1Gi
    rdb:
      entries:
        - seconds: "300"
          changes: "10"
  resources:
    instance:
      requests: {cpu: 100m, memory: 128Mi}
      limits: {cpu: 250m, memory: 256Mi}
EOF
kubectl get valkey valkey-source -w     
```

Wait until ready, then Ctrl+C

Load sample data, then force an RDB snapshot (the docs recommend `SAVE` before a backup with RDB persistence):

```shell
kubectl exec valkey-source-0 -c valkey-source -- sh -c '
for i in $(seq 1 1000); do echo "SET demo:key:$i value-$i"; done | valkey-cli > /dev/null
valkey-cli SAVE
valkey-cli DBSIZE'
```

Expected: `OK` and `(integer) 1000`. If the instance requires authentication, add `-a <password>`.

> The Valkey container is named after the instance (`valkey-source`), so pass `-c valkey-source` to `kubectl exec`. The first start can take several minutes while the Valkey image is pulled.

## 4. Take the backup

```shell
kubectl apply -f - <<'EOF'
apiVersion: data.tanzu.vmware.com/v1
kind: ValkeyBackup
metadata:
  name: valkey-backup-demo
spec:
  backupLocation: valkey-backup-location
  valkeyInstance: valkey-source
  retentionInDays: 7
EOF
kubectl get valkeybackup valkey-backup-demo -w
```

Wait for `Succeeded` (statuses: Pending, Running, Succeeded, Failed). On failure:

```shell
kubectl describe valkeybackup valkey-backup-demo
kubectl logs deployment/valkey-operator
```

Show the backup file landed in the bucket:

```shell
kubectl run awscli --rm -it --restart=Never --image=docker.io/amazon/aws-cli:latest \
  --env AWS_ACCESS_KEY_ID=s3admin --env AWS_SECRET_ACCESS_KEY=s3admin-change-me --env AWS_DEFAULT_REGION=us-east-1 \
  --command -- aws --endpoint-url http://s3:8333 s3 ls s3://valkey-backups --recursive
```

> Cluster variant: use a `ValkeyClusterBackup` with `spec.valkeyCluster: my-valkey-cluster`. It creates one `ValkeyBackup` per primary, and its name must differ from any `ValkeyBackup` name.

## 5. Simulate data loss

```shell
kubectl exec valkey-source-0 -c valkey-source -- valkey-cli FLUSHALL
kubectl exec valkey-source-0 -c valkey-source -- valkey-cli DBSIZE
```

Expected: `(integer) 0`.

## 6. Restore into a new instance

A restore creates a new instance in the same namespace from the backup.

```shell
kubectl apply -f - <<'EOF'
apiVersion: data.tanzu.vmware.com/v1
kind: ValkeyRestore
metadata:
  name: valkey-restore-demo
spec:
  sourceBackup:
    name: valkey-backup-demo
  targetInstance:
    name: valkey-restored
    type: Valkey
    spec:
      valkeyVersion:
        name: valkey-9.1.2
      persistence:
        storageSize: 1Gi
        rdb:
          entries:
            - seconds: "300"
              changes: "10"
      resources:
        instance:
          requests: {cpu: 100m, memory: 128Mi}
          limits: {cpu: 250m, memory: 256Mi}
EOF
kubectl get valkeyrestore valkey-restore-demo -w
```

Status moves through `Running`, `WaitingForPrimary` and `CreatingInstance` to `Succeeded`. The operator downloads the backup into a PVC with a restore job and then creates the instance.

```shell
kubectl get pods,pvc
kubectl describe valkeyrestore valkey-restore-demo
```

> Always set `targetInstance.spec` (version, storage and resources). Without it the operator uses large defaults (a 20 GiB volume and a large CPU request), and on a small kind cluster the pod stays `Pending` with `Insufficient cpu` while the restore sits in `WaitingForPrimary`.

> `targetInstance.type` accepts `Valkey`, `ValkeyReplication`, `ValkeySentinel` or `ValkeyCluster`. For a `ValkeyCluster` target, `sourceBackup` must be a `ValkeyClusterBackup`, and the primary count comes from the backup.

## 7. Validate the restored data

```shell
kubectl exec valkey-restored-0 -c valkey-restored -- valkey-cli DBSIZE
kubectl exec valkey-restored-0 -c valkey-restored -- valkey-cli GET demo:key:500
```

Expected: `(integer) 1000` and `"value-500"`. The original instance is still empty, which shows the data came back from S3.

## 8. Optional: scheduled backups

```shell
kubectl apply -f - <<'EOF'
apiVersion: data.tanzu.vmware.com/v1
kind: ValkeyBackupSchedule
metadata:
  name: valkey-backup-schedule
spec:
  schedule: "0 */6 * * *"      # every 6 hours
  backupSpec:
    backupLocation: valkey-backup-location
    valkeyInstance: valkey-restored
    retentionInDays: 7
EOF
kubectl get valkeybackupschedule
```

After `retentionInDays`, the operator deletes the backup from S3 and removes the `ValkeyBackup` object.

## Cleanup

```shell
kubectl delete valkeybackupschedule valkey-backup-schedule --ignore-not-found
kubectl delete valkeyrestore valkey-restore-demo
kubectl delete valkeybackup valkey-backup-demo
kubectl delete valkey valkey-source valkey-restored
kubectl delete valkeybackuplocation valkey-backup-location
kubectl delete secret backup-credentials
kubectl delete job s3-create-bucket
kubectl delete deployment/s3 service/s3 secret/s3-config
```

## Troubleshooting

| Symptom | Check |
| --- | --- |
| `ImagePullBackOff` on the S3 pod | Check the node can pull the image (`podman exec kind-worker crictl pull <image>`) |
| Restore stuck in `WaitingForPrimary` | `kubectl describe pod valkey-restored-0`. Usually `Insufficient cpu`: set `targetInstance.spec.resources` smaller |
| Backup stuck in `Pending` or `Failed` | `kubectl describe valkeybackup ...`, operator logs, and that the instance has `persistence` enabled |
| S3 connection or auth errors | The `endpoint` URL, the secret keys (`accessKeyId`, `secretAccessKey`), and that the `valkey-backups` bucket exists |
| x509 error during restore | Set `enableSsl: false` on the `ValkeyBackupLocation` when using a self-signed or internal CA |
| Namespace in the Broadcom examples | The docs YAML uses `valkey-operator` but the commands use `tanzu-for-valkey-on-kubernetes`. This demo uses the latter throughout |

> Steps 1 to 7 were run end to end on a kind cluster (backup of 1000 keys, `FLUSHALL`, restore, 1000 keys verified). Step 8 (scheduled backups) was not run. Note that `ValkeyBackupLocation.spec.storage.s3.secret` is a plain string in the CRD, not `{name: ...}` as in the Broadcom examples.
