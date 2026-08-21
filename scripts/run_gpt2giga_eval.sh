#!/usr/bin/env bash
# Run Toolathlon evaluation on GigaChat through the gpt2giga proxy.
#
# gpt2giga (https://github.com/ai-forever/gpt2giga) exposes an OpenAI-compatible
# endpoint backed by GigaChat. We start it locally and point Toolathlon's
# eval_client at it in --mode private, so the public eval service tunnels all
# LLM calls back to this machine over WebSocket.
#
# GigaChat credentials are loaded from the gigainference directory
# (default: ~/gigainference) — any .env file there is sourced, or you can
# export GIGACHAT_CREDENTIALS / GIGACHAT_USER+GIGACHAT_PASSWORD yourself.
#
# Usage:
#   bash scripts/run_gpt2giga_eval.sh smoke              # start proxy, send one test completion
#   bash scripts/run_gpt2giga_eval.sh debug [task-name]  # run a single task (default: find-alita-paper)
#   bash scripts/run_gpt2giga_eval.sh full               # run the full benchmark
#
# Overrides (env vars):
#   GIGAINFERENCE_DIR  dir with GigaChat credentials env file (default: ~/gigainference)
#   MODEL_NAME         model to evaluate (default: GigaChat-2-Max)
#   GPT2GIGA_PORT      local proxy port (default: 8090)
#   SERVER_HOST        Toolathlon eval service host (default: 47.253.6.47)
#   SERVER_PORT        eval service port (default: 8080)
#   WS_PROXY_PORT      eval service WS proxy port (default: 8081)
#   WORKERS            parallel workers (default: 10)
#   OUTPUT_DIR         results dir (default: ./results/gpt2giga_<model>)

set -euo pipefail

cd "$(dirname "$0")/.."

COMMAND="${1:-smoke}"

GIGAINFERENCE_DIR="${GIGAINFERENCE_DIR:-$HOME/gigainference}"
MODEL_NAME="${MODEL_NAME:-GigaChat-2-Max}"
GPT2GIGA_PORT="${GPT2GIGA_PORT:-8090}"
SERVER_HOST="${SERVER_HOST:-47.253.6.47}"
SERVER_PORT="${SERVER_PORT:-8080}"
WS_PROXY_PORT="${WS_PROXY_PORT:-8081}"
WORKERS="${WORKERS:-10}"
OUTPUT_DIR="${OUTPUT_DIR:-./results/gpt2giga_${MODEL_NAME}}"
PROXY_URL="http://127.0.0.1:${GPT2GIGA_PORT}"

