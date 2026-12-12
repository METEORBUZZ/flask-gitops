# Flask GitOps on AWS EC2 — Docker, KIND, Kubernetes YAML and Argo CD

Yeh project Ubuntu 24.04 EC2 par single-node KIND Kubernetes cluster chalata
hai. Developer Flask image ko manually Docker Hub par build/push karta hai.
Argo CD GitHub GitOps repository se plain Kubernetes YAML read karke Flask
application ko automatically deploy aur reconcile karta hai. App EC2 ke HTTP
port 80 se seedha Kubernetes `NodePort` Service par pahunchti hai; koi
proxy/Ingress layer nahi hai.

**CD only:** koi CI pipeline, GitHub Actions, Jenkins, automatic image build,
ya automatic image push nahi. Helm ya Ingress resources is project mein nahi
hain.

> KIND on EC2 learning/lab setup hai, production HA Kubernetes cluster nahi.
> EC2 deployment yahan execute nahi kiya gaya; fresh instance par commands
> chala kar output verify karein.

## Architecture

```mermaid
flowchart LR
    Dev["Developer"] -->|"manual Docker build / push"| Hub["Docker Hub"]
    Dev -->|"Kubernetes YAML commit / push"| Git["GitHub GitOps repo"]
    Git -->|"poll and reconcile"| Argo["Argo CD"]
    Argo -->|"apply plain YAML"| Kind["KIND on Ubuntu EC2"]
    Hub -->|"image pull"| App["Flask Deployment"]
    Client["HTTP client"] -->|"EC2 :80 → KIND NodePort :30080"| Service["Flask NodePort Service"]
    Service --> App
    Kind --- Argo
```

Argo CD ka App of Apps root `argocd/` directory se Flask Application banata
hai. Child app `kubernetes/flask-app/` manifests ko automatically sync karta
hai. `selfHeal` manual drift ko Git state par lautata hai aur `prune` Git se
hataye gaye resources delete karta hai.

## Repository structure

```text
flask-app/
├── app.py
├── requirements.txt
├── Dockerfile
├── .dockerignore
└── README.md

flask-gitops/
├── README.md
├── install.sh
├── cleanup.sh
├── argocd/
│   ├── project.yaml
│   ├── app-of-apps.yaml
│   ├── flask-app.yaml
│   └── README.md
├── kind/
│   └── kind-config.yaml
├── kubernetes/
│   └── flask-app/
│       ├── configmap.yaml
│       ├── serviceaccount.yaml
│       ├── deployment.yaml
│       └── service.yaml
└── scripts/
    ├── install-docker.sh
    ├── install-kubectl.sh
    ├── install-kind.sh
    ├── install-argocd.sh
    ├── create-cluster.sh
    ├── verify.sh
    └── cleanup.sh
```

## Versions and network

| Component | Version/configuration |
|---|---|
| OS | Ubuntu Server 24.04 LTS |
| KIND | `v0.33.0` |
| KIND Kubernetes node | `v1.37.0`, image pinned by digest in `kind/kind-config.yaml` |
| kubectl | `v1.37.4` |
| Argo CD | `v3.6.6` |
| Flask image | `docker.io/pramodtopzz/flask-gitops-demo:1.0.0` |
| HTTP path | EC2 `80` → KIND control-plane `30080` → Flask Service `NodePort 30080` |

No HTTPS listener/certificate is configured. Add TLS only after separately
choosing and configuring a TLS termination approach.

## 1. AWS EC2 setup

AWS Console mein:

1. Ubuntu Server 24.04 LTS instance launch karein. Is lab ke liye `t3.large`
   (2 vCPU, 8 GiB RAM) ya larger instance aur at least 30 GiB gp3 disk use
   karein. KIND + Argo CD ko memory aur disk chahiye.
2. Public IPv4 assign karein; stable address chahiye to Elastic IP associate
   karein.
3. Security Group inbound rules:

   | Port | Source | Purpose |
   |---|---|---|
   | TCP 22 | Aapka public IP `/32` | SSH |
   | TCP 80 | Intended users; demo ke liye `0.0.0.0/0` if public access chahiye | HTTP app |

   Kubernetes API `6443`, Argo CD `8443`, Docker socket/`2375`, aur NodePort
   range ko internet par expose **mat** karein. Outbound internet Docker Hub,
   GitHub aur package downloads ke liye chahiye.
