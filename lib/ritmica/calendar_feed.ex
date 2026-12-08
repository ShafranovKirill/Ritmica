defmodule Ritmica.CalendarFeed do
  @moduledoc "Revocable iCalendar subscriptions with live staff scope and stable event UIDs."
  import Ecto.Query

  alias Ritmica.{Access, Audit, Publication, Repo}
  alias Ritmica.Catalog.Service
  alias Ritmica.Channels.Tokens
  alias Ritmica.Scheduling.{Booking, Journal, Scope, Session}

  defmodule Link do
    use Ecto.Schema

    schema "calendar_links" do
      field(:organization_id, :id)
      field(:account_id, :id)
      field(:token_hash, :binary, redact: true)
    end
  end

  def issue(actor, org) do
    Access.run(actor, org, :calendar, fn _ ->
      token = Tokens.generate()
      hash = Tokens.hash(token)

      with {:ok, link} <-
             Repo.insert(%Link{organization_id: org, account_id: actor, token_hash: hash},
               on_conflict: [set: [token_hash: hash]],
               conflict_target: [:organization_id, :account_id],
               returning: true
             ),
           {:ok, _} <- Audit.record(actor, org, "calendar_link.issued", link.id) do
        {:ok, Publication.base_url() <> "/calendar/" <> token <> ".ics"}
      end
    end)
  end

  def active?(actor, org) do
    Access.run(actor, org, :calendar, fn _ ->
      {:ok,
       Repo.exists?(from(l in Link, where: l.organization_id == ^org and l.account_id == ^actor))}
    end)
  end

  def revoke(actor, org) do
    Access.run(actor, org, :calendar, fn _ ->
      query =
        from(l in Link, where: l.organization_id == ^org and l.account_id == ^actor, select: l.id)

      case Repo.delete_all(query) do
        {1, [id]} -> Audit.record(actor, org, "calendar_link.revoked", id)
        {0, []} -> {:ok, nil}
      end
    end)
  end

  def render(token) do
    Repo.transact(fn ->
      with true <- Tokens.valid?(token),
           {:ok, link} <- Access.found(Repo.get_by(Link, token_hash: Tokens.hash(token))),
           {:ok, member} <- Access.authorize(link.account_id, link.organization_id, :calendar),
           true <-
             Repo.exists?(
               from(l in Link, where: l.id == ^link.id and l.token_hash == ^link.token_hash)
             ) do
        individual = appointments(member)
        sessions = classes(member)
        {:ok, serialize(individual ++ sessions)}
      else
        _ -> {:error, :not_found}
      end
    end)
  end

  defp appointments(member) do
    eligible =
      from(b in Journal.scoped_bookings(member),
        where: is_nil(b.session_id) and b.status != :cancelled and not b.payment_hold,
        select: %{id: b.id, original_id: b.rescheduled_from_id, root: b.id, sequence: 0}
      )

    ancestors =
      from(a in "appointment_roots",
        join: b in Booking,
        on: b.id == a.original_id and b.organization_id == ^member.organization_id,
        select: %{
          id: a.id,
          original_id: b.rescheduled_from_id,
          root: b.id,
          sequence: a.sequence + 1
        }
      )

    lineage = union_all(eligible, ^ancestors)

    Repo.all(
      Booking
      |> recursive_ctes(true)
      |> with_cte("appointment_roots", as: ^lineage)
      |> join(:inner, [b], a in "appointment_roots", on: a.id == b.id and is_nil(a.original_id))
      |> select(
        [b, a],
        {type(a.root, :integer), type(a.sequence, :integer), b.starts_at, b.ends_at, b.updated_at,
         fragment("?->>'service_name'", b.terms)}
      )
    )
    |> Enum.map(fn {root, sequence, starts, ends, updated, title} ->
      {"booking-#{root}", sequence, starts, ends, updated, title}
    end)
  end

  defp classes(member) do
    branches = from(b in Access.branches(member), select: b.id)
    performers = from(p in Scope.performers(member), select: p.id)

    Repo.all(
      from(s in Session,
        join: service in Service,
        on: service.id == s.service_id and service.organization_id == s.organization_id,
        where:
          s.organization_id == ^member.organization_id and is_nil(s.cancelled_at) and
            s.branch_id in subquery(branches) and s.performer_id in subquery(performers),
        select: {s.id, s.starts_at, s.ends_at, s.updated_at, service.name}
      )
    )
    |> Enum.map(fn {id, starts, ends, updated, title} ->
      {"session-#{id}", 0, starts, ends, updated, title}
    end)
  end

  defp serialize(events) do
    header = [
      "BEGIN:VCALENDAR",
      "VERSION:2.0",
      "PRODID:-//Ritmica//Staff calendar//EN",
      "CALSCALE:GREGORIAN"
    ]

    events =
      events |> Enum.sort_by(fn {id, _, starts, _, _, _} -> {DateTime.to_unix(starts), id} end)

    Enum.map_join(
      header ++ Enum.flat_map(events, &ical_event/1) ++ ["END:VCALENDAR"],
      "",
      &fold/1
    )
  end

  defp ical_event({uid, sequence, starts, ends, updated, title}) do
    [
      "BEGIN:VEVENT",
      "UID:" <> uid <> "@ritmica",
      "SEQUENCE:" <> Integer.to_string(sequence),
      stamp("DTSTAMP", updated),
      stamp("DTSTART", starts),
      stamp("DTEND", ends),
      "SUMMARY:" <> escape(title || "Визит"),
      "END:VEVENT"
    ]
  end

  defp stamp(name, date), do: name <> ":" <> Calendar.strftime(date, "%Y%m%dT%H%M%SZ")

  defp escape(value) do
    value
    |> String.replace("\\", "\\\\")
    |> String.replace(~r/\r\n|\r|\n/, "\\n")
    |> String.replace(",", "\\,")
    |> String.replace(";", "\\;")
  end

  defp fold(line) do
    {chunks, _} =
      line
      |> String.codepoints()
      |> Enum.reduce({[], 0}, fn char, {acc, size} ->
        length = byte_size(char)

        if size + length > 75,
          do: {[char, "\r\n " | acc], length + 1},
          else: {[char | acc], size + length}
      end)

    [Enum.reverse(chunks), "\r\n"]
  end
end
