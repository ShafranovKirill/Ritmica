defmodule RitmicaWeb.JournalPanels do
  @moduledoc "Drawer navigation local to one journal LiveView. Each destination checks its own access."
  use Gettext, backend: Ritmica.Gettext
  import Phoenix.Component, only: [assign: 2, assign: 3]
  alias RitmicaWeb.{DrawerPaths, JournalPaths, PageTrail}
  alias RitmicaWeb.OperationsLive.CustomerCard
  import RitmicaWeb.WorkplaceLive.JournalFilters, only: [journal_params: 1]

  @card_keys ~w(client client_branch tab before entries_page page_ref panel_step people_page people_sort)

  def base(a), do: JournalPaths.journal_path(a.organization.id, a.branch.id, journal_params(a))

  # Distinguish opening the same record again from going back to it.
  def next_base(a), do: customer(base(a), %{"panel_step" => length(a.panel_stack)})

  def customer(base, card) do
    uri = URI.parse(base)
    query = Map.merge(URI.decode_query(uri.query || ""), Map.take(card, @card_keys))
    URI.to_string(%{uri | query: URI.encode_query(query)})
  end

  def prepare(socket, params, uri) do
    {card, trail} = PageTrail.read(Map.take(params, @card_keys), uri, socket.assigns.actor)

    assign(socket,
      card_params: card,
      visit_trail: trail,
      editor_id: Ecto.UUID.generate(),
      draft: %{},
      card_feedback: nil,
      card_errors: %{},
      customer: nil
    )
  end

  def load(%{assigns: %{error: nil, live_action: :journal, branch: %{}} = a} = socket) do
    if a.card_params["client"] && !a.session_drawer && !a.visit_drawer && !a.new_booking do
      data = %{org: a.organization, branches: a.branches}

      case CustomerCard.load_overlay(a.actor, data, a.card_params, a.visit_trail) do
        {:ok, customer} -> assign(socket, :customer, customer)
        _ -> assign(socket, :customer, nil)
      end
    else
      assign(socket, :customer, nil)
    end
  end

  def load(socket), do: assign(socket, :customer, nil)

  # Store only local paths generated from typed, authorized drawers. A tab change
  # updates the current frame. The close button always goes to the journal root.
  def track(socket) do
    a = socket.assigns

    stack =
      case frame(a) do
        nil ->
          []

        {key, _, _} = current ->
          case a.panel_stack do
            [{^key, _, _} | rest] ->
              [current | rest]

            [_, {^key, _, _} | rest] ->
              [current | rest]

            [{{org, branch, _, _}, _, _} | _] = frames
            when org == a.organization.id and branch == a.branch.id ->
              [current | remember_position(frames, a.card_params)]

            _ ->
              [current]
          end
      end

    back =
      case stack do
        [_, {_, path, label} | _] -> {path, label}
        _ -> nil
      end

    assign(socket, panel_stack: stack, panel_back: back)
  end

  defp remember_position([{{_, _, kind, _} = key, url, label} | rest], %{"client" => _} = card)
       when kind in [:group, :personal] do
    position = Map.take(card, ~w(people_page people_sort))
    url = if position == %{}, do: url, else: customer(url, position)
    [{key, url, label} | rest]
  end

  defp remember_position(frames, _), do: frames

  defp frame(%{error: error}) when not is_nil(error), do: nil

  defp frame(%{customer: %{client: client}} = a),
    do:
      entry(a, :customer, client.id, customer(base(a), a.card_params), gettext("Назад к клиенту"))

  defp frame(%{session_drawer: %{details: %{session: session}, kind: kind}} = a) do
    extras = Map.take(a.params, ~w(record_focus record_tab people_page people_sort))

    entry(
      a,
      kind,
      session.id,
      DrawerPaths.path(base(a), kind, session.id, extras),
      gettext("Назад к занятию")
    )
  end

  defp frame(%{visit_drawer: %{visit: visit}} = a) do
    extras =
      Map.merge(
        DrawerPaths.visit_context(a.params),
        Map.take(a.params, ~w(tab history_page panel_step))
      )

    entry(
      a,
      :visit,
      visit.id,
      DrawerPaths.path(base(a), :visit, visit.id, extras),
      gettext("Назад к визиту")
    )
  end

  defp frame(%{visit: %{id: id}} = a),
    do:
      entry(
        a,
        :visit,
        id,
        JournalPaths.visit_path(a.organization.id, id, a.params),
        gettext("Назад к визиту")
      )

  defp frame(_), do: nil

  defp entry(a, kind, id, url, label),
    do: {{a.organization.id, a.branch.id, kind, {id, a.params["panel_step"]}}, url, label}
end
