defmodule Ritmica.Undo.Receipt do
  @moduledoc "Expiring, single-use compensation receipts under a locked company route."
  use Ecto.Schema
  import Ecto.Query
  alias Ritmica.{OrganizationStorage, Audit, Repo}
  @lifetime_seconds 30

  schema "undo_receipts" do
    field(:token_digest, :binary, redact: true)
    field(:organization_id, :id)
    field(:actor_id, :id)
    field(:kind, :string)
    field(:subject_id, :id)
    field(:before, :map)
    field(:after, :map)
    field(:expires_at, :utc_datetime_usec)
    field(:used_at, :utc_datetime_usec)
    timestamps(type: :utc_datetime_usec, updated_at: false)
  end

  def organization(actor, token) do
    digest = :crypto.hash(:sha256, token)

    case Repo.one(
           from(r in __MODULE__,
             where: r.actor_id == ^actor and r.token_digest == ^digest,
             select: r.organization_id
           ),
           prefix: "public"
         ) do
      nil -> {:error, :undo_unavailable}
      org -> {:ok, org}
    end
  end

  def consume(actor, org, token, restore) do
    digest = :crypto.hash(:sha256, token)

    OrganizationStorage.for_organization(org, fn context ->
      prefix = OrganizationStorage.prefix(context)

      Audit.with_source(:account, actor, fn ->
        receipt =
          Repo.one(
            from(r in __MODULE__,
              where:
                r.organization_id == ^org and r.actor_id == ^actor and r.token_digest == ^digest,
              lock: "FOR UPDATE"
            ),
            prefix: prefix
          )

        with {:ok, receipt} <- valid_receipt(receipt, actor),
             {:ok, _} <- restore.(receipt, prefix),
             {:ok, _} <-
               Audit.record(actor, org, "#{receipt.kind}.undo", receipt.subject_id, nil, nil,
                 prefix: prefix
               ),
             {:ok, _} <- Repo.delete(receipt) do
          {:ok, :undone}
        end
      end)
    end)
  end

  @doc "Delete expired receipts and their snapshots under the locked organization route."
  def prune_expired(context) do
    from(r in __MODULE__, where: r.expires_at <= ^DateTime.utc_now())
    |> then(&OrganizationStorage.scope(context, &1))
    |> Repo.delete_all()
  end

  defp valid_receipt(nil, _), do: {:error, :undo_unavailable}

  defp valid_receipt(%{actor_id: actor, used_at: nil} = receipt, actor) do
    if DateTime.compare(receipt.expires_at, DateTime.utc_now()) == :gt,
      do: {:ok, receipt},
      else: {:error, :undo_expired}
  end

  defp valid_receipt(_, _), do: {:error, :undo_unavailable}

  def issue(actor, organization_id, kind, id, before, after_data, prefix) do
    token = Ritmica.Tokens.generate()

    case Repo.insert(
           %__MODULE__{
             token_digest: :crypto.hash(:sha256, token),
             actor_id: actor,
             organization_id: organization_id,
             kind: Atom.to_string(kind),
             subject_id: id,
             before: before,
             after: after_data,
             expires_at: DateTime.add(DateTime.utc_now(), @lifetime_seconds)
           },
           prefix: prefix
         ) do
      {:ok, _} -> {:ok, token}
      error -> error
    end
  end
end
