#!/usr/bin/env bash
# Run Toolathlon locally (containerized) against the gigachat-10b-reasoning
# checkpoint served behind a tuna.am tunnel with X-Token authentication.
#
# The endpoint is OpenAI-compatible but authenticates with an `X-Token`
# header, while Toolathlon's scaffold sends `Authorization: Bearer`. We bridge
# that with scripts/xtoken_proxy.py: a tiny localhost proxy that injects
# X-Token from $GIGACHAT_TOKEN (and skip_special_tokens=false into request
# bodies, matching how the endpoint is meant to be called).
#
# Prerequisites:
#   - GIGACHAT_TOKEN exported in the environment
#   - docker daemon running, toolathlon task image pulled
#     (bash global_preparation/pull_toolathlon_image.sh)
#   - env installed (bash global_preparation/install_env_minimal.sh false)
#
# Usage:
#   bash scripts/run_10b_reasoning_local.sh smoke                       # test completion through the proxy
#   bash scripts/run_10b_reasoning_local.sh single finalpool/find-alita-paper
#
# Overrides (env vars):
#   UPSTREAM_URL       endpoint base URL (default: https://krestnikov-10b-reasoning.ru.tuna.am)
#   MODEL_NAME         model name sent in requests (default: gigachat-10b-reasoning)
#   XTOKEN_PROXY_PORT  local proxy port (default: 8090)
#   DUMP_PATH          results dir (default: ./dumps/<model>)
#   MAX_STEPS          max agent steps for single runs (default: 100)

set -euo pipefail

cd "$(dirname "$0")/.."

COMMAND="${1:-smoke}"

UPSTREAM_URL="${UPSTREAM_URL:-https://krestnikov-10b-reasoning.ru.tuna.am}"
MODEL_NAME="${MODEL_NAME:-gigachat-10b-reasoning}"
XTOKEN_PROXY_PORT="${XTOKEN_PROXY_PORT:-8090}"
DUMP_PATH="${DUMP_PATH:-./dumps/${MODEL_NAME}}"
MAX_STEPS="${MAX_STEPS:-100}"
PROXY_URL="http://127.0.0.1:${XTOKEN_PROXY_PORT}"

if [[ -z "${GIGACHAT_TOKEN:-}" ]]; then
    echo "ERROR: GIGACHAT_TOKEN is not set" >&2
    exit 1
fi

PROXY_PID=""
start_proxy() {
    if curl -sf "$PROXY_URL/health" >/dev/null 2>&1; then
        echo "[proxy] xtoken proxy already running on $PROXY_URL, reusing it"
        return
    fi
    mkdir -p "$DUMP_PATH"
    echo "[proxy] Starting xtoken proxy on $PROXY_URL -> $UPSTREAM_URL"
    python3 scripts/xtoken_proxy.py \
        --upstream "$UPSTREAM_URL" \
        --port "$XTOKEN_PROXY_PORT" \
        >"$DUMP_PATH/xtoken_proxy.log" 2>&1 &
    PROXY_PID=$!
    trap '[[ -n "$PROXY_PID" ]] && kill "$PROXY_PID" 2>/dev/null || true' EXIT
    for _ in $(seq 1 15); do
        curl -sf "$PROXY_URL/health" >/dev/null 2>&1 && return
        if ! kill -0 "$PROXY_PID" 2>/dev/null; then
            echo "ERROR: xtoken proxy exited, see $DUMP_PATH/xtoken_proxy.log" >&2
            tail -10 "$DUMP_PATH/xtoken_proxy.log" >&2 || true
            exit 1
        fi
        sleep 1
    done
    echo "ERROR: xtoken proxy did not become healthy" >&2
    exit 1
}

smoke_test() {
    echo "[smoke] Test completion via $PROXY_URL/v1 (model: $MODEL_NAME)"
    local response
    if ! response=$(curl -sf -m 300 "$PROXY_URL/v1/chat/completions" \
        -H "Content-Type: application/json" \
        -H "Authorization: Bearer dummy" \
        -d "{\"model\": \"$MODEL_NAME\", \"messages\": [{\"role\": \"user\", \"content\": \"Сколько будет 17*23? Ответь одним числом.\"}], \"max_tokens\": 2048}"); then
        echo "ERROR: completion failed — check GIGACHAT_TOKEN and that the tunnel is up." >&2
        echo "Proxy log tail ($DUMP_PATH/xtoken_proxy.log):" >&2
        tail -10 "$DUMP_PATH/xtoken_proxy.log" >&2 || true
        exit 1
    fi
    echo "$response" | python3 -c "import json,sys; r=json.load(sys.stdin); print('model answer:', r['choices'][0]['message']['content'])"
    echo "[smoke] OK"
}

