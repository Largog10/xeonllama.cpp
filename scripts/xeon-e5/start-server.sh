#!/usr/bin/env bash
set -euo pipefail

# Lanceur llama-server optimise pour serveurs bi-socket Intel Xeon E5 v3/v4 (DL360 Gen9, etc.)
# Compatible avec tout modele GGUF pris en charge par llama.cpp (GLM, DeepSeek, Qwen, Llama, ...).

MODEL="${MODEL:-/opt/models/GLM-5.3-Flash-CYBER-Q4_K_M-MTP.gguf}"
BUILD_DIR="${BUILD_DIR:-/opt/xeonllama-build}"
HOST="${HOST:-127.0.0.1}"
PORT="${PORT:-8080}"
CTX="${CTX:-4096}"
THREADS="${THREADS:-$(nproc --all 2>/dev/null | awk '{print int($1/2)}')}"
THREADS_BATCH="${THREADS_BATCH:-$THREADS}"
MODE="${MODE:-fast}"      # fast = --no-repack --load-mode none --numa distribute (recommande pour TG) | repack = CPU_REPACK + --numa distribute
MTP="${MTP:-0}"           # 1 = active --spec-type draft-mtp (pour les modeles avec tete MTP)
DRAFT_MAX="${DRAFT_MAX:-1}" # 1 recommande sur MoE tres epars (evite d'exploser le nombre d'experts uniques lus)
POLL="${POLL:-100}"

usage() {
  cat <<EOF
Usage: $(basename "$0") [options]

Options:
  -m, --model PATH          Fichier GGUF (defaut: $MODEL)
  -H, --host IP             Adresse d'ecoute (defaut: $HOST)
  -p, --port PORT           Port HTTP (defaut: $PORT)
  -c, --ctx TOKENS          Taille du contexte (defaut: $CTX)
  -t, --threads N           Threads generation (defaut: coeurs physiques = $THREADS)
  -tb, --threads-batch N    Threads prompt/batch (defaut: $THREADS_BATCH)
  --mode fast|repack        Mode d'execution (defaut: $MODE)
                              fast   : --no-repack --load-mode none --numa distribute (MPOL_BIND 50/50 + vec_dot AVX2)
                              repack : CPU_REPACK AVX2 (Q4_K/Q5_K/Q6_K) + --numa distribute
  --mtp                     Active le decodage speculatif MTP (--spec-type draft-mtp)
  --draft-max N             Tokens draft MTP max (defaut: $DRAFT_MAX; preferez 1 ou 2 sur MoE)
  --poll N                  Niveau de polling threadpool 0..100 (defaut: $POLL)
  -h, --help                Affiche cette aide
EOF
}

while [[ $# -gt 0 ]]; do
  case "$1" in
    -m|--model)         MODEL="$2"; shift 2 ;;
    -H|--host)          HOST="$2"; shift 2 ;;
    -p|--port)          PORT="$2"; shift 2 ;;
    -c|--ctx)           CTX="$2"; shift 2 ;;
    -t|--threads)       THREADS="$2"; shift 2 ;;
    -tb|--threads-batch) THREADS_BATCH="$2"; shift 2 ;;
    --mode)             MODE="$2"; shift 2 ;;
    --mtp)              MTP=1; shift ;;
    --draft-max)        DRAFT_MAX="$2"; shift 2 ;;
    --poll)             POLL="$2"; shift 2 ;;
    -h|--help)          usage; exit 0 ;;
    *) echo "Option inconnue: $1" >&2; usage >&2; exit 1 ;;
  esac
done

SERVER_BIN="$BUILD_DIR/bin/llama-server"
if [[ ! -x "$SERVER_BIN" ]]; then
  echo "Erreur: binaire introuvable ou non executable: $SERVER_BIN" >&2
  exit 1
fi
if [[ ! -f "$MODEL" ]]; then
  echo "Erreur: modele GGUF introuvable: $MODEL" >&2
  exit 1
fi

ARGS=(
  --model "$MODEL"
  --host "$HOST"
  --port "$PORT"
  --parallel 1
  --ctx-size "$CTX"
  --threads "$THREADS"
  --threads-batch "$THREADS_BATCH"
  --numa distribute
  --poll "$POLL"
  --jinja
)

case "$MODE" in
  fast)
    ARGS+=(--no-repack --load-mode none)
    ;;
  repack)
    ;;
  *)
    echo "Erreur: --mode invalide '$MODE' (attendu: fast ou repack)" >&2
    exit 1
    ;;
esac

if [[ "$MTP" == "1" ]]; then
  ARGS+=(--spec-type draft-mtp --spec-draft-n-max "$DRAFT_MAX")
fi

echo "Lancement xeonllama-server :"
echo "  mode=$MODE  threads=$THREADS  threads-batch=$THREADS_BATCH  ctx=$CTX  mtp=$MTP (draft_max=$DRAFT_MAX)  poll=$POLL"
echo "  model=$MODEL"
echo "  url=http://$HOST:$PORT"
exec "$SERVER_BIN" "${ARGS[@]}"
