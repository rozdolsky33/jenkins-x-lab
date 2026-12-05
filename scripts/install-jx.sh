#!/usr/bin/env bash
# Creates the cluster GitOps repo from the jx3-minikube template (which targets kind),
# configures jx-requirements.yml for this kind cluster and installs the Jenkins X git operator.
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
[[ -f "$ROOT/.env" ]] && set -a && source "$ROOT/.env" && set +a

: "${GIT_USERNAME:?set GIT_USERNAME in .env}"
: "${GIT_TOKEN:?set GIT_TOKEN in .env}"
GIT_OWNER="${GIT_OWNER:-$GIT_USERNAME}"
CLUSTER_REPO="${CLUSTER_REPO:-jx3-kind-dev}"
CLUSTER_NAME="${CLUSTER_NAME:-jx}"
DOMAIN="${DOMAIN:-127.0.0.1.nip.io}"
HOOK_HOST="${HOOK_HOST:-}"
TEMPLATE="${TEMPLATE:-jx3-gitops-repositories/jx3-minikube}"
CTX="kind-${CLUSTER_NAME}"
REPO_DIR="$ROOT/cluster-repo/$CLUSTER_REPO"
REPO_URL="https://github.com/${GIT_OWNER}/${CLUSTER_REPO}.git"

for bin in gh git jx yq kubectl; do
  command -v "$bin" >/dev/null || { echo "missing: $bin" >&2; exit 1; }
done

export GH_TOKEN="$GIT_TOKEN"

# 1. cluster repo ---------------------------------------------------------------
if gh repo view "${GIT_OWNER}/${CLUSTER_REPO}" >/dev/null 2>&1; then
  echo "==> repo ${GIT_OWNER}/${CLUSTER_REPO} already exists"
else
  echo "==> creating private repo ${GIT_OWNER}/${CLUSTER_REPO} from ${TEMPLATE}"
  gh repo create "${GIT_OWNER}/${CLUSTER_REPO}" --template "$TEMPLATE" --private
  # GitHub copies template contents asynchronously
  for _ in $(seq 1 30); do
    gh api "repos/${GIT_OWNER}/${CLUSTER_REPO}/contents/jx-requirements.yml" >/dev/null 2>&1 && break
    sleep 2
  done
fi

if [[ -d "$REPO_DIR/.git" ]]; then
  git -C "$REPO_DIR" pull --ff-only
else
  mkdir -p "$(dirname "$REPO_DIR")"
  gh repo clone "${GIT_OWNER}/${CLUSTER_REPO}" "$REPO_DIR"
fi

# 2. jx-requirements.yml ----------------------------------------------------------
echo "==> configuring jx-requirements.yml"
cd "$REPO_DIR"
export CLUSTER_NAME DOMAIN GIT_OWNER GIT_USERNAME
yq -i '
  .spec.cluster.provider = "kind" |
  .spec.cluster.clusterName = strenv(CLUSTER_NAME) |
  .spec.cluster.environmentGitOwner = strenv(GIT_OWNER) |
  .spec.cluster.devEnvApprovers = [strenv(GIT_USERNAME)] |
  .spec.ingress.kind = "ingress" |
  .spec.ingress.domain = strenv(DOMAIN) |
  .spec.ingress.ignoreLoadBalancer = true |
  .spec.ingress.tls.enabled = false
' jx-requirements.yml

if [[ -n "$HOOK_HOST" ]]; then
  export HOOK_HOST
  yq -i '.ingress.customHosts.hook = strenv(HOOK_HOST)' charts/jenkins-x/jxboot-helmfile-resources/values.yaml
fi

if [[ -n "$(git status --porcelain)" ]]; then
  git add -A
  git commit -m "chore: configure Jenkins X for local kind cluster"
  git push origin HEAD
else
  echo "==> no repo changes to push"
fi

# 3. git operator -----------------------------------------------------------------
echo "==> installing Jenkins X git operator into ${CTX}"
kubectl config use-context "$CTX"
jx admin operator \
  --url "$REPO_URL" \
  --username "$GIT_USERNAME" \
  --token "$GIT_TOKEN" \
  --batch-mode

echo
echo "==> Jenkins X boot started. Follow it with: jx admin log --wait"
echo "    Dashboard: http://dashboard-jx.${DOMAIN}:9080"
