defmodule Lolek.CookieUpload do
  @moduledoc """
  Installs a cookies file that the admin sends to the bot in a private chat.
  """

  require Logger

  @max_file_size 1_000_000

  @platform_names %{
    instagram: "Instagram",
    twitter: "X",
    youtube: "YouTube",
    facebook: "Facebook",
    tiktok: "TikTok"
  }

  @doc """
  Returns true when the message is a file from the admin in a private chat with the
  bot. Files from other users and other chats are not cookies uploads.
  """
  @spec upload?(ExGram.Model.Message.t()) :: boolean()
  def upload?(%ExGram.Model.Message{
        document: %ExGram.Model.Document{},
        chat: %ExGram.Model.Chat{id: chat_id, type: "private"},
        from: %ExGram.Model.User{id: user_id}
      }) do
    admin_chat_id = Application.fetch_env!(:lolek, :admin_chat_id)
    is_integer(admin_chat_id) and chat_id == admin_chat_id and user_id == admin_chat_id
  end

  def upload?(%ExGram.Model.Message{}), do: false

  @doc """
  Downloads and installs the cookies file of the message, deletes the message because
  it has secrets, and replies with the result.
  """
  @spec install(ExGram.Model.Message.t()) :: :ok
  def install(%ExGram.Model.Message{chat: %{id: chat_id}, message_id: message_id} = message) do
    reply =
      case download_and_install(message.document) do
        {:ok, result} ->
          Lolek.CookieMonitor.cookies_installed()
          Logger.info("The admin installed new cookies: #{result.kept} cookies kept")
          success_text(result)

        {:error, reason} ->
          Logger.warning("Could not install the cookies from the admin: #{reason}")
          "Lolek did not install the file. #{reason}"
      end

    delete_text = delete_upload(chat_id, message_id)
    send_reply(chat_id, reply <> "\n\n" <> delete_text)
  end

  @spec download_and_install(ExGram.Model.Document.t()) ::
          {:ok, Lolek.Cookies.install_result()} | {:error, String.t()}
  defp download_and_install(%ExGram.Model.Document{file_size: size})
       when is_integer(size) and size > @max_file_size,
       do: {:error, "The file is too large (maximum #{div(@max_file_size, 1000)} KB)."}

  defp download_and_install(%ExGram.Model.Document{file_id: file_id}) do
    case Lolek.Telegram.download_file(file_id) do
      {:ok, content} -> Lolek.Cookies.install(content)
      {:error, reason} -> {:error, "Could not download the file: #{inspect(reason)}"}
    end
  rescue
    error -> {:error, "Could not download the file: #{Exception.message(error)}"}
  end

  @spec success_text(Lolek.Cookies.install_result()) :: String.t()
  defp success_text(%{logins: logins, kept: kept, removed: removed}) do
    login_lines =
      logins
      |> Enum.sort_by(fn {platform, _state} -> platform_name(platform) end)
      |> Enum.map(fn {platform, state} ->
        "- #{platform_name(platform)}: #{login_text(state)}"
      end)

    login_lines =
      if login_lines == [],
        do: ["No login cookies of Instagram, X, YouTube, Facebook, or TikTok are in the file."],
        else: ["Logins in the file:" | login_lines]

    Enum.join(
      [
        "Lolek uses the new cookies now. It kept #{kept} cookies of the supported sites " <>
          "and removed #{removed} cookies of other sites."
        | login_lines
      ],
      "\n"
    )
  end

  @spec login_text(Lolek.Cookies.login_state()) :: String.t()
  defp login_text({:ok, nil}), do: "session cookie, no expiry date."
  defp login_text({:ok, at}), do: "valid until #{Date.to_string(at)}."
  defp login_text({:expires_soon, at}), do: "expires soon, on #{Date.to_string(at)}."

  defp login_text({:expired, at}),
    do: "EXPIRED on #{Date.to_string(at)}. Export the cookies again."

  @spec platform_name(atom()) :: String.t()
  defp platform_name(platform), do: Map.get(@platform_names, platform, to_string(platform))

  # The message has the cookies, so it must not stay in the chat.
  @spec delete_upload(integer(), integer()) :: String.t()
  defp delete_upload(chat_id, message_id) do
    case Lolek.Telegram.delete_message(chat_id, message_id) do
      {:ok, _result} ->
        "Lolek deleted your message with the file."

      {:error, reason} ->
        Logger.warning("Could not delete the cookies upload: #{inspect(reason)}")
        "Lolek could not delete your message with the file. Delete it yourself."
    end
  rescue
    error ->
      Logger.warning("Could not delete the cookies upload: #{inspect(error)}")
      "Lolek could not delete your message with the file. Delete it yourself."
  end

  @spec send_reply(integer(), String.t()) :: :ok
  defp send_reply(chat_id, text) do
    case Lolek.Telegram.send_message(chat_id, text, []) do
      {:ok, _message} -> :ok
      {:error, reason} -> Logger.warning("Could not reply to the admin: #{inspect(reason)}")
    end

    :ok
  rescue
    error ->
      Logger.warning("Could not reply to the admin: #{inspect(error)}")
      :ok
  end
end
