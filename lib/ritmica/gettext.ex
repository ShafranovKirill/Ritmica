defmodule Ritmica.Gettext do
  use Gettext.Backend, otp_app: :ritmica, default_locale: "ru"

  def locale, do: Gettext.get_locale(__MODULE__)

  def set_locale(value),
    do: Gettext.put_locale(__MODULE__, if(value == "en", do: "en", else: "ru"))
end
