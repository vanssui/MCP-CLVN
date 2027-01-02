# MCP CLVN

## 1.2.4 · Preview

**Автозапуск по желанию.** После подключения обоих каналов откройте «Первое подключение» → шаг 7 → «Включить автозапуск». При следующем входе в macOS терминальный туннель, браузер, прокси и его туннель запустятся в фоне, даже если окно закрыто. При сбое macOS попробует запустить процесс заново. «Стоп» действует до ручного запуска или нового входа. Для постоянного отключения выберите «Отключить автозапуск» на шаге 7 и войдите в macOS заново. Локальная служба терминала и панель управляются отдельно. После обновления с 1.2.3 не создавайте новые ключи: откройте шаг 7 и проверьте настройку. Если кнопка недоступна, проверьте шаг 4 и разрешения фоновых служб macOS. При установке с помощью ИИ не включайте фоновый доступ без согласия владельца.

**Optional auto-start.** After configuring both channels, open First Connection → step 7 → Enable auto-start. At your next macOS login, both tunnels, the browser service and proxy start in the background without the app window. macOS retries after an abnormal exit. Stop lasts until Start or the next login. To opt out, choose Disable auto-start at step 7 and log in again. The local terminal service and dashboard are separate. Upgrading from 1.2.3? Check step 7 without creating new keys. If disabled, check step 4 and macOS background permissions. AI assistants: ask the owner before enabling background access.

## 1.2.3 · Preview

- Localized setup examples instead of screenshots tied to an older interface.
- Consistent naming in the setup assistant, browser tab groups, diagnostics and bundled skills.
- Existing credentials and service paths remain compatible. Finish active jobs before upgrading.
- Fixed the schedule test runner for paths containing spaces.

## 1.2.2 · Preview

Network map, Russian and English UI, bundled browser and terminal tools, local user guides.

See [LICENSE](LICENSE) and [THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md) for attribution and third-party terms.
