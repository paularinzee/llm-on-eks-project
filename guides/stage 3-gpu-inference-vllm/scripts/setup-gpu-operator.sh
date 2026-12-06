#!/usr/bin/env bash
# =============================================================================
# setup-gpu-operator.sh — Guide stage 3: NVIDIA GPU Operator
# =============================================================================
# Installs NVIDIA GPU Operator on the current Kubernetes context.
# Requires kubectl, helm, and a reachable EKS cluster.
# =============================================================================

set -euo pipefail

NAMESPACE="${GPU_OPERATOR_NAMESPACE:-gpu-operator}"
RELEASE="${GPU_OPERATOR_RELEASE:-gpu-operator}"
VERSION="${GPU_OPERATOR_VERSION:-v26.7.0}"

for cmd in kubectl helm; do
  if ! command -v "$cmd" >/dev/null 2>&1; then
    echo "Error: '$cmd' is required but was not found in PATH." >&2
    exit 1
  fi
done

if ! kubectl cluster-info >/dev/null 2>&1; then
  echo "Error: kubectl cannot reach the current Kubernetes cluster." >&2
  echo "Configure your kubeconfig and try again." >&2
  exit 1
fi

CONTEXT="$(kubectl config current-context)"
echo "Installing NVIDIA GPU Operator on context: $CONTEXT"
echo "Namespace: $NAMESPACE | Chart version: $VERSION"
echo ""

# The stage 1 Karpenter EC2NodeClass uses the standard AL2023 AMI alias,
# so let GPU Operator manage the NVIDIA driver and container toolkit.
helm repo add nvidia https://helm.ngc.nvidia.com/nvidia
helm repo update nvidia

helm upgrade --install "$RELEASE" nvidia/gpu-operator \
  --namespace "$NAMESPACE" \
  --create-namespace \
  --version "$VERSION" \
  --wait \
  --timeout 10m

echo ""
echo "GPU Operator installation is ready."
echo "Operator pods:"
kubectl get pods -n "$NAMESPACE" -o wide
echo ""
echo "GPU nodes and advertised GPU capacity (may be empty until a GPU workload provisions nodes):"
kubectl get nodes -o custom-columns='NAME:.metadata.name,TYPE:.metadata.labels.node-type,GPU:.status.allocatable.nvidia\.com/gpu' --no-headers || true
echo ""
echo "Next: bash guides/stage 3-gpu-inference-vllm/scripts/deploy.sh"
