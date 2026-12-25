defmodule RitmicaWeb.PhotoUpload do
  @moduledoc false
  use Phoenix.Component
  use Gettext, backend: Ritmica.Gettext

  attr(:id, :string, required: true)
  attr(:preset, :atom, values: [:employee_photo], required: true)
  attr(:target, :any, required: true)
  attr(:name, :string, required: true)
  attr(:photo, :string, default: nil)
  attr(:status, :map, required: true)

  def photo_upload(assigns) do
    preset = Ritmica.Media.upload_limits(assigns.preset)
    assigns = assign(assigns, :spec, preset)

    ~H"""
    <section
      id={@id}
      class="staff-photo-upload"
      phx-hook="PhotoUpload"
      phx-target={@target}
      phx-update="ignore"
      data-target={@target}
      data-preset={@preset}
      data-formats={Enum.join(@spec.formats, ",")}
      data-max-bytes={@spec.max_bytes}
      data-photo={@photo}
      data-active={@status.active && @status.active.id}
      data-pending={@status.pending && @status.pending.status}
      data-invalid={gettext("Выберите фотографию PNG, JPG или WebP до %{limit} МБ.", limit: div(@spec.max_bytes, 1_000_000))}
      data-error={gettext("Не удалось загрузить фотографию. Попробуйте ещё раз.")}
      data-processing={gettext("Фотография обрабатывается.")}
      data-failed={gettext("Не удалось обработать фотографию. Повторите обработку.")}
      data-uploading={gettext("Загружаем оригинал…")}
      data-staged={gettext("Фотография готова к сохранению.")}
      data-loading={gettext("Загружаем исходное фото…")}
    >
      <input type="hidden" name="photo_edit" value="" data-photo-draft />
      <div class="staff-editor-photo">
        <div data-photo-current>
          <RitmicaWeb.StaffAvatar.avatar name={@name} photo={@photo} size={:large} />
        </div>
        <img hidden class="staff-editor-preview" data-photo-preview alt={gettext("Предпросмотр фотографии")} />
        <div class="work-field staff-photo-field">
          <span>{gettext("Фото сотрудника")}</span>
          <div class="staff-photo-actions">
            <SaladUI.Button.button id={@id <> "-select"} type="button" variant="outline" class="work-button work-outline" data-photo-select>
              {gettext("Выбрать фото")}
            </SaladUI.Button.button>
            <input type="file" accept={Enum.join(@spec.formats, ",")} data-photo-file hidden />
            <SaladUI.Button.button type="button" variant="outline" class="work-button work-outline" data-photo-recrop disabled={!@status.active} hidden={!@status.active}>
              {gettext("Изменить кадр")}
            </SaladUI.Button.button>
            <SaladUI.Button.button type="button" variant="outline" class="work-button work-outline" data-photo-discard hidden>
              {gettext("Отменить фото")}
            </SaladUI.Button.button>
            <SaladUI.Button.button type="button" variant="outline" class="work-button work-outline" data-photo-retry hidden>
              {gettext("Повторить обработку")}
            </SaladUI.Button.button>
          </div>
          <small>{gettext("PNG, JPG или WebP до %{limit} МБ", limit: div(@spec.max_bytes, 1_000_000))}</small>
          <p data-photo-status role="status" hidden></p>
          <p data-photo-error class="admin-error" role="alert" hidden></p>
        </div>
      </div>
      <.crop_dialog id={@id} />
    </section>
    """
  end

  attr(:id, :string, required: true)
  attr(:cover, :boolean, default: false)
  attr(:fit, :boolean, default: false)

  def crop_dialog(assigns) do
    ~H"""
      <RitmicaWeb.WorkplaceControls.dialog
        id={@id <> "-crop"}
        class="work-card work-confirm staff-photo-crop"
        aria-labelledby={@id <> "-crop-title"}
        data-photo-crop data-ratio={if @cover,do: 400/237,else: 1}
      >
        <header class="studio-create-dialog-header">
          <h2 id={@id <> "-crop-title"}>{gettext("Кадрирование фотографии")}</h2>
          <SaladUI.Button.button type="button" class="ritmica-dialog-close" aria-label={gettext("Закрыть")} data-crop-close><span class="work-sr-only">{gettext("Закрыть")}</span></SaladUI.Button.button>
        </header>
        <div class="staff-photo-crop-body">
          <div
            class="staff-photo-stage"
            data-crop-stage
            data-label={if @cover,do: gettext("Кадр обложки 400:237"),else: gettext("Квадратный кадр фотографии")}
            data-hint={@id <> "-crop-hint"}
          />
          <span data-crop-hint-error role="alert"></span>
          <small :if={@cover} data-crop-warning hidden>{gettext("Изображение может потерять резкость на широком экране.")}</small>
          <small id={@id <> "-crop-hint"} class="work-hint">
            {gettext("Передвигайте рамку и тяните за углы. С клавиатуры — стрелки для перемещения, плюс и минус для размера.")}
          </small>
        </div>
        <div class="staff-photo-actions staff-photo-footer">
          <SaladUI.Button.button type="button" variant="outline" class="work-button work-outline" data-crop-close>{gettext("Отмена")}</SaladUI.Button.button>
          <SaladUI.Button.button :if={@fit} type="button" variant="outline" class="work-button work-outline" data-crop-fit>{gettext("Вписать целиком")}</SaladUI.Button.button>
          <SaladUI.Button.button type="button" class="work-button work-primary" data-crop-apply>{gettext("Применить")}</SaladUI.Button.button>
        </div>
      </RitmicaWeb.WorkplaceControls.dialog>
    """
  end
end
