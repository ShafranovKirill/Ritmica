defmodule RitmicaWeb.ClientContactController do
  @moduledoc false
  use Phoenix.Controller, formats: [:json, :html]
  alias Ritmica.EmailContacts
  import RitmicaWeb.PublicFormRequest, only: [serve: 3, response: 2, token: 1, accepted: 2]

  def contact_email(conn, params) do
    serve(conn, params, &response(&1, EmailContacts.status(&2, token(&1))))
  end

  def request_contact_email(conn, params) do
    serve(conn, params, fn conn, form ->
      accepted(conn, EmailContacts.request(form, token(conn), params, conn.remote_ip))
    end)
  end

  def confirm_contact_email(conn, params) do
    serve(conn, params, &response(&1, EmailContacts.confirm(&2, token(&1), params)))
  end

  def use_account_email(conn, params) do
    serve(conn, params, &response(&1, EmailContacts.use_account(&2, token(&1), params)))
  end

  def disable_contact_email(conn, params) do
    serve(conn, params, &response(&1, EmailContacts.disable(&2, token(&1))))
  end
end
