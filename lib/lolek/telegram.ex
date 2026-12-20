defmodule Lolek.Telegram do
  @moduledoc """
  Wraps Telegram API calls so sending can be tested without a real Telegram server.
  """

  @callback send_rich_message(integer(), ExGram.Model.InputRichMessage.t(), keyword()) ::
              {:ok, term()} | {:error, term()}
  @callback edit_message_text(integer(), integer(), keyword()) ::
              {:ok, term()} | {:error, term()}
  @callback set_message_reaction(integer(), integer(), keyword()) ::
              {:ok, term()} | {:error, term()}
  @callback edit_message_reply_markup(integer(), integer(), keyword()) ::
              {:ok, term()} | {:error, term()}
  @callback send_video(integer(), term(), keyword()) :: {:ok, term()} | {:error, term()}
  @callback send_photo(integer(), term(), keyword()) :: {:ok, term()} | {:error, term()}
  @callback send_animation(integer(), term(), keyword()) :: {:ok, term()} | {:error, term()}
  @callback send_document(integer(), term(), keyword()) :: {:ok, term()} | {:error, term()}
  @callback send_media_group(integer(), [struct()], keyword()) :: {:ok, term()} | {:error, term()}
  @callback delete_message(integer(), integer()) :: {:ok, term()} | {:error, term()}
  @callback send_message(integer(), String.t(), keyword()) :: {:ok, term()} | {:error, term()}
  @callback download_file(String.t()) :: {:ok, binary()} | {:error, term()}

  @doc "Sends a text message to a chat."
  @spec send_message(integer(), String.t(), keyword()) :: {:ok, term()} | {:error, term()}
  def send_message(chat_id, text, options) do
    client().send_message(chat_id, text, options)
  end

  @doc "Downloads the content of a file that a user sent to the bot."
  @spec download_file(String.t()) :: {:ok, binary()} | {:error, term()}
  def download_file(file_id) do
    client().download_file(file_id)
  end

  @doc "Sends photos and videos as a Telegram album."
  @spec send_media_group(integer(), [struct()], keyword()) :: {:ok, term()} | {:error, term()}
  def send_media_group(chat_id, media, options) do
    client().send_media_group(chat_id, media, options)
  end

  @doc "Deletes a message from a chat."
  @spec delete_message(integer(), integer()) :: {:ok, term()} | {:error, term()}
  def delete_message(chat_id, message_id) do
    client().delete_message(chat_id, message_id)
  end

  @doc "Sends a photo from an upload or a Telegram file ID."
  @spec send_photo(integer(), term(), keyword()) :: {:ok, term()} | {:error, term()}
  def send_photo(chat_id, file_id, options) do
    client().send_photo(chat_id, file_id, options)
  end

  @doc "Sends a video from an upload or a Telegram file ID."
  @spec send_video(integer(), term(), keyword()) :: {:ok, term()} | {:error, term()}
  def send_video(chat_id, file_id, options) do
    client().send_video(chat_id, file_id, options)
  end

  @doc "Sends an animation (a GIF) from an upload or a Telegram file ID."
  @spec send_animation(integer(), term(), keyword()) :: {:ok, term()} | {:error, term()}
  def send_animation(chat_id, animation, options) do
    client().send_animation(chat_id, animation, options)
  end

  @doc "Sends a file as a document from an upload or a Telegram file ID."
  @spec send_document(integer(), term(), keyword()) :: {:ok, term()} | {:error, term()}
  def send_document(chat_id, document, options) do
    client().send_document(chat_id, document, options)
  end

  @doc "Updates the buttons on a previously sent message."
  @spec edit_message_reply_markup(integer(), integer(), keyword()) ::
          {:ok, term()} | {:error, term()}
  def edit_message_reply_markup(chat_id, message_id, options) do
    client().edit_message_reply_markup(chat_id, message_id, options)
  end

  @doc "Sends a rich message to the given chat."
  @spec send_rich_message(integer(), ExGram.Model.InputRichMessage.t(), keyword()) ::
          {:ok, term()} | {:error, term()}
  def send_rich_message(chat_id, rich_message, options) do
    client().send_rich_message(chat_id, rich_message, options)
  end

  @doc "Edits the text or the rich content of a previously sent message."
  @spec edit_message_text(integer(), integer(), keyword()) :: {:ok, term()} | {:error, term()}
  def edit_message_text(chat_id, message_id, options) do
    client().edit_message_text(chat_id, message_id, options)
  end

  @doc "Sets the bot's reaction on a message."
  @spec set_message_reaction(integer(), integer(), keyword()) ::
          {:ok, term()} | {:error, term()}
  def set_message_reaction(chat_id, message_id, options) do
    client().set_message_reaction(chat_id, message_id, options)
  end

  @spec client() :: module()
  defp client do
    Application.get_env(:lolek, :telegram_client, Lolek.ExGramTelegram)
  end
end
