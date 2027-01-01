---
name: tunnel-diagnostics
description: Диагностировать Secure MCP Tunnel, LaunchAgents, Chrome и доставку по таймеру.
---
# MCP CLVN — диагностика туннелей

## Назначение
ChatGPT не видит плагин, tunnel-client не подключается, не появляются инструменты после изменения Tunnel ID или runtime-ключа.

## Актуальные контуры
- **ChatTerminalHub**: профиль `~/.config/tunnel-client/chat-terminal-hub.yaml`, runtime API-ключ в macOS Keychain, server + OneShot + tunnel. Исполняемый скрипт `~/Library/Application Support/ChatTerminalHub/run-tunnel.sh`, а не прежний путь на Desktop; Dashboard исправляет старый LaunchAgent.
- **PlaywrightHub**: ID в `mcphub/playwright/.cache/tunnel.id`, ключ в Keychain (в старых настройках — защищённый файл); личный Chrome через CDP на MCP 8931, Safe proxy `127.0.0.1:8940/mcp`, tunnel-client.
- Имена плагинов ChatGPT и идентификаторы `tunnel_...` — разные сущности.

## AutoSend
AutoSend использует отдельный сеанс Playwright Extension (8932) и сервис расписаний (8972).

## Безопасная проверка
1. В MCP CLVN → Сеть проверь статус процессов и портов; это ещё не значит, что внешний туннель подключён.
2. В Настройках туннелей проверь наличие ID и индикатор сохранения ключа **без чтения самого секрета**.
3. Для TerminalHub допустима проверка профиля: `tunnel-client doctor --profile chat-terminal-hub --explain`, вывод очистить от токенов.
4. Прочитай журналы MCP CLVN и минимальные ошибки, не копируй секреты/целиком логи в чат.
5. Для TerminalHub проверь `launchctl print "gui/$(id -u)/com.chatterminalhub.tunnel"` и `ProgramArguments:0` в `~/Library/LaunchAgents/com.chatterminalhub.tunnel.plist`; путь должен вести в Application Support. Проверь разрешения Tunnels Read + Use, ассоциацию ChatGPT workspace, HTTPS к api.openai.com:443, локальный MCP endpoint.
6. После устранения причин сделай безопасный вызов инструмента из ChatGPT и только тогда ставь PASS.

## Восстановление
- Новый ключ вводится только локально в защищённое поле Настроек туннелей.
- Переподключай только нужный туннель и только с разрешения: TerminalHub может прервать текущий доступ к Mac.
- PlaywrightHub должен использовать Safe proxy `8940`, не открывать raw browser MCP `8931` наружу.

## Chrome и Playwright Extension

Проверь расширение в нужном профиле Chrome: «С чего начать» → «Первое подключение» → Google Chrome. Токен из Manage clients вводится только в защищённое поле мастера. Не проси его в чате. Проверь локальный MCP и затем прочитай заголовок тестовой вкладки через подключённый браузер. Не открывай доступ к портам извне.

## Долговременные задания после MCP disconnect

Перезапуск tunnel не является повторным запуском пользовательской команды. Если агент потерял ответ от `job_start`, сначала запроси `job_recent`, затем `job_status`/`job_watch`. Только `job_result` с достоверным `exit_code=0` позволяет считать локальную команду завершённой успешно. Для browser action ID используй `mcpgo_action_status`; после неизвестного результата Send не нажимай кнопку повторно.

## Восстановление MCP CLVN

После ручного успешного запуска Dashboard сохраняет право контроля
именно этого туннеля. /healthz проверяет liveness, /readyz — readiness.
Живой, но non-ready tunnel-client автоматически не убивается.
При трёх liveness-ошибках включается ограниченный reconnect/backoff;
Chrome, PTY и ранее запущенные команды не повторяются.
Для поиска заданий после обрыва: mcpgo_recover, затем job_status.
