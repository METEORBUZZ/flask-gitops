# Helm Charts (Hinglish)

Is folder mein Flask ka complete application chart aur official NGINX chart ke
version/values hain. Kubernetes resources ke liye Flask manifests ko manually
maintain nahi karna padta: Helm templates unhe generate karte hain aur Argo CD
rendered resources reconcile karta hai.

## Files ka role

* `flask-app/Chart.yaml`: chart name `flask-app`, chart package version
  `0.1.0`, aur app version `1.0.0`. Template change ke baad chart release
  publish karna ho to chart `version` increment karein. Docker image ka version
  alag `values.yaml` ke `image.tag` mein hai.
* `flask-app/values.yaml`: replicas, image repository/tag, container/service
  ports/type, ServiceAccount, environment, probes, Ingress, resources aur
  pod/container security configuration.
* `flask-app/.helmignore`: package banate waqt Git/editor temporary files ko
  ignore karta hai.
* `flask-app/templates/`: Deployment, ClusterIP Service, Ingress, ConfigMap,
  ServiceAccount aur shared `_helpers.tpl`.
* `nginx-ingress/Chart.yaml`: upstream F5 chart `2.9.2`, controller `5.8.2`
  ka version record. Argo CD official Helm repository se actual chart fetch
  karta hai; third-party templates copy nahi kiye gaye.
* `nginx-ingress/values.yaml`: official chart ke controller, IngressClass,
  NodePort, resource aur security overrides.

## Local render aur lint

`flask-gitops/` repo root se:

```bash
helm lint helm/flask-app
helm template flask-app helm/flask-app --namespace flask-app
helm template flask-app helm/flask-app --namespace flask-app \
  --set image.repository=docker.io/example/flask-gitops-demo \
  --set image.tag=1.0.1
helm package helm/flask-app
```

`helm lint` templates/metadata errors pakadta hai. `helm template` rendered
YAML terminal par deta hai; image override check karne ke liye `--set` use
karein. `helm package` `.tgz` artifact banata hai; Argo CD Git path se chart
read karta hai, package upload zaroori nahi.

Official NGINX chart ko inspect/render karne ke liye:

```bash
helm repo add --force-update nginx-stable https://helm.nginx.com/stable
helm repo update nginx-stable
helm show chart nginx-stable/nginx-ingress --version 2.9.2
NGINX_CHART_DIR="$(mktemp -d)"
helm pull nginx-stable/nginx-ingress --version 2.9.2 \
  --untar --untardir "${NGINX_CHART_DIR}"
helm lint "${NGINX_CHART_DIR}/nginx-ingress" \
  -f helm/nginx-ingress/values.yaml
helm template nginx-ingress nginx-stable/nginx-ingress \
  --version 2.9.2 --namespace ingress-nginx \
  -f helm/nginx-ingress/values.yaml
rm -rf "${NGINX_CHART_DIR}"
```

Rendered NGINX Service NodePort 30080/30443 aur IngressClass `nginx` check
karein. `helm/nginx-ingress/values.yaml` standard upstream values format mein
hai, isliye Argo CD ise official chart ke saath directly consume karta hai.

## `helm install` / `helm upgrade --install` aur Argo CD

Standalone test cluster par Helm lifecycle samajhne ke liye:

```bash
helm upgrade --install flask-app helm/flask-app \
  --namespace flask-app --create-namespace \
  --set image.repository=docker.io/YOUR_DOCKERHUB_USER/flask-gitops-demo \
  --set image.tag=1.0.0
helm list --namespace flask-app
```

F5 NGINX chart ka manual equivalent:

```bash
helm upgrade --install nginx-ingress nginx-stable/nginx-ingress \
  --version 2.9.2 --namespace ingress-nginx --create-namespace \
  -f helm/nginx-ingress/values.yaml
```

Yeh commands **separate test cluster** ke liye hain. Argo CD cluster mein
manual install/upgrade na karein; Argo rendered manifests ko own karta hai.
Warna Helm aur Argo resource ownership/drift conflict kar sakte hain.

## Rollback

Manual Helm release mein `helm history`/`helm rollback` supported hote hain.
Argo CD-managed app ke liye authoritative rollback Git revert hai:

```bash
git revert <commit-that-updated-the-image-tag>
git push origin main
```

Ya `values.yaml` mein pehle se pushed image tag wapas set karke commit/push
karein. Argo CD automatically desired state sync karega; Argo app par
`helm rollback` use na karein.
