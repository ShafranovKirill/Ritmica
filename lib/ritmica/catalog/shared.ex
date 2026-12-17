defmodule Ritmica.Catalog.Shared do
  @moduledoc "Transactional scope changes. Legacy catalog rows stay isolated until reconciled."
  import Ecto.Query
  import Ecto.Changeset
  alias Ritmica.{Access, Repo}
  alias Ritmica.Catalog.{Category, Service, Offering}
  alias Ritmica.Organizations.Branch

  def prepare(actor, org, branch, changes, attrs) do
    old = changes.data

    shared =
      Map.get(attrs, "shared", Map.get(attrs, :shared, old.unified)) in [true, "true", "on"]

    cond do
      old.id && is_nil(old.owner_branch_id) && !old.unified ->
        {:error, :legacy_catalog}

      not shared and not old.unified ->
        {:ok, changes}

      true ->
        with {:ok, _} <- Access.authorize(actor, org, :network_catalog),
             :ok <- dependencies(old, branch, shared, changes),
             :ok <- confirm(old, org, branch, old.unified, shared, attrs) do
          {:ok,
           changes
           |> put_change(:owner_branch_id, if(!shared, do: branch))
           |> put_change(:unified, shared)
           |> put_change(:updated_at, DateTime.utc_now())}
        end
    end
  end

  def confirm(%{id: nil}, _, _, _, _, _), do: :ok
  def confirm(_, _, _, same, same, _), do: :ok

  def confirm(old, org, branch, _previous, shared, attrs) do
    others =
      Repo.all(
        from(b in Branch,
          where: b.organization_id == ^org and b.id != ^branch,
          order_by: b.id,
          select: b.id
        )
      )

    token =
      :crypto.hash(
        :sha256,
        :erlang.term_to_binary(
          {org, branch, old.__struct__, old.id, old.updated_at, shared, others}
        )
      )
      |> Base.url_encode64()

    case attrs["confirmation"] || attrs[:confirmation] do
      ^token ->
        :ok

      nil ->
        {:error,
         {:scope_review, %{token: token, rows: [], count: length(others), shared: shared}}}

      _ ->
        {:error, :stale_editor}
    end
  end

  defp dependencies(%Category{id: id}, branch, false, _) do
    if Repo.exists?(
         from(s in Service,
           where:
             s.category_id == ^id and (is_nil(s.owner_branch_id) or s.owner_branch_id != ^branch)
         )
       ), do: {:error, :dependent_services}, else: :ok
  end

  defp dependencies(%Service{id: id}, branch, false, _) do
    now = DateTime.utc_now()

    if Repo.exists?(from(o in Offering, where: o.service_id == ^id and o.branch_id != ^branch)) or
         Repo.exists?(
           from(session in Ritmica.Scheduling.Session,
             where:
               session.service_id == ^id and session.branch_id != ^branch and
                 is_nil(session.cancelled_at) and session.ends_at > ^now
           )
         ) or
         Repo.exists?(
           from(booking in Ritmica.Scheduling.Booking,
             where:
               booking.service_id == ^id and booking.branch_id != ^branch and
                 booking.ends_at > ^now
           )
         ) or
         Repo.exists?(
           from(t in Ritmica.BenefitTypes.Type,
             where:
               (is_nil(t.owner_branch_id) or t.owner_branch_id != ^branch) and
                 fragment(
                   "(?->>'service_id' = ? OR (?->'service_ids') @> jsonb_build_array(?::bigint))",
                   t.terms,
                   ^to_string(id),
                   t.terms,
                   ^id
                 )
           )
         ) or
         Repo.exists?(
           from(a in "branch_space_services",
             where: a.service_id == ^id and a.branch_id != ^branch
           )
         ), do: {:error, :dependent_assignments}, else: :ok
  end

  defp dependencies(%Service{} = old, _, true, changes) do
    category = get_field(changes, :category_id)

    cond do
      category &&
          !Repo.exists?(
            from(c in Category,
              where:
                c.id == ^category and c.organization_id == ^old.organization_id and
                  is_nil(c.owner_branch_id) and (c.unified or c.branch_ids == []),
              lock: "FOR SHARE"
            )
          ) ->
        {:error, :local_category}

      old.id && !old.unified &&
          Repo.exists?(
            from(link in "service_pass_types",
              join: t in Ritmica.BenefitTypes.Type,
              on: t.id == link.benefit_type_id,
              where: link.service_id == ^old.id and not is_nil(t.owner_branch_id)
            )
          ) ->
        {:error, :dependent_assignments}

      get_field(changes, :price_max_minor) != nil ->
        {:error, :shared_terms}

      old.id && !old.unified &&
          Repo.exists?(
            from(o in Offering,
              where:
                o.service_id == ^old.id and
                    (o.currency != "RUB" or o.price_minor != ^old.price_min_minor or
                       (not is_nil(o.duration_minutes) and
                          o.duration_minutes != ^old.duration_minutes))
            )
          ) ->
        {:error, :shared_terms}

      true ->
        :ok
    end
  end

  defp dependencies(_, _, _, _), do: :ok

  def inherit_branch(branch) do
    rows =
      from(s in Service,
        where: s.organization_id == ^branch.organization_id and s.unified,
        select: %{
          organization_id: s.organization_id,
          service_id: s.id,
          branch_id: type(^branch.id, :id),
          active: true,
          visible: true
        }
      )

    Repo.insert_all("service_branches", rows, on_conflict: :nothing)
    :ok
  end

  def sync(%Service{unified: true} = s, old, _) do
    unless old.unified do
      rows =
        from(b in Branch,
          where: b.organization_id == ^s.organization_id,
          select: %{
            organization_id: b.organization_id,
            service_id: type(^s.id, :id),
            branch_id: b.id,
            active: true,
            visible: true
          }
        )

      Repo.insert_all("service_branches", rows,
        conflict_target: [:organization_id, :service_id, :branch_id],
        on_conflict: [set: [active: true]]
      )
    end

    Repo.update_all(from(o in Offering, where: o.service_id == ^s.id),
      set: [
        price_minor: s.price_min_minor,
        currency: "RUB",
        duration_minutes: nil,
        inherits_price: true
      ]
    )

    :ok
  end

  def sync(%Service{id: id}, %{unified: true}, branch) do
    Repo.update_all(
      from(a in "service_branches", where: a.service_id == ^id and a.branch_id != ^branch),
      set: [active: false]
    )

    Repo.update_all(
      from(a in "service_branches", where: a.service_id == ^id and a.branch_id == ^branch),
      set: [visible: true]
    )

    :ok
  end

  def sync(%Category{id: id}, %{unified: true}, branch) do
    Repo.update_all(
      from(a in "branch_category_settings",
        where: a.category_id == ^id and a.branch_id == ^branch
      ),
      set: [visible: true]
    )

    :ok
  end

  def sync(_, _, _), do: :ok

  def terms(%Service{unified: false}, attrs), do: {:ok, attrs}

  def terms(service, attrs) do
    changes = Offering.changeset(%Offering{price_minor: service.price_min_minor}, attrs)

    if changes.valid? and get_field(changes, :currency) == "RUB" and
         get_field(changes, :price_minor) == service.price_min_minor and
         get_field(changes, :duration_minutes) in [nil, service.duration_minutes] do
      {:ok,
       Map.merge(
         Map.take(attrs, [:public, "public"]) |> Map.new(fn {_, v} -> {:public, v} end),
         %{
           price_minor: service.price_min_minor,
           currency: "RUB",
           inherits_price: true,
           duration_minutes: nil
         }
       )}
    else
      {:error, :shared_terms}
    end
  end
end