# --- 1. Load GigaChat credentials from the gigainference dir ------------------
load_credentials() {
    if [[ -n "${GIGACHAT_CREDENTIALS:-}" || ( -n "${GIGACHAT_USER:-}" && -n "${GIGACHAT_PASSWORD:-}" ) ]]; then
        echo "[creds] Using GigaChat credentials from the environment"
        return
    fi
    local candidates=()
    [[ -f "$GIGAINFERENCE_DIR/.env" ]] && candidates+=("$GIGAINFERENCE_DIR/.env")
    while IFS= read -r f; do candidates+=("$f"); done \
        < <(find "$GIGAINFERENCE_DIR" -maxdepth 1 -name '*.env' -not -name '.env' 2>/dev/null | sort)
    if [[ ${#candidates[@]} -eq 0 ]]; then
        echo "ERROR: no GigaChat credentials found." >&2
        echo "Expected GIGACHAT_CREDENTIALS in the environment or an .env file in $GIGAINFERENCE_DIR" >&2
        exit 1
    fi
    echo "[creds] Sourcing ${candidates[0]}"
    set -a
    # shellcheck disable=SC1090
    source "${candidates[0]}"
    set +a
    if [[ -z "${GIGACHAT_CREDENTIALS:-}" && ( -z "${GIGACHAT_USER:-}" || -z "${GIGACHAT_PASSWORD:-}" ) ]]; then
        echo "ERROR: ${candidates[0]} does not define GIGACHAT_CREDENTIALS (or GIGACHAT_USER/GIGACHAT_PASSWORD)" >&2
        exit 1
    fi
}

# --- 2. Ensure gpt2giga is installed and start it -----------------------------
ensure_gpt2giga() {
    if command -v gpt2giga >/dev/null 2>&1; then return; fi
    echo "[proxy] Installing gpt2giga..."
    if command -v uv >/dev/null 2>&1; then
        uv tool install gpt2giga
        # uv tool installs into ~/.local/bin by default
        export PATH="$HOME/.local/bin:$PATH"
    else
        python -m pip install gpt2giga
    fi
    command -v gpt2giga >/dev/null 2>&1 || { echo "ERROR: gpt2giga not on PATH after install" >&2; exit 1; }
}

PROXY_PID=""
start_proxy() {
    if curl -sf "$PROXY_URL/health" >/dev/null 2>&1; then
        echo "[proxy] gpt2giga already running on $PROXY_URL, reusing it"
        return
    fi
    echo "[proxy] Starting gpt2giga on $PROXY_URL (model default: $MODEL_NAME)"
    mkdir -p "$OUTPUT_DIR"
    GPT2GIGA_HOST=127.0.0.1 \
    GPT2GIGA_PORT="$GPT2GIGA_PORT" \
    GPT2GIGA_ENABLE_API_KEY_AUTH=False \
    GIGACHAT_MODEL="${GIGACHAT_MODEL:-$MODEL_NAME}" \
        gpt2giga >"$OUTPUT_DIR/gpt2giga.log" 2>&1 &
    PROXY_PID=$!
    trap '[[ -n "$PROXY_PID" ]] && kill "$PROXY_PID" 2>/dev/null || true' EXIT
    for _ in $(seq 1 60); do
        if curl -sf "$PROXY_URL/health" >/dev/null 2>&1; then
            echo "[proxy] gpt2giga is up (pid $PROXY_PID, log: $OUTPUT_DIR/gpt2giga.log)"
            return
        fi
        if ! kill -0 "$PROXY_PID" 2>/dev/null; then
            echo "ERROR: gpt2giga exited on startup, see $OUTPUT_DIR/gpt2giga.log" >&2
            tail -20 "$OUTPUT_DIR/gpt2giga.log" >&2 || true
            exit 1
        fi
        sleep 1
    done
    echo "ERROR: gpt2giga did not become healthy in 60s, see $OUTPUT_DIR/gpt2giga.log" >&2
    exit 1
}

smoke_test() {
    echo "[smoke] Sending a test completion to $PROXY_URL/v1 (model: $MODEL_NAME)"
    local response
    if ! response=$(curl -sf "$PROXY_URL/v1/chat/completions" \
        -H "Content-Type: application/json" \
        -d "{\"model\": \"$MODEL_NAME\", \"messages\": [{\"role\": \"user\", \"content\": \"Скажи одним словом: работает?\"}]}"); then
        echo "ERROR: completion request failed — check GigaChat credentials and network access." >&2
        echo "Proxy log tail ($OUTPUT_DIR/gpt2giga.log):" >&2
        tail -10 "$OUTPUT_DIR/gpt2giga.log" >&2 || true
        exit 1
    fi
    echo "$response" | python -m json.tool
    echo "[smoke] OK — proxy answers, credentials are valid"
}

run_eval() {
    local extra_args=("$@")
    python eval_client.py run \
        --mode private \
        --base-url "$PROXY_URL/v1" \
        --model-name "$MODEL_NAME" \
        --output-dir "$OUTPUT_DIR" \
        --server-host "$SERVER_HOST" \
        --server-port "$SERVER_PORT" \
        --ws-proxy-port "$WS_PROXY_PORT" \
        --api-key dummy \
        --workers "$WORKERS" \
        "${extra_args[@]}"
}

load_credentials
ensure_gpt2giga
start_proxy

case "$COMMAND" in
    smoke)
        smoke_test
        ;;
    debug)
        TASK="${2:-find-alita-paper}"
        TASK_FILE="$(mktemp)"
        echo "$TASK" > "$TASK_FILE"
        echo "[eval] Debug run of task '$TASK' with model $MODEL_NAME"
        run_eval --task-list-file "$TASK_FILE" --skip-container-restart
        ;;
    full)
        echo "[eval] Full benchmark run with model $MODEL_NAME"
        run_eval
        ;;
    *)
        echo "Usage: $0 {smoke|debug [task-name]|full}" >&2
        exit 1
        ;;
esac
