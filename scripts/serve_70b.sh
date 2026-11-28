#!/usr/bin/env bash
# Serve a 70B Q4 on a rig. The model must already be in /mnt/models
# (library on VM101 + model-sync; see docs/STORAGE.md). This script no longer downloads.
# Usage: ./serve_70b.sh <host> [tensor_split]
set -euo pipefail
HOST="${1:?usage: serve_70b.sh <host> [tensor_split]}"
SPLIT="${2:-1,1,1,1,1,1,1,1}"
MODEL="/mnt/models/DeepSeek-R1-Distill-Llama-70B-Q4_K_M.gguf"
# source: bartowski/DeepSeek-R1-Distill-Llama-70B-GGUF
ssh "$HOST" "test -f $MODEL" || {
    echo "Model not found on $HOST: $MODEL" >&2
    echo "Download once into the library on VM101, then run 'model-sync $(basename "$MODEL")' on the rig's Proxmox host (see docs/STORAGE.md)." >&2
    exit 1
}
ssh "$HOST" "cd ~/llama.cpp && \
    ./build/bin/llama-server --model $MODEL --host 0.0.0.0 --port 8080 \
        --ctx-size 4096 --n-gpu-layers 99 --tensor-split $SPLIT"