4. Workstation se connect karein:

   ```bash
   chmod 400 ./your-key.pem
   ssh -i ./your-key.pem ubuntu@EC2_PUBLIC_IP
   ```

`EC2_PUBLIC_IP` aur key filename replace karein. SSH timeout ho to key,
public IP, route aur Security Group source IP check karein.

## 2. Flask image manually build aur push karein

Docker Hub username `pramodtopzz` hai. Current deployment image:
`docker.io/pramodtopzz/flask-gitops-demo:1.0.0`. Public image pehle se push
hai; fresh code ke liye manual process:

```bash
cd flask-app
docker build --pull -t flask-gitops-demo:1.0.0 .
docker run --rm -d --name flask-app-local \
  -p 127.0.0.1:5000:5000 flask-gitops-demo:1.0.0
curl -fsS http://127.0.0.1:5000/healthz
docker rm -f flask-app-local
docker login --username pramodtopzz
docker tag flask-gitops-demo:1.0.0 \
  docker.io/pramodtopzz/flask-gitops-demo:1.0.0
docker push docker.io/pramodtopzz/flask-gitops-demo:1.0.0
```

`docker login` par password/access token interactive prompt mein enter
karein. Health check ka expected output `{"status":"ok"}` hai. Docker Hub par
repository public rakhein, ya private image ke liye secure `imagePullSecret`
configure karein; secret ko Git mein commit na karein.

## 3. GitHub repositories configure karein

Do separate GitHub repositories banayein: `flask-app` aur `flask-gitops`.
Simple setup ke liye GitOps repository public rakhein. Private repository
ke liye Argo CD mein read-only deploy key/credential add karni hogi; password
ya token YAML mein na rakhein.

GitOps directory se placeholders ko actual GitHub username/org se replace karein:

```bash
cd flask-gitops
export GITHUB_OWNER="YOUR_GITHUB_USERNAME_OR_ORG"
python3 - <<'PY'
import os
from pathlib import Path

owner = os.environ["GITHUB_OWNER"]
if not owner or owner.startswith("YOUR_"):
    raise SystemExit("GITHUB_OWNER ko actual GitHub owner se set karein")

for name in (
    "argocd/project.yaml",
    "argocd/app-of-apps.yaml",
    "argocd/flask-app.yaml",
):
    path = Path(name)
    text = path.read_text(encoding="utf-8")
    if "REPLACE_WITH_OWNER" not in text:
        raise SystemExit(f"GitHub placeholder nahi mila: {name}")
    path.write_text(text.replace("REPLACE_WITH_OWNER", owner), encoding="utf-8")
print("GitHub source URLs updated.")
PY
```

Verify:

```bash
grep -n 'REPLACE_WITH_OWNER' argocd/*.yaml
```

Koi match nahi aana chahiye. Dono repos ko push karein (freshly create kiye
repos empty rakhein, GitHub se pre-created README na add karein). Agar folders
pehle se cloned hain aur `origin` configured hai, `git init` aur
`git remote add` skip karke changes commit/push karein:

```bash
# flask-gitops repository root
git init -b main
git add .
git commit -m "Add Kubernetes YAML GitOps deployment"
git remote add origin "https://github.com/${GITHUB_OWNER}/flask-gitops.git"
git push -u origin main

# application repository ko separately push karein
cd ../flask-app
git init -b main
git add .
git commit -m "Add Flask demo application"
git remote add origin "https://github.com/${GITHUB_OWNER}/flask-app.git"
git push -u origin main
```

GitOps push se pehle confirm karein ki GitHub URLs configured hain aur Docker
Hub image available hai.

## 4. EC2 par tools aur cluster install karein

EC2 par GitOps repository clone karein:

```bash
sudo apt-get update
sudo apt-get install -y git
export GITHUB_OWNER="YOUR_GITHUB_USERNAME_OR_ORG"
git clone "https://github.com/${GITHUB_OWNER}/flask-gitops.git"
cd flask-gitops
chmod +x install.sh cleanup.sh scripts/*.sh
./install.sh
```

`install.sh` Ubuntu 24.04 check karta hai; Docker Engine install/enable karta
hai; `kubectl`, KIND aur YAML validation dependency install karta hai; phir
KIND cluster, Argo CD aur App of Apps bootstrap karta hai. Is setup mein
Helm/Ingress install nahi hota.

