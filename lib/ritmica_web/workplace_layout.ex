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
        <title>Ritmica</title>
        <script defer src="/work-assets/phoenix.min.js"></script>
        <script defer src="/work-assets/phoenix_live_view.min.js"></script>
        <script defer src="/work-assets/workplace.js"></script>
      </head>
      <body>{@inner_content}</body>
    </html>
    """
  end

  def sign_in(assigns) do
    ~H"""
    <!doctype html>
    <html lang="ru">
      <head>
        <meta charset="utf-8" />
        <meta name="viewport" content="width=device-width, initial-scale=1" />
        <title>Рабочий вход Ritmica</title>
      </head>
      <body>
        <h1>{if @prefix == "/operator", do: "Вход оператора", else: "Рабочий вход"}</h1>
        <p :if={@message} role="status">{@message}</p>
        <form :if={@challenge} method="post" action={@prefix <> "/verify"}>
          <input type="hidden" name="_csrf_token" value={Plug.CSRFProtection.get_csrf_token()} />
          <label>Код <input name="code" inputmode="numeric" autocomplete="one-time-code" maxlength="6" required /></label>
          <button>Войти</button>
        </form>
        <form method="post" action={@prefix <> "/sign-in"}>
          <input type="hidden" name="_csrf_token" value={Plug.CSRFProtection.get_csrf_token()} />
          <label>Рабочий email <input name="email" type="email" autocomplete="email" required /></label>
          <button>Отправить код</button>
        </form>
      </body>
    </html>
    """
  end
end
