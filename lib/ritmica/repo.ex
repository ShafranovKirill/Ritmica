defmodule Ritmica.Repo do
  use Ecto.Repo, otp_app: :ritmica, adapter: Ecto.Adapters.Postgres

  @ownership_file Path.expand("../../priv/organization_storage/tables.tsv", __DIR__)
  @external_resource @ownership_file
  @shared_tables @ownership_file
                 |> File.read!()
                 |> String.split("\n", trim: true)
                 |> Enum.flat_map(fn line ->
                   case String.split(line, "\t") do
                     [table, ownership, _] when ownership in ["platform", "infrastructure"] ->
                       [table]

                     _ ->
                       []
                   end
                 end)

  @doc "Uses explicit Ecto prefixes during a transaction whose organization route is locked."
  def with_organization(context, callback) when is_function(callback, 0) do
    prefix = Ritmica.OrganizationStorage.Context.prefix(context)
    previous = Process.get({__MODULE__, :organization_context})

    if not in_transaction?() or previous not in [nil, {context.organization_id, prefix}] do
      raise ArgumentError, "organization prefix requires its own transaction scope"
    end

    Process.put({__MODULE__, :organization_context}, {context.organization_id, prefix})

    try do
      callback.()
    after
      if previous,
        do: Process.put({__MODULE__, :organization_context}, previous),
        else: Process.delete({__MODULE__, :organization_context})
    end
  end

  @doc false
  def organization_prefix do
    case Process.get({__MODULE__, :organization_context}) do
      {_, prefix} -> prefix
      nil -> nil
    end
  end

  @doc false
  def studio_id do
    case Process.get({__MODULE__, :organization_context}) do
      {id, "org_" <> _} -> id
      _ -> nil
    end
  end

  @doc false
  def organization_id do
    case Process.get({__MODULE__, :organization_context}) do
      {id, _} -> id
      nil -> nil
    end
  end

  @doc "Restricts Ecto writes for the duration of a journal read in this process."
  def journal_read(fun) do
    key = {__MODULE__, :journal_read}
    previous = Process.put(key, true)

    try do
      fun.()
    after
      if previous, do: Process.put(key, previous), else: Process.delete(key)
    end
  end

  defp check_write! do
    if Process.get({__MODULE__, :journal_read}),
      do: raise(ArgumentError, "write during journal read")
  end

  @impl true
  def prepare_query(operation, query, opts) do
    if operation in [:delete_all, :update_all], do: check_write!()

    case organization_prefix() do
      prefix when is_binary(prefix) and prefix != "public" ->
        {query, Keyword.put_new(opts, :prefix, query.prefix || prefix)}

      _ ->
        {query, opts}
    end
  end

  for function <- [
        :insert,
        :insert!,
        :insert_or_update,
        :insert_or_update!,
        :update,
        :update!,
        :delete,
        :delete!
      ] do
    defoverridable [{function, 2}]

    @impl true
    def unquote(function)(value, opts), do: super(value, write_opts(value, opts))
  end

  defoverridable insert_all: 3

  @impl true
  def insert_all(source, entries, opts) do
    super(source, entries, write_opts(source, opts))
  end

  defp write_opts(value, opts) do
    check_write!()

    case organization_prefix() do
      prefix when is_binary(prefix) and prefix != "public" ->
        Keyword.put_new_lazy(opts, :prefix, fn -> write_prefix(value, prefix) end)

      _ ->
        opts
    end
  end

  defp write_prefix(%Ecto.Changeset{data: data}, prefix), do: write_prefix(data, prefix)

  defp write_prefix(%{__meta__: %{source: table, prefix: prefix, state: state}}, studio) do
    case {table in @shared_tables, prefix, state} do
      {_, "platform", _} -> "platform"
      {true, _, _} -> "public"
      {false, nil, :built} -> studio
      {false, ^studio, _} -> studio
      _ -> raise ArgumentError, "record belongs to another organization prefix"
    end
  end

  defp write_prefix({table, schema}, studio),
    do: schema.__schema__(:prefix) || write_prefix(table, studio)

  defp write_prefix(schema, studio) when is_atom(schema),
    do: write_prefix({schema.__schema__(:source), schema}, studio)

  defp write_prefix(table, _) when table in @shared_tables, do: "public"
  defp write_prefix(table, studio) when is_binary(table), do: studio

  defdelegate revision(record), to: Ritmica.Revision, as: :of
  defdelegate check_revision(record, expected), to: Ritmica.Revision, as: :check
end
