defmodule Ritmica.Catalog.Service do
  use Ecto.Schema
  import Ecto.Changeset

  @max_money 9_223_372_036_854_775_807
  @reminders for(day <- 7..31, do: "#{day}d") ++
               for(
                 week <- [5, 6, 7, 8, 9, 10, 11, 12, 14, 15, 16, 17, 18, 19, 20],
                 do: "#{week}w"
               ) ++
               ~w(2m 3m 4m 6m 12m)

  schema "services" do
    field(:branch_visible, :boolean, virtual: true, default: true)
    field(:unified, :boolean, default: false)
    field(:owner_branch_id, :id)
    field(:organization_id, :id)
    field(:category_id, :id)
    field(:name, :string)
    field(:public_description, :string)
    field(:public_name_en, :string)
    field(:public_name, :string)
    field(:public_description_html, :string)
    field(:price_min_minor, :integer, default: 0)
    field(:price_max_minor, :integer)
    field(:service_type, :string, default: "individual")
    field(:capacity, :integer)
    field(:trial_enabled, :boolean, default: false)
    field(:trial_price_minor, :integer)
    field(:prepayment_required, :boolean, default: false)
    field(:pass_required, :boolean, default: false)
    field(:auto_redeem, :boolean, default: false)
    field(:preparation, :string, load_in_query: false)
    field(:schedule_color, :string, load_in_query: false)
    field(:active_pass_only, :boolean, load_in_query: false)
    field(:pass_type_ids, {:array, :id}, virtual: true)
    field(:payment_modes, {:array, :string}, load_in_query: false)
    field(:booking_policy, :map, load_in_query: false)
    field(:gallery, {:array, :map}, load_in_query: false)
    field(:receipt_name, :string)
    field(:reminder_interval, :string)
    field(:photo_data, :string, load_in_query: false)
    field(:duration_minutes, :integer)
    field(:buffer_before_minutes, :integer, default: 0)
    field(:buffer_after_minutes, :integer, default: 0)
    timestamps(type: :utc_datetime_usec)
  end

  def changeset(service, attrs) do
    service
    |> cast(attrs, [
      :pass_type_ids,
      :preparation,
      :schedule_color,
      :active_pass_only,
      :payment_modes,
      :booking_policy,
      :gallery,
      :category_id,
      :name,
      :public_description,
      :public_name_en,
      :public_name,
      :public_description_html,
      :price_min_minor,
      :price_max_minor,
      :service_type,
      :capacity,
      :trial_enabled,
      :trial_price_minor,
      :prepayment_required,
      :pass_required,
      :auto_redeem,
      :receipt_name,
      :reminder_interval,
      :photo_data,
      :duration_minutes,
      :buffer_before_minutes,
      :buffer_after_minutes
    ])
    |> update_change(:name, &trim_name/1)
    |> update_change(:public_name, &trim_name/1)
    |> update_change(:public_name_en, &trim_name/1)
    |> update_change(:receipt_name, &trim_name/1)
    |> validate_required([
      :name,
      :duration_minutes,
      :buffer_before_minutes,
      :buffer_after_minutes
    ])
    |> validate_required([
      :price_min_minor,
      :service_type,
      :trial_enabled,
      :prepayment_required,
      :pass_required,
      :auto_redeem
    ])
    |> validate_length(:public_name, max: 160)
    |> validate_length(:receipt_name, max: 160)
    |> validate_length(:public_description_html, max: 40_000)
    |> validate_inclusion(:reminder_interval, @reminders)
    |> validate_inclusion(:service_type, ["individual", "group"])
    |> validate_settings()
    |> validate_length(:preparation, max: 4000)
    |> validate_format(:schedule_color, ~r/\A#[0-9a-fA-F]{6}\z/)
    |> validate_subset(:payment_modes, ~w(online onsite pass))
    |> validate_length(:payment_modes, min: 1)
    |> validate_prepayment()
    |> validate_change(:booking_policy, fn _, policy ->
      if Enum.all?(policy, fn
           {"booking_step_minutes", n} ->
             is_integer(n) and n in 1..1440

           {key, n} when key in ~w(booking_horizon_days booking_notice_minutes) ->
             is_integer(n) and n in 0..2_147_483_647

           _ ->
             false
         end), do: [], else: [booking_policy: "invalid booking policy"]
    end)
    |> Ritmica.Catalog.Gallery.prepare(:gallery)
    |> validate_length(:name, max: 160)
    |> validate_length(:public_name_en, max: 160)
    |> validate_length(:public_description, max: 2000)
    |> validate_length(:photo_data, max: 700_000)
    |> validate_change(:photo_data, fn :photo_data, image ->
      if Ritmica.Catalog.Photo.valid_data_url?(image), do: [], else: [photo_data: "is invalid"]
    end)
    |> validate_number(:duration_minutes, greater_than: 0, less_than_or_equal_to: 2_147_483_647)
    |> validate_number(:buffer_before_minutes,
      greater_than_or_equal_to: 0,
      less_than_or_equal_to: 2_147_483_647
    )
    |> validate_number(:buffer_after_minutes,
      greater_than_or_equal_to: 0,
      less_than_or_equal_to: 2_147_483_647
    )
    |> foreign_key_constraint(:category_id)
  end

  # A missing list is the legacy unrestricted payment configuration.
  def online_allowed?(modes), do: is_nil(modes) or "online" in modes

  defp validate_prepayment(changeset) do
    if get_field(changeset, :prepayment_required) &&
         !online_allowed?(get_field(changeset, :payment_modes)),
       do: add_error(changeset, :payment_modes, "prepayment requires online payment"),
       else: changeset
  end

  def with_terms(query) do
    import Ecto.Query

    from(s in query,
      select_merge: %{
        payment_modes: fragment("to_jsonb(?) -> 'payment_modes'", s),
        active_pass_only:
          fragment("coalesce((to_jsonb(?) ->> 'active_pass_only')::boolean,false)", s)
      }
    )
  end

  def allowed_pass_types(service) do
    import Ecto.Query

    if service.active_pass_only || "pass" in (service.payment_modes || []) do
      Ritmica.Repo.all(
        from(t in "service_pass_types",
          where: t.organization_id == ^service.organization_id and t.service_id == ^service.id,
          select: t.benefit_type_id,
          order_by: t.benefit_type_id
        ),
        prefix: Ecto.get_meta(service, :prefix) || Ritmica.Repo.organization_prefix() || "public"
      )
    else
      []
    end
  end

  def with_details(query) do
    import Ecto.Query

    from(s in with_terms(query),
      select_merge: %{
        preparation: fragment("to_jsonb(?) ->> 'preparation'", s),
        schedule_color: fragment("to_jsonb(?) ->> 'schedule_color'", s),
        booking_policy: fragment("to_jsonb(?) -> 'booking_policy'", s),
        gallery:
          fragment(
            "coalesce(nullif(to_jsonb(?) -> 'gallery','[]'::jsonb),CASE WHEN ? IS NOT NULL THEN jsonb_build_array(jsonb_build_object('id','legacy','data',?)) ELSE '[]'::jsonb END)",
            s,
            s.photo_data,
            s.photo_data
          )
      }
    )
  end

  def apply_policy(branch, id, lock? \\ false)

  def apply_policy(branch, id, lock?) when is_integer(id) do
    import Ecto.Query

    query =
      from(s in __MODULE__,
        where: s.organization_id == ^branch.organization_id and s.id == ^id,
        select: fragment("to_jsonb(?) -> 'booking_policy'", s)
      )

    policy = Ritmica.Repo.one(if lock?, do: lock(query, "FOR SHARE"), else: query)
    Map.merge(branch, effective_policy(branch, %{booking_policy: policy}))
  end

  def apply_policy(branch, _, _), do: branch

  def effective_policy(branch, service),
    do:
      Map.new([:booking_step_minutes, :booking_horizon_days, :booking_notice_minutes], fn key ->
        {key,
         Map.get(service.booking_policy || %{}, Atom.to_string(key), Map.fetch!(branch, key))}
      end)

  defp trim_name(nil), do: nil
  defp trim_name(name), do: String.trim(name)

  defp validate_settings(changeset) do
    changeset =
      if get_field(changeset, :service_type) == "group" do
        changeset
        |> validate_required([:capacity])
        |> validate_number(:capacity, greater_than: 0, less_than_or_equal_to: 2_147_483_647)
      else
        put_change(changeset, :capacity, nil)
      end

    changeset =
      if get_field(changeset, :trial_enabled) do
        changeset
        |> validate_required([:trial_price_minor])
        |> validate_number(:trial_price_minor,
          greater_than_or_equal_to: 0,
          less_than_or_equal_to: @max_money
        )
      else
        put_change(changeset, :trial_price_minor, nil)
      end

    min_price = get_field(changeset, :price_min_minor)
    max_price = get_field(changeset, :price_max_minor)

    changeset =
      changeset
      |> validate_number(:price_min_minor,
        greater_than_or_equal_to: 0,
        less_than_or_equal_to: @max_money
      )
      |> validate_number(:price_max_minor,
        greater_than_or_equal_to: 0,
        less_than_or_equal_to: @max_money
      )

    if is_integer(min_price) and is_integer(max_price) and max_price < min_price,
      do:
        add_error(changeset, :price_max_minor, "must be greater than or equal to %{number}",
          number: min_price
        ),
      else: changeset
  end
end
