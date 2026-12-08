# Hermes внутри Веры: устройство, сборка, обновление

Документ живой: механизм пишем по факту, по мере того как проходим реальные обновления.
Каждое пройденное обновление добавляем в «Журнал обновлений» внизу.

## Самодостаточность (решение от 2026-11-21)

Вера 0.3 несёт Hermes в себе и ничего не берёт с машины: ни `~/.hermes`, ни `hermes` на PATH,
ни переменные окружения пользователя.

```
Vera03.app/Contents/
├── MacOS/Vera
└── Resources/
    ├── hermes/                 пакет Hermes (только чтение): bin/hermes, hermes-agent/ (код без .git),
    │                           tools/ (CPython, node, chromium…), venv/ (зависимости), vera-payload.json
    ├── plugins/vera-pulse/     наш плагин-наблюдатель (пульс)
    ├── plugins/vera-setup/     наш плагин настройки (модель по умолчанию, бот Telegram, лимиты плана)
    ├── plugins/vera-ears/      распознаватель голосовых `gigaam` (TranscriptionProvider → `Vera --transcribe`)
    ├── plugins/vera-phone/     инструменты навигатора iPhone (`ctx.register_tool`, транспорт — файлы `phone-bridge/`)
    ├── plugins/vera-context/   описание каналов (`ctx.register_system_prompt_section` + `pre_llm_call`)
    └── hermes.lock.json
~/Library/Application Support/Vera03/      данные Веры (удалить вместе с приложением = ничего не осталось)
├── hermes/                     HERMES_HOME: config.yaml, .env (ключи), sessions, memories, logs, plugins/vera-pulse →
│   └── vera-pulse/             журнал пульса
└── home/                       HOME процессов Hermes
```

- **Пакет** собирается официальным `pm bundle` Hermes — тем же, что собирает его Desktop-приложение:
  код без `.git`, закреплённый CPython, хэш-проверенные зависимости, переносимые лаунчеры в `bin/`.
- **Штамп** `hermes-agent/install-stamp.json` пишем официальным `scripts/write_install_stamp.py` с
  `updateMechanism: external`: Hermes знает, что его обновляет не `hermes update`, а Вера, и не публикует
  свои команды на PATH. Вдобавок в конфиге `cli.expose_on_path: false`.
- **Окружение процессов Hermes** собирает Вера с нуля (`HermesRuntime.environment`): `HOME`, `HERMES_HOME`,
  `PATH` = `пакет/bin` + системные `/usr/bin:/bin:/usr/sbin:/sbin`, язык, `USER`/`TMPDIR`. Переменные
  пользователя (ключи API, PATH с Homebrew, `HERMES_*`) до Hermes не доходят.
- **Свой HOME** — потому что Hermes сам заглядывает в домашнюю папку (`Path.home()`): мастер настройки ищет
  `~/.claude`, `~/.codex`, `~/.cursor`, первый запуск кладёт лаунчеры в `~/.local/bin`. С подменённым HOME
  он видит и пишет только папку Веры. Это не песочница: по абсолютному пути агент (терминал, файлы) может
  дойти до любых файлов пользователя — так задумано, иначе агент бесполезен.
- **Шлюз** — свой: `hermes gateway attach --recover` под окружением Веры поднимает его из пакета
  (без launchd, гаснет сам после простоя).
- **Настройка** — в окне «Настройка» Веры по сокету шлюза: провайдеры и ключ — штатные методы
  (`model.options`, `model.save_key`, `setup.status`), те же, что у Desktop Hermes. Модель по умолчанию —
  через наш плагин `vera-setup` (RPC `plugin.vera-setup.set_main_model`): штатный `config.set model` работает
  только внутри живой сессии (отвечает 4001), а Desktop пишет её через HTTP `POST /api/model/set`; плагин
  вызывает ту же функцию (`web_server_config._prepare_main_assignment` + `_apply_model_assignment_sync`).
  Это внутренние имена Hermes — они в путях-контрактах замка. Ключ идёт по локальному сокету.
- **Лимиты плана** — `plugin.vera-setup.account_usage`: внутри Hermes `hermes_cli.runtime_provider.resolve_runtime_provider`
  + `agent.account_usage.fetch_account_usage` (тот же путь, что `/usage`); наружу — окна, проценты, сброс. Оба пути — в
  `contract_paths` замка.
- **Инструменты и описание каналов** — `vera-phone` (`ctx.register_tool`, вызов `handler(args, **kw)` → строка JSON) и
  `vera-context` (`ctx.register_system_prompt_section` — `session_info` с `session_id`, `platform`, `client`; хук
  `pre_llm_call` с `session_id`, `platform`). Вера передаёт `client` в `session.create` (`gateway/session_client.py`).
  При смене версии проверь эти сигнатуры.
- **Крон по кнопке** — RPC `plugin.vera-public.thoughts_make` («сформировать» в «Мыслях» на телефоне) внутри шлюза
  зовёт `cron.jobs.list_jobs(include_disabled=True)` (крон ищется по началу имени «Мысли Веры»), `cron.jobs.trigger_job(id)`
  (тот же путь, что `hermes cron run`) и `cron.scheduler.is_job_running(id)` (если нет — без проверки). `cron/jobs.py` —
  в `contract_paths` замка; при смене версии проверь эти сигнатуры.
