defmodule RitmicaWeb.PublicPage do
  @moduledoc false
  use Phoenix.Component

  def gallery_path(conn) do
    path = String.trim_trailing(conn.request_path, "/")

    if Phoenix.Controller.action_name(conn) == :catalog,
      do: String.replace_suffix(path, "/catalog", ""),
      else: path
  end

  def gallery_catalog(catalog, path, scope \\ %{}) do
    {offers, _} =
      Enum.map_reduce(catalog.offerings, %{}, fn offer, cache ->
        branch_id = offer.branch.id
        service_key = {branch_id, offer.service.id}
        branch = cache[branch_id] || gallery_branch(offer.branch, path, scope)
        service = cache[service_key] || gallery_service(offer.service, branch_id, path, scope)

        updated = %{offer | branch: branch, service: service}
        {updated, cache |> Map.put(branch_id, branch) |> Map.put(service_key, service)}
      end)

    %{catalog | offerings: offers}
  end

  def gallery_page(%{branch: branch, card: card, works: works} = page, path, scope \\ %{}) do
    card =
      if card do
        logo =
          if card.has_logo,
            do: gallery_url(path, scope, branch.id, "avatar", "main", "320", %{})

        card |> Map.delete(:has_logo) |> Map.put(:logo, logo)
      end

    works =
      Enum.map(works, fn
        %{"id" => _} = photo ->
          gallery_item(photo, path, scope, branch.id, "work", %{
            "performer_id" => page.performer_id
          })

        %{photo_id: id, service: service} = work ->
          sources =
            gallery_sources(path, scope, branch.id, "service", id, %{"service_id" => service.id})

          Map.merge(Map.delete(work, :photo_id), sources)
      end)

    service = if page.service, do: gallery_service(page.service, branch.id, path, scope)

    catalog =
      if page.catalog,
        do:
          Map.update!(
            page.catalog,
            :items,
            &Enum.map(&1, fn item -> gallery_service(item, branch.id, path, scope) end)
          )

    %{
      page
      | branch: gallery_branch(branch, path, scope),
        card: card,
        works: works,
        service: service,
        catalog: catalog
    }
  end

  def gallery_result({:ok, %{offerings: _} = catalog}, _params, path, scope),
    do: {:ok, gallery_catalog(catalog, path, scope)}

  def gallery_result({:ok, %{branches: branches} = catalog}, _params, path, scope),
    do: {:ok, %{catalog | branches: Enum.map(branches, &gallery_branch(&1, path, scope))}}

  def gallery_result({:ok, %{gallery: _} = service}, %{"branch_id" => branch}, path, scope) do
    service = gallery_service(service, branch, path, scope)
    thumb = (List.first(service.gallery) || %{})["thumb"]
    {:ok, Map.put(service, :photo_data, thumb)}
  end

  def gallery_result(result, _, _, _), do: result

  defp gallery_branch(branch, path, scope) do
    photos =
      Enum.map(branch[:media] || [], &gallery_item(&1, path, scope, branch.id, "branch", %{}))

    Map.put(branch, :media, photos)
  end

  defp gallery_service(service, branch, path, scope) do
    photos =
      Enum.map(
        service.gallery,
        &gallery_item(&1, path, scope, branch, "service", %{"service_id" => service.id})
      )

    %{service | gallery: photos}
  end

  defp gallery_item(%{"id" => id} = photo, path, scope, branch, kind, owner) do
    Map.merge(photo, gallery_sources(path, scope, branch, kind, id, owner))
  end

  defp gallery_sources(path, scope, branch, kind, id, owner) do
    %{
      "thumb" => gallery_url(path, scope, branch, kind, id, "320", owner),
      "data" => gallery_url(path, scope, branch, kind, id, "720", owner),
      "large" => gallery_url(path, scope, branch, kind, id, "1920", owner)
    }
  end

  defp gallery_url(path, scope, branch, kind, photo, size, owner) do
    endpoint = if path == "", do: "/_ritmica_gallery_photo", else: path <> "/gallery-photo"

    query =
      Map.merge(scope, %{"branch_id" => branch, "kind" => kind, "photo" => photo, "size" => size})

    endpoint <> "?" <> URI.encode_query(Map.merge(query, owner))
  end

  def with_map_preview_url(conn, %{branch: branch} = page, scope \\ %{}) do
    path = String.trim_trailing(conn.request_path, "/")

    path =
      if Phoenix.Controller.action_name(conn) == :catalog,
        do: String.replace_suffix(path, "/catalog", ""),
        else: path

    url =
      if branch[:has_map_preview] == true and is_binary(branch.address) do
        query = URI.encode_query(Map.put(scope, "branch_id", branch.id))
        if(path == "", do: "/form", else: path) <> "/map-preview?" <> query
      end

    Map.put(
      page,
      :branch,
      branch |> Map.delete(:has_map_preview) |> Map.put(:map_preview_url, url)
    )
  end

  # Panel previews already receive the shared controls through workplace.css.
  defp booking_styles(assigns) do
    ~H"""
    <link :for={name <- ~w(loading dialog-close search empty-state text-links)} rel="stylesheet" href={"/work-assets/workplace/#{name}.css"} />
    <link rel="stylesheet" href="/work-assets/public-booking.css" />
    """
  end

  def location_document(assigns) do
    ~H"""
    <!DOCTYPE html>
    <html lang={@locale}>
      <head>
        <meta charset="utf-8" />
        <meta name="viewport" content="width=device-width, initial-scale=1" />
        <title>{@options[:title] || copy(@locale, "Онлайн-запись", "Online booking")}</title>
        <link rel="icon" type="image/svg+xml" href="/work-assets/brand/ritmica-icon.svg" />
        <.booking_styles />
      </head>
      <body class="booking-body">
        <main class="booking-page">
          <a :if={@options[:bilingual]} class="booking-button" href={if @locale=="en",do: "?lang=ru",else: "?lang=en"}>{copy(@locale,"English","Русский")}</a>
          <div :if={@name} class="booking-studio"><strong>{@name}</strong></div>
          <section class="booking-stage">
            <h2 :if={@locations != []}>{copy(@locale, "Выберите локацию", "Choose a location")}</h2>
            <a :for={location <- @locations} href={location.path} class="booking-choice booking-location-link">
              <span class="booking-choice-copy">
                <strong>{location.branch.name}</strong>
                <small :if={location.branch.address}>{location.branch.address}</small>
              </span>
            </a>
            <p :if={@options[:card] && @options[:card].address}>{@options[:card].address}</p>
            <p :if={@options[:card] && @options[:card].phone}>{@options[:card].phone}</p>
            <p :if={@options[:closed?]}>
              {copy(@locale, "Локация не принимает новые записи.", "This location is no longer accepting bookings.")}
            </p>
            <p :if={@options[:message]}>{@options[:message]}</p>
            <a :if={@options[:fallback?]} href={@root} class="booking-button">
              {copy(@locale, "Выбрать другую локацию", "Choose another location")}
            </a>
          </section>
        </main>
      </body>
    </html>
    """
  end

  attr(:form, :map, required: true)
  attr(:api, :string, required: true)
  attr(:mode, :string, required: true)

  attr(:media, :string, default: nil)
  attr(:preview, :map, default: nil)
  attr(:locale, :string, default: nil)
  attr(:funnel_token, :string, default: nil)

  def document(assigns) do
    form = localized_form(assigns.form, assigns[:locale])

    photo_scope =
      Map.take(assigns[:preview] || %{}, [:revision, :version, :live, :target])
      |> Map.reject(fn {_, value} -> is_nil(value) end)

    photo_path = String.trim_trailing(assigns.api, "/")
    assigns = Map.put(assigns, :form, form)

    compact =
      form.form_type == "classic" ||
        Ritmica.Publication.IndividualSettings.active(form.content) != nil

    browser_form =
      if compact,
        do: %{form | catalog: %{form.catalog | offerings: []}},
        else: %{form | catalog: gallery_catalog(form.catalog, photo_path, photo_scope)}

    media = assigns[:media] || "/booking-media/#{form.catalog.slug}/#{form.form_id}"
    theme = form.content["theme"]

    branches =
      Enum.map(entries(form.catalog, :branch), &gallery_branch(&1, photo_path, photo_scope))

    location_storefront =
      compact && form.content["booking_page"] == true && match?([_], branches) &&
        Ritmica.Publication.booking_kind(form.content) == "individual"

    assigns =
      Map.merge(assigns, %{
        first: browser_first_step(form, assigns.mode),
        compact: compact,
        browser_form: browser_form,
        media: media,
        preview: assigns[:preview],
        locale: locale(assigns[:locale], form.content),
        funnel_token: assigns[:funnel_token],
        branches: branches,
        background:
          if(theme["background_mode"] != "color",
            do: Ritmica.Publication.Appearance.settings(theme, "background")
          ),
        cover:
          unless(location_storefront, do: Ritmica.Publication.Appearance.settings(theme, "cover")),
        theme: theme
      })

    ~H"""
    <!DOCTYPE html>
    <html lang={@locale}>
      <head>
        <meta charset="utf-8" />
        <meta name="viewport" content="width=device-width, initial-scale=1" />
        <title>{name(@form.content, @form.catalog.name)} {copy(@locale, "Онлайн-запись", "Online booking")}</title>
        <link rel="icon" type="image/svg+xml" href="/work-assets/brand/ritmica-icon.svg" />
        <link rel="stylesheet" href="/work-assets/workplace/filter-bar.css" />
        <link rel="stylesheet" href="/work-assets/workplace/disclosure.css" />
        <.booking_styles />
        <RitmicaWeb.WorkplaceControls.focus_assets />
        <script :if={@locale == "en"} src="/work-assets/public-booking-en.js" defer></script>
        <script type="module" src="/work-assets/public-booking.js"></script>
        <RitmicaWeb.WorkplaceControls.toast_assets />
      </head>
      <body
        data-ritmica-focus-scope
        class={["booking-body", @mode in ~w(inline modal) && "booking-embedded", @theme["palette"] == "dark" && "booking-dark"]}
        style={theme_style(@theme)}
      >
        <RitmicaWeb.WorkplaceControls.validation_template />
        <.photo :if={@background && @mode not in ~w(inline modal)} media={@media} settings={@background} layer="backdrop" />
        <main class={["booking-page", @mode not in ~w(inline modal) && "booking-page-#{@form.form_type}"]}>
          <div :if={@preview} class="booking-preview-notice">
            <strong>{copy(@locale, "Предпросмотр без создания записи", "Preview without creating a booking")}</strong>
            <button type="button" class="booking-button" data-preview-reset>{copy(@locale, "Начать заново", "Start over")}</button>
          </div>
          <.photo :if={@background} media={@media} settings={@background} layer="band" />
          <div class="booking-studio">
            <.photo :if={@cover} media={@media} settings={@cover} layer="cover" />
            <.brand content={@form.content} name={@form.catalog.name} locale={@locale} branches={@branches} media={@media} interactive />
            <div class="booking-utilities">
              <div :if={@form.form_type == "classic"} data-booking-location></div>
              <div :if={@form.content["bilingual"]} data-booking-language>
                <RitmicaWeb.SelectField.select id="booking-language" name="language" label={copy(@locale, "Язык", "Language")}
                  value={@locale} options={[{"Русский", "ru"}, {"English", "en"}]} />
              </div>
            </div>
          </div>
          <.catalog_sections content={@form.content} catalog={@form.catalog} locale={@locale} />
          <template id="booking-contact-disclosure">
            <RitmicaWeb.Disclosure.section class="booking-disclosure">
              <:title><span data-contact-title></span></:title>
              <div class="booking-actions" data-contact-methods></div>
            </RitmicaWeb.Disclosure.section>
          </template>
          <template id="booking-search">
            <label class="booking-field">
              <span data-search-label></span>
              <RitmicaWeb.AdminFields.search_input placeholder={copy(@locale, "Поиск", "Search")} />
            </label>
          </template>
          <template id="booking-category-picker">
            <RitmicaWeb.SelectField.select id="booking-category" name="category" label={copy(@locale, "Категория", "Category")}
              value="" options={[{copy(@locale, "Все категории", "All categories"), ""}]} />
          </template>
          <template id="booking-seat-picker">
            <RitmicaWeb.SelectField.select id="booking-seats" name="seats" label={copy(@locale, "Количество мест", "Number of seats")}
              value="1" options={[{"1", "1"}]} />
          </template>
          <template :for={type <- [:list, :calendar]} id={"booking-loading-#{type}"}>
            <.booking_loading type={type} locale={@locale} />
          </template>
          <div id="public-booking" data-mode={@mode} data-api={@api} data-frame-origins={Jason.encode!(Map.get(@form, :frame_ancestors, []))} data-funnel-token={@funnel_token} data-first-step={@first} data-config={Jason.encode!(@browser_form)} data-preview={@preview && Jason.encode!(@preview)}>
            <noscript>{copy(@locale, "Для записи включите JavaScript в браузере.", "Enable JavaScript to book online.")}</noscript>
            <RitmicaWeb.WorkplaceControls.toast><span data-booking-status></span></RitmicaWeb.WorkplaceControls.toast>
            <div data-booking-stage>
              <section :if={@compact} class="booking-stage">
                <h2>{copy(@locale, "Онлайн-запись", "Online booking")}</h2>
                <.booking_loading type={:list} locale={@locale} class="booking-initial-loading" label={copy(@locale, "Загружаем услуги…", "Loading services…")} />
              </section>
            </div>
          </div>
          <.signature content={@form.content} locale={@locale} />
        </main>
      </body>
    </html>
    """
  end

  attr(:type, :atom, required: true)
  attr(:locale, :string, required: true)
  attr(:class, :string, default: nil)
  attr(:label, :string, default: nil)

  defp booking_loading(assigns) do
    ~H"""
    <div class={["booking-loading", @class]}>
      <RitmicaWeb.Loading.skeleton type={@type} visible_label label={@label} />
      <div class="booking-loading-overdue" role="status">
        <p>{copy(@locale, "Загрузка задерживается. Попробуйте обновить страницу.", "Loading is taking longer than usual. Try reloading the page.")}</p>
        <a class="booking-button" href="">{copy(@locale, "Обновить страницу", "Reload the page")}</a>
      </div>
    </div>
    """
  end

  attr(:media, :string, required: true)
  attr(:settings, :map, required: true)
  attr(:layer, :string, required: true)
  attr(:sample, :boolean, default: false)

  def photo(assigns) do
    assigns = assign(assigns, :src, "#{assigns.media}/#{assigns.settings["id"]}")

    ~H"""
    <picture class={["booking-photo", "booking-photo-#{@layer}", @layer in ~w(backdrop cover) && @settings["fit"] == "contain" && "booking-photo-contain"]} style={frame_style(@settings)} aria-hidden="true">
      <source :if={@layer == "backdrop" && !@sample} media="(max-width: 688px)" srcset="data:image/gif;base64,R0lGODlhAQABAIAAAAAAAP///yH5BAEAAAAALAAAAAABAAEAAAIBRAA7" />
      <source :if={@layer == "band"} media="(max-width: 640px)" srcset={"#{@src}/480 1x, #{@src}/band 2x"} />
      <source :if={@layer == "band"} srcset={"#{@src}/band"} />
      <source :if={@layer == "cover"} media="(max-width: 640px)" srcset={"#{@src}/480 1x, #{@src}/960 2x"} />
      <img src={"#{@src}/960"} srcset={"#{@src}/960 1x, #{@src}/1600 2x"} alt="" decoding="async" />
    </picture>
    """
  end

  defp frame_style(settings) do
    Enum.map_join(~w(wide narrow), ";", fn size ->
      %{"x" => x, "y" => y, "zoom" => zoom} = settings[size]
      "--#{size}-x:#{x}%;--#{size}-y:#{y}%;--#{size}-zoom:#{zoom / 100}"
    end) <> ";--photo-shade:#{settings["shade"] / 100}"
  end

  defp theme_style(theme) do
    accent = color(theme["color"])

    [
      accent_style(accent),
      color_style("button", hex_color(theme["button_color"]) || accent),
      color_style("selection", hex_color(theme["selection_color"]) || accent),
      hex_color(theme["icon_color"]) && "--booking-signature-hover:#{theme["icon_color"]}",
      hex_color(theme["background_color"]) &&
        "--booking-background:#{theme["background_color"]}"
    ]
    |> Enum.reject(&is_nil/1)
    |> Enum.join(";")
  end

  def hex_color(value) when is_binary(value) do
    if Regex.match?(~r/\A#[0-9a-fA-F]{6}\z/, value), do: value
  end

  def hex_color(_), do: nil

  attr(:locale, :string, default: "ru")
  attr(:payment, :map, required: true)
  attr(:booking_path, :string, default: nil)

  def payment_status(assigns) do
    ~H"""
    <!DOCTYPE html>
    <html lang={@locale}>
      <head>
        <meta charset="utf-8" />
        <meta name="viewport" content="width=device-width, initial-scale=1" />
        <title>{copy(@locale, "Статус оплаты", "Payment status")} — Ritmica</title>
        <.booking_styles />
        <RitmicaWeb.WorkplaceControls.focus_assets />
        <RitmicaWeb.WorkplaceControls.toast_assets />
      </head>
      <body class="booking-body" data-ritmica-focus-scope>
        <main class="booking-page">
          <section class="booking-stage">
            <h1>{status_heading(@payment, @locale)}</h1>
            <div :if={Map.get(@payment, :visits, []) != []} class="booking-visit">
              <div :for={visit <- @payment.visits} class="booking-summary">
                <div class="booking-summary-row">
                  <div>
                    <strong>{(@locale == "en" && visit.public_name_en) || visit.service_name}</strong>
                    <div>{visit.performer_name}</div>
                    <div>{Enum.join(Enum.uniq(Enum.reject([visit.branch_name, visit.branch_address], &is_nil/1)), " ")}</div>
                    <div>{payment_visit_time(visit, @locale)}</div>
                  </div>
                </div>
              </div>
            </div>
            <div class="booking-total-line booking-total">
              <span>{copy(@locale, "Итого", "Total")}</span>
              <strong>{RitmicaWeb.AdminFields.booking_price(@payment.amount_minor, @payment.currency)}</strong>
            </div>
            <p :if={@payment.status == :succeeded && is_list(@payment.booking_ids) && @payment.booking_ids != []}>
              {copy(@locale, "Номера записей", "Booking numbers")}: {Enum.join(@payment.booking_ids, ", ")}
            </p>
            <p :if={@payment.status in [:pending, :reconciling, :review]}>
              {copy(@locale, "После подтверждения провайдером здесь появится результат оплаты.", "The payment result will appear once the provider confirms it.")}
            </p>
            <div class="booking-actions">
              <a :if={@payment.checkout_url} class="booking-button booking-primary" href={@payment.checkout_url} rel="noreferrer">{copy(@locale, "Перейти к оплате", "Pay now")}</a>
              <a :if={@payment.status not in [:succeeded, :canceled]} class="booking-button" href={"/payments/status/#{@payment.payment_reference}?lang=#{@locale}"}>{copy(@locale, "Проверить оплату", "Check payment")}</a>
              <a :if={@booking_path} class="booking-button" href={@booking_path}>{copy(@locale, "Вернуться к форме записи", "Return to the booking form")}</a>
            </div>
          </section>
        </main>
      </body>
    </html>
    """
  end

  defp payment_visit_time(visit, locale) do
    start = DateTime.shift_zone!(visit.starts_at, visit.time_zone)
    finish = DateTime.shift_zone!(visit.ends_at, visit.time_zone)
    pattern = if locale == "en", do: "%Y-%m-%d %H:%M", else: "%d.%m.%Y %H:%M"
    Calendar.strftime(start, pattern) <> "–" <> Calendar.strftime(finish, "%H:%M")
  end

  defp status_heading(%{status: :succeeded, booking_ids: [_ | _]}, locale),
    do: copy(locale, "Запись подтверждена", "Booking confirmed")

  defp status_heading(%{status: :succeeded}, locale),
    do: copy(locale, "Оплата подтверждена", "Payment confirmed")

  defp status_heading(%{status: :released}, locale),
    do: copy(locale, "Срок резерва истёк", "Reservation expired")

  defp status_heading(%{status: :canceled}, locale),
    do: copy(locale, "Оплата отменена", "Payment cancelled")

  defp status_heading(%{status: :refund_due, refund_status: :succeeded}, locale),
    do: copy(locale, "Поздняя оплата возвращена", "Late payment refunded")

  defp status_heading(%{status: :refund_due}, locale),
    do: copy(locale, "Поздняя оплата отправлена на возврат", "Refund initiated for late payment")

  defp status_heading(_, locale),
    do: copy(locale, "Ожидаем подтверждения оплаты", "Waiting for payment confirmation")

  attr(:content, :map, required: true)
  attr(:name, :string, required: true)
  attr(:catalog, :map, default: nil)

  attr(:groups, :boolean, default: false)

  def preview(assigns) do
    first = first_step(assigns.content, assigns.catalog, assigns.groups)
    assigns = assign(assigns, :first, first)

    ~H"""
    <section class={["booking-page", "booking-page-preview", @content["theme"]["palette"] == "dark" && "booking-dark"]} style={theme_style(@content["theme"])}>
      <.brand content={@content} name={@name} />
      <.catalog_sections content={@content} catalog={@catalog} />
      <div class="booking-stage">
        <h2>{@first.title}</h2>
        <div :for={{name, detail, icon} <- @first.choices} class="booking-choice">
          <span class="booking-choice-icon" aria-hidden="true">{icon}</span>
          <span><strong>{name}</strong><small :if={detail}>{detail}</small></span>
          <span aria-hidden="true">›</span>
        </div>
        <label :if={@first.step == "date"} class="booking-field">
          Дата
          <input type="date" disabled />
        </label>
        <p :if={@first.step == "branch" && @first.choices == []} class="ritmica-empty booking-muted">Сейчас нет доступных услуг.</p>
      </div>
      <.signature content={@content} />
    </section>
    """
  end

  attr(:content, :map, required: true)
  attr(:catalog, :map, default: nil)

  attr(:locale, :string, default: "ru")

  defp catalog_sections(assigns) do
    ~H"""
    <div :if={@content["blocks"]["services"] || @content["blocks"]["team"]} class="booking-catalog">
      <RitmicaWeb.Disclosure.section :if={@content["blocks"]["services"]} class="booking-disclosure">
        <:title>{copy(@locale, "Услуги", "Services")}</:title>
        <ul><li :for={service <- block_entries(@catalog, @content, "services", :service)}>{if(@locale == "en", do: text(service[:public_name_en]) || service.name, else: service.name)}</li></ul>
      </RitmicaWeb.Disclosure.section>
      <RitmicaWeb.Disclosure.section :if={@content["blocks"]["team"]} class="booking-disclosure">
        <:title>{copy(@locale, "Команда", "Team")}</:title>
        <ul><li :for={person <- block_entries(@catalog, @content, "team", :performer)}>{person.name}</li></ul>
      </RitmicaWeb.Disclosure.section>
    </div>
    """
  end

  defp block_entries(catalog, content, block, field) do
    rows = entries(catalog, field)

    case get_in(content, ["blocks", block, "ids"]) do
      [_ | _] = ids -> Enum.filter(rows, &(&1.id in ids))
      _ -> rows
    end
  end

  defp entries(%{offerings: offers}, field),
    do: offers |> Enum.map(&Map.fetch!(&1, field)) |> Enum.uniq_by(& &1.id)

  defp entries(_, _), do: []

  attr(:content, :map, required: true)
  attr(:name, :string, required: true)

  attr(:locale, :string, default: "ru")
  attr(:branches, :list, default: [])
  attr(:interactive, :boolean, default: false)
  attr(:media, :string, default: nil)

  defp brand(assigns) do
    theme = assigns.content["theme"]

    assigns =
      assign(assigns,
        logo: logo_source(theme, assigns.media),
        contact_links: Ritmica.Publication.ContactLinks.contact_links(theme)
      )

    ~H"""
    <header class="booking-brand">
      <img :if={@logo} class="booking-logo" src={@logo} width="48" height="48" alt="" />
      <h1 :if={!@interactive}>{name(@content, @name)}</h1>
      <h1 :if={@interactive}><button type="button" class="booking-brand-name" data-booking-about aria-haspopup="dialog">{name(@content, @name)}</button></h1>
      <dialog :if={@interactive} class="booking-dialog" data-booking-about-dialog aria-labelledby="booking-about-title">
        <div class="booking-dialog-heading">
          <h2 id="booking-about-title">{copy(@locale, "О студии", "About the studio")}</h2>
          <form method="dialog"><button class="ritmica-dialog-close" aria-label={copy(@locale, "Закрыть", "Close")} autofocus></button></form>
        </div>
        <p class="booking-studio-name">{name(@content, @name)}</p>
        <p :if={text(@content["theme"]["description"])}>{text(@content["theme"]["description"])}</p>
        <p :if={text(@content["theme"]["contacts"])}>{text(@content["theme"]["contacts"])}</p>
        <ul :if={@contact_links != []} class="booking-contact-links">
          <li :for={{label, href} <- @contact_links}>
            <a href={href} target={if String.starts_with?(href, "https://"), do: "_blank"} rel="noopener noreferrer">{label}</a>
          </li>
        </ul>
        <ul :if={@branches != []}>
          <li :for={branch <- @branches} id={"booking-about-location-#{branch.id}"}>
            {branch.name}
            <p :if={branch.address}>{branch.address}</p>
            <div :if={Map.get(branch, :description)}>{Phoenix.HTML.raw(RitmicaWeb.StaffDescription.html(branch.description))}</div>
            <p :for={field <- [:landmarks, :directions]} :if={Map.get(branch, field)}>{Map.get(branch, field)}</p>
            <a :if={map_link(branch)} class="booking-text-link" href={map_link(branch)} target="_blank" rel="noopener noreferrer">{copy(@locale, "На карте", "View on map")}</a>
            <img :for={photo <- Map.get(branch, :media) || []} src={photo["data"]} loading="lazy"
              data-photo-thumb={photo["thumb"]} data-photo-large={photo["large"]}
              data-location-photo={if photo["purpose"] == "directions", do: "directions", else: "gallery"}
              class="booking-location-photo" alt={if photo["purpose"] == "directions", do: copy(@locale, "Как пройти", "Directions"), else: branch.name} />
          </li>
        </ul>
      </dialog>
    </header>
    """
  end

  defp map_link(branch) do
    cond do
      Ritmica.Organizations.LocationDetails.map_provider(Map.get(branch, :map_url)) ->
        branch.map_url

      branch.address ->
        "https://yandex.ru/maps/?" <> URI.encode_query(%{text: branch.address})

      true ->
        nil
    end
  end

  attr(:content, :map, required: true)

  attr(:locale, :string, default: "ru")

  defp signature(assigns) do
    ~H"""
    <footer :if={@content["branding"]} class="booking-footer">
      <span>{copy(@locale, "В партнерстве с", "In partnership with")}</span>
      <a href={signature_url(@content)} target="_blank" rel="noopener">
        <img src="/work-assets/brand/ritmica-badge-gray.svg" width="82" height="20" alt="Ritmica" />
      </a>
    </footer>
    """
  end

  def color(value),
    do: hex_color(value) || Ritmica.Publication.Branding.default_color("button_color")

  defp accent_style(value), do: color_style("accent", color(value))

  defp color_style(token, color) do
    "--booking-#{token}:#{color};--booking-#{token}-ink:#{accent_ink(color)}"
  end

  def accent_ink("#" <> hex) do
    {:ok, <<red, green, blue>>} = Base.decode16(hex, case: :mixed)
    luminance = 0.2126 * channel(red) + 0.7152 * channel(green) + 0.0722 * channel(blue)
    if luminance > 0.179, do: "#000", else: "#fff"
  end

  def localized_form(form, lang) do
    content = language_settings(form.catalog, form.content)
    catalog = localized_catalog(form.catalog, content, lang)
    %{form | catalog: catalog, content: content}
  end

  defp language_settings(%{booking_english: enabled}, content) when is_boolean(enabled),
    do: Map.merge(content, %{"bilingual" => enabled, "locale" => "ru"})

  defp language_settings(_, content), do: content

  def localized_catalog(catalog, content, lang) do
    english = locale(lang, language_settings(catalog, content)) == "en"

    offers =
      for offer <- catalog.offerings do
        Enum.reduce([:branch, :service, :category, :performer], offer, fn key, row ->
          Map.update!(row, key, &localized_item(&1, english))
        end)
      end

    catalog
    |> localized_item(english)
    |> Map.delete(:booking_english)
    |> Map.put(:offerings, offers)
  end

  def localized_item(nil, _), do: nil

  def localized_item(item, english) do
    en = if english, do: get_in(item, [:translations, "en"]) || %{}, else: %{}
    base = Map.delete(item, :translations)

    translated =
      Enum.reduce(
        ~w(name address landmarks directions description position specialization preparation public_name public_description public_description_html)a,
        base,
        fn field, acc ->
          value = text(en[Atom.to_string(field)])

          if value && Map.has_key?(item, field) &&
               (field not in [:address, :directions, :landmarks] || item[field] != nil),
             do: Map.put(acc, field, value),
             else: acc
        end
      )

    if Map.has_key?(item, :public_name_en) do
      name = if english, do: text(en["public_name"]) || text(item.public_name_en)
      translated = %{translated | public_name: name || item.public_name, public_name_en: name}

      if english && text(en["public_description_html"]),
        do: %{translated | public_description: translated.public_description_html},
        else: translated
    else
      translated
    end
  end

  def locale(value, %{"bilingual" => true}) when value in ~w(ru en), do: value
  def locale(value, content) when map_size(content) == 0 and value in ~w(ru en), do: value
  def locale(_, %{"locale" => "en"}), do: "en"
  def locale(_, _), do: "ru"

  defp copy("en", _, english), do: english
  defp copy(_, russian, _), do: russian

  defp channel(component) do
    value = component / 255
    if value <= 0.04045, do: value / 12.92, else: :math.pow((value + 0.055) / 1.055, 2.4)
  end

  def logo_source(theme, media) do
    id = get_in(theme, ["media", "logo", "id"])

    case {media, Ecto.UUID.cast(id)} do
      {base, {:ok, id}} when is_binary(base) -> "#{base}/#{id}/480"
      _ -> logo(theme["logo"])
    end
  end

  def logo(value) when is_binary(value) and byte_size(value) <= 19_000 do
    if Regex.match?(~r/\Adata:image\/(?:png|jpeg|webp);base64,[A-Za-z0-9+\/=]+\z/, value),
      do: value
  end

  def logo(_), do: nil

  defp name(content, fallback), do: text(content["theme"]["name"]) || fallback
  defp text(value) when is_binary(value), do: if(String.trim(value) != "", do: value)
  defp text(_), do: nil

  defp browser_first_step(%{form_type: "classic"} = form, _) do
    selection = form[:preselection] || %{}

    cond do
      is_nil(selection["service_id"]) and is_nil(selection["performer_id"]) -> "classic"
      not branch_selected?(form, selection) -> "branch"
      selection["service_id"] && selection["performer_id"] -> "availability"
      selection["service_id"] -> "performer"
      true -> "service"
    end
  end

  defp browser_first_step(
         %{form_type: "custom", content: %{"conditional" => %{} = settings}} = form,
         mode
       ) do
    selection = form[:preselection] || %{}

    case {settings["kind"], mode, selection["session_id"]} do
      {"mixed", mode, nil} when mode != "groups" -> "booking-kind"
      {"mixed", _, _} -> group_first_step(form, selection)
      {"group", _, _} -> group_first_step(form, selection)
      _ -> individual_first_step(form, selection)
    end
  end

  defp browser_first_step(form, _), do: first_step(form.content, form.catalog, form.groups).step

  defp group_first_step(form, selection) do
    if selection["branch_id"] || length(form[:group_branch_ids] || []) == 1,
      do: "availability",
      else: "branch"
  end

  defp individual_first_step(form, selection) do
    scenario = form.content["individual"] || %{}

    order =
      if scenario["format"] == "short",
        do: ~w(service performer time),
        else: scenario["order"] || []

    selected? = fn
      "performer" -> selection["performer_id"] != nil or scenario["performer_mode"] == "auto_any"
      "service" -> selection["service_id"] != nil
      "time" -> selection["starts_at"] != nil
    end

    cond do
      not branch_selected?(form, selection) ->
        "branch"

      selection["starts_at"] ->
        "availability"

      scenario["format"] == "menu" ->
        "menu"

      true ->
        case Enum.find(order, &(not selected?.(&1))) do
          step when step in ["service", "performer"] -> step
          _ -> "availability"
        end
    end
  end

  defp branch_selected?(form, selection) do
    selection["branch_id"] != nil or
      form.catalog.offerings
      |> Enum.filter(fn offer ->
        Enum.all?([service_id: :service, performer_id: :performer], fn {key, field} ->
          value = selection[to_string(key)]
          is_nil(value) or Map.fetch!(offer, field).id == value
        end)
      end)
      |> Enum.map(& &1.branch.id)
      |> Enum.uniq()
      |> length() == 1
  end

  defp first_step(%{"form_type" => "classic"}, catalog, _) do
    choices =
      if catalog && catalog.offerings != [] do
        [{"Выбрать специалиста", nil, "●"}, {"Выбрать услугу", nil, "≡"}]
      else
        []
      end

    %{step: "classic", title: "С чего начать?", choices: choices}
  end

  defp first_step(content, catalog, groups) do
    offers = (catalog && catalog.offerings) || []
    scenario = List.first(content["paths"])
    settings = content["blocks"]["booking"] || %{}
    service = preselected(offers, scenario, :service, settings["service_id"])
    performer = preselected(offers, scenario, :performer, settings["performer_id"])

    matching =
      Enum.filter(offers, fn offer ->
        (!service || offer.service.id == service.id) &&
          (!performer || offer.performer.id == performer.id)
      end)

    case entries(%{offerings: matching}, :branch) do
      [branch] ->
        branch_offers = Enum.filter(offers, &(&1.branch.id == branch.id))
        branch_step(scenario, branch, branch_offers, service, performer, settings, groups)

      _ ->
        options = for branch <- entries(catalog, :branch), do: {branch.name, branch.address, "⌖"}
        %{step: "branch", title: "Выберите локацию", choices: options}
    end
  end

  defp preselected(offers, "preselected", field, id),
    do: Enum.find(entries(%{offerings: offers}, field), &(&1.id == id))

  defp preselected(_, _, _, _), do: nil

  defp branch_step("time_first", _, _, _, _, _, _),
    do: %{step: "date", title: "Выберите дату", choices: []}

  defp branch_step("free_order", branch, _, _, _, _, _) do
    %{
      step: "menu",
      title: branch.name,
      choices: [
        {"Услуга", nil, "≡"},
        {"Специалист", nil, "●"},
        {"Дата и время", nil, "▦"}
      ]
    }
  end

  defp branch_step(scenario, _, offers, service, performer, settings, groups) do
    cond do
      scenario == "group_schedule" && groups ->
        service_step(offers, performer, true)

      (scenario == "performer_first" || service) && !performer ->
        offers = Enum.filter(offers, &(!service || &1.service.id == service.id))

        options =
          for person <- entries(%{offerings: offers}, :performer), do: {person.name, nil, "●"}

        options =
          if settings["specific"], do: options, else: [{"Любой специалист", nil, "○"} | options]

        %{step: "performer", title: "Выберите специалиста", choices: options}

      service && performer ->
        %{step: "availability", title: "Выберите время", choices: []}

      true ->
        service_step(offers, performer, false)
    end
  end

  defp service_step(offers, performer, groups) do
    offers = Enum.filter(offers, &(!performer || &1.performer.id == performer.id))

    choices =
      for service <- entries(%{offerings: offers}, :service) do
        related = Enum.filter(offers, &(&1.service.id == service.id))
        low = Enum.min_by(related, & &1.price_minor)
        prefix = if Enum.all?(related, &(&1.price_minor == low.price_minor)), do: "", else: "от "
        price = prefix <> RitmicaWeb.AdminFields.booking_price(low.price_minor, low.currency)
        detail = if groups, do: price, else: "#{service.duration_minutes} мин, #{price}"
        {service.name, detail, "≡"}
      end

    %{
      step: "service",
      title: if(groups, do: "Выберите занятие", else: "Выберите услугу"),
      choices: choices
    }
  end

  defp signature_url(content) do
    get_in(content, ["signature", :url]) ||
      Application.get_env(:ritmica, :branding_url, "https://ritmica.local")
  end
end
