# Toolathlon на GigaChat через gpt2giga

Как прогнать Toolathlon на модели GigaChat, используя [gpt2giga](https://github.com/ai-forever/gpt2giga) — прокси, который поднимает локальный OpenAI-совместимый эндпоинт поверх GigaChat API.

Схема: публичный eval-сервис Toolathlon исполняет задачи в своих контейнерах, а все LLM-вызовы туннелирует по WebSocket (`--mode private`) на вашу машину — в локально запущенный gpt2giga, который переводит их в вызовы GigaChat.

```
Toolathlon eval server ──ws──▶ eval_client (ваша машина) ──▶ gpt2giga :8090 ──▶ GigaChat API
```

## Требования

1. Python-окружение репозитория (достаточно `httpx`, `typer`, `websockets` для eval_client; Docker не нужен — контейнеры крутятся на eval-сервере).
2. GigaChat credentials в `~/gigainference` — скрипт сам подхватит `.env`-файл оттуда (нужна переменная `GIGACHAT_CREDENTIALS`, либо `GIGACHAT_USER`+`GIGACHAT_PASSWORD`). Можно и просто экспортировать `GIGACHAT_CREDENTIALS` в окружение.
3. `gpt2giga` — скрипт установит сам (`uv tool install gpt2giga` или `pip install gpt2giga`), либо поставьте заранее.

## Запуск

```bash
# 1. Проверить, что прокси и credentials работают (один тестовый запрос к GigaChat):
bash scripts/run_gpt2giga_eval.sh smoke

# 2. Дебаг-прогон одной задачи:
bash scripts/run_gpt2giga_eval.sh debug find-alita-paper

# 3. Полный прогон бенчмарка:
bash scripts/run_gpt2giga_eval.sh full
```

Результаты складываются в `./results/gpt2giga_<model>/` (логи, траектории, лог самого прокси `gpt2giga.log`).

## Настройки

Все параметры переопределяются переменными окружения:

| Переменная | По умолчанию | Что задаёт |
|---|---|---|
| `GIGAINFERENCE_DIR` | `~/gigainference` | где искать `.env` с credentials |
| `MODEL_NAME` | `GigaChat-2-Max` | модель GigaChat для оценки |
| `GPT2GIGA_PORT` | `8090` | порт локального прокси |
| `SERVER_HOST` | `47.253.6.47` | хост публичного eval-сервиса |
| `SERVER_PORT` / `WS_PROXY_PORT` | `8080` / `8081` | порты eval-сервиса |
| `WORKERS` | `10` | параллельные воркеры |
| `OUTPUT_DIR` | `./results/gpt2giga_<model>` | куда писать результаты |

Пример — прогон на GigaChat-2-Pro в 5 потоков:

```bash
MODEL_NAME=GigaChat-2-Pro WORKERS=5 bash scripts/run_gpt2giga_eval.sh full
```

## Примечания

- Если в вашем окружении GigaChat API работает с самоподписанными сертификатами, добавьте `GIGACHAT_VERIFY_SSL_CERTS=False` в `.env` в `~/gigainference`.
- Прокси стартует с отключённой API-key-авторизацией (`GPT2GIGA_ENABLE_API_KEY_AUTH=False`) и слушает только `127.0.0.1` — наружу он не торчит, ключ eval_client'у передаётся заглушкой `dummy`.
- Если gpt2giga уже запущен на нужном порту, скрипт переиспользует его и не трогает при выходе.
- Про сам eval-сервис и лимиты см. [EVAL_SERVICE_README.md](EVAL_SERVICE_README.md).