- **Навык плагина** — `vera-mac` отдаёт навык студии штатным `ctx.register_skill("studio", path, description=…)`
  (`hermes_cli/plugins_content.py`, имя `vera-mac:studio`, читается `skill_view`). При смене версии проверь сигнатуру.
- **Браузер Веры** — `browser.cdp_url: http://127.0.0.1:9333` (Вера ставит один раз, метка `.vera-mac-1`):
  `browser_exec` работает в окне Веры; хук `pre_tool_call` плагина vera-mac открывает окно, если порт молчит
  (имена `browser_exec`, `browser_cdp`, `browser_dialog` — сверять при обновлении). Chromium берём тот, что Hermes
  поставил себе (`hermes/tools/chromium-*`).
  Ядро на сервере: тот же `browser.cdp_url` ставит `scripts/server-deploy.sh`; `browser_exec` берёт его первым
  (`get_cdp_override`, `tools/browser_session_cdp.py` в замке). Порт слушает передача плагина (`relay.py`) и везёт
  байты на Мак RPC `plugin.vera-mac.pull/push` (`hermes_cli/plugin_rpc.py`, `gateway/session_plugin_rpc.py`: обработчики
  в неограниченном пуле потоков шлюза; `tui_gateway/ws.py`: вызовы одного подключения — по очереди, поэтому у передачи
  свои подключения; `gateway.ping` шлюз отвечает из цикла чтения, мимо этой очереди, — поэтому `GatewayClient`
  считает линию мёртвой после двух пингов без ответа подряд и переподключается: занятое ядро на пинг отвечает,
  а тихая линия через туннель иначе держала «подключено», пока все вызовы истекали). События плагина (`broadcast_plugin_event`) в `hermes gateway run` не доходят — поэтому опрос.
  `mac_browser` (окно) — файлы `$VERA_DATA/browser-bridge/` и RPC `take/done` (заодно пульс Мака, `mac-alive`). Без
  пульса 12 с — сразу «Мака нет», хук блокирует браузерный инструмент, чтобы ядро не открыло свой Chromium.
  Файлы для форм: `upload_file` браузерного харнесса Hermes (`DOM.setFileInputFiles`) берёт путь на машине браузера —
  поэтому `mac_browser to_mac` кладёт файл на Мак (RPC `…fetch`), а скачанное везёт обратно `from_mac` (RPC `…put`).
- **Команды в «Вводе»** — маршрут клиента Hermes для сессий общего шлюза (`hermes_cli/gateway_chat_view.py`,
  `gateway_chat_commands.py`, `gateway_mutations.slash_mutation` — в замке), у нас `HermesBridge/GatewayCommands`:
  `/model` `/compress` `/title <имя>` `/undo` `/retry` — `session.mutate` (ревизия и поколение из `session.resume`;
  предупреждение Hermes о модели — `confirmation_required`, согласие — `/model … --yes`, тот же запрос с `confirm`),
  `/stop` — `session.interrupt`, `/yolo` — `config.set`, остальное — `slash.exec`; его отказ `unsupported_command`
  показывается как есть (раньше подменялся ошибкой запасного `command.dispatch`), `4018` (навык) — `command.dispatch`.
  `/new` и `/branch` у Веры не выполняются: разговор один. При обновлении сверить этот маршрут.
- **Сессий в `session.list`** — не больше 200 за страницу (`scope: stored`); больше — `invalid_params` на весь вызов.
- **Опись Hermes на схеме** — `tools.list` (наборы с именами инструментов: наши — `vera_*`) и `cron.manage list`
  (`schedule_display`) для секции «Наше в Hermes»; при смене версии проверь поля.
- **Голосовые сообщения** — `vera-ears` регистрирует распознаватель `gigaam` штатным `ctx.register_transcription_provider`
  (`agent/transcription_provider.py`, `agent/transcription_registry.py` — в замке); его выбирает `stt.provider: gigaam` в
  config.yaml Hermes. Hermes сам качает голосовое и зовёт `transcribe()`; плагин запускает `$VERA_EARS_BIN --transcribe <файл>`.
- **Живой пульс** — `vera-pulse` кроме журнала шлёт каждую строку событием `plugin.vera-pulse.event` через `hermes_cli.plugin_events.broadcast_plugin_event` (контракт — `hermes_cli/plugin_events.py` в замке); Вера берёт её из адаптера, журнал остаётся историей и запасным путём.
- **Ядро на сервере** ([`core-on-server.md`](core-on-server.md)) — Мак ходит к шлюзу на сервере по SSH: служба тикетов `hermes gateway tickets --serve` (её строки hello и тикетов) и адрес WebSocket с подпротоколом тикета (`gateway_ws_target`) — контракты `hermes_cli/gateway_runtime_tickets.py`, `hermes_cli/gateway_client.py` в замке. Hermes на сервере обновляет `scripts/server-deploy.sh --hermes` по тому же тегу из замка; история журнала и всё, что доска раньше читала с диска, — методы `plugin.vera-pulse.backlog` и `plugin.vera-pulse.board`.
- **Bootstrap** при каждом старте (`HermesBootstrap.ensure`): папки, ссылки `plugins/vera-pulse` и
  `plugins/vera-setup` на копии в бандле (переживают перенос приложения), один раз — `expose_on_path: false`
  и `plugins enable` для каждого плагина.

