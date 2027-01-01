defmodule Ritmica.Customers.Pricing do
  @moduledoc "Apply a preserved booking snapshot or the best eligible customer discount."
  import Ecto.Query
  alias Ritmica.Repo
  alias Ritmica.Customers.Pricing.{Booking, Discount, Promotion}

  def price(org, customer_id, service_id, base, original_id, currency, branch) do
    price_with_rules(
      org,
      customer_id,
      service_id,
      base,
      original_id,
      currency,
      branch,
      Ritmica.Blocks.enabled?(org, :crm)
    )
  end

  defp price_with_rules(
         org,
         customer_id,
         service_id,
         base,
         original_id,
         currency,
         branch,
         enabled?
       ) do
    original = original_id && Repo.get_by(Booking, id: original_id, organization_id: org)
    snapshot = original && original.terms["discount"]

    if snapshot && branch in [nil, original.branch_id] && original.service_id == service_id &&
         original.currency == currency && snapshot["base_minor"] == base do
      {original.price_minor, snapshot}
    else
      rules =
        if enabled? do
          Repo.all(
            from(d in Discount,
              where:
                d.organization_id == ^org and
                  d.customer_id == ^customer_id and d.service_id == ^service_id and d.percent > 0,
              order_by: [desc: d.priority, asc: d.id]
            )
          )
        else
          []
        end

      if Ritmica.RelationRead.enabled?(:m) and is_integer(customer_id) and enabled? do
        :ok =
          Ritmica.RelationRead.references(
            Ritmica.Customers.RelationDirectory,
            {:customers, :price_rules},
            {:customer, customer_id},
            :discount,
            rules
          )
      end

      promotion = if enabled? && branch, do: best_promotion(org, branch)
      personal = discounted_price(rules, base)

      if promotion &&
           (rules == [] || base - div(base * promotion.percent, 100) < elem(personal, 0)) do
        {base - div(base * promotion.percent, 100),
         %{
           base_minor: base,
           rules: [
             %{
               id: promotion.id,
               name: promotion.name,
               percent: promotion.percent,
               kind: "promotion",
               revision: Repo.revision(promotion),
               priority: 0,
               combinable: false
             }
           ]
         }}
      else
        personal
      end
    end
  end

  defp discounted_price(rules, base) do
    case rules do
      [] ->
        {base, nil}

      [first | rest] ->
        selected =
          if first.combinable, do: [first | Enum.filter(rest, & &1.combinable)], else: [first]

        price =
          Enum.reduce(selected, base, fn rule, amount ->
            amount - div(amount * rule.percent, 100)
          end)

        keys = [:id, :revision, :name, :percent, :priority, :combinable]
        {price, %{base_minor: base, rules: Enum.map(selected, &Map.take(&1, keys))}}
    end
  end

  defp best_promotion(org, branch) do
    Repo.one(
      from(p in Ritmica.Catalog.ProductScope.available(Promotion, branch),
        where: p.organization_id == ^org and p.active,
        order_by: [desc: p.percent, asc: p.id],
        limit: 1
      )
    )
  end
end
