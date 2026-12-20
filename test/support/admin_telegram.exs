defmodule Lolek.Test.AdminTelegram do
  @moduledoc """
  A Telegram client for the admin features. It sends each call to the test process and
  gives the file content from the `:admin_test_file` application env.
  """

  @behaviour Lolek.Telegram

  @impl true
  def send_message(chat_id, text, options), do: record({:send_message, chat_id, text, options})

  @impl true
  def delete_message(chat_id, message_id), do: record({:delete_message, chat_id, message_id})

  @impl true
  def download_file(file_id) do
    record({:download_file, file_id})
    Application.fetch_env!(:lolek, :admin_test_file)
  end

  @impl true
  def send_rich_message(_chat_id, _rich_message, _options), do: {:error, :not_used}
  @impl true
  def edit_message_text(_chat_id, _message_id, _options), do: {:error, :not_used}
  @impl true
  def set_message_reaction(_chat_id, _message_id, _options), do: {:error, :not_used}
  @impl true
  def edit_message_reply_markup(_chat_id, _message_id, _options), do: {:error, :not_used}
  @impl true
  def send_video(_chat_id, _file_id, _options), do: {:error, :not_used}
  @impl true
  def send_photo(_chat_id, _file_id, _options), do: {:error, :not_used}
  @impl true
  def send_animation(_chat_id, _animation, _options), do: {:error, :not_used}
  @impl true
  def send_document(_chat_id, _document, _options), do: {:error, :not_used}
  @impl true
  def send_media_group(_chat_id, _media, _options), do: {:error, :not_used}

  defp record(call) do
    send(Application.fetch_env!(:lolek, :admin_test_parent), call)
    {:ok, %ExGram.Model.Message{message_id: 1}}
  end

  @doc "Sets the env of the admin features for one test and restores it after the test."
  def setup_env(tmp_dir, admin_chat_id \\ 42) do
    keys = [
      :telegram_client,
      :admin_test_parent,
      :admin_test_file,
      :admin_chat_id,
      :download_path,
      :gallery_dl_cookies_file,
      :yt_dlp_cookies_file
    ]

    saved = Map.new(keys, &{&1, Application.fetch_env(:lolek, &1)})

    ExUnit.Callbacks.on_exit(fn ->
      Enum.each(saved, fn
        {key, {:ok, value}} -> Application.put_env(:lolek, key, value)
        {key, :error} -> Application.delete_env(:lolek, key)
      end)
    end)

    Application.put_env(:lolek, :telegram_client, __MODULE__)
    Application.put_env(:lolek, :admin_test_parent, self())
    Application.put_env(:lolek, :admin_chat_id, admin_chat_id)
    Application.put_env(:lolek, :download_path, tmp_dir)
    Application.put_env(:lolek, :gallery_dl_cookies_file, nil)
    Application.put_env(:lolek, :yt_dlp_cookies_file, nil)
    :ok
  end

  @doc "Returns a cookies file line."
  def cookie_line(domain, name, expires_at, value \\ "secret-value") do
    Enum.join([domain, "TRUE", "/", "TRUE", to_string(expires_at), name, value], "\t")
  end
end
