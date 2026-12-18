defmodule RitmicaWeb.NavigationProof do
  @moduledoc "Keeps the lifetime and purpose of each navigation proof separate."

  def sign_page(payload, day),
    do: Phoenix.Token.sign(secret(), "registry page v1", payload, signed_at: day)

  def verify_page(proof),
    do: Phoenix.Token.verify(secret(), "registry page v1", proof, max_age: 30 * 86400)

  def seal_parents(actor, org, frames),
    do: Phoenix.Token.encrypt(secret(), "entity parents v1", {actor, org, frames})

  def open_parents(proof),
    do: Phoenix.Token.decrypt(secret(), "entity parents v1", proof, max_age: 86400)

  def seal_filters(scope, filters),
    do: Phoenix.Token.encrypt(secret(), "schedule filters", {scope, filters})

  def open_filters(proof),
    do: Phoenix.Token.decrypt(secret(), "schedule filters", proof, max_age: 86400)

  defp secret, do: Application.fetch_env!(:ritmica, :signing_config).(:secret_key_base)
end
