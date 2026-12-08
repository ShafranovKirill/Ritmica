# Логотипы Ritmica

Готовые файлы для сайта, документов и соцсетей лежат в [`exports/`](exports/). У экспортов фиксированные цвета, поэтому они выглядят одинаково в разных редакторах и браузерах.

| Что нужно | Какие файлы взять |
| --- | --- |
| Логотип с надписью | `exports/svg/ritmica-wordmark-*.svg` или PNG шириной 320, 640 и 1280 px |
| Квадратный знак | `exports/svg/ritmica-symbol-*.svg` или PNG 64, 128, 256 и 512 px |
| Иконка вкладки | `exports/icons/favicon.ico` с размерами 16, 32 и 48 px или векторный знак |
| Иконка на домашнем экране Apple | `exports/icons/apple-touch-icon.png`, 180 × 180 px |
| Иконки устанавливаемого веб-приложения | `exports/icons/pwa-192.png` и `pwa-512.png`. У обеих иконок сплошной фон и отступы для обрезки по форме, подходит `purpose: "any maskable"` |
| Аватар | `exports/social/avatar-1024.png`, 1024 × 1024 px |
| Превью ссылки | `exports/social/share-1200x630.png`, 1200 × 630 px |

`burgundy` — основной бордовый вариант. `graphite` — нейтральный вариант для светлого фона. `light` — светлый вариант для тёмного фона. У обычных SVG и PNG фон вокруг знака прозрачный.

Для масштабирования бери SVG. Для редакторов, которые принимают только картинки, бери PNG ближайшего большего размера. JPEG имеет смысл экспортировать для площадки, которая требует его при загрузке. Для печати согласуй с типографией цветовой профиль и формат файла.

Иконки подготовлены по [рекомендациям для веб-приложений](https://web.dev/learn/pwa/web-app-manifest) и [документации Apple по Web Clips](https://developer.apple.com/library/archive/documentation/AppleApplications/Reference/SafariWebContent/ConfiguringWebApplications/ConfiguringWebApplications.html). Текущий интерфейс использует файлы в корне `brand/`.
