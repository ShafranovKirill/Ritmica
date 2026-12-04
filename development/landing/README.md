# Референсы лендинга Ritmica

[Открыть визуальную галерею](index.html) · [YCLIENTS](yclients/README.md) · [YPLACES](yplaces/README.md) · [Рабочий набросок для Ritmica](ritmica-brief.md)

Снимок двух публичных главных страниц от 4 декабря 2026 года. YCLIENTS показывает, как продавать систему записи владельцу бизнеса. YPLACES показывает, как объяснять человеку запись, перенос, абонементы и работу приложения. [YCLIENTS](https://www.yclients.ru/) · [YPLACES](https://yplaces.com/).

## Что в папке

| Материалы | YCLIENTS | YPLACES |
| --- | --- | --- |
| Все скриншоты и визуальные ресурсы | [Галерея](yclients/gallery.html) | [Галерея](yplaces/gallery.html) |
| Порядок блоков, desktop и mobile | [Разбор](yclients/README.md) | [Разбор](yplaces/README.md) |
| Размеры всех блоков на девяти ширинах | [CSV](yclients/measurements/blocks.csv) | [CSV](yplaces/measurements/blocks.csv) |
| Изображения, размеры, URL, блоки | [CSV](yclients/assets.csv) · [JSON](yclients/assets.json) | [CSV](yplaces/assets.csv) · [JSON](yplaces/assets.json) |
| Исходные SVG из разметки | [Реестр](yclients/inline-svg.json) | [Реестр](yplaces/inline-svg.json) |
| Примеры интерактивных состояний | [Desktop](yclients/measurements/1440-states.json) · [mobile](yclients/measurements/390-states.json) | [Desktop](yplaces/measurements/1440-states.json) · [mobile](yplaces/measurements/390-states.json) |
| Координаты анимированных слоёв на семи позициях прокрутки | — | [Desktop](yplaces/measurements/1440-animation.json) · [mobile](yplaces/measurements/390-animation.json) |

## Как читать замеры

- `measurements/<ширина>.json` фиксирует координаты, размеры, цвет, шрифт, интерлиньяж, отступы, радиусы, тени и параметры раскладки доступных элементов. `box` измеряется в CSS-пикселях, `x` и `y` идут от начала страницы. `tn:…` соответствует ID элемента Tilda. Свойства `dataset` сохраняют доступные значения, заданные в конструкторе.
- `assets.json` связывает каждый URL с местом использования, типом ресурса и ширинами окна. `intrinsicSize` содержит размеры растрового оригинала или `viewBox` SVG. Локальные файлы сохранены в загруженном формате. Версии из CDN, включая оптимизированные и уменьшенные, остаются отдельными, если у них различается содержимое.
- Скриншоты целых страниц и первых экранов сняты при 390, 768, 1440 и 1920 px. Остальные замеры сделаны при 320, 480, 640, 980 и 1200 px. В Tilda у первого экрана YCLIENTS заданы 320, 640, 960 и 1200 px, у YPLACES — 320, 480, 640, 960 и 1200 px. Некоторые секции используют свои условия видимости, их видно по строкам `blocks.csv` и данным `artboard`.
- Полностраничный кадр показывает одно состояние страницы. Для движения, меню и FAQ используются отдельные браузерные кадры. Первый экран YCLIENTS доступен в вариантах с плашкой cookie и после её закрытия.
- Четыре запасных URL шрифта Slick на YCLIENTS вернули 404. Основные загружаемые шрифты сохранены. Файл аналитики YPLACES исключён из списка локальных ресурсов.

Галерея открывается прямо с диска. Файлы собраны для внутренней работы над дизайном, с привязкой к источнику.