start_proxy

export TOOLATHLON_OPENAI_BASE_URL="$PROXY_URL/v1"
export TOOLATHLON_OPENAI_API_KEY="dummy"

# On hosts where outbound HTTPS goes through a local egress proxy (e.g. remote
# Claude Code containers), forward the proxy config into the task container so
# MCP servers (arxiv, scholarly, ...) can reach the internet. No-op elsewhere.
if [[ -n "${HTTPS_PROXY:-}" ]]; then
    export TOOLATHLON_FORWARD_PROXY_ENV=1
    if [[ -z "${TOOLATHLON_CA_BUNDLE:-}" && -f /root/.ccr/ca-bundle.crt ]]; then
        export TOOLATHLON_CA_BUNDLE=/root/.ccr/ca-bundle.crt
    fi
fi

case "$COMMAND" in
    smoke)
        smoke_test
        ;;
    single)
        TASK="${2:?Usage: $0 single <domain/task-name>, e.g. finalpool/find-alita-paper}"
        echo "[eval] Running task $TASK with model $MODEL_NAME"
        bash scripts/run_single_containerized.sh "$TASK" quickstart "$DUMP_PATH" "$MODEL_NAME" unified "$MAX_STEPS"
        ;;
    batch)
        TASK_LIST="${2:?Usage: $0 batch <file with domain/task-name per line>}"
        RESULTS_FILE="$DUMP_PATH/batch_results.tsv"
        mkdir -p "$DUMP_PATH"
        echo "[batch] Running $(grep -c . "$TASK_LIST") tasks, results -> $RESULTS_FILE"
        while IFS= read -r TASK; do
            [[ -z "$TASK" || "$TASK" == \#* ]] && continue
            if grep -q "^$TASK	" "$RESULTS_FILE" 2>/dev/null; then
                echo "[batch] $TASK already in results, skipping"
                continue
            fi
            echo "[batch] ==> $TASK"
            # The docker daemon can die between tasks on sandboxed hosts
            # (session pause/resume); restart it if it is gone.
            if ! docker info >/dev/null 2>&1; then
                echo "[batch] docker daemon not responding, restarting dockerd..."
                dockerd >> "$DUMP_PATH/dockerd.log" 2>&1 &
                for _ in $(seq 1 30); do
                    docker info >/dev/null 2>&1 && break
                    sleep 2
                done
                docker info >/dev/null 2>&1 || { echo "[batch] ERROR: dockerd did not come back" >&2; exit 1; }
            fi
            set +e
            bash scripts/run_single_containerized.sh "$TASK" quickstart "$DUMP_PATH" "$MODEL_NAME" unified "$MAX_STEPS" \
                > "$DUMP_PATH/${TASK//\//_}.run.log" 2>&1
            rc=$?
            set -e
            eval_json="$DUMP_PATH/$TASK/eval_res.json"
            if [[ -f "$eval_json" ]]; then
                verdict=$(python3 -c "import json;print('PASS' if json.load(open('$eval_json')).get('pass') else 'FAIL')" 2>/dev/null || echo "ERROR")
            else
                verdict="NO_RESULT"
            fi
            printf '%s\t%s\trc=%s\n' "$TASK" "$verdict" "$rc" | tee -a "$RESULTS_FILE"
        done < "$TASK_LIST"
        echo "[batch] Done. Summary:"
        sort "$RESULTS_FILE" | awk -F'\t' '{c[$2]++} END {for (k in c) print k, c[k]}'
        ;;
    service)
        # Full benchmark via the public Toolathlon eval service (private mode:
        # the service tunnels LLM calls back to the local xtoken proxy over
        # WebSocket). Run this from a machine that can reach the service's
        # plain-HTTP ports (8080/8081) — corporate/cloud egress proxies that
        # only allow HTTPS CONNECT will block it.
        SERVER_HOST="${SERVER_HOST:-47.253.6.47}"
        uv run python eval_client.py run \
            --mode private \
            --base-url "$PROXY_URL/v1" \
            --model-name "$MODEL_NAME" \
            --output-dir "$DUMP_PATH/service_results" \
            --server-host "$SERVER_HOST" \
            --server-port "${SERVER_PORT:-8080}" \
            --ws-proxy-port "${WS_PROXY_PORT:-8081}" \
            --api-key dummy \
            --workers "${WORKERS:-10}" \
            "${@:2}"
        ;;
    *)
        echo "Usage: $0 {smoke|single <domain/task-name>|batch <task-list-file>|service}" >&2
        exit 1
        ;;
esac
