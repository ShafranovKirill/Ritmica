defmodule RitmicaWeb.FinanceLive.BenefitForm do
  @moduledoc false
  import RitmicaWeb.AdminFields, only: [id: 1, amount_minor: 1]
  import Phoenix.Component
  import RitmicaWeb.FinanceLive.TransactionForm, only: [integer: 1]

  alias Ritmica.Organizations.BranchTime, as: Calendar

  def edited_type(data, params, owner) do
    if data.selected && data.selected.id == id(params["edit"]) &&
         editable_type?(data.selected, data.org, owner),
       do: data.selected
  end

  def branch_control?(row, org) do
    is_list(row.disabled_branch_ids) && Ritmica.Permissions.available?(org, :edit_branch)
  end

  def editable_type?(row, org, owner) do
    if row.owner_branch_id,
      do: row.owner_branch_id == owner && Ritmica.Permissions.available?(org, :edit_branch),
      else:
        is_list(row.disabled_branch_ids) && Ritmica.Permissions.available?(org, :shared_benefits)
  end

  def prepare_type_editor(
        %{
          assigns: %{
            data: %{section: :types, branches: [first | _]} = data,
            params: %{"edit" => _} = params
          }
        } = socket,
        not_found
      ) do
    branch = if data[:catalog], do: nil, else: data.branch.id

    case edited_type(data, params, branch) do
      nil when not is_nil(data.selected) ->
        if branch_control?(data.selected, data.org),
          do: socket,
          else: assign(socket, error: not_found)

      nil ->
        assign(socket, error: not_found)

      item ->
        t = item.terms

        expiry =
          if t["expires_at"] do
            {:ok, dt, _} = DateTime.from_iso8601(t["expires_at"])
            Calendar.local_date(DateTime.add(dt, -1), if(branch, do: data.branch, else: first))
          else
            t["expires_on"]
          end

        values = %{
          "revision" => Ritmica.Revision.of(item),
          "branch_enabled" => to_string(item.branch_visible),
          "name" => item.name,
          "currency" => item.currency,
          "nominal" => decimal_minor(item.nominal_minor),
          "price" => decimal_minor(item.price_minor),
          "visits" => t["visits"],
          "service" => service_choice(t, data.services),
          "expiry" => expiry,
          "shared" => to_string(is_nil(item.owner_branch_id)),
          "partial" => if(t["partial"], do: "on"),
          "combine" => if(t["combine"], do: "on"),
          "late_restore" => if(t["late_restore"] || t["restore_late"], do: "on"),
          "no_show_restore" => if(t["no_show_restore"] || t["restore_no_show"], do: "on")
        }

        assign(socket, draft: values)
    end
  end

  def prepare_type_editor(socket, _), do: socket

  # Older certificates may cover several services or carry extra redemption limits.
  def service_choice(terms, services) do
    case terms["service_ids"] || List.wrap(terms["service_id"]) do
      [] -> ""
      [only] -> if Enum.any?(services, &(&1.id == only)), do: to_string(only), else: "keep"
      _ -> "keep"
    end
  end

  def preserve_conditions(nil, terms, _), do: terms

  def preserve_conditions(%{kind: :pass, terms: original}, terms, choice) do
    if choice == "keep", do: %{terms | service_id: original["service_id"]}, else: terms
  end

  def preserve_conditions(%{kind: :certificate, terms: original}, terms, choice) do
    terms = if choice == "keep", do: %{terms | service_ids: original["service_ids"]}, else: terms

    Enum.reduce([:minimum_minor, :maximum_minor, :restore_studio, :restore_timely], terms, fn key,
                                                                                              acc ->
      case Map.fetch(original, Atom.to_string(key)) do
        {:ok, value} -> Map.put(acc, key, value)
        :error -> acc
      end
    end)
  end

  def decimal_minor(nil), do: nil
  def decimal_minor(value), do: Decimal.to_string(Decimal.div(value, 100), :normal)

  def type_values(v, branch) do
    with {:ok, date} <- parse_form_date(v["expiry"]),
         {:ok, price} <- optional_minor(v["price"]),
         {:ok, nominal} <- optional_minor(v["nominal"]) do
      attrs = %{
        kind: v["kind"],
        name: v["name"],
        currency: v["currency"],
        price_minor: price,
        nominal_minor: nominal
      }

      terms =
        case v["kind"] do
          "pass" ->
            %{
              visits: integer(v["visits"]),
              service_id: id(v["service"]),
              expires_at: if(date, do: elem(Calendar.bounds(date, branch), 1)),
              late_restore: v["late_restore"] in ["true", "on"],
              no_show_restore: v["no_show_restore"] in ["true", "on"]
            }

          "certificate" ->
            %{
              expires_on: date,
              partial: v["partial"] in ["true", "on"],
              combine: v["combine"] in ["true", "on"],
              service_ids: Enum.reject([id(v["service"])], &is_nil/1),
              restore_late: v["late_restore"] in ["true", "on"],
              restore_no_show: v["no_show_restore"] in ["true", "on"]
            }

          _ ->
            %{}
        end

      {:ok, attrs, terms}
    end
  end

  def parse_form_date(value) when value in [nil, ""], do: {:ok, nil}

  def parse_form_date(value) when is_binary(value) and byte_size(value) == 10 do
    case Date.from_iso8601(value) do
      {:ok, %{year: year} = date} when year in 1900..9998 -> {:ok, date}
      _ -> {:error, :invalid_date}
    end
  end

  def parse_form_date(_), do: {:error, :invalid_date}

  defp optional_minor(value) when value in [nil, ""], do: {:ok, nil}

  defp optional_minor(value),
    do:
      if(is_integer(amount_minor(value)),
        do: {:ok, amount_minor(value)},
        else: {:error, :invalid_input}
      )
end
