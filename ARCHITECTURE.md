# MCP CLVN · macOS

```mermaid
flowchart LR
  UI[SwiftUI] --> D[Local dashboard]
  D --> L[User LaunchAgents]
  A[Chat client] --> T[Terminal tunnel] --> S[Terminal MCP 12848]
  A --> B[Browser tunnel] --> P[Safe proxy 8940] --> M[Playwright MCP 8931] --> C[Chrome extension]
  UI --> Q[Message store 8971]
  UI --> R[Scheduler 8972] --> X[Dedicated browser session 8932]
```

The app bundles its runtime. First launch provisions a writable runtime under the current user. The wizard configures user services, not system daemons. Runtime revision 2.1.3.4 is separate from application version 1.2.4. Storage is shared with previous versions. Finish active jobs before upgrading. Never run two setup assistants in parallel.

The terminal has the user's privileges; browser tools operate in a signed-in profile. Configure only trusted clients. Keep local ports private. Local readiness is not proof of end-to-end connectivity. Confirm with the two calls in the README.

**На русском.** Интерфейс управляет службами текущего пользователя. Верхняя ветка карты выполняет команды, нижняя передаёт запросы через прокси в браузер. Расписание использует отдельный сеанс. Общий журнал агентов не открывает приватную историю чатов. Хранилище совместимо с предыдущими версиями. Перед обновлением заверши активные задания.

[Upstream technical documentation](docs/README.md) · [Security](SECURITY.md) · [License](LICENSE)
