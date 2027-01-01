defmodule Ritmica.Visits.Relations do
  @moduledoc false
  @behaviour Relix.Relations.Provider

  @impl true
  def definitions do
    %{
      types: %{
        account: :bigint,
        booking: :bigint,
        certificate: :bigint,
        company: :bigint,
        customer: :bigint,
        event: :bigint,
        form: :bigint,
        publication_version: :bigint,
        location: :bigint,
        note: :bigint,
        pass: :bigint,
        performer: :bigint,
        reservation: :bigint,
        series: :bigint,
        service: :bigint,
        session: :bigint,
        space: :bigint,
        wait_entry: :bigint,
        wait_invitation: :bigint
      },
      scopes: [:company],
      policies: [:visits],
      lifecycles: [:current],
      projections: %{
        reference: %{position: :integer},
        journal_card: %{
          position: :integer,
          customer_id: :integer,
          performer_id: :integer,
          service_id: :integer,
          space_id: {:nullable, :integer},
          session_id: {:nullable, :integer}
        }
      },
      filters: %{},
      limits: %{
        owner: %{
          page_default: 30,
          page_max: 100,
          sources_max: 100,
          group_default: 20,
          group_max: 20,
          items_max: 2000,
          string_bytes: 4096,
          token_bytes: 8192
        }
      },
      questions: [
        question(:quoted_version, :form, :publication_version, :page),
        question(:replayed_visits, :account, :booking, :page),
        question(:journal_staff, :location, :performer, :page),
        question(:journal_bookings, :account, :booking, :page),
        question(:created_visits, :customer, :booking, :page),
        question(:session_participants, :session, :booking, :grouped),
        question(:series_sessions, :series, :session, :page),
        question(:locked_sessions, :series, :session, :grouped),
        question(:public_sessions, :location, :session, :page),
        question(:reservations, :location, :reservation, :page),
        question(:shift_sessions, :performer, :session, :grouped),
        question(:shift_visits, :performer, :booking, :grouped),
        question(:waiting, :location, :wait_entry, :page),
        question(:candidates, :service, :wait_entry, :page),
        question(:invitations, :company, :wait_invitation, :page),
        question(:calendar_bookings, :account, :booking, :page),
        question(:calendar_classes, :account, :session, :page),
        question(:candidate_staff, :location, :performer, :grouped),
        question(:locked_classes, :company, :session, :grouped),
        question(:day_staff, :service, :performer, :page),
        question(:booking_events, :booking, :event, :page),
        question(:location_notes, :location, :note, :page),
        question(:performer_notes, :performer, :note, :page),
        question(:service_notes, :service, :note, :page),
        question(:customer_notes, :customer, :note, :page),
        question(:booking_notes, :booking, :note, :page),
        question(:session_notes, :session, :note, :page),
        question(:series_notes, :series, :note, :page),
        question(:pass_notes, :pass, :note, :page),
        question(:certificate_notes, :certificate, :note, :page)
      ]
    }
  end

  defp question(key, from, to, action) do
    profile = %{
      consumer: key,
      limits: :owner,
      archive: :current,
      denial_test: "test/scheduling/visit_relations_test.exs",
      budget: 1
    }

    %{
      key: key,
      version: 1,
      from: from,
      to: to,
      scope: :company,
      policy: :visits,
      lifecycle: :current,
      cardinality: :many_to_many,
      identity: :target,
      sources: [:direct],
      projection:
        cond do
          key == :journal_bookings -> :journal_card
          action == :page -> :reference
          true -> nil
        end,
      ordering:
        if(action == :page,
          do: [{:position, :asc, :last}, {:target_id, :asc, :last}],
          else: [{:target_id, :asc, :last}]
        ),
      traversal: :live,
      definition: "lib/ritmica/visits/relations.ex",
      operations: %{action => profile}
    }
  end

  def rows(rows, name, source, type, id \\ & &1.id) do
    if Ritmica.RelationRead.enabled?(:v) do
      :ok =
        Ritmica.RelationRead.projected_rows(
          Ritmica.Visits.RelationDirectory,
          {:visits, name},
          source,
          type,
          rows,
          id
        )
    end

    rows
  end

  # All five links are columns of the same scoped join. Validate them in
  # order once, without reloading customer or staff cards.
  def journal_cards(cards, account) do
    if Ritmica.RelationRead.enabled?(:v) do
      items =
        Enum.with_index(cards, fn card, position ->
          booking = card.booking

          %{
            target: {:booking, booking.id},
            fields: %{
              position: position,
              customer_id: card.customer.id,
              performer_id: card.performer.id,
              service_id: booking.service_id,
              space_id: booking.space && booking.space.id,
              session_id: booking.session_id
            }
          }
        end)

      query = %{key: {:visits, :journal_bookings}, scope: :company}

      :ok =
        Ritmica.RelationRead.pages(
          Ritmica.Visits.RelationDirectory,
          query,
          {:account, account},
          items
        )
    end

    cards
  end

  def dependencies(name, sources, type, targets) do
    if Ritmica.RelationRead.enabled?(:v) do
      groups =
        Map.new(sources, fn source ->
          {source, Enum.map(targets.(elem(source, 1)), &{type, &1})}
        end)

      :ok = Ritmica.RelationRead.groups(Ritmica.Visits.RelationDirectory, {:visits, name}, groups)
    end

    :ok
  end

  @impl true
  def read(%{projection: ref}, request), do: Ritmica.RelationRead.take(ref, request)
  def read(_, _), do: {:error, :forbidden}

  @impl true
  def load_set(%{projection: ref}, request), do: Ritmica.RelationRead.take(ref, request)
  def load_set(_, _), do: {:error, :forbidden}
end

defmodule Ritmica.Visits.RelationDirectory do
  @moduledoc false
  use Relix.Relations.Registry,
    providers: [visits: Ritmica.Visits.Relations],
    cursor: Ritmica.RelationCursor
end
