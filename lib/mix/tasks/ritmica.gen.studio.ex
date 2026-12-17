defmodule Mix.Tasks.Ritmica.Gen.Studio do
  use Mix.Task
  alias Ritmica.OrganizationVersions

  @shortdoc "Generate a self-contained studio migration without connecting to PostgreSQL"
  @moduledoc """
  mix ritmica.gen.studio VERSION name [--studio-only]

  Replace NULL; with schema-qualified PL/pgSQL before release. The default
  applies the same patch to public and to each studio.
  """
  @impl true
  def run(args) do
    {opts, rest} = OptionParser.parse!(args, strict: [studio_only: :boolean])

    case rest do
      [version, name] ->
        file = generate!("priv/repo/migrations", String.to_integer(version), name, opts)
        Mix.shell().info("Created #{file}. Replace the NULL patch before release.")

      _ ->
        Mix.raise(@moduledoc)
    end
  end

  def generate!(directory, version, name, opts \\ []) do
    unless Regex.match?(~r/\A[a-z][a-z0-9_]*\z/, name), do: Mix.raise("invalid migration name")
    # Serialize the version check and exclusive create even for separate Mix processes.
    lock = Path.join(directory, ".studio-generator")
    File.mkdir!(lock)

    try do
      files = OrganizationVersions.files(directory)
      next = List.last(OrganizationVersions.history!(files)) + 1
      if version != next, do: Mix.raise("expected studio version #{next}")
      now = Calendar.strftime(DateTime.utc_now(), "%Y%m%d%H%M%S") |> String.to_integer()

      previous =
        files
        |> Enum.map(&(&1 |> Path.basename() |> Integer.parse() |> elem(0)))
        |> Enum.max(fn -> 0 end)

      file = Path.join(directory, "#{max(previous + 1, now)}_studio_v#{version}_#{name}.exs")
      source = source(version, name, opts[:studio_only]) |> Code.format_string!()
      File.write!(file, [source, "\n"], [:exclusive])
      file
    after
      File.rmdir!(lock)
    end
  end

  defp source(version, name, studio_only) do
    shared =
      if studio_only,
        do: "",
        else: ~S'''
        execute("""
        DO $$
        DECLARE studio text := 'public';
        BEGIN
          #{patch}
        END $$
        """)
        '''

    ~S'''
    defmodule Ritmica.Repo.Migrations.StudioVVERSIONNAME do
      use Ecto.Migration

      def up do
        # Replace with the frozen patch, e.g. EXECUTE format('ALTER TABLE %I.notes ...', studio);
        patch = """
        NULL;
        """
        SHARED
        execute("""
        CREATE FUNCTION platform.apply_studio_vVERSION(org_id bigint) RETURNS void
        LANGUAGE plpgsql SET search_path = pg_catalog AS $$
        DECLARE studio text := 'org_' || org_id;
        BEGIN
          #{patch}
          EXECUTE format('INSERT INTO %I.schema_migrations VALUES (VERSION,timezone(''UTC'',now()))', studio);
        END $$
        """)
        execute("REVOKE ALL ON FUNCTION platform.apply_studio_vVERSION(bigint) FROM PUBLIC")

        upgrades = Enum.map_join(2..VERSION, "\n", &"PERFORM platform.apply_studio_v#{&1}(NEW.organization_id);")
        execute("""
        CREATE OR REPLACE FUNCTION platform.upgrade_on_provision() RETURNS trigger
        LANGUAGE plpgsql SECURITY DEFINER SET search_path = pg_catalog AS $$
        BEGIN
          IF OLD.schema_version IS NULL AND NEW.schema_version = 1 THEN
            #{upgrades}
            NEW.schema_version := VERSION;
            NEW.migration_checked_at := clock_timestamp();
          END IF;
          RETURN NEW;
        END $$
        """)
      end
      def down, do: raise(Ecto.MigrationError, message: "restore from backup or roll forward")
    end
    '''
    |> String.replace("SHARED", shared)
    |> String.replace("VERSION", to_string(version))
    |> String.replace("NAME", Macro.camelize(name))
  end
end
