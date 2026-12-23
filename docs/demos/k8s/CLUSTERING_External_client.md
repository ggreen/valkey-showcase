
```shell
kubectl config set-context --current --namespace=tanzu-for-valkey-on-kubernetes
```
```shell
kubectl apply -f deployments/cloud/k8/dataServices/valkey/cluster-9.1.yml
```
Deploy Envoy Proxy

```shell
kubectl apply -f deployments/cloud/k8/dataServices/valkey/proxy/envoy.yml
```
Deploy Valkey Proxy


```shell
kubectl apply -f deployments/cloud/k8/dataServices/valkey/proxy/valkey-proxy.yml
```




```shell
kubectl get services 
```


```shell
k port-forward service/my-valkey-cluster 6379:6379

k port-forward service/envoy-valkey-external 6379:6379
```

```shell
podman inspect -f '{{range .NetworkSettings.Networks}}{{.IPAddress}}{{end}}' kind-control-plane
```

Use Envoy Proxy

```shell
java -jar applications/customer-service/target/customer-service-0.0.1-SNAPSHOT.jar --spring.data.redis.host=localhost --spring.data.redis.port=6379 --server-port=8070
```

```shell
java -jar applications/customer-service/target/customer-service-0.0.1-SNAPSHOT.jar "--spring.data.redis.cluster.nodes=10.89.5.5:6379" --server-port=8070
```


```shell
open http://localhost:8070
```