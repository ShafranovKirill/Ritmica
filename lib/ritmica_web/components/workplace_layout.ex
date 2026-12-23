defmodule RitmicaWeb.WorkplaceLayout do
  @moduledoc false
  use Gettext, backend: Ritmica.Gettext
  use Phoenix.Component

  def root(assigns) do
    ~H"""
    <!doctype html>
    <html lang={Ritmica.Gettext.locale()}>
      <head>
        <meta charset="utf-8" />
        <meta name="viewport" content="width=device-width, initial-scale=1" />
        <meta name="csrf-token" content={Plug.CSRFProtection.get_csrf_token()} />
        <meta :if={Ritmica.Gettext.locale() == "en"} name="workplace-messages" content={Jason.encode!(RitmicaWeb.BrowserTranslations.messages())} />
        <title>{gettext("Панель управления — Ritmica")}</title>
        <script src="/work-assets/vendor/theme.js"></script>
        <script src="/work-assets/workplace/loading-bootstrap.js"></script>
        <link rel="icon" type="image/svg+xml" href="/work-assets/brand/ritmica-graphite.svg" />
        <link rel="stylesheet" href="/work-assets/workplace.css" />
        <link rel="stylesheet" href="/work-assets/staff_profile.css" />
        <link rel="stylesheet" href="/work-assets/work_schedule.css" />
        <link rel="stylesheet" href="/work-assets/public-booking.css" />
        <RitmicaWeb.WorkplaceControls.focus_assets />
        <script defer src="/work-assets/phoenix.min.js"></script>
        <script defer src="/work-assets/phoenix_live_view.min.js"></script>
        <link rel="stylesheet" href="/work-assets/vendor/event-calendar/event-calendar.min.css" />
        <script defer src="/work-assets/vendor/event-calendar/event-calendar.min.js"></script>
        <script type="module" src="/work-assets/workplace.js"></script>
        <RitmicaWeb.WorkplaceControls.toast_assets />
      </head>
      <body data-ritmica-focus-scope><RitmicaWeb.WorkplaceControls.validation_template /><RitmicaWeb.Loading.navigation />{@inner_content}</body>
    </html>
    """
  end

  def sign_in(assigns) do
    ~H"""
    <.account_page prefix={@prefix} back={if @recovery, do: @prefix <> (if @challenge, do: "/password", else: "/sign-in")}>
      <.invitation :if={@invitation} invitation={@invitation} authenticated={false} />
      <section class="ritmica-login-panel">
        <h1>{cond do
          @registration -> gettext("Регистрация сотрудника")
          @recovery && @verified -> gettext("Новый пароль")
          @recovery && @challenge -> gettext("Введите код подтверждения")
          @recovery -> gettext("Восстановление пароля")
          @prefix == "/admin" -> gettext("Вход администратора платформы")
          true -> gettext("Вход в панель управления")
        end}</h1>
        <p :if={@recovery && !@challenge} class="work-subtitle">{if @registration, do: gettext("Отправим код на почту из приглашения"), else: gettext("Отправим код подтверждения на указанный телефон или почту")}</p>
        <RitmicaWeb.WorkplaceControls.toast :if={@message && !@error?}>{@message}</RitmicaWeb.WorkplaceControls.toast>
        <RitmicaWeb.WorkplaceControls.field_error :if={@message && @error?}>{@message}</RitmicaWeb.WorkplaceControls.field_error>
        <form :if={!@recovery} method="post" action={@prefix <> "/sign-in"} class="work-stack">
          <input type="hidden" name="_csrf_token" value={Plug.CSRFProtection.get_csrf_token()} />
          <SaladUI.Label.label class="work-field">{gettext("Почта")}<SaladUI.Input.input name="email" type="email" autocomplete="username" required /></SaladUI.Label.label>
          <SaladUI.Label.label class="work-field">{gettext("Пароль")}<SaladUI.Input.input id="work-password" name="password" type="password" autocomplete="current-password" required /></SaladUI.Label.label>
          <div class="ritmica-login-options"><SaladUI.Label.label><SaladUI.Checkbox.checkbox data-show-password /> {gettext("Показать пароль")}</SaladUI.Label.label><a href={@prefix <> "/password"}>{gettext("Не помню пароль")}</a></div>
          <SaladUI.Button.button class="work-button work-primary">{gettext("Войти")}</SaladUI.Button.button>
        </form>
        <form :if={@recovery && @challenge && !@verified} method="post" action={@prefix <> "/confirm-code"} class="work-stack">
          <input type="hidden" name="_csrf_token" value={Plug.CSRFProtection.get_csrf_token()} />
          <SaladUI.Label.label class="work-field">{gettext("Код подтверждения")}<RitmicaWeb.WorkplaceControls.otp name="code" /></SaladUI.Label.label>
          <SaladUI.Button.button class="work-button work-primary">{gettext("Далее")}</SaladUI.Button.button>
        </form>
        <form :if={@recovery && @verified} method="post" action={@prefix <> "/verify"} class="work-stack">
          <input type="hidden" name="_csrf_token" value={Plug.CSRFProtection.get_csrf_token()} />
          <SaladUI.Label.label class="work-field">{gettext("Новый пароль (минимум 12 символов)")}<SaladUI.Input.input id="work-password" type="password" name="password" autocomplete="new-password" minlength="12" required /></SaladUI.Label.label>
          <SaladUI.Label.label><SaladUI.Checkbox.checkbox data-show-password /> {gettext("Показать пароль")}</SaladUI.Label.label>
          <SaladUI.Button.button class="work-button work-primary">{gettext("Сохранить пароль и войти")}</SaladUI.Button.button>
        </form>
        <a :if={@recovery && @challenge && !@verified} href={@prefix <> "/password"}>{gettext("Запросить новый код")}</a>
        <.email_form :if={@recovery && !@challenge} prefix={@prefix} registration={@registration} />
      </section>
    </.account_page>
    """
  end

  def initial_password(assigns) do
    ~H"""
    <.account_page>
      <section class="ritmica-login-panel">
        <h1>{gettext("Сменить начальный пароль?")}</h1>
        <p>{gettext("Вы можете задать свой пароль или продолжить с паролем, который вам выдали.")}</p>
        <RitmicaWeb.WorkplaceControls.field_error :if={@message}>{@message}</RitmicaWeb.WorkplaceControls.field_error>
        <form method="post" action="/panel/initial-password" class="work-stack">
          <input type="hidden" name="_csrf_token" value={Plug.CSRFProtection.get_csrf_token()} />
          <SaladUI.Label.label class="work-field">{gettext("Новый пароль (минимум 12 символов)")}<SaladUI.Input.input id="work-password" type="password" name="password" minlength="12" autocomplete="new-password" required /></SaladUI.Label.label>
          <SaladUI.Label.label><SaladUI.Checkbox.checkbox data-show-password /> {gettext("Показать пароль")}</SaladUI.Label.label>
          <SaladUI.Button.button class="work-button work-primary">{gettext("Сменить пароль")}</SaladUI.Button.button>
        </form>
        <form method="post" action="/panel/initial-password">
          <input type="hidden" name="_csrf_token" value={Plug.CSRFProtection.get_csrf_token()} />
          <SaladUI.Button.button name="choice" value="skip" class="work-button work-outline">{gettext("Оставить текущий пароль")}</SaladUI.Button.button>
        </form>
      </section>
    </.account_page>
    """
  end

  def invitation_result(assigns) do
    ~H"""
    <.account_page>
      <.invitation invitation={@invitation} authenticated={true} />
      <a class="work-button work-outline" href="/panel">{gettext("В панель управления")}</a>
    </.account_page>
    """
  end

  attr(:invitation, :any, required: true)
  attr(:authenticated, :boolean, required: true)

  def invitation(assigns) do
    ~H"""
    <SaladUI.Card.card class="work-card work-invitation" aria-label={gettext("Рабочее приглашение")} role="region">
      <h2>{gettext("Приглашение")}</h2>
      <%= case @invitation do %>
        <% {:ok, invite} -> %>
          <p class="work-invitation-org">{invite.org}</p>
          <div class="work-invitation-details">
            <SaladUI.Badge.badge variant="secondary" class="work-badge">{invite[:role_name] || role_label(invite.role)}</SaladUI.Badge.badge>
            <span>{if invite.branches == [], do: gettext("Все локации"), else: Enum.join(invite.branches, ", ")}</span>
          </div>
          <form :if={@authenticated} method="post" action="/panel/invitation">
            <input type="hidden" name="_csrf_token" value={Plug.CSRFProtection.get_csrf_token()} />
            <SaladUI.Button.button class="work-button work-primary">
              {if invite.state == :accepted, do: gettext("Открыть кабинет"), else: gettext("Принять приглашение")}
            </SaladUI.Button.button>
          </form>
        <% {:error, reason} -> %>
          <p class="work-alert work-alert-error" role="alert">{invitation_error(reason)}</p>
          <form :if={@authenticated && reason == :wrong_account} method="post" action="/panel/sign-out" data-work-signout>
            <input type="hidden" name="_csrf_token" value={Plug.CSRFProtection.get_csrf_token()} />
            <SaladUI.Button.button class="work-button work-primary">{gettext("Сменить аккаунт")}</SaladUI.Button.button>
          </form>
      <% end %>
      <form method="post" action="/panel/invitation/dismiss" class="work-invite-dismiss">
        <input type="hidden" name="_csrf_token" value={Plug.CSRFProtection.get_csrf_token()} />
        <SaladUI.Button.button variant="outline" class="work-button work-outline">{gettext("Скрыть приглашение")}</SaladUI.Button.button>
      </form>
    </SaladUI.Card.card>
    """
  end

  def role_label(:owner), do: gettext("Владелец")
  def role_label(:operator), do: gettext("Администратор платформы")
  def role_label(:reception), do: gettext("Администратор (запись и клиенты)")
  def role_label(:admin), do: gettext("Администратор")
  def role_label(:performer), do: gettext("Исполнитель")

  def role_label(role, policies) when is_binary(role),
    do: Ritmica.Permissions.custom_name(role, policies) || gettext("Пользовательская роль")

  def role_label(role, _policies), do: role_label(role)

  defp invitation_error(:email_verification_required),
    do:
      gettext(
        "Для доступа в другую компанию подтвердите почту через «Не помню пароль», затем откройте приглашение снова."
      )

  defp invitation_error(:wrong_account),
    do: gettext("Приглашение предназначено другому рабочему аккаунту.")

  defp invitation_error(:expired),
    do: gettext("Срок приглашения истёк. Попросите отправить новое.")

  defp invitation_error(:revoked),
    do: gettext("Приглашение отозвано. Обратитесь к пригласившему.")

  defp invitation_error(_), do: gettext("Приглашение недоступно. Обратитесь к пригласившему.")

  slot(:inner_block, required: true)

  attr(:prefix, :string, default: "/panel")

  attr(:back, :string, default: nil)

  defp account_page(assigns) do
    ~H"""
    <!doctype html>
    <html lang={Ritmica.Gettext.locale()}>
      <head>
        <meta charset="utf-8" />
        <meta name="viewport" content="width=device-width, initial-scale=1" />
        <meta name="referrer" content="no-referrer" />
        <title>{gettext("Рабочий вход — Ritmica")}</title>
        <link rel="icon" type="image/svg+xml" href="/work-assets/brand/ritmica-graphite.svg" />
        <link rel="stylesheet" href="/work-assets/workplace.css" />
        <RitmicaWeb.WorkplaceControls.focus_assets />
        <RitmicaWeb.WorkplaceControls.toast_assets />
      </head>
      <body class="work-auth" data-ritmica-focus-scope>
        <RitmicaWeb.WorkplaceControls.validation_template />
        <header class="ritmica-login-header">
          <a class="work-brand" href={@prefix}><img src="/work-assets/brand/ritmica-graphite-wordmark.svg" alt="Ritmica" height="32" /></a>
          <a href={@prefix <> "/register"}>{gettext("Регистрация")}</a>
        </header>
        <script defer src="/work-assets/workplace/show-password.js"></script>
        <div class="ritmica-recovery-body">
        <a :if={@back} class="ritmica-recovery-back" href={@back}><span aria-hidden="true">‹</span> {gettext("Назад")}</a>
        <main class="ritmica-login-main">
          {render_slot(@inner_block)}
        </main>
        </div>
      </body>
    </html>
    """
  end

  attr(:prefix, :string, required: true)

  attr(:registration, :boolean, required: true)

  defp email_form(assigns) do
    ~H"""
    <form method="post" action={@prefix <> "/password"} class="work-stack">
      <input type="hidden" name="_csrf_token" value={Plug.CSRFProtection.get_csrf_token()} />
      <SaladUI.Label.label class="work-field"><span>{if @registration, do: gettext("Почта"), else: gettext("Телефон или почта")}</span><SaladUI.Input.input name="email" type={if @registration, do: "email", else: "text"} autocomplete="username" required /></SaladUI.Label.label>
      <SaladUI.Button.button class="work-button work-primary">{gettext("Получить код")}</SaladUI.Button.button>
    </form>
    """
  end
end