Docker installer user ko `docker` group mein add karta hai. Agar script Docker
permission par rukta hai, SSH logout/reconnect karke `./install.sh` dobara
chalayein. `docker` group root-equivalent access deta hai.

Manual install order:

```bash
./scripts/install-docker.sh
# Docker group permission ke liye SSH reconnect karein
./scripts/install-kubectl.sh
./scripts/install-kind.sh
./scripts/create-cluster.sh
./scripts/install-argocd.sh
```

Expected checks:

```bash
docker version
docker run --rm hello-world
kind get clusters
kubectl cluster-info --context kind-flask-gitops
kubectl get nodes
kubectl -n argocd get pods
kubectl -n argocd get applications
```

KIND config control-plane container ke port `30080` ko EC2 host port `80` se
map karta hai. Security Group mein TCP 80 hi application ke liye allow karein;
Kubernetes NodePort range ko separately internet par expose na karein.

## 5. Argo CD dashboard private access

Argo CD dashboard ko public Security Group, NodePort ya Ingress se expose
**na** karein. EC2 par:

```bash
kubectl -n argocd port-forward --address 127.0.0.1 \
  svc/argocd-server 8443:443
```

Workstation ke separate terminal se SSH tunnel:

```bash
ssh -i ./your-key.pem -L 8443:127.0.0.1:8443 ubuntu@EC2_PUBLIC_IP
```

Browser mein `https://localhost:8443` kholein. Initial password EC2 shell se:

```bash
kubectl -n argocd get secret argocd-initial-admin-secret \
  -o jsonpath='{.data.password}' | base64 --decode
echo
```

Login ke baad password rotate karein; Git mein kabhi store na karein.

## 6. Kubernetes resources aur Argo CD

`kubernetes/flask-app/` ke manifests:

* `configmap.yaml`: non-secret environment configuration.
* `serviceaccount.yaml`: dedicated ServiceAccount; API token automount
  disabled hai.
* `deployment.yaml`: 2 replicas, Docker Hub image, port `5000`, resource
  requests/limits, health probes aur non-root/read-only security context.
  Nayi image publish karne ke baad yahin image tag update karein.
* `service.yaml`: `NodePort` Service; port `80` ko container port `5000` se
  connect karta hai aur NodePort `30080` use karta hai.

`argocd/project.yaml` source repository aur `flask-app` destination namespace
restrict karta hai. `argocd/app-of-apps.yaml` child Application YAML ko Git se
sync karta hai. Flask Application `kubernetes/flask-app/` ko monitor karti
hai, automated sync/self-heal/prune aur namespace creation enabled hain.

Status aur rollout:

```bash
kubectl -n argocd get applications
kubectl -n argocd describe application flask-app
kubectl -n flask-app get pods,service
kubectl -n flask-app rollout status deployment/flask-app
```

Application `Synced/Healthy` aur pods `Ready` hone chahiye.

## 7. App access aur GitOps image update

EC2 ke andar:

```bash
curl -i http://127.0.0.1/
curl -i http://127.0.0.1/healthz
```

External client se:

```bash
curl -i http://EC2_PUBLIC_IP/
```

Expected: HTTP `200`; `/healthz` body `{"status":"ok"}`. Browser/domain access
ke liye DNS A record ko EC2 public IP par point karein.

Nayi release ka manual CD workflow:

1. Flask Docker image manually build/tag/push karein.
2. `kubernetes/flask-app/deployment.yaml` mein immutable image tag badlein.
3. Git commit/push karein.
4. Argo CD commit detect karke Deployment sync karega.
5. `kubectl -n flask-app rollout status deployment/flask-app` se verify karein.

Rollback ke liye Git mein image tag ko pichle known-good tag par wapas set
karke push karein ya change revert karein. Manual Kubernetes edit ko
`selfHeal` Git desired state par restore karega.

### Pehle wali controller deployment se migrate kar rahe hain?

GitOps changes push karne ke baad root Application purani child Application
aur Flask Ingress ko prune karegi. Cleanup complete hone tak wait karein:

```bash
kubectl -n argocd get applications
kubectl get clusterrole nginx-ingress
kubectl -n ingress-nginx get all
```

