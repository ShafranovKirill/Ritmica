defmodule RitmicaWeb.PublicPage do
  @moduledoc false
  use Phoenix.Component

  attr(:form, :map, required: true)
  attr(:api, :string, required: true)
  attr(:mode, :string, required: true)

  def document(assigns) do
    ~H"""
    <!DOCTYPE html>
    <html lang="ru">
      <head>
        <meta charset="utf-8" />
        <meta name="viewport" content="width=device-width, initial-scale=1" />
        <title>{name(@form.content, @form.catalog.name)} · Онлайн-запись</title>
        <link rel="icon" type="image/svg+xml" href="/work-assets/brand/ritmica-icon.svg" />
        <link rel="stylesheet" href="/work-assets/public-booking.css" />
        <script src="/work-assets/public-booking.js" defer></script>
      </head>
      <body class={if @mode == "page", do: "booking-body", else: "booking-body booking-embedded"}>
        <main class="booking-page" style={"--booking-accent: #{color(@form.content["theme"]["color"])}"}>
          <.brand content={@form.content} name={@form.catalog.name} />
          <.catalog_sections content={@form.content} catalog={@form.catalog} />
          <div id="public-booking" data-mode={@mode} data-api={@api} data-config={Jason.encode!(@form)}>
            <noscript>Для записи включите JavaScript в браузере.</noscript>
            <p data-booking-status role="status" aria-live="polite"></p>
            <div data-booking-stage></div>
          </div>
          <.signature content={@form.content} />
        </main>
      </body>
    </html>
    """
  end

  attr(:payment, :map, required: true)

  def payment_status(assigns) do
    ~H"""
    <!DOCTYPE html>
    <html lang="ru">
      <head>
        <meta charset="utf-8" />
        <meta name="viewport" content="width=device-width, initial-scale=1" />
        <title>Статус оплаты · Ritmica</title>
        <link rel="stylesheet" href="/work-assets/public-booking.css" />
      </head>
      <body class="booking-body">
        <main class="booking-page">
          <section class="booking-stage">
            <h1>{status_heading(@payment)}</h1>
            <p>{RitmicaWeb.AdminFields.booking_price(@payment.amount_minor, @payment.currency)}</p>
            <p :if={@payment.status == :succeeded && is_list(@payment.booking_ids) && @payment.booking_ids != []}>
              Номера записей: {Enum.join(@payment.booking_ids, ", ")}
            </p>
            <p :if={@payment.status in [:pending, :reconciling, :review]}>
              После подтверждения провайдером здесь появится результат оплаты.
            </p>
            <div class="booking-actions">
              <a :if={@payment.checkout_url} class="booking-button booking-primary" href={@payment.checkout_url} rel="noreferrer">Перейти к оплате</a>
              <a :if={@payment.status not in [:succeeded, :canceled]} class="booking-button" href={"/payments/status/#{@payment.payment_reference}"}>Обновить состояние</a>
            </div>
          </section>
        </main>
      </body>
    </html>
    """
  end

  defp status_heading(%{status: :succeeded, booking_ids: [_ | _]}), do: "Запись подтверждена"
  defp status_heading(%{status: :succeeded}), do: "Оплата подтверждена"
  defp status_heading(%{status: :released}), do: "Срок резерва истёк"
  defp status_heading(%{status: :canceled}), do: "Оплата отменена"

  defp status_heading(%{status: :refund_due, refund_status: :succeeded}),
    do: "Поздняя оплата возвращена"

  defp status_heading(%{status: :refund_due}), do: "Поздняя оплата отправлена на возврат"
  defp status_heading(_), do: "Ожидаем подтверждения оплаты"

  attr(:content, :map, required: true)
  attr(:name, :string, required: true)
  attr(:catalog, :map, default: nil)

  def preview(assigns) do
    ~H"""
    <section class="booking-page booking-page-preview" style={"--booking-accent: #{color(@content["theme"]["color"])}"}>
      <.brand content={@content} name={@name} />
      <.catalog_sections content={@content} catalog={@catalog} />
      <div class="booking-stage">
        <h2>{if List.first(@content["paths"]) == "group_schedule", do: "Расписание занятий", else: "Выберите филиал"}</h2>
        <div :for={branch <- preview_branches(@catalog)} class="booking-choice">
          <span class="booking-choice-icon" aria-hidden="true">⌖</span>
          <span><strong>{branch.name}</strong><small>{branch.address}</small></span>
          <span aria-hidden="true">›</span>
        </div>
        <p :if={preview_branches(@catalog) == []} class="booking-muted">В публичном каталоге пока нет услуг.</p>
      </div>
      <.signature content={@content} />
    </section>
    """
  end

  attr(:content, :map, required: true)
  attr(:catalog, :map, default: nil)

  defp catalog_sections(assigns) do
    ~H"""
    <div :if={@content["blocks"]["services"] || @content["blocks"]["team"]} class="booking-catalog">
      <details :if={@content["blocks"]["services"]}>
        <summary>Услуги</summary>
        <ul><li :for={service <- block_entries(@catalog, @content, "services", :service)}>{service.name}</li></ul>
      </details>
      <details :if={@content["blocks"]["team"]}>
        <summary>Команда</summary>
        <ul><li :for={person <- block_entries(@catalog, @content, "team", :performer)}>{person.name}</li></ul>
      </details>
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

  defp brand(assigns) do
    ~H"""
    <header class="booking-brand">
      <img :if={logo(@content["theme"]["logo"])} class="booking-logo" src={logo(@content["theme"]["logo"])} alt="" />
      <div :if={!logo(@content["theme"]["logo"])} class="booking-monogram" aria-hidden="true">
        {String.first(name(@content, @name))}
      </div>
      <div>
        <h1>{name(@content, @name)}</h1>
        <p :if={text(@content["theme"]["description"])}>{text(@content["theme"]["description"])}</p>
        <p :if={text(@content["theme"]["contacts"])} class="booking-muted">{text(@content["theme"]["contacts"])}</p>
      </div>
    </header>
    """
  end

  attr(:content, :map, required: true)

  defp signature(assigns) do
    ~H"""
    <footer :if={@content["branding"]} class="booking-footer">
      <a href={signature_url(@content)} target="_blank" rel="noopener">Сделано с помощью Ritmica</a>
    </footer>
    """
  end

  def color(value) when is_binary(value) do
    if Regex.match?(~r/\A#[0-9a-fA-F]{6}\z/, value), do: value, else: "#593f70"
  end

  def color(_), do: "#593f70"

  def logo(value) when is_binary(value) and byte_size(value) <= 19_000 do
    if Regex.match?(~r/\Adata:image\/(?:png|jpeg|webp);base64,[A-Za-z0-9+\/=]+\z/, value),
      do: value
  end

  def logo(_), do: nil

  defp name(content, fallback), do: text(content["theme"]["name"]) || fallback
  defp text(value) when is_binary(value), do: if(String.trim(value) != "", do: value)
  defp text(_), do: nil

  defp preview_branches(%{offerings: offerings}),
    do: Enum.uniq_by(Enum.map(offerings, & &1.branch), & &1.id)

  defp preview_branches(_), do: []

  defp signature_url(content) do
    get_in(content, ["signature", :url]) ||
      Application.get_env(:ritmica, :branding_url, "https://ritmica.local")
  end
end
