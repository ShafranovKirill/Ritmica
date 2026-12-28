defmodule RitmicaWeb.FinanceFields do
  @moduledoc false
  use Gettext, backend: Ritmica.Gettext
  use Phoenix.Component
  import RitmicaWeb.AdminFields, only: [booking_price: 2]

  def parse_status(raw, statuses),
    do: Enum.find_value(statuses, fn {key, _} -> if to_string(key) == raw, do: key end)

  def localized_statuses(),
    do: [
      pending: gettext("Ожидает подтверждения"),
      succeeded: gettext("Подтверждено"),
      canceled: gettext("Отменено"),
      review: gettext("На сверке")
    ]

  def localized_benefit_statuses(),
    do: [
      available: gettext("Действует"),
      depleted: gettext("Исчерпан"),
      expired: gettext("Истёк")
    ]

  defdelegate parse_date(value), to: RitmicaWeb.FinanceLive.BenefitForm, as: :parse_form_date

  defdelegate minor(value), to: RitmicaWeb.AdminFields, as: :amount_minor

  def status(raw, statuses \\ localized_statuses()),
    do: parse_status(raw, statuses)

  def label(status), do: Keyword.get(localized_statuses(), status, extra_label(status))
  defp extra_label(:refund_due), do: gettext("Поздняя оплата, возврат")
  defp extra_label(:released), do: gettext("Резерв освобождён")
  defp extra_label(:reconciling), do: gettext("На сверке")
  defp extra_label(:reserved), do: gettext("Зарезервировано")
  defp extra_label(:spent), do: gettext("Списано")
  defp extra_label(:restored), do: gettext("Восстановлено")
  defp extra_label(_), do: gettext("Требуется проверка")

  def kind(:reserve), do: gettext("Предоплата")
  def kind(:link), do: gettext("Платёжная ссылка")
  def kind(:cash), do: gettext("Оплата на месте")
  def kind(:package), do: gettext("Продажа абонемента")
  def kind(:advance), do: gettext("Предоплата")
  def kind(:settlement), do: gettext("Приход")
  def kind(:charge), do: gettext("Приход")
  def kind(:refund), do: gettext("Возврат")
  def kind(:pass), do: gettext("Абонемент")
  def kind(:certificate), do: gettext("Сертификат")
  attr(:checkout, :map, required: true)
  attr(:show_status, :boolean, default: true)

  def checkout_link(assigns) do
    ~H"""
    <div class="finance-checkout">
      <SaladUI.Badge.badge :if={@show_status} class="work-badge">{label(@checkout.status)}</SaladUI.Badge.badge>
      <a :if={@checkout.checkout_url} href={@checkout.checkout_url} target="_blank" rel="noopener noreferrer" class="work-button work-outline">{gettext("Открыть оплату")}</a>
      <RitmicaWeb.WorkplaceControls.input :if={@checkout.checkout_url} id={"checkout-url-#{@checkout.payment_reference}"} type="url" readonly value={@checkout.checkout_url} aria-label={gettext("Платёжная ссылка")} />
      <SaladUI.Button.button :if={@checkout.checkout_url} type="button" data-copy-field={"checkout-url-#{@checkout.payment_reference}"} class="work-button work-outline">{gettext("Скопировать ссылку")}</SaladUI.Button.button>
      <RitmicaWeb.WorkplaceControls.toast :if={@checkout.checkout_url}><span data-copy-feedback></span></RitmicaWeb.WorkplaceControls.toast>
    </div>
    """
  end

  def type_summary(%{kind: :pass} = row) do
    price =
      if row.price_minor, do: " " <> booking_price(row.price_minor, row.currency), else: ""

    gettext("%{visits} посещений", visits: row.terms["visits"]) <> price
  end

  def type_summary(row), do: booking_price(row.nominal_minor, row.currency)

  def message(:service_scope),
    do: gettext("Проверьте область услуги. Для общего типа сначала сделайте услугу общей.")

  def message(:dependent_services),
    do: gettext("Сначала отвяжите тип от общих услуг и услуг других локаций.")

  def message(:block_disabled), do: gettext("Модуль отключён для компании.")
  def message(:forbidden), do: gettext("Нет доступа к этому разделу.")
  def message(:not_found), do: gettext("Объект недоступен в выбранной локации.")
  def message(:invalid_filters), do: gettext("Проверьте даты и фильтры.")

  def message(:online_payment_required),
    do: gettext("Для предоплаты разрешите оплату онлайн в настройках услуги.")

  def message(:inactive_store), do: gettext("Выберите действующий магазин.")

  def message(:provider_not_configured),
    do: gettext("Настройка подключения отсутствует в защищённом хранилище.")

  def message(:amount_exceeds_balance), do: gettext("Сумма превышает доступный остаток.")
  def message(:payment_pending), do: gettext("Платёж ещё не подтверждён.")
  def message(:payment_exists), do: gettext("По визиту уже есть платёж.")

  def message(:certificate_unavailable),
    do: gettext("Сертификат не подходит по условиям или остатку.")

  def message(:invalid_renewal),
    do: gettext("Этот абонемент недоступен для продления. Обновите выбор.")

  def message(:pass_unavailable), do: gettext("Абонемент не подходит по условиям или остатку.")

  def message(:invalid_booking_state),
    do: gettext("Текущее состояние визита не допускает действие.")

  def message(:sale_unavailable), do: gettext("Для выбранного вида продажа по ссылке недоступна.")

  def message(:idempotency_conflict),
    do: gettext("Команда с этим номером уже выполнена. Откройте актуальные данные.")

  def message(_), do: gettext("Проверьте введённые данные и допустимость операции.")
end
