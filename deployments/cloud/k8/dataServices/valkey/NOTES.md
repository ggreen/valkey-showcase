
Set the namespace on your active kubectl context:

```shell
kubectl config set-context --current --namespace=tanzu-for-valkey-on-kubernetes
```
## Running on a Mac with Apple Silicon (Podman + kind)

Symptom: the Valkey pods crash-loop with `qemu: uncaught target signal 11 (Segmentation fault)`.
This means the x86_64 image is running under QEMU user-mode emulation instead of Rosetta.

### 1. Recreate the Podman machine with Rosetta

Rosetta needs the `applehv` provider (not `libkrun`), macOS 13+, and a rootful machine for kind.
Changes to `containers.conf` only apply to newly created machines.

```shell
softwareupdate --install-rosetta
podman machine stop
podman machine rm
podman machine init --rootful --cpus 4 --memory 8192
podman machine start
```

Verify Rosetta (not QEMU) handles x86_64:

```shell
podman machine inspect | grep -i -E 'rosetta|provider'
podman machine ssh ls /proc/sys/fs/binfmt_misc    # want "rosetta", not "qemu-x86_64"
podman run --rm --platform linux/amd64 alpine uname -m   # no "qemu:" output
```

If a `qemu-x86_64` handler is still registered, remove it:

```shell
podman machine ssh
sudo sh -c 'echo -1 > /proc/sys/fs/binfmt_misc/qemu-x86_64'
```

Do not run `tonistiigi/binfmt --install`; it re-registers QEMU.

### 2. Recreate the kind cluster

```shell
kind delete cluster
export KIND_EXPERIMENTAL_PROVIDER=podman
kind create cluster
```

The kind node runs as native arm64; only the Valkey pods run x86_64 through Rosetta.
To inspect binfmt inside the node:

```shell
podman exec kind-control-plane ls /proc/sys/fs/binfmt_misc
```

### 3. Loading images

Pull with `--platform linux/amd64`, then `podman save` and `kind load image-archive`,
or let the cluster pull from the registry directly.

### 4. If it still crashes under Rosetta

Run the binary outside the operator:

```shell
podman run --rm --platform linux/amd64 --entrypoint sh <valkey-image> -c 'valkey-server --version'
```

A crash here means the binary uses CPU instructions Rosetta does not support (e.g. AVX).
Ask Broadcom for an arm64 build (check with `docker buildx imagetools inspect <image>`),
or use an x86_64 host.
