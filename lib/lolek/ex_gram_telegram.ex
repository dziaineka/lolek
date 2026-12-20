defmodule Lolek.ExGramTelegram do
  @moduledoc """
  Sends Telegram API requests through ExGram.
  """

  @behaviour Lolek.Telegram

  @impl true
  def send_media_group(chat_id, media, options) do
    ExGram.send_media_group(chat_id, media, options)
  end

  @impl true
  def delete_message(chat_id, message_id) do
    ExGram.delete_message(chat_id, message_id)
  end

  @impl true
  def send_video(chat_id, file_id, options) do
    ExGram.send_video(chat_id, file_id, options)
  end

  @impl true
  def send_photo(chat_id, file_id, options) do
    ExGram.send_photo(chat_id, file_id, options)
  end

  @impl true
  def send_animation(chat_id, animation, options) do
    ExGram.send_animation(chat_id, animation, options)
  end

  @impl true
  def send_document(chat_id, document, options) do
    ExGram.send_document(chat_id, document, options)
  end

  @impl true
  def edit_message_reply_markup(chat_id, message_id, options) do
    ExGram.edit_message_reply_markup(options ++ [chat_id: chat_id, message_id: message_id])
  end

  @impl true
  def send_rich_message(chat_id, rich_message, options) do
    ExGram.send_rich_message(chat_id, rich_message, options)
  end

  @impl true
  def edit_message_text(chat_id, message_id, options) do
    ExGram.edit_message_text(options ++ [chat_id: chat_id, message_id: message_id])
  end

  @impl true
  def set_message_reaction(chat_id, message_id, options) do
    ExGram.set_message_reaction(chat_id, message_id, options)
  end

  @impl true
  def send_message(chat_id, text, options) do
    ExGram.send_message(chat_id, text, options)
  end

  # A local Bot API server gives the absolute path of the file on its disk.
  @impl true
  def download_file(file_id) do
    case ExGram.get_file(file_id) do
      {:ok, %ExGram.Model.File{file_path: file_path}} when is_binary(file_path) ->
        if Path.type(file_path) == :absolute and File.exists?(file_path),
          do: File.read(file_path),
          else: download_from_api(file_path)

      {:ok, _file} ->
        {:error, :no_file_path}

      {:error, _reason} = error ->
        error
    end
  end

  @spec download_from_api(String.t()) :: {:ok, binary()} | {:error, term()}
  defp download_from_api(file_path) do
    base_url = Application.fetch_env!(:ex_gram, :base_url)
    token = Application.fetch_env!(:lolek, :bot_token)

    case Req.get("#{base_url}/file/bot#{token}/#{file_path}", decode_body: false, retry: false) do
      {:ok, %Req.Response{status: 200, body: body}} -> {:ok, body}
      {:ok, %Req.Response{status: status}} -> {:error, {:http_status, status}}
      # The exception can have the URL with the bot token.
      {:error, exception} -> {:error, {:download_failed, exception.__struct__}}
    end
  end
end
