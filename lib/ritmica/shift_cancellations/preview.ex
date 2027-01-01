defmodule Ritmica.ShiftCancellations.Preview do
  @moduledoc false
  import Ecto.Query

  alias Ritmica.{Access, Payments, Repo}

  alias Ritmica.Payments.ShiftCancellation
  alias Ritmica.Scheduling.{Booking, Calendar, Scope, Session}

  defdelegate session_closing?(id), to: Ritmica.ShiftCancellations.Closing

  def preview(actor, org, branch_id, performer_id, %Date{} = day) do
    Payments.managed(actor, org, :bulk, fn member ->
      with :ok <- bulk_permission(member),
           {:ok, branch} <- Access.branch(member, branch_id),
           true <- Scope.assigned?(branch, performer_id),
           plan = plan(branch, performer_id, day),
           :ok <- allowed(member, plan),
           {:ok, cancellation} <-
             Repo.insert(%ShiftCancellation{
               organization_id: org,
               branch_id: branch_id,
               performer_id: performer_id,
               actor_id: actor,
               day: day,
               digest: digest(plan),
               summary: summary(plan),
               status: :preview,
               expires_at: DateTime.add(DateTime.utc_now(), 10, :minute)
             }) do
        {:ok, projected(cancellation, member)}
      else
        false -> {:error, :not_found}
        error -> error
      end
    end)
  end

  def preview_session(actor, org, id, reason)
      when is_integer(id) and is_binary(reason) and byte_size(reason) in 1..1_000 do
    if String.valid?(reason) and not String.contains?(reason, <<0>>) and String.trim(reason) != "" do
      Payments.managed(actor, org, :bulk, fn member ->
        with :ok <- bulk_permission(member),
             {:ok, %Session{cancelled_at: nil} = session} <-
               Ritmica.Scheduling.SeriesCommands.note_target(member, :session, id),
             {:ok, branch} <- Access.branch(member, session.branch_id),
             false <- session_closing?(id),
             day = Calendar.local_date(session.starts_at, branch),
             plan = plan(branch, session.performer_id, day, id),
             :ok <- allowed(member, plan),
             {:ok, cancellation} <-
               Repo.insert(
                 %ShiftCancellation{
                   organization_id: org,
                   branch_id: branch.id,
                   performer_id: session.performer_id,
                   actor_id: actor,
                   day: day,
                   session_id: id,
                   reason: String.trim(reason),
                   digest: digest(plan),
                   summary: summary(plan),
                   status: :preview,
                   expires_at: DateTime.add(DateTime.utc_now(), 10, :minute)
                 },
                 log: false
               ) do
          {:ok, projected(cancellation, member)}
        else
          {:ok, %Session{}} -> {:error, :invalid_transition}
          true -> {:error, :invalid_transition}
          error -> error
        end
      end)
    else
      {:error, :invalid_reason}
    end
  end

  def preview_session(_, _, _, _), do: {:error, :invalid_reason}

  def projected(row, member) do
    if member.role == :owner or member.refund_payments do
      row
    else
      %{row | summary: Map.drop(row.summary, ["obligations", "amounts"])}
    end
  end

  def visible_obligations(member, obligations) do
    if member.role == :owner or member.refund_payments, do: obligations, else: %{}
  end

  def plan(branch, performer, day, only_session \\ nil) do
    {left, right} = Calendar.bounds(day, branch)

    session_rows =
      from(s in Session,
        where:
          s.branch_id == ^branch.id and
            s.performer_id == ^performer and s.starts_at < ^right and s.ends_at > ^left and
            is_nil(s.cancelled_at),
        order_by: s.id,
        select: {s.id, s.updated_at}
      )
      |> then(fn query ->
        if only_session, do: where(query, [s], s.id == ^only_session), else: query
      end)
      |> Repo.all()

    sessions = Enum.map(session_rows, &elem(&1, 0))

    bookings =
      from(b in Booking,
        where: b.branch_id == ^branch.id and b.status == :confirmed,
        order_by: b.id
      )
      |> then(fn query ->
        if only_session do
          where(query, [b], b.session_id in ^sessions)
        else
          where(
            query,
            [b],
            b.session_id in ^sessions or
              (b.performer_id == ^performer and b.starts_at < ^right and b.ends_at > ^left)
          )
        end
      end)
      |> Repo.all()

    Ritmica.Visits.Relations.dependencies(
      :shift_sessions,
      [{:performer, performer}],
      :session,
      fn _ -> sessions end
    )

    Ritmica.Visits.Relations.dependencies(
      :shift_visits,
      [{:performer, performer}],
      :booking,
      fn _ -> Enum.map(bookings, & &1.id) end
    )

    {allocations, linked} = Payments.shift_allocations(Enum.map(bookings, & &1.id))
    obligations = obligations(branch.organization_id, Enum.map(bookings, & &1.id))

    %{
      sessions: sessions,
      session_version: if(only_session, do: List.first(session_rows)),
      bookings: bookings,
      allocations: allocations,
      linked: linked,
      obligations: obligations
    }
  end

  def allowed(%Access{} = member, plan) do
    branches = plan.linked |> Enum.map(&elem(&1, 1)) |> Enum.uniq()

    if Enum.all?(branches, &match?({:ok, _}, Access.branch(member, &1))),
      do: :ok,
      else: {:error, :cross_branch_reservation}
  end

  def digest(plan) do
    bookings = Enum.map(plan.bookings, &{&1.id, &1.updated_at, &1.payment_hold})

    allocations =
      Enum.map(plan.allocations, fn {booking, share, attempt, amount} ->
        {booking, share.id, attempt.id, attempt.status, amount}
      end)

    snapshot = {plan.sessions, bookings, allocations, plan.linked, plan.obligations}
    snapshot = if plan.session_version, do: {snapshot, plan.session_version}, else: snapshot

    snapshot
    |> :erlang.term_to_binary([:deterministic])
    |> then(&:crypto.hash(:sha256, &1))
    |> Base.url_encode64(padding: false)
  end

  defp summary(plan) do
    totals =
      Enum.reduce(plan.allocations, %{}, fn {_, _, attempt, amount}, totals ->
        state = to_string(attempt.status)

        update_in(
          totals,
          [Elixir.Access.key(state, %{}), Elixir.Access.key(attempt.currency, 0)],
          &(&1 + amount)
        )
      end)

    %{
      "visit_count" => Enum.count(plan.bookings, &is_nil(&1.session_id)),
      "participant_count" => Enum.count(plan.bookings, &(not is_nil(&1.session_id))),
      "pending_payment_count" =>
        plan.allocations
        |> Enum.filter(fn {_, _, attempt, _} -> attempt.status in [:pending, :review] end)
        |> Enum.uniq_by(fn {_, _, attempt, _} -> attempt.id end)
        |> length(),
      "bookings" => Enum.map(plan.bookings, & &1.id),
      "sessions" => plan.sessions,
      "linked_holds" => Enum.map(plan.linked, &elem(&1, 0)),
      "amounts" => totals,
      "obligations" => plan.obligations
    }
  end

  defdelegate obligations(org, ids), to: Payments

  def bulk_permission(member) do
    if Access.bulk_cancellation?(member), do: :ok, else: {:error, :forbidden}
  end
end
