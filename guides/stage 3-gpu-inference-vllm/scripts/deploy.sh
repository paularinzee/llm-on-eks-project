#!/usr/bin/env bash
# =============================================================================
# deploy-gpu.sh — Guide 003: GPU Inference with vLLM
# =============================================================================
# Deploys vLLM (CUDA backend) on a g5.xlarge (NVIDIA A10G) Karpenter node.
# Model: meta-llama/Llama-3.2-1B-Instruct
#
# Cost:  ~$1.25/hr while running ($0.23 cluster + ~$1.01 g5.xlarge)
# Time:  ~15 min  (node provision + image pull + model download on first run)
#
# Prerequisites:
#   - Guide 001 cluster running + kubectl configured
#   - Karpenter NodePool that can launch GPU instances and labels nodes node-type=gpu
#   - NVIDIA device plugin installed (so nodes advertise nvidia.com/gpu)
# =============================================================================

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
K8S_FILE="$SCRIPT_DIR/../k8s/vllm-gpu.yaml"

AWS_PROFILE="${AWS_PROFILE:-anvesh-aws-profile}"
CLUSTER_NAME="${CLUSTER_NAME:-llms-on-eks}"
NAMESPACE="llm-serving"
DEPLOYMENT="vllm-gpu"
MODEL_NAME="llama-3.2-1b"
HF_TOKEN="${HF_TOKEN:-}"

cat << 'EOF'

╔══════════════════════════════════════════════════════════════╗
║   LLMs on EKS — Guide 003: GPU Inference with vLLM          ║
╠══════════════════════════════════════════════════════════════╣
║  Model:   meta-llama/Llama-3.2-1B-Instruct                   ║
║  Node:    g5.xlarge  (Karpenter gpu NodePool, NVIDIA A10G)   ║
║  API:     OpenAI-compatible  port 8000                       ║
║  Cost:    ~$1.25/hr while running                            ║
╚══════════════════════════════════════════════════════════════╝

EOF

# Pre-flight: cluster reachable?
if ! kubectl cluster-info &>/dev/null 2>&1; then
  echo "❌  kubectl cannot reach the cluster."
  echo "    Run: aws eks update-kubeconfig --name $CLUSTER_NAME --profile $AWS_PROFILE --region us-east-1"
  exit 1
fi
echo "✅  Cluster reachable: $(kubectl config current-context)"

# Pre-flight: NVIDIA device plugin present? (warning only)
if ! kubectl get daemonset -A 2>/dev/null | grep -qi nvidia; then
  echo "⚠️   No NVIDIA device plugin DaemonSet found."
  echo "    The pod will stay Pending unless nodes advertise nvidia.com/gpu."
fi

# ── Step 1: Namespace + HuggingFace token ─────────────────────────────────────
echo ""
echo "[ 1/4 ] Setting up namespace and HuggingFace token..."

kubectl create namespace "$NAMESPACE" --dry-run=client -o yaml | kubectl apply -f -

if kubectl get secret hf-token -n "$NAMESPACE" &>/dev/null; then
  echo "  ✅  Secret hf-token already exists — skipping"
else
  if [[ -z "$HF_TOKEN" ]]; then
    echo ""
    echo "  Llama 3.2 is a gated model — a HuggingFace token is required."
    echo "  Get yours: https://huggingface.co/settings/tokens"
    echo "  Request access: https://huggingface.co/meta-llama/Llama-3.2-1B-Instruct"
    echo ""
    read -rsp "  Enter HF_TOKEN (input hidden): " HF_TOKEN
    echo ""
  fi
  kubectl create secret generic hf-token \
    -n "$NAMESPACE" \
    --from-literal=token="$HF_TOKEN"
  echo "  ✅  Secret hf-token created"
fi

# ── Step 2: Apply manifests ────────────────────────────────────────────────────
echo ""
echo "[ 2/4 ] Applying vllm-gpu.yaml..."
# The manifest does NOT contain the hf-token Secret (removed to prevent overwrite).
# The real secret was already created in step 1.
kubectl apply -f "$K8S_FILE"

echo ""
echo "  Karpenter will now provision a g5.xlarge (~3-5 min)."
echo "  The node then pulls the CUDA image (several GB) and vLLM downloads the model."
echo "  Watch: kubectl logs -n $NAMESPACE -l app=$DEPLOYMENT -f"

# ── Step 3: Wait for rollout ───────────────────────────────────────────────────
echo ""
echo "[ 3/4 ] Waiting for vLLM to be Ready (timeout: 15 min)..."

kubectl rollout status deployment/"$DEPLOYMENT" \
  -n "$NAMESPACE" \
  --timeout=900s

echo ""
echo "  ✅  vLLM pod is Ready"

# ── Step 4: Smoke test ─────────────────────────────────────────────────────────
echo ""
echo "[ 4/4 ] Running smoke test..."

# Port-forward straight to the deployment so this works without a Service.
kubectl port-forward -n "$NAMESPACE" deploy/"$DEPLOYMENT" 8000:8000 &
PF_PID=$!
trap 'kill $PF_PID 2>/dev/null || true' EXIT

# Wait up to 30s for the forward to come up
for _ in $(seq 1 30); do
  curl -sf http://localhost:8000/health &>/dev/null && break
  sleep 1
done

echo "  Sending test prompt..."
if RESP=$(curl -sf http://localhost:8000/v1/chat/completions \
  -H "Content-Type: application/json" \
  -d "{\"model\":\"$MODEL_NAME\",\"messages\":[{\"role\":\"user\",\"content\":\"What is Amazon EKS in one sentence?\"}],\"max_tokens\":60}" 2>&1); then
  TEXT=$(echo "$RESP" | python3 -c "import sys,json; print(json.load(sys.stdin)['choices'][0]['message']['content'].strip())" 2>/dev/null)
  echo "  ✅  Response: $TEXT"
else
  echo "  ⚠️   Smoke test failed: $RESP"
fi

kill $PF_PID 2>/dev/null || true

cat << 'EOF'

╔══════════════════════════════════════════════════════════════╗
║   ✅  Guide 003 deployed!                                    ║
╠══════════════════════════════════════════════════════════════╣
║                                                              ║
║  Test it:                                                    ║
║    bash guides/003-gpu-inference-vllm/scripts/test-gpu.sh    ║
║                                                              ║
║  Or manually:                                                ║
║    kubectl port-forward -n llm-serving deploy/vllm-gpu \     ║
║      8000:8000 &                                             ║
║    curl http://localhost:8000/v1/chat/completions \          ║
║      -H 'Content-Type: application/json' \                   ║
║      -d '{"model":"llama-3.2-1b","messages":[                ║
║           {"role":"user","content":"Hello!"}]}'              ║
║                                                              ║
║  Cost reminder: GPU nodes bill until you scale to zero:      ║
║    kubectl scale deploy/vllm-gpu -n llm-serving --replicas=0 ║
╚══════════════════════════════════════════════════════════════╝
EOF