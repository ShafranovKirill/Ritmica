defmodule Ritmica.OrganizationMigrator do
  @moduledoc "Advances studio histories after platform migrations have committed."

  alias Ritmica.{OrganizationStorage, Repo}

  alias Ritmica.OrganizationVersions
  @directory Path.expand("../../priv/repo/migrations", __DIR__)
  @files OrganizationVersions.files(@directory)
  for file <- @files, do: @external_resource(file)
  @versions OrganizationVersions.history!(@files)

  def __mix_recompile__?, do: OrganizationVersions.files(@directory) != @files
  @batch_size 10
  @error_limit 2

  def target, do: List.last(@versions)
  def supported?(version), do: version in @versions

  @doc "Runs serially in bounded batches. Re-running reconciles every registered history."
  def run(opts \\ []) do
    batch_size = Keyword.get(opts, :batch_size, @batch_size)
    if batch_size not in 1..100, do: raise(ArgumentError, "batch size must be in 1..100")

    Repo.checkout(fn ->
      case Repo.query!("SELECT pg_try_advisory_lock(17383, 1)").rows do
        [[true]] ->
          try do
            with {:ok, summary} <- update_batches(0, batch_size, %{updated: 0, errors: %{}}),
                 :ok <- verify_routes() do
              {:ok, summary}
            end
          after
            Repo.query!("SELECT pg_advisory_unlock(17383, 1)")
          end

        [[false]] ->
          {:error, :release_already_running}
      end
    end)
  end

  @doc "Reads the last checked versions and errors using the migration role."
  def status do
    Repo.query!("""
    SELECT r.organization_id, r.source, r.schema_version,
           greatest(r.migration_checked_at, e.checked_at), e.reason
    FROM platform.organization_routes r
    LEFT JOIN platform.organization_migration_failures e USING (organization_id)
    ORDER BY r.organization_id
    """).rows
  end

  @doc false
  def lock_timeout do
    Repo.query!("SET LOCAL lock_timeout = '2s'")
    Repo.query!("SET LOCAL statement_timeout = '30s'")
    :ok
  end

  @doc false
  def history(organization_id) do
    prefix = OrganizationStorage.studio_prefix(organization_id)

    Repo.query!("SELECT version FROM #{prefix}.schema_migrations ORDER BY version").rows
    |> List.flatten()
  end

  @doc false
  def advance_history(organization_id) do
    case advance_one(organization_id) do
      {:ok, :advanced} -> advance_history(organization_id)
      result -> result
    end
  end

  defp advance_one(id) do
    versions = history(id)

    cond do
      versions == @versions ->
        {:ok, target()}

      versions != [] and versions == Enum.take(@versions, length(versions)) ->
        next = Enum.at(@versions, length(versions))
        Repo.query!("SELECT platform.apply_studio_v#{next}($1)", [id])
        {:ok, :advanced}

      true ->
        {:error, :unsupported_migration_history}
    end
  end

  defp update_batches(after_id, batch_size, summary) do
    ids =
      Repo.query!(
        """
        SELECT organization_id FROM platform.organization_routes
        WHERE organization_id > $1 AND schema_version IS NOT NULL
        ORDER BY organization_id LIMIT $2
        """,
        [after_id, batch_size]
      ).rows
      |> List.flatten()

    case ids do
      [] ->
        if map_size(summary.errors) == 0,
          do: {:ok, summary},
          else: {:error, {:studio_migrations_failed, summary}}

      ids ->
        Enum.reduce_while(ids, {:ok, summary}, fn id, {:ok, acc} ->
          case update_one(id) do
            :ok ->
              {:cont, {:ok, %{acc | updated: acc.updated + 1}}}

            {:error, reason} ->
              acc = put_in(acc.errors[id], reason)

              if Enum.count(acc.errors, fn {_, code} -> code == reason end) >= @error_limit,
                do: {:halt, {:error, {:repeated_studio_migration_error, acc}}},
                else: {:cont, {:ok, acc}}
          end
        end)
        |> case do
          {:ok, acc} -> update_batches(List.last(ids), batch_size, acc)
          error -> error
        end
    end
  end

  defp update_one(id) do
    result =
      migrate(id)
      |> case do
        {:ok, _} -> synchronize(id)
        error -> error
      end

    case result do
      {:ok, :current} ->
        :ok

      {:error, reason} ->
        code = to_string(reason)

        Repo.query!(
          """
          INSERT INTO platform.organization_migration_failures (organization_id, reason)
          SELECT organization_id, $2 FROM platform.organization_routes WHERE organization_id = $1
          ON CONFLICT (organization_id) DO UPDATE
          SET reason = excluded.reason, checked_at = excluded.checked_at
          """,
          [id, code],
          timeout: 2_500
        )

        {:error, code}
    end
  end

  defp migrate(id) do
    Repo.transact(fn ->
      lock_timeout()

      with {:ok, _} <- OrganizationStorage.lock_route(id, :transition),
           do: advance_one(id)
    end)
    |> case do
      {:ok, :advanced} -> migrate(id)
      result -> result
    end
  rescue
    error in Postgrex.Error -> {:error, error.postgres.code}
  end

  defp synchronize(id) do
    Repo.transact(fn ->
      lock_timeout()

      with {:ok, _} <- OrganizationStorage.lock_route(id, :transition),
           @versions <- history(id) do
        Repo.query!(
          """
          UPDATE platform.organization_routes
          SET schema_version = $2, migration_checked_at = clock_timestamp()
          WHERE organization_id = $1
          """,
          [id, target()]
        )

        Repo.query!(
          "DELETE FROM platform.organization_migration_failures WHERE organization_id = $1",
          [id]
        )

        {:ok, :current}
      else
        {:error, _} = error -> error
        _ -> {:error, :unsupported_migration_history}
      end
    end)
  rescue
    error in Postgrex.Error -> {:error, error.postgres.code}
  end

  defp verify_routes do
    # Organizations registered after the platform migration are born at the target.
    # This includes registrations that commit after the last batch was selected.
    case Repo.query!(
           """
           SELECT organization_id FROM platform.organization_routes
           WHERE schema_version IS NOT NULL AND schema_version <> $1
           ORDER BY organization_id
           """,
           [target()]
         ).rows do
      [] -> :ok
      rows -> {:error, {:unexpected_studio_versions, List.flatten(rows)}}
    end
  end
end
