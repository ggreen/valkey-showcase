kubectl apply -f https://github.com/cert-manager/cert-manager/releases/download/v1.21.3/cert-manager.yaml

kubectl get pods -n cert-manager

kubectl rollout status deployment/cert-manager -n cert-manager --timeout=120s && \
kubectl rollout status deployment/cert-manager-cainjector -n cert-manager --timeout=120s && \
kubectl rollout status deployment/cert-manager-webhook -n cert-manager --timeout=120s

helm registry login tanzu-valkey.packages.broadcom.com \
   --username=$BROADCOM_MAVEN_USERNAME \
   --password=$TANZU_VALKEY_PASSWORD


helm pull oci://tanzu-valkey.packages.broadcom.com/tanzu-valkey-helm --version 3.6.1 --untar --untardir /tmp


kubectl create namespace tanzu-for-valkey-on-kubernetes

kubectl create secret docker-registry valkey-registry-secret \
   --docker-server=https://tanzu-valkey.packages.broadcom.com/ \
   --docker-username=$BROADCOM_MAVEN_USERNAME \
   --docker-password=$TANZU_VALKEY_PASSWORD \
   --namespace=tanzu-for-valkey-on-kubernetes

helm install valkey-operator /tmp/tanzu-valkey-helm \
   -n tanzu-for-valkey-on-kubernetes \
   --wait