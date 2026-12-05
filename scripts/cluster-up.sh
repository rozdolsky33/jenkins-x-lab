#!/usr/bin/env bash
# Creates the kind cluster, installs ingress-nginx and points *.$DOMAIN at it in CoreDNS.
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
[[ -f "$ROOT/.env" ]] && set -a && source "$ROOT/.env" && set +a

CLUSTER_NAME="${CLUSTER_NAME:-jx}"
DOMAIN="${DOMAIN:-127.0.0.1.nip.io}"
INGRESS_NGINX_MANIFEST="${INGRESS_NGINX_MANIFEST:-https://kind.sigs.k8s.io/examples/ingress/deploy-ingress-nginx.yaml}"
CTX="kind-${CLUSTER_NAME}"

for bin in kind kubectl docker; do
  command -v "$bin" >/dev/null || { echo "missing: $bin" >&2; exit 1; }
done

if kind get clusters | grep -qx "$CLUSTER_NAME"; then
  echo "==> kind cluster '$CLUSTER_NAME' already exists"
else
  echo "==> creating kind cluster '$CLUSTER_NAME'"
  kind create cluster --name "$CLUSTER_NAME" --config "$ROOT/kind/cluster.yaml" \
    ${KIND_NODE_IMAGE:+--image "$KIND_NODE_IMAGE"} --wait 120s
fi

echo "==> installing ingress-nginx"
kubectl --context "$CTX" apply -f "$INGRESS_NGINX_MANIFEST"
# Jenkins X charts may not set ingressClassName: make nginx the default class.
kubectl --context "$CTX" annotate ingressclass nginx \
  ingressclass.kubernetes.io/is-default-class=true --overwrite
kubectl --context "$CTX" -n ingress-nginx rollout status deploy/ingress-nginx-controller --timeout=180s

echo "==> rewriting *.${DOMAIN} to ingress-nginx inside the cluster"
DOMAIN_REGEX="$(printf '%s' "$DOMAIN" | sed 's/\./\\\\./g')"
sed "s|\${DOMAIN_REGEX}|${DOMAIN_REGEX}|" "$ROOT/manifests/coredns-nip-io.yaml" \
  | kubectl --context "$CTX" apply -f -
kubectl --context "$CTX" -n kube-system rollout restart deploy/coredns
kubectl --context "$CTX" -n kube-system rollout status deploy/coredns --timeout=120s

echo "==> cluster ready (context: $CTX)"
kubectl --context "$CTX" get nodes
