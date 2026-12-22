defmodule Ritmica.Catalog.ServiceRead do
  @moduledoc false
  import Ecto.Query
  alias Ritmica.Repo
  alias Ritmica.Catalog.Service

  def with_terms(query) do
    from(s in query,
      select_merge: %{
        payment_modes: fragment("to_jsonb(?) -> 'payment_modes'", s),
        active_pass_only:
          fragment("coalesce((to_jsonb(?) ->> 'active_pass_only')::boolean,false)", s)
      }
    )
  end

  def with_details(query) do
    from(s in with_terms(query),
      select_merge: %{
        preparation: fragment("to_jsonb(?) ->> 'preparation'", s),
        schedule_color: fragment("to_jsonb(?) ->> 'schedule_color'", s),
        booking_policy: fragment("to_jsonb(?) -> 'booking_policy'", s),
        gallery:
          fragment(
            "coalesce(nullif(to_jsonb(?) -> 'gallery','[]'::jsonb),CASE WHEN ? IS NOT NULL THEN jsonb_build_array(jsonb_build_object('id','legacy','data',?)) ELSE '[]'::jsonb END)",
            s,
            s.photo_data,
            s.photo_data
          )
      }
    )
  end

  def apply_policy(branch, id, lock? \\ false)

  def apply_policy(branch, id, lock?) when is_integer(id) do
    query =
      from(s in Service,
        where: s.organization_id == ^branch.organization_id and s.id == ^id,
        select: fragment("to_jsonb(?) -> 'booking_policy'", s)
      )

    policy = Repo.one(if lock?, do: lock(query, "FOR SHARE"), else: query)
    Map.merge(branch, Service.effective_policy(branch, %{booking_policy: policy}))
  end

  def apply_policy(branch, _, _), do: branch

  def attach_types(org, services) do
    ids =
      for s <- services,
          s.organization_id == org,
          s.active_pass_only || "pass" in (s.payment_modes || []),
          do: s.id

    types =
      case ids do
        [] ->
          %{}

        _ ->
          from(t in "service_pass_types",
            where: t.organization_id == ^org and t.service_id in ^ids,
            order_by: [t.service_id, t.benefit_type_id],
            select: {t.service_id, t.benefit_type_id}
          )
          |> Repo.all(
            prefix: Repo.organization_prefix() || Ecto.get_meta(hd(services), :prefix) || "public"
          )
          |> Enum.group_by(&elem(&1, 0), &elem(&1, 1))
      end

    Enum.map(services, fn %{organization_id: ^org} = s ->
      %{s | pass_type_ids: Map.get(types, s.id, [])}
    end)
  end
end
