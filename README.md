# AWS EC2 par Flask GitOps (Docker + KIND + Helm + Argo CD)

Yeh repository Ubuntu 24.04 EC2 par ek single-node KIND Kubernetes cluster
banata hai aur Docker Hub se manually push ki gayi Flask image ko deploy karta
hai. Argo CD GitHub repository ko watch karta hai aur **dono Helm applications**
(Flask aur official F5 NGINX Ingress Controller) ko automatically reconcile
karta hai.

**CD only:** Docker image build, tag aur push developer manually karega. Is
project mein GitHub Actions, Jenkins, GitLab CI, CI pipeline, automatic Docker
build ya automatic Docker push nahi hai.

> **NGINX lifecycle:** Kubernetes community `ingress-nginx` project March 2026
> mein retire ho gaya. Is deployment mein F5 ka maintained NGINX Ingress
> Controller chart use hota hai. KIND single host par demo/lab ke liye hai,
> highly available production cluster nahi. Production workload se pehle F5
> support matrix aur apni availability/security requirements verify karein.

## Architecture

```mermaid
flowchart LR
    Dev["Developer"] -->|"manual docker build/tag/push"| Hub["Docker Hub"]
    Dev -->|"Helm values/templates commit"| Git["GitHub GitOps repo"]
    Git -->|"poll + reconcile"| Argo["Argo CD"]
    Argo -->|"Helm template + sync"| Kind["KIND on Ubuntu EC2"]
    Hub -->|"image pull"| App["Flask Deployment"]
    Client["HTTP client"] -->|"EC2 :80 / Host flask.local"| NGINX["F5 NGINX Ingress"]
    NGINX -->|"ClusterIP Service"| App
    Kind --- Argo
```

Argo CD Helm ko chart templates render karne ke liye use karta hai; resource
lifecycle Argo CD manage karta hai. `helm install` se same cluster mein
parallel release create **na** karein. Flask chart is repository mein hai;
NGINX chart F5 ke official Helm repo se pinned version par fetch hota hai.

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
├── helm/
│   ├── flask-app/
│   │   ├── Chart.yaml
│   │   ├── values.yaml
│   │   ├── .helmignore
│   │   └── templates/
│   │       ├── _helpers.tpl
│   │       ├── configmap.yaml
│   │       ├── deployment.yaml
│   │       ├── service.yaml
│   │       ├── ingress.yaml
│   │       └── serviceaccount.yaml
│   ├── README.md
│   └── nginx-ingress/
│       ├── Chart.yaml
│       └── values.yaml
├── argocd/
│   ├── project.yaml
│   ├── flask-app.yaml
│   ├── nginx-ingress.yaml
│   ├── README.md
│   └── app-of-apps.yaml
├── kind/
│   └── kind-config.yaml
└── scripts/
    ├── install-docker.sh
    ├── install-kubectl.sh
    ├── install-kind.sh
    ├── install-helm.sh
    ├── install-argocd.sh
    ├── create-cluster.sh
    ├── verify.sh
    └── cleanup.sh
