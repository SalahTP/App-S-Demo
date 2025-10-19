#!/bin/bash
# -----------------------------------------------------------------------------
# One-click CI/CD bootstrap for Salah
# Project: K3D + ArgoCD + App + Infra (GitHub + Docker Hub)
# -----------------------------------------------------------------------------

set -Eeuo pipefail

# 🧠 ---- VARIABLES À PERSONNALISER ----
: "${APP_REPO_URL:=https://github.com/salah/app-demo.git}"          # Lien vers ton repo "App"
: "${INFRA_REPO_URL:=https://github.com/salah/infra-argocd.git}"    # Lien vers ton repo "Infra"

: "${APP_REPO_NAME:=app-demo}"
: "${INFRA_REPO_NAME:=infra-argocd}"
: "${INITIAL_TAG:=v1}"
: "${CLUSTER_NAME:=salah-cicd}"
: "${ARGO_NS:=argocd}"
: "${DEV_NS:=dev}"
: "${PUSH_INFRA:=false}" # Laisse à false pour éviter qu’il pousse automatiquement sur ton repo

say() { printf "\n\033[1;36m[oneclick Salah]\033[0m %s\n" "$*"; }
warn() { printf "\n\033[1;33m[warn]\033[0m %s\n" "$*"; }
die() { printf "\n\033[1;31m[error]\033[0m %s\n" "$*" >&2; exit 1; }

# ---- INSTALLATION DES PRÉREQUIS ----
install_prereqs() {
  say "🔧 Installation des dépendances..."
  sudo apt update -y
  sudo apt install -y curl git jq ca-certificates gnupg lsb-release docker.io
  sudo systemctl enable --now docker
  if ! command -v kubectl >/dev/null; then
    curl -fsSL https://pkgs.k8s.io/core:/stable:/v1.30/deb/Release.key | sudo gpg --dearmor -o /usr/share/keyrings/kubernetes-archive-keyring.gpg
    echo "deb [signed-by=/usr/share/keyrings/kubernetes-archive-keyring.gpg] https://pkgs.k8s.io/core:/stable:/v1.30/deb/ /" | sudo tee /etc/apt/sources.list.d/kubernetes.list >/dev/null
    sudo apt update -y && sudo apt install -y kubectl
  fi
  if ! command -v k3d >/dev/null; then
    curl -s https://raw.githubusercontent.com/k3d-io/k3d/main/install.sh | bash
  fi
  say "✅ Prérequis installés avec succès."
}

# ---- STRUCTURE DU REPO APP ----
create_app_repo_structure() {
  say "📁 Création de la structure App..."
  rm -rf "./${APP_REPO_NAME}"
  mkdir -p "./${APP_REPO_NAME}/k8s/base" "./${APP_REPO_NAME}/k8s/overlays/dev"

  cat > "./${APP_REPO_NAME}/k8s/base/deployment.yaml" <<YAML
apiVersion: apps/v1
kind: Deployment
metadata:
  name: salah-app
  labels: { app: salah-app }
spec:
  replicas: 1
  selector:
    matchLabels: { app: salah-app }
  template:
    metadata:
      labels: { app: salah-app }
    spec:
      containers:
        - name: salah-app
          image: salah/app-demo:v1
          ports:
            - containerPort: 8888
YAML

  cat > "./${APP_REPO_NAME}/k8s/base/service.yaml" <<YAML
apiVersion: v1
kind: Service
metadata:
  name: salah-app
spec:
  selector:
    app: salah-app
  ports:
    - port: 8888
      targetPort: 8888
  type: ClusterIP
YAML

  cat > "./${APP_REPO_NAME}/k8s/base/kustomization.yaml" <<YAML
apiVersion: kustomize.config.k8s.io/v1beta1
kind: Kustomization
resources:
  - deployment.yaml
  - service.yaml
YAML

  cat > "./${APP_REPO_NAME}/k8s/overlays/dev/kustomization.yaml" <<YAML
apiVersion: kustomize.config.k8s.io/v1beta1
kind: Kustomization
resources:
  - ../../base
images:
  - name: salah/app-demo
    newTag: ${INITIAL_TAG}
YAML
}

# ---- STRUCTURE DU REPO INFRA ----
create_infra_repo_structure() {
  say "📁 Création de la structure Infra..."
  rm -rf "./${INFRA_REPO_NAME}"
  mkdir -p "./${INFRA_REPO_NAME}/argocd" "./${INFRA_REPO_NAME}/dev"

  cat > "./${INFRA_REPO_NAME}/argocd/namespace.yaml" <<YAML
apiVersion: v1
kind: Namespace
metadata:
  name: argocd
YAML

  cat > "./${INFRA_REPO_NAME}/dev/namespace.yaml" <<YAML
apiVersion: v1
kind: Namespace
metadata:
  name: dev
YAML

  cat > "./${INFRA_REPO_NAME}/argocd/application-dev.yaml" <<YAML
apiVersion: argoproj.io/v1alpha1
kind: Application
metadata:
  name: salah-app
  namespace: argocd
spec:
  project: default
  source:
    repoURL: ${APP_REPO_URL}
    targetRevision: HEAD
    path: k8s/overlays/dev
  destination:
    server: https://kubernetes.default.svc
    namespace: dev
  syncPolicy:
    automated:
      selfHeal: true
      prune: true
    syncOptions:
      - CreateNamespace=true
YAML
}

# ---- CLUSTER ET DEPLOIEMENT ----
create_k3d_cluster_and_argocd() {
  say "🚀 Création du cluster ${CLUSTER_NAME}..."
  if ! k3d cluster list | grep -q "^${CLUSTER_NAME}\b"; then
    k3d cluster create "${CLUSTER_NAME}" --agents 1 --wait
  fi
  kubectl config use-context "k3d-${CLUSTER_NAME}" >/dev/null

  kubectl apply -f "./${INFRA_REPO_NAME}/argocd/namespace.yaml"
  kubectl apply -f "./${INFRA_REPO_NAME}/dev/namespace.yaml"

  say "📦 Installation de Argo CD..."
  kubectl apply -n "${ARGO_NS}" -f https://raw.githubusercontent.com/argoproj/argo-cd/stable/manifests/install.yaml

  kubectl -n "${ARGO_NS}" rollout status deploy/argocd-server --timeout=240s || true
  say "✅ Argo CD prêt."
}

apply_argocd_application() {
  say "📄 Déploiement de l’application Argo CD..."
  kubectl apply -f "./${INFRA_REPO_NAME}/argocd/application-dev.yaml"
}

show_info() {
  say "🔑 Mot de passe Argo CD admin :"
  kubectl -n "${ARGO_NS}" get secret argocd-initial-admin-secret -o jsonpath='{.data.password}' | base64 -d || true
  echo
  say "🌐 Accès ArgoCD : https://localhost:8080 (user: admin)"
  say "🌍 Application : http://localhost:8888"
}

main() {
  install_prereqs
  create_app_repo_structure
  create_infra_repo_structure
  create_k3d_cluster_and_argocd
  apply_argocd_application
  show_info
  say "🎉 Déploiement complet !"
}

main "$@"
