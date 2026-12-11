defmodule RitmicaWeb.PhotoGallery do
  use Phoenix.Component
  use Gettext, backend: Ritmica.Gettext

  attr(:id, :string, required: true)
  attr(:name, :string, required: true)
  attr(:photos, :list, default: [])
  attr(:error, :string, default: nil)

  def gallery(assigns) do
    ~H"""
    <section class="admin-stack">
      <h3>{gettext("Фотографии")}</h3>
      <div id={@id} class="admin-stack" phx-hook="PhotoGallery" phx-update="ignore" data-photos={Jason.encode!(@photos)}
        data-invalid={gettext("Выберите до 12 фотографий PNG, JPEG или WebP, до 500 КБ каждая.")}>
        <input type="hidden" name={@name <> "_json"} disabled />
        <div class="order-list" data-gallery-list></div>
        <template><div class="order-card photo-gallery-row">
          <RitmicaWeb.OrderGrip.grip label={gettext("Переместить фотографию")} data-photo-grip />
          <SaladUI.Label.label :if={@name == "media"} class="service-toggle"><RitmicaWeb.WorkplaceControls.checkbox name="" data-directions-photo />{gettext("Показать в разделе «Как пройти»")}</SaladUI.Label.label>
          <img alt={gettext("Фотография галереи")} />
          <SaladUI.Button.button type="button" class="work-button work-outline" variant="outline" data-remove-photo>{gettext("Убрать")}</SaladUI.Button.button>
        </div></template>
        <SaladUI.Label.label class="work-button work-outline gallery-upload">
          {gettext("Добавить фотографии")}
          <input type="file" class="work-sr-only" multiple accept="image/png,image/jpeg,image/webp" />
        </SaladUI.Label.label>
        <p data-gallery-error role="alert"></p>
      </div>
      <RitmicaWeb.WorkplaceControls.field_error :if={@error}>{@error}</RitmicaWeb.WorkplaceControls.field_error>
    </section>
    """
  end

  def decode(params, name) do
    case Map.pop(params, name <> "_json") do
      {nil, params} ->
        params

      {json, params} ->
        case is_binary(json) && Jason.decode(json) do
          {:ok, photos} when is_list(photos) -> Map.put(params, name, photos)
          _ -> Map.put(params, name, :invalid)
        end
    end
  end
end
