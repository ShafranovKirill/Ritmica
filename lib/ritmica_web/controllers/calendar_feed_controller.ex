defmodule RitmicaWeb.CalendarFeedController do
  @moduledoc false
  use Phoenix.Controller, formats: [:json]
  alias Ritmica.CalendarFeed
  import RitmicaWeb.PublicFormRequest, only: [response: 2, private_headers: 1]

  def calendar(conn, %{"feed" => feed}) do
    conn = private_headers(conn)

    with [token, ""] <- String.split(feed, ".ics", parts: 2),
         {:ok, calendar} <- CalendarFeed.render(token) do
      conn
      |> put_resp_content_type("text/calendar")
      |> send_resp(200, calendar)
    else
      _ -> response(conn, {:error, :not_found})
    end
  end
end