```

`helm/nginx-ingress/Chart.yaml` records the upstream chart/app versions.
`argocd/nginx-ingress.yaml` fetches the actual official chart directly and
reads the Git-hosted values through Argo CD's multi-source feature. Upstream
templates are not copied into this repository.

## Pinned versions and compatibility

| Tool/component | Version |
|---|---|
| OS | Ubuntu Server 24.04 LTS |
| KIND | `v0.33.0` |
| Kubernetes node image | `kindest/node:v1.37.0@sha256:a1ed56cfb0e7b93589bdf97c8cd566405a265939e3620fc4f5de89adff580ae5` |
| kubectl | `v1.37.4` |
| Helm CLI | `v3.19.0` |
| Argo CD | `v3.6.6` |
| Flask chart | `helm/flask-app`, chart `0.1.0` |
| F5 NGINX chart | `nginx-ingress` `2.9.2` |
| F5 NGINX Controller | `5.8.2` |

F5 controller `5.8.2` has Kubernetes `1.30–1.37` in its tested matrix. KIND
`v0.33.0` ships a Kubernetes `1.37.0` node image (pinned by digest). The
official NGINX Helm repo index was checked for chart `2.9.2`. Upgrades should
be deliberate: verify upstream compatibility/release notes, update chart
version in Argo CD and `helm/nginx-ingress/Chart.yaml` together, then test in a
non-production cluster. Install scripts target Ubuntu 24.04, and support
amd64/arm64 downloads where the upstream binary is available.

## Zero-to-deploy overview

1. AWS mein Ubuntu 24.04 EC2 launch karein; security group sirf SSH aur
   required public HTTP port allow kare.
2. `flask-app` aur `flask-gitops` ke alag GitHub repos banayein. Docker Hub par
   public `flask-gitops-demo` repo banayein.
3. Flask Docker image manually build/test/push karein.
4. `helm/flask-app/values.yaml` mein Docker Hub username/tag set karein aur
   `argocd/*.yaml` mein GitHub owner set karke GitOps repo push karein.
5. EC2 par GitOps repo clone karke `./install.sh` chalayen. Docker group
   update ke baad SSH reconnect ki zaroorat pade to reconnect karke script
   dobara chalayein.
6. `./scripts/verify.sh` chalayein aur public access ko `curl` se check karein.

Detailed commands niche diye gaye hain.

## 1. AWS EC2 aur Security Group

AWS console mein:

1. Ubuntu Server 24.04 LTS, x86_64 image launch karein. `t3.large` (2 vCPU,
   8 GiB RAM) ya bada instance aur kam se kam 30 GiB gp3 disk use karein.
   Argo CD + KIND ke liye memory/disk reserve rakhein.
2. Public IPv4 assign karein. Stable address ke liye Elastic IP associate
   kar sakte hain.
3. Inbound Security Group rules:

   | Port | Source | Kyon |
   |---|---|---|
   | TCP 22 | Aapka public IP `/32` | SSH |
   | TCP 80 | Intended client CIDR; public demo ke liye `0.0.0.0/0` | HTTP app |

   Is demo mein TLS certificate configured nahi hai; isliye 443 expose karna
   zaroori nahi. Kubernetes API 6443, Argo CD 8443, NodePort range, Docker
   socket/2375 ko public **mat** karein. Outbound internet allow rakhein.
4. Key pair ko safe rakhein. Apne workstation se:

   ```bash
   chmod 400 ./your-key.pem
   ssh -i ./your-key.pem ubuntu@EC2_PUBLIC_IP
   ```

`EC2_PUBLIC_IP` replace karein. Successful connection par Ubuntu shell
dikhega. SSH timeout aaye to key path/permissions, route, public IP aur
Security Group source CIDR verify karein.

## 2. GitHub repositories aur manual Docker image

### GitHub repos create karein

Do alag empty repositories banayein:

* `flask-app`: application code aur Dockerfile.
* `flask-gitops`: Helm charts aur Argo CD configuration.

Simple start ke liye GitOps repo public rakhein. Private repo use karne par
Argo CD mein read-only deploy key/token ko repository credential ke roop mein
securely configure karein; secret ko Git mein kabhi commit na karein.

### Docker Hub image manually build/push karein

Docker Hub username `pramodtopzz` ka public `flask-gitops-demo` repository
use ho raha hai. `flask-app/` folder se local image manually test karein:

```bash
docker build --pull -t flask-gitops-demo:1.0.0 .
docker run --rm -d --name flask-demo -p 127.0.0.1:5000:5000 flask-gitops-demo:1.0.0
curl -fsS http://127.0.0.1:5000/healthz
docker rm -f flask-demo
docker login --username pramodtopzz
docker buildx build --platform linux/amd64,linux/arm64 \
  --tag docker.io/pramodtopzz/flask-gitops-demo:1.0.0 --push .
```

Docker login password/access token interactive prompt mein enter karein.
Buildx command amd64 EC2 aur arm64 hosts dono ke liye image manually build
karke push karta hai. Expected health response `{"status":"ok"}`. Yeh manual
image lifecycle hai; koi pipeline nahi.

### GitOps values aur repo push karein

`helm/flask-app/values.yaml`:

```yaml
image:
  repository: docker.io/pramodtopzz/flask-gitops-demo
  tag: "1.0.0"
```

Charon `argocd/*.yaml` files mein `REPLACE_WITH_OWNER` ko GitHub owner/org se
replace karein. GitOps folder mein initial commit aur push:

```bash
cd flask-gitops
git init -b main
git add .
git commit -m "Add Helm-based GitOps deployment"
git remote add origin https://github.com/GITHUB_OWNER/flask-gitops.git
git push -u origin main
```

Application folder ke parent se `flask-app` repo ko alag push karein:

```bash
cd flask-app
git init -b main
git add .
git commit -m "Add Flask demo application"
git remote add origin https://github.com/GITHUB_OWNER/flask-app.git
git push -u origin main
```

`GITHUB_OWNER` replace karein; GitHub authentication prompt par apne authorized
credential use karein. GitOps repo mein placeholders nahi hone chahiye aur
Docker Hub image pehle se push honi chahiye.

## 3. EC2 tools aur cluster install

Ubuntu shell mein Git available hona chahiye. Agar installed nahi hai:

```bash
sudo apt-get update
sudo apt-get install -y git
```

GitOps repo ko EC2 par clone karein:

```bash
git clone https://github.com/GITHUB_OWNER/flask-gitops.git
cd flask-gitops
```

Owner replace karein. Install script yeh kaam karega:

* Ubuntu packages + Docker Engine install/enable;
* pinned `kubectl`, KIND, Helm install;
* Docker group permission check;
* KIND cluster port mapping ke saath create;
* Argo CD install karke AppProject aur App of Apps apply.

Chalayein:

```bash
chmod +x install.sh cleanup.sh scripts/*.sh
./install.sh
```

`install.sh` `python3-yaml` bhi install karta hai, jiska verify script YAML
syntax check ke liye use karta hai. Agar Docker group permission ke liye
installer rukta hai, SSH logout/reconnect karke repo mein dobara:

```bash
cd flask-gitops
./install.sh
```

Expected: KIND control-plane `Ready`, Argo CD deployments available, root
Application created. Child Applications ko reconcile hone ke liye kuch minute
dein. Installers ko manually chalane ka order:

```bash
./scripts/install-docker.sh
./scripts/install-kubectl.sh
./scripts/install-kind.sh
./scripts/install-helm.sh
./scripts/create-cluster.sh
./scripts/install-argocd.sh
```

`install-argocd.sh` official Argo CD `v3.6.6` install karta hai aur
`argocd/project.yaml` + `argocd/app-of-apps.yaml` apply karta hai.

### Docker verify

```bash
docker version
docker run --rm hello-world
sudo systemctl status docker --no-pager
```

Expected: client/server versions aur `Hello from Docker!`.

### KIND / Kubernetes verify

```bash
kind get clusters
kubectl cluster-info --context kind-flask-gitops
kubectl get nodes -o wide
```

Expected cluster `flask-gitops`; node
`flask-gitops-control-plane` `Ready`.

## 4. Argo CD UI ko private access

Dashboard ko public Security Group/Ingress/NodePort se expose **na** karein.
EC2 ke ek SSH session mein:

```bash
kubectl -n argocd port-forward --address 127.0.0.1 svc/argocd-server 8443:443
```

Workstation ke doosre terminal mein SSH tunnel:

```bash
ssh -i ./your-key.pem -L 8443:127.0.0.1:8443 ubuntu@EC2_PUBLIC_IP
```

Browser mein `https://localhost:8443` kholein. Initial password EC2 par:

```bash
kubectl -n argocd get secret argocd-initial-admin-secret \
  -o jsonpath='{.data.password}' | base64 --decode
echo
```

Password ko login ke baad rotate karein; Git mein store na karein. Port forward
loopback se bind hai, internet par publicly available nahi.

## 5. Helm charts aur Argo CD deployment

### Flask Helm Chart

`helm/flask-app/Chart.yaml` chart ka naam/version declare karta hai.
`values.yaml` mein image, replicas, container/service ports, service type,
environment, probes, Ingress host/class/TLS, resources aur security context
configurable hain. `templates/` Deployment, Service, Ingress, ConfigMap aur
ServiceAccount render karta hai. App resources ke liye standalone Kubernetes
manifests nahi hain; Argo CD isi Helm chart ko deploy karta hai.

Local render/lint check:

```bash
helm lint helm/flask-app
helm template flask-app helm/flask-app --namespace flask-app
helm package helm/flask-app
```

Expected rendered resources: ServiceAccount, ConfigMap, Deployment, Service,
Ingress. `helm package` current directory mein versioned `.tgz` banata hai;
GitOps deployment ke liye package push karna zaroori nahi, kyunki Argo CD
repository path se chart render karta hai.

### Official NGINX Helm Chart

Installer F5 Helm repo register karta hai aur version verify karta hai.
Manually inspect/render (cluster par install **nahi** karein):

```bash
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

Argo CD same official repo + version `2.9.2` use karta hai. Values file Git
source se read hoti hai. Config mein `nginx` IngressClass aur NodePort 30080
(HTTP), 30443 (HTTPS) set hain; HTTPS listener ke liye is demo mein certificate
configure nahi hai.

### App of Apps kaise kaam karta hai

Pehle `project.yaml` bootstrap hota hai; woh allowed Git/Helm repositories aur
namespaces constrain karta hai. `app-of-apps.yaml` root app `argocd/` folder
watch karta hai, lekin khud aur project file exclude karta hai. Root app
`flask-app.yaml` aur `nginx-ingress.yaml` child Applications sync karta hai.
Dono child apps mein automated sync, self-heal, prune aur
`CreateNamespace=true` configured hain.

Check:

```bash
kubectl -n argocd get applications
kubectl -n ingress-nginx get pods,svc,ingressclass
kubectl -n flask-app get pods,svc,ingress,configmap,serviceaccount
kubectl -n flask-app rollout status deployment/flask-app
```

## 6. End-to-end verification

EC2 par verify script:

```bash
./scripts/verify.sh
```

Script Docker daemon/permission, source YAML syntax, Helm lint/render,
NGINX pinned image/NodePort, KIND node readiness, Argo CD child app health,
Flask Deployment/Service/Ingress aur HTTP request check karta hai. Failure par
specific diagnostic message deta hai aur non-zero exit hota hai.

EC2 par local HTTP test:

```bash
curl -i -H 'Host: flask.local' http://127.0.0.1/
curl -i -H 'Host: flask.local' http://127.0.0.1/healthz
```

Expected: `200 OK`, JSON application name `flask-gitops-demo`, health `ok`.
External client se:

```bash
curl -i -H 'Host: flask.local' http://EC2_PUBLIC_IP/
```

Security Group mein inbound TCP 80 client CIDR allow ho. Browser ke liye
`flask.local` ko EC2 IP par point karne wali temporary hosts-file entry banayein
ya DNS A record set karke `helm/flask-app/values.yaml` mein Ingress host
change/push karein.

## 7. GitOps CD workflow aur rollback

1. Developer Docker image manually build/tag/push karta hai.
2. `helm/flask-app/values.yaml` mein `image.tag` ko nayi immutable version par
   update karke GitHub push karein.
3. Argo CD Git poll/refresh mein commit detect karta hai, Helm templates render
   karta hai aur cluster resources sync karta hai.
4. Kubernetes rolling update karta hai; probes healthy pods ko traffic mein
   shamil karte hain.
5. `selfHeal: true` manual cluster drift ko Git state par lautata hai.
   `prune: true` Git se delete hui resources ko prune karta hai.

Rollback ke liye Git commit revert karein ya `image.tag` ko pehle se maujood
image tag par lautayein, phir push karein. Argo CD purani desired state par
sync karega. Argo-managed resources par direct `helm rollback` na chalayein.

## 8. Debugging guide

Pehle overall status:

```bash
kubectl get nodes
kubectl -n argocd get applications
kubectl -n ingress-nginx get pods,svc
kubectl -n flask-app get pods,svc,ingress,endpointslice
kubectl -n argocd describe application flask-app
```

| Error | Kyon / kaise pehchanein | Exact fix | Verify |
|---|---|---|---|
| `docker: permission denied` | Login session mein `docker` group active nahi: `id; docker info` | `sudo usermod -aG docker "$USER"` ke baad logout/reconnect; `newgrp docker` sirf current interactive shell ke liye | `docker run --rm hello-world` |
| Docker daemon error | Service stopped: `sudo systemctl status docker --no-pager` | `sudo systemctl enable --now docker`; logs: `sudo journalctl -u docker -n 100 --no-pager` | `docker info` |
| KIND cluster create fails | Docker access, port 80/443 conflict, or memory/disk. `docker ps -a; df -h; free -h; sudo ss -lntp \| grep -E ':(80\|443)\b'` | Docker start/permission fix karein; port occupy karne wali known service stop/reconfigure karein; disk/memory free karein. Existing cluster ko bina review delete na karein | `./scripts/create-cluster.sh; kubectl get nodes` |
| Node `NotReady` | Kubelet/container runtime failure or pressure: `kubectl describe node; docker ps; df -h` | KIND control-plane logs inspect karein: `docker logs flask-gitops-control-plane`; resource/disk issue resolve karke node wait karein | `kubectl wait --for=condition=Ready node --all --timeout=180s` |
| `kubectl` connection refused | Wrong/missing context or cluster down: `kubectl config current-context; kind get clusters` | `kind export kubeconfig --name flask-gitops`; correct context select karein | `kubectl cluster-info --context kind-flask-gitops` |
| Helm lint/template failure | Values key/type mismatch: `helm lint helm/flask-app; helm template flask-app helm/flask-app` | `helm/flask-app/values.yaml` key types chart template se match karein; NGINX repo ke liye `helm repo update nginx-stable` | `./scripts/verify.sh` |
| Argo `OutOfSync` | Git branch/path mismatch ya pending change: `kubectl -n argocd describe app flask-app` | `argocd/*.yaml` source path/branch/repo verify; fix Git mein commit/push; UI mein Refresh/Sync ke baad app status check | `kubectl -n argocd get applications` |
| Argo `SyncFailed` / repo auth | GitHub private repo credential invalid or Helm repo inaccessible; app Conditions dekhein | GitOps repo public karein ya Argo CD UI > Settings > Repositories mein least-privilege read-only credential configure karein. EC2 se `curl -I https://helm.nginx.com/stable/index.yaml` verify | Argo app `Synced/Healthy` |
| `ImagePullBackOff` | Image/tag typo, image push nahi hui, private repo: `kubectl -n flask-app describe pod POD` | Exact tag Docker Hub par manually push karein; values file repository/tag fix karein. Private image ke liye namespace mein registry secret bana kar chart mein `imagePullSecrets` support add karein—secret Git mein nahi | `kubectl -n flask-app get pods` |
| `CrashLoopBackOff` | App startup/config error: `kubectl -n flask-app logs deploy/flask-app --previous` | Docker image locally run/test karein; `app.py`, dependencies, command aur ConfigMap env correct karke naya tag push/update karein | `kubectl rollout status deploy/flask-app -n flask-app` |
| Pod `Pending` | Requests zyada, node pressure, unschedulable: `kubectl -n flask-app describe pod POD; kubectl describe node` | Instance capacity badhayein ya Helm resource requests reduce karein; `df -h`/`free -h` check karein | Pod `Running/Ready` |
| Service mein endpoints nahi | Selector mismatch ya pods not Ready: `kubectl -n flask-app get endpointslice; kubectl -n flask-app get pods --show-labels` | Chart ke Deployment/Service selector helpers aur probe path/port verify karein | `kubectl -n flask-app get endpoints flask-app` |
| Ingress 404 | Host/class mismatch ya NGINX app unhealthy: `kubectl -n flask-app describe ingress flask-app; kubectl get ingressclass` | Request mein `Host: flask.local` bhejein; values mein same host aur `nginx` class set karein; NGINX app healthy ho | `curl -i -H 'Host: flask.local' http://127.0.0.1/` |
| EC2 se bahar timeout | SG TCP 80, Docker/KIND mapping, host service issue: `sudo ss -lntp; docker port flask-gitops-control-plane; curl -v -H 'Host: flask.local' http://127.0.0.1/` | SG inbound TCP 80 ko client CIDR se allow; mapping host 80 -> node 30080 verify; NGINX NodePort 30080 verify | External `curl` to EC2 public IP |
| Disk/resource exhaustion | `df -h; free -h; docker system df; kubectl describe node` | EC2 disk/instance size badhayein; unused images review karke hi clean karein; resource requests/limits adjust karein | `kubectl get nodes` and pods Ready |

`docker system prune` ya cluster deletion se pehle affected resources aur data
review karein; commands destructive ho sakti hain.

## 9. Cleanup

Interactive confirmation ke saath:

```bash
./cleanup.sh
```

Script root Argo Application delete karke children/resources cascade hone deta
hai, AppProject remove karta hai, phir KIND cluster delete karta hai.
Automation ke liye explicit confirmation:

```bash
./cleanup.sh --yes
```

EC2 instance, Elastic IP, GitHub repos, Docker Hub image isse delete nahi
hote. AWS console mein instance terminate karke unused IP, EBS volumes aur
security groups separately review karein.

## Verification scope

Helm lint/template rendering, source YAML, Argo Application structure,
KIND port mapping config, Docker image pull availability aur Flask Python
syntax local workspace mein check kiye gaye. EC2 access available nahi tha,
isliye live AWS/KIND/Argo deployment yahan execute nahi hua. EC2 par
`./scripts/verify.sh` chalakar actual output share karein; failure aaye to
script ka error aur `kubectl -n argocd get applications`/pod events se debug
kiya ja sakta hai.
# flask-gitops
