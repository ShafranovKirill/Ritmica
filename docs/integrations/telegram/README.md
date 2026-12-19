# Telegram Login

[Все интеграции](../README.md)

Ritmica использует OpenID Connect с обменом authorization code и PKCE. Контракт провайдера доступен локально в [OIDC Discovery](../reference/telegram-oidc.json), полученном 4 декабря 2026 года. Ключи проверки подписи запрашиваются через JWKS во время работы.

1. В BotFather зарегистрируйте URL входа и HTTPS callback `/client-login/telegram` основного хоста. Задайте `TELEGRAM_CLIENT_ID` и `TELEGRAM_CLIENT_SECRET`.
2. В начале попытки Ritmica отправляет пользователя на `/auth` с `openid profile phone`, `state`, `nonce` и PKCE S256. Код обменивается на `/token` с аутентификацией приложения на сервере.
3. [Адаптер](../../../lib/ritmica/client_login/providers.ex) проверяет RS256, издателя, аудиторию, срок действия и nonce. Номер принимается как подтверждённый при `phone_number_verified: true`.
4. При обязательной проверке контакта отсутствие подтверждённого номера ведёт на звонок или SMS. В тестовой студии проверьте вход с согласиями на профиль и номер, отказ от выдачи номера и повторный callback.

[Официальная справка Telegram Login](https://core.telegram.org/bots/telegram-login) · [Исходный OIDC Discovery](https://oauth.telegram.org/.well-known/openid-configuration) · [Правила подтверждения номера в Ritmica](../phone-and-login.md)