`nginx-ingress` Application/ClusterRole remove ho chuke hon aur dedicated
`ingress-nginx` namespace mein koi workload na ho tab hi us namespace ko
delete karein:

```bash
kubectl delete namespace ingress-nginx
```

AppProject root Application se exclude hai, isliye EC2 repo checkout update
karke uski nayi restriction manually apply karein:

```bash
git pull --ff-only
kubectl apply -f argocd/project.yaml
```

## 8. Validation

```bash
./scripts/verify.sh
```

Script YAML syntax, Argo source/sync settings, image/service ports, KIND
mapping, Docker daemon, node readiness, Argo app health, Deployment endpoints
aur host-port HTTP health response check karta hai. Failure par non-zero exit
aur specific error deta hai.

## 9. Troubleshooting

```bash
docker info
kind get clusters
kubectl get nodes -o wide
kubectl -n argocd get applications
kubectl -n flask-app get pods,service,endpoints
```

| Error | Identify | Fix and verify |
|---|---|---|
| Docker permission denied | `id; docker info` | SSH logout/reconnect so `docker` group membership applies; `docker run --rm hello-world` |
| Docker daemon unavailable | `sudo systemctl status docker --no-pager` | `sudo systemctl enable --now docker`; logs: `sudo journalctl -u docker -n 100 --no-pager`; verify `docker info` |
| KIND create fails / port in use | `docker ps -a; df -h; free -h; sudo ss -lntp` | Docker access/disk/memory free karein; host port 80 conflict resolve karke `./scripts/create-cluster.sh` |
| Node `NotReady` | `kubectl describe node; docker logs flask-gitops-control-plane; df -h` | Resource/disk issue resolve karein; `kubectl wait --for=condition=Ready node --all --timeout=180s` |
| `kubectl` connection refused | `kubectl config current-context; kind get clusters` | `kind export kubeconfig --name flask-gitops`; `kubectl config use-context kind-flask-gitops`; verify `kubectl cluster-info` |
| Argo `OutOfSync` / `ComparisonError` | `kubectl -n argocd describe app flask-app` | Git URL, `main` branch, source path, YAML syntax, and GitHub reachability verify karein; commit/push ke baad refresh karein |
| Argo `SyncFailed` | `kubectl -n argocd describe app flask-app` | AppProject source/destination allowlist check karein; `kubectl -n argocd logs deployment/argocd-application-controller` |
| `ImagePullBackOff` | `kubectl -n flask-app describe pod POD_NAME` | Image/tag Docker Hub par public/present ho; deployment YAML update/push karein; private image ke liye non-Git `imagePullSecret` configure karein |
| `CrashLoopBackOff` / probes fail | `kubectl -n flask-app logs deployment/flask-app --previous; kubectl -n flask-app describe pod POD_NAME` | Image app port `5000`, `/healthz`, `/readyz` support karti ho; resources/logs check karke image/YAML fix push karein |
| Service no endpoints | `kubectl -n flask-app get pods --show-labels; kubectl -n flask-app describe svc flask-app` | Deployment labels Service selector se match karein; rollout complete aur readiness probe pass honi chahiye |
| External HTTP blocked | EC2 par `curl -v http://127.0.0.1/`; client se `curl -v http://EC2_PUBLIC_IP/` | KIND mapping `80→30080`, `docker port flask-gitops-control-plane 30080/tcp`, host firewall aur Security Group TCP 80 verify karein |
| Disk/memory pressure | `df -h; free -h; docker system df; kubectl describe node` | EC2 disk/instance size badhayein; unused Docker resources review karke clean karein; critical containers/volumes blind delete na karein |

Argo CD logs:

```bash
kubectl -n argocd logs deployment/argocd-repo-server
kubectl -n argocd logs deployment/argocd-application-controller
```

Private GitHub source ke liye Argo CD Settings → Repositories mein
least-privilege read-only deploy credential add karein. Credentials ko repo
manifest, shell history, ya README mein na daalein.

## 10. Cleanup

```bash
./cleanup.sh
```

Non-interactive explicit confirmation:

```bash
./cleanup.sh --yes
```

Script App of Apps/Argo resources delete karke KIND cluster remove karta hai.
Yeh EC2 instance, GitHub repository, Docker Hub image ya AWS resources delete
nahi karta. AWS Console se EC2 terminate karna alag action hai.
