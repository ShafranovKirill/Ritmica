defmodule Ritmica.CalendarFeed do
  @moduledoc "Revocable iCalendar subscriptions with live staff scope and stable event UIDs."
  import Ecto.Query

  alias Ritmica.{Access, Audit, OrganizationStorage, Publication, Repo}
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
    OrganizationStorage.for_account(actor, org, :calendar, fn context, _ ->
      prefix = OrganizationStorage.prefix(context)
      token = Tokens.generate()
      hash = Tokens.hash(token)

      with {:ok, link} <-
             Repo.insert(%Link{organization_id: org, account_id: actor, token_hash: hash},
               prefix: prefix,
               on_conflict: [set: [token_hash: hash]],
               conflict_target: [:organization_id, :account_id],
               returning: true
             ),
           :ok <- bind(link, prefix),
           {:ok, _} <-
             Audit.record(actor, org, "calendar_link.issued", link.id, nil, nil, prefix: prefix) do
        {:ok, Publication.base_url() <> "/calendar/" <> token <> ".ics"}
      end
    end)
  end

  def active?(actor, org) do
    OrganizationStorage.for_account(actor, org, :calendar, fn context, _ ->
      {:ok,
       Repo.exists?(from(l in Link, where: l.organization_id == ^org and l.account_id == ^actor),
         prefix: OrganizationStorage.prefix(context)
       )}
    end)
  end

  def revoke(actor, org) do
    OrganizationStorage.for_account(actor, org, :calendar, fn context, _ ->
      prefix = OrganizationStorage.prefix(context)

      query =
        from(l in Link, where: l.organization_id == ^org and l.account_id == ^actor, select: l.id)

      case Repo.delete_all(query, prefix: prefix) do
        {1, [id]} ->
          Repo.delete_all(
            from(r in routes(), where: r.organization_id == ^org and r.link_id == ^id)
          )

          Audit.record(actor, org, "calendar_link.revoked", id, nil, nil, prefix: prefix)

        {0, []} ->
          {:ok, nil}
      end
    end)
  end

  def render(token) do
    with true <- Tokens.valid?(token),
         hash = Tokens.hash(token),
         %{organization_id: org, link_id: id, qualify_uids: qualify?} <-
           Repo.one(
             from(r in routes(),
               where: r.token_hash == ^hash,
               select: map(r, [:organization_id, :link_id, :qualify_uids])
             )
           ) do
      render_link(org, id, hash, qualify?)
    else
      _ -> {:error, :not_found}
    end
  end

  defp render_link(org, id, hash, qualify?) do
    OrganizationStorage.for_organization(org, fn context ->
      prefix = OrganizationStorage.prefix(context)
      opts = [prefix: prefix]

      query =
        from(l in Link,
          where: l.organization_id == ^org and l.id == ^id and l.token_hash == ^hash
        )

      with %Link{} = link <- Repo.one(query, opts),
           {:ok, member} <- Access.authorize(link.account_id, org, :calendar, prefix),
           true <- Repo.exists?(lock(query, "FOR SHARE"), opts) do
        {:ok,
         serialize(appointments(member, opts) ++ classes(member, opts), uid_prefix(org, qualify?))}
      else
        _ -> {:error, :not_found}
      end
    end)
  end

  defp routes, do: from(r in "calendar_link_routes", prefix: "platform")

  defp bind(link, prefix) do
    {1, _} =
      Repo.insert_all(
        "calendar_link_routes",
        [
          %{
            organization_id: link.organization_id,
            link_id: link.id,
            token_hash: link.token_hash,
            qualify_uids: prefix != "public"
          }
        ],
        prefix: "platform",
        conflict_target: [:organization_id, :link_id],
        on_conflict: {:replace, [:token_hash, :qualify_uids]}
      )

    :ok
  end

  defp uid_prefix(org, true), do: "org-#{org}-"
  defp uid_prefix(_, false), do: ""

  defp appointments(member, opts) do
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
      ),
      opts
    )
    |> Enum.map(fn {root, sequence, starts, ends, updated, title} ->
      {"booking-#{root}", sequence, starts, ends, updated, title}
    end)
  end

  defp classes(member, opts) do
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
      ),
      opts
    )
    |> Enum.map(fn {id, starts, ends, updated, title} ->
      {"session-#{id}", 0, starts, ends, updated, title}
    end)
  end

  defp serialize(events, uid_prefix) do
    header = [
      "BEGIN:VCALENDAR",
      "VERSION:2.0",
      "PRODID:-//Ritmica//Staff calendar//EN",
      "CALSCALE:GREGORIAN"
    ]

    events =
      events |> Enum.sort_by(fn {id, _, starts, _, _, _} -> {DateTime.to_unix(starts), id} end)

    Enum.map_join(
      header ++ Enum.flat_map(events, &ical_event(&1, uid_prefix)) ++ ["END:VCALENDAR"],
      "",
      &fold/1
    )
  end

  defp ical_event({uid, sequence, starts, ends, updated, title}, uid_prefix) do
    [
      "BEGIN:VEVENT",
      "UID:" <> uid_prefix <> uid <> "@ritmica",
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
