defmodule RitmicaWeb.GroupsLive.SessionCard.ParticipantStatus do
  @moduledoc false
  use Gettext, backend: Ritmica.Gettext

  def status(%{payment_hold: true, status: :confirmed}), do: :payment_hold
  def status(%{status: :confirmed} = booking), do: Ritmica.Scheduling.display_status(booking)
  def status(%{status: other}), do: other

  def attendance_label(booking, session), do: label(attendance_status(booking, session))

  def attendance_status(booking, session, kind \\ :group) do
    cond do
      kind == :group and is_nil(session.cancelled_at) and not booking.payment_hold and
        booking.status in [:confirmed, :completed] and
          not DateTime.before?(DateTime.utc_now(), session.ends_at) ->
        Ritmica.Scheduling.group_attendance(booking, session)

      booking.status == :completed ->
        :arrived

      true ->
        status(booking)
    end
  end

  def label(:waiting), do: gettext("Ожидается")
  def label(:acknowledged), do: gettext("Подтвердил")
  def label(:arrived), do: gettext("Визит засчитан")
  def label(:completed), do: gettext("Завершён")
  def label(:cancelled), do: gettext("Отменён")
  def label(:no_show), do: gettext("Неявка")
  def label(:absent), do: gettext("Неявка")
  def label(:payment_hold), do: gettext("Ожидает оплаты")
  def label(:rescheduled), do: gettext("Перенесён")

  def payment_label(nil, _attendance), do: nil

  def payment_label(%{state: :pending, methods: []}, :payment_hold), do: nil

  def payment_label(%{state: :pending, methods: methods}, :payment_hold),
    do: Enum.map_join(methods, " · ", &payment_method/1)

  def payment_label(%{state: state, methods: methods}, _attendance) do
    [payment_state(state) | Enum.map(methods, &payment_method/1)]
    |> Enum.reject(&is_nil/1)
    |> Enum.join(" · ")
  end

  def payment_state(nil), do: nil
  def payment_state(:free), do: gettext("Бесплатно")
  def payment_state(:paid), do: gettext("Оплачено")
  def payment_state(:partial), do: gettext("Оплачено частично")
  def payment_state(:pending), do: gettext("Ожидает оплаты")
  def payment_state(:review), do: gettext("Оплата требует проверки")
  def payment_state(:unpaid), do: gettext("Не оплачено")
  def payment_state(:refunded), do: gettext("Деньги возвращены")
  def payment_state(:refund_partial), do: gettext("Частичный возврат")

  def payment_method(:cash), do: gettext("Наличными")
  def payment_method(:link), do: gettext("По ссылке")
  def payment_method(:reserve), do: gettext("Онлайн")
  def payment_method(:pass), do: gettext("Абонемент")
  def payment_method(:certificate), do: gettext("Сертификат")

  def refund_label("succeeded"), do: gettext("Возврат выполнен")
  def refund_label("pending"), do: gettext("Возврат в обработке")
  def refund_label("failed"), do: gettext("Возврат требует проверки")
  def refund_label(_), do: gettext("Возврат ожидает проверки")
end
