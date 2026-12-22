defmodule Ritmica.StaffPersonnel do
  @moduledoc "Private employment details belonging to a single organization's staff card."
  use Ecto.Schema
  import Ecto.{Query, Changeset}
  alias Ritmica.{Access, Repo, StaffDirectoryProfile}
  alias Ritmica.Catalog.StaffSources.Membership

  @fields ~w(first_name last_name middle_name hired_on permit_expires_on phone citizenship gender passport tax_id insurance_number)a

  schema "staff_personnel" do
    field(:organization_id, :id)
    field(:performer_id, :id)
    field(:membership_id, :id)
    field(:first_name, :string, redact: true)
    field(:last_name, :string, redact: true)
    field(:middle_name, :string, redact: true)
    field(:hired_on, :date, redact: true)
    field(:permit_expires_on, :date, redact: true)
    field(:phone, :string, redact: true)
    field(:citizenship, :string, redact: true)
    field(:gender, Ecto.Enum, values: [:unknown, :male, :female], default: :unknown, redact: true)
    field(:passport, Ritmica.StaffDocument, redact: true)
    field(:tax_id, Ritmica.StaffDocument, redact: true)
    field(:insurance_number, Ritmica.StaffDocument, redact: true)
    timestamps(type: :utc_datetime_usec)
  end

  def read(actor, org, scope, target),
    do: access(actor, org, scope, target, "FOR SHARE", fn record, _ -> {:ok, record} end)

  def save(actor, org, scope, target, params, revision) do
    access(actor, org, scope, target, "FOR NO KEY UPDATE", fn record, profile ->
      with true <- is_nil(profile.dismissed_at),
           :ok <- Repo.check_revision(if(record.id, do: record), revision) do
        record
        |> changeset(params)
        |> Repo.insert_or_update(log: false)
      else
        false -> {:error, :forbidden}
        error -> error
      end
    end)
  end

  @doc false
  def changeset(record, params) do
    record
    |> Ritmica.TextValidation.cast_text(params, @fields,
      first_name: 160,
      last_name: 160,
      middle_name: 160,
      citizenship: 160,
      passport: 2000,
      tax_id: 32,
      insurance_number: 32
    )
    |> validate_required([:gender])
    |> validate_length(:passport, max: 2000)
    |> Ritmica.Phone.normalize_change()
    |> validate_length(:tax_id, max: 32)
    |> validate_length(:insurance_number, max: 32)
    |> validate_length(:first_name, max: 160)
    |> validate_length(:last_name, max: 160)
    |> validate_length(:middle_name, max: 160)
    |> validate_length(:citizenship, max: 160)
    |> validate_document_storage()
  end

  defp validate_document_storage(changeset) do
    if Ritmica.SecretDigest.configured?() do
      changeset
    else
      Enum.reduce([:passport, :tax_id, :insurance_number], changeset, fn field, cs ->
        if get_change(cs, field),
          do: add_error(cs, field, "document storage unavailable"),
          else: cs
      end)
    end
  end

  defp access(actor, org, scope, target, lock, fun) do
    Access.run_locked(actor, org, :manage, lock, fn _owner ->
      with {:ok, profile} <- StaffDirectoryProfile.get(actor, org, scope, target) do
        fun.(record(org, target, profile.person), profile)
      end
    end)
  end

  defp record(org, {:member, member}, nil), do: lookup(org, :membership_id, member)

  defp record(org, _target, person) do
    performer_record = lookup(org, :performer_id, person.id)

    if performer_record.id || is_nil(person.account_id) do
      performer_record
    else
      # Keep personnel details entered before a workplace account gained a performer profile.
      member_record =
        Repo.one(
          from(d in __MODULE__,
            join: m in Membership,
            on: d.membership_id == m.id,
            where: d.organization_id == ^org and m.account_id == ^person.account_id
          ),
          log: false
        )

      member_record || performer_record
    end
  end

  defp lookup(org, key, id) do
    keys = [{:organization_id, org}, {key, id}]
    Repo.get_by(__MODULE__, keys, log: false) || struct!(__MODULE__, keys)
  end
end
