defmodule Ritmica.Channels.SMS do
  @moduledoc "Availability and transactional codes. Provider credentials stay in Delivery."
  alias Ritmica.Channels.SMSAero

  def login_code(org, phone, code), do: SMSAero.send(org, phone, "Код входа Ritmica: " <> code)

  def recovery_code(address, code) do
    adapter = Application.get_env(:ritmica, :workplace_sms_adapter, SMSAero)

    with {:ok, _} <-
           adapter.send(:default, address, "Код восстановления пароля Ritmica: " <> code),
         do: :ok
  end

  def configured?(org), do: SMSAero.configured?(org)
end
