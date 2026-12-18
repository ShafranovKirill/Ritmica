defmodule Ritmica.Publication.LoginMethods do
  def login_methods(content) do
    guest = if content["contact_required"], do: [], else: ["guest"]
    telegram = if content["telegram"], do: ["telegram"], else: []
    email = if content["email_login"], do: ["email"], else: []
    guest ++ Enum.filter(~w(vk call sms), &(content[&1] != false)) ++ telegram ++ email
  end

  def available_login_methods(org, content) do
    Enum.filter(login_methods(content), fn
      "guest" -> true
      method -> Ritmica.ClientLogin.ProviderGateway.configured?(org, method)
    end)
  end
end
