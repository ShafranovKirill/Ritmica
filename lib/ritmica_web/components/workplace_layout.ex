defmodule RitmicaWeb.WorkplaceLayout do
  @moduledoc false
  use Gettext, backend: Ritmica.Gettext
  use Phoenix.Component

  @sprite_path Path.expand("../../../priv/static/vendor/lucide.svg", __DIR__)
  @external_resource @sprite_path
  @sprite_html @sprite_path
               |> File.read!()
               |> String.replace(
                 "<svg ",
                 "<svg aria-hidden=\"true\" focusable=\"false\" width=\"0\" height=\"0\" style=\"position:absolute;overflow:hidden\" "
               )
               |> String.replace("<symbol id=\"", "<symbol id=\"ritmica-icon-")

  @borders_css_path Path.expand("../../../priv/static/control-borders.css", __DIR__)
  @theme_css_path Path.expand("../../../priv/static/workplace/theme.css", __DIR__)
  @startup_css_path Path.expand("../../../priv/static/workplace/shell-startup.css", __DIR__)
  @theme_js_path Path.expand("../../../priv/static/vendor/theme.js", __DIR__)
  @bootstrap_js_path Path.expand("../../../priv/static/workplace/loading-bootstrap.js", __DIR__)
  @external_resource @borders_css_path
  @external_resource @theme_css_path
  @external_resource @startup_css_path
  @external_resource @theme_js_path
  @external_resource @bootstrap_js_path
  @critical_assets "<style>" <>
                     File.read!(@borders_css_path) <>
                     File.read!(@theme_css_path) <>
                     File.read!(@startup_css_path) <>
                     "</style><script>" <>
                     File.read!(@theme_js_path) <>
                     File.read!(@bootstrap_js_path) <> "</script>"

  # This subset follows the main cascade and is also loaded by workplace.css.
  @shell_styles ~w(
    workplace/salad-utilities.css workplace/status-colors.css workplace/base.css
    workplace/disclosure.css workplace/shell.css workplace/journal-workspace.css
    workplace/sidebar.css workplace/branch-panel.css workplace/filter-bar.css workplace/compact-lists.css
    workplace/text-links.css
  )

  # Preserve cascade order. Only the panel waits for the additional page styles.
  @styles [
    {"workplace.css", :main},
    {"staff_profile.css", :panel},
    {"work_schedule.css", :panel},
    {"public-booking.css", :panel},
    {"workplace/focus-visibility.css", :optional},
    {"vendor/event-calendar/event-calendar.min.css", :panel},
    {"workplace/toast.css", :optional}
  ]
  @panel_styles Enum.count(@styles, fn {_, scope} -> scope == :panel end)

  def root(assigns) do
    assigns =
      assigns
      |> assign(:icon_sprite, Phoenix.HTML.raw(@sprite_html))
      |> assign(:critical_assets, Phoenix.HTML.raw(@critical_assets))
      |> assign(:styles, @styles)
      |> assign(:panel_styles, @panel_styles)
      |> assign(:shell_styles, @shell_styles)

    ~H"""
    <!doctype html>
    <html lang={Ritmica.Gettext.locale()}>
      <head>
        <meta charset="utf-8" />
        <meta name="viewport" content="width=device-width, initial-scale=1" />
        <meta name="csrf-token" content={Plug.CSRFProtection.get_csrf_token()} />
        <meta :if={Ritmica.Gettext.locale() == "en"} name="workplace-messages" content={Jason.encode!(RitmicaWeb.BrowserTranslations.messages())} />
        <title>{gettext("Панель управления — Ritmica")}</title>
        <meta name="workplace-shell-styles" content={length(@shell_styles)} data-panel-styles={@panel_styles} />
        {@critical_assets}
        <script id="work-sidebar-module" type="module" async fetchpriority="high" src="/work-assets/workplace/sidebar.js"></script>
        <link rel="icon" type="image/svg+xml" href="/work-assets/brand/ritmica-graphite.svg" />
        <link :for={style <- @shell_styles} rel="stylesheet" media="print" fetchpriority="high"
          href={"/work-assets/" <> style} data-workplace-shell-style
          onload="ritmicaStyleSettled(this, true)" onerror="ritmicaStyleSettled(this, false)" />
        <link :for={{style, scope} <- @styles} rel="stylesheet" media="print" fetchpriority="low"
          href={"/work-assets/" <> style} data-workplace-style={scope}
          onload="ritmicaStyleSettled(this, true)" onerror="ritmicaStyleSettled(this, false)" />
        <noscript>
          <link :for={{style, _} <- @styles} rel="stylesheet" href={"/work-assets/" <> style} />
        </noscript>
        <script defer src="/work-assets/workplace/focus-visibility.js"></script>
        <script defer src="/work-assets/phoenix.min.js"></script>
        <script defer src="/work-assets/phoenix_live_view.min.js"></script>
        <script defer src="/work-assets/vendor/event-calendar/event-calendar.min.js"></script>
        <script type="module" src="/work-assets/workplace.js"></script>
        <script type="module" src="/work-assets/workplace/toast.js"></script>
      </head>
      <body data-ritmica-focus-scope>
        <.shell_startup />
        <noscript><span hidden data-sidebar-no-js></span></noscript>
        {@icon_sprite}
        <RitmicaWeb.WorkplaceControls.validation_template />
        <RitmicaWeb.Loading.navigation />
        {@inner_content}
      </body>
    </html>
    """
  end

  defp shell_startup(assigns) do
    ~H"""
    <div id="work-shell-startup" role="status">
      <span class="work-startup-status">{gettext("Загрузка данных")}</span>
      <div class="work-startup-frame" aria-hidden="true">
        <aside class="work-startup-rail">
          <div class="work-startup-brand-shell">
            <span class="work-startup-brand"></span>
            <span class="work-startup-context">
              <i></i><span><b></b><b></b></span><i></i>
            </span>
          </div>
          <div class="work-startup-scroll">
            <div class="work-startup-calendar">
              <div class="work-startup-calendar-header"><b></b></div>
              <div class="work-startup-calendar-days">
                <span :for={_ <- 1..42} class="work-startup-calendar-day"></span>
              </div>
            </div>
            <div class="work-startup-shortcuts">
              <span :for={_ <- 1..4} class="work-startup-shortcut"><i></i><b></b><b></b></span>
            </div>
            <div class="work-startup-rows">
              <div :for={_ <- 1..10} class="work-startup-group">
                <span class="work-startup-row"><i></i><b></b></span>
              </div>
            </div>
          </div>
          <div class="work-startup-footer">
            <div class="work-startup-account"><i></i><b></b><i></i></div>
          </div>
        </aside>
        <div class="work-startup-heading">
          <span class="work-startup-toggle"></span>
          <svg class="work-startup-title" viewBox="0 0 120 34" preserveAspectRatio="none" focusable="false">
            <rect width="120" height="34" rx="8" fill="currentColor" />
          </svg>
          <span class="work-startup-journal-controls">
            <b class="work-startup-journal-staff"></b>
            <b class="work-startup-journal-filters"></b>
            <i class="work-startup-journal-intervals"></i>
          </span>
          <span class="work-startup-action"></span>
          <span class="work-startup-journal-tools"><i></i><i></i><i></i></span>
          <span class="work-startup-tabs"><i></i><i></i></span>
        </div>
      </div>
      <div class="work-startup-error" role="alert">
        <p>{gettext("Не удалось загрузить оформление")}</p>
        <a href="">{gettext("Повторить")}</a>
      </div>
    </div>
    """
  end

  def sign_in(assigns) do
    ~H"""
    <.account_page prefix={@prefix} staff_entry={@prefix == "/panel"} registration={@registration}
      back={if @recovery, do: @prefix <> (if @challenge, do: "/password", else: "/sign-in")}>
      <.invitation :if={@invitation} invitation={@invitation} authenticated={false} />
      <section class="ritmica-login-panel">
        <h1>{cond do
          @registration && @prefix == "/panel" -> gettext("Регистрация по приглашению")
          @registration -> gettext("Регистрация сотрудника")
          @recovery && @verified -> gettext("Новый пароль")
          @recovery && @challenge -> gettext("Введите код подтверждения")
          @recovery -> gettext("Восстановление пароля")
          @prefix == "/admin" -> gettext("Вход администратора платформы")
          true -> gettext("Вход в панель управления")
        end}</h1>
        <p :if={!@recovery && @prefix == "/panel"} class="work-subtitle">
          {gettext("Войдите с рабочей почтой и паролем. Если вы впервые получили приглашение, начните с регистрации.")}
        </p>
        <p :if={@recovery && !@challenge} class="work-subtitle">{cond do
          @registration && @prefix == "/panel" -> gettext("Укажите почту из рабочего приглашения. Мы отправим код подтверждения.")
          @registration -> gettext("Отправим код на почту из приглашения")
          true -> gettext("Отправим код подтверждения на указанный телефон или почту")
        end}</p>
        <RitmicaWeb.WorkplaceControls.toast :if={@message && !@error?}>{@message}</RitmicaWeb.WorkplaceControls.toast>
        <RitmicaWeb.WorkplaceControls.field_error :if={@message && @error?}>{@message}</RitmicaWeb.WorkplaceControls.field_error>
        <form :if={!@recovery} method="post" action={@prefix <> "/sign-in"} class="work-stack">
          <input type="hidden" name="_csrf_token" value={Plug.CSRFProtection.get_csrf_token()} />
          <RitmicaWeb.AdminFields.field label={gettext("Почта")} name="email" type="email" autocomplete="username" required />
          <RitmicaWeb.AdminFields.field label={gettext("Пароль")} id="work-password" name="password" type="password" autocomplete="current-password" required />
          <div class="ritmica-login-options"><SaladUI.Label.label><SaladUI.Checkbox.checkbox data-show-password /> {gettext("Показать пароль")}</SaladUI.Label.label><a href={@prefix <> "/password"}>{gettext("Не помню пароль")}</a></div>
          <RitmicaWeb.WorkplaceControls.button variant="primary">{gettext("Войти")}</RitmicaWeb.WorkplaceControls.button>
        </form>
        <form :if={@recovery && @challenge && !@verified} method="post" action={@prefix <> "/confirm-code"} class="work-stack">
          <input type="hidden" name="_csrf_token" value={Plug.CSRFProtection.get_csrf_token()} />
          <SaladUI.Label.label class="work-field">{gettext("Код подтверждения")}<RitmicaWeb.WorkplaceControls.otp name="code" /></SaladUI.Label.label>
          <RitmicaWeb.WorkplaceControls.button variant="primary">{gettext("Далее")}</RitmicaWeb.WorkplaceControls.button>
        </form>
        <form :if={@recovery && @verified} method="post" action={@prefix <> "/verify"} class="work-stack">
          <input type="hidden" name="_csrf_token" value={Plug.CSRFProtection.get_csrf_token()} />
          <RitmicaWeb.AdminFields.field label={gettext("Новый пароль (минимум 12 символов)")} id="work-password" type="password" name="password" autocomplete="new-password" minlength="12" required />
          <SaladUI.Label.label><SaladUI.Checkbox.checkbox data-show-password /> {gettext("Показать пароль")}</SaladUI.Label.label>
          <RitmicaWeb.WorkplaceControls.button variant="primary">{gettext("Сохранить пароль и войти")}</RitmicaWeb.WorkplaceControls.button>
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
          <RitmicaWeb.AdminFields.field label={gettext("Новый пароль (минимум 12 символов)")} id="work-password" type="password" name="password" minlength="12" autocomplete="new-password" required />
          <SaladUI.Label.label><SaladUI.Checkbox.checkbox data-show-password /> {gettext("Показать пароль")}</SaladUI.Label.label>
          <RitmicaWeb.WorkplaceControls.button variant="primary">{gettext("Сменить пароль")}</RitmicaWeb.WorkplaceControls.button>
        </form>
        <form method="post" action="/panel/initial-password">
          <input type="hidden" name="_csrf_token" value={Plug.CSRFProtection.get_csrf_token()} />
          <RitmicaWeb.WorkplaceControls.button name="choice" value="skip" variant="outline">{gettext("Оставить текущий пароль")}</RitmicaWeb.WorkplaceControls.button>
        </form>
      </section>
    </.account_page>
    """
  end

  def invitation_result(assigns) do
    ~H"""
    <.account_page>
      <.invitation invitation={@invitation} authenticated={true} />
      <RitmicaWeb.WorkplaceControls.action_link variant="outline" href="/panel">{gettext("В панель управления")}</RitmicaWeb.WorkplaceControls.action_link>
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
            <RitmicaWeb.WorkplaceControls.button variant="primary">
              {if invite.state == :accepted, do: gettext("Открыть кабинет"), else: gettext("Принять приглашение")}
            </RitmicaWeb.WorkplaceControls.button>
          </form>
        <% {:error, reason} -> %>
          <RitmicaWeb.WorkplaceControls.alert kind="error">{invitation_error(reason)}</RitmicaWeb.WorkplaceControls.alert>
          <form :if={@authenticated && reason == :wrong_account} method="post" action="/panel/sign-out" data-work-signout>
            <input type="hidden" name="_csrf_token" value={Plug.CSRFProtection.get_csrf_token()} />
            <RitmicaWeb.WorkplaceControls.button variant="primary">{gettext("Сменить аккаунт")}</RitmicaWeb.WorkplaceControls.button>
          </form>
      <% end %>
      <form method="post" action="/panel/invitation/dismiss" class="work-invite-dismiss">
        <input type="hidden" name="_csrf_token" value={Plug.CSRFProtection.get_csrf_token()} />
        <RitmicaWeb.WorkplaceControls.button variant="outline">{gettext("Скрыть приглашение")}</RitmicaWeb.WorkplaceControls.button>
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
  attr(:staff_entry, :boolean, default: false)
  attr(:registration, :boolean, default: false)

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
        <script :if={@staff_entry} src="/work-assets/vendor/theme.js"></script>
        <link rel="stylesheet" href="/work-assets/workplace.css" />
        <RitmicaWeb.WorkplaceControls.focus_assets />
        <RitmicaWeb.WorkplaceControls.toast_assets />
      </head>
      <body class={["work-auth", @staff_entry && "setup-auth"]} data-ritmica-focus-scope>
        <RitmicaWeb.WorkplaceControls.validation_template />
        <header class="ritmica-login-header">
          <a class="work-brand" href={@prefix}>
            <img class={@staff_entry && "setup-logo-light"} src="/work-assets/brand/ritmica-graphite-wordmark.svg" alt="Ritmica" height="32" />
            <img :if={@staff_entry} class="setup-logo-dark" src="/work-assets/brand/ritmica-light-wordmark.svg" alt="Ritmica" height="32" />
          </a>
          <RitmicaWeb.WorkplaceControls.action_link :if={@staff_entry && !@registration} href="/panel/register" variant="outline">{gettext("Регистрация по приглашению")}</RitmicaWeb.WorkplaceControls.action_link>
          <a :if={!@staff_entry} href={@prefix <> "/register"}>{gettext("Регистрация")}</a>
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
      <RitmicaWeb.AdminFields.field label={if @registration, do: gettext("Почта"), else: gettext("Телефон или почта")} name="email" type={if @registration, do: "email", else: "text"} autocomplete="username" required />
      <RitmicaWeb.WorkplaceControls.button variant="primary">{gettext("Получить код")}</RitmicaWeb.WorkplaceControls.button>
    </form>
    """
  end
end
