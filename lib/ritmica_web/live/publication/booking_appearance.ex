defmodule RitmicaWeb.BookingAppearance do
  @moduledoc false
  use Gettext, backend: Ritmica.Gettext
  use Phoenix.Component
  alias RitmicaWeb.PublicPage

  attr(:data, :map, required: true)
  attr(:role, :atom, required: true)
  attr(:uploads, :map, required: true)
  attr(:values, :map, required: true)
  attr(:crop, :map, default: nil)
  attr(:processing, :boolean, default: false)

  def images(assigns) do
    assigns = assign(assigns, :media, media_path(assigns.role, assigns.data))

    ~H"""
    <SaladUI.Card.card class="work-card admin-card admin-stack">
      <h2>{gettext("Фон и обложка")}</h2>
      <RitmicaWeb.Loading.skeleton :if={@processing} type={:cards} visible_label label={gettext("Обработка фотографии…")} />
      <div class="publication-images">
        <div :for={{kind, title} <- [{:background, gettext("Фотофон страницы")}, {:cover, gettext("Обложка в шапке")}]} class="admin-stack">
          <% name = Atom.to_string(kind) %>
          <% settings = @values["media"][name] %>
          <h3>{title}</h3>
          <div :if={settings} class="publication-image-frames">
            <figure class="publication-crop-sample publication-crop-wide">
              <PublicPage.photo media={@media} settings={settings} layer={if kind == :background, do: "backdrop", else: "cover"} />
              <figcaption class="work-hint">{gettext("Компьютер")}</figcaption>
            </figure>
            <figure class="publication-crop-sample booking-embedded">
              <PublicPage.photo media={@media} settings={settings} layer={if kind == :background, do: "band", else: "cover"} />
              <figcaption class="work-hint">{gettext("Телефон")}</figcaption>
            </figure>
          </div>
          <p :if={!settings} class="work-hint">{if kind == :background, do: gettext("Однотонный фон"), else: gettext("Обложка выключена")}</p>
          <form id={"publication-upload-#{kind}"} phx-change="upload-media" class="admin-stack">
            <SaladUI.Label.label class="work-field">
              <span>{if settings, do: gettext("Заменить фотографию"), else: gettext("Загрузить фотографию")}</span>
              <.live_file_input upload={@uploads[kind]} disabled={@processing || !is_nil(@crop)} />
              <small>{gettext("JPEG, PNG или WebP, от 640 × 360, до 12 МиБ")}</small>
            </SaladUI.Label.label>
            <p :for={problem <- upload_errors(@uploads[kind])} class="admin-error" role="alert">{error(problem)}</p>
            <div :for={entry <- @uploads[kind].entries} class="admin-actions">
              <progress max="100" value={entry.progress} aria-label={gettext("Загрузка фотографии")} />
              <p :for={problem <- upload_errors(@uploads[kind], entry)} class="admin-error" role="alert">{error(problem)}</p>
              <RitmicaWeb.WorkplaceControls.button type="button" variant="outline" phx-click="cancel-media" phx-value-kind={name} phx-value-ref={entry.ref}>{gettext("Отменить загрузку")}</RitmicaWeb.WorkplaceControls.button>
            </div>
          </form>
          <div :if={settings} class="admin-actions">
            <RitmicaWeb.WorkplaceControls.button type="button" variant="outline" phx-click="crop-media" phx-value-kind={name} disabled={@processing || !is_nil(@crop)}>{gettext("Настроить кадр")}</RitmicaWeb.WorkplaceControls.button>
            <RitmicaWeb.WorkplaceControls.button type="button" variant="outline" phx-click="remove-media" phx-value-kind={name} disabled={@processing || !is_nil(@crop)}>{gettext("Удалить")}</RitmicaWeb.WorkplaceControls.button>
          </div>
        </div>
      </div>
      <form :if={@crop} id="publication-crop" class="admin-stack" phx-change="change-crop" phx-submit="apply-crop">
        <h3>{if @crop.kind == "background", do: gettext("Кадр фоновой фотографии"), else: gettext("Кадр обложки")}</h3>
        <RitmicaWeb.SelectField.select id="booking-appearance-crop-fit" name="crop[fit]" label={if @crop.kind == "cover", do: gettext("Вписывание обложки"), else: gettext("Вписывание широкого фона")}>
            <:option value="contain" selected={@crop.settings["fit"] == "contain"} label={gettext("Показать целиком")} />
            <:option value="cover" selected={@crop.settings["fit"] != "contain"} label={gettext("Заполнить область")} />
          </RitmicaWeb.SelectField.select>
        <div class="publication-images">
          <fieldset :for={{size, title} <- [{"wide", gettext("Широкий кадр")}, {"narrow", gettext("Узкий кадр")}]} class="admin-stack">
            <legend>{title}</legend>
            <div class={["publication-crop-sample", if(size == "narrow", do: "booking-embedded", else: "publication-crop-wide")]}>
              <PublicPage.photo sample media={@media} settings={@crop.settings} layer={if @crop.kind == "cover", do: "cover", else: if(size == "wide", do: "backdrop", else: "band")} />
            </div>
            <SaladUI.Label.label :for={{axis, caption, from, to} <- [{"x", gettext("Горизонталь"), 0, 100}, {"y", gettext("Вертикаль"), 0, 100}, {"zoom", gettext("Масштаб, %"), 100, 300}]} class="work-field">
              <span>{caption}</span>
              <RitmicaWeb.WorkplaceControls.input type="range" min={from} max={to} name={"crop[#{size}][#{axis}]"} value={@crop.settings[size][axis]} disabled={@crop.kind == "cover" && @crop.settings["fit"] == "contain"} />
            </SaladUI.Label.label>
          </fieldset>
        </div>
        <SaladUI.Label.label class="work-field">
          <span>{gettext("Затемнение, %")}</span>
          <RitmicaWeb.WorkplaceControls.input type="range" min="0" max="80" name="crop[shade]" value={@crop.settings["shade"]} />
        </SaladUI.Label.label>
        <div class="admin-actions">
          <RitmicaWeb.WorkplaceControls.button type="submit" variant="primary">{gettext("Применить")}</RitmicaWeb.WorkplaceControls.button>
          <RitmicaWeb.WorkplaceControls.button type="button" variant="outline" phx-click="reset-crop">{gettext("Сбросить кадр")}</RitmicaWeb.WorkplaceControls.button>
          <RitmicaWeb.WorkplaceControls.button type="button" variant="outline" phx-click="cancel-crop">{gettext("Отмена")}</RitmicaWeb.WorkplaceControls.button>
        </div>
      </form>
    </SaladUI.Card.card>
    """
  end

  defp localized_containers(),
    do: [
      {"desktop", gettext("Компьютер"), "1440", nil},
      {"phone", gettext("Телефон"), "390", nil},
      {"inline", gettext("Встроенный блок"), "320", "inline"},
      {"modal", gettext("Попап"), "1440", "modal"}
    ]

  defp localized_examples(),
    do: [
      {"", gettext("Обычная запись")},
      {"empty", gettext("Пустое расписание")},
      {"conflict", gettext("Конфликт времени")},
      {"payment", gettext("Предоплата")}
    ]

  attr(:role, :atom, required: true)
  attr(:org, :integer, required: true)
  attr(:form, :any, required: true)
  attr(:name, :string, required: true)
  attr(:revision, :integer, default: nil)
  attr(:saved_at, :any, default: nil)
  attr(:version, :integer, default: nil)
  attr(:options, :map, default: %{})
  attr(:target_links, :map, default: %{})
  attr(:catalog, :map, default: nil)
  attr(:controls, :boolean, default: false)
  attr(:bilingual, :boolean, default: false)
  attr(:live, :string, default: nil)
  attr(:editor, :boolean, default: false)

  def preview(assigns) do
    options = assigns.options

    {_, _, width, mode} =
      Enum.find(localized_containers(), &(elem(&1, 0) == options["container"])) ||
        hd(localized_containers())

    {width, height} =
      case mode do
        "modal" -> if(options["viewport"] == "phone", do: {390, 844}, else: {1440, 900})
        "inline" -> {width, 720}
        _ -> {width, if(width == "390", do: 844, else: 900)}
      end

    path = base_path(assigns.role, assigns.org) <> "/booking-preview/#{assigns.form}"

    params =
      options
      |> Map.take(~w(example branch_id service_id performer_id target))
      |> Map.merge(%{
        "embed" => if(mode != "modal", do: mode),
        "container" => if(mode == "modal", do: "popup"),
        "panel" => if(mode == "modal", do: options["panel"]),
        "lang" => if(assigns.bilingual, do: options["language"]),
        "live" => assigns.live,
        "booking" => if(mode == nil, do: "1"),
        "editor" => if(assigns.editor, do: "1"),
        "revision" => assigns.revision,
        "version" => assigns.version
      })
      |> Map.reject(fn {_, value} -> value in [nil, ""] end)

    assigns =
      assign(assigns,
        width: width,
        height: height,
        source: path <> "?" <> URI.encode_query(params),
        containers: localized_containers(),
        examples: localized_examples(),
        mode: mode,
        offers: (assigns.catalog && assigns.catalog.offerings) || []
      )

    ~H"""
    <section class="admin-stack">
      <p :if={!@editor} class="work-hint">
        {@name}
        <span :if={@revision}> {gettext(" Ревизия")} {@revision}</span>
        <span :if={@saved_at}> {Calendar.strftime(@saved_at, "%d.%m.%Y %H:%M")} UTC</span>
      </p>
      <form :if={@controls} id="booking-preview-options" phx-change="preview-options" class="admin-form-grid">
        <RitmicaWeb.SelectField.select id="booking-appearance-container" name="container" label={gettext("Контейнер")}>
            <:option :for={{key, label, _, _} <- @containers} value={key} selected={(@options["container"] || "desktop") == key} label={label} />
          </RitmicaWeb.SelectField.select>
        <RitmicaWeb.SelectField.select :if={@mode == "modal"} id="booking-appearance-panel" name="panel" label={gettext("Сторона панели")}>
            <:option value="right" selected={@options["panel"] != "left"} label={gettext("Справа")} />
            <:option value="left" selected={@options["panel"] == "left"} label={gettext("Слева")} />
          </RitmicaWeb.SelectField.select>
        <RitmicaWeb.SelectField.select :if={@mode == "modal"} id="booking-appearance-viewport" name="viewport" label={gettext("Размер площадки")}>
            <:option value="desktop" selected={@options["viewport"] != "phone"} label={gettext("Компьютер, 1440 × 900")} />
            <:option value="phone" selected={@options["viewport"] == "phone"} label={gettext("Телефон, 390 × 844")} />
          </RitmicaWeb.SelectField.select>
        <RitmicaWeb.SelectField.select :if={@bilingual} id="booking-appearance-language" name="language" label={gettext("Язык")}>
            <:option value="" label={gettext("Основной язык формы")} />
            <:option value="ru" selected={@options["language"] == "ru"} label={gettext("Русский")} />
            <:option value="en" selected={@options["language"] == "en"} label="English" />
          </RitmicaWeb.SelectField.select>
        <RitmicaWeb.SelectField.select id="booking-appearance-example" name="example" label={gettext("Тестовый сценарий")}>
            <:option :for={{key, label} <- @examples} value={key} selected={(@options["example"] || "") == key} label={label} />
          </RitmicaWeb.SelectField.select>
        <RitmicaWeb.SelectField.select :if={map_size(@target_links) > 0} id="booking-appearance-target" name="target" label={gettext("Целевая ссылка")}>
            <:option value="" label={gettext("Обычный вход")} />
            <:option :for={key <- Enum.sort(Map.keys(@target_links))} value={key} selected={@options["target"] == key} label={key} />
          </RitmicaWeb.SelectField.select>
        <RitmicaWeb.SelectField.select :for={{param, field, label} <- [{"branch_id", :branch, gettext("Локация")}, {"service_id", :service, gettext("Услуга")}, {"performer_id", :performer, gettext("Специалист")}]} id={"booking-appearance-param-#{param}"} name={param} label={label}>
            <:option value="" label={gettext("Выбор в форме")} />
            <:option :for={entry <- @offers |> Enum.map(&Map.fetch!(&1, field)) |> Enum.uniq_by(& &1.id)} value={entry.id} selected={@options[param] == to_string(entry.id)} label={entry.name} />
          </RitmicaWeb.SelectField.select>
      </form>
      <div class={["publication-preview-scroll", @editor && "publication-preview-live"]}>
        <div class={["publication-preview-device", @mode == "modal" && "publication-preview-installation"]}
          style={unless @editor && @width == "390", do: "width:#{@width}px"}>
          <iframe
            src={@source}
            height={if @editor, do: 600, else: @height}
            title={gettext("Предпросмотр, %{name}", name: @name)}
            sandbox="allow-scripts allow-same-origin allow-forms"
            referrerpolicy="no-referrer"
          />
        </div>
      </div>
      <RitmicaWeb.WorkplaceControls.action_link :if={@controls} variant="outline" href={@source} target="_blank" rel="noopener">
        {gettext("Открыть предпросмотр в новой вкладке")}
      </RitmicaWeb.WorkplaceControls.action_link>
    </section>
    """
  end

  def media_path(role, data),
    do: "#{base_path(role, data.org.id)}/booking-media/#{data.form_id}"

  defp base_path(:operator, org), do: "/admin/companies/#{org}"
  defp base_path(:staff, org), do: "/panel/companies/#{org}"

  def error(:too_large), do: gettext("Файл больше 12 МиБ.")
  def error(:too_small), do: gettext("Минимальный размер 640 × 360.")
  def error(:too_many_pixels), do: gettext("Изображение больше 32 мегапикселей.")
  def error(:animated), do: gettext("Выберите фотографию без анимации.")
  def error(:invalid_image), do: gettext("Изображение повреждено или не поддерживается.")
  def error(:not_accepted), do: gettext("Выберите JPEG, PNG или WebP.")
  def error(:unsupported_format), do: error(:not_accepted)
  def error(:too_many_files), do: gettext("Загрузите по одной фотографии.")
  def error(_), do: gettext("Не удалось загрузить фотографию. Повторите попытку.")
end
