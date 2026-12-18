defmodule Ritmica.Audit.Subjects.Series do
  @moduledoc "Read-only fields for Audit.Subjects queries."
  use Ecto.Schema

  schema "class_series" do
    field(:organization_id, :id)
    field(:name, :string)
  end
end

defmodule Ritmica.Audit.Subjects.Service do
  @moduledoc "Read-only fields for Audit.Subjects queries."
  use Ecto.Schema

  schema "services" do
    field(:organization_id, :id)
    field(:name, :string)
  end
end

defmodule Ritmica.Audit.Subjects.Category do
  @moduledoc "Read-only fields for Audit.Subjects queries."
  use Ecto.Schema

  schema "service_categories" do
    field(:organization_id, :id)
    field(:name, :string)
  end
end

defmodule Ritmica.Audit.Subjects.Performer do
  @moduledoc "Read-only fields for Audit.Subjects queries."
  use Ecto.Schema

  schema "performers" do
    field(:organization_id, :id)
    field(:name, :string)
  end
end

defmodule Ritmica.Audit.Subjects.Space do
  @moduledoc "Read-only fields for Audit.Subjects queries."
  use Ecto.Schema

  schema "branch_spaces" do
    field(:organization_id, :id)
    field(:name, :string)
  end
end

defmodule Ritmica.Audit.Subjects.Customer do
  @moduledoc "Read-only fields for Audit.Subjects queries."
  use Ecto.Schema

  schema "customers" do
    field(:organization_id, :id)
    field(:name, :string)
    field(:branch_id, :id)
  end
end

defmodule Ritmica.Audit.Subjects.Benefit do
  @moduledoc "Read-only fields for Audit.Subjects queries."
  use Ecto.Schema

  schema "benefit_types" do
    field(:organization_id, :id)
    field(:name, :string)
  end
end

defmodule Ritmica.Audit.Subjects.Branch do
  @moduledoc "Read-only fields for Audit.Subjects queries."
  use Ecto.Schema

  schema "branches" do
    field(:organization_id, :id)
    field(:name, :string)
  end
end

defmodule Ritmica.Audit.Subjects.Booking do
  @moduledoc "Read-only fields for Audit.Subjects queries."
  use Ecto.Schema

  schema "bookings" do
    field(:organization_id, :id)
    field(:branch_id, :id)
    field(:service_id, :id)
    field(:starts_at, :utc_datetime_usec)
  end
end

defmodule Ritmica.Audit.Subjects.Session do
  @moduledoc "Read-only fields for Audit.Subjects queries."
  use Ecto.Schema

  schema "class_sessions" do
    field(:organization_id, :id)
    field(:service_id, :id)
    field(:starts_at, :utc_datetime_usec)
  end
end

defmodule Ritmica.Audit.Subjects.Event do
  @moduledoc "Read-only fields for Audit.Subjects queries."
  use Ecto.Schema

  schema "booking_events" do
    field(:organization_id, :id)
    field(:booking_id, :id)
    field(:history_actor_id, :id)
    field(:inserted_at, :utc_datetime_usec)
    field(:history_operation, :string)
    field(:kind, :string)
    field(:audit_initiator, :string)
    field(:initiative, :string)
    field(:audit_changes, :map)
  end
end

defmodule Ritmica.Audit.Subjects.File do
  @moduledoc "Read-only fields for Audit.Subjects queries."
  use Ecto.Schema

  schema "data_exchange_files" do
    field(:organization_id, :id)
    field(:branch_id, :id)
  end
end

defmodule Ritmica.Audit.Subjects.Entry do
  @moduledoc "Read-only fields for Audit.Subjects queries."
  use Ecto.Schema

  schema "wait_entries" do
    field(:organization_id, :id)
    field(:branch_id, :id)
  end
end

defmodule Ritmica.Audit.Subjects.Invitation do
  @moduledoc "Read-only fields for Audit.Subjects queries."
  use Ecto.Schema

  schema "wait_invitations" do
    field(:entry_id, :id)
  end
end

defmodule Ritmica.Audit.Subjects.Selection do
  @moduledoc "Read-only fields for Audit.Subjects queries."
  use Ecto.Schema

  schema "audit_events" do
    field(:organization_id, :id)
    field(:subject_type, :string)
    field(:subject_key, :string)
    field(:subject_id, :id)
    field(:action, :string)
  end
end
