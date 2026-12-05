defmodule RitmicaWeb.PublicBookingController do
  @moduledoc false
  use Phoenix.Controller, formats: [:json, :html]
  alias Ritmica.PublicBooking
  import RitmicaWeb.PublicFormRequest, only: [serve: 3, response: 2, token: 1, key: 1]

  def book(conn, params) do
    serve(conn, params, fn conn, form ->
      case PublicBooking.book(form, token(conn), key(conn), params, true) do
        {:ok, {:receipt, ids, visits}} -> json(conn, %{data: ids, visits: visits})
        result -> response(conn, result)
      end
    end)
  end

  def funnel(conn, params),
    do: serve(conn, params, &response(&1, Ritmica.Publication.Funnel.ingest(&2, params)))

  def history(conn, params),
    do: serve(conn, params, &response(&1, PublicBooking.history(&2, token(&1))))

  def passes(conn, params),
    do: serve(conn, params, &response(&1, PublicBooking.passes(&2, token(&1), params)))

  def cancel(conn, params) do
    serve(conn, params, fn conn, slug ->
      response(
        conn,
        PublicBooking.cancel(slug, token(conn), key(conn), params["id"], params["reason"])
      )
    end)
  end

  def reschedule(conn, params) do
    serve(conn, params, fn conn, slug ->
      response(
        conn,
        PublicBooking.reschedule(slug, token(conn), key(conn), params["id"], params["selection"])
      )
    end)
  end

  def repeat(conn, params),
    do: serve(conn, params, &response(&1, PublicBooking.repeat(&2, token(&1), params["id"])))
end
