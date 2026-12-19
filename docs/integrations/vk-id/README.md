# VK ID

[Все интеграции](../README.md)

Бэкенд Ritmica запускает OAuth с PKCE для входа в публичную запись. Адаптер хранится в [ClientLogin.Providers](../../../lib/ritmica/client_login/providers.ex). Живой вход требует зарегистрированного приложения и HTTPS-окружения.

| Шаг | Что использует Ritmica |
| --- | --- |
| Запуск | `https://id.vk.com/authorize`, режим `code`, зарегистрированный callback `/client-login/vk`, `state`, PKCE S256 и разрешение `phone`. |
| Возврат | Сервер связывает `state` с попыткой в браузере и получает `code` и `device_id`. |
| Обмен кода | `POST /oauth2/auth` на хосте VK ID с исходным redirect URI, PKCE verifier и параметрами попытки. |
| Профиль | `POST /oauth2/user_info` с access token. Адаптер сверяет идентификаторы пользователя из обмена и профиля. |
| Настройка | `VK_ID_CLIENT_ID`. Для доверия номеру требуется настройка провайдера и выдача номера VK в реальном кабинете. |

В пилоте проверьте возврат с телефона, отмену согласия, отсутствующий номер, повторный callback и переход на форму исходной студии. Правила неподтверждённого контакта описаны в [справке по входу](../phone-and-login.md).

Справка сверена 4 декабря 2026 года. [VK ID Web SDK](https://github.com/VKCOM/vkid-web-sdk) · [Результат бэкенда](../../../development/backend-stages/03-result.md)
