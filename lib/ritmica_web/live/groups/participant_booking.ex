defmodule RitmicaWeb.GroupsLive.SessionCard.ParticipantBooking do
  @moduledoc false
  use Gettext, backend: Ritmica.Gettext
  import Phoenix.Component
  alias Ritmica.Bookings
  alias Ritmica.Permissions
  alias Ritmica.Workplace
  import RitmicaWeb.GroupsLive.Workspace, only: [refresh: 1, in_groups: 3, message: 1]
  import RitmicaWeb.GroupsLive, only: [manager?: 1]

  def can_add_client?(data) do
    %{details: details, org: org} = data

    manager?(org) && Ritmica.Permissions.available?(org, :book) &&
      is_nil(details.session.cancelled_at) && is_nil(details.session.attendance_closed_at) &&
      !details.closing? && details.can_book? && details.remaining > 0
  end

  def can_create_client?(data),
    do: can_add_client?(data) && Permissions.available?(data.org, :create_customer)

  def book_selected(
        "participant-book",
        %{"key" => key},
        %{
          assigns: %{
            data: %{page: :session} = data,
            actor: actor,
            selected: %{} = selected,
            key: key
          }
        } = socket
      ) do
    if can_add_client?(data) do
      result =
        in_groups(data, actor, fn ->
          Ritmica.Customers.with_selection(
            actor,
            data.org.id,
            data.branch.id,
            selected,
            fn customer ->
              Bookings.book(actor, data.org.id, key, customer, [participant_request(data)])
            end
          )
        end)

      participant_booking_result(socket, result)
    else
      assign(socket, notice: seat_error(data))
    end
  end

  def book_selected(_, _, socket), do: socket

  def participant_request(data),
    do: %{branch_id: data.branch.id, session_id: data.details.session.id}

  def participant_booking_result(socket, result) do
    kind = socket.assigns.data.kind
    socket = refresh(socket)

    case result do
      {:ok, _} ->
        assign(socket,
          selected: nil,
          search: "",
          matches: nil,
          search_error: nil,
          new_client: nil,
          new_client_initial: nil,
          new_client_errors: %{},
          key: Workplace.random_token(),
          notice:
            if(kind == :personal,
              do: gettext("Клиент записан."),
              else: gettext("Участник записан.")
            )
        )

      {:error, {:unavailable, _}} ->
        assign(socket, notice: seat_error(socket.assigns.data))

      {:error, :unavailable} ->
        assign(socket, notice: seat_error(socket.assigns.data))

      {:error, :pass_required} ->
        assign(socket, notice: gettext("Для записи на это занятие нужен действующий абонемент."))

      {:error, reason} ->
        assign(socket, notice: message(reason))
    end
  end

  def seat_error(%{kind: :personal, details: %{remaining: count}}) when count <= 0,
    do: gettext("Это время уже занято.")

  def seat_error(%{kind: :personal}),
    do: gettext("Не удалось записать клиента. Проверьте расписание.")

  def seat_error(%{details: %{remaining: count}}) when count <= 0,
    do: gettext("Мест нет. Состав обновлён.")

  def seat_error(_), do: gettext("Не удалось записать участника. Проверьте расписание и состав.")
end
