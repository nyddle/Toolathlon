# Toolathlon: gigachat-10b-reasoning — результаты прогона

Дата: 2026-08-21. Модель: `gigachat-10b-reasoning` за туннелем
`krestnikov-10b-reasoning.ru.tuna.am` (OpenAI-совместимый API, авторизация
`X-Token`), подключена через `scripts/xtoken_proxy.py`. Прогон локальный
контейнеризованный (`scripts/run_10b_reasoning_local.sh batch`), quickstart-режим,
maxstep=100, дефолтные сэмплинг-параметры.

Гонялись **31 из 108** задач finalpool — все, что не требуют внешних аккаунтов
(Notion, Canvas, почта, Google Sheets и т.п. в этом окружении не настроены).
Полный бенчмарк со всеми аккаунтами — через публичный eval-сервис:
`bash scripts/run_10b_reasoning_local.sh service` (с машины, где доступен HTTP :8080).

## Итог

| Вердикт | Задач | Комментарий |
|---|---|---|
| PASS | **0** | — |
| FAIL | **26** | честные провалы модели |
| NO_RESULT | 5 | ограничения окружения, модель не при чём |

**Score: 0/26 (0%) на валидно отработавших задачах.**
Для контекста: фронтир-модели набирают на Toolathlon ~30–40%; benchmark
длинногоризонтный и жёсткий (оценка бинарная, частичное выполнение не засчитывается).

## NO_RESULT — ограничения окружения (из статистики исключены)

- `k8s-mysql`, `k8s-pr-preview-testing`, `k8s-redis-helm-upgrade` — kind не может
  поднять кластер во вложенной песочнице (kubeadm init падает).
- `fillout-online-forms` — препроцессу нужны Google-креденшелы.
- `git-milestone` — препроцессу нужен GitHub-токен.

## FAIL — причины по задачам

Паттерн общий: агент осмысленно пользуется инструментами (в среднем ~15 вызовов,
суммарно 1234 шага траекторий), но **не доводит задачу до конца** — чаще всего
вообще не создаёт требуемые выходные файлы, либо нарушает формат/условия задания.

| Задача | Причина провала |
|---|---|
| find-alita-paper | скачала не ту статью (Alita-G, окт. 2025) при ограничении «июнь 2025 или раньше»; не переименовала PDF |
| add-bibtex | не добавила 5 из 5 недостающих bibtex-записей (совпало 0) |
| academic-pdf-report | в Excel нет колонок First Author, Google Scholar Profile |
| arrange-workspace | структура файлов не совпала с ожидаемой |
| cooking-guidance | не создан shopping.csv |
| course-schedule | не создан exam_schedule.jsonl |
| courses-ta-hws | ожидалось 33 .c-файла, найдено 0 |
| cvpr-research | не создан top3_match_researchers.txt |
| detect-revised-terms | не создан revised_terms.csv |
| dietary-health | ответ не соответствует требуемому паттерну |
| excel-data-transformation | не создан Processed.xlsx |
| excel-market-research | не создан segment_growth_rates.xlsx |
| hk-top-conf | контентная проверка не пройдена |
| imagenet | не создан survey.tex |
| interview-report | не создан отчёт .docx |
| language-school | в таблице нет требуемых колонок |
| logical-datasets-collection | не найдено table-окружение в tex |
| paper-checker | проверки содержимого не пройдены |
| privacy-desensitization | не создан десенсибилизированный csv |
| profile-update-online | не найдены позиции двух статей |
| reimbursement-form-filler | формат Excel не соответствует требованиям |
| sales-accounting | 121 строка вместо 126 |
| shopping-helper | 0/3 товаров обработано верно |
| university-course-selection | 1 файл вместо 4 |
| wandb-best-score | в CSV «step_234» вместо числа — грейдер упал на парсинге |
| wandb-shortest-length | 3 строки в CSV вместо 5–6 |

## Инфраструктура (починено в этой ветке)

1. `scripts/xtoken_proxy.py` — локальный прокси `Authorization: Bearer` → `X-Token`
   (+ инъекция `skip_special_tokens: false`), т.к. эндпоинт не принимает Bearer.
2. Проброс egress-прокси и CA-бандла в таск-контейнер
   (`TOOLATHLON_FORWARD_PROXY_ENV`, `TOOLATHLON_CA_BUNDLE` в `run_single_containerized.sh`).
3. Проброс proxy/CA-переменных в stdio MCP-серверы (`utils/mcp/tool_servers.py`) —
   MCP SDK запускает их с минимальным окружением, из-за чего arxiv и пр. не имели сети.

Сырые вердикты: `dumps/gigachat-10b-reasoning/batch_results.tsv`, траектории и
воркспейсы по задачам — `dumps/gigachat-10b-reasoning/finalpool/<task>/`
(в git не коммитятся, живут в контейнере сессии).

## Перепрогон с параметрами эндпоинта (t=0.7)

Повторный прогон тех же 26 валидных задач с параметрами из референсного вызова
эндпоинта: `temperature 0.7`, `max_tokens 16384`
(`configs/model_params_gigachat10b.json` через `TOOLATHLON_MODEL_PARAMS_FILE`),
`skip_special_tokens: false` — как и раньше, инъецируется прокси-шимом.

**Результат: 0/26 (0%) — идентично первому прогону.** Все 26 задач FAIL,
вердикты по задачам полностью совпадают с дефолтным прогоном; характер провалов
тот же (недосозданные выходные файлы, нарушения формата). Сэмплинг-параметры
на исход не повлияли.

Сырые вердикты: `results_data/gigachat-10b-reasoning-t07_batch_results.tsv`.
