defmodule RitmicaWeb.WorkplaceLayout do
  @moduledoc false
  use Phoenix.Component

  def root(assigns) do
    ~H"""
    <!doctype html>
    <html lang="ru">
      <head>
        <meta charset="utf-8" />
        <meta name="viewport" content="width=device-width, initial-scale=1" />
        <meta name="csrf-token" content={Plug.CSRFProtection.get_csrf_token()} />
        <title>Рабочий кабинет · Ritmica</title>
        <script src="/work-assets/vendor/theme.js"></script>
        <link rel="icon" type="image/svg+xml" href="/work-assets/brand/ritmica-icon.svg" />
        <link rel="stylesheet" href="/work-assets/workplace.css" />
        <link rel="stylesheet" href="/work-assets/staff_profile.css" />
        <link rel="stylesheet" href="/work-assets/work_schedule.css" />
        <link rel="stylesheet" href="/work-assets/public-booking.css" />
        <script defer src="/work-assets/phoenix.min.js"></script>
        <script defer src="/work-assets/phoenix_live_view.min.js"></script>
        <link rel="stylesheet" href="/work-assets/vendor/event-calendar/event-calendar.min.css" />
        <script defer src="/work-assets/vendor/event-calendar/event-calendar.min.js"></script>
        <script type="module" src="/work-assets/workplace.js"></script>
      </head>
      <body>{@inner_content}</body>
    </html>
    """
  end

  def sign_in(assigns) do
    ~H"""
    <.account_page>
      <.invitation :if={@invitation} invitation={@invitation} authenticated={false} />
      <section class="work-card work-auth-card">
        <h1>{if @prefix == "/operator", do: "Вход оператора", else: "Вход в рабочий кабинет"}</h1>
        <p :if={!@challenge} class="work-subtitle">Введите рабочий email. На него придёт одноразовый код.</p>
        <p :if={@message} class={["work-alert", @error? && "work-alert-error"]} role={if @error?, do: "alert", else: "status"}>{@message}</p>
        <form :if={@challenge} method="post" action={@prefix <> "/verify"} class="work-stack">
          <input type="hidden" name="_csrf_token" value={Plug.CSRFProtection.get_csrf_token()} />
          <label class="work-field">
            <span>Одноразовый код</span>
            <input name="code" inputmode="numeric" autocomplete="one-time-code" minlength="6" maxlength="6" pattern="[0-9]{6}" required autofocus />
          </label>
          <SaladUI.Button.button class="work-button work-primary">Войти</SaladUI.Button.button>
        </form>
        <details :if={@challenge} class="work-resend">
          <summary>Запросить новый код</summary>
          <.email_form prefix={@prefix} />
        </details>
        <.email_form :if={!@challenge} prefix={@prefix} />
      </section>
    </.account_page>
    """
  end

  def invitation_result(assigns) do
    ~H"""
    <.account_page>
      <.invitation invitation={@invitation} authenticated={true} />
      <a class="work-inline-link" href="/admin">К организациям</a>
    </.account_page>
    """
  end

  attr(:invitation, :any, required: true)
  attr(:authenticated, :boolean, required: true)

  def invitation(assigns) do
    ~H"""
    <section class="work-card work-invitation" aria-label="Рабочее приглашение">
      <h2>Приглашение</h2>
      <%= case @invitation do %>
        <% {:ok, invite} -> %>
          <p class="work-invitation-org">{invite.org}</p>
          <div class="work-invitation-details">
            <span class="work-badge">{role_label(invite.role)}</span>
            <span>{if invite.branches == [], do: "Все филиалы", else: Enum.join(invite.branches, ", ")}</span>
          </div>
          <a :if={@authenticated && invite.state == :accepted} class="work-button work-primary" href={"/admin/organizations/#{invite.id}"}>Открыть кабинет</a>
          <form :if={@authenticated && invite.state == :pending} method="post" action="/admin/invitation">
            <input type="hidden" name="_csrf_token" value={Plug.CSRFProtection.get_csrf_token()} />
            <input type="hidden" name="invite" value="" />
            <SaladUI.Button.button class="work-button work-primary">Принять приглашение</SaladUI.Button.button>
          </form>
        <% {:error, reason} -> %>
          <p class="work-alert work-alert-error" role="alert">{invitation_error(reason)}</p>
          <form :if={@authenticated && reason == :wrong_account} method="post" action="/admin/sign-out" data-work-signout>
            <input type="hidden" name="_csrf_token" value={Plug.CSRFProtection.get_csrf_token()} />
            <SaladUI.Button.button class="work-button work-primary">Сменить аккаунт</SaladUI.Button.button>
          </form>
      <% end %>
      <form method="post" action="/admin/invitation/dismiss" class="work-invite-dismiss">
        <input type="hidden" name="_csrf_token" value={Plug.CSRFProtection.get_csrf_token()} />
        <SaladUI.Button.button variant="outline" class="work-button work-outline">Скрыть приглашение</SaladUI.Button.button>
      </form>
    </section>
    """
  end

  def role_label(:owner), do: "Владелец"
  def role_label(:admin), do: "Администратор"
  def role_label(:performer), do: "Исполнитель"

  defp invitation_error(:wrong_account),
    do: "Приглашение предназначено другому рабочему аккаунту."

  defp invitation_error(:expired), do: "Срок приглашения истёк. Попросите отправить новое."
  defp invitation_error(:revoked), do: "Приглашение отозвано. Обратитесь к пригласившему."
  defp invitation_error(_), do: "Приглашение недоступно. Обратитесь к пригласившему."

  slot(:inner_block, required: true)

  defp account_page(assigns) do
    ~H"""
    <!doctype html>
    <html lang="ru">
      <head>
        <meta charset="utf-8" />
        <meta name="viewport" content="width=device-width, initial-scale=1" />
        <meta name="referrer" content="no-referrer" />
        <title>Рабочий вход · Ritmica</title>
        <link rel="icon" type="image/svg+xml" href="/work-assets/brand/ritmica-icon.svg" />
        <link rel="stylesheet" href="/work-assets/workplace.css" />
      </head>
      <body class="work-auth">
        <main class="work-auth-main">
          <a class="work-brand" href="/admin"><img src="/work-assets/brand/ritmica.svg" alt="Ritmica" height="32" /></a>
          {render_slot(@inner_block)}
        </main>
      </body>
    </html>
    """
  end

  attr(:prefix, :string, required: true)

  defp email_form(assigns) do
    ~H"""
    <form method="post" action={@prefix <> "/sign-in"} class="work-stack">
      <input type="hidden" name="_csrf_token" value={Plug.CSRFProtection.get_csrf_token()} />
      <label class="work-field"><span>Рабочий email</span><input name="email" type="email" autocomplete="email" required /></label>
      <SaladUI.Button.button class="work-button work-primary">Отправить код</SaladUI.Button.button>
    </form>
    """
  end
end