### Размер

Пакет v0.23.3 — 2,4 ГБ (venv 1,3 ГБ, tools 0,8 ГБ: chromium 367 МБ, node 222 МБ, драйвер управления
компьютером 150 МБ, ffmpeg 63 МБ), `.app` — 2,3 ГБ (без uv-cache). Урезать можно отказом от
необязательных возможностей (браузер, управление компьютером) — отдельное решение.

### Какую версию берём

LTS у Hermes нет. Каналы: **stable** (только финальные теги `vX.Y.Z`, их и берём), canary, main.
Две схемы тегов (`v0.23.3` и `v2026.9.24`) — берём семвер-тег последнего stable.

## Сборка

| Шаг | Команда | Где |
|---|---|---|
| сборочная копия на теге | `scripts/hermes-install.sh [тег]` (вызывается из build-hermes) | `~/.vera03/hermes` |
| пакет | `scripts/build-hermes.sh [тег]` (~5–10 мин с нуля) | `~/.vera03/build/payload` |
| приложение | `scripts/bundle.sh release` (~75 с) | `app/.build/Vera03.app` |
| CLI как у Веры (отладка) | `scripts/vhermes …` | — |

Сборочная копия — только инструмент сборки; Вера её не запускает.

## Обновление

Вера зависит от **внутренних** контрактов Hermes (провод шлюза `hermes-gateway-v1`, вывод `attach --json`,
методы `model.*`/`config.set`, хуки и API плагинов), а он их двигает даже в патч-версиях
(`0.23.1 → 0.23.2` — 14 изменённых файлов-контрактов).

1. **Замок — `hermes.lock.json`**: тег, commit, протокол, пути-контракты, хуки vera-pulse.
2. **Вера сверяет на старте** commit пакета (`vera-payload.json`) и `code_sha` шлюза с замком:
   `HERMES v0.23.3 · ПРОВЕРЕН` или `НЕ ПРОВЕРЕН` с причинами.
3. **Процедура:**
   1. `scripts/hermes-check.sh --fetch v<новая>` — дифф путей-контрактов и наличие хуков в кандидате.
   2. Контракты менялись — читаем дифф, правим `HermesBridge` / `SetupModel` / `vera-pulse`.
   3. `scripts/build-hermes.sh v<новая>` → `scripts/bundle.sh release` → снимки доски и настройки.
   4. Обновляем `hermes.lock.json`, запись в журнал, отдельный коммит.
   Откат — пересобрать с прежним тегом. Данные в `Application Support/Vera03` переживают обе стороны.

## Журнал обновлений

| Дата | Hermes | Контракты | Что пришлось поправить |
|---|---|---|---|
| 2026-11-21 | v0.23.3 (`caafe5389ae5`), пакет внутри Vera03.app | исходная точка | — |
| 2026-11-21 | v0.23.3 | — | окно «Настройка» писало модель через `config.set model` без сессии — Hermes отвечает 4001, модель не сохранялась; заменено на плагин `vera-setup` |

Вера показывает на схеме (значок версии в плитке Hermes: «новее нет» / «есть … ↗»), есть ли на GitHub stable новее, чем в замке. Это только подсказка: обновление — по этой процедуре.

Размер кадра шлюза: Вера принимает кадры до того же предела, что и сервер Hermes (`_DESKTOP_ATTACHMENT_WS_MAX_BYTES` в `hermes_cli/web_server_boundary.py`, сейчас 384 МиБ; `GatewayClient.maximumFrame`). При обновлении сверить.

Переписка Telegram: адаптер читает сессию методом `session.transcript` (`tui_gateway/contracts/canonical_stored_reads.py`: `order: latest`, `limit`, строки `rows` того же вида, что `display_messages` у `session.resume`). При обновлении сверить параметры и вид строк.

Прерванный ход: Hermes пишет в историю строку-метку `Operation interrupted: waiting for model response (N s elapsed).`
(`INTERRUPT_WAITING_FOR_MODEL_PREFIX` в `agent/conversation_loop.py`) как реплику ассистента; Вера показывает её
пометкой «ход прерван, пока ждал модель», а не словами Веры (`ChatTranscript.interruptNote`). При обновлении сверить текст метки.

Незавершённый ход: Hermes закрывает его своей строкой ассистента с `display_kind` (`failed_turn`; тексты —
`agent/turn_failure_copy.py`). Вера показывает её пометкой Hermes по-русски (`ChatTranscript.hermesNotices`); при
обновлении сверить тексты. Фоновый разбор после ответа (`agent/background_review.py`) пишет в журнал пульса свой ход без
`session.end` — доска подписывает его «фон после ответа» (`RequestLog.afterAnswer`).
