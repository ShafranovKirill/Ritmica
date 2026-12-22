defmodule RitmicaWeb.GrowthLive.DiscountForm do
  @moduledoc false
  import RitmicaWeb.AdminFields, only: [id: 1]
  alias Ritmica.CRM

  def save(actor, params, data, values) do
    # A rule is identified by client, service and name. Editing must keep that key.
    target =
      case {params, data.discount} do
        {%{"discount" => _}, {rule, _}} ->
          if values["revision"] == to_string(rule.revision),
            do: {rule.customer_id, rule.service_id, rule.name}

        {%{"new" => "1"}, nil} ->
          {id(values["customer"]), id(values["service"]), String.trim(values["name"] || "")}

        _ ->
          nil
      end

    with {customer, service, name} when is_integer(customer) and is_integer(service) <- target,
         :ok <- check_branch(actor, data, customer),
         {percent, ""} when percent in 0..100 <- Integer.parse(values["percent"] || ""),
         {priority, ""} when priority in -1000..1000 <- Integer.parse(values["priority"] || "") do
      CRM.set_discount(
        actor,
        data.org.id,
        customer,
        service,
        name,
        percent,
        priority,
        values["combinable"] == "true"
      )
    else
      {:error, _} = error -> error
      nil -> :stale
      {_, nil, _} -> :missing_service
      _ -> {:error, :invalid_input}
    end
  end

  defp check_branch(_, %{discount: {_, _}}, _), do: :ok
  defp check_branch(_, %{branch: nil}, _), do: :ok

  defp check_branch(actor, data, id) do
    case Ritmica.Customers.get(actor, data.org.id, id) do
      {:ok, customer} when customer.branch_id == data.branch.id -> :ok
      _ -> {:error, :forbidden}
    end
  end
end
