# Argo CD Setup and GitOps (Hinglish)

Yahan `AppProject`, Flask Helm Application, official NGINX Helm Application
aur App of Apps root application define hain.

## Install

KIND cluster ready hone ke baad:

```bash
./scripts/install-argocd.sh
```

Script official Argo CD `v3.6.6` install karta hai, Deployments ready hone ka
wait karta hai, `project.yaml` apply karta hai, aur root
`app-of-apps.yaml` bootstrap karta hai.

Manual equivalent:

```bash
kubectl create namespace argocd
kubectl apply -n argocd \
  -f https://raw.githubusercontent.com/argoproj/argo-cd/v3.6.6/manifests/install.yaml
kubectl -n argocd wait --for=condition=Available deployment \
  --all --timeout=10m
kubectl apply -f argocd/project.yaml
kubectl apply -f argocd/app-of-apps.yaml
```

`argocd/project.yaml` mein GitHub `REPLACE_WITH_OWNER` value ko push karne se
pehle actual owner se replace karna zaroori hai. Public Git repo Argo CD
credentials ke bina clone hota hai. Private repo use karne par UI ke
**Settings > Repositories** mein read-only deploy key/PAT configure karein;
secret ko YAML/ Git mein commit na karein.

## Dashboard private rakhein

Public Security Group rule/NodePort/Ingress mat banayein. EC2 par:

```bash
kubectl -n argocd port-forward --address 127.0.0.1 \
  svc/argocd-server 8443:443
```

Workstation se separate SSH tunnel:

```bash
ssh -i ./your-key.pem -L 8443:127.0.0.1:8443 ubuntu@EC2_PUBLIC_IP
```

`https://localhost:8443` open karein. Initial password:

```bash
kubectl -n argocd get secret argocd-initial-admin-secret \
  -o jsonpath='{.data.password}' | base64 --decode
```

Login ke baad password rotate karein aur Git mein kabhi na rakhein.

## Helm integration aur sources

* `flask-app.yaml`: GitHub repo, path `helm/flask-app`, destination
  `flask-app`, Helm release `flask-app`.
* `nginx-ingress.yaml`: official F5 chart repo
  `https://helm.nginx.com/stable`, chart `nginx-ingress`, version `2.9.2`.
  Git source reference `values` se `$values/helm/nginx-ingress/values.yaml`
  load hota hai.
* `app-of-apps.yaml`: GitHub repo ke `argocd/` folder se child apps banata
  hai; root aur manually bootstrap project file exclude hain.
* `project.yaml`: allowed source repos aur namespaces `flask-app`,
  `ingress-nginx` tak constrain karta hai.

Dono child apps mein automated sync, `selfHeal`, `prune`,
`CreateNamespace=true` aur `PruneLast=true` set hain. Argo CD Helm ko
`helm template` jaisa rendering engine banata hai; cluster objects ka lifecycle
Argo CD maintain karta hai.

## Sync aur self-heal

Git mein values/template commit aur push karne par Argo CD repo poll karke
desired manifests render/sync karta hai. `selfHeal: true` manual kubectl
changes ko Git state par lautata hai. `prune: true` Git se hataye gaye
resources delete karta hai. Flask image update ke liye:

1. Image ko manually Docker Hub par push karein.
2. `helm/flask-app/values.yaml` mein `image.tag` update karein.
3. Git commit/push karein.
4. `kubectl -n argocd get applications` aur rollout check karein.

## Diagnostics

```bash
kubectl -n argocd get applications
kubectl -n argocd describe application flask-app
kubectl -n argocd describe application nginx-ingress
kubectl -n argocd logs deployment/argocd-repo-server
kubectl -n argocd logs deployment/argocd-application-controller
```

* `ComparisonError`: source path, branch, chart version, Git URL aur remote
  Helm repository reachability check karein.
* `SyncFailed`: Application Conditions dekhein; AppProject source/destination
  allowlist aur private Git credentials verify karein.
* `OutOfSync`: Git commit actually push hua ho; Argo refresh karein. Manual
  changes self-heal se revert hongi.
* `ImagePullBackOff`: Flask chart values mein repository/tag Docker Hub par
  maujood honi chahiye; private images ke liye separate pull secret lagega.

High-level tests ke liye repo root se `./scripts/verify.sh` chalayein. Cleanup
root Application delete karke child apps/workloads cascade karta hai:

```bash
./cleanup.sh
```
