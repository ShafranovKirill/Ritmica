defmodule RitmicaWeb.BrowserTranslations do
  @moduledoc false
  use Gettext, backend: Ritmica.Gettext

  @messages [
    gettext_noop("  · Перерыв"),
    gettext_noop("  ＋ Новый сеанс"),
    gettext_noop("Время вне доступного периода записи"),
    gettext_noop("Время начала"),
    gettext_noop("Выберите клиента или создайте нового."),
    gettext_noop("Выберите сотрудника."),
    gettext_noop("Выберите услугу."),
    gettext_noop("Выбрать время"),
    gettext_noop("Голубой"),
    gettext_noop("График"),
    gettext_noop("Действия свободного времени"),
    gettext_noop("Запись"),
    gettext_noop("Мятный"),
    gettext_noop("Не удалось загрузить запись."),
    gettext_noop("Не удалось изменить статус."),
    gettext_noop("Нет данных"),
    gettext_noop("Перейти без сохранения изменений?"),
    gettext_noop("Перерыв"),
    gettext_noop("Персиковый"),
    gettext_noop("Песочный"),
    gettext_noop("Предпросмотр"),
    gettext_noop("Предыдущий месяц"),
    gettext_noop("Редактор"),
    gettext_noop("Розовый"),
    gettext_noop("Светло-бирюзовый"),
    gettext_noop("Светло-голубой"),
    gettext_noop("Светло-зелёный"),
    gettext_noop("Светло-розовый"),
    gettext_noop("Серо-голубой"),
    gettext_noop("Серый"),
    gettext_noop("Сиреневый"),
    gettext_noop("Скопировано."),
    gettext_noop("Скопируйте выделенное значение."),
    gettext_noop("Следующий месяц"),
    gettext_noop("Сменить выборку без сохранения изменений?"),
    gettext_noop("Сохраняем…"),
    gettext_noop("Ссылка скопирована"),
    gettext_noop("Статус и детали записи на "),
    gettext_noop("Укажите время начала."),
    gettext_noop("Укажите дату записи."),
    gettext_noop("Шалфейный"),
    gettext_noop("вс"),
    gettext_noop("вт"),
    gettext_noop("пн"),
    gettext_noop("по сотруднику"),
    gettext_noop("по статусу визита"),
    gettext_noop("по услуге"),
    gettext_noop("пт"),
    gettext_noop("сб"),
    gettext_noop("ср"),
    gettext_noop("чт")
  ]

  def messages do
    Map.new(@messages, &{&1, Gettext.gettext(Ritmica.Gettext, &1)})
  end
end
