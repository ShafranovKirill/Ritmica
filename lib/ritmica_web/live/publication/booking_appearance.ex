defmodule RitmicaWeb.BookingAppearance do
  @moduledoc false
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
    <section class="work-card admin-card admin-stack">
      <h2>Фон и обложка</h2>
      <p :if={@processing} role="status">Обработка фотографии…</p>
      <div class="publication-images">
        <div :for={{kind, title} <- [{:background, "Фотофон страницы"}, {:cover, "Обложка в шапке"}]} class="admin-stack">
          <% name = Atom.to_string(kind) %>
          <% settings = @values["media"][name] %>
          <h3>{title}</h3>
          <div :if={settings} class="publication-image-frames">
            <figure class="publication-crop-sample publication-crop-wide">
              <PublicPage.photo media={@media} settings={settings} layer={if kind == :background, do: "backdrop", else: "cover"} />
              <figcaption class="work-hint">Компьютер</figcaption>
            </figure>
            <figure class="publication-crop-sample booking-embedded">
              <PublicPage.photo media={@media} settings={settings} layer={if kind == :background, do: "band", else: "cover"} />
              <figcaption class="work-hint">Телефон</figcaption>
            </figure>
          </div>
          <p :if={!settings} class="work-hint">{if kind == :background, do: "Однотонный фон", else: "Обложка выключена"}</p>
          <form id={"publication-upload-#{kind}"} phx-change="upload-media" class="admin-stack">
            <label class="work-field">
              <span>{if settings, do: "Заменить фотографию", else: "Загрузить фотографию"}</span>
              <.live_file_input upload={@uploads[kind]} disabled={@processing || !is_nil(@crop)} />
              <small>JPEG, PNG или WebP · от 640 × 360 · до 12 МиБ</small>
            </label>
            <p :for={problem <- upload_errors(@uploads[kind])} class="admin-error" role="alert">{error(problem)}</p>
            <div :for={entry <- @uploads[kind].entries} class="admin-actions">
              <progress max="100" value={entry.progress} aria-label="Загрузка фотографии" />
              <p :for={problem <- upload_errors(@uploads[kind], entry)} class="admin-error" role="alert">{error(problem)}</p>
              <button type="button" class="work-button work-outline" phx-click="cancel-media" phx-value-kind={name} phx-value-ref={entry.ref}>Отменить загрузку</button>
            </div>
          </form>
          <div :if={settings} class="admin-actions">
            <button type="button" class="work-button work-outline" phx-click="crop-media" phx-value-kind={name} disabled={@processing || !is_nil(@crop)}>Настроить кадр</button>
            <button type="button" class="work-button work-outline" phx-click="remove-media" phx-value-kind={name} disabled={@processing || !is_nil(@crop)}>Удалить</button>
          </div>
        </div>
      </div>
      <form :if={@crop} id="publication-crop" class="admin-stack" phx-change="change-crop" phx-submit="apply-crop">
        <h3>{if @crop.kind == "background", do: "Кадр фоновой фотографии", else: "Кадр обложки"}</h3>
        <label class="work-field">
          <span>{if @crop.kind == "cover", do: "Вписывание обложки", else: "Вписывание широкого фона"}</span>
          <select name="crop[fit]">
            <option value="contain" selected={@crop.settings["fit"] == "contain"}>Показать целиком</option>
            <option value="cover" selected={@crop.settings["fit"] != "contain"}>Заполнить область</option>
          </select>
        </label>
        <div class="publication-images">
          <fieldset :for={{size, title} <- [{"wide", "Широкий кадр"}, {"narrow", "Узкий кадр"}]} class="admin-stack">
            <legend>{title}</legend>
            <div class={["publication-crop-sample", if(size == "narrow", do: "booking-embedded", else: "publication-crop-wide")]}>
              <PublicPage.photo sample media={@media} settings={@crop.settings} layer={if @crop.kind == "cover", do: "cover", else: if(size == "wide", do: "backdrop", else: "band")} />
            </div>
            <label :for={{axis, caption, from, to} <- [{"x", "Горизонталь", 0, 100}, {"y", "Вертикаль", 0, 100}, {"zoom", "Масштаб, %", 100, 300}]} class="work-field">
              <span>{caption}</span>
              <input type="range" min={from} max={to} name={"crop[#{size}][#{axis}]"} value={@crop.settings[size][axis]} disabled={@crop.kind == "cover" && @crop.settings["fit"] == "contain"} />
            </label>
          </fieldset>
        </div>
        <label class="work-field">
          <span>Затемнение, %</span>
          <input type="range" min="0" max="80" name="crop[shade]" value={@crop.settings["shade"]} />
        </label>
        <div class="admin-actions">
          <button type="submit" class="work-button work-primary">Применить</button>
          <button type="button" class="work-button work-outline" phx-click="reset-crop">Сбросить кадр</button>
          <button type="button" class="work-button work-outline" phx-click="cancel-crop">Отмена</button>
        </div>
      </form>
    </section>
    """
  end

  @containers [
    {"desktop", "Компьютер", "1280", nil},
    {"phone", "Телефон", "390", nil},
    {"inline", "Встроенный блок", "320", "inline"},
    {"modal", "Попап", "1440", "modal"}
  ]
  @examples [
    {"", "Обычная запись"},
    {"empty", "Пустое расписание"},
    {"conflict", "Конфликт времени"},
    {"payment", "Предоплата"}
  ]

  attr(:role, :atom, required: true)
  attr(:org, :integer, required: true)
  attr(:form, :integer, required: true)
  attr(:name, :string, required: true)
  attr(:revision, :integer, default: nil)
  attr(:saved_at, :any, default: nil)
  attr(:version, :integer, default: nil)
  attr(:options, :map, default: %{})
  attr(:target_links, :map, default: %{})
  attr(:catalog, :map, default: nil)
  attr(:controls, :boolean, default: false)
  attr(:live, :string, default: nil)
  attr(:editor, :boolean, default: false)

  def preview(assigns) do
    options = assigns.options

    {_, _, width, mode} =
      Enum.find(@containers, &(elem(&1, 0) == options["container"])) || hd(@containers)

    {width, height} =
      case mode do
        "modal" -> if(options["viewport"] == "phone", do: {390, 844}, else: {1440, 900})
        _ -> {width, 720}
      end

    path = base_path(assigns.role, assigns.org) <> "/booking-preview/#{assigns.form}"

    params =
      options
      |> Map.take(~w(example branch_id service_id performer_id target))
      |> Map.merge(%{
        "embed" => if(mode != "modal", do: mode),
        "container" => if(mode == "modal", do: "popup"),
        "panel" => if(mode == "modal", do: options["panel"]),
        "lang" => options["language"],
        "live" => assigns.live,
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
        containers: @containers,
        examples: @examples,
        mode: mode,
        offers: (assigns.catalog && assigns.catalog.offerings) || []
      )

    ~H"""
    <section class="admin-stack">
      <p :if={!@editor} class="work-hint">
        {@name}
        <span :if={@revision}> · Ревизия {@revision}</span>
        <span :if={@saved_at}> · {Calendar.strftime(@saved_at, "%d.%m.%Y %H:%M")} UTC</span>
      </p>
      <form :if={@controls} id="booking-preview-options" phx-change="preview-options" class="admin-form-grid">
        <label class="work-field"><span>Контейнер</span>
          <select name="container">
            <option :for={{key, label, _, _} <- @containers} value={key} selected={(@options["container"] || "desktop") == key}>{label}</option>
          </select>
        </label>
        <label :if={@mode == "modal"} class="work-field"><span>Сторона панели</span>
          <select name="panel">
            <option value="right" selected={@options["panel"] != "left"}>Справа</option>
            <option value="left" selected={@options["panel"] == "left"}>Слева</option>
          </select>
        </label>
        <label :if={@mode == "modal"} class="work-field"><span>Размер площадки</span>
          <select name="viewport">
            <option value="desktop" selected={@options["viewport"] != "phone"}>Компьютер · 1440 × 900</option>
            <option value="phone" selected={@options["viewport"] == "phone"}>Телефон · 390 × 844</option>
          </select>
        </label>
        <label class="work-field"><span>Язык</span>
          <select name="language">
            <option value="">Основной язык формы</option>
            <option value="ru" selected={@options["language"] == "ru"}>Русский</option>
            <option value="en" selected={@options["language"] == "en"}>English</option>
          </select>
        </label>
        <label class="work-field"><span>Тестовый сценарий</span>
          <select name="example">
            <option :for={{key, label} <- @examples} value={key} selected={(@options["example"] || "") == key}>{label}</option>
          </select>
        </label>
        <label :if={map_size(@target_links) > 0} class="work-field"><span>Целевая ссылка</span>
          <select name="target">
            <option value="">Обычный вход</option>
            <option :for={key <- Enum.sort(Map.keys(@target_links))} value={key} selected={@options["target"] == key}>{key}</option>
          </select>
        </label>
        <label :for={{param, field, label} <- [{"branch_id", :branch, "Филиал"}, {"service_id", :service, "Услуга"}, {"performer_id", :performer, "Специалист"}]} class="work-field">
          <span>{label}</span>
          <select name={param}>
            <option value="">Выбор в форме</option>
            <option :for={entry <- @offers |> Enum.map(&Map.fetch!(&1, field)) |> Enum.uniq_by(& &1.id)} value={entry.id} selected={@options[param] == to_string(entry.id)}>{entry.name}</option>
          </select>
        </label>
      </form>
      <div class={["publication-preview-scroll", @editor && "publication-preview-live"]}>
        <div class={["publication-preview-device", @mode == "modal" && "publication-preview-installation"]}
          style={unless @editor, do: "width:#{@width}px"}>
          <iframe
            src={@source}
            height={if @editor, do: 600, else: @height}
            title={"Предпросмотр · #{@name}"}
            sandbox="allow-scripts allow-same-origin allow-forms"
            referrerpolicy="no-referrer"
          />
        </div>
      </div>
      <a :if={@controls} class="work-inline-link" href={@source} target="_blank" rel="noopener">
        Открыть предпросмотр в новой вкладке
      </a>
    </section>
    """
  end

  def media_path(role, data),
    do: "#{base_path(role, data.org.id)}/booking-media/#{data.form_id}"

  defp base_path(:operator, org), do: "/operator/organizations/#{org}"
  defp base_path(:staff, org), do: "/admin/organizations/#{org}"

  def error(:too_large), do: "Файл больше 12 МиБ."
  def error(:too_small), do: "Минимальный размер 640 × 360."
  def error(:too_many_pixels), do: "Изображение больше 32 мегапикселей."
  def error(:animated), do: "Выберите фотографию без анимации."
  def error(:invalid_image), do: "Изображение повреждено или не поддерживается."
  def error(:not_accepted), do: "Выберите JPEG, PNG или WebP."
  def error(:unsupported_format), do: error(:not_accepted)
  def error(:too_many_files), do: "Загрузите по одной фотографии."
  def error(_), do: "Не удалось загрузить фотографию. Повторите попытку."
end
