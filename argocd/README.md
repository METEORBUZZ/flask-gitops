# Argo CD GitOps Configuration

Argo CD AppProject aur App of Apps plain Kubernetes YAML se Flask application
manage karte hain. Is setup mein Ingress/controller nahi hai; Flask `NodePort`
Service EC2 HTTP port 80 par KIND port mapping ke through reachable hoti hai.

## Install

KIND cluster ready hone ke baad repo root se:

```bash
./scripts/install-argocd.sh
kubectl -n argocd get applications
```

Script Argo CD `v3.6.6` install/wait karta hai, `project.yaml` apply karta hai,
aur `app-of-apps.yaml` se root Application create karta hai. Root Application
`flask-app.yaml` child Application ko Git se sync karta hai.

## Files and source

* `project.yaml`: GitHub source repository aur `flask-app` namespace allow
  karta hai; cluster-wide resources ki allowlist sirf Namespace tak limited hai.
* `app-of-apps.yaml`: GitHub `argocd/` path monitor karke child Application
  YAML apply karta hai; project/root YAML exclude hain.
* `flask-app.yaml`: `kubernetes/flask-app` plain YAML directory ko
  `flask-app` namespace mein sync karta hai.

Flask Application `main` branch track karti hai aur automated sync,
`selfHeal`, pruning aur namespace creation enable hain. `prune: true` ke
kaaran Git se manifest delete karna cluster resource delete kar sakta hai;
changes review karke push karein.

## GitHub repository

`REPLACE_WITH_OWNER` ko teen Argo YAML files mein actual GitHub username/org
se replace karke commit/push karein. Public repository credentials ke bina
clone hoti hai. Private repo use karne par Argo CD Settings → Repositories
mein read-only deploy key/PAT configure karein; secret Git mein commit na karein.

## Private dashboard access

Security Group mein Argo CD port expose na karein. EC2 par loopback-only
port-forward:

```bash
kubectl -n argocd port-forward --address 127.0.0.1 \
  svc/argocd-server 8443:443
```

Workstation se SSH tunnel:

```bash
ssh -i ./your-key.pem -L 8443:127.0.0.1:8443 ubuntu@EC2_PUBLIC_IP
```

`https://localhost:8443` visit karein. Initial password:

```bash
kubectl -n argocd get secret argocd-initial-admin-secret \
  -o jsonpath='{.data.password}' | base64 --decode
```

Login ke baad password rotate karein.

## Sync status and diagnostics

```bash
kubectl -n argocd get applications
kubectl -n argocd describe application flask-app
kubectl -n argocd logs deployment/argocd-repo-server
kubectl -n argocd logs deployment/argocd-application-controller
```

`OutOfSync` par repo URL, branch, path, YAML aur pushed commit verify karein.
`SyncFailed` par Application Conditions aur AppProject source/destination
allowlist check karein. `selfHeal` manual cluster changes ko Git state par
lautata hai; image rollback ke liye Deployment YAML ka image tag Git mein
revert karke push karein.

`project.yaml` App of Apps se excluded hai. Existing cluster mein project
policy update karne ke liye updated repo checkout se manually apply karein:

```bash
kubectl apply -f argocd/project.yaml
```
