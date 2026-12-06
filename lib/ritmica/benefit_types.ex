defmodule Ritmica.BenefitTypes do
  @moduledoc "Reusable, organization-scoped terms for passes and gift certificates."
  import Ecto.Query
  import Ecto.Changeset

  alias Ritmica.{Access, Certificates, Customers, Passes, Payments, Repo}
  alias Ritmica.Scheduling.Command

  defmodule Type do
    @moduledoc false
    use Ecto.Schema

    schema "benefit_types" do
      field(:organization_id, :id)
      field(:kind, Ecto.Enum, values: [:pass, :certificate])
      field(:name, :string)
      field(:price_minor, :integer)
      field(:nominal_minor, :integer)
      field(:currency, :string)
      field(:terms, :map)
      timestamps(type: :utc_datetime_usec)
    end
  end

  def list(actor, org) do
    run(actor, org, :finance, fn _ ->
      {:ok,
       Repo.all(
         from(t in Type, where: t.organization_id == ^org, order_by: [asc: t.name, asc: t.id])
       )}
    end)
  end

  def create(actor, org, key, attrs, terms) do
    run(actor, org, :manage, fn _ ->
      changeset =
        %Type{organization_id: org}
        |> cast(attrs, [:kind, :name, :price_minor, :nominal_minor, :currency])
        |> update_change(:name, &String.trim/1)
        |> validate_required([:kind, :name, :currency])
        |> validate_length(:name, max: 120)
        |> validate_format(:currency, ~r/\A[A-Z]{3}\z/)
        |> validate_number(:price_minor, greater_than: 0, less_than: 1_000_000_000_000)
        |> validate_number(:nominal_minor, greater_than: 0, less_than: 1_000_000_000_000)

      with {:ok, type} <- apply_action(changeset, :insert),
           {:ok, terms} <- validate_terms(actor, org, type, terms) do
        Command.run(
          org,
          "benefit_type.create",
          key,
          {actor, attrs, terms},
          fn ->
            with {:ok, item} <- Repo.insert(put_change(changeset, :terms, terms)),
                 do: {:ok, [item.id]}
          end,
          &{:ok, &1}
        )
      end
    end)
  end

  def issue(actor, org, branch_id, key, type_id, customer_id, sale_store, renewed_from \\ nil) do
    run(actor, org, :finance, fn member ->
      with {:ok, _} <- Access.branch(member, branch_id),
           {:ok, %{branch_id: ^branch_id}} <- Customers.scoped_customer(member, customer_id),
           {:ok, type} <- Access.found(Repo.get_by(Type, id: type_id, organization_id: org)) do
        deliver(type, actor, org, key, customer_id, sale_store, renewed_from)
      else
        {:ok, _} -> {:error, :not_found}
        error -> error
      end
    end)
  end

  defp deliver(%Type{kind: :pass} = type, actor, org, key, customer, nil, nil) do
    Passes.issue(actor, org, key, customer, pass_terms(type.terms))
  end

  defp deliver(
         %Type{kind: :pass, currency: "RUB", price_minor: price} = type,
         actor,
         org,
         key,
         customer,
         store,
         renewed_from
       )
       when is_integer(price) and is_integer(store) do
    terms = Map.put(pass_terms(type.terms), :renewed_from_id, renewed_from)
    Payments.start_pass_sale(actor, org, key, customer, store, price, terms)
  end

  defp deliver(%Type{kind: :certificate} = type, actor, org, key, customer, nil, nil) do
    fields =
      ~w(partial combine minimum_minor maximum_minor service_ids branch_ids restore_studio restore_timely restore_late restore_no_show)a

    terms = Map.new(fields, &{&1, type.terms[Atom.to_string(&1)]})
    terms = Map.put(terms, :expires_on, as_date(type.terms["expires_on"]))
    Certificates.issue(actor, org, key, customer, type.nominal_minor, type.currency, terms)
  end

  defp deliver(_, _, _, _, _, _, _), do: {:error, :sale_unavailable}

  defp validate_terms(_, org, %Type{kind: :pass}, terms), do: Passes.terms(org, terms)

  defp validate_terms(actor, org, %Type{kind: :certificate, nominal_minor: amount}, terms)
       when is_integer(amount), do: Certificates.preview_policy(actor, org, terms)

  defp validate_terms(_, _, _, _), do: {:error, :invalid_input}

  defp pass_terms(terms) do
    expiry =
      case DateTime.from_iso8601(terms["expires_at"] || "") do
        {:ok, date, _} -> date
        _ -> nil
      end

    %{
      visits: terms["visits"],
      service_id: terms["service_id"],
      expires_at: expiry,
      late_restore: terms["late_restore"],
      no_show_restore: terms["no_show_restore"]
    }
  end

  defp as_date(value) do
    case Date.from_iso8601(value || "") do
      {:ok, date} -> date
      _ -> nil
    end
  end

  defp run(actor, org, action, fun) do
    Access.run_in_block(
      actor,
      org,
      action,
      :passes_and_gift_cards,
      fn member ->
        if member.role in [:owner, :admin], do: fun.(member), else: {:error, :forbidden}
      end,
      "FOR NO KEY UPDATE"
    )
  end
end
